import Foundation

/// Erneuert den Login eines bestehenden Claude-Kontos, ohne dass ein falsches
/// Konto im Profil landen kann.
///
/// Ablauf: `claude auth login --email <adresse>` läuft in einem leeren
/// Zwischenordner (eigenes `CLAUDE_CONFIG_DIR`, eigener Keychain-Eintrag).
/// Erst wenn dort genau das erwartete Konto angemeldet ist, wandert der neue
/// Login in den Keychain-Eintrag des Profils. Der Umweg ist nötig, weil der
/// Browser nur eine claude.ai-Sitzung kennt: Ist dort ein anderes Konto
/// angemeldet, hätte ein Login direkt im Profil dessen noch gültigen Login
/// mit dem falschen Konto überschrieben.
///
/// Der Login wird verschoben, nie kopiert: der Zwischen-Eintrag wird danach
/// gelöscht. Vom Profil-Eintrag wird nur `claudeAiOauth` ersetzt, alles
/// andere (`mcpOAuth`) bleibt stehen.
struct ClaudeLoginRenewer {
    enum Outcome: Equatable {
        case renewed(endsAt: Date?)
        /// Im Browser war ein anderes Konto angemeldet; am Profil ist nichts geändert.
        case wrongAccount(signedInAs: String?)
        /// Richtiges Konto, aber in einer anderen Organisation angemeldet
        /// (privates Abo statt Team oder umgekehrt); am Profil ist nichts geändert.
        case wrongOrganization(signedInAs: String?)
        /// Richtiges Konto, aber der Login nennt keine Organisation, obwohl
        /// das Profil eine erwartet; am Profil ist nichts geändert.
        case organizationUnverified
        case cancelled
        case timedOut
        case claudeMissing
        /// Das Profil hat keine Kontodaten — ein erster Login läuft über das Terminal.
        case notRenewable
        case failed(String)
    }

    var profiles = ClaudeAccountProfiles()
    var commandResolver: (String) -> String? = { AgentCommandBuilder.commandPath($0) }
    var processRunner: ClaudeLoginProcessRunning = ClaudeLoginProcessRunner()
    var fileManager: FileManager = .default
    var stagingRoot: URL = defaultStagingRoot()
    var makeStagingName: () -> String = { UUID().uuidString.lowercased().prefix(8).description }
    var now: () -> Date = Date.init
    /// Zeit für Mail-Link und Bestätigung im Browser.
    var timeout: TimeInterval = ClaudeLoginRenewer.defaultTimeout

    static let defaultTimeout: TimeInterval = 10 * 60
    /// Wartezeit, bevor der geschriebene Login nachgeprüft wird. Ein laufender
    /// Chat desselben Kontos, der genau in diesem Moment sein Token erneuert,
    /// könnte den neuen Login mit dem alten überschreiben.
    var settleDelay: TimeInterval = 1.5
    /// Lassen sich die Kontodaten des Profils beim Abgleich nicht lesen, wird
    /// nach dieser Zeit einmal neu gelesen.
    var profileReadRetryDelay: TimeInterval = 0.2

    /// `security find-generic-password` meldet einen fehlenden Eintrag so.
    static let keychainItemNotFound: Int32 = 44

    /// Liegengebliebene Zwischenordner (Absturz mitten im Login) räumt der
    /// nächste Lauf ab diesem Alter weg.
    static let staleStagingAge: TimeInterval = 30 * 60

    static func defaultStagingRoot() -> URL {
        AppInstance.applicationSupport
            .appendingPathComponent("WhisperM8", isDirectory: true)
            .appendingPathComponent("claude-login-staging", isDirectory: true)
    }

    /// Konto, das der Login treffen muss — aus der `.claude.json` des Profils.
    struct Identity: Equatable {
        var email: String
        var accountUUID: String?
        var organizationUUID: String?
        var organizationName: String?

        /// Gleiche Person in gleicher Organisation? Dieselbe Adresse kann zu
        /// mehreren Organisationen gehören (privates Abo und Team); der Login
        /// muss beide treffen.
        func matches(_ other: Identity) -> Bool {
            mismatch(with: other) == nil
        }

