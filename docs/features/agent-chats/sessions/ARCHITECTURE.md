---
status: aktiv
updated: 2026-07-09
---

# Sessions — Architektur

Die Session-Architektur trennt vier Ebenen: persistierter Workspace,
Indexing externer CLI-Transcripts, ephemerer Runtime-Status und
Transcript-Rendering. WhisperM8 besitzt die lokale Workspace-Wahrheit; Claude
und Codex besitzen ihre nativen Transcript-Dateien.

## Persistenz und Projektion

Der produktive Workspace liegt unter:

`~/Library/Application Support/WhisperM8/AgentSessions.json`

Der UI-Zustand liegt getrennt daneben:

`~/Library/Application Support/WhisperM8/agent-ui-state.json`

Der Index-Cache liegt ebenfalls im App-Support-Verzeichnis:

`~/Library/Application Support/WhisperM8/agent-session-index-cache.json`

`AgentSessionStore` ist nur die Fassade. Alle Instanzen mit derselben
Workspace-URL teilen sich über `AgentWorkspaceStoreRegistry` genau einen
`AgentWorkspaceStore`. Der Store lädt lazy einmal, hält den kanonischen
Workspace im Speicher, serialisiert Mutationen mit `NSLock`, normalisiert nach
jeder Änderung und persistiert für die Produktionsdatei debounced nach 0,5 s.
`createSession` flusht seine neue Session danach explizit; ein neues Projekt,
das allein über `upsertProject` entsteht, bleibt dagegen im 0,5-s-Debounce.

`AgentWorkspaceRepository` kapselt Disk-I/O, ISO-8601-Encoding, atomische
Writes und Backups bei Migration oder Decode-Fehler. `AgentWorkspaceUIModel`
ist die dünne `@Observable`-Projektion für SwiftUI: Facade-Mutationen melden
den neuen Workspace über `onWorkspaceChanged`; Views sollen nicht
`loadWorkspace()` als Refresh-Mechanismus verwenden.

Die Normalisierung kann Sessions oder Projekte entfernen. Konkret werden
Claude-Worktree-Projekte mitsamt Sessions entfernt, unresumable Claude-
Sessions ohne externe ID und ohne Initial-Prompt gepruned, abgeschlossene
Background-Stubs ohne `backgroundShortID` entfernt und alte automatisch
importierte Background-Sessions verworfen. Diese Regeln laufen beim
Initial-Load des Stores und nach Mutationen, weil die Registry
`AgentSessionStore.migratedWorkspace` als Normalizer injiziert.

Der UI-State ist bewusst ein Sidecar. Tabs, Pins, Fenster, Selektion,
Disclosure und ungelesene Subagent-Ergebnisse verändern nicht die Session-
Daten und können unabhängig migriert, gekappt und gepruned werden.

## Indexing

`AgentScanCoordinator` ist der MainActor-Singleton für Discovery-Scans. Er
startet auf Launch, Foreground, manuellem Refresh und FSEvents-Hinweis, lässt
immer nur einen Scan gleichzeitig laufen und nutzt 30 s Cooldown für
Lifecycle-Scans beziehungsweise 10 s für FSEvents-Scans. Der eigentliche
JSONL-Scan läuft detached; der Merge zurück in den Workspace passiert danach
auf dem MainActor mit der aktuellen Menge aktiver PTY-Sessions.

`AgentDirectoryEventMonitor` beobachtet `~/.claude/projects` und
`~/.codex/sessions` per FSEvents. Es filtert auf `.jsonl` und ignoriert
Transcripts, die bereits vom Runtime-Watcher als aktive In-App-Dateien
beobachtet werden. Danach debounced es den Scan-Request um 5 s.

`ClaudeSessionIndexer` enumeriert Claude-JSONL-Dateien unter
`~/.claude/projects`, überspringt `/subagents/`, liest einen begrenzten
Dateikopf und extrahiert Session-ID, CWD, Titel und Zeitstempel. `CodexSessionIndexer`
enumeriert `~/.codex/sessions`, liest die erste JSONL-Zeile und erwartet dort
ein externes beziehungsweise empirisch beobachtetes Codex-`session_meta`-
Schema mit ID, CWD, Timestamp und optionalem Modell. Der Code belegt diese
Erwartung und den Parser, nicht die Stabilität zukünftiger Codex-Versionen.
Beide Indexer verwenden `AgentSessionIndexCache` mit Provider,
standardisiertem Pfad, Dateigröße und mtime als Cache-Key.

Beim Merge übernimmt `AgentSessionStore.mergeIndexedSessions` die Indexdaten
in den Workspace. Neue Projekte entstehen automatisch aus dem CWD; Git-Branch-
Lookups werden vor der Store-Mutation berechnet. Bestehende Sessions werden
über Provider und `externalSessionID` aktualisiert. Lokale Sessions ohne
externe ID können über Provider, Projekt und ein enges Erstellzeitfenster
adoptiert werden. Codex-Threads, die einer `.subagentJob`-Session gehören,
werden ausgelassen, damit der normale Codex-Indexer keine Job-Sessions
dupliziert oder umhängt.

## Claude-Resume-Recovery

Vor einem Claude-Launch repariert `AgentSessionDetailView` den Resume-Zustand
konservativ. Agent View und Terminal brauchen keinen Repair. Für normale
Claude-Sessions mit `hasLaunchedInitialPrompt` und `externalSessionID` gilt
zuerst der Fast Path: existiert die erwartete `<id>.jsonl` am Claude-Pfad,
wird die gespeicherte ID verwendet und kein teurer Scan gestartet.

Fehlt die Datei, scannt der Slow Path mit `ClaudeSessionIndexer` und ruft
`AgentSessionStore.repairResumeStateBeforeLaunch` auf. Der Store filtert
indexierte Sessions auf denselben Provider und dasselbe kanonische Projekt,
behält die ID bei, wenn sie dort gefunden wird, bindet auf den besten
zeitnahen Ersatz neu oder setzt `externalSessionID`, `hasLaunchedInitialPrompt`,
`shouldLaunchOnOpen` und Status zurück. Danach prüft die View noch einmal die
physische Transcript-Datei. Fehlt sie weiterhin, startet WhisperM8 frisch im
selben Tab, damit kein blindes `claude --resume <dead-id>` an Claude geht.

Der noch vorhandene `ClaudeActiveSessionResolver` und der
Ambiguous-Rebind-Picker sind kein aktiver Produktionspfad: Die View besitzt
zwar weiterhin einen Consumer für `ambiguousRebindNotification`, im
Produktionscode existiert aber kein Producer dieser Notification mehr. Der
reale Launch-Pfad fragt daher keine Auswahl ab, sondern übernimmt automatisch
den besten Ersatz aus `repairResumeStateBeforeLaunch` oder setzt die Session
für einen frischen Start zurück.

## Runtime-Status

Der Live-Status wird zentral von `AgentSessionStatusCoordinator` geschrieben.
Fenster und Sidebar konsumieren den `AgentSessionRuntimeStatusStore`; andere
Komponenten melden nur Signale. Damit gibt es eine Single-Writer-Invariante
für `working`, `awaitingInput`, `idle`, `stopped` und `errored`.

Die interne Wahrheit des Koordinators ist `AgentSessionLifecycleState`.
`AgentSessionStateMachine` reduziert Prozess-, Hook- und Transcript-Signale
pur und erzeugt nur bei echten Übergängen Effekte wie Fertig- oder
Rückfrage-Notifications. `launching`, `ready` und `turnDone` mappen optisch
alle auf `idle`, damit ein frisch geöffneter Chat nicht als arbeitend pulsiert.

Für Claude mit aktiver Hook-Bridge sind Hooks die Status-Quelle. Die Bridge
schreibt pro lokaler Session ein temporäres Settings-File, lässt Claude Hook-
Events in ein App-Support-JSONL appendieren und beobachtet dieses Event-File
mit `DispatchSourceFileSystemObject`. Nach dem ersten Hook-Event ist die
Session hook-live; Transcript-Entscheidungen zu Arbeit oder Idle werden dann
ignoriert. Ausnahme: Transcript-Erkennung eines ESC-Abbruchs und
Turn-Fertig-Bookkeeping bleiben erlaubt, weil dafür nicht in jedem Fall ein
Hook kommt.

