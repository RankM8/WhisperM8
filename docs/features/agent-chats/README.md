---
status: aktiv
updated: 2026-07-09
---

# Agent Chats — UI-Landkarte

Das Agent-Chats-Fenster ist die gemeinsame Oberfläche für interaktive Claude-
und Codex-Sessions, Terminal-Tabs, Claude-Background-Chats und headless
Codex-Jobs. Mit dem Labs-Schalter „Antigravity chats“ kommen Chats mit Googles
`agy` dazu (siehe unten). Diese Seite ordnet die sichtbaren Flächen ihren Teilsystemen zu;
Lebenszyklen, Persistenzformate und Bedienungsdetails stehen in den verlinkten
Detaildokumenten.

## Was treibt welche Fläche?

| Sichtbare Fläche | Treibendes Teilsystem |
|---|---|
| **Sidebar** | Projekte und Sessions stammen aus dem Workspace- und Session-Kern unter [`sessions/`](sessions/). Rendering, Scope, Gruppierung und die Subagent-Fortschrittsgruppe gehören zu [`ui/`](ui/); eingerückte Kind-Zeilen repräsentieren die Codex-Jobs aus [`sub-agents/`](sub-agents/). |
| **Tabs und Fenster** | Offene Tabs, Selektion, Pinning und Verteilung auf mehrere Fenster werden von der UI-Schicht verwaltet. Tab-Reorder, Cross-Window-Moves und Tear-off sind in [`ui/multiwindow.md`](ui/multiwindow.md) eingeordnet, der Ctrl+Tab-Switcher in [`ui/tab-switcher.md`](ui/tab-switcher.md), das Raster mit Workspaces und Projekt-Ansicht in [`ui/grid.md`](ui/grid.md). |
| **Terminal-Bereich** | Interaktive Claude-, Codex-, Background- und Shell-Sessions laufen als SwiftTerm-PTY über `AgentSessionDetailView`. Start, Resume, Registry, Tastaturprofile und Prozessbeendigung beschreibt [`ui/terminal.md`](ui/terminal.md). |
| **Detailfläche** | Normale interaktive Sessions verwenden `AgentSessionDetailView`. Ein noch nicht übernommener Codex-Job verwendet `SubagentJobDetailView` mit Auftrag, Report, Metriken, Event-Transcript, Stop, Follow-up und Übernahme; erst danach wechselt er in den normalen PTY-Pfad. |
| **Status-Ampeln** | Der ephemere Live-Status und seine State-Machine liegen in [`sessions/`](sessions/). Bei Claude-Chats kommt der Status aus Claudes eigener Registry (`<config-dir>/sessions/<pid>.json`). Die Hook-Bridge aus [`background-agents/`](background-agents/) bindet normale Chats nur noch an ihre Claude-Session-ID und liefert den vollen Ereignis-Satz nur für Hintergrund-Agenten und Claude-Versionen ohne Registry; Transcript-Beobachtung bleibt der Fallback für Codex und hook-stumme Claude-Sessions. |
| **Codex-Jobs** | [`sub-agents/`](sub-agents/) besitzt Job-Store, Supervisor, Workspace-Synchronisation und Lifecycle der über `whisperm8 agent` gestarteten Jobs. Die UI projiziert diese Jobs als Session-Zeilen und eigene Detailansichten, ohne `state.json` als Job-Wahrheit zu ersetzen. |
| **Geteilte Exec-Schicht** | [`codex-exec/`](codex-exec/) kapselt die nicht-interaktive `codex exec --json`-Integration: Prozessstart, Streaming, Resume, Sandbox und Report-Schema. Subagent-Jobs bauen darauf auf; die Schicht selbst besitzt weder Sidebar- noch Job-Persistenz. |

## Teilsysteme

### [`ui/`](ui/)

Die UI-Schicht komponiert Fenster-Chrome, Sidebar, globale Tab-Leiste,
Inspector, Terminal und Transcript-Flächen. Sie hält den Fensterzustand im
`AgentWindowStore` und projiziert Session- sowie Job-Daten in sichtbare Rows,
Fortschrittsgruppen und die passende Detailansicht. Multiwindow- und
Terminalmechanik bleiben in den spezialisierten UI-Dokumenten verortet.

### [`sessions/`](sessions/)

