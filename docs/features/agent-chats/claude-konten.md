---
status: aktiv
updated: 2026-11-30
description: Claude-Konten in Agent Chats — Konto neuer Chats, Login-Frist und Erneuerung, Hauptkonto tauschen, gemeinsames Memory, Kontowechsel ohne Stoppen, MCP-Angleich.
---

# Claude-Konten

Mehrere Claude-Konten über eigene `CLAUDE_CONFIG_DIR`-Profile; Gegenstück für ChatGPT: [gpt-konten.md](gpt-konten.md).

## Welches Konto ein neuer Chat bekommt

Neue Claude-Chats starten im Konto, das unter Einstellungen → Konten aktiv ist (Datei `~/.claude-profiles/.active`,
fehlt sie, ist es `main`). Das gilt für die Oberfläche wie für `whisperm8 chats new`; dort wählt `--account <profil>`
ein anderes angemeldetes Konto, auch `main`. Die CLI prüft das Konto vor dem Anlegen und bricht ab, wenn es fehlt,
abgemeldet ist oder sein Login abgelaufen ist — kein stiller Rückfall auf `main`. Ausnahmen: Background-Agenten laufen
immer in `main`, ein Fork erbt das Konto der Quelle, ein Resume bleibt im Konto des Chats. Umziehen bestehender Chats
und das Ablesen des Kontos (`list`/`show --json`, Feld `account`): [agent-chats-cli.md](../agent-chats-cli.md).

## Login-Frist und Erneuerung

Seit 10.11.2026. Anlass: Mit sieben Konten musste alle paar Tage eines neu angemeldet werden.

**Warum Logins enden.** Jeder `/login` hat ein festes Enddatum von 30 Tagen. Claude Code legt es im Keychain-Eintrag als
`claudeAiOauth.refreshTokenExpiresAt` ab. Das laufende Erneuern des Access-Tokens (etwa alle acht Stunden) verschiebt das
Datum nicht, nur ein neuer Browser-Login. Ist die Frist um, leert die CLI beide Tokens und vermerkt `loginEnded: "time_limit"`
(gemessen an Claude Code 2.1.322). Das Limit sitzt bei Anthropic; es lässt sich weder verlängern noch umgehen. Der einzige
offizielle Ausweg ist `claude setup-token` (ein Jahr gültig, kann aber nur Modell-Anfragen: kein Remote Control, keine
claude.ai-Connectoren, keine Live-Limits). Den nutzt WhisperM8 nicht.

**Anzeige und Vorwarnung.** `ClaudeLoginExpiry` liest Frist und Zustand aus dem Keychain-Secret. Der `ClaudeLoginExpiryStore`
prüft beim App-Start und danach stündlich alle Konten mit Kontodaten (ein `security`-Aufruf je Konto, abseits des Main Threads)
und hält das Ergebnis für die Oberfläche bereit; Ansichten lesen nie selbst den Keychain. Sichtbar wird die Frist an drei Stellen:

- Konten-Seite: unter jedem Konto steht, bis wann der Login gilt. Ab sieben Tagen Rest wird die Zeile farbig.
- Seitenleiste: Punkt am Claude-Symbol, sobald ein Login in drei Tagen endet oder beendet ist. Das Usage-Popover nennt die
  betroffenen Konten und führt zur Konten-Seite.
- Mitteilung: einmal je Frist, wenn ein Login in drei Tagen endet, und einmal, wenn er beendet ist
  (`ClaudeLoginExpiryWarningPlanner`, Merker in `claudeLoginExpiryNotifiedMarkers`). Ein Klick öffnet die Konten-Seite.

Punkt und Mitteilung schaltet „Warn before a login ends“ auf der Konten-Seite ab (`claudeLoginExpiryWarningEnabled`); die
Frist auf der Konten-Seite bleibt immer sichtbar.

