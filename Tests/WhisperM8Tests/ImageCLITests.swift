import AppKit
import XCTest
@testable import WhisperM8

final class ImageCLITests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ImageCLITests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func path(_ name: String) -> String { root.appendingPathComponent(name).path }

    @discardableResult private func picture(_ name: String, _ color: NSColor = .systemTeal) throws -> String {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 18, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: 32, height: 18).fill()
        NSGraphicsContext.restoreGraphicsState()
        let file = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
        return file.path
    }

    private func problems(_ work: () throws -> Void) -> [String] {
        do { try work(); return [] } catch { return (error as? ImagePlanError)?.problems ?? ["\(error)"] }
    }

    // MARK: Aufruf und Plan

    func testArguments() throws {
        let options = try ImagePlan.parse(["Ein Boot", "--ref", "a.png", "--ref", "b.png", "--name", "boot", "--jobs", "3", "--json", "--no-show"])
        XCTAssertEqual(options.prompt, "Ein Boot")
        XCTAssertEqual(options.references, ["a.png", "b.png"])
        XCTAssertEqual(options.parallel, 3)
        XCTAssertTrue(options.json)
        XCTAssertFalse(options.show)
        XCTAssertEqual(try ImagePlan.parse(["--", "--ref als Text"]).prompt, "--ref als Text")
        XCTAssertEqual(try ImagePlan.parse(["-"]).prompt, "-")
        XCTAssertEqual(try ImagePlan.parse(["--plan", "p.json", "--only", "a,b"]).only, ["a", "b"])
        for wrong in [["a", "b"], ["--ref"], ["a", "--jobs", "0"], ["a", "--jobs", "viele"], ["a", "--quatsch"], ["--json"],
                      ["--plan", "p.json", "a"], ["--plan", "p.json", "--ref", "x.png"], ["a", "--only", "b"]] {
            XCTAssertThrowsError(try ImagePlan.parse(wrong), "\(wrong)")
        }
    }

    func testPlanCombinesCommonPartsAndResolvesPathsNextToTheFile() throws {
        try picture("runde/layout.png")
        try picture("runde/extra.png")
        try Data(#"{"common":" Rahmen ","refs":["layout.png"],"images":[{"name":"01-a","prompt":"Eins"},{"name":"02-b","prompt":"Zwei","refs":["extra.png"]}]}"#.utf8)
            .write(to: root.appendingPathComponent("runde/plan.json"))
        var options = ImageOptions()
        options.plan = "runde/plan.json"
        let jobs = try ImagePlan.jobs(options, prompt: nil, cwd: root.path)
        XCTAssertEqual(jobs.map(\.name), ["01-a", "02-b"])
        XCTAssertEqual(jobs[0].prompt, "Rahmen\n\nEins")
        XCTAssertEqual(jobs[1].references.map { ($0 as NSString).lastPathComponent }, ["layout.png", "extra.png"])
        options.only = ["02-b"]
        XCTAssertEqual(try ImagePlan.jobs(options, prompt: nil, cwd: root.path).map(\.name), ["02-b"])
        options.only = ["03-c"]
        XCTAssertEqual(problems { _ = try ImagePlan.jobs(options, prompt: nil, cwd: root.path) }, ["Nicht im Plan: 03-c"])
    }

    func testEveryMistakeIsReportedBeforeTheFirstImage() throws {
        let good = try picture("gut.png")
        try Data("kein Bild".utf8).write(to: root.appendingPathComponent("text.png"))
        let found = ImagePlan.check([
            .init(name: "a", prompt: "x", references: Array(repeating: good, count: 6)),
            .init(name: "A", prompt: "x", references: [path("fehlt.png")]),
            .init(name: "../b", prompt: "x", references: [path("fehlt.png"), path("text.png")]),
            .init(name: "c", prompt: "", references: []),
        ])
        XCTAssertEqual(found.filter { $0.contains("höchstens 5 Vorlagen") }.count, 1)
        XCTAssertEqual(found.filter { $0.contains("Vorlage fehlt") }.count, 1, "Gemeinsame Vorlage nur einmal melden")
        XCTAssertEqual(found.filter { $0.contains("kein lesbares Bild") }.count, 1)
        XCTAssertTrue(found.contains("Name doppelt: A"))
        XCTAssertTrue(found.contains { $0.hasPrefix("Ungültiger Name „../b“") })
        XCTAssertTrue(found.contains("c: Beschreibung fehlt"))
        XCTAssertEqual(ImagePlan.check([.init(name: "Gut 1.2_ä-b", prompt: "x", references: [good])]), [])
        XCTAssertFalse(ImagePlan.check([]).isEmpty)
        XCTAssertFalse(ImagePlan.check((0..<25).map { .init(name: "b\($0)", prompt: "x", references: []) }).isEmpty)
    }

    func testBrokenPlanSaysWhatIsWrong() throws {
        var options = ImageOptions()
        options.plan = "p.json"
        func message(_ json: String) throws -> String {
            try Data(json.utf8).write(to: root.appendingPathComponent("p.json"))
            return problems { _ = try ImagePlan.jobs(options, prompt: nil, cwd: root.path) }.joined()
        }
        XCTAssertTrue(try message("{").contains("kein gültiges JSON"))
        XCTAssertTrue(try message(#"{"images":[{"name":"a"}]}"#).contains("Feld „prompt“ fehlt"))
        XCTAssertTrue(try message(#"{"common":"x","images":[{"name":"a","prompt":" "}]}"#).contains("a: Beschreibung fehlt"))
        options.plan = "gibtsnicht.json"
        XCTAssertTrue(problems { _ = try ImagePlan.jobs(options, prompt: nil, cwd: root.path) }.joined().contains("nicht lesbar"))
    }

    // MARK: Codex-Aufruf

    func testCallIsLeanReadOnlyAndEndsTheReferenceList() {
        let call = CodexImageCall(codexPath: "/x/codex", workspace: "/leer", codexHome: "/h")
        let args = call.arguments(.init(name: "a", prompt: "geheim", references: ["/r/1.png", "/r/2.png"]), lastMessage: "/leer/l")
        for flag in ["--ephemeral", "--ignore-user-config", "--skip-git-repo-check"] { XCTAssertTrue(args.contains(flag), flag) }
        XCTAssertEqual(args[args.firstIndex(of: "--sandbox")! + 1], "read-only")
        XCTAssertEqual(Array(args.suffix(6)), ["-i", "/r/1.png", "-i", "/r/2.png", "--", "-"])
        XCTAssertFalse(args.contains { $0.contains("geheim") }, "Der Prompt gehört auf stdin, nicht in die Prozessliste")
        let text = CodexImageCall.instruction(.init(name: "a", prompt: "Boot \"am\" See", references: ["/r/1.png"]))
        XCTAssertTrue(text.contains("Boot \"am\" See"))
        XCTAssertTrue(text.contains("angehängte Bild"))
        XCTAssertFalse(CodexImageCall.instruction(.init(name: "a", prompt: "x", references: [])).contains("Referenzbild"))
    }

    func testOnlyTheSubscriptionIsAccepted() {
        XCTAssertNil(CodexImageCall.subscriptionProblem(status: "Logged in using ChatGPT\n"))
        for other in ["Logged in using an API key - sk-…", "Not logged in", "", "etwas Neues"] {
            XCTAssertNotNil(CodexImageCall.subscriptionProblem(status: other), other)
        }
        XCTAssertTrue(CodexImageCall.billingKeys.contains("OPENAI_API_KEY"))
    }

    func testOnlyARealImageCountsAsSuccess() throws {
        let id = UUID().uuidString.lowercased()
        func turn(_ thread: String?, last: String? = "fertig", failed: String? = nil, stalled: Bool = false) -> CodexTurnResult {
            .init(exitCode: 0, threadID: thread, lastMessage: last, stderrTail: "", turnFailedMessage: failed, stalled: stalled)
        }
        guard case .failed(_, false) = CodexImageCall.outcome(turn(id), codexHome: root.path) else {
            return XCTFail("„fertig“ ohne Bild ist kein Erfolg")
        }
        let image = try picture("generated_images/\(id)/x.png")
        XCTAssertEqual(CodexImageCall.outcome(turn(id), codexHome: root.path), .image(image))
        guard case .failed = CodexImageCall.outcome(turn("../\(id)"), codexHome: root.path) else { return XCTFail("Kein Pfad aus der Antwort") }
        guard case .failed(_, true) = CodexImageCall.outcome(turn(nil, last: nil, failed: "You've hit your usage limit."), codexHome: root.path)
        else { return XCTFail("Limit nicht wiederholen") }
        XCTAssertEqual(CodexImageCall.outcome(turn(nil, last: "FEHLER: abgelehnt"), codexHome: root.path), .failed("abgelehnt", final: false))
        guard case .failed(_, false) = CodexImageCall.outcome(turn(nil, stalled: true), codexHome: root.path) else { return XCTFail() }
    }

    /// Ein falsches `codex` als Skript: prüft Argumente, stdin, Umgebung und Fundort über den echten Prozessweg.
    func testWholeCallWithAFakeCodex() async throws {
        let source = try picture("vorlage.png"), id = UUID().uuidString.lowercased()
        let script = """
        #!/bin/sh
        printf '%s\\n' "$@" > '\(path("args"))'; cat > '\(path("stdin"))'
        [ -n "$OPENAI_API_KEY$CODEX_API_KEY" ] && echo ja > '\(path("schluessel"))'
        mkdir -p '\(path("home/generated_images/\(id)"))'; cp '\(source)' '\(path("home/generated_images/\(id)/neu.png"))'
        echo '{"type":"thread.started","thread_id":"\(id)"}'; echo '{"type":"turn.completed"}'
        """
        try Data(script.utf8).write(to: root.appendingPathComponent("codex"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path("codex"))
        try FileManager.default.createDirectory(atPath: path("leer"), withIntermediateDirectories: true)
        let call = CodexImageCall(codexPath: path("codex"), workspace: path("leer"), codexHome: path("home"))
        let outcome = await call.generate(.init(name: "a", prompt: "Zeile 1\nZeile „2“", references: [source]))
        XCTAssertEqual(outcome, .image(path("home/generated_images/\(id)/neu.png")))
        XCTAssertTrue(try String(contentsOfFile: path("stdin"), encoding: .utf8).contains("Zeile 1\nZeile „2“"))
        XCTAssertTrue(try String(contentsOfFile: path("args"), encoding: .utf8).hasSuffix("\(source)\n--\n-\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("schluessel")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path("leer")), [])
    }

    // MARK: GPT-Backend

    func testDirectRequestCarriesPromptAndEmbeddedReferences() throws {
        func body(_ request: URLRequest) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        let plain = try ImageProxyCall.request(.init(name: "a", prompt: "Boot „am“ See", references: []), port: 4711)
        XCTAssertEqual(plain.url?.absoluteString, "http://127.0.0.1:4711/v1/images/generations")
        XCTAssertEqual(try body(plain)["prompt"] as? String, "Boot „am“ See")
        XCTAssertNil(try body(plain)["images"])
        let file = try picture("v.png")
        let edit = try ImageProxyCall.request(.init(name: "a", prompt: "x", references: [file, file]), port: 4711)
        XCTAssertEqual(edit.url?.path, "/v1/images/edits")
        let images = try XCTUnwrap(try body(edit)["images"] as? [[String: String]])
        XCTAssertEqual(images.count, 2)
        XCTAssertEqual(images[0]["image_url"], "data:image/png;base64," + (try Data(contentsOf: URL(fileURLWithPath: file)).base64EncodedString()))
        XCTAssertThrowsError(try ImageProxyCall.request(.init(name: "a", prompt: "x", references: [path("weg.png")]), port: 1))
        XCTAssertEqual(ImageProxyCall.mediaType(Data([0xFF, 0xD8, 0xFF, 0])), "image/jpeg")
        XCTAssertEqual(ImageProxyCall.mediaType(Data("RIFFxxxxWEBP".utf8)), "image/webp")
    }

    func testDirectAnswers() throws {
        let picture = try Data(contentsOf: URL(fileURLWithPath: picture("p.png")))
        func outcome(_ status: Int, _ json: Any) throws -> ImageAttempt {
            ImageProxyCall.outcome(try JSONSerialization.data(withJSONObject: json), status: status, folder: root.path)
        }
        guard case .image(let stored) = try outcome(200, ["data": [["b64_json": picture.base64EncodedString()]]]) else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: stored)), picture)
        XCTAssertTrue(stored.hasSuffix(".png"))
        for (status, final) in [(429, true), (401, true), (400, true), (502, false), (404, false)] {
            guard case .failed(let text, let isFinal) = try outcome(status, ["error": ["message": "Grund"]]) else { return XCTFail() }
            XCTAssertEqual(isFinal, final, "\(status)")
            XCTAssertTrue(text.contains("Grund"))
        }
        XCTAssertEqual(try outcome(200, ["data": []]), .failed("Antwort ohne Bild", final: false))
        XCTAssertEqual(ImageProxyCall.outcome(Data("x".utf8), status: 200, folder: root.path), .failed("Antwort ohne Bild", final: false))
    }

    func testLoginLifetimeIsReadFromTheStatus() {
        XCTAssertEqual(ImageProxySetup.remaining("Account: x\nExpires: 2026-12-29T02:47:54.629Z (in 615031s)\n"), 615_031)
        XCTAssertNil(ImageProxySetup.remaining("Expires: abgelaufen"))
        XCTAssertGreaterThan(ImageProxySetup.minimumLifetime, 300, "Der Proxy erneuert fünf Minuten vor Ablauf")
    }

    /// Ein kleiner Server statt des Proxys: Umgebung, höchstens zwei Bilder je
    /// Instanz und das Ende mit der Leitung.
    func testPoolStartsEnoughInstancesLimitsEachAndStopsThem() async throws {
        let picture = try Data(contentsOf: URL(fileURLWithPath: picture("p.png"))).base64EncodedString()
        let server = """
        #!/usr/bin/python3
        import http.server,json,os,sys,threading,time
        port=int(sys.argv[sys.argv.index('--port')+1]); open(os.environ['ORT']+'/pid-%d'%port,'w').write(str(os.getpid()))
        lock=threading.Lock(); running=0
        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self,*a): pass
            def answer(self,code,body):
                b=json.dumps(body).encode(); self.send_response(code); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b)
            def do_GET(self): self.answer(200,{'ok':True})
            def do_POST(self):
                global running
                self.rfile.read(int(self.headers['Content-Length']))
                with lock: running+=1; now=running
                time.sleep(.15)
                with lock: running-=1
                ok=now<=2 and os.environ.get('CCP_CODEX_IMAGES_API')=='1'
                self.answer(200,{'data':[{'b64_json':'\(picture)'}]}) if ok else self.answer(429,{'error':{'message':'voll'}})
        http.server.ThreadingHTTPServer(('127.0.0.1',port),H).serve_forever()
        """
        try Data(server.utf8).write(to: root.appendingPathComponent("proxy"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path("proxy"))
        let environment = ["PATH": "/usr/bin:/bin", "ORT": root.path]
        let started = await ImageProxyPool.start(binary: path("proxy"), environment: environment, parallel: 3, timeout: 20)
        let pool = try XCTUnwrap(started)
        let call = ImageProxyCall(pool: pool, folder: root.path)
        let results = await ImageBatch(parallel: 8, generate: { await call.generate($0) }, store: { source, _ in source })
            .run((1...8).map { .init(name: "b\($0)", prompt: "x", references: []) })
        XCTAssertEqual(results.compactMap(\.path).count, 8, results.compactMap(\.error).joined(separator: ", "))
        let pids = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("pid-") }
            .compactMap { Int32(try String(contentsOfFile: path($0), encoding: .utf8)) }
        XCTAssertEqual(pids.count, 2)
        XCTAssertTrue(pids.allSatisfy { kill($0, 0) == 0 })
        pool.stop()
        for _ in 0..<100 where pids.contains(where: { kill($0, 0) == 0 }) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(pids.allSatisfy { kill($0, 0) != 0 }, "Kein Proxy darf übrig bleiben")
    }

    func testPoolGivesUpWhenNothingStarts() async {
        let pool = await ImageProxyPool.start(binary: "/usr/bin/false", environment: ["PATH": "/usr/bin:/bin"], parallel: 1, timeout: 0.4)
        XCTAssertNil(pool)
    }

    // MARK: Runde

    private actor Log {
        var calls: [String: Int] = [:], running = 0, peak = 0
        func begin(_ name: String) -> Int { calls[name, default: 0] += 1; running += 1; peak = max(peak, running); return calls[name]! }
        func end() { running -= 1 }
    }

    func testBatchKeepsOrderLimitsParallelWorkAndRetriesOnce() async {
        let log = Log()
        let batch = ImageBatch(parallel: 2, generate: { job in
            let count = await log.begin(job.name)
            try? await Task.sleep(for: .milliseconds(job.name == "a" ? 60 : 10))
            await log.end()
            switch job.name {
            case "b": return count == 1 ? .failed("kurz weg", final: false) : .image("/q/b.png")
            case "c": return .failed("nie", final: false)
            case "d": return .failed("Limit", final: true)
            default: return .image("/q/\(job.name).png")
            }
        }, store: { source, name in name == "e" ? nil : "/z/\(name).png" })
        let results = await batch.run(["a", "b", "c", "d", "e"].map { .init(name: $0, prompt: "x", references: []) })
        XCTAssertEqual(results.map(\.name), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(results.map(\.path), ["/z/a.png", "/z/b.png", nil, nil, nil])
        XCTAssertEqual(results.map(\.attempts), [1, 2, 2, 1, 1])
        XCTAssertEqual(results[2].error, "nie")
        XCTAssertNotNil(results[4].error)
        let calls = await log.calls, peak = await log.peak
        XCTAssertEqual(calls, ["a": 1, "b": 2, "c": 2, "d": 1, "e": 1])
        XCTAssertEqual(peak, 2)
        let payload = ImageCLICommand.payload(results, overview: nil, shown: 2, via: "gpt-backend")
        XCTAssertEqual(payload["ok"] as? Bool, false)
        XCTAssertEqual((payload["images"] as? [[String: Any]])?.count, 5)
    }

    func testStoreNeverOverwritesAndOverviewShowsEveryImage() throws {
        let red = try picture("q/rot.png", .red), blue = try picture("q/blau.png", .blue)
        let first = try XCTUnwrap(ImageOutput.store(red, name: "bild", folder: root.path))
        let before = try Data(contentsOf: URL(fileURLWithPath: first))
        let second = try XCTUnwrap(ImageOutput.store(blue, name: "bild", folder: root.path))
        XCTAssertEqual((second as NSString).lastPathComponent, "bild-2.png")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: first)), before)
        XCTAssertNil(ImageOutput.store(red, name: "x", folder: path("gibtsnicht")))

        let one = ImageResult(name: "Rot", path: first, seconds: 1, attempts: 1), two = ImageResult(name: "Blau", path: second, seconds: 1, attempts: 1)
        XCTAssertNil(ImageOutput.overview([one, .init(name: "fehlt", seconds: 0, attempts: 2, error: "x")], folder: root.path))
        let sheet = try XCTUnwrap(ImageOutput.overview([one, two], folder: root.path))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: URL(fileURLWithPath: sheet))))
        let left = try XCTUnwrap(rep.colorAt(x: 336, y: 190)), right = try XCTUnwrap(rep.colorAt(x: 992, y: 190))
        XCTAssertGreaterThan(left.redComponent, 0.8); XCTAssertLessThan(left.blueComponent, 0.3)
        XCTAssertGreaterThan(right.blueComponent, 0.8); XCTAssertLessThan(right.redComponent, 0.3)
        XCTAssertNotEqual(ImageOutput.overview([one, two], folder: root.path), sheet)
    }

    func testCommandIsRegisteredAndHelpNamesTheLimits() async {
        XCTAssertTrue(CLIModeDetector.recognizedCommands.contains("image"))
        XCTAssertTrue(CLIHelp.text.contains("whisperm8 image"))
        XCTAssertTrue(ImageCLICommand.help.contains("höchstens 5 je Bild"))
    }
    func testAccountInJSONNeverConfusesFallbackWithAppProfile() {
        let result = ImageCLICommand.payload([], overview: nil, shown: 0, via: "codex")
        XCTAssertTrue(result["account"] is NSNull, "Kein App-Profil für einen unabhängigen Codex-Login behaupten")
    }

    func testImageAccountUsesAppSettingsForSelectionAndProxyEnvironment() throws {
        let suite = "image-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = AppPreferences(defaults: defaults)
        let profiles = GPTAccountProfiles(homeDirectory: root, xdgConfigHome: nil)
        let folder = profiles.configDir(forProfile: "Atelier")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("Atelier".utf8).write(to: profiles.activeFileURL)
        let key = GPTAccountProfiles.configDirEnvironmentKey
        let manager = ClaudeCodeProxyManager(environmentResolver: { [key: "/demo/ignored"] })
        prefs.isGPTAccountProfilesEnabled = false
        XCTAssertNil(ImageProxySetup.configure(manager, preferences: prefs, profiles: profiles))
        XCTAssertFalse(manager.profilesEnabledResolver())
        XCTAssertNil(manager.environment(forProfile: nil)[key])
        prefs.isGPTAccountProfilesEnabled = true
        let name = ImageProxySetup.configure(manager, preferences: prefs, profiles: profiles)
        XCTAssertEqual(name, "Atelier")
        XCTAssertTrue(manager.profilesEnabledResolver())
        XCTAssertEqual(manager.environment(forProfile: name)[key], folder.path)
        for profile in ["main", "Atelier"] {
            let direct = ImageCLICommand.payload([], overview: nil, shown: 0, via: "gpt-backend", account: profile)
            XCTAssertEqual(direct["account"] as? String, profile)
            let fallback = ImageCLICommand.payload([], overview: nil, shown: 0, via: "codex", account: profile)
            XCTAssertTrue(fallback["account"] is NSNull)
        }
    }

}