Der Session-Kern persistiert lokale `AgentChatSession`-Einträge, entdeckt
externe Claude- und Codex-Verläufe und stellt Transcripts bereit. Er trennt
den dauerhaften Session-Zustand vom ephemeren Runtime-Status, den Sidebar,
Tabs und Status-Ampeln konsumieren. Externe CLI-Transcripts werden dabei
read-only gelesen.

### [`sub-agents/`](sub-agents/)

Dieses Teilsystem verwaltet WhisperM8-eigene, headless Codex-Jobs samt
Job-Verzeichnis, Supervisor, Folge-Turns und Übernahme in einen interaktiven
Chat. Es liefert die Job-Wahrheit für eingerückte Sidebar-Kinder,
Fortschrittsstände und `SubagentJobDetailView`; die UI entscheidet nur über
deren Darstellung.

### [`background-agents/`](background-agents/)

WhisperM8 startet Claude-Background-Agents per `claude --bg` und öffnet sie
später per `claude attach`. Dass der laufende Agent vom externen Claude-
Supervisor gehostet wird, ist externes Claude-Code-Laufzeitverhalten; die App
liest dessen Snapshots lediglich defensiv. Die Hook-Bridge bindet externe
Claude-IDs an lokale Sessions und speist die Runtime-State-Machine mit
Live-Ereignissen. Dispatch, Lifecycle-Aktionen und Supervisor-Dateien sind in
diesem Bereich abgegrenzt.

### [`codex-exec/`](codex-exec/)

Codex-Exec ist die geteilte Prozessintegrationsschicht für nicht-interaktive
Codex-Läufe. Sie vereinheitlicht JSONL-Streaming, Thread-Resume,
Sandbox-Argumente, Status-Proben und den strukturierten Report-Vertrag. Job-
und UI-Zustand bleiben bewusst bei den aufrufenden Teilsystemen.

## Antigravity-Chats (Labs)

Mit dem Schalter `antigravityChatsEnabled` (Einstellungen → Labs →
„Antigravity chats“, ab Werk aus) steht „New Antigravity chat“ im Plus-Menü.
Ist er aus, lässt sich kein neuer Antigravity-Chat anlegen; bestehende bleiben
sichtbar und lassen sich öffnen.
Der Chat ist ein eigener Provider (`AgentProvider.antigravity`) und startet
Googles `agy` im Projektordner, mit einem Startauftrag als
`--prompt-interactive` und den Zusatz-Argumenten aus den Einstellungen;
WhisperM8 setzt weder Modus noch Modell und nutzt nie `-p`.

**Status und Bindung (Statuszeilen-Brücke).** Jeder Start bekommt eine eigene
Settings-Datei `agy-settings/<chat-id>.json` (`--settings`, agy speichert sie
nie). Ihr Statuszeilen-Befehl schreibt agys Zustand bei jedem Wechsel atomar
nach `agy-status/<chat-id>.json` (Ordner 0700, Datei 0600, eigene
Zwischendatei per `mktemp`) und leert dabei jeden Schlüssel mit `email` im
Namen (Groß- und Kleinschreibung egal) und jeden Text mit `@`; agys eigene
Statuszeile bleibt sichtbar. Beendet der Prozess (auch durch
die App: Tab schließen, Neustart des Tabs, Archivieren, App-Ende ohne Übergabe),
verschwinden Status- und Settings-Datei (beim App-Ende erst nach Ctrl+C und
Wartezeit, sonst schriebe agy sie neu). Eine Minute nach jedem App-Start
löscht die App alles, was dann nicht beobachtet wird (Reste eines Absturzes
oder eines späten Schreibens beim Beenden; übernommene Chats sind dann schon
wieder beobachtet); beim Start eines agy-Chats gehen zusätzlich unbeobachtete
Reste weg, die älter als eine Stunde sind. `AntigravityStatusBridge`
beobachtet den Ordner per `DispatchSource`, liest nur die Felder von
`AntigravityStatusLine` (Zustand, Konversation, offene Freigabe, Hintergrund-
Befehle, vorgemerkte Nachrichten) und loggt den Inhalt nie. Der Koordinator
(`+Antigravity`) bildet den Zustand auf dieselben Signale ab wie Claudes
Registry: `working`/`tool_use` → arbeitet, offene Freigabe (und `reviewing`) →
wartet auf Freigabe, `idle` → bereit, Start → nichts; ein unbekannter Zustand
oder eine unlesbare Datei beendet einen Lauf ohne „fertig“, der Punkt ist dann
nie grün. Sicherheitsnetz: arbeitet ein Chat laut Statuszeile, ohne dass sich
Statuszeile oder agys Sitzungsdatei zehn Minuten rühren, gilt er nicht mehr
als arbeitend. Esc (Tastatur, Controller, `chats interrupt`) vor dem „ruht“
gilt als Abbruch, nicht als „fertig“. Die gemeldete `conversation_id` wird an
den Chat gebunden (nur aus dem eigenen Tab, nie über den Index:
`skipsIndexBinding`). Gebunden wird nur eine gültige UUID
(`AntigravityConversationID`); dieselbe Prüfung steht vor jedem Pfad und vor
`--conversation`. Beginnt agy eine neue Konversation (`/clear`), gilt die
neue, und wählt ein Tab per agys `/resume` die Konversation eines anderen
Chats, verliert der andere sie.