`awaitingInput` kommt aus dedizierten Hook-Signalen: `PermissionRequest`,
`PreToolUse` mit `AskUserQuestion` oder `PreToolUse` mit `ExitPlanMode`.
Normale `Notification`-Events sind defensiv parsebar, aber keine Quelle für
`awaitingInput`, weil externe Claude-Notifications auch Idle-Hinweise sein
können.

Für Codex und für Claude ohne lebendige Hooks ist das Transcript Fallback.
`AgentSessionRuntimeWatcher` beobachtet pro aktiver Session die gefundene
Transcript-Datei. Wenn `agentEventDrivenWatchEnabled` aktiv ist, hängt pro
Datei eine `FileEventSource` auf `.write`, `.extend`, `.delete` und `.rename`.
Write-Events lösen debounced Polls aus; Delete/Rename nullt die URL und der
nächste Timer-Tick resolved neu. Der 1,5-s-Timer bleibt als Fallback für
URL-Resolution, verpasste Events und zeitbasierte Eskalation.

Der Watcher ist stat-first. Bei unverändertem mtime+size-Stat wird der letzte
geparste Event nur neu bewertet; ein Tail-Read von 64 KB passiert erst bei
geänderter Datei. `AgentTranscriptStatusDecider` bewertet das letzte
statusrelevante Event: laufende User-, Assistant- oder Tool-Events ergeben
`working`, echte Assistant-Stopps ergeben `idle` und optional `turnFinished`,
lange stille Aktivität wird nach dem Stall-Timeout auf `idle` heruntergestuft.

Codex schreibt während einer Antwort oder eines Denkschritts nichts ins
Rollout, erst das fertige Element (Testlauf 13.11.2026: 4 min 46 s Stille bei
einer 300-Zeilen-Antwort). Mit dem 120-s-Stall-Timeout stand ein schreibender
Codex-Chat deshalb auf `idle`, und der Schutz von `close --stop` griff nicht.
Für Codex-Chats bekommt der Decider deshalb ein Prozesswissen
(`CodexProcessLiveness`): Ein offener Turn (Prompt, Antwort, Denkschritt,
Tool-Ergebnis) gilt als `working`, solange der Prozess lebt und der Turn nach
dessen Start begann. Ein offener Turn von vor dem Prozessstart stammt aus
einem abgestürzten Lauf und ist `idle`, ein toter Prozess arbeitet nie. Gegen
einen hängenden Prozess bleibt eine Obergrenze von 30 Minuten ohne Schreiben.
Ein offener Tool-Aufruf behält die 120-s-Grenze, weil Codex Freigabe-Anfragen
nicht ins Rollout schreibt: Ein wartender Aufruf sieht aus wie ein laufender
und darf höchstens kurz grün sein. Ausnahme: Steht im `turn_context` des Turns
`approval_policy: never`, kann ein Befehl (`exec`, Shell) nicht warten und
folgt dem Prozess. Eine Rückfrage (`request_user_input…`,
`request_permissions`) ist sofort `idle`. Die App liest den Prozess über die PID im PTY
(`kill(pid, 0)` plus Startzeit, im Poll außerhalb des Main Threads). Die CLI
(`ChatsStatusProbe`) kennt keine PTYs und sucht Codex-Prozesse mit
`WHISPERM8_SESSION_ID=<Chat-ID>` in der Umgebung (`CodexChatProcessIndex`,
ein Scan je Sekunde CLI-Laufzeit); so urteilen beide über denselben Prozess.
Unterbefehle wie `codex exec` erben die Chat-ID ihres Eltern-Chats und zählen
nicht, Zombies werden übersprungen.
Claude-Chats, Subagent-Jobs und alle Aufrufer ohne Prozesswissen bleiben beim
alten Verhalten.

Beleg für die Freigabe-Regel (Versuch 13.11.2026, codex-cli 0.160.1,
`-a on-request -s read-only`, Befehl `touch`): Codex schreibt den
`custom_tool_call exec` ins Rollout, bevor der Freigabe-Dialog erscheint (beides
22:34:57), danach nichts mehr, solange der Dialog offen ist. Der Decider
liefert nach 60 s `working` und nach 120 s `idle`.

Bekannte Grenzen:

- Ein langer Befehl ohne Freigabe (Build, Tests) steht bei jeder Regel außer
  `never` weiter nach 120 s auf `idle`, weil er von einem wartenden Befehl nicht
  zu unterscheiden ist.
- Hängt Codex mit offenem Turn bei lebendem Prozess (Limit, Netz), ohne den
  Turn zu beenden, bleibt der Chat bis zur 30-min-Grenze grün.
- Ein Codex-Prozess außerhalb des PTY der App: Die App sagt `unknown` (alte
  120-s-Regel), die CLI sagt `notRunning` (sofort `idle`).
- Mögliche nächste Schritte: Rückfragen als `awaitingInput` statt `idle`
  melden; die PTY-Ausgabe als Arbeitssignal nutzen; ein echtes Freigabe-Signal
  über Codex-Hooks oder die OSC-9-Meldungen der TUI.

**Arbeitsort (WM8-170, Arbeitskopien zuverlässig erkennen).** Der Watcher liest
keine zusätzliche Verlaufsdatei. `AgentWorkingLocationExtractor` wertet das
vorhandene Verlaufsende rückwärts aus. Bei Claude zählt zuerst die jüngste
bestätigte Dateiänderung (`source: write`). Ein `tool_result` ohne Fehler in
einer Nutzerzeile muss per `tool_use_id` zum vorherigen `tool_use` in einer
Antwort passen: `Edit` oder `Write` mit absolutem `file_path`, `NotebookEdit`
mit absolutem `notebook_path`. Bei parallelen Aufrufen zählt die Reihenfolge
der Ergebnisse. Temporäre Ziele und Scratch-Ordner zählen auch hinter Symlinks
nicht. Ohne Treffer gilt `source: shell`, der letzte absolute `cwd` (bei Claude
auf Nachrichtenebene, bei Codex in `turn_context` oder `session_meta`).

`GitHeadReader` sucht nur von diesem Ordner aus nach oben. Repo-Wurzel, HEAD
und `commondir` stammen aus demselben Fund. Die Einordnung ist unabhängig
von der Gruppierung. Ist die Zugehörigkeit nicht schon am Stamm oder am
Verweis auf `<Projekt>/.git` klar, vergleicht der Watcher im Hintergrund das
gemeinsame Git-Verzeichnis mit dem des Projektordners. So erkennt er auch den
Hauptordner vom Worktree aus. Ein Worktree eines anderen Repos ist `otherFolder`.

- Zeigt die `.git`-Datei auf `<gemeinsames Git-Verzeichnis>/worktrees/<id>` und
  bestätigt `commondir` dieses Verzeichnis, ist der Ort eine Arbeitskopie. Das
  gilt auch bei eigenem Namen, unter `.claude/worktrees/`, neben dem Haupt-Repo
  oder unter einem Sammelordner. Die ID muss nicht dem Ordnernamen entsprechen.
- Liegt der Projektordner in einem normalen Checkout oder ist er dessen Wurzel,
  bleibt dieser Checkout „Hauptordner“, auch auf einem Feature-Branch. Eine eigene
  Git-Wurzel unterhalb des Projektordners ist dagegen ein benanntes Kind-Repo
  (`repository`). Bei `sammlung/shop/src` mit `shop/.git` steht dort „shop · main“,
  bei `sammlung/lager` mit `lager/.git` entsprechend „lager · main“. Maßgeblich ist
  der Ordnername der Git-Wurzel, nicht der Name eines Unterordners darin. Der Beleg
  für eine verknüpfte Arbeitskopie hat Vorrang. Fremde Ordner bleiben `otherFolder`.
