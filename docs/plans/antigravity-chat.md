---
status: plan
stand: 2026-11-28
ticket: WM8-142
---

# Antigravity-Chat als dritter Chat-Typ

**Stand:** 28.11.2026 · **Ticket:** WM8-142 (Antigravity-Chat: das echte `agy` im Tab, per Schalter)
· **Branch:** `feat/WM8-142-antigravity-chat` · **Gemessen mit:** `agy` 1.5.19

Dieser Plan ist das Ergebnis einer Messung. Freigegeben sind die Pakete 1 bis 4 (Abschnitt
„Entscheidungen“).

## Kurzfassung

**Was du bekommst.** Ein Eintrag „Neuer Antigravity-Chat“ neben Claude und Codex. Im Tab läuft
das echte `agy`, mit deinem eigenen Google-Login, genau wie heute im Terminal. Der Chat steht in
der Seitenleiste, hat einen Status-Punkt und überlebt einen App-Neustart. Jarvis kann ihn mit
`whisperm8 chats …` starten, ihm Aufträge schicken, ihn unterbrechen und stoppen. Ab Werk ist das
aus, eingeschaltet wird es unter Labs.

**Der Status wird gut.** agy meldet seinen Zustand selbst an ein kleines Skript, das WhisperM8
beim Start pro Tab mitgibt. Damit sieht die App sicher „arbeitet“, „wartet auf Freigabe“ und
„bereit“, und sie erfährt die Sitzungs-Nummer direkt vom Programm im eigenen Tab. Eine fremde
agy-Sitzung kann sie dabei nicht greifen. Das ist zuverlässiger als bei Codex, wo die App den
Bildschirm lesen muss.

**Was du nicht bekommst.**
- Keine eigenen agy-Sitzungen aus normalen Terminals in der Seitenleiste. Sichtbar sind nur Chats,
  die WhisperM8 selbst startet.
- Kein Kontowechsel und keine mehreren Google-Konten (bleibt außen vor, wie im Ticket).
- Jarvis beantwortet keine Freigabe-Fragen von agy. Wartet agy auf eine Freigabe, meldet die App
  das, und du entscheidest im Tab.
- Eine Rückfrage von agy am Ende einer Antwort sieht für die App aus wie „fertig“. Das ist bei
  Codex genauso.

**Was unsicher ist.**
- Der Verlauf (die Lese-Ansicht neben dem Terminal) hängt an einer Datei, die Google nicht
  dokumentiert. Sie ist gut lesbar, kann sich aber mit einem agy-Update ändern. Deshalb kommt sie
  als eigenes, späteres Paket.
- Für die Skills muss WhisperM8 einmal etwas unter `~/.gemini` ablegen. Das geschieht nur auf
  Knopfdruck. Welcher der beiden Ablageorte richtig ist, prüft das Skill-Paket zuerst; ohne
  Schreibzugriff dort ließ sich das jetzt nicht testen.
- Googles Nutzungsbedingungen verbieten den Zugriff auf den Dienst über fremde Programme. WhisperM8
  greift nicht auf den Dienst zu: Es startet Googles eigenes Programm in einem Terminal und tippt
  dort, wie du. Es liest kein Token und spricht keinen Google-Server an. Ein Restrisiko bleibt,
  weil die Bedingungen Automatisierung nicht ausdrücklich erlauben. Abschnitt „Risiken“ unten.

## Entscheidungen

Freigegeben am 28.11.2026:

1. **Gebaut werden die Pakete 1 bis 4** (Chat-Typ und Start, Statuszeilen-Brücke, Supervisor,
   Skills), eins nach dem anderen. Paket 5 (Verlauf) ist nicht freigegeben; darüber wird später
   entschieden.
2. **Status aus der Statuszeile** per `--settings`, pro Tab. Kein Bildschirm-Lesen, keine globalen
   Hooks unter `~/.gemini/config`.
3. **Skills als Plugin-Ordner** `~/.gemini/config/plugins/whisperm8/` (echte Kopie), Rückfall
   `~/.gemini/skills/<name>`. Welcher Weg trägt, misst Paket 4 zuerst nach. Symlinks gehen in
   beiden Fällen nicht (gemessen).
4. **Skill-Auswahl:** `whisperm8-chats`, `tickets`, `whisperm8-cli`, `clipboard`, `callout`,
   `whisperm8-transcription`, dazu der Jarvis-Skill. Der Jarvis-Skill wird für agy umgeschrieben
   und ist ein eigenes Paket 6 nach Paket 4, mit eigenem Go. Nicht dabei: `codex-subagent`,
   `gpt-coworker`, `gpt-workflow` (setzen Claudes Agent- oder Workflow-Werkzeug voraus).
5. **Kein erzwungener Freigabe-Modus.** `--mode` nur auf ausdrücklichen Wunsch, wie `--model` bei
   Claude; agy nimmt sonst die Einstellung des Nutzers.
6. **Schalter in Labs**, „Antigravity-Chats“, ab Werk aus.
7. **Fremde agy-Sitzungen** (in normalen Terminals gestartet) werden nicht angezeigt. Das bräuchte
   eine Suche über alle Sitzungs-Dateien und brächte genau die Verwechslungsgefahr zurück, die der
   Statuszeilen-Weg vermeidet.

## Befunde

### 1. Status

**Gemessen:** Die Statuszeile ist die verlässliche Quelle. agy ruft bei jedem Zustandswechsel ein
Skript auf und gibt ihm den Zustand als JSON auf stdin (höchstens alle 300 ms, Laufzeit bis 5 s,
nach 30 Fehlern in Folge abgeschaltet; Doku `antigravity.google/docs/cli/statusline`). Das Skript
lässt sich pro Sitzung setzen:

```bash
agy --settings '{"statusLine":{"type":"command","command":"<skript>","stack_with_default":true}}'
```

`--settings` steht in `agy --help` („Settings for this session only, never saved“), aber nicht in
der Online-Doku. Nach allen Probeläufen waren `~/.gemini/antigravity-cli/settings.json`,
`~/.gemini/config/config.json` und `~/.gemini/settings.json` laut `shasum` unverändert.

Felder, die der Status braucht (Mitschnitt eigener Probeläufe, Zeiten relativ):

| Zeit | Ereignis | `agent_state` | weitere Felder |
|---|---|---|---|
| 0,0 s | Start | `authenticating` | `conversation_id: ""` |
| 0,1 s | bereit | `idle` | `conversation_id: ""` |
| 13,9 s | Enter auf ersten Auftrag | `working` | `conversation_id` gesetzt |
| 16,2 s | Antwort fertig | `idle` | – |
| Lauf 2 | Shell-Befehl braucht Freigabe | `tool_use` | `tool_confirmation_pending: true` |
| Lauf 2 | Freigabe erteilt, Befehl läuft | `working` | – |
| Lauf 2 | zweite Nachricht während der Arbeit | `working` | `pending_input_count: 1` |
| Lauf 2 | Esc | `idle` | `task_count: 1` (Befehl lief im Hintergrund weiter) |

Im Leerlauf ruft agy das Skript nicht auf (23 s ohne Aufruf in Lauf 1). Weitere Werte laut Doku:
`reviewing`, `initializing`, `error`. Gibt das Skript nichts aus und steht `stack_with_default` auf
`true`, bleibt agys eigene Statuszeile sichtbar (Lauf 8).

Zuordnung für WhisperM8:

| agy meldet | Status in WhisperM8 |
|---|---|
| `working`, `tool_use` ohne offene Freigabe | arbeitet (grün) |
| `tool_confirmation_pending: true` | wartet auf Freigabe (`awaitingInput`, Art „permission“) |
| `idle` | bereit (Rückfrage und „fertig“ sind nicht unterscheidbar, wie bei Codex) |
| `idle` mit `task_count > 0` | bereit; Hintergrund-Befehl läuft (eigener Hinweis, kein Grün) |
| `authenticating`, `initializing` | startet |
| `error` | Fehler |
| `reviewing` | nicht gemessen; vermutlich Artefakt-Freigabe, im Status-Paket prüfen |
| Prozess beendet | beendet: WhisperM8 besitzt den PTY und sieht das Ende selbst |

**Die Kandidaten, die es nicht werden:**
- *Sperrdatei* `presence/<id>.lock`: bleibt nach dem Beenden liegen (eigene Probe-Sitzungen
  hinterließen ihre `.lock`). Ob eine Sitzung lebt, zeigt nur die `flock`-Sperre: ein
  `flock(LOCK_SH|LOCK_NB)` scheiterte mit „Resource temporarily unavailable“, solange agy lief.
  `agy conversations list` zeigt „active“ genau dann. Für „arbeitet“ taugt das nicht.
- *Sitzungs-Datenbank*: Änderungszeit springt bei jedem Schritt, sagt aber nicht, ob gerade
  gearbeitet oder auf Freigabe gewartet wird.
- *Hooks*: gibt es (`SessionStart`, `PreInvocation`, `PostInvocation`, `PreToolUse`,
  `PostToolUse`, `Stop`; Doku im eingebauten Skill
  `~/.gemini/antigravity-cli/builtin/skills/agy-customizations/docs/hooks.md`), aber kein Ereignis
  für eine offene Freigabe, und sie laden nur aus Dateien (`~/.gemini/config/hooks.json`, Projekt
  oder Plugin), nie pro Sitzung. Gemessen in einem Projekt-Plugin: alle Ereignisse kommen mit
  `conversationId`, der Hook erbt die Umgebung des Tabs. **Falle:** Ein `PreToolUse`-Hook, der `{}`
  zurückgibt, sperrt das Werkzeug („tool call denied by pre-tool hook“).
- *Log* `~/.gemini/antigravity-cli/log/cli-*.log`: Diagnose, kein Vertrag.
- *Terminal-Ausgabe*: nur noch als Rückfall. agy setzt den Fenstertitel nur mit eigenem
  `title`-Skript und läutet ohne `notifications: true` keine Glocke (in Lauf 1: 0 BEL, OSC 2 nur
  mit Titel-Skript).

**Vergleich mit Codex:** Codex liest das Rollout-JSONL und rät mit Prozess-Lebenszeichen
(`AgentSessionTranscript.swift:399-500`, `CodexProcessLiveness.swift:20`); Freigaben erkennt die
App am Bildschirm (`ControllerScreenReading.swift:182`). agy liefert beides direkt.

### 2. Bindung

**Gemessen:** Das Statuszeilen-Skript läuft im Kind-Prozess von agy und erbt dessen Umgebung
(`tab=tab-A` in jedem Aufruf). Es meldet die `conversation_id` der Sitzung, in der es läuft. Zwei
gleichzeitig gestartete Probe-Sitzungen im selben Ordner meldeten je ihre eigene ID an ihren Tab.

Damit braucht WhisperM8 keine Suche nach der „neuesten Datei“: Jeder Tab bekommt eine eigene
Settings-Datei, deren Skript in eine Datei mit der lokalen Chat-ID schreibt. Die ID kommt so aus
dem Programm im eigenen PTY. Die Lehre aus „Bindung: fremdes Transcript“ ist damit erfüllt; der
Rückfall über `fallbackBindingCandidate` (`AgentSessionStore+FallbackBinding.swift:127`) wird für
agy nicht gebraucht und sollte ausgeschaltet bleiben.

Zeitpunkte:
- Neuer Chat ohne Startauftrag: keine ID, keine `.db`, keine Sperre, bis zum ersten Enter. Erst
  dann entstehen ID, `conversations/<id>.db` und `presence/<id>.lock` (Lauf 1: alles bei 13,9 s).