**Fortsetzen.** Ein gebundener Chat startet mit `--conversation <id>`. agy
verhindert kein zweites Fortsetzen; deshalb prüft `AntigravitySessionLock`
vorher die `flock`-Sperre auf `~/.gemini/antigravity-cli/presence/<id>.lock`
(nur gelesen) und lehnt ab, solange ein Prozess sie hält (beim Neustart des
eigenen Tabs mit dem Hinweis, dass der vorige Lauf noch endet). Fehlt agys
Sitzungsdatei (Konversation gelöscht) oder ist nichts gebunden, beginnt ein
Start eine neue. Beim Neustart ohne Chatverlust wird
der Chat wie ein Terminal übergeben (Art `antigravity`); agy läuft weiter, die
neue App liest die liegengebliebene Statusdatei sofort.

**Eingaben nur bei sicher „ruht“ (Paket 3).** Alles, was ein Enter, Ctrl+J oder
Shift+Tab in einen agy-Tab schickt (`chats send`, die Warteschlange, der
Controller, ein Diktat mit Senden, das verzögerte Enter nach dem Einfügen),
fragt `AgentSessionStatusCoordinator.antigravityAcceptsInput`: Nur wenn agys
Statuszeile in diesem Lauf zuletzt `idle` gemeldet hat und der Zustand dazu
passt, geht es raus — nie bei offener Freigabe, Plan-Durchsicht (`reviewing`),
Arbeit, Start, unbekanntem Zustand, nach dem Sicherheitsnetz, solange agy
selbst Nachrichten vorgemerkt hat oder ein Hintergrund-Befehl läuft, und nie,
wenn agy seine Sitzungsdatei nach dem letzten „ruht“ weiter beschrieben hat
(Lebenszeichen, fängt eine ausgefallene Statuszeile); auch nicht mit
`--force`. Das Lebenszeichen kommt aus agys Sitzungsdatei:
`AntigravityWriteWatch` beobachtet die `conversations/<id>.db-wal` per
Datei-Ereignis (agy löscht sie 29,7 s nach der letzten Schreibung, auch bei
offenem Dialog) und merkt sich Schreibungen nach dem „ruht“ und die Löschzeit;
`AntigravityLifeSign` entscheidet (Regeln, Messungen und verworfene Wege:
Plan, Paket 3). Die Übergabe beim Neustart gibt die Spur im Manifest mit;
`chats send` und die Warteschlange nennen den Grund, wenn agy seit der letzten
Bereit-Meldung geschrieben hat. Ist eine
Konversation gebunden und ihre `.db` fehlt, oder ist die `-wal` nicht lesbar,
gilt der Chat als nicht bereit, ebenso nach einem Rücksprung der Uhr
(`AntigravityClockWatch`, bis zur nächsten Meldung) und bei Zeiten in der
Zukunft. Eine nur im Workspace gemerkte ID ohne Datei (agy startete frisch)
bindet nicht, ein Lesefehler schon. Gelesen wird im echten Heimatordner, auch aus der Test-Instanz. Ein
Freigabe-Feld, das kein Wahrheitswert ist, und eine Konversations-ID in
fremdem Format gelten als unbekannt. Auch Text ohne Enter bringt die App nur bei
sicher „ruht“ hinein: Eine offene Frage (agys `ask_question`) meldet die
Statuszeile genau wie ein laufendes Werkzeug, der Punkt zeigt dabei
„arbeitet“. Das gilt für Diktat und Board-Diktat, Cmd+V der App (Diktat ins
vordere Programm, Schnellaktion, Zwischenablage-Verlauf:
`AntigravityPasteGuard`, direkt vor jedem Tastendruck), Controller-Befehle und
abgelegte Dateien. Text aus Diktat, Schnellaktion und Verlauf bleibt sonst mit
Hinweis in der Zwischenablage. Beim Diktat heißt er „arbeitet noch“, „wartet auf
deine Antwort“ oder neutral „kann gerade nicht sicher Eingaben annehmen“,
jeweils ohne ⌘V-Tipp. Abgelegte Dateien lehnt die App mit Ton und Mitteilung ab. Eigenes Tippen und eigenes Cmd+V bleiben
frei. Weil `idle` einen offenen Dialog (`/model`, `/skills`) nicht ausschließt,
muss agys Eingabefeld außerdem am Bildschirm frei und leer sein
(`AntigravityInputScreen`, vermessen mit agy 1.5.20 in `accept-edits`, `auto` und `plan`;
unbekannter Aufbau heißt gesperrt, der Hinweis nennt dann die Version; zeigt agy im
leeren Feld „press ctrl+c again to exit“, nennt er stattdessen den Ausweg) und der
Cursor sichtbar. Text und Enter der App verlangen,
dass der Nutzer den Tab 0,5 s nicht benutzt hat. Solange ein Enter der App
aussteht, 0,5 s nach jeder ihrer Einfügungen und solange eine davon nie im Feld zu
sehen war, kommt kein weiterer Text hinein (`AntigravityInputMarks`; die Ruhe
endet über die Main Queue, nicht per Uhr). Das Enter folgt nur innerhalb von
3 s nach dem Einfügen und erst, wenn der Text sichtbar im Feld steht.
„Zugestellt“ gilt erst, wenn das Feld danach leer war und agy Arbeit gemeldet
hat, sonst „Ausgang unklar“ (Exit 6, nie wiederholt). Enter am Controller geht
auch mit Entwurf, solange der Cursor im Feld steht und darunter nur die Fußzeile;
dieselbe Prüfung gilt für die Editier-Tasten (etwa die Rücktaste).
Regeln, Messungen und Grenzen: Plan, Paket 3. Der Bericht eines Subagent-Jobs an einen
agy-Tab geht nur bei sicher „ruht“ und als ein Einfüge-Block, sonst bleibt
die Job-Ansicht stehen und der Bericht liegt mit Hinweis in der Zwischenablage. Ein Auftrag, dessen Enter zurückgehalten wurde, wird bei agy
nie ein zweites Mal zugestellt. Ruht agy wieder sicher, stößt die App die
Warteschlange an (dazu einmal je Minute). Das verzögerte Enter und der Controller prüfen unmittelbar vor
der Taste noch einmal. `chats send` lehnt mit `approvalPending` bzw.
`notReady` ab, Vorgemerktes bleibt bis zum Ruhezustand liegen.
`chats new --provider antigravity` startet bei eingeschaltetem Schalter (ohne
`--account`), `close --stop` schickt erst Esc, `chats interrupt --clear-input`
bleibt abgelehnt. Die CLI liest den Status auch ohne App aus der Statusdatei
(`ChatsStatusProbe.probeAntigravity`). In den Zusatz-Argumenten fallen
`-p`/`--print`/`--prompt` und alles, was die App selbst setzt (`-i`/
`--prompt-interactive`, `-c`/`--continue`, `-r`/`--resume`/`--conversation`,
`--settings`), samt Wert weg (`AntigravityLaunchArguments`); agy liest Schalter
wie Gos `flag`-Paket, ohne Bündel. Der Startauftrag der App gewinnt. Ein eigenes
`statusLine`-Skript in agys Einstellungen wird in WhisperM8-Tabs überdeckt.
Verlauf und Skills: [Plan](../../plans/antigravity-chat.md).

