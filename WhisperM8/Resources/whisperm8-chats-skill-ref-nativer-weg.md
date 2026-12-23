# Der native Weg: `SendMessage` an einen laufenden Claude-Chat

Nachschlage-Datei zum Skill `whisperm8-chats`. Lesen, bevor du einen anderen Chat
per `SendMessage` ansprichst. Wann welcher Weg gilt, steht im Skill.

Eine native Nachricht kommt zwischen zwei Arbeitsschritten an, nicht erst nach dem
Turn, und lässt eine offene Rückfrage an den User unberührt.

```bash
whisperm8 chats address <ref>          # uds:/tmp/cc-socks/<pid>.sock
whisperm8 chats address <ref> --json   # dazu nativer Name, Konto, Status, usageLimit
```

- `ListAgents` sieht nur das eigene Konto; die Adresse aller Konten liefert die
  App. Dann `SendMessage({to: "uds:/tmp/cc-socks/<pid>.sock", message: "…"})`.
- **Exit 4:** nicht nativ erreichbar (Codex, gestoppt, noch keine Sitzung). Dann
  die CLI nehmen, ebenso wenn es `SendMessage` in deinem Chat nicht gibt.
- **`usageLimit` gesetzt:** Die Nachricht käme an, der Chat arbeitet aber nicht.
  Dann `enqueue`.
- Die Adresse gilt nur, solange der Prozess läuft. Nach einem Neustart des Chats
  neu holen, nicht merken.
- Die Antwort kommt als `<cross-session-message from="uds:…">`. Zum Antworten das
  `from` als `to` nehmen. Willst du nur wissen, wann der Chat fertig ist:
  `notify_when_idle: true`.
- **Antwortweg ausdrücklich nennen.** Claude schlägt dem Empfänger vor, dir zu
  antworten. Soll die Antwort an einen Dritten gehen, schreib dessen Adresse oder
  Ref in die Nachricht.
- **`[Cross-session delivery notice]`:** Die Nachricht wurde zurückgehalten oder
  abgelehnt (verschiedene Rechte-Klassen). Dem User melden, dann die CLI nehmen.

**Dieselben Regeln, ohne dass ein Schutz sie erzwingt:** Bestätigung vor Nachrichten
an fremde Chats (Regel 1 im Skill, mit denselben zwei Ausnahmen), nie an sich selbst,
nie weiterreichen. Die App trägt jede native
Nachricht an einen ihrer Chats in `chats audit` ein (Methode `native-message`).