**Sammel-Erneuerung.** „Renew…“ auf der Konten-Seite öffnet einen Dialog mit allen Konten, deren Adresse bekannt ist.
Vorgewählt sind alle außer den gerade erst erneuerten, damit die Konten denselben Stichtag bekommen. Die
`ClaudeLoginRenewalSession` geht die Auswahl nacheinander durch, immer ein Konto zur Zeit, weil der Browser nur eine
claude.ai-Sitzung hat. Je Konto (`ClaudeLoginRenewer`):

1. `claude auth login --claudeai --email <adresse>` läuft ohne Terminal in einem leeren Zwischenordner unter
   `Application Support/WhisperM8/claude-login-staging/<id>/` (eigenes `CLAUDE_CONFIG_DIR`, eigener Keychain-Eintrag).
   Die CLI öffnet den Browser selbst, im zuletzt benutzten Fenster des Standard-Browsers; die Adresse ist eingetragen.
   Ist das Konto dort bei claude.ai angemeldet, genügt die Freigabe. Sonst schickt claude.ai eine Mail mit einem Link.
2. Danach wird geprüft, wer im Zwischenordner angemeldet ist (`oauthAccount` in dessen `.claude.json`): Konto und
   Organisation müssen zum Profil passen. War im Browser ein anderes Konto angemeldet, wird der Zwischen-Login verworfen,
   das Profil bleibt unverändert, und der Lauf hält an, bis im Browser das richtige Konto vorn ist. Dasselbe Konto in
   einer anderen Organisation ist ein eigener Fall mit eigenem Text: Abmelden hülfe dort nicht, auf der Anmeldeseite
   ist die andere Organisation zu wählen. Nennt der Zwischen-Login gar keine Organisation, obwohl das Profil eine
   erwartet, gilt das nicht als Treffer: Der Login wird verworfen („ließ sich nicht prüfen“), und der Sammel-Lauf hält
   an. Woran es liegt (Konto, Abfrage der Kontodaten, CLI), ist dabei offen; der Text rät, es noch einmal zu versuchen
   und sonst Claude Code zu aktualisieren oder ohne dieses Konto weiterzumachen. Eine leere Kennung zählt wie eine
   fehlende.
3. Passt das Konto, ersetzt der neue Login das `claudeAiOauth` im Keychain-Eintrag des Profils. Alles andere im Eintrag
   (`mcpOAuth`) bleibt stehen. Direkt vor dem Schreiben, nach dem Lesen des bestehenden Eintrags, wird noch einmal mit
   dem jetzigen Stand des Profils abgeglichen (der Login kann zehn Minuten gedauert haben): Das Profil muss noch
   dasselbe Konto in derselben Organisation sein wie am Anfang, und der frische Login muss zu diesem jetzigen Stand
   passen. Hat das Profil inzwischen ein anderes Konto, eine andere oder gar keine Organisation mehr, wird nichts
   geschrieben; lassen sich seine Kontodaten auch beim zweiten Versuch kurz darauf nicht lesen, ebenfalls nicht, mit
   eigenem Text. Lässt sich der bestehende
   Eintrag nicht sicher lesen (Lesefehler, kein JSON), wird nichts geschrieben: ein Lesefehler ist nicht „kein
   Eintrag“, sonst gingen die MCP-Logins verloren. Schlägt das Schreiben fehl, kommt der alte Eintrag zurück; gab
   es keinen, wird ein abweichend geschriebener gelöscht. Eine Ausnahme: Weicht nur das Rücklesen ab und steht im
   Eintrag ein anderer vollständiger Login, hat ein anderer Prozess dazwischen geschrieben. Der bleibt stehen, statt
   vom alten Stand überschrieben zu werden, und das Konto meldet „überschrieben“.
4. Nach anderthalb Sekunden wird nachgeprüft, ob der neue Login noch im Eintrag steht. Hat ein laufender Chat desselben
   Kontos in dem Moment seinen alten Stand zurückgeschrieben, wird einmal neu zusammengeführt und geschrieben. Auch
   davor steht derselbe Abgleich: Hat sich in der Zwischenzeit jemand im Terminal mit einem anderen Konto für dieses
   Profil angemeldet, bleibt dessen Login stehen, und der frische wird verworfen. Lassen sich die Kontodaten des
   Profils nicht lesen (auch nach einem zweiten Versuch kurz darauf), wird ebenfalls nicht nachgeschrieben, und das
   Konto ist noch einmal zu erneuern. Ein Rest bleibt: Die App hält beim
   Schreiben Claudes Lock nicht. Meldet sich jemand genau zwischen Abgleich und Schreiben an, oder hat ein Login seinen
   Eintrag schon geschrieben, die Kontodaten in der `.claude.json` aber noch nicht, wird das nicht erkannt.