**Gemini-Limits.** Ist „Antigravity chats“ aktiviert, zeigt die gemeinsame
[Limit-Übersicht](ui/README.md#kontolimits-in-der-fußzeile) unten in der Seitenleiste auch das
Antigravity-Konto an. Der `GeminiUsageFetcher` prüft nur den Anmeldestatus (`agy login --status`)
und liest `agy usage --json` abseits des Main Threads. Ist der Schalter aus, startet dafür kein
Prozess. Die Abfragen starten weder einen Login noch einen Modellaufruf und lesen keine Tokens.

Google meldet den **Rest** je Fenster und Modellgruppe. Die Übersicht zeigt wie bei den anderen
Konten den **Verbrauch**: `(1 − remaining_fraction) × 100`. Fehlt der Anteil, bleiben Fenster und
Rücksetzzeit stehen, der Verbrauch ist unbekannt. „Claude and GPT models“ innerhalb von Gemini
ist ein eigenes Google-Kontingent, nicht das der anderen Anbieter.

Ein Fehlerstatus zählt auch bei Exit 0. Bei einem vorübergehenden Abruffehler bleibt der letzte
Stand mit Zeitangabe sichtbar. Bei gemeldeter Abmeldung, geänderter Adresse oder fehlender CLI
entfallen die alten Werte. Es gibt nur das eine von agy verwaltete Konto. Die Übersicht speichert
weder Adresse noch Kontingente auf der Festplatte.

Ein Workspace mit Chats eines unbekannten Providers (aus einer neueren
App-Version) wird nicht mehr verworfen: Solche Einträge bleiben als rohes
JSON erhalten (`AgentWorkspace.unknownProviderSessions`) und werden
unverändert mitgeschrieben.

## Einzeldokumente

- [`gpt-konten.md`](gpt-konten.md) — mehrere ChatGPT-Konten im GPT-Backend:
  Profile, Proxy-Instanz je Konto, Session-Stempel, Bedienung in den
  Einstellungen und die Trennung vom `codex login` der Codex-CLI.

## Schlüsseldateien

- `WhisperM8/Views/AgentChatsView.swift` orchestriert Fensterlayout, Store-Bridges, Sidebar, Tabs, Detailauswahl, Inspector und Sheets.
- `WhisperM8/Views/AgentChatsSidebarViews.swift` rendert Projektgruppen, Session-Zeilen, Subagent-Kinder und deren Fortschritts-Footer.
- `WhisperM8/Services/AgentChats/AgentSidebarModelBuilder.swift` baut die reine Sidebar-Projektion aus Sessions und Subagent-Zuordnungen.
- `WhisperM8/Services/AgentChats/AgentWindowStore.swift` ist die Zustandsquelle für Fenster, offene Tabs, Selektion, Pins und ungelesene Subagent-Ergebnisse.
- `WhisperM8/Views/AgentSessionDetailView.swift` startet oder übernimmt interaktive PTY-Sessions und bindet deren Transcripts.
- `WhisperM8/Views/SubagentJobDetailView.swift` rendert noch nicht übernommene Codex-Jobs ohne PTY.
- `WhisperM8/Services/AgentChats/AgentSessionStore.swift` vermittelt Workspace- und Session-Mutationen für die sichtbare Session-Liste.
- `WhisperM8/Services/AgentChats/AgentSessionStatusCoordinator.swift` ist der Single Writer für den ephemeren Live-Status.
- `WhisperM8/Services/AgentChats/ClaudeHookBridge.swift` führt Claude-Hook-Ereignisse und lokale Sessions für Binding und Status zusammen.
- `WhisperM8/Services/AgentChats/AgentJobStore.swift` persistiert Zustand, Events, Prompts und Reports der Codex-Jobs.
- `WhisperM8/Services/AgentChats/CodexExecRunner.swift` startet und überwacht die gestreamten `codex exec --json`-Prozesse.

## Verwandte Bereiche

- [`../cli/`](../cli/) dokumentiert das `whisperm8`-Binary und insbesondere den öffentlichen Namespace `whisperm8 agent` für Codex-Jobs.
- [`../settings/`](../settings/) beschreibt die Settings-Navigation; die Gruppe **Agents** enthält die Seiten **Agent Chats** sowie **CLI & Skills**, die Gruppe **Claude Code** die Seiten **Accounts**, **Hooks** und **GPT-Backend**.

## Keywords

Agent Chats, Agent-Chat-Fenster, UI-Landkarte, Sidebar, Session-Liste,
Projektgruppen, Subagent-Kinder, Subagent-Fortschrittsgruppe, Tabs,
Multiwindow, Tab-Tear-off, Terminal, SwiftTerm, PTY, Detailfläche,
`AgentSessionDetailView`, `SubagentJobDetailView`, Status-Ampel, Live-Status,
Runtime-Status, Hook-Bridge, Claude Background Agent, Codex-Subagent,
Codex-Job, `whisperm8 agent`, Codex-Exec, `codex exec --json`,
`AgentChatsView`, `AgentWindowStore`, `AgentSessionStore`, `AgentJobStore`,
`AgentSessionStatusCoordinator`, `ClaudeHookBridge`, `CodexExecRunner`,
GPT-Backend, GPT-Konten, ChatGPT-Konten, Konto-Profil, `gptProfileName`.