- Ohne bestätigtes Git erscheint keine Marke, auch nicht für einen gelöschten Ordner.
  Hier ist der Projektpfad der stabile Ort: Wechsel zwischen Unterordnern ohne Git
  ändern weder den Vergleichswert im Watcher noch den Workspace.
  Der Watcher sucht nie nach Repos unterhalb des `cwd`. Auch ein einziges Kind
  wird nicht angenommen. Ein `cwd` oder eine bestätigte Änderung im Kind reicht. Weder ein einzelner
  `git -C`-Aufruf noch `gitBranch` aus dem Verlauf ist ein Ortsbeleg.

Bei unverändertem Verlauf bleibt der Stat-Cache maßgeblich. Nach dem Fortsetzen
liest der neue Watcher HEAD beim ersten Ortsbeleg neu. Beim Wechsel der
externen ID wird der Ortscache nicht übernommen. Ein Sprung zwischen Unterordnern
desselben Checkouts bei gleicher Quelle ändert nichts. Nur ein geänderter Stand geht über
`onWorkingCopy` an den Koordinator und landet als
`AgentChatSession.workingCopy` im Workspace, ohne den Aktivitäts-Bump von
`updateSession`. Anzeige: Marke im Kachelkopf neben dem Konto und in der
Kopfzeile der Einzelansicht (dort mit dem Pfad des Orts), per `ViewThatFits`
von „Ort · Branch“ bis zum bloßen Symbol. Seit WM8-73 nach dem Vorbild Orca: Die
Marke unterscheidet nur den Ordner. Der Hauptordner steht grau mit seinem Branch da
(„Hauptordner · develop“), Kind-Repo, Arbeitskopie und fremder Ordner lila mit Name und Branch.
Über den Branch wird nicht geurteilt: Die frühere Regel „Standard-Branch laut
`origin/HEAD`, sonst main/master“ färbte Repos dauerhaft lila, deren GitHub-Standard
nicht der Arbeits-Branch ist (buchhaltung: `arbeitsstand-april-2026` auf GitHub,
gearbeitet auf `main`). `defaultBranch` steht nur noch als Auskunft in
`chats show --json`. Losgelöster HEAD (Commit statt `ref:`) zeigt „detached“.
Nennt der Name einer Arbeitskopie den Branch schon, steht er nur einmal da. Kleines
Zeichen in Tab und Seitenleiste nur für Kind-Repos (Ordner), Arbeitskopien (Stapel) und fremde Ordner
(`AgentWorkingCopyMarker`). Tooltip und VoiceOver nennen die Herkunft, der
sichtbare Text bleibt kurz. `applyWorkingCopy` teilt an derselben Wurzel
auch Art und Name, selbst bei unverändertem Branch. In einem anderen Projekt
bleibt die dort geprüfte Einordnung erhalten (Kind-Repo oder Hauptordner).
Eigene Belege bleiben beim jeweiligen Chat. Fehlt die Herkunft, heißt der
übernommene Stand `shared`, nicht `write`. Der Watcher erhält nur tatsächlich
mitgeänderte Einträge, damit ein Rückwechsel nicht im alten Cache verloren geht.

`reportedWorkingCopy` blendet ungeprüfte Hauptordner ohne `source` und
widersprüchliche Altwerte (`branchFromNestedRepo`) ohne Migration aus. Letztere
nehmen am Teilen nicht teil. `displayedWorkingCopy` verlangt zusätzlich einen
bestätigten HEAD. Ohne Ortsbeleg setzt der Chat-Kopf keinen Projektbranch ein.
Den Pfad zeigen Tooltip, Kopfzeile und
`chats show` nur mit druckbaren Zeichen
(`displayPath`). Lila
wie der Branch-Tag, weil Grün „arbeitet“ und der Akzent „ausgewählt“ heißt. Die
Seitenleiste liest den Workspace, nie den Activity-Store. Kosten je Chat und
Tail-Read: der Parse der letzten Zeile mit `cwd` (0,1–0,5 ms bei großen
Tool-Ergebnissen) und wenige `stat` plus ein, zwei kleine Lesezugriffe für
HEAD; ein Workspace-Save nur bei echtem Ortswechsel. Der Indexer verwirft
Sitzungen mit Arbeitskopie-Pfad als cwd weiterhin (`isClaudeWorktreePath`).

Arbeitsordner neben dem Projekt (WM8-102): Ein Ordner wie `~/repos/akquise-ai-kurse`,
angelegt mit `git worktree add` neben `~/repos/akquise-ai`, ist für die App ein
eigenes Projekt. Dort startet der Chat, dort liegt sein Verlauf, daran hängt die
Bindung. Angezeigt wird er aber unter dem Haupt-Projekt: Das Projekt des
Arbeitsordners trägt `parentProjectID`, und Seitenleiste, Tab-Gruppen, Projekt-Ansicht
(⊞), `chats list`/`chats order --tabs`, Ticket-Board und Team-Zuordnung rechnen über
`AgentProjectDisplay.parentByProjectID` mit dem Haupt-Projekt. Die Regel
(`AgentProjectPath.siblingWorktreeMainRepo`, Entscheidung Giuliano 15.11.2026): Die Datei
`.git` des Ordners zeigt auf `<Haupt-Repo>/.git/worktrees/…`, das Haupt-Repo existiert,
und der Ordnername beginnt mit dem Namen des Haupt-Repos. Arbeitsordner mit eigenem
Namen (etwa `kunden-webseiten/praxis-beispiel` aus `shop-beispiel`) bleiben eigene Projekte.
Gelesen wird nie im View-Body und nie unter dem Store-Lock: Der Scan liest vorab und
setzt die Verweise nach dem Merge (`applyWorktreeProjectLinks`), neue Chats und von
Hand hinzugefügte Ordner setzen ihren Verweis beim Anlegen (`linkWorktreeProject`);
das Ergebnis je Pfad wird gemerkt. Ein gültiger Verweis braucht ein vorhandenes,
selbst eigenständiges und manuell angelegtes Haupt-Projekt, sonst steht der
Arbeitsordner wie bisher allein. Bewusst kein Umzug der Chats ins Haupt-Projekt: Start,
Fortsetzen, Bindung und Verlaufssuche nutzen den Projektpfad als Ordner des Chats, und
der Scan hängt Chats ohnehin wieder an den Ordner ihres Verlaufs. Ziehen innerhalb der
Gruppe verschiebt einen solchen Chat deshalb nicht ins Haupt-Projekt. „Neuer Chat“ (Auswahlmenü, ⌘N, Controller „Create“) führt
die Arbeitsordner eingerückt unter ihrem Haupt-Projekt; das Plus am Gruppenkopf fragt
per Menü, ob der Chat im Hauptordner oder in einem Arbeitsordner starten soll, sobald
die Gruppe Arbeitsordner hat. Tab-Gruppen, `chats order --tabs` und der Tab-Umschalter
leiten die Gruppe über eine einzige Funktion ab (`AgentTabOrder.groupingEntry`,
`TabSwitcherScope.tabs`). Die Zuordnung bildet `AgentWorkspaceUIModel.projectParents`
einmal je Änderung der Projekte, nicht je Tab oder Zeile. Die
Arbeitskopie-Marke folgt unabhängig davon den Git-Daten des beobachteten Ordners.

Fremde Repos: Was in `.git` steht, bestimmt das Repo, und das kann fremd sein.
`GitHeadReader.readSmallFile` liest deshalb nur reguläre Dateien bis 4 KB
(keine Pipe, keine Riesendatei), und Branch- wie Ordnernamen werden auf
druckbare Zeichen und höchstens 255 Zeichen begrenzt
(`AgentWorkingCopyClassifier.displayName`), bevor sie in Workspace, Kachelkopf
oder per CLI ins Terminal gehen. Projekt und beobachteter Pfad werden vor dem Vergleich
aufgelöst (`realpath`). Auch die Zuordnung über das Git-Verzeichnis des Projekts
bleibt möglich. Es gibt keine Kindersuche, keinen Git-Prozess und kein I/O in den
Views oder unter dem Store-Lock. Normale und angepinnte Zeilen nutzen dieselbe
`SidebarChatLine`. Die Marke steht beim Titel, unabhängig von der Spalte für
Status und Minus. Auch die kompakte Kopfzeile, das Detailmenü und die
Vorlesetexte verwenden nur den gespeicherten Anzeigewert.

**Bekannte Grenzen der Ortsanzeige:**

