import Foundation

/// Nur das Test-Bundle mit einer eigenen, leeren Regie-Wurzel bekommt Beispieldaten.
enum RegieExample {
    static let enabled = AppInstance.testRoot?.lastPathComponent == "regie-sandbox"
        && Bundle.main.bundleIdentifier == AppInstance.testBundleIdentifier
    static let teams = ["Nordgrat": "BUCH", "Werkstatt": "SHOP"]
    static let examples = [
        ("Druckfreigabe", "Welche Fassung soll in den Druck?", "Die beiden Druckproben liegen vor. Bitte entscheide zwischen Morgenlicht und Abendlicht."),
        ("Höhenprofile", "Prüfe die zwölf Etappen.", "Acht Höhenprofile stimmen. Auf Etappe sieben habe ich einen doppelten Abschnitt gefunden."),
        ("Tourenkarte", "Passt die Übersicht auf eine Seite?", "Alle sechs Rundwege passen auf die Karte. Die Legende steht jetzt unter der Karte."),
        ("Bildnachweise", "Gleiche die Bildliste ab.", "Alle 36 Bilder sind zugeordnet. Zwei doppelte Einträge habe ich entfernt."),
        ("Versandkosten", "Ist die Lieferung im Warenkorb ausgewiesen?", "Die Kosten sind im Gesamtpreis enthalten. Soll die Lieferung eine eigene Zeile bekommen?"),
        ("Bestellbestätigung", "Prüfe die mobile Ansicht.", "Die lange Lieferadresse bricht jetzt sauber um."),
        ("Offline-Karte", "Prüfe das Kartenpaket.", "Für den Export fehlt die Geländedatei für den nördlichen Abschnitt."),
        ("Tagesplanung", "Was ist heute offen?", "Druckprobe auswählen und Versandkosten prüfen."),
        ("Kapitelreihenfolge", "Prüfe die Seitenzahlen.", "Die Verweise im Anhang stimmen jetzt."),
        ("Papierauswahl", "Vergleiche die Papierstärken.", "Die leichtere Variante spart 40 Gramm je Buch.")
    ]
    static func id(_ i: Int) -> UUID { UUID(uuidString: String(format: "7ea11472-1490-41b5-8b13-%012d", i + 1))! }
    static func number(_ id: UUID) -> Int? { enabled ? examples.indices.first { self.id($0) == id } : nil }
    static func statuses(_ real: [UUID: AgentSessionRuntimeStatus]) -> [UUID: AgentSessionRuntimeStatus] {
        guard enabled else { return real }
        var values = real
        for i in [0, 4, 6] where values[id(i)]?.isLive != true {
            values[id(i)] = i == 6 ? .errored : .awaitingInput
        }
        return values
    }

    static func isSampleProject(_ project: AgentProject) -> Bool {
        guard enabled else { return false }
        return ["Nordgrat", "Werkstatt"].enumerated().contains { index, name in
            project.id == id(index + 30) && project.path == AppInstance.home.appendingPathComponent(name).path
        }
    }
    static func seedIfNeeded() throws {
        guard enabled else { return }
        try prepareMedia()
        let store = AgentSessionStore()
        let existing = store.loadWorkspace()
        guard existing.projects.isEmpty, existing.sessions.isEmpty else { return }
        let now = Date()
        let projects = try ["Nordgrat", "Werkstatt"].enumerated().map { i, name in
            let dir = AppInstance.home.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let sample = dir.appendingPathComponent("Freigabe.md")
            if !FileManager.default.fileExists(atPath: sample.path) {
                try Data("# \(name)\n\n**Druckprobe** · Stand vom Vormittag\n\n- Beschnitt geprüft\n- Farbvariante noch offen\n\n> Erst nach der Freigabe in den Druck geben.".utf8).write(to: sample, options: .withoutOverwriting)
            }
            return AgentProject(id: id(i+30), name: name, path: dir.path, color: AgentProjectColor.palette[i], lastBranch: "main", createdManually: true, sortIndex: i)
        }
        let sessions = try examples.enumerated().map { i, sample -> AgentChatSession in
            let project = projects[(4...6).contains(i) ? 1 : 0]
            let external = id(i+100).uuidString.lowercased()
            let date = now.addingTimeInterval(i==9 ? -864000 : -Double(80*i))
            let file = ClaudeTranscriptReader.transcriptURL(forCwd: project.path, sessionID: external)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: file.path) {
                var data = Data()
                for (role,text) in [("user",sample.1),("assistant",sample.2)] {
                    let message: [String:Any] = ["role":role,"content":[["type":"text","text":text]],"stop_reason":"end_turn"]
                    let line: [String:Any] = ["type":role,"sessionId":external,"cwd":project.path,"timestamp":ISO8601DateFormatter().string(from: date),"message":message]
                    data.append(try JSONSerialization.data(withJSONObject: line)); data.append(10)
                }
                try data.write(to: file, options: .withoutOverwriting)
            }
            return AgentChatSession(id: id(i), provider: .claude, projectID: project.id, externalSessionID: external,
                title: sample.0, status: .closed, sortIndex: i, hasLaunchedInitialPrompt: true, createdAt: date,
                lastActivityAt: date, createdManually: true, titleIsAutoGenerated: false, lastTurnAt: date)
        }
        let groups = [AgentGridWorkspace(name: "Redaktion", slots: (0...3).map { id($0) }, capacity: 4),
                      AgentGridWorkspace(name: "Versand", colorHex: AgentProjectColor.palette[1], slots: (4...6).map { id($0) }, capacity: 3)]
        try store.saveWorkspace(AgentWorkspace(projects: projects, sessions: sessions))
        try store.saveUIState(AgentUIState(openTabIDs: Array(sessions.prefix(9).map(\.id)), pinnedSessionIDs: [id(7)],
            selectedSessionID: id(0), selectedProjectID: projects[0].id, expandedProjectIDs: projects.map(\.id),
            gridWorkspaces: groups, collapsedGridWorkspaceIDs: [groups[1].id]))
        store.flushNow(reason: "regie-example")
        UserDefaults.standard.set(true, forKey: PreferenceKeys.ticketBoardEnabled)
        Task { @MainActor in
            for i in [2, 5] { RegieAttention.shared.finished(sessions[i], path: projects[i == 2 ? 0 : 1].path) }
        }
    }

    static func source(_ workspace: String) -> TicketSource {
        if enabled { return RegieTicketSource() }
        return LinearTicketSource(client: .live(workspace: workspace))
    }
}