- Mit `--prompt-interactive "…"`: ID nach etwa 1,6 s (Lauf 4).
- Fortsetzen mit `--conversation <id>`: ID sofort beim Start, Sperre sofort gehalten (Lauf 3).
- Beim Beenden druckt agy `agy --conversation=<id>` (Lauf 1, 2, 4).

Nicht verwenden: `--continue`. Es nimmt die letzte Sitzung des Ordners aus
`cache/last_conversations.json`; mit zwei Tabs im selben Projekt wäre das geraten.

### 3. Verlauf

Die Datenbank `conversations/<id>.db` ist SQLite mit Tabellen `trajectory_meta`, `steps`,
`gen_metadata`, `executor_metadata`, `parent_references`, `trajectory_metadata_blob`,
`battle_mode_infos`. Die Nachrichten liegen als Protobuf-Blobs ohne veröffentlichtes Schema
(`steps.step_payload`, `step_type` 14/15/132 in einer eigenen Probe). **Nicht als Quelle geeignet.**

Lesbar ist dagegen ein JSONL je Sitzung:
`~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript.jsonl` (dazu
`transcript_full.jsonl` mit ungekürzten Werkzeug-Argumenten). Felder über zehn vorhandene
Transkripte (nur Schlüssel gezählt, keine Inhalte gelesen): `step_index`, `source`
(`USER_EXPLICIT`, `MODEL`, `SYSTEM`), `type` (`USER_INPUT`, `PLANNER_RESPONSE`, `GENERIC`,
`SYSTEM_MESSAGE`), `status` (`DONE`, `RUNNING`, `ERROR`), `created_at`, `content`, `thinking`,
`tool_calls`, `model`, Token-Zahlen, `truncated_fields`, `error`. Die Nutzer-Eingabe steht in
`<USER_REQUEST>…</USER_REQUEST>`. Das reicht für Verlauf, Titel, Suche und Diktat-Kontext.

Zwei Haken: Das Format ist undokumentiert (die Hooks-Doku nennt nur den Pfad). Und das Feld
`transcript_path` in der Statuszeile zeigt auf `~/.gemini/antigravity/brain/…` (Ordner der
Desktop-App), die Datei liegt aber unter `~/.gemini/antigravity-cli/brain/…`. WhisperM8 baut den
Pfad deshalb selbst aus der ID. Ein abgebrochener Turn hinterlässt keinen eigenen Schritt.

### 4. Fortsetzen und Übergabe beim Neustart

- **Fortsetzen:** `agy --conversation <id>` im Projektordner. Die ID kommt aus der Bindung.
- **Doppelstart:** agy verhindert ihn **nicht**. Zweimal `--conversation` mit derselben ID: beide
  liefen, beide meldeten `idle` mit derselben ID, die Sperre hielt nur der erste (`lsof`). Vor
  jedem Fortsetzen muss WhisperM8 deshalb die `flock`-Sperre auf `presence/<id>.lock` prüfen: ist
  sie gehalten, läuft die Sitzung schon (Gegenstück zu `codexStartGuardEnabled`,
  `AgentCommandBuilder.swift:672-683`).
- **Übergabe (Neustart ohne Chatverlust):** Mit Aufbewahrer läuft agy weiter, und das
  Statuszeilen-Skript schreibt weiter in die Datei der lokalen Chat-ID. Die neue App hängt sich
  wieder an. Nötig: eine eigene Art `.antigravity` in `HandoverChatKind`
  (`Services/AgentChats/Handover/HandoverManifestParts.swift:121-139`; heute würde ein
  Antigravity-Chat dort still zu `.claude`), der Parser dazu (`:51-66`) und das Lesen in
  `HandoverRestartService.swift:178-230`. Im Manifest reicht die externe ID; Settings- und
  Statusdatei folgen aus der lokalen Chat-ID.
- **Ohne Aufbewahrer** (Absturz, normaler Neustart): Fortsetzen über `--conversation`, mit
  Sperr-Prüfung (`AgentCrashRecovery.swift:288`).
- **Ordner-Vertrauen:** Ein neuer Ordner fragt „Do you trust the contents of this project?“ mit
  Vorauswahl „Yes“. Ein Ja trägt agy laut Doku in `trustedWorkspaces` seiner `settings.json` ein. WhisperM8 beantwortet das nicht;
  ein ferngestarteter Chat steht dann mit Freigabe-Hinweis. In der Statuszeile meldete agy dabei
  `initializing`.

### 5. Supervisor

| Befehl | Gemessen | Für agy nötig |
|---|---|---|
| `chats new --provider antigravity` | – | Provider zulassen (`CLI/ChatsLiveCommands.swift:582`), Socket-Seite (`AgentControlRequestHandler+SessionNew.swift:93`), `--prompt` als `--prompt-interactive` |
| `send` | Bracketed Paste kam mehrzeilig ins Feld, ohne abzuschicken; Enter schickte ab | wie heute: Paste plus verzögertes Enter (`TerminalPasteSanitizer.swift:54-59`) |
| `enqueue` | Nachricht während der Arbeit: agy hält sie selbst (`pending_input_count: 1`, Standard `queuedMessages: queue`) | Warteschlange der App wie bei Codex; agys eigene Warteschlange nicht nutzen, weil Esc sie ins Eingabefeld zurücklegt |
| `interrupt` | Esc (`0x1B`): Turn sofort beendet, „Interrupted · What should Antigravity CLI do instead?“, Zustand `idle` | passt zu `sendInterrupt()` (`Views/AgentTerminalView.swift:755`) |
| `close --stop` | Zweimal Ctrl+C im Leerlauf beendet agy (Exit 0). **Während der Arbeit** bricht das erste Ctrl+C nur ab, das zweite zählt als erstes im Leerlauf; agy lief weiter | `terminate()` (`:1044-1056`) beendet danach hart, das reicht. Sauberer: bei `working` erst Esc, dann zweimal Ctrl+C |
| Rückfrage offen? | `tool_confirmation_pending` | `send` blockt wie bei Codex-Freigaben. Wichtig: Option 3 im Freigabe-Dialog schreibt dauerhaft in `settings.json`; ein blindes Enter oder eine Ziffer darf nie in einen offenen Dialog gehen (`DelayedEnterGuard.swift:30-45` mit agy-Quelle) |

**Nicht gemessen:** Ob ein einzelnes `0x1B` oder `0x03` auch dann wirkt, wenn agy in SwiftTerm das
Kitty-Tastaturprotokoll einschaltet. Im Probe-PTY bekam agy auf seine Abfrage `ESC[?u` keine
Antwort; in der App antwortet SwiftTerm (WM8-140). Das prüft Paket 3 an der echten App.

### 6. Skills

Was agy liest (Doku `antigravity.google/docs/customization-discovery` und Messung):

- `~/.gemini/skills/<name>/SKILL.md` und `~/.gemini/antigravity-cli/skills/`: nur die CLI, mit
  Vorrang vor allem anderen. In `/skills` als „Shared skills · From ~/.gemini/skills“ zu sehen.
- `~/.agents/skills/`: ebenfalls gelesen („From ~/.agents“).
- `~/.gemini/config/skills/` und `~/.gemini/config/plugins/<name>/`: CLI und Desktop-App.

Gemessen im Projekt-Ordner `.agents/` (nicht unter `~/.gemini`):

| Variante | Ergebnis |
|---|---|
| echter Ordner `.agents/skills/<name>` | geladen |
| echter Plugin-Ordner `.agents/plugins/<name>/` mit `skills/` und `hooks.json` | geladen, Hooks feuern |
| Symlink auf einen Skill- oder Plugin-Ordner | **nicht geladen** |
| `.agents/plugins.json` / `skills.json` mit Pfad außerhalb des Projekts | **nicht geladen**; agy begründete das selbst mit der Projektgrenze |

Folgen für WhisperM8:
- Der Symlink-Tausch, mit dem das Claude-Plugin umgestellt wird, geht hier nicht. Installiert wird
  als echte Kopie, aktualisiert per Kopie in einen Nachbarordner und `rename(2)`.
- Neuer Schreibzugriff außerhalb der eigenen Daten, nutzerausgelöst (Knopf in den Einstellungen).
  Eintrag in die Ausnahmen-Liste der `CLAUDE.md` gehört in dasselbe Paket.
- Die Skill-Texte nennen Claude-Werkzeuge: `whisperm8-chats` sechsmal `SendMessage` und viermal
  das Fragetool, `jarvis` beides, `whisperm8-agent-skill` sechsmal das Agent-Werkzeug,
  `gpt-workflow` das Workflow-Werkzeug. `cli`, `clipboard`, `callout`, `tickets` nennen keins.
  Für agy reicht beim Kopieren ein kurzer Vorspann je Skill („Werkzeuge, die es hier nicht gibt,
  überspringen; Rückfragen als Text“) statt eigener Fassungen.
- `WHISPERM8_SESSION_ID`: Hooks erbten die Umgebung des Tabs. Dass agys Shell-Befehle sie auch
  sehen, ist wahrscheinlich, aber nicht gemessen.
- Heute gibt es den Abgleich nur für `~/.claude/skills` und das Claude-Plugin
  (`Services/Shared/CLISkillExporter.swift`, `scripts/sync-skills.sh`).

### 7. Wo der neue Typ hinein muss

Pfade relativ zu `WhisperM8/`.

**Achtung:** An Stellen mit `provider == .claude ? … : …` fiele Antigravity still auf den
Codex-Weg, ohne dass der Build bricht: `Views/AgentSessionDetailView.swift:602`,
`CLI/ChatsOutput.swift:469`, `CLI/AgentChatsCLICommand.swift:829`,
`Views/AgentResourceSummaryButton.swift:206`, `Views/AgentCLIInstallPanel.swift:227/233`,
`Services/Statistics/StatisticsChatCounter.swift:42`; umgekehrt auf Claude:
`Services/AgentChats/Handover/HandoverManifestParts.swift:136`.