- Eine bestätigte Änderung in `../demo-thema` hat Vorrang vor dem Hauptordner
  der Shell. Ein Auftrag, ein Lesezugriff oder ein Befehl wie `git -C` allein
  beweist nichts. Liegt eine Hälfte des Belegpaars außerhalb des gelesenen
  Fensters, zählt das Paar nicht. Ohne jeden Ortsbeleg im Fenster bleibt der
  letzte Stand derselben Sitzung erhalten. Es gibt keinen Vollscan.
- Ein manueller Branchwechsel wird erst beim nächsten relevanten Lesen sichtbar.
- Ein Hauptordner auf einem Feature-Branch fällt nicht mehr farbig auf; der
  Branch-Name steht aber in der Marke.
- Ein `cwd` in einem Git-Submodul zeigt den Branch des Submoduls.
- Liegt die letzte `turn_context`-Zeile eines Codex-Chats weiter als 64 KB
  zurück, bleibt bis zum nächsten Turn der gespeicherte Ort stehen.
- `chats list` wird durch die Spalte `ORT` rund 28 Zeichen breiter.

Nutzungslimit (WM8-69): Claudes Limit-Antwort ist eine eigene Verlaufszeile
(`isApiErrorMessage`, `error: rate_limit`, `apiError` `usage_limit_reached`
oder `model_requires_usage_credits`, Ende als Unix-Zeit). Der Parser macht
daraus `.usageLimit`; der Decider meldet `idle` ohne `turnFinished` (keine
Fertig-Meldung, kein Auto-Naming). Aus demselben Tail-Read meldet der Watcher
das Limit über `onUsageLimit`, nur bei Änderung; der Koordinator speichert es
als `AgentChatSession.usageLimit` (ohne Aktivitäts-Bump) und hebt es zum
Ende wieder auf. Der Laufzeitstatus bleibt dabei `idle` — ein eigener
Status-Fall hätte rund 35 Verzweigungen berührt. Angezeigt wird es als
Überlagerung: `AgentStatusIndicator(usageLimit:)` zeigt eine Sanduhr statt des
ruhenden Punkts (Grün bleibt „arbeitet“ und gewinnt), Seitenleiste und
Kachelkopf zusätzlich „Limit until 04:20“ (`SidebarUsageLimitLabel` bzw.
`AgentUsageLimitLabel`; in engen Chat-Zeilen nur die Uhrzeit oder das Datum,
zuletzt nur das Zeichen). Macht Claude nach dem Limit von selbst weiter
(„Continues at 04:20“), steht überall eine Stoppuhr statt der Sanduhr
(Seitenleiste, Tab, Chat-Kopf, Kachelkopf), damit auch die Kurzformen zeigen,
dass kein Kontowechsel nötig ist.
Beim Überfahren und an der Auswahl liegt der Schließen-Knopf über Zeit, Status
oder Limit; deren Platz bleibt, damit der Titel nicht springt
(`SidebarRowTrailing`), und ein verdeckter Status-Punkt pulst nicht unsichtbar
weiter (`agentStatusPulseResting`). Senden und
Warteschlange prüfen es (`ChatsSendReadinessGuard.usageLimitMessage`): Ein
Prompt an einen Chat am Limit wird abgelehnt bzw. bleibt vorgemerkt, statt
verbraucht zu werden; zum Ende stößt der Koordinator die Zustellung an.

Subagent-Jobs gehen nicht durch den Runtime-Watcher. Für
`.subagentJob`-Sessions mappt der Status-Koordinator den `AgentJobState`
direkt: `spawning` und `running` zu `working`, `done` zu `idle`, `failed` zu
`errored`, `stopped` zu `stopped` und `takenOver` räumt den Job-Status, weil
danach der normale PTY-Pfad übernimmt.

## Benachrichtigungen und Töne

State-Machine-Effekte gelangen über `AgentSessionStatusCoordinator` zu den
Bausteinen in `AgentSessionNotifier.swift`. `AgentSessionUserNotification`
unterscheidet Turn-Ende, konkrete Rückfragegründe sowie erfolgreiche und
fehlgeschlagene Subagent-Jobs. `AgentNotificationThrottle` unterdrückt nur
dieselbe Art für dieselbe lokale Session innerhalb von zwei Sekunden; ein
Wechsel etwa von Rückfrage zu Turn-Ende wird nicht gedrosselt.

`UNAgentUserNotificationPoster` setzt Titel, optionalen Projektnamen, Body und
die lokale Session-ID, aber bewusst keinen `content.sound`. Rückfragen und
Subagent-Meldungen bleiben damit lautlos. Der konfigurierbare Completion-Sound
wird bei einem Turn-End-Effekt separat vom Status-Koordinator abgespielt; der
Terminal-Bell reagiert dagegen auf das Bell-Ereignis von SwiftTerm und besitzt
mit `isTerminalBellEnabled` eine eigene Präferenz.

`AppDelegate` setzt beim Launch den `UNUserNotificationCenterDelegate` und
fragt die Berechtigung für Alert und Sound an. Im Vordergrund präsentiert der
Delegate Banner und Listeneintrag. Beim Klick liest er die Session-ID aus
`userInfo` und routet über `WindowRequestCenter.requestSessionFocus` zum
richtigen Fenster und Tab.

## Transcripts

`AgentTranscriptLocator` lokalisiert native Transcript-Dateien. Claude-Pfade
werden aus CWD-Encoding und Session-ID gebildet; Codex-Pfade werden rekursiv
unter `~/.codex/sessions` gesucht und positiv gecacht. Negative Codex-Lookups
werden nicht gecacht, weil die Datei noch erscheinen kann.

`ClaudeTranscriptReader` streamt Claude-JSONL zeilenweise und rendert
`user`- und `assistant`-Einträge in `AgentChatTranscript`. Tool-Results,
Tool-Uses, Thinking-Blöcke und Bild-Platzhalter bleiben als semantische Blocks
erhalten; nicht anzeigbare Claude-Zeilen werden übersprungen.

`CodexTranscriptReader` rendert Texte aus `event_msg` und Tool-Aktivität aus
`response_item`. Dieses Mapping ist an externes beziehungsweise empirisch
beobachtetes Codex-JSONL-Laufzeitverhalten gebunden: Der Code implementiert
das aktuelle Schema, beweist aber nicht dessen künftige Stabilität.
Textduplikate aus Response-Items werden absichtlich nicht gerendert, während
`function_call`, `function_call_output`, `tool_search_call` und lesbare
Reasoning-Summaries als Blocks erscheinen.

`LineStream` liest vollständige Dateien chunkweise. `TranscriptTailReader`
liest begrenzte Dateiende-Fenster, verwirft eine angeschnittene Anfangszeile
und meldet `hasTruncatedHead`. Dadurch können UI und Kontext-Extraktion große
Transcripts benutzen, ohne Voll-Reads für kurze Ausschnitte zu erzwingen.

`BoundedJSONLReader` ist die leichte Indexer-Hilfe für begrenzte Präfix-Reads:
erste Zeile für Codex-Metadaten, mehrere Zeilen für Claude-Metadaten.
`AgentChatTailExtractor` baut kurze User/Assistant-Tails für die Diktat-
Pipeline; `.backgroundChat` geht dafür über den Claude-Supervisor-State,
`.agentView` nutzt den zuletzt aktiven Supervisor-Job als Heuristik und
`.terminal` liefert keinen Tail.

## Auto-Naming und Summaries

`AgentSessionAutoNamer` reagiert auf jedes vom Status-Koordinator bestätigte
Turn-Ende und übernimmt den nativen Titel aus dem Transcript über
`NativeSessionTitle` (Claude: `custom-title` > `ai-title` > erster echter
Prompt; Codex: erster Prompt). Seit 23.09.2026 gibt es dafür keinen
Modellaufruf mehr. Er respektiert `canAutoRenameTitle`, `inFlight` und die
Preferences; ein in WhisperM8 vergebener Name gewinnt. `AgentTitleGenerator`
enthält nur noch die Headless-Runner-Infrastruktur (Opt-out-Flags, Retry bei
unbekannter Option), die `AgentSessionSummarizer` nutzt.

