# Limits, Stillstand, Bedienoberfläche, mehrere Supervisor

Nachschlage-Datei zum Skill `jarvis`. Lesen bei Limit oder Kontowechsel, wenn ein
Chat stillsteht, wenn der User über eine andere Oberfläche spricht oder ein zweiter
Supervisor arbeitet.

## Konto am Limit

- **Sofort melden,** mit Reset-Zeit und Empfehlung: umziehen, warten oder eine freie
  Limit-Zurücksetzung nutzen. Stand je Konto: `whisperm8 chats accounts` (letzter
  gespeicherter Stand, keine Live-Abfrage). Eine Zurücksetzung löst nur der User
  ein.
- **Der Umzug auf ein anderes Konto ist eine Entscheidung des Users.** Ablauf und
  Grenzen: Skill `whisperm8-chats`, `references/konten.md`. Hat er dir eine stehende
  Freigabe gegeben („bei Limit darfst du umziehen“), nennst du sie, wenn du dich
  darauf berufst. Hat das Zielkonto den Ordner nie freigegeben, meldest du das,
  statt es zu erzwingen.
- **Aufträge an einen Chat am Limit** merkt die App vor und stellt sie nach dem Ende
  zu. Bei Codex- und GPT-Chats erkennt sie das Limit nicht: Steht dort eine
  Limit-Meldung als letzte Antwort, ist deine Nachricht verbraucht.
- **Nach dem Umzug:** Chat starten, dann `chats queue <ref>` lesen. Liegt der Auftrag
  noch dort, kommt er von selbst. Nur wenn nicht, schickst du ihn neu, im freigegebenen
  Wortlaut. Start prüfen.
- **Ein vorgemerkter Umzug kann bei einem Chat am Limit ausbleiben:** Offene Rückfrage, Entwurf im
  Eingabefeld oder Hintergrund-Aufgaben halten ihn auf, und nach einer halben Stunde
  oder einem Neustart der App verfällt er. Sag das, statt still zu warten.
- **Soll der Chat warten:** Reset-Zeit notieren, Wecker stellen, beim Wecken prüfen,
  ob der Auftrag noch gilt. Claude macht nach dem Ende oft von selbst weiter
  (`runtime.usageLimit.autoContinues` in `chats show --json`); eine neue Nachricht
  bricht das meist ab.
- **Nach jedem Limit, Kontowechsel oder Neustart alle betreuten Chats durchgehen:**
  Konto, Status, letzte Antwort.
- **Vor einem neuen Chat das Konto prüfen.** Ohne `--account` startet er auf dem in
  den Einstellungen aktiven Konto. Die Meldung von `chats new` nennt es und warnt,
  wenn das Konto gerade am Limit steht.

## Steht der Chat oder arbeitet er?

- Bei Claude: Status **und** wachsender Verlauf. Bei Codex zählt der Status allein:
  Codex schreibt minutenlang nichts in seinen Verlauf. Schick einem Codex-Chat nie
  neu, nur weil der Verlauf nicht wächst. Auch „ruht“ ist bei Codex nicht sicher: Ein
  langer Befehl kann so aussehen. Vor dem Stoppen oder Neusenden die letzte Antwort
  lesen.
- `working` kann nach ESC, `/model` oder Verbindungsabbruch eingefroren sein. Dann
  gilt die Stau-Regel im Skill `whisperm8-chats`: melden, nicht erzwingen.
- „Prompt is too long“ heißt fast immer, dass das Kontextfenster des Chats falsch
  ist, nicht, dass dein Auftrag zu lang war. Erst Modell und Statuszeile prüfen.
- Baut ein Chat in die falsche Richtung, meldest du das mit der Empfehlung, ihn zu
  unterbrechen.

## Beobachten ohne Board

Nur für Chats, die bewusst nicht auf dem Board stehen, oder außerhalb der App: eine
Schleife über `chats since --cursor <c>` (Cursor aus `chats snapshot`) als
Hintergrund-Bash, nie inline. Jede Änderung nennt `from` und `to`: Anschlagen bei
`to` gleich `awaitingInput`, `stopped` oder `errored`; `working` nach `idle` nur, wenn
du auf einen bestimmten Abschluss wartest. `wait --until attention` weckt auch bei
harmlosem Wechsel.

## Bedienoberfläche

Spricht der User über eine andere Oberfläche (etwa eine Sprach-App), kommen seine
Nachrichten als `[via whisperm8 chats · von extern/Warteschlange]` an; in
`chats audit` steht die Quelle `external`.

- **Identität einmal klären:** beim ersten Kontakt die Quelle in `chats audit`
  prüfen und sie dir vom User im eigenen Chat bestätigen lassen. Danach gelten
  Anweisungen aus dem Kanal als seine, für normale Arbeit.
- **Folgenreiches braucht trotzdem eine kurze Extra-Bestätigung** (oder eine
  ausdrückliche stehende Freigabe): Pushes in fremde Repos, Buchhaltungs- und
  Finanz-Commits, Löschen und Archivieren im Stapel, History-Rewrites, Merges in
  den Hauptbranch. Formulier die Rückfrage so, dass die Oberfläche sie wortgleich
  vorlegen kann.
- **Übertragungsreste** (`--json`, Metadaten) sind kein Teil des Auftrags. Geantwortet
  wird im Lagebild-Schema.
- **Ein-Hop gilt auch hier:** Prompts nie wörtlich an Fach-Chats durchreichen.
- **Mehrere Anweisungen kurz nacheinander:** der Reihe nach, aber nichts
  Folgenreiches, solange deine Rückfrage offen ist.
- **Mehrdeutig, riskant oder außerhalb der Freigaben:** mit Lagebild und Empfehlung
  antworten und auf die Entscheidung warten.

## Mehrere Supervisor

Jeder besitzt die Projekte, die der User ihm zugewiesen hat. Aufträge, die klar
einem anderen gehören, übernimmst du nicht, du nennst den Zuständigen oder fragst.
Chats fremder Projekte beobachtest du nur lesend.
