# Claude-Konten, Limits, Umzug

Nachschlage-Datei zum Skill `whisperm8-chats`. Lesen bei „zieh die Chats auf Konto
X“, „welches Konto hat noch Luft“, „der Chat steht am Limit“.

## Stand ansehen (ohne Rückfrage)

- `whisperm8 chats accounts` zeigt je Claude-Konto den letzten bekannten Limit-Stand
  und freie Limit-Zurücksetzungen (Anzahl, Art, Ablauf, ob gerade nutzbar). Nur
  gespeicherte Werte, keine Live-Abfrage; sag das dazu. Einlösen kann eine
  Zurücksetzung nur der User auf claude.ai.
- Konto je Chat: Feld `account` in `list --json` und `show --json` (`main` ist das
  Hauptkonto, `null` bei Codex). Limit eines Chats: `runtime.usageLimit` mit Ende und
  `autoContinues` (macht Claude danach von selbst weiter?). `list` zeigt „limit bis …“.
- Bei Codex- und GPT-Chats erkennt die App das Limit nicht.

## Neuer Chat

Ohne `--account` startet er auf dem Konto, das in den Einstellungen aktiv ist. Ist es
abgemeldet, abgelaufen oder verschwunden, bricht der Befehl ab (Exit 3) und weicht nie
still aufs Hauptkonto aus. Welches Konto es wurde, steht in der Meldung und in
`session.account` / `session.accountSource`. Steht das Konto gerade am Limit, warnt der
Befehl. `--account` gilt nur für Claude-Chats.

## Umziehen: `move-account`

**Immer bestätigen lassen.** Ablauf für „zieh alle aktiven Chats auf Konto zweit“:

1. `list --scope active --json`, Claude-Chats sammeln.
2. `move-account <ref> <ref> … --to zweit --dry-run`. Die Vorschau ändert nichts und
   nennt je Chat, was passiert und warum einer bleibt.
3. Vorschau zeigen, bestätigen lassen. Bei laufenden Chats dazusagen, ob
   `--stop-and-resume` sie mitnähme (`wouldMove`), nach dem Turn vormerkte
   (`wouldSchedule`) oder was sie blockiert.
4. Ausführen und melden: umgezogen, vorgemerkt, übersprungen mit Grund.

- **Ohne `--stop-and-resume`** werden laufende Chats übersprungen. Mit dem Schalter
  hält die App ruhende an, zieht um und merkt den Neustart vor (startet beim Anzeigen
  des Tabs). Nur, wenn der User das Anhalten ausdrücklich will.
- **Beschäftigte** (arbeitet, offene Rückfrage, Entwurf, Hintergrund-Aufgaben) hält
  sie nicht an, sondern merkt sie vor (`scheduled`): Sie wechseln nach dem Turn. Die
  Vormerkung verfällt nach einer halben Stunde und bei einem Neustart der App.
- **Exit 4 heißt nur „nicht alle sind schon im Ziel“.** Lauter `scheduled` ist nach
  Plan, kein Fehler. Ergebnis je Chat lesen, nicht wiederholen.
- **Ordner im Zielkonto nie freigegeben** (`stopBlocked: trustMissing`): Die App hält
  nichts an und merkt nichts vor. Ausweg: Der User öffnet den Ordner einmal im
  Zielkonto und gibt ihn frei.
- **`--force`** hält auch arbeitende Chats sofort an: nur, wenn der User genau das
  verlangt. Die eigene Sitzung wird nie angehalten.
- Rückgängig geht in der App („Letzten Kontowechsel rückgängig machen“).
  Hintergrund-Agenten bleiben immer im Hauptkonto.