| Bereich | Fundstellen |
|---|---|
| Modell | `Models/AgentChat.swift:3-37` (`AgentProvider`: Fall, Name, Bild, Logo), `:452` (Provider wird streng gelesen: ein älterer Build könnte den ganzen Workspace nicht mehr öffnen; nachsichtiges Lesen wie `AgentSessionKind` `:87`), `:502`, `:555`, `:688`; Index-Cache `Services/AgentChats/AgentSessionStore.swift:1606` |
| Start | `Services/AgentChats/AgentCommandBuilder.swift:89`, `:99-101`, `:615-619`, Vorlage `:650-722`, Sperre `:672-683`; `Views/AgentTerminalView.swift:383-388` (Tastaturprofil), `:477`; `Services/AgentChats/TerminalControlKey.swift:80-101`; `Services/AgentChats/AgentChatLaunchService.swift:96-112`; `Views/AgentChatsView+SessionLifecycle.swift:53`; `WhisperM8App.swift:355`; `Services/Shared/AgentCLIInstaller.swift:6-30` |
| Bindung und Status | neu: Statuszeilen-Brücke nach Vorbild `Services/AgentChats/ClaudeHookBridge.swift` und `ClaudeHookSettingsBuilder.swift` (eigene Settings-Datei pro Chat, Ereignisdatei, `DispatchSource`); Anschluss in `Views/AgentSessionDetailView.swift:969-972`, `:1121-1130`; `Services/AgentChats/AgentSessionStatusCoordinator.swift:450-455`, `:510`; `Services/AgentChats/AgentSessionRuntimeWatcher.swift:392-462` |
| Supervisor | `CLI/ChatsLiveCommands.swift:511-590`; `Services/AgentChats/AgentControlRequestHandler+SessionNew.swift:31`, `:65-94`; `AgentControlRequestHandler+Send.swift:10-145`; `AgentControlRequestHandler+Interrupt.swift:9-52`; `CLI/ChatsStatusProbe.swift:46-50`, `:85-88`; `CLI/ChatsArchiveCommands.swift:151-154`; `CLI/AgentChatsCLICommand.swift:901`, `:1007`; `Services/AgentChats/DelayedEnterGuard.swift:30-45`; `Services/Dictation/DictationChatWriter.swift:31` |
| Übergabe | `Services/AgentChats/Handover/HandoverManifestParts.swift:51-66`, `:121-139`; `HandoverRestartService.swift:66`, `:178-230`; `HandoverTakeService+Live.swift:192-206`; `Services/AgentChats/AgentCrashRecovery.swift:288` |
| UI | `Services/AgentChats/AgentAdvancedFeatures.swift:62-91` (`NewChatMenuPlan`); `Views/AgentChatsView+AdvancedMenu.swift:16-37`; `Views/AgentChatsView.swift:2089-2090`; Logo nach `Resources/` (braucht `Package.swift` und Makefile-Schritt `_bundle`); `Views/AgentStatusIndicator.swift` bleibt unverändert |
| Einstellungen | `Support/AppPreferences.swift:211-236`, `:290`, `:1199`; `Views/Settings/Models/PreferenceBedienweg.swift:29-50`; `Views/Settings/Models/SettingsNavigation.swift:37-76` (Labs); `Views/Settings/Pages/AgentChatsSettingsPage.swift:64-66`, `:172-182`, `:475-483` |
| Verlauf | `Services/AgentChats/AgentTranscriptCache.swift:170-205` (neuer Reader nach Vorbild `CodexTranscriptReader.swift`); `AgentSessionTranscript.swift:57-67`, `:530-545`, `:727-758`; `AgentChatTailExtractor.swift:80-85`; `Search/ChatSearchContentExtractor.swift:29-34`; `NativeSessionTitle.swift:39-41`; `AgentSessionAutoNamer.swift:62-66`; `AgentSessionSummarizer.swift`; `AgentWorkingLocationExtractor.swift:19-25` |
| Skills | `Services/Shared/CLISkillExporter.swift`; `Views/Settings/Pages/CLISkillsSettingsPage.swift`; `scripts/sync-skills.sh` |
| Statistik, Controller | `Services/Statistics/StatisticsChatCounter.swift:42`; `Services/Controller/Core/ControllerContext.swift:32`; `Services/Controller/ControllerLiveAdapters.swift:17-21` |
| Lokalisierung | `Localization/Localizable.xcstrings` (Vorlagen „New Codex chat“, „Codex“) |
| Doku | `docs/features/agent-chats/README.md`, `sessions/README.md`, `ui/terminal.md`, `neustart-aufbewahrer.md`, `docs/features/agent-chats-cli.md`, Skill `whisperm8-chats`, Ausnahmen-Liste in `CLAUDE.md` |
| Tests | `Tests/WhisperM8Tests/AgentTestSupport.swift` (Fixtures), `AgentCommandBuilderTests`, `ChatsCLITests`, `AgentAdvancedFeaturesTests`, `HandoverAppFoundationTests`, `TerminalPasteSanitizerTests`, `PreferenceBedienwegGuardTests`, `LocalizationCatalogTests` |

## Pakete

Jedes Paket ist einzeln mergebar und hinter dem Schalter. Ist er aus, ändert sich nichts.
Freigegeben: Pakete 1 bis 4. Paket 5 ist offen, Paket 6 braucht ein eigenes Go.

### Paket 1: Chat-Typ und Start

- `AgentProvider.antigravity`, nachsichtig gelesen (unbekannter Provider macht den Workspace nicht
  kaputt). Das nachsichtige Lesen geht als erster Commit allein, damit ein Zurückgehen auf einen
  älteren Build ab dann sicher ist.
- Labs-Schalter `antigravityChatsEnabled`, ab Werk aus; Eintrag „Neuer Antigravity-Chat“, Logo.
- Start `agy` im Projektordner in der Login-Shell-Umgebung, eigenes Tastaturprofil (Shift+Enter,
  Paste), Zusatz-Argumente in den Einstellungen; `--prompt-interactive` für einen Startauftrag.
- Alle ternären Provider-Stellen aus Befund 7 auf `switch` umstellen.
- Status zunächst wie beim Terminal-Typ: grau, kein Fortsetzen.

**Stand 28.11.2026:** gebaut auf dem Branch, Auflagen der Prüfung erledigt. Abweichend vom
Entwurf:
- Beim Neustart ohne Chatverlust wird der Chat schon wie ein Terminal übergeben (Art
  `antigravity`).
- Bis Paket 2 nimmt ein Antigravity-Chat nichts an, was ein Enter oder Shift+Tab schicken
  könnte: `chats send` (auch mit `--force`), `chats enqueue`, `chats resume --prompt` (abgelehnt,
  bevor der Chat startet) und die Warteschlange werden abgelehnt; der Controller schickt dort weder
  „Weiter“ noch Enter noch Shift+Tab; ein Diktat geht ohne Enter ins Feld.
- `-p`/`--print`/`--prompt` aus den Zusatz-Argumenten werden samt Wert und in jeder Schreibweise
  entfernt; die Befehlsvorschau zeigt den tatsächlichen Start und nennt, was wegfällt.

**Fertig, wenn:** Ein Antigravity-Chat startet aus dem Menü, steht in Seitenleiste und Tab-Leiste,
`agy` läuft im Tab mit richtiger Tastatur. Bei ausgeschaltetem Schalter lässt sich kein neuer
Antigravity-Chat anlegen; bestehende bleiben sichtbar und lassen sich öffnen (Entscheidung
28.11.2026). Ein Workspace mit Antigravity-Chat lässt sich von einem Build ohne den neuen Fall
öffnen (Test). `swift test` grün, Snapshots angesehen.

### Paket 2: Statuszeilen-Brücke (Bindung, Status, Fortsetzen)

- Pro Chat eine Settings-Datei unter `Application Support/WhisperM8/agy-settings/<chat-id>.json`
  mit `statusLine` (`stack_with_default: true`, Skript ohne Ausgabe), Start mit
  `--settings <datei>`. Das Skript schreibt den Zustand in
  `agy-session-events/<chat-id>.jsonl` (Ordner 0700, Dateien 0600: im JSON steht die
  Google-Konto-Adresse, die App übernimmt nur die nötigen Felder und loggt nie den Rohinhalt).
- Watcher mit `DispatchSource` wie bei der Claude-Hook-Brücke, kein Polling.
- Bindung aus `conversation_id`; Status nach der Tabelle in Befund 1; „beendet“ aus dem PTY.
- Fortsetzen nach App-Neustart mit `--conversation <id>`, vorher `flock`-Prüfung der Sperrdatei.
- `HandoverChatKind.antigravity` samt Parser.

**Stand 28.11.2026:** gebaut auf dem Branch. Statuszeilen-Befehl ohne eigenes Skript, direkt in
der Settings-Datei (`sed` leert die Konto-Adresse, `mv` ersetzt atomar; gemessen mit `--settings`
als Dateipfad). Sicherheitsnetz gegen hängendes Grün: zehn Minuten ohne Lebenszeichen von
Statuszeile und agys Sitzungsdatei. Die Sperren aus Paket 1 bleiben bis Paket 3 zu.

**Fertig, wenn:** Der Status-Punkt ist grün nur während agy arbeitet, zeigt eine offene Freigabe als
„wartet auf dich“ und sonst „bereit“. Die ID wird gebunden, auch wenn gleichzeitig eine zweite
agy-Sitzung im selben Ordner startet (Test mit zwei Ereignisdateien). Der Chat überlebt einen
App-Neustart mit und ohne „Neustart ohne Chatverlust“. Ein zweites Fortsetzen derselben Sitzung
wird verhindert. Ist ein eigenes Statuszeilen-Skript des Nutzers betroffen, steht das in der Doku.

### Paket 3: Supervisor

- `chats new --provider antigravity` (mit `--prompt`, ohne `--account`), `send`, `enqueue`,
  `interrupt`, `close --stop`, `status`.
- `send` blockt bei `tool_confirmation_pending`; das verzögerte Enter wird bei offener Freigabe
  verworfen. Bei `close --stop` während der Arbeit erst Esc.
- An der echten App prüfen: Esc, Ctrl+C und Enter unter Kitty-Tastatur; Paste langer Aufträge.
- Skill `whisperm8-chats` und `docs/features/agent-chats-cli.md` nachziehen.
- Startauftrag als `--prompt-interactive=<auftrag>` statt als eigenes Argument (ein Auftrag, der
  mit `-` beginnt, könnte sonst als Schalter gelesen werden).
- Die Sperren aus Paket 1 (send, enqueue, resume `--prompt`, Warteschlange, Controller, Diktat
  ohne Enter) an den echten Status binden statt an den Provider.
