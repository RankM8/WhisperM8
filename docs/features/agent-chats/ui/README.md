---
status: aktiv
updated: 2026-12-20
---

# UI — Fenster, Sidebar, Tabs, Terminal, Timeline

Die Agent-Chat-UI ist das native macOS-Arbeitsfenster für interaktive Claude-
und Codex-Sessions, Terminal-Tabs, Claude-Background-Chats, Claude Agent Views
und Codex-Subagent-Jobs. Sie ist projektübergreifend: Die Sidebar zeigt den
Workspace-Bestand, die Tab-Leiste zeigt das aktive Arbeitsset dieses Fensters,
der rechte Inspector zeigt Projektkontext, und die Detailfläche rendert je
nach Session-Art ein PTY-Terminal oder eine Job-Ansicht.

## Fenster und Chrome

`AgentChatsView` ist pro Fenster instanziiert und bekommt eine `windowID`. Der
Fenster- und Tab-Zustand liegt nicht lokal in der View, sondern in
`AgentWindowStore.shared`; die View liest daraus `openTabIDs`,
`selectedSessionID`, `selectedProjectID`, `pinnedSessionIDs`,
`expandedProjectIDs` und die ephemere Multi-Auswahl als Bridges.

Das Fenster nutzt eine versteckte Titelzeile mit eigener Chrome-Zone. Im
Titelband bewegen nur ausgewiesene Griffflächen (`windowDragArea`) das Fenster;
über Tabs, Knöpfen und Resize-Rändern ist `NSWindow.isMovable` aus, damit
Klicks ankommen und Tab-Drag oder Textselektion nicht als Fenster-Drag enden
(`WindowMovability`, `TitleBandPointerTracker`).

Die Sidebar-Spalte ist hart begrenzt (`frame(width:alignment:)` + `clipped()`),
und keine Zeile darf ihr eine Mindestbreite aufzwingen. Die Fußzeile
(`SidebarFooterBar`) lässt deshalb die Beschriftung „Einstellungen" weg, wenn
der Platz nicht reicht. Vorher wuchs die Sidebar mit der Fußzeile über ihre
Spalte hinaus und verdeckte Tab-Leiste und Terminal.
`AgentChatsWindowAccessor` bindet das `NSWindow`, setzt das Close-Tracking und
deaktiviert System-Restoration; Restore und Tab-Verteilung gehören zum
persistierten Store.

Details zu mehreren Fenstern, Tab-Detach und Cross-Window-Moves stehen in
[`multiwindow.md`](multiwindow.md) und
[`multiwindow-architecture.md`](multiwindow-architecture.md); das Raster
(Workspaces, Projekt-Ansicht, Stufen, wie es sich anpasst) in
[`grid.md`](grid.md). Diese README beschreibt nur die UI-Landkarte.

## Sidebar

Die Sidebar ist der Navigator über Projekte und Chats. Sie kann ein- und
ausgeblendet werden, hat eine persistierte Breite mit Clamp gegen die aktuelle
Fensterbreite und bietet oben Such-, Refresh-, Scope- und Layout-Controls. Der
Scope ist `Aktiv`, `Zuletzt` oder `Alle`, jeweils mit der Zahl der Chats im
Umschalter; die Suche hebt den Scope auf `Alle` an. Das Plus am Projektkopf steht
immer da (mit Arbeitsordnern als Menü Hauptordner/Arbeitsordner), ⊞ erscheint
beim Überfahren, bei offener Projekt-Ansicht und im Kontextmenü. Das Layout ist gruppiert nach Projekt oder flach nach Recency.

Angepinnt/Workspaces und „Weitere Chats“ scrollen getrennt. Der Griff auf der
Trennlinie über „Weitere Chats“ verschiebt die Grenze zwischen beiden. Gemerkt
wird der Anteil (`agentSidebarChatsSplit`, alle Fenster gemeinsam), 0 heißt
automatische Verteilung; ein Doppelklick stellt sie wieder her. Jede Seite
behält mindestens einen Kopf und eine Zeile. Braucht eine Liste weniger als ihren
Platz, bekommt die andere den Rest, es entsteht also keine leere Fläche.
`RegieSidebarSplit` bekommt die Listen als fertige Werte, damit ein Zug nur das
Layout neu rechnet und keine Chatzeilen neu baut.

Die zentrale Erzeugungsfläche sitzt ebenfalls in der Sidebar und im Header.
Der Sidebar-Splitbutton „Neuer Chat" startet direkt im aktuellen Zielprojekt;
sein Dropdown öffnet den durchsuchbaren `newChatProjectPicker` zum Wechseln
oder Hinzufügen eines Projekts. Im Header öffnet das Plus-Menü neue Codex-,
Claude- und Terminal-Sessions, startet den `BackgroundDispatchModal`, erzeugt
eine Claude Agent View und zeigt die `SubAgentLibrarySheet`.

Im gruppierten Layout rendert jedes Projekt eine `ProjectChatGroup` mit
Projektkopf, Session-Rows, Drop-Zonen und einem Row-Limit mit
„weitere anzeigen". Gepinnte Sessions stehen in einer eigenen Sektion und
fallen aus den Projektlisten heraus. Archivierte Sessions sind nicht Teil der
normalen Liste, sondern werden über den Archiv-Modus gezeigt.

Der Abschnitt WORKSPACES zeigt die angelegten Workspaces mit ihren Chats.
Der Klick auf den Kopf öffnet das Raster. Ein Klick auf eine Chat-Zeile
darunter folgt der allgemeinen, quellenunabhängigen Klickregel wie jede
andere Zeile: im sichtbaren Workspace Kachel-Fokus, sonst Einzelansicht mit
unveränderter Workspace-Referenz. Cmd- und Shift-Klick bleiben
Mehrfachauswahl.

Nur Kreuz am Controller auf einer solchen Zeile wechselt den Workspace
(`selectWorkspaceChat` → `WorkspaceChatRowRoute` →
`AgentWindowStore.navigateToWorkspaceChat`): Ist er nicht sichtbar, zeigt das
Fenster sein Raster mit dem Chat als Kachel-Fokus, und „Zurück zum Workspace“
führt danach in genau diesen Workspace. Lebt der Chat als Tab in einem anderen
Fenster, besitzt ein anderes Fenster den Workspace oder sind seine Chats Tabs
anderer Fenster, gilt die Klickregel — der Chat wird geöffnet, statt nur ein
anderes Fenster nach vorn zu holen.

Sidebar-Drops laufen über den puren `AgentDragDropPlanner`. Er unterscheidet
beim Reorder innerhalb eines Projekts die Drag-Richtung, plant Moves in ein
anderes Projekt samt Zielindex und berechnet auch die neue Projektreihenfolge.
Erst `AgentChatsView+DragDrop` führt den Plan über `AgentSessionStore` aus.

Die Sidebar erzwingt mit `overlayScrollers()` schmale, automatisch
ausblendende AppKit-Scroller. Der Modifier muss am Inhalt innerhalb der
`ScrollView` hängen, damit sein Applier die umgebende `NSScrollView` findet.
Das ist auch nach dem Anschließen einer Maus nötig: macOS würde sonst auf
einen 15-Punkt-Legacy-Scroller wechseln; ein Observer setzt den Overlay-Stil
nach Änderungen der Systempräferenz erneut.

Session-Rows zeigen Provider-/Kind-Icons, Titel, Projektfarbe,
Offen-im-Tab-Hervorhebung, Multi-Select-Hervorhebung, fehlende Transcripts und
Live-Status. Der Status kommt row-lokal aus
`AgentSessionRuntimeStatusStore.statusPublisher(for:)`; der `AgentChatsView`
Body liest den globalen Status absichtlich nicht direkt.