5. Zwischen-Eintrag und Zwischenordner werden gelöscht. Der Login ist damit verschoben, nicht kopiert.

Der Umweg über den Zwischenordner ist der Kern: Ein Login direkt im Profil hätte bei falscher Browser-Sitzung dessen noch
gültigen Login mit dem falschen Konto überschrieben. Ein Login wartet höchstens zehn Minuten, die Restzeit steht im
Dialog. Dialog und Abbruch rechnen beide mit der Wanduhr, damit die Anzeige auch nach dem Ruhezustand stimmt. Reagiert
die CLI beim Abbruch nicht auf SIGTERM, folgt nach drei Sekunden SIGKILL.

**Zwei Arten von Code** (seit 30.11.2026, WM8-149). „Open sign-in page again“ und „Copy link“ benutzen die
Ausweich-Adresse der CLI. Deren letzte Seite zeigt einen langen Code mit `#` in der Mitte, und nur der gehört ins
Code-Feld des Dialogs. Etwas anderes ist der kurze Bestätigungscode aus Ziffern, den claude.ai zeigt, wenn der Link aus
der Mail in einem anderen Fenster geöffnet wurde als die Anmeldung: Er gehört in den Browser-Tab, in dem die Anmeldung
begann. Der Dialog prüft die Eingabe vor dem Senden (`ClaudeLoginCodeInput`: die Regeln der CLI 2.1.332, dazu eine eigene,
kein Leerraum im Code),
lässt einen abgelehnten Code im Feld stehen und sagt, wohin er gehört. Diese Regeln hängen an der CLI-Version: Ändert
eine spätere CLI das Format des langen Codes, muss `ClaudeLoginCodeInput` nachziehen. Vorher ging jede Eingabe an die CLI, das Feld
leerte sich, die CLI lehnte mit einem Hinweis ab, den niemand sah, und wartete weiter. Hinweise der CLI erscheinen
jetzt in der Zeile des Kontos, sobald sie kommen (`ClaudeLoginProcessControl.onNotice`); Adressen der Anmeldung zeigt
und loggt die App dabei nie. Wörter, die eine Adresse, einen ihrer Parameter, einen langen Code oder ein Token tragen
könnten, werden geschwärzt (`[…]`), der Rest der Zeile bleibt stehen, damit etwa ein Netzfehler lesbar bleibt. Geprüft
wird auch die prozent-dekodierte Form eines Wortes und die ohne unsichtbare Formatzeichen; hinter einem Feldnamen wie
`code:` wird der Wert geschwärzt, auch wenn er erst im nächsten Wort steht. Drei Ausnahmen halten Fehler lesbar: ein
nackter Rechnername ohne Pfad und Parameter (`api.anthropic.com`), Fehlernamen nur aus Großbuchstaben und `_`
(`UNABLE_TO_GET_ISSUER_CERT_LOCALLY`) und hinter einem Feldnamen eine Zahl bis drei Stellen („status code: 401“). Die
kopierte Adresse wird als eigener Schreibvorgang beansprucht und landet nicht im Zwischenablage-Verlauf.

Es läuft nie mehr als ein Login, und nie einer ohne sichtbaren Dialog: Verschwindet die Konten-Seite oder wird die App
beendet, endet der laufende Login. Schließen des Dialogs fragt vorher nach, solange eine Anmeldung wartet, und sagt
dabei, dass ein dafür noch offener Browser-Tab danach nicht mehr gilt. Nach Überspringen, Stoppen oder Ablauf der Frist
steht derselbe Hinweis in der Zeile des Kontos. Liegengebliebene Zwischenordner samt Zwischen-Eintrag (Absturz mitten im Login) räumt
der App-Start weg, sonst der nächste Lauf nach 30 Minuten.