### Kurze Headless-CLI-Aufrufe

`AgentHeadlessCLI` kapselt kurze, nicht streamende Subprozesse. Er sammelt
stdout und stderr, liefert bei Exit-Code 0 stdout zurück und meldet sonst
`nonZeroExit` mit Exit-Code und stderr. Ein Watchdog beendet den Lauf nach dem
konfigurierten Timeout und schützt die Continuation gegen doppeltes Beenden.
Der Baustein wird vom Auto-Naming und von `CodexAgentPreflight` für
`codex --version` genutzt. `CodexExecRunner` verwendet ihn bewusst nicht, weil
lange JSONL-Ausgabe während des Laufs gestreamt werden muss.

`AgentSessionSummarizer` nutzt denselben Headless-CLI-Stil für Summaries. Ein
Digest aus Dateigröße und mtime verhindert Wiederholung für unveränderte
Transcripts. Automatische Trigger sind Session-Ende mit kurzem Debounce und
Startup-Reconciliation für offene Tabs; manuelle Refreshes können erzwingen.
`SummaryStartupPlanner` nimmt nur die beim letzten Lauf offenen Tabs, dedupliziert
sie, sortiert nach Aktivität, kappt standardmäßig auf sechs Kandidaten und
ignoriert Sessions älter als sieben Tage, Archive, Subagent-Jobs, Agent Views
und Background-Chats. `TranscriptTimelineBuilder` baut die deterministische
Runden-Projektion aus dem Tail-Transcript, und `TranscriptEvidenceExtractor`
liefert deterministische Fakten wie Commits, Testläufe und geänderte Dateien.
Das LLM bekommt diese Evidence fertig geliefert und antwortet nur im JSON-
Vertrag. Subagent-Report-Summaries umgehen den LLM-Pfad und werden direkt aus
`AgentReport` gemappt.

## Launch und Prompt-Routing

`AgentChatLaunchService` ist der kleine App-Flow für neue Codex-Chats aus
anderen WhisperM8-Funktionen. Es erstellt Projekt und Session, setzt Initial-
Prompt, Bilder und `shouldLaunchOnOpen` und fordert das Agent-Chats-Fenster an.

`AgentCommandBuilder` baut die tatsächlichen Prozess-Kommandos. Für Codex
unterscheidet er neue Sessions und `resume`, setzt Modell,
Reasoning-Effort, Service-Tier und optional Bildargumente. Für Claude baut er
normale Launches, Resume, Forks, `claude agents`, Background-`attach` und
separat die `claude --bg`-Spawn-Argumente. Für `.terminal` wird die
Login-Shell gestartet. CLI-Pfade werden nicht aus dem rohen GUI-Environment
genommen, sondern über `commandPath(_:)`, `which` mit korrigiertem
Login-Shell-Environment und Fallback-Verzeichnisse aufgelöst.

**Nie zwei Prozesse auf einer Sitzung.** Vor jedem Fortsetzen prüft der
Builder, ob die Sitzung schon läuft, und lehnt sonst mit einer Meldung ab, die
den anderen Chat oder „außerhalb von WhisperM8“ nennt. Bei Claude liest er dafür
Claudes Registry (`ClaudeSessionRunningGuard`). Codex führt keine solche
Registry, deshalb prüft `CodexSessionRunningGuard` zwei Dinge: die laufenden
Chats der App und die Startargumente aller Prozesse namens `codex`
(`resume … <id>`, auch `exec resume` verwaister Subagent-Jobs, gelesen per
`proc_listallpids` und `KERN_PROCARGS2` im Hintergrund vor dem Start, gemessen
etwa 0,4 ms bei 580 Prozessen). Für beide Anbieter gilt zusätzlich eine
30-Sekunden-Reservierung gegen gleichzeitige Starts
(`ClaudeSessionLaunchReservations`, Schlüssel bei Codex `codex:<id>`). Der
eigene auslaufende Vorgänger nach einem Tab-Neustart sperrt nicht
(`ProcessTerminationLedger`). Lässt sich die Prozessliste nicht lesen, startet
der Chat ohne diese Prüfung. Für den Fall, dass eine künftige Codex-Version
einen langlebigen Prozess mit `resume <id>` hält, gibt es die Notbremse
`defaults write com.whisperm8.app codexStartGuardEnabled -bool NO`. Endet der
vorige Lauf eines Chats länger als 30 Sekunden nicht, sperrt er weiter, aber
die Meldung sagt das mit PID, statt „außerhalb von WhisperM8“; der Ledger
vergleicht dafür auch die Startzeit, damit eine neu vergebene PID nicht den
alten Chat nennt. Nennt die Meldung einen Prozess (nicht bei einem laufenden
Chat der App), bietet das Banner „Prozess beenden“ an
(`CodexProcessTerminator`): Vor dem Signal wird geprüft, dass unter der PID
noch derselbe Prozess läuft (Name, `resume <id>`, Startzeit). Zuerst nur
SIGTERM, damit Codex den Verlauf sauber zu Ende schreibt; endet er binnen
3 Sekunden nicht, erscheint „Sofort beenden“ (SIGKILL) als zweiter,
ausdrücklicher Schritt. Danach startet der Chat neu, die Sperre prüft dabei
noch einmal. Beendet wird nur diese eine PID; nach „Sofort beenden“ können
Kinder von Codex (Tool-Kommandos, MCP-Server) verwaist zurückbleiben. Den
Knopf gibt es nur mit bekannter Startzeit. Prozesse
werden über ihren Sitzungsführer (`getsid`) dem PTY eines Chats zugeordnet,
auch hinter Wrappern wie Node oder Volta. Grenzen der Argumente: Ein fremdes
Codex, das in der TUI per `/resume` auf die Sitzung gewechselt hat, bleibt
unsichtbar; eines, das von ihr weggewechselt hat, sperrt weiter, bis es endet
(die Meldung nennt seine PID). Threads im gemeinsamen Codex-Hintergrunddienst
(Codex-App, IDE) sieht die Prüfung nicht.

`AgentPromptRoutingService` routet Text in eine bereits existierende Session,
zum Beispiel einen Subagent-Report in den Parent-Chat. Es fokussiert die
Session, sendet sofort an ein laufendes PTY oder staged den Send mit
Retry-Schleife, bis der Terminal-Controller läuft und gestartet ist. Der
wichtige Gotcha: bestehende Resume-Sessions können nicht über
`initialPrompt` gefüttert werden, weil der Resume-Pfad diesen Wert ignoriert;
deshalb muss der Text als TUI-Eingabe injiziert werden.

## Projektdienste

`GitProjectStatus` ruft `/usr/bin/git` synchron auf und liefert Branch,
Dateianzahl sowie Add/Delete-Summen für die Projektanzeige. Die Zahlen haben
unterschiedliche Reichweite: `git status --porcelain` zählt staged, unstaged
und untracked Dateien; das verwendete `git diff --numstat` summiert nur
unstaged Zeilenänderungen an verfolgten Dateien. Bei ausschließlich staged
oder untracked Änderungen kann `changedFiles` daher positiv sein, während
`added` und `deleted` null bleiben.

`AgentProjectIconResolver` arbeitet ohne HTTP- oder DNS-Zugriff. Zuerst prüft
ein Quick-Probe gängige Web-Root-Pfade am Repo-Root und in Unterordnern erster
Ebene; deklarierte Icons aus Web-Manifests haben Vorrang. Der Fallback sammelt
Manifests und Bilder in einem Durchlauf, überspringt Dependencies und Caches,
bricht nach 20.000 Einträgen ab und steigt höchstens bis Scan-Tiefe vier ab.
Manifest-Größe und ein deterministisches Pfad-Scoring bevorzugen echte,
flache Brand-Icons und verwerfen Kandidaten unter Score 80.

Ein absoluter, vom User gewählter Icon-Pfad überstimmt den automatisch
gefundenen relativen Repo-Pfad. `AgentChatsView` scannt nur manuell angelegte,
noch nicht geprüfte Projekte ohne Override. Wird
`AgentProjectIconResolver.version` erhöht, setzt die Migration nur für
Projekte ohne manuelles Icon den Auto-Lookup zurück und stößt so einen
Neuscan mit der verbesserten Erkennung an.

