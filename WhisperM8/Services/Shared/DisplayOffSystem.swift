import AppKit
import CoreAudio
import CoreGraphics
import Darwin
import IOKit
import IOKit.pwr_mgt

/// Bildschirm-Teil der Systemzugriffe des Wach-Knopfs (WM8-186).
extension LiveStayAwakeSystem {
    func displayStatus() -> DisplayStatus {
        let online = Self.onlineDisplays()
        let displays = online ?? []
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return DisplayStatus(
            lidClosed: LidState.isClosed(),
            hasExternalDisplay: online?.contains { CGDisplayIsBuiltin($0) == 0 },
            isDisplayAwake: displays.isEmpty ? nil : displays.contains { CGDisplayIsAsleep($0) == 0 },
            isSessionActive: session?[kCGSessionOnConsoleKey as String] as? Bool ?? false,
            inputIdle: Self.inputIdle())
    }

    /// `nil`, wenn macOS die Liste nicht hergibt.
    static func onlineDisplays() -> [CGDirectDisplayID]? {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return nil }
        return Array(ids.prefix(Int(count)))
    }

    /// Der kleinere von beiden Werten: `combinedSessionState` kennt auch
    /// Eingaben aus einer Bildschirmfreigabe, `hidSystemState` die Geräte.
    private static func inputIdle() -> TimeInterval {
        // ~0 = „irgendein Ereignis“ (kCGAnyInputEventType).
        guard let anyEvent = CGEventType(rawValue: ~0) else { return 0 }
        return min(
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyEvent),
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyEvent))
    }

    func displayKeepers() -> DisplayKeepers {
        DisplayKeepers(claims: Self.displayClaims(), microphone: Self.microphoneUse())
    }

    // MARK: Zusicherungen

    private static func displayClaims() -> [DisplayClaim] {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let byProcess = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [.unreadable] }
        return byProcess.flatMap { pid, assertions in
            assertions.filter(holdsDisplay).map { claim($0, holder: pid.int32Value) }
        }
    }

    /// `coreaudiod` legt Zusicherungen an, die ausgeschaltet sind (Stufe 0).
    static func holdsDisplay(_ assertion: [String: Any]) -> Bool {
        guard let type = assertion[kIOPMAssertionTypeKey] as? String,
              type == kIOPMAssertionTypePreventUserIdleDisplaySleep || type == kIOPMAssertionTypeNoDisplaySleep
        else { return false }
        return (assertion[kIOPMAssertionLevelKey] as? NSNumber)?.intValue != Int(kIOPMAssertionLevelOff)
    }

    private static func claim(_ assertion: [String: Any], holder: pid_t) -> DisplayClaim {
        // Systemdienste halten eine Zusicherung oft für ein anderes Programm.
        let pid = (assertion["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value ?? holder
        let path = executablePath(pid)
        let app = NSRunningApplication(processIdentifier: pid)
        return DisplayClaim(
            name: assertion[kIOPMAssertionNameKey] as? String ?? "",
            processName: path.isEmpty
                ? assertion["Process Name"] as? String ?? ""
                : (path as NSString).lastPathComponent,
            executablePath: path,
            bundleIdentifier: app?.bundleIdentifier,
            isBackgroundOnly: app?.activationPolicy == .prohibited)
    }

    private static func executablePath(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(cString: buffer)
    }

    // MARK: Mikrofon

    /// Gefragt werden die Geräte, nicht die Prozesse: `MediaRemoteUIService`
    /// (die Wellenform der laufenden Musik) meldet sich dauerhaft als
    /// Aufnehmender, ohne ein Mikrofon zu benutzen.
    private static func microphoneUse() -> MicrophoneUse {
        guard let devices = audioObjects(AudioProperty.system, kAudioHardwarePropertyDevices) else { return .unknown }
        return MicrophoneUse.combined(devices.map(microphoneUse))
    }

    private static func microphoneUse(of device: AudioObjectID) -> MicrophoneUse {
        guard let inputs = audioObjects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput) else {
            return .unknown
        }
        if inputs.isEmpty { return .free }
        guard let running = audioFlag(device, kAudioDevicePropertyDeviceIsRunningSomewhere) else { return .unknown }
        if !running { return .free }
        guard let outputs = audioObjects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput) else {
            return .unknown
        }
        if outputs.isEmpty { return .inUse }
        // Kombigeräte (Headset mit einer ID für beides) laufen auch bei reiner
        // Wiedergabe: Dann muss wirklich jemand aufnehmen.
        guard let processes = audioObjects(AudioProperty.system, kAudioHardwarePropertyProcessObjectList) else {
            return .unknown
        }
        return MicrophoneUse.combined(processes.map { process in
            guard let records = audioFlag(process, kAudioProcessPropertyIsRunningInput) else { return .unknown }
            let isMediaUI = AudioProperty.string(process, kAudioProcessPropertyBundleID) == "com.apple.MediaRemoteUIService"
            return records && !isMediaUI ? .inUse : .free
        })
    }

    /// Wie `AudioProperty.objects`, unterscheidet aber „keine“ von „Fehler“.
    private static func audioObjects(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID]? {
        var address = AudioProperty.address(selector)
        address.mScope = scope
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard !ids.isEmpty else { return [] }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func audioFlag(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool? {
        AudioProperty.read(object, selector, default: UInt32(0)).map { $0 != 0 }
    }

    // MARK: Ausschalten

    /// `pmset displaysleepnow` braucht keine Rechte und ändert keine
    /// Einstellung. Eine öffentliche Schnittstelle gibt es dafür nicht: `pmset`
    /// selbst ruft dazu ein privates Framework auf (`SLSDisplayManager…`), und
    /// der alte Weg über `IODisplayWrangler` ist undokumentiert.
    func turnDisplaysOff() -> Bool {
        guard Self.mayTouchDisplays else { return false }
        return run(SleepDisablePermission.pmset, ["displaysleepnow"]).status == 0
    }

    /// Tests und Test-Instanz fassen den Bildschirm nie an, auch dann nicht,
    /// wenn jemand die echte Fassung versehentlich einsetzt.
    static var mayTouchDisplays: Bool {
        !AppInstance.isTestInstance && NSClassFromString("XCTestCase") == nil
    }

    func observeLid(_ onChange: @escaping @Sendable (Bool) -> Void) -> AnyObject? {
        LidObserver(onChange: onChange)
    }
}

/// Meldet das Auf- und Zuklappen über `IOPMrootDomain`, ohne abzufragen. Macs
/// ohne Deckel melden sich nie.
final class LidObserver {
    /// `kIOPMMessageClamshellStateChange`: Swift übernimmt das Makro nicht.
    /// `sys_iokit | sub_iokit_powermanagement | 0x100`.
    static let clamshellMessage: UInt32 = 0x38 << 26 | 13 << 14 | 0x100

    /// Gehört dem Rückruf und lebt, bis die Queue keinen mehr zustellen kann.
    /// Dieselbe Meldung kommt auch, wenn sich nur ändert, ob das Zuklappen
    /// schlafen legt; weitergegeben wird nur ein echter Wechsel.
    private final class Box {
        private let onChange: @Sendable (Bool) -> Void
        private var isClosed = LidState.isClosed()
        init(_ onChange: @escaping @Sendable (Bool) -> Void) { self.onChange = onChange }
        func report(closed: Bool) {
            guard closed != isClosed else { return }
            isClosed = closed
            onChange(closed)
        }
    }

    private let queue = DispatchQueue(label: "com.whisperm8.lid", qos: .userInitiated)
    private let port: IONotificationPortRef
    private let notification: io_object_t
    private let box: Unmanaged<Box>

    init?(onChange: @escaping @Sendable (Bool) -> Void) {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        let box = Unmanaged.passRetained(Box(onChange))
        var notification: io_object_t = 0
        let result = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { refcon, _, message, argument in
            guard message == LidObserver.clamshellMessage, let refcon else { return }
            let bits = Int(bitPattern: argument)
            Unmanaged<Box>.fromOpaque(refcon).takeUnretainedValue().report(closed: bits & Int(kClamshellStateBit) != 0)
        }, box.toOpaque(), &notification)
        guard result == KERN_SUCCESS else {
            box.release()
            IONotificationPortDestroy(port)
            return nil
        }
        self.port = port
        self.notification = notification
        self.box = box
        IONotificationPortSetDispatchQueue(port, queue)
    }

    deinit {
        IOObjectRelease(notification)
        IONotificationPortSetDispatchQueue(port, nil)
        IONotificationPortDestroy(port)
        // Ein schon laufender Rückruf darf die Box noch benutzen.
        queue.async { [box] in box.release() }
    }
}