- Gemessen 28.11.2026 (eigene interaktive Starts im Scratchpad, agy 1.5.19):
  - **Drosselung:** agy fasst schnelle Wechsel zusammen und liefert den letzten Stand nach. Enter
    und Esc binnen 150 ms: kein `working` gemeldet, aber das abschließende `idle`. Zweimal „eine
    Sekunde arbeiten, dann Esc“: jedes Mal `working` und danach `idle`.
  - **Shell:** Der Statuszeilen-Befehl läuft als `sh`, direktes Kind von agy, nicht über die
    Login-Shell (gemessen mit zsh als Login-Shell; `ps` im Befehl).
  - **`reviewing`:** agy beendet einen Turn mit einem Plan-Artefakt (`/plan …` →
    `implementation_plan.md`) und wartet auf die Durchsicht („Please review and let me know if
    you'd like me to proceed“). Kein Auswahl-Dialog, sondern das normale Eingabefeld mit dem Hinweis
    „1 artifact · /artifact to review“. Eingeordnet als „wartet auf Plan-Freigabe“; die App sendet
    dort nichts von selbst.
  - **0x0A:** agy liest Ctrl+J als neue Zeile, nicht als Absenden (Auftrag kam zweizeilig an).
    Ohne Antwort auf agys Kitty-Abfrage gemessen; unter der Kitty-Tastatur der echten App bleibt
    das ein Handtest.
- `ChatsStatusProbe` meldet agy-Chats noch als „unsupported“; die CLI soll den Status der App zeigen.
- Prüfen, ob das Datei-I/O von `prepareLaunch` und der Minuten-Prüfung abseits des Main Threads
  gehört (heute klein).
- Bekannt: Ein Esc bis zehn Sekunden vor `idle` schluckt „fertig“, auch wenn es nur ein Menü schloss.

**Stand 28.11.2026:** gebaut auf dem Branch. Eine zentrale Prüfung
(`antigravityAcceptsInput`) gibt Eingaben mit Enter nur bei sicher „ruht“ aus agys Statuszeile frei;
`enqueue` und `resume --prompt` merken immer vor, zugestellt wird erst im Ruhezustand. Das Datum
der Sitzungsdatei im Sicherheitsnetz wird abseits des Main Threads gelesen; `prepareLaunch` bleibt
auf dem Main Thread (drei kleine Dateizugriffe, die der Start ohnehin abwartet). `--prompt-interactive=`
mit einem Auftrag, der mit `-p` beginnt, an agy gemessen: kam als Text an.

Bewusst offen (niedrig): Eine zweite, unabhängige Quelle vor dem Enter (agys
Freigabe-Dialog am Bildschirm erkennen) ist nicht gebaut; erst messen, wie der Dialog aussieht.
Nicht gemessen: was Shift+Tab in agy der Reihe nach einstellt, und ob agys Freigabe-Dialog
eingefügten Text ohne Enter ignoriert. Mehrere Chats gemeinsam anhalten und das App-Ende schicken
agy kein Esc vorweg (nur `close --stop` und Tab schließen); ein arbeitender agy endet dort per
Signal. Das Schließen eines agy-Tabs hält den Main Thread rund 410 statt 260 ms.

**Auflagen nach dem Gegenlesen (29.11.2026):** Diktat und Board-Diktat gehen in einen agy-Tab nur
bei sicher „ruht“ (bis zum 30.11.2026 auch bei nachweislich „arbeitet“, ohne Enter);
sonst Zwischenablage mit Hinweis „wartet“, „arbeitet noch“ bzw. „startet“. Das Lebenszeichen vergleicht
Dateizeiten (Statusdatei gegen Sitzungsdatei), nicht die Lesezeit der App. Ist eine Konversation
gebunden und ihre Datei fehlt, gilt der Chat als nicht bereit. Der Bericht eines Subagent-Jobs
an einen agy-Tab, der gerade nichts annimmt, landet mit Hinweis in der Zwischenablage.

Messung zum Lebenszeichen (eigener Lauf im Scratchpad, drei Turns: einfache Antwort, Datei
lesen, Antwort nach `/clear`; Dateizeiten bis zwei Minuten nach jedem Turn-Ende):

| Turn | letzte WAL-Schreibung | danach |
| --- | --- | --- |
| 1 | 0,31 s vor „idle“ | nur `.db` nach +29,7 s, sonst 171 s nichts |
| 2 (Werkzeug) | 0,16 s vor „idle“ | nur `.db` nach +29,8 s, sonst 130 s nichts |
| 3 (nach `/clear`) | 0,31 s vor „idle“ | nur `.db` nach +29,7 s, sonst 119 s nichts |

Die `.db` ändert sich etwa 30 s nach der letzten Schreibung (WAL-Checkpoint). Der erste
Beobachter übersah dabei, dass agy die `-wal` im selben Moment löscht (er meldete nur geänderte,
keine verschwundenen Dateien); Messung D3 unten. Agys Transcript-Dateien unter `brain/<id>/.system_generated/logs/`
ändern sich nur im Turn. `/clear` vergibt sofort eine neue Konversations-ID; agy legt deren
`.db` 0,3 s vor der ersten „idle“-Zeile mit der neuen ID an. Folge für das Lebenszeichen:
Mit der `.db` als Quelle nähme ein agy-Chat 30 s nach jedem Turn nichts mehr an, bis zur
nächsten Statusmeldung. Deshalb wurde vor dem Bau weiter gemessen (D2 bis D5).

Messung D2 (Freigabe-Dialog; Modus `accept-edits`, weil agy im Modus `auto` den Befehl `date`
ohne Frage ausführte; einen Modus `default` hat agy 1.5.19 nicht): Nach einem „idle“ ein Auftrag
mit Shell-Befehl, Dialog offen, mit Esc abgebrochen, nichts freigegeben. Zweimal:

| Lauf | „idle“ | Enter | `-wal` geschrieben | Dialog offen (Statuszeile) | `-wal` > idle + 3 s |
| --- | --- | --- | --- | --- | --- |
| 1 | 0,0 s | +7,1 s | +10,1 s | +10,3 s | ja |
| 2 | 0,0 s | +6,7 s | +10,5 s | +10,7 s | ja |

Fortsetzen mit `--conversation`: Vorher keine `-wal` (beim Beenden entfernt), agy legt sie 1,9 s
vor der ersten „idle“-Zeile an; 40 s später ist sie wieder weg, die `.db` blieb unverändert älter
als das „idle“.

Messung D3 (zwei Turns, `.db` und `-wal` je 75 s verfolgt, Existenz und Zeit): Rund 30 s nach
dem Turn-Ende schreibt agy die `.db` und löscht die `-wal` (Turn 1: +29,8 s, Turn 2 ebenso). Danach
gibt es keine `-wal`, und die `.db` ist jünger als das letzte „idle“. Die Regel „fehlt die `-wal`,
ist die `.db` das Lebenszeichen“ sperrte damit jeden agy-Chat 30 s nach jedem Turn dauerhaft.
Sie ist deshalb nicht gebaut.

Messung D4 (Dialog bzw. Plan-Durchsicht 95 s offen, `.db` und `-wal` alle 0,25 s verfolgt):

| Lauf | `-wal` zuletzt geschrieben | `-wal` gelöscht, `.db` neu | Status beim Löschen |
| --- | --- | --- | --- |
| A1 Freigabe (`accept-edits`, Shell) | 0,3 s vor „Dialog offen“ | +29,7 s | `tool_use`, Freigabe offen |
| A2 Freigabe | 0,3 s vor „Dialog offen“ | +29,7 s | `tool_use`, Freigabe offen |
| B Plan-Durchsicht (`/plan …`) | 0,3 s vor `reviewing` | +29,7 s | `reviewing` |

agy schließt die Datenbank 29,7 s nach der letzten Schreibung, gleich ob ein Dialog offen ist.
Die Regel „`-wal` war beim idle da und ist jetzt weg → bereit“ hielte damit einen offenen Dialog
für bereit; sie ist nicht gebaut. In A1 lag der Dialog 10 s nach dem „idle“: Die `-wal` des
vorigen Turns bestand noch und wurde an Ort und Stelle beschrieben (kein Checkpoint dazwischen,
`.db` unverändert). Ein Beobachter, der nur Anlegen und Löschen im Ordner sieht, bemerkt diese
Schreibung nicht; erst das Löschen 29,7 s später, dann ist die Zeit der Schreibung weg.

Messung D5 (Beobachter per kqueue auf die `-wal`, `open(O_EVTONLY)`; drei Löschvorgänge):

| Zyklus | `fstat` nach dem Löschen | `.db`-Zeit minus Löschzeit | Ereignis minus Löschzeit |
| --- | --- | --- | --- |
| 1 (nach Turn) | `nlink=0`, `st_ctime` = Löschzeit | −0,001 s | +0,000 s |
| 2 (nach Esc im Dialog) | wie oben | −0,001 s | +0,000 s |
| 3 (nach Turn, 51 Schreib-Ereignisse im Turn) | wie oben | −0,001 s | +0,000 s |

Nachgestellte Lücke: Beobachter nach Zyklus 1 angehalten, ein ganzer Zyklus mit offenem Dialog
lief durch (neue `-wal`, Dialog, Löschen); danach war die `.db` 35,75 s jünger als das zuletzt
beobachtete Löschen, die Regel unten sperrt.

**Gebaute Regel (Auflage D).** `AntigravityWriteWatch` beobachtet je
agy-Chat die `-wal` der gebundenen Konversation (Datei-Ereignisse, kein Takt; Deskriptor
`O_EVTONLY|O_CLOEXEC`, nach dem Löschen geschlossen) und den Ordner `conversations/` nur, um eine
neu angelegte `-wal` zu öffnen. Je Ereignis liest `fstat` über den offenen Deskriptor die Zeit der
Schreibung und beim Löschen `st_ctime`. Die Sende-Prüfung (`AntigravityLifeSign`) ist nicht bereit,
wenn
- eine Schreibung jünger ist als das letzte „ruht“ plus 3 s (auch wenn die `-wal` schon weg ist),
- die `-wal` jetzt steht und jünger ist als das „ruht“ plus 3 s,
- keine `-wal` steht und die `.db` jünger ist als der spätere Zeitpunkt aus „ruht“ und beobachtetem
  Löschen plus 3 s (ein ganzer Zyklus lief unbemerkt). Ohne beobachtetes Löschen zählt nur das
  „ruht“. Ohne `-wal` steht jede Schreibung in der `.db`; ist sie höchstens 3 s jünger als das „ruht“,
  gab es keine Schreibung später als „ruht“ plus 3 s, auch wenn die App ein späteres Löschen verpasst
  hat (Uhrsprünge ausgenommen, siehe unten). Bis zum 30.11.2026 zählte nur das Löschen, sobald die
  App je eins gesehen hatte,
- eine Konversation gebunden ist und ihre `.db` fehlt oder die `-wal` nicht lesbar ist (nur ENOENT
  heißt „fehlt“),
- die Wanduhr seit der letzten Meldung zurücksprang oder die Statusdatei aus der Zukunft kam
  (`AntigravityClockWatch`; beides bleibt bis zur nächsten Meldung gemerkt), oder solange „ruht“ oder
  eine der Datei-, Schreib- und Löschzeiten in der Zukunft liegt. Verglichen wird mit einer stetigen
  Uhr, bei jeder Prüfung, etwa einmal je Minute und wenn das System eine Uhränderung meldet. Als Sprung
  zählt mehr als 1 s plus 0,01 % der Zeit, gemessen am vorigen und am höchsten Messpunkt (abgeleitet,
  nicht gemessen: Spielraum für das normale Nachstellen der Uhr). Ein Rücksprung unter dieser Grenze
  bleibt unerkannt und kann das 3-s-Fenster auf höchstens rund 4 s verlängern. Lassen
  sich die Uhren bei der Meldung nicht zusammen ablesen, bleibt der Chat bis zur nächsten gesperrt,
  später gilt das nur für die eine Prüfung. Der Wechsel auf „unsicher“ steht als `agy_clock_unsure`
  im Log; jede Ablehnung einer Prüfung mit Absender wegen der Uhr als `agy_clock_refused` mit der Art
  (`future` mit Vorlauf in ms, `unmeasurable`, `sinceStatus`), je Chat und Art höchstens einmal je
  Sekunde, auch wenn sich die Arten abwechseln. Eine Löschzeit in der Zukunft
  fällt mit der nächsten Meldung weg. Nach einem erkannten Sprung, und wenn sich die Uhren bei
  der Abgabe nicht zusammen ablesen lassen, gibt die Übergabe beim Neustart keine Spur weiter,
  auch kein eigenes Enter; der Chat bleibt dann bis zu einer Statusmeldung nach der Übernahme
  gesperrt, mit und ohne gebundene Konversation. Nicht
  erkannt werden Sprünge, bevor die App die Meldung liest, und ein Hin- und Rücksprung ohne
  Messpunkt dazwischen. Liegen Schreib- oder Enter-Zeit nach einer Korrektur in der Zukunft, kann
  die Ablehnung statt der Uhr eine Schreibung oder ein Enter nennen und hält, bis ein „ruht“ spät
  genug ist,
- die App selbst ein Enter geschickt hat und agy seitdem keine Statusmeldung geschrieben hat
  (agys Schritt nach dem Enter fiele sonst ins 3-s-Fenster; ohne gebundene Konversation gäbe es gar
  keine Spur).
Gelesen wird erst die `-wal`, dann die `.db` und noch einmal die `-wal`: Läge der Checkpoint
zwischen den ersten beiden, sähe die App in der anderen Reihenfolge eine alte `.db` ohne `-wal`; die
dritte Lesung fängt eine eben erst angelegte `-wal`. Ist die `-wal` bei der ersten Lesung da und bei
der dritten weg, lag ein Checkpoint dazwischen: Diese eine Prüfung gilt als nicht lesbar. Ein Lesefehler an der `.db` macht einen Chat mit
gemerkter Konversation nicht ungebunden. Die nächste Bereit-Meldung hebt eine Schreibung davor auf. Die Übergabe beim Neustart gibt
letzte Schreibung, Löschzeit und eigenes Enter im Manifest mit (optional). Ohne diese Felder (älteres
Manifest, Uhrsprung, selbst ohne Spur übernommen) ist der Chat bis zu einer Statusmeldung nach der
Übernahme gesperrt, auch ohne gebundene Konversation und wenn die Statuszeile danach eine andere
Konversation nennt. Als „nach der Übernahme“ zählt eine Meldung, deren Statusdatei eine andere
Zeit hat als beim Start der Beobachtung, bevor die neue App sie zum ersten Mal las. Verglichen wird
nur auf Gleichheit, nicht mit der Uhr: Ging die Uhr beim Schreiben der alten Datei vor, wäre eine
echte neue Meldung sonst eine Weile „älter“ und gäbe nicht frei, auch nicht nach einer Taste. Ließ
sich die Datei damals nicht lesen, entscheidet die Zeit (später als Übernahme und alte Datei). Bis
zur Freigabe sperrt die Regel jede Meldung, die nicht später ist als die Übernahme und die alte
Datei; liegt die alte Datei in der Zukunft, steht das mit dem Vorlauf als
`agy_adoption_lock_from_status_file` im Log. Eine Meldung genau in der Lücke der Übergabe gilt noch
nicht; erst die nächste gibt frei. Annahme: Kein Statusskript läuft über die Übergabe hinweg. Das
Skript schreibt in eine Zwischendatei und benennt sie um; ein Umbenennen nach dem Merkpunkt gibt frei,
unabhängig von der Dateizeit der Zwischendatei. Hinge ein Aufruf mit „ruht“ über den Neustart und
käme erst nach einer späteren Meldung an seinen Platz, gäbe er frei, obwohl sein Inhalt älter ist.
Ein ruhender agy meldet von selbst nichts: Die Ablehnung nennt dann den Ausweg (ruht agy mit leerem
Feld, einen Buchstaben tippen und wieder löschen, kein Ctrl+C, kein Enter). Die Warteschlange zeigt
ihn als Pille am Chat, an engen Stellen in einer dritten Stufe, die mit der Handlung beginnt
(„1 · nach Neustart, Feld leer: Buchstabe tippen+löschen“) und notfalls umbricht (neben der
Notizkarte bis drei Zeilen). Grenze: Auf einer sehr kurzen Notizkarte (rund 50 pt) ragt eine
dreizeilige Pille nach oben über die Karte bis in den Kachelkopf; sie bleibt ganz lesbar und
klickbar. Dasselbe gilt für den Beenden-Hinweis. Diktat, Cmd+V und Ablage
nennen den Ausweg im Hinweis. Fällt die Sperre durch eine Meldung, stößt die Statusmeldung die
Warteschlange an; die Pille verschwindet dann sofort, auch wenn
agy gleich arbeitet. Sonst liest die Pille alle 30 s das Urteil neu und verschwindet, wenn ein
anderer Grund sperrt oder agy endet. Nach dem eigenen Enter gibt es keine Pille: Meist meldet sich
agy gleich mit „arbeitet“, und eine Taste fiele in den Turn. Hält diese Sperre ausnahmsweise lange
(siehe „Bekannte Grenzen“), steht der Grund nur im Auftrag.

Nach einer Schreibung nennen `chats send` und die Warteschlange den Grund („agy hat seit
der letzten Bereit-Meldung in seine Sitzung geschrieben“). Jede solche Ablehnung steht als
`agy_written_refused` im Log: Regel (`observedWrite`, `walNewer` oder `databaseNewer`), die zwei
verglichenen Zeiten, ihr Abstand und alle übrigen Zeiten der Prüfung, ohne Inhalte und ohne
Konversations-ID. Dieselbe Ablehnung steht je Chat höchstens einmal je Sekunde dort, nicht nur einmal
insgesamt; ändert sich eine Zeit oder die Regel, kommt sofort eine neue Zeile. Die Vorprüfungen bei
einer Statusmeldung und einmal je Minute schreiben nichts.

**Warum ein ruhender Chat gesperrt blieb (30.11.2026, agy 1.5.20).** Zwei Ablehnungen in einem
ruhenden Chat, jeweils Minuten nach dem letzten „ruht“ (beim zweiten laut Meldung mit freiem Feld
und ohne Dialog). Gemessen an
eigenen Sitzungen, beobachtet nur per kqueue und `stat`:
- **Der Checkpoint allein sperrt nicht.** In zwei sauber beendeten Turns änderte sich die Schreibzeit
  der `-wal` beim Löschen nicht (sie lag vor dem „ruht“), und die `.db`-Zeit lag höchstens 1 ms neben
  der Löschzeit. Ein weiterer Turn passt dazu (rund 30 s nach der letzten Schreibung). Mit gesehenem
  Löschen gibt die Regel frei.
- **In Ruhe schrieb agy nichts:** In rund 15 Minuten nach einem Checkpoint gab es keine Änderung an der
  `.db`, keine beobachtete neue `-wal` und keine Statusmeldung (eine Sitzung, also keine Häufigkeit).
- **Ein anderes agy legt eine leere `-wal` an.** Beim Start eines zweiten agy (ohne Turn) stand an der
  ruhenden Sitzung zweimal kurz nacheinander eine `-wal` mit 0 Byte und neuer Zeit (je wenige ms);
  Zeit und Größe der `.db` blieben gleich. Welcher Prozess sie anlegt, ist nicht erfasst, die
  Zuordnung ist zeitlich. Eine zweite mitbeobachtete ruhende Sitzung zeigte keine. Gegen Ende gab es 49
  weitere Ereignisse ohne eigenen Start; die Messung war also nicht sicher isoliert. Jeder von vier Starts löste in unter 50 ms 43 bis 49
  Ordner-Ereignisse aus (45 Sitzungen im Ordner, nach der Messung gezählt). Gesehen wurde die leere
  `-wal` nur bei einem von drei Starts; sie ist so kurzlebig, dass das Fehlen nichts beweist. Beim
  Beenden der eigenen Sitzung erschien ebenfalls eine leere.
- **Folgerung (aus dem Code, nicht an der App nachgestellt):** Erwischt die App die leere `-wal`,
  verbucht `noteOpened` ihre Zeit als Schreibung, und der Chat ist bis zur nächsten Statusmeldung
  gesperrt. Das könnte beide Ablehnungen erklären, ohne dass eine Meldung verloren ging: In beiden
  Zeiträumen startete ein anderes agy (Anlagezeiten neuer Sitzungen bzw. eigene Messläufe). Belegt ist
  es für diese Fälle nicht, denn es gab noch kein Log. Ein Indiz wäre künftig `observedWrite` mit
  `lastWrite` und `unlinked` fast gleichzeitig und einer älteren `.db`. Die Regel oben ändert daran
  nichts, denn `observedWrite` greift vorher.
- **Nicht gebaut: eine leere `-wal` ignorieren.** Nur auf 0 Byte zu prüfen, ist nicht sicher: Kürzt
  ein TRUNCATE-Checkpoint eine beschriebene `-wal` auf 0, bevor die App sie ansieht, bliebe eine
  Schreibung (etwa eine offene Freigabe) unbemerkt. Ob agy so kürzt, ist nicht gemessen. Eine engere
  Fassung müsste „nie beschrieben“ belegen (0 Byte **und** Änderungszeit gleich Erstellungszeit aus
  demselben `fstat`) und dürfte die Löschzeit nicht versetzen. Vorher zu messen: Erstellungs- und
  Änderungszeit beim Anlegen, Schreiben und Kürzen auf APFS, TRUNCATE-Checkpoints bei agy und leere
  `-wal` bei `/resume`, Ctrl+R, `/clear` und beim Beenden. Dann Entscheidung.
- **Nebenbefund, nicht geändert:** In vier von vier Turns kam rund 0,3 s vor „working“ noch ein „idle“.
  In den zwei Turns mit genauer Reihenfolge lag es nach dem Enter. Es hebt die Sperre nach dem eigenen
  Enter auf; fällt die Statuszeile genau dann aus, bleiben nur Feldprüfung und 3-s-Toleranz.
- **Brücke:** Im gelesenen Code hängt die Übernahme einer neuen Statusdatei nicht davon ab, ob Tab
  oder Fenster sichtbar sind. Sie bleibt aus, wenn der Ordner nicht beobachtet werden kann
  (`agy_status_watch_failed` im Log), oder bis zum nächsten Ereignis, wenn das Lesen scheitert; ein
  hängender Main Thread verzögert sie. Ob eine Meldung je ausblieb, ist nicht belegt.

Bekannte Grenzen (sicher, aber lästig): Ein Enter der App, das in agy keinen Turn auslöst
(Controller-Enter auf ein leeres Feld), sperrt bis zur nächsten Statusmeldung; ein Ablauf nach
Zeit wäre unsicher, weil agy die erste Schreibung erst mit dem nächsten Schritt macht (D2: 3 s
nach dem Enter). Fällt ein Checkpoint in die Sekunden einer Übergabe beim Neustart, bleibt der
Chat bis zur nächsten Statusmeldung gesperrt (den Deskriptor durch die Übergabe zu reichen, wäre
die Abhilfe; nicht gebaut). Wechselt der Nutzer bei ausgefallener Statuszeile mit `/clear` die
Konversation, beobachtet die App weiter die alte (aus dem Code: Die neue ID kennt sie nur aus der
Statuszeile; nicht gemessen).
Schon Tippen ohne Turn löst bei agy ein neues „ruht“ aus (gemessen: ein Buchstabe und die Rücktaste im
leeren Feld, je rund 0,1 s danach). Passen die Zeiten, kann es die Sperren wegen Schreibung, eigenem
Enter oder Uhrsprung aufheben; die Feldprüfung für Text der App bleibt. Ob Tippen in einem offenen
Dialog dasselbe tut, ist nicht gemessen; es ist deshalb kein allgemeiner Ausweg.
Die Sperre nach eigenem Enter kann ohne folgende Statusmeldung dauerhaft halten, auch bei einem
Slash-Befehl per `send`/`enqueue`, der keinen Zustandswechsel auslöst, und falls die Drosselung ein
„arbeitet“ verschluckt und agy das folgende „ruht“ als unverändert nicht meldet (nicht gemessen).
Handtest: `send` mit einem Slash-Befehl an einen ruhenden agy, danach noch einmal `send`.

Diktat in einen arbeitenden agy: seit dem 30.11.2026 gar nicht mehr, auch ohne Enter (siehe
„Sicherheits-Fix: offene Frage“ unten; die frühere Regel ließ Text zu, solange agy nach seiner
letzten Statusmeldung nicht weitergeschrieben hatte). Der Bericht
eines Subagent-Jobs nennt zwei Gründe: Ziel nimmt gerade nichts an (agy) oder Chat kam in der
Wartezeit nicht hoch (jeder Chat-Typ, eigener Text).

Die Regel hängt am WAL-Modus von agys Datenbank. Stellt ein agy-Update ihn ab, gibt es keine
`-wal` mehr und kein beobachtetes Löschen; dann gilt die `.db`-Zeit gegen das „ruht“, also eher
Sperre als Senden.

Verworfen: die `.db` als einziges Lebenszeichen (Dauersperre 30 s nach jedem Turn, D1); „fehlt
die `-wal`, zählt die `.db`“ (dieselbe Dauersperre, D3); „`-wal` beim ruht da, jetzt weg → bereit“
(agy löscht sie auch bei offenem Dialog, D4); nur den Ordner beobachten (übersieht die Schreibung
an Ort und Stelle, D4 Lauf A1); ein `stat`-Takt (unter App Nap oder im Schlaf kann er länger als
29,7 s ausbleiben); eine Zeitregel „Checkpoint = letzte Schreibung + 29,7 s“ (hängt an einer
gemessenen Zahl von agy); größere Toleranz (ließe eine neue Freigabe durch); Inhalte der
Datenbank lesen (Daten des Nutzers).

Kosten: ein Deskriptor je agy-Chat und einer für den Ordner. Je Turn rund 50 Schreib-Ereignisse
auf die eigene `-wal` (je ein `fstat` abseits des Main Threads und ein kurzer Sprung auf den Main
Thread); fremde agy-Sitzungen lösen nur Ordner-Ereignisse aus (rund 4 je fremdem Turn), je
Ereignis ein `open`-Versuch für agy-Chats ohne offene `-wal`.

Festgehalten (nicht gebaut, nicht gemessen; R3 halten siehe Nachbesserung unten): Mausrad- und
Touch-Sequenzen und Esc prüfen für agy nur „nicht wartet“ oder nichts; vermutlich harmlos im
Dialog. Der CLI-Status zählt bei einem Chat ohne gebundene Konversation eine liegengebliebene
Statusdatei; die `flock`-Probe läuft bei jedem `list`/`wait` aus dem CLI-Prozess. In den ersten
3 s nach „idle“ schützt nur die Statuszeile. Handtest: wie agys Freigabe-Dialog eingefügten Text
behandelt.

**Sicherheits-Fix: offene Frage (30.11.2026, gemessen mit agy 1.5.20).** agy hat ein Fragetool
(`ask_question`) mit Auswahl-Dialog. Eine offene Frage meldet die Statuszeile als `tool_use`
**ohne** `tool_confirmation_pending`, genau wie ein laufendes Werkzeug; rund 80 s lang kam keine
weitere Meldung, und die 17 Feldnamen der Statuszeile deuten auf keine Frage hin. Eine Freigabe
kommt weiter als `tool_use` mit `tool_confirmation_pending: true`; `authenticating`, `idle` und
`working` sind ebenfalls unverändert.

- **Regel:** Die App bringt von sich aus nur bei sicher „ruht“ Text in einen agy-Tab, auch ohne
  Enter. „Arbeitet“ reicht nie: Auch einem gedrosselten `working` kann schon eine Frage folgen.
- **Abgedeckt:** Diktat in den Chat und Board-Chat; Cmd+V der App (Diktat ins vordere Programm,
  Schnellaktion, Zwischenablage-Verlauf). `PasteService` prüft direkt vor jedem Tastendruck, ob
  die Ziel-App noch vorn ist und wer das Einfügen bekäme (`AntigravityPasteGuard` fragt AppKit
  nach dem Ziel von `paste:`; ein Panel ohne Textfeld reicht es ans Hauptfenster weiter).
  Zwischen Tastendruck und Zustellung bleibt ein kurzes Restfenster; Controller-Befehle ohne Senden und die Einfügen-Taste; abgelegte
  Dateien (jetzt als ein Einfüge-Block, getippt könnte eine Ziffer im Pfad etwas auswählen);
  `chats send --no-submit` und der Bericht eines Subagent-Jobs waren es schon. Was der Nutzer
  selbst tippt oder mit eigenem Cmd+V einfügt, bleibt frei.
- **Hinweise beim Diktat:** Freigabe oder Plan „wartet auf deine Antwort“, gemeldete Arbeit
  „arbeitet noch“, alles andere neutral „kann gerade nicht sicher Eingaben annehmen“ (Start,
  fehlende oder unbekannte Meldung, nach dem Sicherheitsnetz, „ruht“, aber nicht sicher). Beim
  Start kann agys Vertrauens-Dialog offen sein. Der Sperrhinweis rät deshalb in keinem dieser
  Fälle zu ⌘V. Wird agy erst zwischen Prüfung und Schreiben unsicher, kommt noch der allgemeine
  Hinweis „konnte nicht geschrieben werden“ mit ⌘V.
- **Übrige Hinweise:** Die Schnellaktion sagt es in Pille und Mitteilung, der Verlauf in einer
  Mitteilung mit Ton. Abgelegte Dateien lehnt die App mit Ton und Mitteilung ab, sie kommen
  nicht in die Zwischenablage. Zurückgehaltene Anhänge eines Diktats meldet eine Mitteilung;
  danach liegt wieder der Text in der Zwischenablage, nicht die Bilder.
- **Grenze der Anzeige:** Eine offene Frage sieht aus wie ein laufendes Werkzeug. Der Punkt zeigt
  „arbeitet“ statt „wartet auf dich“, und es kommt kein Hinweis. Die Skills bitten agy deshalb,
  Fragen als Text zu stellen (Paket 4). Im Verlauf (`transcript.jsonl`, nach dem Schließen
  gelesen) steht der Aufruf `ask_question`; wie er bei offener Frage aussieht, ist nicht gemessen.
- **Grenze der Sperre:** Auch `idle` schließt keinen Dialog aus, siehe den nächsten Fix.

**Sicherheits-Fix: Dialog bei `idle` (30.11.2026, gemessen mit agy 1.5.20).** Auslöser: Ein
`chats send` meldete „delivered“, der Text kam nie an, und im Tab stand danach `/model` … „Model set
to …“. Dass unser Enter das ausgelöst hat, ist nicht belegt. Nachgestellt in eigenen Läufen ohne
Enter in `/model` (es könnte die Modellwahl dauerhaft ändern): Bei offenem `/model`, `/skills` und
„?“ blieb die Meldung `idle`. Eingefügter Text ging in `/model` und `/skills` verloren (bei „?“ nicht versucht).

Aufbau des Bildschirms (`AntigravityInputScreen`, bei 120×40, 60×20 und 40×12 mit SwiftTerm nachgerendert;
Freigabe, Frage, laufender und beendeter Turn nur bei 120×40; zuerst nur im Modus
`accept-edits`, `auto` und `plan` siehe Nachmessung unten):

| Zustand | Merkmale |
|---|---|
| frei und leer | Cursor in Spalte 2 hinter „> “ zwischen zwei Linien über die ganze Breite, darunter genau eine Fußzeile, links „? for shortcuts“ (auch mit blassem Vorschlag im Feld) |
| Text im Feld | Cursor im Feld, Fußzeile links leer; Folgezeilen um zwei Zeichen eingerückt |
| arbeitet | wie leer, aber Fußzeile „esc to cancel“ |
| Beenden-Hinweis | wie leer, aber Fußzeile links „press ctrl+c again to exit“ (89×40 in `auto`) |
| Vorschlagsliste | Cursor im Feld, darunter Liste und „esc to cancel“ |
| `/model`, `/skills`, „?“, Freigabe, Frage | Cursor nie in einem solchen Feld; bei `/model` und `/skills` kann oben trotzdem ein leeres „>“ zwischen Linien stehen |

Eingefügter Text (120×40 und 60×20): bis 700 Zeichen wörtlich mit Umbruch, ab 1000 Zeichen „[Pasted text #2
1573 chars]“ (Zeichen, nicht Bytes; Emojis ungemessen), 12 Zeilen bei 60×20 und 24 Zeilen bei
120×40 „[Pasted text #1 +24 lines]“ (12 Zeilen bei 120×40 noch wörtlich). Ist das Feld zu hoch, steht
oben „↑ 3 more lines“ und darunter nur das Ende.

Regeln:
1. Jeder Text der App (Senden, Warteschlange, Diktat, Board-Chat, Cmd+V der App, abgelegte
   Dateien, Bericht, Controller-Befehle) braucht zusätzlich zur Statuszeile ein sichtbar freies,
   leeres Feld, auch mit `--force`. Hochgescrollt, unbekannt oder gerade im Neuzeichnen
   (versteckter Cursor oder synchronisierte Ausgabe; die nutzt agy laut Nachmessung nicht) heißt
   gesperrt, einen Schalter dagegen gibt es nicht. Dasselbe gilt, solange ein Enter der App aussteht,
   0,5 s nach jeder Einfügung der App (auch ohne Enter) und bis eine Einfügung einmal im Feld zu
   sehen war oder der Nutzer den Tab benutzt hat (siehe Nachbesserung). Vorgemerktes bleibt liegen, die Pille am Chat nennt das Feld, und alle
   30 s (nach einer frischen Eingabe oder beim Neuzeichnen nach 1 s) sieht die App wieder nach. Für `send` und die Warteschlange zählt diese Ablesung statt der
   Tasten-Schätzung; ein von Hand geleertes Feld hält sie nicht mehr auf.
2. Das Enter der App folgt erst, wenn der Text wie oben beschrieben im Feld steht, der Cursor am Ende
   steht und agy weiter sicher ruht. Höchstens 3 s (asynchron, nur Terminal-Speicher), danach nie mehr,
   auch wenn der Text passt: Nach einem Hänger oder dem Schlaf des Macs hat der Absender schon eine
   Antwort. Gemessen wird mit einer Uhr, die im Schlaf weiterläuft. Bedienhinweise in der Fußzeile
   gelten als Dialog. In allen Aufnahmen mit Text im Feld stand dort nur der Modus
   (`accept-edits`, `auto` oder `plan`) mit Modell und Effort.
   Text, der mit „/“ beginnt, öffnet die Vorschlagsliste und bekommt deshalb kein Enter; Aufträge aus
   `send` und Warteschlange beginnen mit der Marker-Zeile.
3. „Zugestellt“ heißt: Nach dem Enter war das Feld leer **und** agy hat nach dem Enter Arbeit, eine
   Freigabe oder einen Plan gemeldet (höchstens 4 s). Sonst „Ausgang unklar“: Exit 6 (`unconfirmed`),
   kein zweiter Versuch. Je Einfügung merkt sich die App, wann das Enter hinausging oder warum nicht;
   `--json` nennt das als `enterSent` (`null` = noch offen). Endet der Tab vorher, heißt es „nicht gesendet“.
   Ungeklärte Aufträge entfernt `chats dequeue <ref> <ID>` (bei allen Chat-Typen), nie `--all` oder
   eine Nummer; sie heißen danach „geprüft und entfernt“, nicht „storniert“. In der Warteschlange gilt der Auftrag dann als ungeklärt; ein bekannter Absender bekommt
   eine Meldung. Ein kurzer Turn, dessen `working` die Drosselung verschluckt, endet ebenso unklar.
   `send --no-submit` meldet nur Erfolg, wenn der Text sichtbar im Feld steht.
4. Enter, Shift+Tab, Ctrl+J, Leertaste und Ctrl+V vom Controller drückt der Nutzer selbst: Sein
   Entwurf darf dann im Feld stehen. Der Cursor muss im Feld stehen, darunter nur die Fußzeile, und
   die Sperren aus Paket 3 gelten weiter. Dasselbe gilt für die sechs Editier-Tasten (Rücktaste, Wort
   löschen, bis Zeilenanfang löschen, Zeilenende, Wort links, Wort rechts) und für „Eingabe leeren“,
   dort vor jedem der acht Stöße. Über die heutige Chat-Belegung erreicht agy davon nur die Rücktaste:
   R3 halten und „Wort löschen“ gibt es dort nur bei Claude und Codex. Alle verlangen 0,5 s Ruhe; nur
   Editier-Tasten dürfen einander schnell folgen, nach einer anderen Taste oder einem Klick warten auch sie. Pfeile, Escape und Tab sind davon nicht betroffen.
5. Nach einer Taste oder einem Klick des Nutzers im Tab geht 0,5 s lang kein Text der App hinein, und
   auch das Enter verlangt diese Ruhe. Eine Eingabe nach dem Einfügen verhindert das Enter ganz. Gemessen von der Eingabe bis zur Ausgabe: ohne Last höchstens
   17 ms (Taste) und 21 ms (`/model`, Einfügen), während eines Baus (Last 5,6 bis 7,9 bei 18 Kernen)
   höchstens 22 ms. 0,5 s sind rund das 22-Fache. Nicht gemessen: volle Auslastung und die App selbst. Das
   Restfenster zwischen letzter Ablesung und Enter wird kleiner, aber nicht null.
6. Ablehnungen nennen, was zu sehen war und was hilft (CLI, Diktat, Schnellaktion, Verlauf,
   abgelegte Dateien), aber nie „noch einmal senden“: Ein vorgemerkter Auftrag geht von selbst
   hinaus. Beim Bericht bleibt der allgemeine Hinweis, der Controller meldet nur „geht nicht“. Nach einem Layout-Wechsel heißt es „Aufbau des Eingabefelds nicht erkannt (agy <Version>)“.

Preis: Steht schon Text im Feld, kommt kein weiterer dazu. Ein agy-Chat als Board-Chat nimmt
deshalb keinen zweiten Triage-Eintrag an, solange der erste nicht abgeschickt ist. Dateien lassen
sich nicht zu einem Entwurf ablegen. Anhänge eines Diktats ins vordere Programm bleiben in agy aus,
sobald der eigene Text im Feld steht (Mitteilung; danach liegt der Text in der Zwischenablage). Nach einem
agy-Update kann das Senden ausfallen, bis der Aufbau neu vermessen ist.

**Nachmessung in `auto` und `plan` (30.11.2026, agy 1.5.20).** Sechs eigene Läufe (je Modus 120×40,
60×20 und 40×12) mit zusammen zwei kurzen Turns, 62 Aufnahmen: Start, Entwurf, Entwurf mit dem
Cursor am Anfang (Ctrl+A), wieder leer, zwei Zeilen, nach einem Turn (nur 120×40), `/skills`,
`/model` und jeweils danach. In `/model` kein Enter, kein Shift+Tab. agys Einstellungsdateien waren vorher und nachher gleich.
- Die Erkennung war in allen 62 Aufnahmen richtig. Das leere Feld gilt als frei, auch mit dem
  Hinweis nach dem Start („Auto mode: …“, „Plan mode: …“), der bei 60 und 40 Spalten abgeschnitten
  ist. Ein Entwurf gilt nie als leer, auch nicht mit dem Cursor am Anfang: Nur beim leeren Feld steht
  links „? for shortcuts“.
- Der Hinweis hat Farbe 8 und ist nicht als „dim“ markiert. Eine Prüfung auf „dim“ hätte ihn nie
  erkannt; sie ist nicht nötig und nicht gebaut.
- Der Cursor ist in `/model` und `/skills` versteckt (12 von 12 Aufnahmen) und sonst immer sichtbar
  (50 von 50). agy versteckt ihn aber auch bei jedem Neuzeichnen, im Turn 74- und 92-mal. Synchronisierte
  Ausgabe kam nie vor. Deshalb braucht nur ein Feld, das Tasten annähme, einen sichtbaren Cursor,
  sonst gilt „zeichnet gerade neu“. „Arbeitet“ bleibt auch mit verstecktem Cursor ablesbar, sonst
  ließe sich der Start nach dem Enter nicht bestätigen.

**Nachbesserung: zwei Texte im Feld, Tasten, Klicks (30.11.2026).**
- **Zwei Texte im Feld:** agy zeichnet eingefügten Text erst nach rund 20 ms. Bis dahin sah das Feld
  leer aus, und ein zweiter Text der App kam dazu. War es danach oben abgeschnitten, passte das
  sichtbare Ende auf den zweiten Text, und ein Enter hätte beide abgeschickt. Jetzt sperrt die
  Textprüfung in dieser Zeit. Zweite Sicherung: Kommt ein Text trotzdem hinein, bevor der vorige
  sichtbar ist, geht kein Enter der App.
- **Hänger und Schlaf:** Ein reiner Uhrvergleich wäre nach einem Hänger des Main Threads abgelaufen,
  bevor agys Ausgabe gelesen ist. Die Ruhe endet deshalb über die Main Queue (verzögerter Block, dann
  ein weiterer Umlauf); vorher Eingereihtes sieht die Sperre noch. Schlafzeit zählt nicht. Ein
  ausstehendes Enter ist ein Zustand im Controller ohne Ablauf.
- **Nie sichtbarer Text:** Hängt agy selbst, kann ein Text noch später erscheinen. War eine Einfügung nie
  im Feld zu sehen, bleibt der Chat für Text der App gesperrt (eigene Pille mit Ausweg, auch über
  einen Neustart mit Übergabe), bis sie zu sehen ist oder der Nutzer im Tab tippt oder klickt.
  Cmd+V mit Text zählt beim Ankommen als Einfügung, auch das des Nutzers; `chats interrupt` hebt die
  Sperre nicht auf.
  Klicks zählen nur im Text des Terminals, nicht auf Pille, Notizkarte, Scroll- und Suchleiste. Pille
  und Scrollen ans Ende stoßen die Warteschlange an; ein Klick darauf gab sonst einen zweiten Text frei.
  Ein Klick, der nur das Fenster nach vorn holt, zählt: Der Monitor prüft weder Key-Fenster noch
  Aktivierung (am Code entschieden, nicht gemessen).
- **Cmd+V der App** markiert die betroffenen agy-Tabs schon vor dem Auslösen, die Ansicht meldet jedes
  `paste:` (auch Bearbeiten > Einfügen). Nach dem Esc aus `chats interrupt` gelten ebenso 0,5 s Ruhe.
- **Dauerhaft versteckter Cursor:** Ergeben die Ablesungen 5 s lang nur „zeichnet gerade neu“ (mit
  weniger als 3 s dazwischen), gilt der
  Aufbau als nicht erkannt (Pille, Nachsehen alle 30 s). Ohne Fokus versteckt agy den Cursor nicht:
  Es fordert keine Fokus-Meldungen an (`?1004`), und auch nach einer von Hand geschickten blieb er
  sichtbar (120×40 und 60×20 in `auto`, gleich danach, nach 5 s, mit Entwurf und wieder leer).
- **Warteschlange:** `enterSent` und `reviewed` gingen beim Lesen von der Platte verloren; ein
  geprüfter Auftrag hieß in `chats queue` deshalb „storniert“.
- **`enqueue`** wartet bis zu 11 s statt 8 s auf das Ergebnis einer sofortigen Zustellung, nach der Uhr
  statt nach Durchläufen. Die Frist des Handlers ist für `enqueue` und `send` jetzt 15 s statt 10 s.
  Das gilt für alle Chat-Typen.
- Die Tests dazu laufen mit echtem Controller und echtem Prozess, der jedes ankommende Byte
  festhält. Ohne die Korrekturen schlagen sie fehl.

Preis der Nachbesserung: Solange agy arbeitet, löscht die Rücktaste am Controller nichts. Wer dort
Enter, Shift+Tab, Ctrl+J, Leertaste oder Ctrl+V binnen 0,5 s nach einer anderen Taste drückt, muss
noch einmal drücken. Eine so gesperrte Taste bleibt bei einzelnen Tasten (auch Kreuz und
Moduswechsel) stumm, ohne „geht nicht“: Der Controller wertet das Ergebnis dort bei keinem Chat-Typ aus.

Bekannte Grenzen (nicht gebaut):
- Der Ablauf von der Textprüfung bis zum Enter ist nur für den abgeschnittenen Fall und für zwei
  Texte als Ganzes getestet, die übrigen Fälle nur an der reinen Regel. Die Reihenfolge „erst
  Feld, dann Text“ in `send` und Warteschlange hält ein Test am Quelltext fest.
- Dateien, die in einen Tab ohne Prozess abgelegt werden, werden getippt statt eingefügt.
- Zwischen Prüfung und Zustellung von Cmd+V der App bleibt ein kurzes Restfenster. Kommt es nach
  einem Hänger erst nach mehr als 0,5 s an, gilt die Marke vom Auslösen nicht mehr.
- Läuft bei `send` oder `enqueue` die Frist des Handlers ab (15 s), meldet die CLI Exit 4 statt 6,
  obwohl der Text abgeschickt sein kann (aus dem Code gelesen).
- Ein Enter vom Controller kann einen gerade eingefügten Text abschicken, bevor er zu sehen ist. Das
  Enter der App bleibt dann aus; `enterSent: false` meint nur dieses.
- Ein agy-Tab in einem zweiten Fenster kann das Einfügen in einen Claude-Chat im ersten verhindern,
  wenn AppKit direkt nach dem Aktivieren noch kein Ziel nennt. Sicher, aber überraschend.
- Nicht gemessen: `/resume`, Ctrl+R, `@`-Vorschläge, der `!`-Modus und `/vim`. Hätte eine dieser
  Ansichten ein eigenes Feld genau in diesem Aufbau, gälte es als Eingabefeld.
- Es bleibt ungefährlich liegen: „esc to cancel“ am Bildschirm bei `idle`, ein Auftrag, der auf
  `@wort` endet, und schmale Raster-Kacheln mit umbrochener Fußzeile (Aufbau nicht erkannt).
- Die Tastatur-Brücke des Controllers und der Stummschalter für Codex schicken Tasten des Nutzers
  ohne diese Prüfung.

**Beenden-Hinweis nach Ctrl+C (30.11.2026, agy 1.5.20).** Ein ruhender Chat mit leerem Feld war mit „Aufbau
nicht erkannt“ gesperrt; links in der Fußzeile stand „press ctrl+c again to exit“. Gemessen an einer eigenen Sitzung
(ein Start ohne Turn, `auto`, 89×40): Nach einem Ctrl+C im leeren Feld erscheint der Hinweis und
bleibt mindestens rund 30 s ohne weitere Ausgabe und ohne Statusmeldung stehen. Der Cursor ist dabei
sichtbar. Ein Buchstabe und danach die Rücktaste stellen „? for shortcuts“ wieder her; beide lösen eine
neue „ruht“-Meldung aus. Nicht gemessen: andere Modi und Breiten, der Hinweis bei einem Entwurf, ein
zweites Ctrl+C in diesem Zustand (laut Hinweistext beendet es agy), Einfügen und Enter und wie lange
agy intern auf das zweite Ctrl+C wartet. Deshalb bleibt der Zustand gesperrt, auch mit `--force`.
Im leeren Feld hat er nur einen eigenen Grund (`exitHint`) mit Ausweg; die Pille an der
Warteschlange nennt Grund und Ausweg, auch in der Kurzfassung (ein naheliegendes Ctrl+C beendete
agy). Ein einzeiliger Entwurf mit dem Cursor am Anfang (Ctrl+A) sieht am Bildschirm gleich aus wie
das leere Feld mit blassem Hinweis (nur die Farbe unterscheidet sie); dann nennt die App denselben
Grund. Gesperrt bleibt es in beiden Fällen. Bei mehreren Zeilen oder dem Cursor weiter rechts bleibt
es bei „Aufbau nicht erkannt“. Die App schickt keine Taste.

**Dieselbe Klasse bei Claude und Codex? (nur notiert, aus dem Code gelesen, nicht gemessen)**
- **Claude:** Vor dem Senden liest die App den unteren Bildschirm. Sie erkennt ihr bekannte Ansichten (Transkript,
  `/tasks`, `/workflows`, Zurückspulen, Fußzeilen-Auswahl, Agent-Liste, `/config`, Verlaufssuche) und
  Dialoge mit Optionen. Ein Eingabefeld **muss** dabei nicht zu sehen sein: Bei einer Ansicht, die
  sie nicht kennt, entscheidet die Tasten-Schätzung, das Enter folgt nach 80 ms. Das Nachsehen danach
  wertet „nicht ablesbar“ als zugestellt.
- **Codex:** Abgelesen wird hier nur die Freigabe, nicht ein Auswahl-Dialog wie `/model` und nicht, ob
  Text im Feld steht. Nach dem Enter sieht die App nicht nach.
- **Emojis:** Die vorhandene Ablesung liest Zellen einzeln und verliert dabei Emojis und
  zusammengesetzte Zeichen. Die neue für agy liest über das Terminal und ist davon nicht betroffen.

**Fertig, wenn:** Jarvis startet einen Antigravity-Chat mit Auftrag, sieht „arbeitet“ und „bereit“,
reiht einen zweiten Auftrag ein, unterbricht und stoppt ihn; eine offene Freigabe meldet die CLI als
„wartet auf dich“, und kein Befehl schickt dabei Tasten in den Dialog. CLI-Tests grün.

### Paket 4: Skills (nutzerausgelöst)

- Zuerst messen: lädt agy einen echten Plugin-Ordner unter `~/.gemini/config/plugins/` wie im
  Projekt, und erscheinen die Skills in `/skills`? Je nach Ergebnis Weg (b) oder (a) aus
  Entscheidung 2.
- Knopf „Für Antigravity installieren…“ in den Einstellungen, Kopie mit Vorspann je Skill,
  Aktualisieren per Nachbarordner und `rename(2)`, Entfernen-Knopf.
- Eintrag in die Ausnahmen-Liste der `CLAUDE.md`.

**Fertig, wenn:** Nach einem Klick sind die gewählten Skills in einem Antigravity-Chat unter
`/skills` sichtbar und aufrufbar; Entfernen hinterlässt nichts; ohne Klick schreibt die App nichts
unter `~/.gemini`.

### Paket 5: Verlauf (optional)

- Reader für `brain/<id>/.system_generated/logs/transcript.jsonl` nach Vorbild des
  Codex-Readers: Verlauf, Titel, Suche, Diktat-Kontext.
- Fehlt die Datei oder ändert sich das Format, zeigt die Ansicht „Verlauf nur im Terminal“ statt
  eines Fehlers.

**Fertig, wenn:** Die Verlaufs-Ansicht eines Antigravity-Chats zeigt Auftrag und Antworten, auch
von fortgesetzten Sitzungen; Tests mit eingefrorenen Beispielzeilen.

### Paket 6: Jarvis-Skill für agy (eigenes Go nach Paket 4)

Der Jarvis-Skill (`WhisperM8/Resources/whisperm8-jarvis-skill.md`, rund 900 Zeilen) setzt an
mehreren Stellen Claude voraus. Für agy entsteht eine eigene Fassung, die Paket 4 dann mit
installiert. Umzuschreiben ist:

- **Rückfragen an den Nutzer** (Abschnitt 2, „Fragetool“): agy hat kein Fragetool; Fragen als
  nummerierte Liste mit Empfehlung im Text.
- **Delegation** (Abschnitt 4, 17 Stellen zu Subagents): Claudes Agent-Werkzeug und
  `SendMessage` fehlen. Delegiert wird nur über `whisperm8 chats new`/`enqueue`; agys eigene
  Subagents und `/swarm` erst nach eigener Messung erwähnen.
- **Board** (Abschnitt 6): Das Jarvis-Board hängt am Claude-Plugin (Werkzeug `board`); die CLI
  hat dafür keinen Befehl. Entweder bekommt agy den MCP-Server des Plugins (`agy mcp add`, ein
  weiterer Schreibzugriff unter `~/.gemini`, eigene Entscheidung), oder der Abschnitt entfällt
  für agy.
- **Watch-Disziplin** (Abschnitt 7, „Monitor“): Hintergrund-Warten mit Claudes Monitor-Werkzeug
  gibt es nicht; agy hat Hintergrund-Befehle (`task_count`). Die Regeln zum Warten werden auf
  `whisperm8 chats wait`/`watch` umgestellt.
- **Neustart der App** (Abschnitt 12) und **Bedienoberfläche** (Abschnitt 10): prüfen, ob die
  Wege dort Claude-Sitzungen voraussetzen (Hooks, Konten, `--bg`).
- **Vorspann:** gleiche Arbeitsweise wie in Claude, aber Werkzeuge nur über die Shell.

**Fertig, wenn:** Ein Antigravity-Chat mit installiertem Skill übernimmt auf „sei mein Jarvis“
die Supervisor-Rolle, listet die Chats, startet einen Chat mit Auftrag, reiht nach, meldet Stand
und offene Fragen im Lagebild-Format, und die Fassung nennt kein Werkzeug, das es in agy nicht
gibt (Prüfung per Test über den Skill-Text). Die Claude-Fassung bleibt unverändert.

## Risiken

- **Ältere Version liest den Workspace nicht:** Eine Version ohne Commit 3b759a1b (nachsichtiges
  Lesen) kann einen Workspace mit Antigravity-Chat nicht dekodieren und beginnt mit einem leeren
  Workspace (`AgentWorkspaceRepository.swift:65-81`); eine Kopie `.decode-failed.*.bak` bleibt
  liegen. Ob das nachsichtige Lesen eine Version früher ausgeliefert wird, entscheidet der Nutzer
  beim Release.
- **Verweise auf unbekannte Chats:** Ein Build, der nachsichtig liest, den Provider aber nicht
  kennt, verliert Verweise auf solche Chats in Tabs, Pins, Grid und Warteschlange
  (`AgentUIState.swift:525-534`). Nur festgehalten.
- **Shift+Enter:** WhisperM8 schickt für Shift+Enter Ctrl+J (0x0A). Dass agy das als neue Zeile
  liest, ist nur aus der Doku belegt; Handtest an der echten App.

- **Undokumentiertes:** `--settings` steht nur in `agy --help`, das Transkript-Format nirgends. Ein
  agy-Update kann beides ändern. Gegenmittel: Versionsprüfung beim Start, Statuszeilen-Ausfall
  sichtbar machen (Status „unbekannt“ statt falsch grün), Verlauf mit Rückfall.
- **Statuszeile des Nutzers:** Ein eigenes `statusLine`-Skript in agys Einstellungen wird in
  WhisperM8-Tabs von unserem überdeckt. Beim Messen war keins eingerichtet.
- **Freigabe-Dialog:** Option 3 schreibt dauerhaft in `settings.json`. Ein Enter oder eine Ziffer
  zur falschen Zeit gibt etwas frei oder ändert Einstellungen. Deshalb blockt Paket 3 jede Eingabe
  bei offener Freigabe.
- **Doppelstart:** agy schützt eine Sitzung nicht vor zweimaligem Fortsetzen; ohne `flock`-Prüfung
  arbeiten zwei Tabs auf derselben Sitzung.
- **Nutzungsbedingungen:** Punkt 6 der Bedingungen (`antigravity.google/terms`) nennt den Zugriff
  über Drittsoftware als Verstoß, Beispiel ist das Fremdnutzen des Antigravity-Logins. WhisperM8
  tut das nicht: Es startet Googles Programm im Terminal und nutzt nur dessen dokumentierte
  Erweiterungen (Statuszeile, Skills). Dass Jarvis per Tastendruck Aufträge schickt, ist
  Automatisierung der echten Oberfläche; die Doku bewirbt Skripte selbst, die Bedingungen sagen
  dazu nichts. Restrisiko gering, aber nicht null.
- **Kosten:** Ein `sh`-Aufruf je Zustandswechsel, im Leerlauf keiner. Vernachlässigbar.

## Was ausdrücklich nicht geht

- `agy -p`/`--print`/`--prompt` ohne `-interactive`, `--dangerously-skip-permissions`, Tokens,
  `oauth_creds.json`, direkte Aufrufe von Googles Servern, Proxy: nicht verwendet, nicht geplant.
- Freigaben im Namen des Nutzers erteilen.
- Unterscheiden, ob agy am Ende einer Antwort eine Frage stellt oder fertig ist.
- Status für agy-Sitzungen, die nicht WhisperM8 gestartet hat.
- Symlinks für Skills oder Plugins.
- `--continue` für Chats.

## Berührung mit WM8-141 (Gemini als Hintergrund-Job über `agy acp`)

Beide teilen sich Erkennung und Pfad von `agy`, den Provider-Fall und das Logo. Gemessen am
28.11.2026: Eine Sitzung aus `agy acp` steht danach mit Titel in `agy conversations list`, liegt
also als gewöhnliche Konversation vor. Ein Job ließe sich damit über `agy --conversation <id>` im
Tab übernehmen, mit `flock`-Prüfung, damit Job und Tab nicht gleichzeitig laufen. Das Fortsetzen
im Tab ist **nicht gemessen**.

## Messprotokoll

- Passiv: Datei-Zeiten, `lsof` auf `presence/`, Schema und Feldnamen per
  `sqlite3 "file:…?mode=ro&immutable=1"` (keine Sperren, nie geschrieben), Feldnamen der
  Transkripte gezählt. Keine Inhalte aus fremden Sitzungen gelesen oder zitiert.
- Aktiv: 13 eigene Starts in einem Python-PTY im Scratchpad, zusammen fünf kurze Turns
  (`low`-Aufwand), jeder Start wieder beendet; kein `-p`, keine übersprungenen Freigaben.
  Ordner-Vertrauen über `--settings` nur für den Scratchpad-Ordner.
- Paket 3: weitere eigene Läufe nach demselben Muster (Drosselung, Shell, `reviewing`, Ctrl+J,
  Lebenszeichen), dabei nur Änderungszeiten der eigenen Sitzungsdateien beobachtet.
- Hinterlassen hat die Messung, wie jede agy-Nutzung: fünf kleine Probe-Sitzungen unter
  `~/.gemini/antigravity-cli/conversations/` und `brain/`, ihre Sperrdateien, Einträge in
  `history.jsonl` und `cache/last_conversations.json`. Entfernen lassen sie sich bei Bedarf mit
  `agy conversations clean`. Sonst wurde unter `~/.gemini` nichts geändert (Prüfsummen der drei
  Einstellungsdateien vorher und nachher gleich).
- Online-Doku: `antigravity.google/docs/cli/reference.md`, `…/cli/statusline`, `…/cli/title`,
  `…/settings?tab=cli`, `…/hooks`, `…/customization-discovery`, `…/cli/headless`, `…/terms`.