## Scope-Abgrenzung

Diese Datei beschreibt nur den gemeinsamen Session-Kern. Die tieferen
Produktflächen liegen in den Nachbar-Dokus:
[Background-Agents](../background-agents/), [Sub-Agents](../sub-agents/),
[Codex-Exec](../codex-exec/) und [UI](../ui/). Background-Agents,
Subagent-Jobs, Codex-Reports und UI-State erscheinen hier nur als
Schnittstellen zum Session-Store, Status-Koordinator oder Transcript-System.

## Invarianten

- Mutation-Closures von `AgentWorkspaceStore` und `AgentSessionStore` führen keine Subprozesse und kein blockierendes I/O aus; Git-Branch-Lookups und ähnliche Arbeit werden vor der Mutation berechnet.
- `loadWorkspace()` ist ein synchroner Speicher-Read, aber kein UI-Refresh-Mechanismus; SwiftUI beobachtet `AgentWorkspaceUIModel`.
- UI-State bleibt in `agent-ui-state.json` getrennt von `AgentSessions.json`.
- Alles unter `~/.claude/` und `~/.codex/` wird als externes CLI-System gelesen; WhisperM8 löscht dort keine Transcripts.
- Vor Claude-Resume wird nie blind `claude --resume` gestartet, wenn die erwartete Transcript-Datei fehlt; der Repair-Pfad scannt, reboundet oder startet frisch.
- Der Ambiguous-Rebind-Picker hat keinen Produktions-Producer; Resume-Recovery entscheidet automatisch zwischen bestem Ersatz und Fresh Start.
- Hook-live Claude-Sessions verwenden Hooks als Status-Quelle; Transcript-Status ist nur Fallback oder Bookkeeping.
- Der Runtime-Watcher schreibt keinen Status direkt, sondern liefert Entscheidungen an den Status-Koordinator.
- `agentEventDrivenWatchEnabled` ist der Kill-Switch für vnode-basierte Transcript-Watches; Polling bleibt als Fallback bestehen.
- `AgentDirectoryEventMonitor` filtert aktuell beobachtete Transcript-Dateien heraus, damit aktive In-App-Sessions keine dauernden Discovery-Scans auslösen.
- Indexer-Merge überspringt Codex-Thread-IDs von `.subagentJob`-Sessions, damit Job-Sessions nicht dupliziert werden.
- Archivieren verändert nur den lokalen Workspace-Status; externe Transcripts bleiben bestehen.
- Retention entfernt verwaiste Hook-Settings und Hook-Event-Dateien im App-Support-Verzeichnis, dazu Event-Dateien, die seit 14 Tagen niemand geschrieben hat (ausgenommen Hintergrund-Agenten und Chats, die gleich fortgesetzt werden: Absturz-Marker oder `shouldLaunchOnOpen`; das Aufräumen startet deshalb erst nach der Absturz-Wiederaufnahme). Jede Datei wird erst direkt vor dem Löschen mit frischem Änderungsdatum geprüft; Chats, die dieser App-Lauf schon gestartet hat, beansprucht `ClaudeHookFileClaims`, ihre Dateien bleiben. Folge für die Heilung: `ClaudeExternalIDRecovery` und der Fortsetzen-Weg für Chats ohne gebundene ID lesen ihre Belege aus der Event-Datei und reichen damit nur noch 14 Tage zurück. Ein Chat, der länger nicht lief und keine gebundene ID hat, startet danach frisch statt fortgesetzt.
- Completion-Sound und Terminal-Bell sind getrennte Pfade; `UNAgentUserNotificationPoster` setzt selbst keinen Sound.
- `GitProjectStatus.changedFiles` und seine Add/Delete-Summen dürfen wegen der unterschiedlichen Git-Kommandos voneinander abweichen.
- Die automatische Icon-Suche bleibt lokal, begrenzt und überschreibt keinen manuellen Icon-Pfad.

## Schlüsseldateien

- `WhisperM8/Models/AgentChat.swift` definiert die persistierten Session-Felder, Provider, Kinds, Runtime-Status und Summary-Struktur.
- `WhisperM8/Models/AgentChatTranscript.swift` definiert Messages, Blocks und stabile IDs für gerenderte Transcripts.
- `WhisperM8/Models/AgentUIState.swift` definiert den getrennten Sidecar-State für Agent-Chat-Fenster, Tabs und Pins.
- `WhisperM8/Services/AgentChats/AgentSessionStore.swift` ist die Workspace-Fassade für Projekte, Sessions, Archivierung, Merge, Subagent-Sync, Titel und Summary-Writes.
- `WhisperM8/Services/AgentChats/AgentWorkspaceStore.swift` implementiert den registrierten, lock-serialisierten In-Memory-Kern und `AgentWorkspaceUIModel`.
- `WhisperM8/Services/AgentChats/AgentWorkspaceRepository.swift` kapselt Workspace-Load, Save, Migration und Backups auf Disk.
- `WhisperM8/Services/AgentChats/AgentSessionIndexer.swift` definiert Indexresultate, Statistiken und den mtime+size-Cache.
- `WhisperM8/Services/AgentChats/ClaudeSessionIndexer.swift` indexiert Claude-Transcript-Metadaten aus dem Projektbaum.
- `WhisperM8/Services/AgentChats/CodexSessionIndexer.swift` indexiert Codex-Transcript-Metadaten aus dem Session-Baum.
- `WhisperM8/Services/AgentChats/AgentScanCoordinator.swift` coalesced Discovery-Scans, setzt Cooldowns und merged Ergebnisse in den Store.
- `WhisperM8/Services/AgentChats/AgentDirectoryEventMonitor.swift` beobachtet externe Transcript-Roots per FSEvents und triggert debounced Scans.
- `WhisperM8/Views/AgentSessionDetailView.swift` führt vor Claude-Resume den Fast-Path-Dateicheck, den Scan-Rebind und den Fresh-Start-Guard aus.
- `WhisperM8/Services/AgentChats/AgentSessionStateMachine.swift` reduziert Status-Signale pur zu Lifecycle-Zustand und Effekten.
- `WhisperM8/Services/AgentChats/AgentSessionStatusCoordinator.swift` besitzt den Runtime-Status, konsumiert Hooks, Transcript-Entscheidungen und Prozess-Lifecycle und stößt Notifications, Auto-Naming und Summary-Trigger an.
- `WhisperM8/Services/AgentChats/AgentSessionNotifier.swift` definiert Notification-Inhalt, UN-Poster und Zwei-Sekunden-Throttle.
- `WhisperM8/Services/AgentChats/ClaudeHookBridge.swift` beobachtet Claude-Hook-Event-Dateien und liefert Status- sowie Binding-Events an den Koordinator.
- `WhisperM8/Services/AgentChats/ClaudeHookEventStore.swift` liest neue Hook-JSONL-Zeilen cursorbasiert und parst sie in `ClaudeHookEvent`.
- `WhisperM8/Services/AgentChats/ClaudeHookSettingsBuilder.swift` erzeugt die temporären Claude-Settings-Dateien, die WhisperM8-Hooks in ein Event-File schreiben lassen.
- `WhisperM8/Services/AgentChats/AgentSessionRuntimeWatcher.swift` beobachtet aktive Transcript-Dateien mit vnode-Events, Poll-Fallback, stat-first-Cache und Tail-Reads.
- `WhisperM8/Services/Shared/FileEventSource.swift` kapselt die vnode-DispatchSource für einzelne Dateien.
- `WhisperM8/Services/AgentChats/AgentSessionTranscript.swift` enthält Transcript-Event-Parser, Status-Decider, Locator und Präsenzprüfung.
- `WhisperM8/Services/AgentChats/ClaudeTranscriptReader.swift` streamt Claude-JSONL in das gemeinsame Transcript-Modell.
- `WhisperM8/Services/AgentChats/CodexTranscriptReader.swift` streamt Codex-JSONL in das gemeinsame Transcript-Modell.
- `WhisperM8/Services/AgentChats/BoundedJSONLReader.swift` liefert begrenzte Präfix-Reads für Indexing.
- `WhisperM8/Services/AgentChats/AgentChatTailExtractor.swift` extrahiert kurze Conversation-Tails für Diktat-Kontext.
- `WhisperM8/Services/AgentChats/AgentSessionAutoNamer.swift` übernimmt native Titel aus dem Transcript (`NativeSessionTitle`), ohne Modellaufruf.
- `WhisperM8/Services/AgentChats/AgentHeadlessCLI.swift` kapselt Timeout, Exit-Code, stderr und genau-einmalige Completion kurzer CLI-Läufe.
- `WhisperM8/Services/AgentChats/AgentSessionSummarizer.swift` erzeugt Chat-Summaries, prüft Digest-Staleness und mappt Subagent-Reports.
- `WhisperM8/Services/AgentChats/SummaryStartupPlanner.swift` plant Startup-Summaries nur für frische offene Tabs und schließt Archive, Subagent-Jobs, Agent Views und Background-Chats aus.
- `WhisperM8/Services/AgentChats/TranscriptTimelineBuilder.swift` baut die verlustfreie Runden-Projektion aus Transcript-Messages.
- `WhisperM8/Services/AgentChats/TranscriptEvidenceExtractor.swift` extrahiert deterministische Commit-, Test- und Datei-Fakten für Summary-Prompts.
- `WhisperM8/Services/AgentChats/AgentSessionRetentionService.swift` räumt verwaiste Claude-Hook-Dateien im App-Support-Verzeichnis.
- `WhisperM8/Services/AgentChats/GitProjectStatus.swift` liefert den kompakten Branch- und Arbeitsbaumstatus für Projekte.
- `WhisperM8/Services/AgentChats/AgentProjectIconResolver.swift` löst Repo-Icons lokal über Quick-Probe, Manifest und begrenztes Scoring auf.
- `WhisperM8/Services/AgentChats/AgentChatLaunchService.swift` erstellt neue Codex-Chat-Sessions aus App-Flows.
- `WhisperM8/Services/AgentChats/AgentCommandBuilder.swift` baut CLI-Argumente und löst Claude-, Codex- und Shell-Binaries über das korrigierte Login-Shell-Environment auf.
- `WhisperM8/Services/AgentChats/BackgroundAgentSpawner.swift` spawnt `claude --bg` und parst die Short-ID aus dem externen Claude-Output.
- `WhisperM8/Services/AgentChats/AgentPromptRoutingService.swift` fokussiert Ziel-Sessions und injiziert gestaged Prompt-Text in laufende PTYs.