        enum Mismatch: Equatable {
            case account
            /// Gleiche Person, andere Organisation.
            case organization
            /// Gleiche Person, aber `other` nennt keine Organisation, obwohl
            /// hier eine erwartet wird — der Abgleich ist nicht möglich.
            case organizationUnknown
        }

        /// Worin sich `other` unterscheidet; `nil`, wenn es dasselbe Konto ist.
        ///
        /// Erwartet dieses Konto eine Organisation und `other` nennt keine, ist
        /// das kein Treffer: die CLI darf das Feld weglassen, und ein Login in
        /// der anderen Organisation derselben Person käme sonst ungeprüft durch.
        /// Kennt dieses Konto selbst keine Organisation, gibt es nichts zu
        /// vergleichen.
        func mismatch(with other: Identity) -> Mismatch? {
            if let mine = accountUUID, let theirs = other.accountUUID {
                guard mine == theirs else { return .account }
            } else {
                guard email.caseInsensitiveCompare(other.email) == .orderedSame else { return .account }
            }
            if let mine = organizationUUID {
                guard let theirs = other.organizationUUID else { return .organizationUnknown }
                if mine != theirs { return .organization }
            }
            return nil
        }

        var displayText: String {
            guard let organizationName, !organizationName.isEmpty,
                  !organizationName.hasSuffix("'s Organization"),
                  !organizationName.hasSuffix("’s Organization") else { return email }
            return "\(email) · \(organizationName)"
        }
    }

