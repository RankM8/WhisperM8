// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WhisperM8",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "WhisperM8", targets: ["WhisperM8"])
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "1.16.1"),
        .package(url: "https://github.com/sindresorhus/Defaults", from: "8.0.0"),
        .package(url: "https://github.com/sindresorhus/LaunchAtLogin-Modern", from: "1.0.0"),
        // Fork von SwiftTerm v1.15.0 (Branch whisperm8-v1.15-patches, Basis-Tag
        // dd2fb8a): unveraendert unsere 2 Selection-Patches (Selektion
        // ueberlebt Streaming: feedPrepare + linefeed, feuert pro '\n'),
        // konfliktfrei von v1.14.0 rebased.
        //
        // v1.15.0 bringt drei Metal-Fixes mit, die Voraussetzung dafuer sind,
        // den GPU-Renderer ueberhaupt einzuschalten: #593 behebt einen Crash in
        // signierten .app-Bundles (Bundle.module-fatalError beim Laden der
        // Shader), #598 unbegrenztes BufferPool-Wachstum bei staendig
        // wechselndem Inhalt, dazu gehaerteter Glyph-Atlas-Overflow. Ausserdem
        // #599 (offizielle Subclass-Hooks fuer Link-/Key-Handling) und #600
        // (zeilengenaues Wheel-Scrolling).
        //
        // Dazu der Backport von Upstream #620 (5365a76): steht der Viewport
        // auch nur eine Zeile ueber dem Ende, invalidierte updateDisplay die
        // falschen Zeilen — Prompt und Statusblock von Claude Code blieben
        // stehen, bis ein Klick alles neu zeichnete.
        //
        // Dazu (2d05c3a): der PTY-Master bekommt close-on-exec. Vorher erbte
        // jeder spaeter gestartete Chat die Master aller frueheren Chats und
        // konnte deren Terminals lesen und beschreiben.
        //
        // Dazu fuer „Neustart ohne Chatverlust“ (Branch whisperm8-handover):
        // Terminal.serializeScreen() sichert Bild und Schalter so, dass ein
        // frisches Terminal nach dem Einspielen gleich aussieht und sich gleich
        // verhaelt; LocalProcess.detachForHandover()/adopt(_:) geben eine
        // laufende Leitung ab und uebernehmen sie, Ende per kqueue mit
        // Exit-Status. Das Kind schliesst vor execve alle Deskriptoren ab 3,
        // die beim Start offen waren; was ein anderer Thread erst zwischen
        // dieser Liste und dem fork oeffnet, bleibt offen (deshalb weiter
        // close-on-exec setzen). Review-Befunde 13.11.2026 in ce47a2c.
        //
        // Dazu fuer die Kitty-Tastatur (Branch whisperm8-kitty-shift): Backport
        // von Upstream 1ca2441 (ohne „alle Tasten als Code“ bleibt getippter
        // Text Text, auch wenn ein Programm Zusatzangaben zur Taste verlangt)
        // und 68c3fa5 + d721c21: mit Umschalt wird die Taste ohne Umschalt
        // gemeldet und das getippte Zeichen als Alternative (Umschalt+7 auf
        // deutscher Belegung ist 55:47, nicht 47:47:55), aber nur, wenn das
        // Programm Alternativen oder Text verlangt hat, und nie mit Control.
        // Verlangt es alle Tasten als Code ohne Text, faellt bei Umschalt oder
        // Feststelltaste die Taste der US-Belegung weg. Vorher zeigte die
        // Antigravity-CLI „7“ statt „/“.
        //
        // Upstream-PR-faehig — bei Merge zurueck auf migueldeicaza/SwiftTerm +
        // Version-Bump. Pin auf Commit fuer reproduzierbare Builds.
        .package(url: "https://github.com/GiulianoCosta71/SwiftTerm", revision: "d721c218968829f729e606b8a06b7b9cff2225cc"),
    ],
    targets: [
        // Winziges Objective-C-Target, nur damit Swift eine NSException
        // ueberleben kann. AVFoundation meldet manche Fehler nicht per
        // NSError, sondern per Exception (`installTapOnBus` bei
        // Format-Mismatch) — Swift kann die nicht fangen, jede solche
        // Exception beendet den Prozess. Ohne dieses Target laesst sich der
        // Absturz vom 01.08.2026 nicht strukturell ausschliessen, nur
        // unwahrscheinlicher machen.
        .target(
            name: "ObjCExceptionBridge",
            path: "Sources/ObjCExceptionBridge",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "WhisperM8",
            dependencies: [
                "KeyboardShortcuts",
                "Defaults",
                .product(name: "LaunchAtLogin", package: "LaunchAtLogin-Modern"),
                "SwiftTerm",
                "ObjCExceptionBridge",
            ],
            path: "WhisperM8",
            // Der String-Katalog wird vom Makefile in das App-Bundle kompiliert
            // (Bundle.main, dort sucht SwiftUI `Text("…")`), nicht als SwiftPM-Ressource.
            exclude: ["Info.plist", "WhisperM8.entitlements", "Resources/AppIcon.icns", "Localization"],
            resources: [
                .copy("Resources/whisperm8-cli-skill.md"),
                .copy("Resources/whisperm8-agent-skill.md"),
                .copy("Resources/whisperm8-chats-skill.md"),
                .copy("Resources/whisperm8-chats-skill-ref-zustellung.md"),
                .copy("Resources/whisperm8-chats-skill-ref-konten.md"),
                .copy("Resources/whisperm8-chats-skill-ref-archiv.md"),
                .copy("Resources/whisperm8-chats-skill-ref-nativer-weg.md"),
                .copy("Resources/whisperm8-chats-skill-ref-geplante-aufgaben.md"),
                .copy("Resources/whisperm8-clipboard-skill.md"),
                .copy("Resources/whisperm8-tickets-skill.md"),
                .copy("Resources/whisperm8-tickets-skill-ref-supervisor.md"),
                .copy("Resources/whisperm8-tickets-skill-ref-einrichtung.md"),
                .copy("Resources/whisperm8-image-skill.md"),
                .copy("Resources/whisperm8-jarvis-skill.md"),
                .copy("Resources/whisperm8-jarvis-skill-ref-benennung.md"),
                .copy("Resources/whisperm8-jarvis-skill-ref-workspaces.md"),
                .copy("Resources/whisperm8-jarvis-skill-ref-delegation.md"),
                .copy("Resources/whisperm8-jarvis-skill-ref-board.md"),
                .copy("Resources/whisperm8-jarvis-skill-ref-gegenlesen.md"),
                .copy("Resources/whisperm8-jarvis-skill-ref-neustart.md"),
                .copy("Resources/whisperm8-jarvis-skill-ref-betrieb.md"),
                .copy("Resources/whisperm8-jarvis-skill-ref-lernen.md"),
                .copy("Resources/whisperm8-bauen-skill.md"),
                .copy("Resources/whisperm8-pruefen-skill.md"),
                .copy("Resources/whisperm8-callout-skill.md"),
                // Gerüst des Claude-Code-Plugins `whisperm8` (Manifest, Mods,
                // Typvertrag); die Skills setzt `WhisperM8ClaudePlugin` beim
                // Ablegen aus den Skill-Ressourcen oben dazu.
                .copy("Resources/claude-plugin"),
                .copy("Resources/whisperm8-gpt-coworker-skill.md"),
                .copy("Resources/whisperm8-gpt-workflow-skill.md"),
                .copy("Resources/whisperm8-gpt-workflow-example-code-review.js"),
                .copy("Resources/whisperm8-gpt-workflow-example-docs-review.js"),
                .copy("Resources/whisperm8-agent-skill-ref-codex-cli.md"),
                .copy("Resources/whisperm8-agent-skill-ref-playwright-browser-qa.md"),
                .copy("Resources/whisperm8-agent-skill-ref-1password-cli.md"),
                .copy("Resources/whisperm8-agent-skill-ref-claude-workflows.md"),
                .copy("Resources/whisperm8-statusline.sh"),
                .copy("Resources/whisperm8-subagent-statusline.sh"),
                .process("Resources/MenuBarIcon.png"),
                .process("Resources/MenuBarIcon@2x.png"),
                .process("Resources/AppLogo.png"),
                .process("Resources/AppLogo@2x.png"),
                .process("Resources/ProviderClaude.png"),
                .process("Resources/ProviderClaude@2x.png"),
                .process("Resources/ProviderCodex.png"),
                .process("Resources/ProviderCodex@2x.png"),
            ],
            swiftSettings: [
                .unsafeFlags(["-parse-as-library"])
            ]
        ),
        .testTarget(
            name: "WhisperM8Tests",
            dependencies: ["WhisperM8"]
        )
    ]
)