## Test-Cluster

- `Tests/WhisperM8Tests/AgentSessionStoreTests.swift`, `AgentWorkspaceStoreTests.swift`, `AgentSessionModelTests.swift` und `AgentUIStateTests.swift` decken Workspace-Persistenz, Migration, UI-State-Sidecar und Modellsemantik ab.
- `Tests/WhisperM8Tests/AgentSessionIndexerTests.swift` deckt Claude/Codex-Indexing, Cache-Verhalten und Merge-Annahmen ab.
- `Tests/WhisperM8Tests/AgentSessionRuntimeWatcherTests.swift`, `AgentTranscriptStatusTests.swift`, `AgentSessionEventWatchTests.swift`, `AgentSessionStateMachineTests.swift` und `AgentSessionStatusCoordinatorTests.swift` decken Runtime-Watcher, File-Events, Status-Decider, Reducer und Koordinator ab.
- `Tests/WhisperM8Tests/AgentTranscriptReaderTests.swift`, `AgentTranscriptUtilityTests.swift` und `AgentChatTailExtractorTests.swift` decken Transcript-Parsing, Tail-Reads, Retention und Kontext-Tails ab.
- `Tests/WhisperM8Tests/AgentSessionAutoNamerTests.swift` und `AgentSessionSummarizerTests.swift` decken Titel- und Summary-Erzeugung mit Guards, Digest und DI ab.
- `Tests/WhisperM8Tests/AgentCommandBuilderTests.swift` und `AgentPromptRoutingServiceTests.swift` decken Launch-Argumente, Binary-Auflösung und Prompt-Routing ab.

## Betriebswissen aus CLAUDE.md

*Am 19.10.2026 wörtlich aus der Projekt-CLAUDE.md übernommen (LR-DOK-008); dort stehen nur noch die Arbeitsregeln. Beim nächsten Überarbeiten dieser Seite in den Fließtext einarbeiten.*