    static func identity(inClaudeJSON url: URL) -> Identity? {
        guard let account = ClaudeAccountProfiles.readJSONObject(at: url)?["oauthAccount"] as? [String: Any],
              let email = account["emailAddress"] as? String, !email.isEmpty else {
            return nil
        }
        // Eine leere Kennung ist keine: sonst gälte „“ gegen eine echte als
        // andere Organisation, und das Konto ließe sich nie erneuern.
        func nonEmpty(_ key: String) -> String? {
            guard let value = account[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        return Identity(
            email: email,
            accountUUID: nonEmpty("accountUuid"),
            organizationUUID: nonEmpty("organizationUuid"),
            organizationName: account["organizationName"] as? String
        )
    }

    func renew(
        profileNamed name: String,
        control: ClaudeLoginProcessControl,
        onLoginURL: @escaping @Sendable (URL) -> Void
    ) async -> Outcome {
        guard let expected = Self.identity(inClaudeJSON: profiles.claudeJSONURL(forProfile: name)) else {
            return .notRenewable
        }
        guard let claude = commandResolver("claude") else { return .claudeMissing }

        removeStaleStaging()
        let stagingDir = stagingRoot.appendingPathComponent(makeStagingName(), isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: stagingDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return .failed(error.localizedDescription)
        }
        defer { discardStaging(stagingDir) }

        let result = await processRunner.run(
            executable: claude,
            arguments: ["auth", "login", "--claudeai", "--email", expected.email],
            environmentOverrides: ["CLAUDE_CONFIG_DIR": stagingDir.path],
            workingDirectory: stagingDir.path,
            timeout: timeout,
            control: control,
            onLoginURL: onLoginURL
        )
        switch result.end {
        case .cancelled:
            return .cancelled
        case .timedOut:
            return .timedOut
        case .launchFailed(let detail):
            return .failed(detail)
        case .exited:
            guard result.exitCode == 0 else {
                Logger.agentStore.warning("claude_login_renew_cli_failed profile=\(name, privacy: .public) exit=\(result.exitCode)")
                return .failed(Self.failureText(fromOutput: result.output, exitCode: result.exitCode))
            }
        }

        // Wer ist im Zwischenordner angemeldet? Ohne diese Auskunft wird nichts übernommen.
        let stagedJSON = stagingDir.appendingPathComponent(".claude.json", isDirectory: false)
        guard let staged = Self.identity(inClaudeJSON: stagedJSON) else {
            return .failed(String(localized: "The login finished, but the account could not be verified."))
        }
        switch expected.mismatch(with: staged) {
        case .account:
            Logger.agentStore.notice("claude_login_renew_wrong_account profile=\(name, privacy: .public)")
            return .wrongAccount(signedInAs: staged.displayText)
        case .organization:
            Logger.agentStore.notice("claude_login_renew_wrong_organization profile=\(name, privacy: .public)")
            return .wrongOrganization(signedInAs: staged.displayText)
        case .organizationUnknown:
            Logger.agentStore.notice("claude_login_renew_organization_unknown profile=\(name, privacy: .public)")
            return .organizationUnverified
        case nil:
            break
        }
        guard let stagedSecret = readStagedSecret(stagingDir: stagingDir) else {
            return .failed(String(localized: "The login finished, but its credentials were not found."))
        }

        let service = profiles.keychainService(forProfile: name)
        guard let existing = readExistingSecret(service: service) else {
            Logger.agentStore.error("claude_login_renew_existing_unreadable profile=\(name, privacy: .public)")
            return .failed(String(localized: "The current Keychain entry of this account could not be read. Nothing was changed."))
        }
        // Der Abgleich mit dem jetzigen Profil steht direkt vor dem Schreiben,
        // hinter dem Lesen des Eintrags: `security` hat keine Frist, davor
        // läge sonst beliebig viel Zeit zwischen Prüfen und Schreiben.
        switch await profileCheck(name: name, expected: expected, staged: staged) {
        case .matches:
            break
        case .unreadable:
            Logger.agentStore.notice("claude_login_renew_profile_unreadable profile=\(name, privacy: .public)")
            return .failed(String(localized: "The account data of this profile could not be read after the login. Nothing was changed."))
        case .changed:
            Logger.agentStore.notice("claude_login_renew_profile_changed profile=\(name, privacy: .public) stage=1")
            return .failed(String(localized: "The account of this profile changed during the login. Nothing was changed."))
        }
        guard let merged = Self.mergedSecret(existing: existing, staged: stagedSecret) else {
            return .failed(String(localized: "The new login has an unexpected format."))
        }

        let overwritten = Outcome.failed(String(localized: "Another Claude process overwrote the new login. Renew this account again."))
        switch write(merged, service: service, restoring: existing) {
        case .written:
            break
        case .overtaken:
            Logger.agentStore.notice("claude_login_renew_overwritten profile=\(name, privacy: .public) stage=write")
            return overwritten
        case .failed(let writeStatus):
            Logger.agentStore.error("claude_login_renew_keychain_failed profile=\(name, privacy: .public) status=\(writeStatus)")
            return .failed(String(localized: "Could not save the new login to the Keychain (status \(Int(writeStatus)))."))
        }

        // Nachprüfen: steht nach kurzer Zeit noch unser Login im Eintrag?
        if settleDelay > 0 {
            try? await Task.sleep(nanoseconds: UInt64(settleDelay * 1_000_000_000))
        }
        if !holdsLogin(of: stagedSecret, service: service) {
            Logger.agentStore.notice("claude_login_renew_overwritten profile=\(name, privacy: .public)")
            guard let current = readExistingSecret(service: service) else { return overwritten }
            // Wer hat überschrieben? Ein laufender Chat desselben Kontos mit
            // seinem alten Stand: dann wird einmal neu zusammengeführt. Ein
            // neuer Login aus dem Terminal mit einem anderen Konto: dann
            // gehört der Eintrag jetzt diesem Konto, und unser Login bleibt
            // draußen — sonst wäre dessen gültiger Login weg.
            switch await profileCheck(name: name, expected: expected, staged: staged) {
            case .matches:
                break
            case .unreadable:
                Logger.agentStore.notice("claude_login_renew_profile_unreadable profile=\(name, privacy: .public)")
                return overwritten
            case .changed:
                Logger.agentStore.notice("claude_login_renew_profile_changed profile=\(name, privacy: .public) stage=2")
                return .failed(String(localized: "The account of this profile changed while the new login was being saved. The login now in the profile was left in place."))
            }
            // Ein inzwischen geändertes `mcpOAuth` bleibt erhalten.
            guard let again = Self.mergedSecret(existing: current, staged: stagedSecret),
                  write(again, service: service, restoring: current) == .written,
                  holdsLogin(of: stagedSecret, service: service) else {
                return overwritten
            }
        }

        let endsAt = ClaudeLoginExpiry.parse(secret: merged)?.endsAt
        Logger.agentStore.notice("claude_login_renewed profile=\(name, privacy: .public)")
        return .renewed(endsAt: endsAt)
    }

    private enum ProfileCheck {
        case matches
        /// Die Kontodaten des Profils lassen sich gerade nicht lesen.
        case unreadable
        /// Das Profil gehört inzwischen einem anderen Konto oder einer anderen
        /// Organisation, oder es nennt seine Organisation nicht mehr.
        case changed
    }

    /// Passt der frische Login zum Profil, wie es JETZT ist? Der Login kann
    /// bis zu zehn Minuten gedauert haben. Wurde das Profil in der Zeit auf
    /// ein anderes Konto umgestellt (Terminal-/login, „Zum Hauptkonto
    /// machen“), gehört der neue Login nicht mehr hierher. Auch der frische
    /// Login muss zum jetzigen Stand passen: ein Profil, das erst während des
    /// Logins eine Organisation bekam, hat sie am Anfang noch nicht verglichen.
    ///
    /// Gilt vor JEDEM Schreiben in den Eintrag des Profils, auch vor dem
    /// Nachschreiben. Ein Rest bleibt: Die App hält dabei Claudes Lock nicht,
    /// zwischen diesem Abgleich und dem Schreiben kann sich noch jemand anmelden.
    private func profileCheck(name: String, expected: Identity, staged: Identity) async -> ProfileCheck {
        let url = profiles.claudeJSONURL(forProfile: name)
        var current = Self.identity(inClaudeJSON: url)
        if current == nil, profileReadRetryDelay > 0 {
            // Laufende Chats schreiben diese Datei oft; ein halb geschriebener
            // Stand soll nicht die ganze Anmeldung im Browser kosten.
            try? await Task.sleep(nanoseconds: UInt64(profileReadRetryDelay * 1_000_000_000))
            current = Self.identity(inClaudeJSON: url)
        }
        guard let current else { return .unreadable }
        return expected.matches(current) && current.matches(staged) ? .matches : .changed
    }

    /// Der bestehende Eintrag des Profils: `""`, wenn es keinen gibt, `nil`,
    /// wenn er sich nicht verlässlich lesen lässt. Im zweiten Fall wird nichts
    /// geschrieben — sonst gingen die MCP-Logins des Kontos verloren, die im
    /// selben Eintrag liegen.
    private func readExistingSecret(service: String) -> String? {
        let (status, raw) = profiles.readKeychainSecret(service: service)
        if status == Self.keychainItemNotFound { return "" }
        guard status == 0 else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }
        return Self.jsonObject(text) == nil ? nil : text
    }

    private enum WriteResult: Equatable {
        case written
        /// Nicht geschrieben; der vorherige Stand steht wieder im Eintrag.
        case failed(Int32)
        /// Ein anderer Prozess hat dazwischen einen vollständigen Eintrag
        /// geschrieben. Der bleibt stehen.
        case overtaken
    }

    /// Schreibt mit Rücklesen. Scheitert es, kommt der vorherige Stand zurück;
    /// gab es keinen, wird ein abweichend geschriebener Eintrag entfernt.
    ///
    /// Weicht nur das Rücklesen ab (98), wird einmal nachgesehen, was im
    /// Eintrag steht. Unser Secret: das Rücklesen ist bloß gescheitert. Der
    /// vorherige Stand: es ist nichts zu tun. Ein anderer vollständiger
    /// Eintrag: ein anderer Prozess hat zwischen Schreiben und Rücklesen
    /// geschrieben, etwa ein neuer Login aus dem Terminal. Den vorherigen
    /// Stand darüberzuschreiben oder den Eintrag zu löschen, nähme diesem
    /// Konto seinen gültigen Login.
    private func write(_ secret: String, service: String, restoring previous: String) -> WriteResult {
        let status = profiles.writeKeychainSecretVerified(
            service: service, account: profiles.keychainAccount, secret: secret)
        guard status != 0 else { return .written }
        if status == 98 {
            let (readStatus, raw) = profiles.readKeychainSecret(service: service)
            let stored = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if readStatus == 0, !stored.isEmpty {
                if stored == secret.trimmingCharacters(in: .whitespacesAndNewlines) { return .written }
                if stored == previous.trimmingCharacters(in: .whitespacesAndNewlines) { return .failed(status) }
                if Self.jsonObject(stored)?["claudeAiOauth"] is [String: Any] { return .overtaken }
            }
        }
        if !previous.isEmpty {
            _ = profiles.writeKeychainSecretVerified(
                service: service, account: profiles.keychainAccount, secret: previous)
        } else if status == 98 {
            profiles.deleteKeychainSecret(service: service)
        }
        return .failed(status)
    }

    /// Trägt der Eintrag den Refresh-Token des frischen Logins?
    private func holdsLogin(of stagedSecret: String, service: String) -> Bool {
        let (status, raw) = profiles.readKeychainSecret(service: service)
        guard status == 0,
              let stored = (Self.jsonObject(raw)?["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String,
              let fresh = (Self.jsonObject(stagedSecret)?["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String else {
            return false
        }
        return stored == fresh
    }

    // MARK: - Zusammenführen

    /// Setzt das `claudeAiOauth` des frischen Logins in den bestehenden
    /// Eintrag des Profils. `nil`, wenn der frische Login keine brauchbaren
    /// Tokens trägt oder der bestehende Eintrag kein JSON-Objekt ist — dann
    /// wird nichts geschrieben. Ein leerer `existing` heißt: es gab keinen.
    static func mergedSecret(existing: String, staged: String) -> String? {
        guard let stagedObject = jsonObject(staged),
              let oauth = stagedObject["claudeAiOauth"] as? [String: Any],
              let access = oauth["accessToken"] as? String, !access.isEmpty,
              let refresh = oauth["refreshToken"] as? String, !refresh.isEmpty else {
            return nil
        }
        var target: [String: Any] = [:]
        if !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = jsonObject(existing) else { return nil }
            target = parsed
        }
        target["claudeAiOauth"] = oauth
        guard let data = try? JSONSerialization.data(withJSONObject: target, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Letzte Zeile der CLI-Ausgabe, ohne Login-Adresse und Steuerzeichen.
    static func failureText(fromOutput output: String, exitCode: Int32) -> String {
        guard let last = ClaudeLoginProcessRunner.readableLines(in: output).last else {
            return String(localized: "The Claude CLI ended the login (exit \(Int(exitCode))).")
        }
        return last
    }

    // MARK: - Zwischenordner

    /// Das Secret des Zwischen-Logins: Keychain-Eintrag des Zwischenordners,
    /// sonst die Datei, die Claude schreibt, wenn der Keychain den Eintrag ablehnt.
    private func readStagedSecret(stagingDir: URL) -> String? {
        let service = ClaudeAccountProfiles.keychainService(forConfigDirPath: stagingDir.path)
        let (status, secret) = profiles.readKeychainSecret(service: service)
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 0, !trimmed.isEmpty { return trimmed }
        let file = stagingDir.appendingPathComponent(".credentials.json", isDirectory: false)
        guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else { return nil }
        let fileText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return fileText.isEmpty ? nil : fileText
    }

    /// Entfernt Zwischenordner und Zwischen-Eintrag. Nur lokal löschen, nicht
    /// bei Anthropic abmelden: nach einer Übernahme gehört der Login dem Profil.
    private func discardStaging(_ stagingDir: URL) {
        profiles.deleteKeychainSecret(service: ClaudeAccountProfiles.keychainService(forConfigDirPath: stagingDir.path))
        try? fileManager.removeItem(at: stagingDir)
        // Claudes Lock-Ordner liegt als Geschwister neben dem Config-Dir.
        try? fileManager.removeItem(at: stagingDir.appendingPathExtension("lock"))
    }

    /// Räumt liegengebliebene Zwischenordner samt Zwischen-Eintrag weg. Beim
    /// App-Start mit `olderThan: 0`: dann kann kein Login mehr dazugehören.
    func removeStaleStaging(olderThan age: TimeInterval = ClaudeLoginRenewer.staleStagingAge) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: stagingRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for entry in entries where entry.pathExtension != "lock" {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard now().timeIntervalSince(modified) >= age else { continue }
            // Pfad wie beim Login bilden (Wurzel + Name): der Name des
            // Keychain-Eintrags hängt an der exakten Schreibweise, und die
            // Verzeichnisliste kann Symlinks wie /var → /private/var auflösen.
            discardStaging(stagingRoot.appendingPathComponent(entry.lastPathComponent, isDirectory: true))
        }
    }
}
