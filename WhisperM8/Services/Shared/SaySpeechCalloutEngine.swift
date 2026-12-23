import Darwin
import Foundation

@MainActor
protocol SelectableCalloutVoice: SpeechCalloutEngine {
    var identifier: String? { get set }
}

/// Nach einem Absturz nur das eigene, inzwischen von launchd übernommene
/// Kind stoppen. Eine Prozessnummer allein reicht nie, auch nicht bei `say`.
struct SayChildRecovery {
    private struct Marker: Codable {
        let pid: Int32
        let start: UInt64
    }
    private static let key = "chatCallouts.sayChild.v1"
    let defaults: UserDefaults
    var owner: Int32 = getpid()
    var parent: (Int32) -> Int32? = AgentCallerIdentityCheck.parentProcessID(of:)
    var executable: (Int32) -> String? = HandoverPeer.executablePath(of:)
    var started: (Int32) -> UInt64? = ProcessStartTime.microseconds(pid:)
    var stop: (Int32) -> Void = { _ = Darwin.kill($0, SIGKILL) }

    private var marker: Marker? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(Marker.self, from: data)
    }

    func remember(_ pid: Int32) {
        guard pid > 1, parent(pid) == owner, executable(pid) == "/usr/bin/say",
              let start = started(pid), let data = try? JSONEncoder().encode(Marker(pid: pid, start: start)) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func finished(_ pid: Int32) {
        if marker?.pid == pid { defaults.removeObject(forKey: Self.key) }
    }

    func recover() {
        guard let marker else { return }
        let pid = marker.pid
        guard pid > 1, executable(pid) == "/usr/bin/say", started(pid) == marker.start else {
            finished(pid)
            return
        }
        // Eine parallel laufende App behält ihren eigenen Merker.
        guard parent(pid) == 1, started(pid) == marker.start else { return }
        stop(pid)
        finished(pid)
    }
}

/// Nur die ausdrückliche Wahl der macOS-Stimme nutzt `say`. Für alle anderen
/// Stimmen und den einmaligen Rückfall bleibt es beim selben Synthesizer.
@MainActor
final class SaySpeechCalloutEngine: SpeechCalloutEngine {
    nonisolated static let systemVoice = "macos-system"
    typealias Command = (url: URL, environment: [String: String])
    private let native: SelectableCalloutVoice
    private let selection: () -> String?
    private let resolve: @Sendable () -> Command?
    private var generation = 0
    private var recovery: SayChildRecovery?
    private var child: Process? {
        didSet {
            if let oldValue { recovery?.finished(oldValue.processIdentifier) }
            if let child { recovery?.remember(child.processIdentifier) }
        }
    }
    private var draining: Task<Bool, Never>?
    var onFinish: (() -> Void)?

    convenience init() {
        self.init(native: SystemSpeechCalloutEngine(), selection: { AppPreferences.shared.speechCalloutVoiceIdentifier }) {
            // Nie ein gleichnamiges Programm aus dem Benutzer-PATH starten.
            let path = "/usr/bin/say"
            guard AgentCommandBuilder.commandPath(path) == path else { return nil }
            return (URL(fileURLWithPath: path), LoginShellEnvironment.shared.processEnvironment())
        }
        if AppInstance.isAppBundleProcess { recovery = SayChildRecovery(defaults: .standard) }
    }

    init(native: SelectableCalloutVoice, selection: @escaping () -> String?, resolve: @escaping @Sendable () -> Command?) {
        self.native = native
        self.selection = selection
        self.resolve = resolve
    }

    func speak(_ text: String) {
        stop()
        let token = generation
        let selected = selection()
        if draining == nil, selected != Self.systemVoice {
            speakNative(text, identifier: selected, token: token)
            return
        }
        Task { [weak self, draining, resolve] in
            // Auch beim Wechsel auf eine AV-Stimme erst das alte Prozessende abwarten.
            _ = await draining?.value
            guard let self, token == self.generation else { return }
            self.draining = nil
            guard selected == Self.systemVoice else {
                self.speakNative(text, identifier: selected, token: token)
                return
            }
            let command = await Task.detached(priority: .userInitiated, operation: resolve).value
            guard token == self.generation else { return }
            if let command, let task = self.launch(command, text: text) {
                self.draining = task
                let retry = await task.value
                guard token == self.generation else { return }
                self.draining = nil
                self.child = nil
                if !retry { self.finish(token); return }
            }
            Logger.speechCallouts.info("callout_say_failed fallback=automatic")
            self.speakNative(text, identifier: nil, token: token)
        }
    }

    private func speakNative(_ text: String, identifier: String?, token: Int) {
        native.identifier = identifier
        native.onFinish = { [weak self] in self?.finish(token) }
        native.speak(text)
    }

    private func finish(_ token: Int) {
        guard generation == token else { return }
        generation &+= 1
        native.onFinish = nil
        onFinish?()
    }

    func stop() {
        generation &+= 1
        if native.onFinish != nil {
            native.onFinish = nil
            native.stop()
        }
        // Kein Auslaufen der Audioausgabe bei Aufnahme oder App-Übergabe.
        if let child, child.isRunning { Darwin.kill(child.processIdentifier, SIGKILL) }
        child = nil
    }

    /// Start und Abbruch sind auf dem MainActor serialisiert. Schreiben, Lesen
    /// und Warten laufen außerhalb. Nur bei frühem Fehler nochmals sprechen.
    private func launch(_ command: Command, text: String) -> Task<Bool, Never>? {
        let process = Process()
        process.executableURL = command.url
        process.environment = command.environment
        process.arguments = ["--progress"]
        let input = Pipe(), progress = Pipe()
        for pipe in [input, progress] {
            AgentControlServer.setCloseOnExec(pipe.fileHandleForReading.fileDescriptor)
            AgentControlServer.setCloseOnExec(pipe.fileHandleForWriting.fileDescriptor)
        }
        let writer = input.fileHandleForWriting
        let reader = progress.fileHandleForReading
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = input.fileHandleForReading
        process.standardOutput = progress.fileHandleForWriting
        process.standardError = progress.fileHandleForWriting
        defer {
            try? input.fileHandleForReading.close()
            try? progress.fileHandleForWriting.close()
        }
        do { try process.run() } catch { return nil }
        child = process
        let start = ContinuousClock.now
        return Task.detached(priority: .userInitiated) {
            // Doppelte Klammern wären Steuerbefehle für den Sprachdienst.
            let plain = text.replacingOccurrences(of: "[", with: "[ ")
            do { try writer.write(contentsOf: Data(plain.utf8)) } catch { /* Kind schon beendet */ }
            try? writer.close()
            let output = (try? reader.readToEnd()) ?? Data()
            try? reader.close()
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return false }
            // `say` meldet keine Audio-Frames. Bei Fortschritt oder spätem
            // Fehler keine womöglich schon gehörte Ansage wiederholen.
            let progressed = String(decoding: output, as: UTF8.self)
                .range(of: #"[1-9]\d*(?:[.,]\d+)?\s*%"#, options: .regularExpression) != nil
            let retry = !progressed && start.duration(to: .now) < .seconds(2)
            if !retry { Logger.speechCallouts.info("callout_say_failed retry=false") }
            return retry
        }
    }
}