Der erste Login eines neuen Profils läuft weiter über das Terminal („Create & Log in…“), weil es dort noch keine
Kontodaten zum Abgleich gibt.

**Grenzen.** Laufende Chats behalten ihren alten Token im Speicher und lesen den neuen Eintrag, sobald sie das nächste Mal
erneuern; ob Claude dabei in jedem Fall ohne Neustart weiterläuft, ist nicht gemessen. Die Übernahme läuft ohne Claudes
eigenes Lock (`<config-dir>.lock`); die Nachprüfung in Schritt 4 fängt den wahrscheinlichsten Zusammenstoß ab, eine
gleichzeitige Änderung an `mcpOAuth` im selben Augenblick kann verloren gehen. Einträge über etwa 1,9 KB (mehrere
MCP-Logins) schreibt `keychainWriter` wie bisher kurz über die Argumente von `security` statt über stdin — das betrifft
jetzt auch die Erneuerung. Den Namen des Keychain-Eintrags
bildet Claude aus dem unveränderten Wert von `CLAUDE_CONFIG_DIR` (sha256, erste acht Hex-Zeichen), auch mit Leerzeichen
und Umlauten im Pfad (nachgemessen an 2.1.322 über die `security`-Aufrufe der CLI).

## Kontoprofile im Speicher

Kontextmenüs, Seitenleiste, Controller und Limits lesen die Claude- und GPT-Profile
aus `AccountProfileStore`, nie von der Platte (WM8-101; vorher lud ein Menü-Cache alle
2 s im Body nach). Neu gelesen wird abseits des Main Threads: bei App-Ereignissen
(Umzug, Rückgängig, Kontowechsel, `reload()` der Konto-Einstellungen nach Login,
Logout, neuem oder gelöschtem Profil), beim Aktivieren der App und alle 30 s für
Änderungen von außen, etwa einen Login im Terminal. Ein Dateiwächter fehlt mit
Absicht: Die Profilordner enthalten die Verläufe, und die `.claude.json` des
Hauptkontos liegt im Home-Ordner. Der Speicher schreibt nichts und fasst den
Schlüsselbund nicht an. Ein unveränderter Stand löst keinen Neuaufbau aus.

## Schlüsselbund und Test-Instanz

Die beiden `security`-Aufrufe der App (`securityRunner` und `keychainWriter` in `ClaudeAccountProfiles`) laufen bewusst mit
dem Environment der App, nicht über `LoginShellEnvironment.processEnvironment()`. Die CLAUDE.md-Regel „nie mit rohem
Environment“ gilt für sie nicht: In der Test-Instanz setzt `LoginShellEnvironment` `HOME` auf das Test-Home, und mit
diesem HOME findet `security` keinen Login-Schlüsselbund. Lesen schlüge still fehl, beim Schreiben erschiene ein
macOS-Dialog. Damit die Test-App dabei nie den echten Login trifft, nimmt sie für `main` einen eigenen Dienstnamen
(`mainKeychainService`, WM8-63). Ein Login aus einem Test-Chat landet dagegen in einer Datei im Test-Home, das beschreibt
[ui-testing.md](../ui-testing.md) unter „Stufe 3: Isolierte Test-Instanz“.

## Betriebswissen aus CLAUDE.md

*Am 19.10.2026 wörtlich aus der Projekt-CLAUDE.md übernommen (LR-DOK-008); dort stehen nur noch die Arbeitsregeln. Beim nächsten Überarbeiten dieser Seite in den Fließtext einarbeiten.*