// Die lesende Beispielquelle `RegieTicketSource` steht in `RegieTicketExample.swift`.

import AppKit

extension RegieExample {
    /// Ausschließlich im eigenen Test-Home, ohne fremde Bilder oder Seiteninhalte.
    static func prepareMedia() throws {
        guard enabled else { return }
        let page = """
        <style>body{margin:1.5rem;background:#142636;color:#e7ede8}h1{font:34px Georgia}p{line-height:1.6}small{color:#e7bd94}details{margin-top:2rem}</style>
        <small>Nordgrat · Band 04</small><h1>Auf dem Höhenweg</h1>
        <p>Die erste Etappe folgt dem Ufer bis zur alten Steinbrücke. Danach führt der Pfad hinauf zum Grat.</p>
        <details><summary>Etappenziele</summary><ol><li>Am See</li><li>Steinbrücke</li><li>Passhöhe</li></ol></details>
        """
        for name in teams.keys {
            let dir = AppInstance.home.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let html = dir.appendingPathComponent("Vorschau.html")
            if !FileManager.default.fileExists(atPath: html.path) { try Data(page.utf8).write(to:html, options:.withoutOverwriting) }
            let png = dir.appendingPathComponent("Abendlicht.png")
            guard !FileManager.default.fileExists(atPath: png.path),
                  let ctx = CGContext(data:nil,width:800,height:600,bitsPerComponent:8,bytesPerRow:0,
                                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.setFillColor(red:0.98,green:0.75,blue:0.52,alpha:1); ctx.fill(CGRect(x:0,y:0,width:800,height:600))
            ctx.setFillColor(red:1,green:0.92,blue:0.72,alpha:1); ctx.fillEllipse(in:CGRect(x:490,y:338,width:160,height:160))
            for i in 0..<4 {
                let f = CGFloat(i)
                ctx.setFillColor(red:0.32-f*0.09,green:0.52-f*0.1,blue:0.58-f*0.11,alpha:1)
                ctx.beginPath(); ctx.move(to:.zero)
                for x in stride(from:0,through:800,by:25) {
                    let angle = CGFloat(x)/70 + f*4
                    let y = 355 - 76*f + sin(angle)*57 + cos(angle*3)*13
                    ctx.addLine(to: CGPoint(x:CGFloat(x),y:y))
                }
                ctx.addLine(to:CGPoint(x:800,y:0));ctx.closePath();ctx.fillPath()
            }
            if let image = ctx.makeImage(), let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) {
                try data.write(to:png,options:.withoutOverwriting)
            }
        }
    }
}

extension RegieExample {
    /// Eigene, rein lesende Übersicht. Weder ein Eintrag in der Aufgaben-Datei
    /// noch ein Zeitgeber. Auch ein versehentlicher Ausführungsversuch hat keinen Planer.
    @MainActor static let planned: ScheduledTasksOverviewModel = {
        let model = ScheduledTasksOverviewModel(dependencies: .init(load: { .init() }, scheduler: { nil }, afterChange: {}))
        let now = Date()
        let entries = [("Druckdaten prüfen", "Prüfe die offenen Punkte für die nächste Druckprobe.", "Nordgrat", 9),
                       ("Versandübersicht", "Fasse die Änderungen beim Versand zusammen.", "Werkstatt", 16)]
        let tasks = entries.enumerated().compactMap { i, entry -> ScheduledTaskOverview? in
            guard let time = ScheduledTaskClockTime(hour: entry.3, minute: 30) else { return nil }
            let task = ScheduledTask(id: id(200 + i), name: entry.0, prompt: entry.1,
                directory: AppInstance.home.appendingPathComponent(entry.2).path, account: "main",
                schedule: ScheduledTaskSchedule(kind: .daily, times: [time]), permissions: .init(access: .readOnly),
                catchUp: false, paused: i == 1, createdAt: now)
            let next = Calendar.current.nextDate(after: now, matching: DateComponents(hour: time.hour, minute: time.minute), matchingPolicy: .nextTime)
            let run = ScheduledTaskRunSummary(id: "sample-\(i)", createdAt: now.addingTimeInterval(-3600),
                sessionID: id(i == 0 ? 100 : 104), outcome: .succeeded(summary: examples[i == 0 ? 0 : 4].2), durationSeconds: 38)
            return ScheduledTaskOverview(task: task, next: task.paused ? nil : next, runs: [run], state: task.paused ? .paused : .succeeded)
        }
        model.apply(.init(overviews: tasks), at: now)
        return model
    }()
}
