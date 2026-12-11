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

    /// Wartet. In Tests ersetzbar, damit währenddessen etwas geschehen kann.
    var wait: (TimeInterval) async -> Void = { seconds in
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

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
        let overwritten = Outcome.failed(String(localized: "Another Claude process overwrote the new login. Renew this account again."))
        // Geschrieben, aber danach nicht mehr zu lesen: ob der Login noch im
        // Eintrag steht, weiß hier niemand. „Überschrieben“ wäre geraten.
        let unchecked = Outcome.failed(String(localized: "The new login was saved, but the Keychain entry of this account could not be read afterwards to check it. Open a chat with this account; if Claude asks you to sign in, renew this account again."))

        // Eintrag lesen, dann mit dem jetzigen Profil abgleichen: der Abgleich
        // steht direkt vor dem Schreiben. `security` hat keine Frist, davor
        // läge sonst beliebig viel Zeit zwischen Prüfen und Schreiben.
        let existing: String
        switch await entryAndProfileCheck(service: service, name: name, expected: expected, staged: staged) {
        case .entryUnreadable:
            Logger.agentStore.error("claude_login_renew_existing_unreadable profile=\(name, privacy: .public)")
            return .failed(String(localized: "The current Keychain entry of this account could not be read. Nothing was changed."))
        case .profileUnreadable:
            Logger.agentStore.notice("claude_login_renew_profile_unreadable profile=\(name, privacy: .public)")
            return .failed(String(localized: "The account data of this profile could not be read after the login. Nothing was changed."))
        case .profileChanged:
            Logger.agentStore.notice("claude_login_renew_profile_changed profile=\(name, privacy: .public) stage=1")
            return .failed(String(localized: "The account of this profile changed during the login. Nothing was changed."))
        case .ready(let entry):
            existing = entry
        }
        guard let merged = Self.mergedSecret(existing: existing, staged: stagedSecret) else {
            return .failed(String(localized: "The new login has an unexpected format."))
        }

        if let failure = failure(of: write(merged, service: service, restoring: existing), profile: name, overwritten: overwritten) {
            return failure
        }
        // Der Stand, den unser Schreiben ersetzt hat — für die Rücknahme.
        var replaced = existing

        // Nachprüfen: steht nach kurzer Zeit noch unser Login im Eintrag?
        await wait(settleDelay)
        if !holdsLogin(of: stagedSecret, service: service) {
            Logger.agentStore.notice("claude_login_renew_overwritten profile=\(name, privacy: .public)")
            // Wer hat überschrieben? Ein laufender Chat desselben Kontos mit
            // seinem alten Stand: dann wird einmal neu zusammengeführt. Ein
            // neuer Login aus dem Terminal mit einem anderen Konto: dann
            // gehört der Eintrag jetzt diesem Konto, und unser Login bleibt
            // draußen — sonst wäre dessen gültiger Login weg.
            switch await entryAndProfileCheck(service: service, name: name, expected: expected, staged: staged) {
            case .entryUnreadable:
                Logger.agentStore.notice("claude_login_renew_entry_unreadable profile=\(name, privacy: .public) stage=2")
                // Nachgeschrieben wird nicht. Unser Login kann trotzdem noch
                // im Eintrag stehen: Gehört das Profil inzwischen einem
                // anderen Konto, soll er dort nicht bleiben.
                if await profileCheck(name: name, expected: expected, staged: staged) == .changed {
                    return afterAccountChange(stagedSecret, restoring: replaced, service: service, profile: name, stage: 2)
                }
                // Noch einmal nachsehen: Lässt sich der Eintrag jetzt lesen
                // und trägt etwas anderes (etwa kein JSON), ist es nicht
                // unser Login; trägt er ihn, entscheidet der letzte Abgleich.
                switch loginInEntry(stagedSecret, service: service) {
                case .ours: break
                case .other: return overwritten
                case .unreadable: return unchecked
                }
            case .profileUnreadable:
                Logger.agentStore.notice("claude_login_renew_profile_unreadable profile=\(name, privacy: .public) stage=2")
                // Ohne Abgleich wird nicht nachgeschrieben. Steht unser Login
                // doch im Eintrag (die Nachprüfung war nur am Lesen
                // gescheitert), entscheidet der letzte Abgleich unten.
                switch loginInEntry(stagedSecret, service: service) {
                case .ours: break
                case .other: return overwritten
                case .unreadable: return unchecked
                }
            case .profileChanged:
                // War die Nachprüfung nur am Lesen gescheitert, steht unser
                // Login noch im Eintrag: dann kommt er wieder heraus.
                return afterAccountChange(stagedSecret, restoring: replaced, service: service, profile: name, stage: 2)
            case .ready(let current):
                // Ein inzwischen geändertes `mcpOAuth` bleibt erhalten.
                guard let again = Self.mergedSecret(existing: current, staged: stagedSecret) else { return overwritten }
                if let failure = failure(of: write(again, service: service, restoring: current), profile: name, overwritten: overwritten) {
                    return failure
                }
                // Trägt `current` schon unseren Login (die Nachprüfung war
                // nur am Lesen gescheitert), hat dieses Schreiben nichts
                // ersetzt: zurück käme sonst unser eigener Login.
                if Self.refreshToken(in: current) != Self.refreshToken(in: stagedSecret) {
                    replaced = current
                }
                // Auch dieses Schreiben kann einen halb geschriebenen Login
                // aus dem Terminal getroffen haben: dieselbe Wartezeit, bevor
                // unten das Profil ein letztes Mal abgeglichen wird.
                await wait(settleDelay)
                let login = loginInEntry(stagedSecret, service: service)
                if login != .ours {
                    if await profileCheck(name: name, expected: expected, staged: staged) == .changed {
                        return afterAccountChange(stagedSecret, restoring: replaced, service: service, profile: name, stage: 2)
                    }
                    return login == .unreadable ? unchecked : overwritten
                }
            }
        }

        // Unser Login steht im Eintrag. Gehört das Profil noch demselben Konto?
        // Ein Login aus dem Terminal kann seinen Eintrag schon geschrieben
        // haben, als die Kontodaten des Profils noch das alte Konto nannten:
        // dann passte der Abgleich oben, und unser Login hat den des anderen
        // Kontos ersetzt. Der steckt in `replaced` und kommt zurück.
        var last = await profileCheck(name: name, expected: expected, staged: staged)
        if last == .unreadable {
            // „Nicht lesbar“ heißt auch: Die Kontodaten nennen gerade kein
            // Konto. Leert ein Login aus dem Terminal sie, bevor er das neue
            // Konto einträgt, ist das genau der Moment, um den es hier geht.
            // Deshalb einmal die volle Wartezeit, dann beides noch einmal:
            // das Profil und der Eintrag.
            Logger.agentStore.notice("claude_login_renew_profile_unreadable profile=\(name, privacy: .public) stage=3")
            await wait(settleDelay)
            last = await profileCheck(name: name, expected: expected, staged: staged)
            if last != .changed {
                switch loginInEntry(stagedSecret, service: service) {
                case .ours: break
                case .other: return overwritten
                case .unreadable: return unchecked
                }
            }
        }
        switch last {
        case .matches:
            break
        case .unreadable:
            // Auch nach der Wartezeit kein Hinweis auf ein anderes Konto; der
            // Abgleich vor dem Schreiben passte, und unser Login steht im Eintrag.
            Logger.agentStore.notice("claude_login_renew_profile_still_unreadable profile=\(name, privacy: .public)")
        case .changed:
            return afterAccountChange(stagedSecret, restoring: replaced, service: service, profile: name, stage: 3)
        }

        let endsAt = ClaudeLoginExpiry.parse(secret: merged)?.endsAt
        Logger.agentStore.notice("claude_login_renewed profile=\(name, privacy: .public)")
        return .renewed(endsAt: endsAt)
    }

    /// Der Fehlertext zu einem gescheiterten Schreiben; `nil`, wenn geschrieben wurde.
    private func failure(of result: WriteResult, profile name: String, overwritten: Outcome) -> Outcome? {
        switch result {
        case .written:
            return nil
        case .overtaken:
            Logger.agentStore.notice("claude_login_renew_overwritten profile=\(name, privacy: .public) stage=write")
            return overwritten
        case .failed(let status):
            Logger.agentStore.error("claude_login_renew_keychain_failed profile=\(name, privacy: .public) status=\(status)")
            return .failed(String(localized: "Could not save the new login to the Keychain (status \(Int(status)))."))
        case .uncertain(let status):
            Logger.agentStore.error("claude_login_renew_keychain_uncertain profile=\(name, privacy: .public) status=\(status)")
            return .failed(String(localized: "Could not save the new login to the Keychain (status \(Int(status))), and the entry may be damaged. Open a chat with this account; if Claude asks you to sign in, log in there (/login)."))
        }
    }

    /// Das Profil gehört nicht mehr dem Konto des frischen Logins. Steht der
    /// noch im Eintrag, kommt er wieder heraus; steht dort schon ein anderer,
    /// bleibt der, wie er ist.
    private func afterAccountChange(
        _ stagedSecret: String, restoring replaced: String, service: String, profile name: String, stage: Int
    ) -> Outcome {
        let result = takeBack(stagedSecret, restoring: replaced, service: service)
        Logger.agentStore.notice("claude_login_renew_profile_changed profile=\(name, privacy: .public) stage=\(stage) takeback=\(String(describing: result), privacy: .public)")
        switch result {
        case .takenBack:
            return .failed(String(localized: "The account of this profile changed while the new login was being saved. The new login was removed again. Open a chat with this account; if Claude asks you to sign in, log in there (/login)."))
        case .notOurs:
            return .failed(String(localized: "The account of this profile changed while the new login was being saved. The login now in the profile was left in place."))
        case .failed:
            return .failed(String(localized: "The account of this profile changed while the new login was being saved, and the new login could not be removed again. Open a chat with this account and log in there again (/login)."))
        }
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
    private func profileState(name: String, expected: Identity, staged: Identity) -> ProfileCheck {
        guard let current = Self.identity(inClaudeJSON: profiles.claudeJSONURL(forProfile: name)) else {
            return .unreadable
        }
        return expected.matches(current) && current.matches(staged) ? .matches : .changed
    }

    /// Wie `profileState`, mit einem zweiten Leseversuch: Laufende Chats
    /// schreiben die Kontodaten oft, und ein halb geschriebener Stand soll
    /// nicht die ganze Anmeldung im Browser kosten.
    private func profileCheck(name: String, expected: Identity, staged: Identity) async -> ProfileCheck {
        let first = profileState(name: name, expected: expected, staged: staged)
        guard first == .unreadable, profileReadRetryDelay > 0 else { return first }
        await wait(profileReadRetryDelay)
        return profileState(name: name, expected: expected, staged: staged)
    }

    private enum EntryAndProfile {
        /// Der Eintrag des Profils lässt sich nicht verlässlich lesen.
        case entryUnreadable
        case profileUnreadable
        case profileChanged
        /// Das Profil passt; der Eintrag, wie er direkt davor gelesen wurde.
        case ready(String)
    }

    /// Liest den Eintrag des Profils und gleicht direkt danach das Profil ab.
    /// Gilt vor JEDEM Schreiben in den Eintrag, auch vor dem Nachschreiben.
    ///
    /// Musste der Abgleich warten (zweiter Leseversuch), wird der Eintrag
    /// danach neu gelesen: sonst ginge verloren, was in der Wartezeit
    /// dazukam, etwa ein MCP-Login.
    ///
    /// Ein Rest bleibt: Die App hält dabei Claudes Lock nicht, zwischen diesem
    /// Abgleich und dem Schreiben kann sich noch jemand anmelden.
    private func entryAndProfileCheck(
        service: String, name: String, expected: Identity, staged: Identity
    ) async -> EntryAndProfile {
        guard var entry = readExistingSecret(service: service) else { return .entryUnreadable }
        var check = profileState(name: name, expected: expected, staged: staged)
        if check == .unreadable, profileReadRetryDelay > 0 {
            await wait(profileReadRetryDelay)
            guard let again = readExistingSecret(service: service) else { return .entryUnreadable }
            entry = again
            check = profileState(name: name, expected: expected, staged: staged)
        }
        switch check {
        case .matches: return .ready(entry)
        case .unreadable: return .profileUnreadable
        case .changed: return .profileChanged
        }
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
        /// Nicht geschrieben; im Eintrag steht der vorherige Stand, oder es
        /// gibt keinen Eintrag.
        case failed(Int32)
        /// Nicht geschrieben, und der Eintrag ist womöglich beschädigt: Er
        /// ließ sich danach nicht lesen (und blieb unangetastet), oder der
        /// vorherige Stand ließ sich nicht zurückschreiben.
        case uncertain(Int32)
        /// Ein anderer Prozess hat dazwischen einen eigenen Eintrag
        /// geschrieben. Der bleibt stehen.
        case overtaken
    }

    /// Schreibt mit Rücklesen. Scheitert das Schreiben oder weicht das
    /// Rücklesen ab (98), wird erst nachgesehen, was im Eintrag steht, und
    /// nur dann etwas angefasst, wenn es nötig und sicher ist:
    ///
    /// - Unser Secret, oder ein Eintrag mit dem Refresh-Token daraus (ein
    ///   anderer Prozess hat inzwischen nur `mcpOAuth` ergänzt): geschrieben.
    /// - Der vorherige Stand: es ist nichts zu tun.
    /// - Ein abgeschnittenes Stück unseres Secrets: verstümmelt geschrieben.
    ///   Der vorherige Stand kommt zurück; gab es keinen, wird der Eintrag
    ///   entfernt. Ein leerer Eintrag zählt nicht dazu.
    /// - Etwas anderes: ein anderer Prozess hat dazwischen geschrieben, etwa
    ///   ein neuer Login aus dem Terminal. Den vorherigen Stand
    ///   darüberzuschreiben oder den Eintrag zu löschen, nähme diesem Konto
    ///   seinen gültigen Login. Das gilt auch, wenn der Inhalt kein JSON ist:
    ///   `security` gibt Einträge mit Sonderzeichen als Hex aus.
    /// - Nicht lesbar oder gar kein Eintrag: nichts anfassen. `security`
    ///   aktualisiert den Eintrag an Ort und Stelle und löscht ihn nie; fehlt
    ///   er, hat ihn jemand anders entfernt.
    ///
    /// Ein Rest bleibt: Zwischen dem Nachsehen und dem Zurückschreiben oder
    /// Löschen kann ein anderer Prozess den Eintrag noch einmal schreiben.
    /// Das träfe dann dessen Stand.
    private func write(_ secret: String, service: String, restoring previous: String) -> WriteResult {
        let status = profiles.writeKeychainSecretVerified(
            service: service, account: profiles.keychainAccount, secret: secret)
        guard status != 0 else { return .written }

        let (readStatus, raw) = profiles.readKeychainSecret(service: service)
        if readStatus == Self.keychainItemNotFound { return .failed(status) }
        guard readStatus == 0 else { return .uncertain(status) }
        let stored = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ours = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.sameEntry(stored, ours) { return .written }
        if let token = Self.refreshToken(in: ours), Self.refreshToken(in: stored) == token { return .written }
        if Self.sameEntry(stored, previous) { return .failed(status) }
        guard !stored.isEmpty, ours.hasPrefix(stored) else { return .overtaken }

        if previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            profiles.deleteKeychainSecret(service: service)
            return .failed(status)
        }
        let restored = profiles.writeKeychainSecretVerified(
            service: service, account: profiles.keychainAccount, secret: previous)
        return restored == 0 ? .failed(status) : .uncertain(status)
    }

    /// Derselbe Inhalt? Als Text oder, falls beide JSON-Objekte sind, als
    /// Objekt: die Reihenfolge der Schlüssel sagt nichts.
    private static func sameEntry(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if left == right { return true }
        guard let leftObject = jsonObject(left), let rightObject = jsonObject(right) else { return false }
        return NSDictionary(dictionary: leftObject).isEqual(to: rightObject)
    }

    private enum TakeBack {
        /// Unser Login ist wieder heraus, der ersetzte Stand steht im Eintrag.
        case takenBack
        /// Im Eintrag steht unser Login nicht mehr; er blieb, wie er ist.
        case notOurs
        /// Der Eintrag ließ sich nicht lesen oder nicht zurückschreiben.
        case failed
    }

    /// Nimmt den frischen Login wieder aus dem Eintrag des Profils und setzt
    /// den Login zurück, den er ersetzt hat. Nur `claudeAiOauth` wird
    /// getauscht, wie beim Zusammenführen; was sonst im Eintrag steht, bleibt.
    /// Angefasst wird der Eintrag nur, wenn er jetzt unseren Login trägt.
    private func takeBack(_ stagedSecret: String, restoring previous: String, service: String) -> TakeBack {
        let (status, raw) = profiles.readKeychainSecret(service: service)
        if status == Self.keychainItemNotFound { return .notOurs }
        guard status == 0 else { return .failed }
        guard var target = Self.jsonObject(raw),
              let fresh = Self.refreshToken(in: stagedSecret),
              Self.refreshToken(in: raw) == fresh else {
            return .notOurs
        }
        target["claudeAiOauth"] = Self.jsonObject(previous)?["claudeAiOauth"]
        if target.isEmpty {
            // Vorher gab es keinen Eintrag: dann bleibt auch keiner zurück.
            profiles.deleteKeychainSecret(service: service)
            return profiles.readKeychainSecret(service: service).0 == Self.keychainItemNotFound ? .takenBack : .failed
        }
        guard let data = try? JSONSerialization.data(withJSONObject: target, options: [.withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return .failed
        }
        let written = profiles.writeKeychainSecretVerified(
            service: service, account: profiles.keychainAccount, secret: text)
        return written == 0 ? .takenBack : .failed
    }

    private enum EntryLogin {
        /// Der Eintrag trägt den Refresh-Token des frischen Logins.
        case ours
        /// Der Eintrag trägt einen anderen Login, keinen, oder er fehlt.
        case other
        /// Der Eintrag ließ sich nicht lesen.
        case unreadable
    }

    private func loginInEntry(_ stagedSecret: String, service: String) -> EntryLogin {
        let (status, raw) = profiles.readKeychainSecret(service: service)
        if status == Self.keychainItemNotFound { return .other }
        guard status == 0 else { return .unreadable }
        guard let fresh = Self.refreshToken(in: stagedSecret) else { return .other }
        return Self.refreshToken(in: raw) == fresh ? .ours : .other
    }

    /// Trägt der Eintrag den Refresh-Token des frischen Logins?
    private func holdsLogin(of stagedSecret: String, service: String) -> Bool {
        loginInEntry(stagedSecret, service: service) == .ours
    }

    /// Der Refresh-Token eines Eintrags; `nil` ohne Login oder ohne Token.
    private static func refreshToken(in secret: String) -> String? {
        guard let token = (jsonObject(secret)?["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String,
              !token.isEmpty else { return nil }
        return token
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