Subagent-Jobs werden unter ihrem Parent gruppiert, wenn
`subagentParentSessionID` zur externen Session-ID des Parents passt.
Das Parent-Chip-Chevron klappt alle Kinder ein, auch fehlgeschlagene und
laufende. Die erste Expansion wird im `AgentWindowStore` nur ephemer für den
aktuellen App-Start gehalten; ein selektiertes Kind erzwingt sie unabhängig
davon als Reveal. Im ausgeklappten Zustand stehen fehlgeschlagene und laufende
Kinder direkt unter dem Parent, erfolgreich fertige Kinder hinter einer
zweiten, lokal in `ProjectChatGroup` gehaltenen Footer-Expansion. Dort werden
ungelesene fertige Kinder vor gelesenen sortiert. Ihre sichtbare Row trägt bei
Idle beziehungsweise fehlendem Live-Status einen blauen Dot. Die Unread-ID wird
bei Tab-/Session-Selektion und zusätzlich beim Öffnen der Job-Detailansicht
gelöscht.

### Glocken-Schalter im Footer (Ruhe-Stufe)

Rechts neben dem Wach-Knopf sitzt `SidebarAlertLevelButton` (seit 10.10.2026).
Ein Klick schaltet die Ruhe-Stufe `AgentAlertLevel` weiter:

| Stufe | Symbol | Fertig-Ton + Voice-Callouts | Mitteilungen (Fertig, Rückfrage, Subagent) + Terminal-Glocke |
|---|---|---|---|
| `all` | `bell.and.waves.left.and.right` | wie in den Einstellungen | wie in den Einstellungen |
| `soundOff` | `bell` (Akzentfarbe) | aus | wie in den Einstellungen |
| `off` | `bell.slash` (Akzentfarbe) | aus | aus |

Die Stufe **überlagert** die Einstellungen, statt deren Schalter umzulegen —
„alles an" heißt deshalb immer genau das, was unter Settings → Agent Chats →
Notifications steht, auch wenn man dort einzelne Meldungen abgeschaltet hat.
Angewendet wird sie an einer Stelle (`AgentStatusPreferences.current()`), dazu
in `AgentTerminalView.bell` und über `SpeechCalloutCenter.Dependencies.isSilenced`
(ohne den eigenen Stumm-Schalter der Menüleiste anzufassen; beim Umschalten
bricht eine laufende Ansage ab). „Ton aus" wird übersprungen, wenn es nichts
stumm zu schalten gibt (Fertig-Ton aus und Callouts aus oder stumm). Die
Stufe bleibt über Neustarts (`agentAlertLevel`); die Notifications-Seite
zeigt einen Hinweis, solange sie nicht auf `all` steht. Hooks und
Status-Erkennung bleiben in jeder Stufe unberührt. Log: `alert_level_changed`.

### Kontolimits in der Fußzeile