- **Persistence**: in-memory `AgentWorkspaceStore` core (one instance per file URL via `AgentWorkspaceStoreRegistry`; NSLock-serialized mutations, Equatable-diff-gated persistence, debounced 0.5s + atomic for the production URL with willTerminate flush) behind the `AgentSessionStore` facade, backed by `AgentWorkspaceRepository` for disk I/O. Mutation closures must never run subprocesses (they execute under the process-wide store lock — hoist git lookups etc. before the mutate call). SwiftUI observes via the `AgentWorkspaceUIModel` projection; never call `loadWorkspace()` to "refresh" the UI. UI state (open tabs, selection) is a separate sidecar so UI churn never invalidates session data.
- **Discovery/Indexing**: `AgentScanCoordinator` (singleton, scan on launch/foreground, 30s cooldown) drives `AgentSessionIndexer`, which parses external session JSONL from `~/.claude/projects/<encoded-cwd>/*.jsonl` and `~/.codex/sessions/YYYY/MM/DD/*.jsonl` (mtime+size cache).
- **Runtime status**: `AgentSessionRuntimeWatcher` is event-driven with a poll fallback — a vnode `FileEventSource` per active transcript file (write → debounced poll; delete/rename → re-arm), plus a 1.5s timer for URL resolution, stat-first time-based escalation (1 stat() syscall instead of a 64KB read), and missed-event fallback. Derives working/awaitingInput/idle into the ephemeral `AgentSessionRuntimeStatusStore` (per-item `statusPublisher(for:)` for the sidebar rows) and triggers auto-naming (`AgentSessionAutoNamer`: seit 23.09.2026 kein Modellaufruf mehr — übernimmt bei jedem Turn-Ende den nativen Titel aus dem Transcript via `NativeSessionTitle`: Claudes `custom-title` (`/rename`) > `ai-title` > erster echter Prompt; Codex: erster Prompt. Ein WhisperM8-Name (`titleIsAutoGenerated == false`) gewinnt, bis er per Kontextmenü „Benennung aufheben" oder `whisperm8 chats rename <ref> --reset` aufgehoben wird). **working-Stau-Heilung** (QA-Befund 2026-08-17): Ein ESC-Interrupt feuert keinen Stop-Hook, und vor dem ersten Output fehlt auch der Transcript-Marker — hook-live-Sessions blieben dann für immer „working". Zwei Stufen im `AgentSessionStatusCoordinator`: (1) Abort-Verdacht bei `chats interrupt` bzw. beobachtetem ESC im Terminal (`observeTerminalInterruptKey`, konsumiert nie) → nach 5 s bestätigt, wenn weder ein Hook-Event kam noch die Transcript-mtime wuchs (Streaming schreibt sekündlich, Tools stempeln Events — ein ESC mit anderer TUI-Bedeutung bleibt folgenlos); (2) stilles Netz: Decider-idle + Zustand working + >180 s ohne Hook-Event → `turnAborted` (`shouldHealSilentHookWorking`; `awaitingInput` bewusst nie — Permission-Dialoge sind legitim still). `AgentDirectoryEventMonitor` (FSEvents on `~/.claude/projects` + `~/.codex/sessions`) triggers scans for externally started sessions. Kill switch: `defaults write com.whisperm8.app agentEventDrivenWatchEnabled -bool NO`.
- **Claude-Status aus Claudes Registry** (seit 17.10.2026, Plan `docs/plans/claude-status-aus-registry.md`): Für Claude-Chats ist Claudes eigener Status die Quelle — jede Session schreibt `<config-dir>/sessions/<pid>.json` (`status` busy/waiting/idle/shell + `waitingFor`, nur bei Änderung). `ClaudeRegistryStatusSource` (FSEvents nur auf die `sessions`-Ordner aller Konten + 10-s-Voll-Scan) → `AgentSessionStatusCoordinator.handleRegistryRecord` → Signal `.registryStatus` im Reducer; für `registryLiveSessions` zählen Hook-Status-Signale und Transcript-Meinungen nicht mehr, die working-Stau-Heilungen sind dort aus. Gemessen 17.10.: 22 Abweichungen ≥ 20 s in 2 h, fast alle „WhisperM8 idle, Claude busy“ (lange Befehle ohne Hook-Event, 180-s-Netz). Registry meldet ESC wie Turn-Ende (`idle`) — ein beobachteter Abbruch (ESC/`chats interrupt`) unterdrückt deshalb 10 s lang „fertig“ + Queue-Zustellung. Warte-Art aus `waitingFor` + Transcript-Detail (`ExitPlanMode` → Plan, offene Frage → question, Tool → Freigabe). Neue Claude-Launches bekommen nur noch `SessionStart`/`SessionEnd` + `TaskCreated`/`TaskCompleted` (`ClaudeHookSettingsBuilder.registryModeEventNames`), Background-Agents den vollen Satz (eigener Status-Pfad, Registry-Einträge ignoriert). Ein Eintrag zählt nur bei lebender PID mit passender Startzeit (`procStart`, von Claude in UTC). Die CLI (`ChatsStatusProbe`) nimmt die Registry vor der Transcript-Schätzung (`source: claudeRegistry`); `whisperm8 chats address <ref>` liefert die `uds:`-Adresse für natives `SendMessage` über alle Konten. Abweichungen zum alten Weg loggt ein Schatten-Reducer (`registry_status_diff`, ≥ 5 s). Kill-Switch: `defaults write com.whisperm8.app claudeRegistryStatusEnabled -bool NO` (Neustart; voller Hook-Satz für neu gestartete Chats).
- **Status nach einem Sitzungswechsel:** Jeder Tab folgt seinem eigenen interaktiven Prozess. Bei einer neuen Kennung prüft die App PID, Startzeit und Startkonto. Ob ein anderer Chat oder Prozess dieselbe Sitzung nutzt, ändert den Status nicht. Ein Fork-Hook allein reicht nie. Auch ohne Hooks erkennt der Registry-Abgleich die Rückkehr und einen neuen Turn nach der Übergabe. Nach einem leeren `/clear` bleibt der bisherige Verlauf bis zum ersten Turn fortsetzbar. Die Suche nach Profilen und Registry-Dateien läuft auf der Hintergrundqueue.
- **Fortsetzen und Verlauf:** Gehört die neue Sitzung noch keinem anderen Chat, ersetzt sie die bisherige `externalSessionID`. Die abgelöste Kennung bleibt für den Index und die Zuordnung früherer Jobs erhalten. Nur wenn ein anderer Eintrag die Sitzung bereits kennt, behält der wechselnde Chat seine ursprüngliche Kennung und speichert daneben `confirmedExternalSessionID`. Bei der Rückkehr entfällt das Zusatzfeld. Fehlt der zuletzt gewählte Verlauf, bietet der Tab die Rückkehr zum noch vorhandenen Original an. Die Entscheidung liegt beim Nutzer. Bei der Absturz-Wiederaufnahme hat der ursprüngliche Besitzer Vorrang. Seitenleiste und Bericht lösen den Elternchat eines Jobs nach derselben Regel auf. Ein bestätigter Start nach leerem `/clear` prüft die Warteschlange genau einmal. Esc allein löst keine Zustellung aus.
- **Hook bridge** (event-driven, no polling): `ClaudeHookSettingsBuilder` writes a settings JSON whose hooks append to an event file; launched via `claude --settings <path>`. Normale Chats mit Registry bekommen nur `SessionStart`/`SessionEnd`/`TaskCreated`/`TaskCompleted`, Hintergrund-Agenten und Claude-Versionen ohne Registry den vollen Satz (`trackedEventNames`, ohne `Notification`). Damit beim App-Start wieder aufgehende Chats nicht am Startrennen um `claude --version` hängen, merkt sich `ClaudeCLIVersionProbe` die zuletzt erkannte Version (`claudeCLILastKnownVersion`) samt Pfad und Fingerabdruck der Binary (aufgelöster Pfad, Änderungsdatum, Größe). Beim Start gilt der gemerkte Wert nur, wenn die Binary unverändert ist — nach einem Downgrade oder Austausch bekommen die ersten Chats den vollen Hook-Satz, bis `claude --version` neu gelesen ist. Zeigt der `PATH` inzwischen auf eine ganz andere Binary, merkt das erst dieser Abruf. `ClaudeHookBridge` watches that file with `DispatchSourceFileSystemObject`; this is how WhisperM8 binds external session IDs (and, for the full set, detects "needs input"). **Binding-Regel** (Vorfall 2026-09-30): Nicht jedes `SessionStart` darf die externe ID übernehmen — beim Umwandeln in einen Background-Agent melden der bg-Fork (`source: fork`) und die frische, leere Vordergrund-Session der TUI (schreibt ohne Prompt nie ein Transcript) über dieselbe Settings-Datei. `AgentSessionStatusCoordinator.externalIDBindingDecision` stellt solche IDs zurück und bindet sie erst beim ersten Turn-Event dieser ID. **Rückfall-Bindung** (Befund 13.11.2026, zwei Chats auf einer Sitzung): Kommt kein Hook, bindet `AgentSessionDetailView.bindExternalSessionIDWhenAvailable` einen Claude-Chat über Claudes Registry — der Eintrag `sessions/<pid>.json` der PID des Chats (Claude ist direktes Kind der App) trägt schon beim Start die endgültige ID, bei frischem Start, `--resume` und `--fork-session` gleichermaßen (gemessen mit `scripts/measure-claude-registry.py`, nach CLI-Updates wiederholbar). Der Poller läuft nur für noch ungebundene Chats (neue Chats, Forks, wiederhergestellte Resumes). Ein Fork bindet nie seine Quelle, ein Resume nur die fortgesetzte ID (Schutz gegen ein geändertes CLI-Verhalten). Fehlt der Registry-Eintrag, sucht er erst im letzten Versuch über Transcripts; bei `attach` und ausgeschaltetem Registry-Schalter von Anfang an, wie früher. Dabei gilt: nie ein Transcript, das ein anderer Chat trägt, und bei Claude keines, solange ein zweiter Chat im selben Ordner etwa gleichzeitig startete (`AgentSessionStore.fallbackBindingCandidate`). Ein `SessionStart` ersetzt die bisherige ID sofort, wenn sie laut Registry in einem anderen Vordergrund-Prozess läuft, der nicht gerade von der App beendet wird. Bereits kaputte Chats heilt `ClaudeExternalIDRecovery` beim Tote-Zeiger-Scan der Sidebar (Belege höchstens 14 Tage alt, siehe Retention): Rückfall auf die jüngste ID mit Turn im Event-File, deren Transcript existiert — gesucht über alle Profil-Roots, weil ein Kontowechsel die Datei verschiebt; das Profil des Chats zieht dorthin mit, wo die Datei heute liegt (sonst scheitert `--resume`). Ist die ID schon an einen anderen Chat gebunden (Ersatz-Chat), wird nicht geheilt (Log: `binding_recovered` / `binding_recovery_skipped_bound_elsewhere`). Der frühere Send-Guard (zweiter `UserPromptSubmit`-Hook `whisperm8 chats _prompt-guard` mit Zustell-Tokens) ist seit 05.11.2026 ausgebaut, weil er auch legitime Zustellungen blockte; das Subcommand ist nur noch ein stilles Exit 0 für Sessions mit alten Settings. Den Schutz vor zurückgelegten Prompts übernimmt seitdem die App selbst vor jeder Zustellung (`TerminalComposerDraftTracker` + `PromptDeliveryGate`: Entwurf → anhalten, alter Rückleger → vorher leeren; siehe `docs/features/agent-chats-cli.md`, „Zurückgelegter Prompt").
- **Transcripts**: `ClaudeTranscriptReader` / `CodexTranscriptReader` parse the provider JSONL into the unified `AgentChatTranscript` model (streamed line-by-line; files can be >50 MB).