- **Hauptkonto tauschen** (seit 08.10.2026, ⋯-Menü „Make Main Account…" bzw. „Zum Hauptkonto machen…"): `main` ist kein Zeiger, sondern das Default-Verzeichnis (`~/.claude` bzw. Default-Store des Proxys) — dort laufen Terminal-`claude`, `claude --bg` und alle ungestempelten Chats. Ein totes Konto in main ließ sich bisher weder ersetzen noch entfernen. Der Login des Profils wird nach main **verschoben, nie kopiert** (zwei Stores mit derselben Refresh-Familie entwerten sich beim ersten Refresh gegenseitig), der alte main-Login ist danach weg, das Profil verschwindet. Claude (`ClaudeAccountProfiles+Promote`): Keychain-Secret + `oauthAccount` in `~/.claude.json` (Rest der Datei bleibt), `projects/` und `file-history/` werden in main gemischt (gleichnamige Dateien wie `memory/MEMORY.md` nie überschrieben, sie gehen mit dem Profil-Ordner in den Papierkorb), Stempel → `nil`; gesperrt, solange ein Chat des Profils läuft. GPT (`GPTAccountProfiles.promoteToMain` über `ClaudeCodeProxyManager.replaceMainGrant`): Profil-Instanz und main-Proxy werden vor dem Datei-Tausch beendet (sonst schriebe einer seinen alten Grant zurück), main startet danach neu; ein extern gestarteter main-Proxy blockiert. Laufende Chats mit eingefrorenem Profil-Header leitet der Router per In-Memory-Alias (`GPTPromotedProfiles`) an main.
- **Gemeinsames Claude-Memory** (seit 11.10.2026, Plan `docs/plans/claude-account-switch-ohne-stopp.md`, Slice 1): Claude legt Auto-Memory pro Config-Dir ab — ein Chat unter `ai2` kannte nicht, was einer unter `main` gelernt hatte. Chats von Zusatzprofilen bekommen deshalb in ihrer Session-Settings-Datei (`claude-hooks/<id>.json`, ohnehin per `--settings`) die offizielle Einstellung `autoMemoryDirectory` → `~/.claude/projects/<kodiert>/memory` (`ClaudeSharedMemoryPath`, Fragment über `AgentSessionStatusCoordinator.sharedMemoryFragmentResolver`). **Keine Symlinks, nichts an Claude Code geändert** — Claude liest den Schlüssel aus Flag-Settings ohne Trust-Prüfung und ohne Freigabe-Rückfrage (Prototyp P1). `main` selbst bekommt kein Fragment (dort ist es Claudes Standard; so bleibt main exakt wie vorher, falls die Berechnung je abweicht). Die Pfadregel ist aus Claude Code 2.1.296 nachgebaut: **realpath(3)** des Projektpfads (nicht `resolvingSymlinksInPath`/`standardizingPath` — beide kürzen `/private/…` still), Git-Root, Worktree → Haupt-Repo über `gitdir`/`commondir` (reine Dateizugriffe, kein `git`-Subprozess), Kodierung jede UTF-16-Einheit außer `[A-Za-z0-9]` → `-`, über 200 Zeichen gekürzt plus Java-String-Hash Basis 36. Einmalig beim Start führt `ClaudeMemoryMigration` die Profil-Memorys nach main zusammen: kopieren statt verschieben, Backup nach `Application Support/WhisperM8/memory-migration/<zeit>/`, nie überschreiben (Konflikt → `<name>.<profil>.md`), fehlende `MEMORY.md`-Zeilen anhängen, idempotent (Merker `claudeSharedMemoryMigrationDone`). Kill-Switch: `defaults write com.whisperm8.app claudeSharedMemoryEnabled -bool NO` (wirkt für neu gestartete Chats; jedes Profil nutzt dann wieder sein eigenes, unverändertes Memory).
- **Kontowechsel ohne Stoppen** (seit 11.10.2026, Plan `docs/plans/claude-account-switch-ohne-stopp.md`, Slice 2): „Zu Account verschieben" überspringt laufende Chats nicht mehr. `AccountSwitchPlanner` (pur) teilt auf: läuft nicht → sofort umziehen; läuft und ruht → anhalten, Prozessende abwarten, umziehen, im Tab fortsetzen (`shouldLaunchOnOpen`); arbeitet / Rückfrage offen / Entwurf im Eingabefeld → **vormerken** und nach dem Turn wechseln (`AccountSwitchCoordinator`, prüft per 2-s-Timer nur solange Vormerkungen bestehen, flüchtig, aufhebbar im Kontextmenü). Unbekannter Status zählt als beschäftigt. Alle sofortigen Bewegungen einer Aktion teilen einen Journal-Batch (ein „Rückgängig"). **Trust ist hart:** Hat das Zielkonto den Ordner nie freigegeben (`projects[<realpath>].hasTrustDialogAccepted` in seiner `.claude.json`, auch geerbt von Elternordnern, nur gelesen — `ClaudeAccountPreflight`), wird ein arbeitender Chat nicht vorgemerkt: der unbeobachtete Neustart landete in Claudes Trust-Dialog mit Vorauswahl „No, exit" (Prototyp P3). Die CLI (`chats move-account --stop-and-resume`) hält in diesem Fall ohne `--force` auch einen ruhenden Chat nicht an, weil sie meist unbeobachtet läuft (`stopBlocked: trustMissing`, Details in [agent-chats-cli.md](../agent-chats-cli.md)). Das Sheet nennt außerdem fehlende User-MCP-Server des Ziels und dass Claude den Verlauf im Ziel einmal ohne Cache neu einliest (früheres Thinking bleibt beim alten Konto — Claude zeigt dafür selbst einen Hinweis). Kill-Switch: `defaults write com.whisperm8.app accountSwitchAfterTurnEnabled -bool NO` (laufende Chats werden wieder übersprungen).
- **MCP-Angleich über Konten** (seit 11.10.2026, `ClaudeMCPSync`, Sektion „MCP Servers" auf der Konten-Seite): Claude speichert User-MCP-Server pro `CLAUDE_CONFIG_DIR` (`mcpServers` in der jeweiligen `.claude.json`) — ein neu eingerichteter Server landet nur im Konto des Chats. Die Sektion zeigt je Server, in welchen Konten er fehlt; „Copy" trägt ihn per **`claude mcp add-json -s user`** nach (Profile mit `CLAUDE_CONFIG_DIR`, main ohne). Nur ergänzen, nie löschen; verschiedene Definitionen unter einem Namen werden nie verteilt (Konflikt); Ausnahmen pro Server (`mcpSyncExcludedServers`); Definitionen (Header-Tokens) nie im Log. Auto-Angleich beim Start: `defaults write com.whisperm8.app mcpAutoSyncEnabled -bool YES` (Default aus). **Bewusst nicht** `managedMcpServers` in `/Library/Application Support/ClaudeCode/managed-settings.json`: maschinenweit, Admin-Rechte, kollidiert mit Firmen-MDM und nur http/https. OAuth-Logins bleiben pro Konto (`/mcp`).
- **Keychain-Zugriff immer mit Account** (seit 22.10.2026, `ClaudeAccountProfiles.readKeychainSecret`/`deleteKeychainSecret`): Claude Code liest und schreibt seinen Login mit `security … -a <account> -s <service>`, `account` = `$USER`, sonst Login-Name, bei ungültigen Zeichen `claude-code-user` (`claudeKeychainAccount`, nachgebaut nach v2.1.308). WhisperM8 und die Statusline lasen früher nur mit `-s` — bei zwei Items mit gleichem Service-Namen liefert `security` dann ein beliebiges. Vorfall 22.10.2026: ein fremdes Item `Claude Code-credentials`/Account `unknown` (nur `mcpOAuth`, angelegt 18.10.) verdeckte den echten main-Login, das Usage-Popover zeigte für das aktive Konto „Keine Daten“, und „Zum Hauptkonto machen“ hätte beim Rücklesen das fremde Item erwischt und per Rollback den echten Login überschrieben. Fehlt einem Profil mit `oauthAccount` der Token (z. B. von der CLI geleert, nachdem der Refresh-Token abgelehnt wurde: leere Tokens, `expiresAt` 0), meldet der Usage-Abruf `noCredentials` statt nichts. Das Popover sagt dann „neu anmelden“.