Unten links öffnet **Limits** mit einem Klick die Übersicht für alle verbundenen Konten.
Unter **Claude** und **GPT-Backend** steht „Aktiv“ am jeweiligen Standardprofil für neue Chats.
**Codex-CLI / Diktat** hat einen eigenen Login. Nutzt er dasselbe Kontingent wie ein GPT-Profil,
steht das direkt am Profil. Bei aktiviertem [Antigravity](../README.md#antigravity-chats-labs)
folgt **Gemini** mit den getrennten Modellgruppen. Es gibt keine Summe über Fenster oder Konten.

Jedes Konto belegt eine Zeile. Die Zeitfenster stehen je Anbieter in derselben Reihenfolge.
Bei nur einem Fenster stehen Balken, Prozentwert und reguläre Rücksetzung nebeneinander. Ab zwei
Fenstern steht die Zeit unter dem Wert. Die Übersicht ist 612 pt breit, der Pfeil im Kopf schaltet
auf 460 pt um. Auf kleinen Displays startet die kompakte Ansicht. Bei langen Listen bleiben die
Spaltenköpfe beim Scrollen sichtbar.

**Verbraucht / Frei** ändert den Anteil, nicht die Warnschwellen: Rot heißt weiterhin knapp.
„—“ bedeutet unbekannt. `0 %` ist ein gemessener Wert. Alte Zahlen sind gekennzeichnet; für sie
verspricht die Ansicht keinen freien Anteil. Die Fußzeile nennt den jüngsten Zeitstempel, nicht
eine gemeinsame Messzeit für alle Konten. Die Zeile aufklappen für die vollständige Adresse,
Anmeldehinweise, geteilte Profile, weitere Zeitfenster und [Extra-Resets](../claude-konten.md#limit-zurücksetzungen).
Das Pfeilsymbol bei der Uhrzeit steht für die automatische Rücksetzung, nicht für einen Extra-Reset.
Bei [ChatGPT](../gpt-konten.md#extra-resets-prüfen) steht neben dem Ticketsymbol die Anzahl der
Extra-Resets oder „—“ bei unbekanntem Bestand. Bezahltes Guthaben wird nicht mitgezählt.
„Extra-Reset prüfen …“ findest du in den jeweiligen Kontoeinstellungen, nicht in der Übersicht.

Tab und Leertaste bedienen die Schalter und Kontenzeilen. Pos1 und Ende springen in der Liste zum
Anfang oder Ende. Escape schließt die Details bzw. die Übersicht. Die zugängliche Beschriftung
nennt Konto, Status, Reset-Vorrat, Zeitraum, Anteil und Rücksetzung. Die Ansicht löst keine Resets ein.

`SidebarUsageButton` öffnet das Popover in `AgentUsagePopovers.swift`. `AccountLimitComparison.swift`
ordnet die Werte den Spalten zu. `AccountUsagePanel.swift` zeichnet die Liste. Die Uhr für
Verfallszeiten läuft nur im offenen Popover und startet keine Kontoabfrage.
`AccountUsageOverview` liest die Profile aus dem Speicher, ermittelt die aktiven Namen abseits des
Main Threads und lädt die Konten parallel. Die Zeilen selbst lösen keine Abrufe aus. Mehrere Fenster
teilen einen laufenden Abruf. Beim erneuten Öffnen innerhalb einer Minute verwendet die Liste
frische Live-Werte unveränderter Konten weiter. Öffnen liest nur; **Aktualisieren** nutzt wie bisher für abgelaufene
Claude-Tokens den seriellen CLI-Ping. Dieser kann ein neues 5-Stunden-Fenster beginnen.
Die Übersicht startet keinen Browser-Login und wechselt beim Öffnen kein Konto.

#### Chats umziehen

**Limits → Chats umziehen …** öffnet die Auswahl für normale Claude-Code-Chats. Zuerst
**Claude-Profil** (inklusive Verlauf) oder **ChatGPT-Konto** (nur Zuordnung im GPT-Backend)
wählen. Die jeweils andere Zuordnung, globale Konten, Modelle und Logins bleiben unverändert.
Quelle ist ein Konto oder „Alle Konten“. Das Ziel muss angemeldet sein.

Aktiv heißt: laufend, in einem Fenster als Tab offen oder angepinnt. „Alle nicht archivierten
Chats“ schließt geschlossene Chats ein. Grundlage sind alle Chats, nicht die sichtbaren
Zeilen. Workspace-Zugehörigkeiten dienen als Filter; mehrere Plätze eines Chats ergeben
nur einen Treffer. Suche und Projekt- und Workspace-Filter gelten zusammen. Nur angehakte
Treffer der aktuellen Filter gelangen in die Vorschau. Erst **Umzug bestätigen** führt sie aus.

Für ChatGPT gilt standardmäßig **Beim nächsten Start**: Kein Prozess wird angehalten.
Für laufende Chats bezeichnet „Läuft mit“ das beim Start gesetzte ChatGPT-Profil, nicht den
Stempel für den nächsten Start. Ein fehlender Startwert bleibt unbekannt. Der Quellfilter
verwendet das laufende Konto. Auch für das bereits vorgesehene nächste Konto lässt sich
anschließend ein sicherer Neustart wählen.

Beim sicheren Neustart und beim Claude-Umzug starten ruhende Chats neu. Laufende Antworten,
Rückfragen, Entwürfe und Hintergrundaufgaben warten bis zu 30 Minuten. Ein selbst beendeter
Chat bleibt beendet. Vormerkungen lassen sich über das Kontomenü des Chats aufheben.
Fehlende Ordnerfreigaben, Konflikte und bestehende Wechsel sperren einen Chat. Bei einer
Änderung vor der Bestätigung erscheint die aktualisierte Vorschau. Der Dialog startet keine
Anbieteranfrage.

Ergebnisse vorgemerkter Wechsel aktualisieren den offenen Dialog und bleiben nach dessen
Schließen über **Limits** in der Seitenleiste abrufbar, bis die Hinweise gelöscht werden oder
die App endet. Verfällt eine Vormerkung nach 30 Minuten, nennt der Hinweis den
Chat und den letzten Wartegrund. Das gilt auch für Einzelwechsel und die CLI.
Ein Klick zeigt alle Ergebnisse. **Erneut versuchen** prüft das Ziel für genau
diesen Chat neu und öffnet die Vorschau. Erst die Bestätigung löst den Wechsel aus.
Gelingt der Wechsel, verschwindet der Ablaufhinweis für diesen Chat und dieses Ziel.

Bei einem Zielausfall nach dem Stopp prüft die App die ursprüngliche Zuordnung,
den Login, die Freigabe und die Verlaufsdatei erneut. Nur bei unveränderter, nutzbarer Quelle
fordert sie die Fortsetzung im alten Konto an. Andernfalls bleibt der Chat gestoppt. Vor einer
manuellen Fortsetzung zuerst Prozessende, Profil, nächsten ChatGPT-Start und Verlauf prüfen.

`accountBulkMoveEnabled` schaltet den Einstieg ab. Der lokale Klickentwurf
liegt unter `docs/design/kontoumzug.html`.

### Wach-Knopf im Footer (Mac wach halten)

Neben den Einstellungen stehen Archiv, Wach-Knopf, Glocke und Limits. Das Fragezeichen, das nur das Onboarding öffnete, ist am
25.10.2026 rausgeflogen. Den Einrichtungsassistenten gibt es jetzt unter
Einstellungen › Allgemein › Setup und weiter im Menüleisten-Menü.

`SidebarStayAwakeButton` schaltet `StayAwakeMode` weiter:

| Stufe | Symbol | Ruhezustand aus, wenn … |
|---|---|---|
| `off` | `moon.zzz` | nie |
| `whileWorking` | `powerplug` (Akzentfarbe, solange gehalten) | am Strom ein Chat auf „arbeitet“ steht, plus 2 min Nachlauf (`StayAwakePolicy.workingGrace`) |
| `always` | `sun.max.fill` (orange) | immer, bis 20 % Akku ohne Netzteil, `thermalState` `serious`/`critical` oder 4 h |

**Warum `pmset disablesleep` und keine Assertion:** Laut `IOPMLib.h` lässt
`PreventUserIdleSystemSleep` den Mac beim Zuklappen trotzdem schlafen, und
`PreventSystemSleep` ist seit 10.9 abgekündigt. Die Leerlauf-Sperre setzt
Claude Code während eines Turns ohnehin selbst (`caffeinate -i -t 300`). Nur
`pmset -a disablesleep 1` hält den Mac auch zugeklappt und mit Akku wach, und
das braucht root.

**Freigabe:** Beim ersten Einschalten fragt macOS über `osascript … with
administrator privileges` einmal nach dem Passwort. Das Skript schreibt
`/etc/sudoers.d/whisperm8-sleep`, die Regel erlaubt nur
`/usr/bin/pmset -a disablesleep 0` und `… 1` für den angemeldeten User. Sie
wird vorher mit `visudo -cf` geprüft. Danach läuft alles über `sudo -n`, ohne
weitere Abfrage. Ob die Regel da ist, prüft `sudo -n -l`. Entfernen geht in
Einstellungen › Agent Chats › Workspace › Keep Mac awake.

**Absturzschutz:** Beim ersten Einschalten startet eine Wache (`/bin/sh`,
`SleepDisablePermission.watchdogScript`), die alle 2 s prüft, ob die App noch
lebt. Stirbt sie, während die Merker-Datei
`Application Support/WhisperM8/stay-awake.active` steht, setzt die Wache
`disablesleep 0`. Beim normalen Beenden räumt `willTerminate` selbst auf.
Beim Start setzt der Controller einen liegengebliebenen Merker zurück.
„Immer“ wird nie gespeichert, `stayAwakeWhileWorking` schon. Endet „Immer“
von selbst, fällt der Knopf auf `whileWorking` zurück und nennt den Grund im
Tooltip. Logs: `stay_awake_mode`, `stay_awake_applied`,
`stay_awake_always_ended`, `stay_awake_permission`, `stay_awake_external_reset`,
`stay_awake_unavailable`.

Der Controller (`StayAwakeController`) startet beim ersten Erscheinen der
Sidebar und hört auf `AgentSessionRuntimeStatusStore.statuses` (irgendein
`.working`), alle 30 s auf Strom und Akku (`IOPSCopyPowerSourcesInfo`) und auf
`thermalStateDidChangeNotification`. Systemaufrufe laufen off-main.

**Test-Instanz und Eingriffe von außen (WM8-122, 16.11.2026):** `pmset -a
disablesleep` gilt für den ganzen Mac, und die sudo-Regel gilt für jeden
Prozess des Users. In der Nacht vom 15. auf den 16.11. schaltete eine
Test-Instanz (`scripts/test-instance.sh`) beim Start den Ruhezustand wieder
ein: Ihr erstes `evaluate()` schickte `disablesleep 0`, die Haupt-App merkte
es nicht, der Mac schlief zugeklappt ein. Seitdem:

- Die Test-Instanz (`AppInstance.isTestInstance`) fasst den Ruhezustand nie
  an: kein `sudo -n -l`, kein `pmset`, keine Wache, kein Admin-Dialog, weder
  beim Start noch bei Klick oder Beenden (`StayAwakeController.isAvailable`).
  Knopf und Einstellung zeigen „In der Test-Instanz nicht verfügbar“; der
  Controller bekommt „Freigabe fehlt“ und öffnet keinen Dialog.
- Hält die Haupt-App den Mac wach, liest sie im 30-s-Takt zusätzlich
  `pmset -g` nach. Ist der Ruhezustand von außen wieder an, schaltet sie ihn
  neu ab (Log `stay_awake_external_reset`), und der Tooltip nennt die Uhrzeit.
  Kosten: ein Aufruf von `pmset -g` je 30 s, off-main und nur, solange die App
  den Mac wach hält.
- Der Merker `stay-awake.active` nennt seinen Besitzer (PID und Startzeit,
  `StayAwakeMarker`). Zwei Produktiv-Apps teilen ihn (Neustart mit Übergabe,
  `make run` aus dem Projektordner). Zurückgesetzt und gelöscht wird nur vom
  Besitzer oder wenn der eingetragene Besitzer tot ist: beim Start, beim
  Ausschalten, beim Beenden und in der Wache (sie vergleicht die erste Zeile
  mit der PID ihrer App). Vorher setzte die zweite App beim Start
  `disablesleep 0` und löschte den Merker der ersten, und die alte schaltete
  beim Beenden den Ruhezustand wieder ein, den die neue gerade abgeschaltet
  hatte. Leere Merker älterer Fassungen gelten wie bisher als liegengeblieben.
  Log `stay_awake_marker_other_owner`.

**Bildschirm aus (WM8-186, 24.12.2026):** `disablesleep` hält nur den Mac wach.
Um den Bildschirm kümmerte sich niemand, und unsichtbare Test-Browser melden
mit jedem Bildschirmfoto „Bildschirm anlassen“ (`NoDisplaySleepAssertion`,
Name `Capturing`). Solange `isHoldingAwake` gilt, schaltet der
`DisplayOffController` ihn deshalb selbst aus. Die Regeln stehen pur in
`DisplayOffPolicy`:

| Lage | Verhalten |
|---|---|
| Deckel zu, kein externer Bildschirm | immer aus, beim Zuklappen sofort, auch bei Video, Call und offenem Mikrofon; läuft ein Diktat oder seine Umwandlung, direkt danach. Geht er wieder an, erneut nach 1, 2, 4, 8, dann alle 10 min, aber nur, wenn 60 s keine Eingabe kam (Bildschirmfreigabe, Monitor im Standby) |
| Deckel zu, externer Bildschirm | bleibt an |
| Deckel offen | aus nach 10 min ohne Maus, Tastatur oder Controller |
| Deckel offen, dazu Diktat, gehaltene Controller-Taste, Mikrofon in Benutzung, Video oder Call | bleibt an, danach beginnen die 10 min neu |
| anderer Benutzer vorn (schneller Benutzerwechsel) | nichts tun |

Die 10 Minuten beginnen auch neu, wenn der Bildschirm angeht oder der Deckel
aufgeht: Wer davor sitzt, hat dann noch nichts gedrückt.

- **Video und Call** erkennt `LiveStayAwakeSystem.displayKeepers()` an den
  Zusicherungen aller Programme (`IOPMCopyAssertionsByProcess`, nur
  eingeschaltete vom Typ `PreventUserIdleDisplaySleep` oder
  `NoDisplaySleepAssertion`). Jede zählt, außer sie heißt `Capturing` oder
  kommt von einem Test-Browser (`chrome-headless-shell`, „Google Chrome for
  Testing“, Pfade von Playwright und Puppeteer, normales Chrome ohne
  Dock-Symbol, also mit `--headless`). Im Zweifel bleibt der Bildschirm an.
  Chrome gibt seine Video-Zusicherung zwischendurch kurz zurück; bei offenem
  Deckel wird deshalb erst nach zwei Prüfungen ohne Befund ausgeschaltet.
- **Grenzen:** Eine Webseite mit Endlos-Video im sichtbaren Tab hält den
  Bildschirm an. Ein sichtbares Chrome, das ein Test steuert, zählt als echtes
  Programm. Ein Call ohne Bild, dessen Programm weder Mikrofon noch
  Zusicherung hält, wird nicht erkannt. Bildschirm teilen in Chrome ohne Video
  und ohne offenes Mikrofon schützt nicht, denn es meldet nur `Capturing`. Ein
  Controller zählt nur über die Controller-Steuerung von WhisperM8, nicht in
  einem Spiel, das selbst nichts meldet.
- **Diktat:** Zählt vom Start bis nach dem Einfügen
  (`AppState.isDictationProcessing`), weil die Sperre das Einfügen sonst
  verhindert. Zugeklappt beobachtet der Controller das Ende, statt auf den Takt
  zu warten. Die offene Meldung „Transkription fehlgeschlagen“ zählt nicht mehr
  als Diktat (`isDictationErrorAlertOpen`), andere Dialoge ändern nichts. Prüfungen
  laufen deshalb über den Run Loop statt über die Main-Queue, die ein Dialog
  anhält. Schnellaktionen (markierten Text umarbeiten) zählen nicht als Diktat.
- **Mikrofon:** Gefragt werden die Geräte
  (`kAudioDevicePropertyDeviceIsRunningSomewhere`), nicht die Prozesse:
  `MediaRemoteUIService` meldet sich dauerhaft als Aufnehmender. Antwortet
  CoreAudio für ein Gerät nicht, bleibt der offene Bildschirm an.
- **Ausschalten:** `pmset displaysleepnow`, ohne Rechte und ohne eine
  Einstellung zu ändern. Eine öffentliche Schnittstelle gibt es nicht, `pmset`
  ruft selbst ein privates Framework auf. Die App weckt den Bildschirm nie.
- **Takt:** Das Zuklappen meldet `IOPMrootDomain`
  (`kIOPMMessageClamshellStateChange`, `LidObserver`), der Rest läuft im
  30-s-Takt. Zusicherungen und Mikrofone werden bei offenem Deckel erst nach
  60 s ohne Eingabe gelesen und nie, solange der Bildschirm sicher aus ist.
- **Vor dem Befehl** läuft die ganze Regel ein zweites Mal mit frischem Stand.
  Danach gilt nur noch eine Freigabe (`DisplayOffPermit`), die auf der Queue
  direkt vor `pmset` geprüft wird, und bei offenem Deckel ganz zuletzt noch
  einmal die Eingabezeit. Knopf oder Schalter aus, Beenden, Übergabe an
  eine neue App (Merker), Deckel-, Monitor- und Benutzerwechsel und das Angehen
  des Bildschirms entwerten sie.
- **Fehler:** Ein gescheiterter Befehl zählt nicht als ausgeschaltet und wird
  nach 1, 2, 4, 8, dann alle 10 min wiederholt. Ist die Liste der Bildschirme
  nicht lesbar oder der letzte Monitorwechsel keine 3 s her, wird gewartet.
- **Zuklappen** gilt nur nach einer echten Meldung als frisch. Startet die App
  bei geschlossenem Deckel, zählen Eingaben. War der Deckel weniger als 2 s
  offen, läuft der alte Abstand weiter.
- **Gemessen am 24.12.2026** auf einem MacBook mit OLED, am Strom, zugeklappt,
  ohne externen Bildschirm: Ohne Befehl blieb der eingebaute Bildschirm an.
  Nach `displaysleepnow` schlief er innerhalb von 3 s und blieb bis zur letzten
  Messung nach 16 s aus. macOS führt ihn zugeklappt weiter als online.
  Browser-Tests liefen danach normal, unsichtbar wie sichtbar, samt
  Bildschirmfotos und Klicks.
- **Sperre:** Steht „Passwort erforderlich“ in den Systemeinstellungen auf
  „sofort“, sperrt der Mac mit dem Ausschalten. Chats laufen weiter.
- **Schalter:** Einstellungen › Agent Chats › „Mac wach halten“
  (`stayAwakeDisplayOffEnabled`, ab Werk an). Test-Instanz und Tests fassen den
  Bildschirm nie an. Logs: `display_off`
  (mit `result=ok`, `failed` oder `revoked`), `display_kept_on`.

## Tabs

Die Tab-Leiste ist global pro Fenster, nicht pro Projekt. `headerTabs` wird aus
`openTabIDs` und den Workspace-Sessions aufgebaut; sie enthält offene Tabs aus
allen Projekten in Store-Reihenfolge. Ein Tab zeigt Repo-Badge, Titel,
Live-Status und Close affordance. Gepinnte Sessions sind global persistiert,
aber Pinning ist eine Sidebar-/Aktionssemantik und kein eigenes Fenster.

Klick auf einen Tab selektiert ihn. Cmd-Klick und Shift-Klick verwenden die
pure `TabSelectionResolver`-Semantik für Mehrfachauswahl; Bulk-Aktionen wie
Schließen, Archivieren, Pinning und Farbe wirken auf die Auswahl, wenn die
auslösende Session Teil davon ist. Drag einer Auswahl verschiebt die Gruppe
innerhalb des Fensters als Block; Cross-Window- und Sidebar-Drops gehen über
die Drag-Daten mit Quellfenster.

Reorder in der Leiste nutzt gemessene Tab-Frames und eine sichtbare
Einfügelinie. Vertikales Herausziehen beziehungsweise das Kontextmenü lösen
einen Tab oder eine Auswahl in ein neues Fenster ab. Die genaue
Multi-Window-Mechanik ist in [`multiwindow.md`](multiwindow.md) dokumentiert.

Wird es eng, schrumpfen die Tabs (WM8-80, Tabs 1, Regel pur in
`AgentTabWidthResolver`): Erst teilen sich alle Tabs den Platz gleich, höchstens
190 pt, der aktive mindestens 140 pt. Reicht das nicht für 100 pt je Tab, klappen
Gruppen ohne den aktiven Tab von selbst zu, die größte zuerst; Gruppen mit
mehrfach ausgewählten Tabs und von Hand geöffnete oder geschlossene Gruppen
bleiben, wie sie sind. Ein Klick auf den Chip öffnet eine solche Gruppe bis zum
Neustart der App. Danach werden Tabs bis 64 pt schmal und zeigen einen Kurztitel
(„Gus“ statt „WM8-69 Gus · …“) und nur den Status-Punkt, erst darunter scrollt
die Leiste. Der Platz dafür kommt aus `TabStripArea`: Der Bereich aus Streifen,
Knöpfen und Griff-Fläche ist per `.frame(minWidth: 0, maxWidth: .infinity)` genau
so breit, wie das Fenster ihn anbietet, die Knöpfe sind `fixedSize`, und der
Streifen bekommt höchstens Bereich minus Knöpfe, zwei Abstände und die
Mindest-Griff-Fläche (`stripViewportWidth`). Die Messung hängt damit nur am
Fenster, nicht an den Tabs; `TabStripAreaLayoutTests` prüft das im echten
Rahmen. Gemessen wird mit `onGeometryChange`, nicht über Preferences: Deren Wert
kam im Test erst mit einem späteren Update-Zyklus an und blieb sonst auf 0. Die
Gruppen-Chips werden ebenso gemessen; bis zur ersten Messung gilt eine Schätzung.

Rechts neben der Leiste steht immer das Tab-Menü (Winkel nach unten): Es listet
alle offenen Tabs und trägt den Schalter „Tab-Gruppen“, der früher ein eigener
Knopf war (WM8-80). Für viele Tabs gibt es außerdem den Ctrl-Tab-Switcher. Der
Switcher kennt keinen globalen Modus, sondern drei Situationen: Grid sichtbar
→ die echten Panes werden markiert, maximierter Workspace-Chat → Mini-Map im
Grid-Layout, sonst → Liste der offenen Tabs desselben Projekts. Kacheln zeigen
Status, Stand-Zeile und Dauer; Commit beim Loslassen von Control. Details in
[`tab-switcher.md`](tab-switcher.md).

## Header und Inspector

Der Header über der Detailfläche hält die Fenster-Controls, die globale
Tab-Leiste, das Plus-Menü, die Session-Kontextzeile und den Toggle für den
rechten Inspector. Die Kontextzeile zeigt Status, Session-Titel, Projekt,
Branch, Session-Aktionen, Quick-Buttons für neue Claude-/Codex-Chats und den
Projekt-Opener.

`ChatSidePanel` ist die rechte Spalte, ihre Breite lässt sich ziehen. „Änderungen“
zeigt die geänderten Dateien des gewählten Projekts. Bei einem Chat kommt der
Reiter „Dateien“ hinzu. Mit Ticket-Ansicht gibt es zusätzlich den Reiter „Tickets“
und an den Chats stehen Ticket-Marken
([Tickets am Chat](../../tickets.md#tickets-am-chat-reiter-und-marken-wm8-145)).
Ob die Spalte offen ist, gilt je Fenster. Der zuletzt gesetzte Zustand ist der
Startwert für neue Fenster, auch nach einem Neustart. Die Wahl zwischen Finder
und PhpStorm sitzt im Projekt-Opener der Header-Zeile.

Oben in der Sidebar zeigt `AgentResourceSummaryButton` für laufende,
controllergebundene Sessions Anzahl, CPU und RAM. Sein Popover ergänzt den
RAM-Anteil am Gesamtspeicher und schlüsselt die Werte nach Projekt, Session und
Prozess auf. Das Badge aktualisiert alle 10 Sekunden, das geöffnete Popover alle
2 Sekunden; bei einem inaktiven Fenster pausiert das Polling vollständig.

## Dateiablage pro Chat

Die Ablage enthält nur bewusst präsentierte Ergebnisse, über „Datei hinzufügen“ gewählte Dateien und ausdrücklich gewählte und geprüfte lokale Vorschau-Links (⇧⌘-Klick). Kein Mitschnitt von Terminal, Tools oder Dateizugriffen. Die Dateiauswahl erlaubt mehrere Dateien und prüft sie einzeln. Der Zähler im Reiter bezieht sich auf den ganzen Chat, die Suche nur auf die Dateinamen. Farben und Schriften kommen aus `AppTheme`, wie im Rest des Fensters. Entwurf: [dateien-neu.html](../../../design/dateien-neu.html).

**Übersicht** (`ShelfOverview`): Oben die Filter Alle, Bilder, Dokumente und, sobald es welche gibt, Angeheftete. Darunter stehen die Dokumente, neueste zuerst, in „Alle“ nur drei bis „Alle zeigen“. Dann die Bilder in Reihen mit gleicher Höhe, jedes in seinem eigenen Seitenverhältnis (`ShelfRows`, pur). Der Regler setzt die Höhe von 58 bis 210 Punkten, ab Werk 88; gemerkt in `chatFilesPictureHeight`. Ab 84 Punkten stehen die Namen darunter. Das „…“-Menü enthält Sortierung (Aufnahme, Name, Typ) und „Ablage leeren“, bei schmaler Spalte auch „Datei hinzufügen“. Pfeiltasten, Eingabe und Leertaste bedienen die Übersicht, ⌘F öffnet die Suche, Esc beendet Auswahl oder Suche.

**Runden** (`ShelfRound`): Bilder, zwischen denen höchstens drei Minuten liegen, bilden eine Gruppe mit Uhrzeit des ersten Bilds und Anzahl. Angeheftete stehen am Anfang ihrer Runde. „Neu“ heißt eine Runde, solange sie ein Bild enthält, das der Chat gezeigt und der Nutzer hier noch nicht gesehen hat (`unseen` im Index, ohne neue Revision). Gesehen ist ein Bild erst, wenn es in der offenen Übersicht des vorderen Fensters steht; die Marke bleibt für diesen Besuch stehen. Selbst hinzugefügte Bilder sind nie neu. Bei Sortierung nach Name oder Typ gibt es eine Gruppe ohne Uhrzeit.

**Großansicht** (`PictureStage`, `PictureStageView`): Ein Klick auf ein Bild öffnet es über dem ganzen Chatfenster, immer auf dunklem Grund. Filmstreifen und Pfeiltasten blättern in der Reihenfolge der Übersicht. Klick, Zwei-Finger-Zoom, Mausrad und +/− vergrößern auf die Stelle unter dem Zeiger, Ziehen verschiebt. 100 % heißt ein Bildpunkt je Punkt auf dem Bildschirm. V vergleicht zwei Bilder mit gemeinsamem Ausschnitt, A heftet an, ⌘C kopiert, Esc, Leertaste und ⌘W schließen. Geladen wird zuerst eine Vorschau mit 2048 Bildpunkten; erst wenn sie gestreckt würde, folgt das Original, höchstens 64 Millionen Bildpunkte. Im Speicher bleiben nur das gezeigte Bild und seine Nachbarn, entpackt werden höchstens zwei Bilder zugleich, Überholtes wird abgebrochen. Ein vorgeladener Nachbar wird beim Ansehen noch einmal geprüft. `StageKeys` hält die Tastatur, solange etwas den Chat verdeckt, sonst gingen Tasten ungesehen ins Terminal. Ein beim Schließen gehaltenes Esc fängt `KeyRest` bis zum Loslassen ab, die Wiederholungen eines gehaltenen ⌘W `takesCloseShortcut`; Klicks, Scrollen, ⌘W und der Controller fragen `coversWindow`. Ein geändertes Original übernimmt nur das angesehene Bild, nie ein vorgeladener Nachbar. Ein vom Chat gezeigtes Bild öffnet sich nie von selbst groß, es steht oben in der Übersicht. Nur ⇧⌘-Klick auf einen Bildpfad öffnet es direkt.

**Mehrere Dateien** wählt der Haken in der Leiste oder ⌘-Klick. Unten erscheinen Vergleichen (bei genau zwei Bildern), Anheften, Kopieren, Entfernen und „Im Chat nennen“. Eine Rückfrage gilt für die ganze Auswahl, ebenso Rückgängig. Kopiert wird ein Dokument als Text, ein Bild als Bild, mehrere Dateien als Dateien. `ShelfCopier` wandelt abseits des Main Threads um (TIFF bis 24 Millionen Bildpunkte) und überschreibt nichts, was inzwischen in die Zwischenablage kam. Ein Chatwechsel bricht das Kopieren nicht ab. **„Im Chat nennen“** (`ChatFileMention`) setzt nur die Dateinamen ins Eingabefeld des eigenen Chats, ohne Pfad, Inhalt oder Enter. Es nutzt denselben Weg wie Diktat und „→ Jarvis“ (`BoardChatInputs`, `LiveDictationChatWriter`): Bei Rückfrage, Freigabe, offener Ansicht, Start oder Nutzungslimit wird nichts eingefügt, ein Satz nennt den Grund. Strenger als das Diktat liest `mentionBlock` direkt vor dem Einfügen den Bildschirm: Ein sichtbarer Dialog, eine offene Auswahlliste oder ein noch ausstehendes Enter eines anderen Auftrags sperren auch dann, wenn der Status noch „arbeitet“ sagt. Liegt nach einem Abbruch vermutlich noch der alte Prompt im Feld, wird ebenfalls nichts eingefügt, weil das Feld sonst erst geräumt werden müsste.

**Vorschaubilder** (`ShelfThumbnails`) entstehen nur für sichtbare Kacheln aus erneut geprüften Daten, höchstens drei gleichzeitig, in drei Größen und ohne Bildspeicher auf der Festplatte. Der Zwischenspeicher fasst 96 MB. Gelesen und geprüft wird in der Schreibspur der Ablage, entpackt daneben. Die Bildmaße stehen im Index (`pixels`), damit die Reihen vor dem ersten Vorschaubild richtig stehen; Einträge aus älteren Versionen misst die App beim ersten Öffnen nach.

**Rückgängig** gilt für die letzte im Panel bestätigte Entnahme. Der private Index hält die entnommenen Einträge und die zugehörigen Kopien noch zurück. Nach zehn Sekunden, in denen die Meldung zu sehen ist (verdeckt von der Großansicht oder bei verstecktem Fenster beginnt die Frist danach neu), oder einer weiteren bestätigten Entnahme im Panel verfällt die Rücknahme. Beim erneuten Öffnen des Panels beginnt die Frist für eine noch offene Entnahme neu. Die Rücknahme stellt nur die entfernten Einträge wieder her. Wer inzwischen eine andere Datei geöffnet hat, liest dort weiter. Ohne neue Wahl kehrt die entfernte Auswahl zurück. Liegt unter demselben Pfad bereits eine neu präsentierte Datei, bleibt sie aktuell. Die übrigen Einträge kommen trotzdem zurück. Ein Hinweis nennt die Konflikte. Frühere gesicherte Fassungen bleiben als „Frühere Kopie“ separat lesbar und lassen sich gezielt entfernen. Weder der abgelaufene Timer noch erneutes Präsentieren des Originals ersetzt diese Kopien. Eine reine Referenz auf denselben Pfad wird nicht doppelt angelegt. Die CLI entfernt nach Versionsprüfung weiterhin unmittelbar. Veränderte interne Kopien werden nicht gelöscht.

**Dokumente** öffnen sich in der Spalte. „Dateien“ links oben oder Esc führt zurück an dieselbe Stelle der Übersicht. „Groß lesen“ zieht dieselbe Ansicht über das ganze Fenster, Lesestelle und laufendes HTML bleiben dabei stehen; Pfeile, Bild auf und ab und die Leertaste blättern, ⌘F führt zur Suche, Esc in die Spalte zurück. Kann eine Datei nicht gezeigt werden, wird die Spalte wieder schmal. Anheften, Dateiinformationen, Nennen und Entfernen stehen im „…“-Menü des Dokuments. „Aa“ bietet für formatiertes Markdown die Stile Redaktionell, Ohne Serifen und Buchschrift aus der Systemschrift, 13 bis 22 Punkte, ab Werk 14 ohne Serifen. Die Spalte merkt sich das offene Dokument je Chat bis zum Neustart und die Lesestelle für die jeweilige Fassung getrennt nach Vorschau und Quelltext im Speicher. Webansichten bleiben isoliert, ohne Auslesen ihrer Position oder ihres Inhalts. „Inhalt kopieren“ übernimmt nur auf Klick den geprüften vollständigen Text, nicht den Zustand eines HTML-Formulars. CSV und TSV erscheinen als Texttabelle, ohne Auswertung von Formeln. Die Vorschau zeigt höchstens 200 Zeilen, 24 Spalten und 1024 Bytes je Feld. Bei Kürzung oder Lesefehlern bleibt der vollständige Quelltext verfügbar.

`ChatFileShelf` speichert die Auswahl, Sortierung, Markierungen und Einträge unter `~/Library/Application Support/WhisperM8/chat-files/<lokale Chat-ID>/` (Ordner 0700, Index `files.json` und Kopien 0600). Die lokale ID bleibt bei Kompaktierung und Neustart gleich. Eine Schreibspur ersetzt den Index atomar. Der Pfad bestimmt den Eintrag, nicht der Dateiname allein. Dauerhafte Dateien werden erneut vom Original gelesen. Bei fehlender Datei bleibt der Eintrag samt Hinweis stehen. Für temporäre Pfade in `/private/tmp` oder `/private/var/folders` wird eine private Kopie gesichert. Erst erneutes Präsentieren aktualisiert sie. Keine automatische Bereinigung, kein Versionsarchiv. Der Ordner ist privat gegenüber anderen macOS-Benutzern, kein Schutz vor Prozessen desselben Benutzers mit Dateizugriff.

Eine bewusst präsentierte oder gewählte, unterstützte Datei öffnet sich ohne zusätzliche Abfrage. Das gilt auch für Downloads, Schreibtisch, Dokumente, Archive, andere Projekte, temporäre Ausgaben und lokal angeschlossene Laufwerke. Der [persönliche Ausgabeordner](../../agent-chats-cli.md#dateien-im-eigenen-chat-ablegen) bleibt für neue Ergebnisse verfügbar, ist aber keine Voraussetzung. Bei einer Änderung des Originals lädt ein Klick die neue Fassung. Eine temporäre Kopie wird durch erneutes Präsentieren aktualisiert.

Geprüft wird die einzelne Datei bei jedem Öffnen. Kein Verzeichnis wird freigegeben. Die App prüft zuerst die lokale Mount-Tabelle und danach das geöffnete Objekt einschließlich Dateisystem, Besitzer, Gerät, Inode, Änderungszeit und Größe. Gesicherte Kopien müssen zusätzlich zum gespeicherten Inhaltsabdruck passen. Die App verweigert Symlinks, mehrfach verlinkte Dateien, versteckte und verdächtige Pfade, fremde Chatablagen und Ausgabeordner, Systembereiche, Netzwerkpfade, ausgelagerte Dateien und erkannte Zugangsdaten. Die Prüfung von Text ist heuristisch und erkennt keine Geheimnisse in Bildern. macOS-Berechtigungen bleiben maßgeblich. Bei ungeeignetem Format, ungültigem UTF-8, defektem Bild oder zu großer Datei zeigt das Panel den Grund und bei sicherem Ziel den Weg zum manuellen Öffnen über den Finder.

UTF-8 bis 512 KiB, Bilder bis 24 MiB als statische Vorschau. Markdown unter 32.000 Bytes erscheint formatiert, längere Texte als Quelle. Lokales HTML startet immer in **Vorschau** ohne Skripte. Nur für eine vertraute, in sich geschlossene HTML-Datei kann man **Interaktiv** wählen. Dann funktionieren eingebettete Skripte, etwa zum Umschalten von Ansichten und für lokale Formularlogik. **Quelltext** zeigt den Text. Beim Wechsel der Datei oder beim erneuten Laden geht die Ansicht auf Vorschau zurück. Weder der Chat noch ein gespeicherter Eintrag kann Skripte einschalten.

`ChatHTMLWebView` setzt für jede Aktivierung eine neue, nicht persistente Webansicht ohne Datei-URL auf. Die Datei läuft in einem `srcdoc`-Rahmen mit `sandbox="allow-scripts"` ohne gemeinsame Herkunft. Inhaltsregeln und Dokumentrichtlinie sperren externe Ressourcen, Navigation und Formularversand. Die Webansicht bietet keine App-Brücke und keine Dateiauswahl. Wenn die Inhaltsregeln nicht bereit sind, wird das Dokument nicht interaktiv geladen. **Interaktiv** ist für eigene Entwürfe gedacht, nicht für unbekannte Skripte. Keine vertraulichen Daten in ein HTML-Formular eingeben.

Die Ansicht überträgt keinen Dateiinhalt an den Chat, „Im Chat nennen“ nur Namen. Das Lesen und Schreiben geschieht außerhalb des UI-Threads. Beim Wechsel verwirft das Panel verspätete Ladeergebnisse, nicht die Sammlung.

## Terminal-Bereich

Normale Claude-, Codex-, Background- und Shell-Sessions laufen in einem
eingebetteten SwiftTerm-PTY. `AgentTerminalRegistry` hält Controller pro
Session-ID, sodass laufende Vordergrund-PTYs fensterübergreifend wiedergefunden
und beendet werden können. Der Startpfad baut `AgentLaunchCommand` über
`AgentCommandBuilder`; er nutzt die Login-Shell-Umgebung statt des rohen
GUI-Environments.

`AgentSessionDetailView` bereitet den Launch vor, zeigt währenddessen
Transkript-/Ladezustände und rendert danach `AgentTerminalView`. Der Controller
setzt Theme-Palette, Keyboard-Profil, Link-Interceptor, Scroll-Guard,
Datei-Drop und graceful Termination. Details stehen in
[`terminal.md`](terminal.md).

Claude Agent Views sind ein eigener PTY-Pfad mit `AgentSessionKind.agentView`.
Sie starten die `claude agents`-TUI, tragen ein `VIEW`-Badge in Header und
Switcher und zeigen im Header eine zusätzliche Subsession-Zeile. Diese Zeile
kommt aus `ActiveBackgroundSessionTracker`: Der Tracker pollt die
Claude-Job-State-Dateien nur für selektierte Agent-View-Tabs und wird bei
Tastendruck im Terminal über `setUserKeystrokeListener` sofort angestoßen.

## Verlaufsansicht

Ist kein Live-Terminal offen, zeigt die Detailfläche den Verlauf der Session als
**eine** Textansicht im Stil der Claude-Code-CLI (`❯` Prompt, `⏺` Antwort/Tool,
`⎿` Ergebnis, `✻` Thinking). `AgentTranscriptContainerView` (in `Views/Transcript/`)
trägt Meta-Leiste, optional die Summary-Karte und darunter `TranscriptTextView`, ein
einzelnes `NSTextView` mit TextKit 2. Den Zeilenstrom baut `TranscriptTextRenderer`
off-main und abbrechbar. Gelayoutet wird nur der sichtbare Ausschnitt; Textauswahl
über den ganzen Verlauf, ⌘F und Kopieren kommen nativ. Gekürzt werden nur
Tool-Ausgaben („+N Zeilen“), Antworttexte nie.

Die früheren Timeline- und Bubble-Ansichten sind seit 01.08.2026 entfernt (sie bauten
pro Nachricht eine SwiftUI-Hierarchie und froren mit mehreren Grid-Panes die App ein).
`TranscriptTimelineBuilder` lebt nur noch als Datenprojektion für die Summaries.

## Detail-Views

`AgentSessionDetailView` ist die Detailansicht für interaktive Sessions mit
PTY. Sie startet oder resumed Claude/Codex/Terminal, bindet externe
Session-IDs, meldet Launch/Termination zurück und hält Transcripts nachladbar.

`SubagentJobDetailView` ist die Detailansicht für Codex-Subagent-Jobs vor der
Übernahme. Sie rendert keinen PTY, sondern Job-Status, Auftrag, Report,
Metriken, Live-Transcript aus dem Job-Eventstrom, Stop, Follow-up-Composer,
Report-zu-Parent-Routing und die Übernahme in einen interaktiven Codex-Chat.
Nach der Übernahme greift wieder der normale `AgentSessionDetailView`-Pfad.

## Tastatur-Shortcuts

Die Agent-Chat-Shortcuts liegen als lokale `NSEvent`-Monitore in
`AgentChatsView+Shortcuts`. Sichtbar im Code sind unter anderem Tab schließen
per Cmd-W, neuer Chat per Shortcut-Pfad, Tab-Navigation mit Cmd+Option+Pfeil
beziehungsweise Cmd+Shift+Pfeil, Ctrl-Tab-Switcher mit Pfeilnavigation,
Tab-Strip-Mausradscroll, Zwei-Finger-Swipe für Tabwechsel und Doppelklick auf
die freie Titelzone für System-Zoom.

Ctrl+Option+Tab springt zum Chat, der am längsten auf Eingabe wartet
(`.awaitingInput`, sortiert nach `statusSince`); wiederholt gedrückt geht es
zum nächsten wartenden. Umfang sind alle nicht archivierten Chats, auch ohne
offenen Tab — der Sprung öffnet sie wie ein Sidebar-Klick. Wartet keiner,
passiert nichts. Die Reihenfolge liegt im puren `NextWaitingChatResolver`.

Terminal-spezifische Tastenkombinationen sind vom Fenster-Shortcut getrennt:
`TerminalKeyboardProfile` entscheidet, welche Bytes für Claude Code, Codex,
`claude agents` oder eine Plain Shell an das PTY gesendet werden.

## Schlüsseldateien

- `WhisperM8/Views/AgentChatsView.swift` ist der SwiftUI-Orchestrator für Fensterlayout, Sidebar, Header-Tabs, Detailfläche, Sheets, Store-Bridges und lokale Event-Monitore.
- `WhisperM8/Views/AgentChatsView+Shortcuts.swift` enthält die lokalen AppKit-Shortcut- und Scroll-Monitore für Tabwechsel, Cmd-W, Ctrl-Tab, Titelzonen-Zoom und Tab-Strip-Scroll.
- `WhisperM8/Views/AgentChatsSidebarViews.swift` rendert Projektgruppen, Session-Rows, Subagent-Kinder, Footer und Sidebar-Drop-Zonen.
- `WhisperM8/Services/AgentChats/AgentSidebarModelBuilder.swift` baut die pure, getestete Sidebar-Projektion inklusive Scope, flacher Liste, Subagent-Kindzuordnung und Variante-D-Split.
- `WhisperM8/Services/AgentChats/AgentDragDropPlanner.swift` plant richtungsabhängige Session-Reorders, Cross-Project-Moves und Projekt-Reorders als pure Logik.
- `WhisperM8/Services/AgentChats/AgentWindowStore.swift` ist die Single Source of Truth für Fenster, Tabs, Pinning, Projekt-Expansion, Unread-Subagents und ephemere Multi-Selection.
- `WhisperM8/Services/AgentChats/AgentResourceMonitor.swift` erfasst und aggregiert CPU-/RAM-Werte des Prozessbaums laufender Sessions.
- `WhisperM8/Views/AgentResourceSummaryButton.swift` rendert Ressourcen-Badge und Detail-Popover samt Polling-Lebenszyklus.
- `WhisperM8/Views/OverlayScrollers.swift` erzwingt den Overlay-Stil für die Sidebar-ScrollView und reagiert auf Systemänderungen.
- `WhisperM8/Views/AgentChatChromeViews.swift` enthält Chrome-Hilfen wie Mittelklick-Catcher, Drag-Exclusion, Titelzonen-Zoom und Tab-Button.
- `WhisperM8/Views/AgentStatusIndicator.swift` rendert die kompakten Statusanzeigen für working, awaiting input, idle, errored und stopped.
- `WhisperM8/Views/AgentTabSelection.swift` enthält die pure Multi-Select-Semantik der Tab-Leiste.
- `WhisperM8/Views/AgentTabReorderDrop.swift` enthält pure Reorder-Geometrie, Gruppen-Reorder und den Drop-Delegate der Tab-Leiste.
- `WhisperM8/Views/TabSwitcherModel.swift` enthält die pure Ctrl-Tab-State-Machine und die Metrik der Projekt-Liste; Umfang, Kachel, Mini-Map und Grid-Markierung stehen in [`tab-switcher.md`](tab-switcher.md).
- `WhisperM8/Views/AgentTerminalView.swift` bindet SwiftTerm ein und verwaltet Controller, Registry, Scroll-Guard, Link-Routing und Datei-Drop; Keyboard-Profile und Shortcut-Handler liegen in `WhisperM8/Views/TerminalKeyboard.swift`.
- `WhisperM8/Views/Transcript/` enthält die Timeline-, Markdown-, Report-, Summary- und History-Views der Transcript-Darstellung.
- `WhisperM8/Views/AgentSessionDetailView.swift` ist die Detailansicht für interaktive PTY-Sessions.
- `WhisperM8/Views/RegieFilePreview.swift` steuert die Dateiablage in der rechten Spalte; Übersicht, Großansicht, Reihen- und Zoomrechnung liegen in `WhisperM8/Views/ChatFiles/`, das Dokument in `ChatFileReader.swift`.
- `WhisperM8/Views/SubagentJobDetailView.swift` ist die Detailansicht für headless Codex-Subagent-Jobs.

## Keywords

Agent Chats UI, Agent-Chat-Fenster, Fenster-Chrome, versteckte Titelzeile,
Sidebar, Projektliste, Chatliste, Session-Row, Statuspunkt, arbeitet,
wartet auf Eingabe, Sidebar-Scope, Aktiv, Zuletzt, Alle, flache Sidebar,
Projektgruppen, gepinnte Chats, Archiv-Modus, Subagent-Kinder,
Subagent-Footer, Variante D, fertige Subagents, Segment-Meter,
ephemere Subagent-Expansion, selektiertes Kind, Unread-Sortierung,
blauer Unread-Dot, ungelesenes Subagent-Ergebnis, globale Tabs, Tab-Leiste, Pinning,
Multi-Select, Cmd-Klick, Shift-Klick, Bulk-Aktion, Tab-Reorder,
Einfügelinie, Drag Drop, Sidebar-Reorder, richtungsabhängiger Reorder,
Cross-Project-Move, Projekt-Reorder, `AgentDragDropPlanner`, Tear-off,
neues Fenster, Ctrl-Tab-Switcher, Mini-Map, Grid-Markierung, Stand-Zeile,
Overflow-Menü, Terminal, SwiftTerm, LocalProcessTerminalView, PTY,
Ressourcenmonitor, CPU-Monitoring, RAM-Monitoring, RAM Share,
Prozessbaum-Aggregation, `AgentResourceMonitor`, `AgentResourceSummaryButton`,
10-Sekunden-Polling, 2-Sekunden-Polling, inaktives Fenster,
Overlay-Scroller, Legacy-Scroller, 15-Punkt-Scroller, `overlayScrollers()`,
`OverlayScrollersApplier`, `preferredScrollerStyleDidChangeNotification`,
Dateiablage, Dateien-Reiter, Bildergalerie, Großansicht, Bildvergleich, Runden,
Im Chat nennen, `ShelfOverview`, `PictureStage`, `ChatFileMention`,
Transcript, Timeline, Report, Summary, `AgentChatsView`,
`AgentChatsView+Tabs`, `AgentChatsView+Shortcuts`,
`AgentChatsSidebarViews`, `ProjectChatGroup`, `SessionListButton`,
`AgentSidebarModelBuilder`, `SubagentChildSplit`, `AgentWindowStore`,
`AgentStatusIndicator`, `statusPublisher(for:)`, `ChatTabButton`,
`TabSelectionResolver`, `TabReorderGeometry`, `TabGroupReorder`,
`TabSwitcherModel`, `AgentTerminalRegistry`, `AgentTerminalController`,
`AgentTerminalView`, `AgentSessionDetailView`, `SubagentJobDetailView`,
`AgentTranscriptContainerView`, `TranscriptTextView`, `TranscriptTextRenderer`,
rechter Inspector, Projekt-Inspector, Header-Actions, Plus-Menü,
Projekt öffnen, Finder öffnen, PhpStorm öffnen, Agent View, Claude Agent View,
VIEW-Badge, aktive Subsession, `ProjectDetailPanel`,
`newChatProjectPicker`, `BackgroundDispatchModal`, `SubAgentLibrarySheet`,
`ActiveBackgroundSessionTracker`, `TerminalScrollGuard`, `TerminalShortcut`,
`TerminalDropPayload`, `PhpStormLauncher`.
