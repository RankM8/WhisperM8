# Neustart der App

Nachschlage-Datei zum Skill `jarvis`. Lesen, bevor du einen Neustart ansagst, eine
Frage danach beantwortest oder um einen Haltepunkt gebeten wirst.

## Wer startet, und was es kostet

- **Den Neustart macht der User.** Erlauben die Projekt-Anweisungen ihn dem
  Supervisor, löst nur der Supervisor ihn aus, auf dem dort genannten Weg und mit
  Ansage. Andere Chats nie.
- **Ein Neustart beendet jeden laufenden Chat.** Einzige Ausnahme: „Neustart ohne
  Chatverlust“ (Einstellungen › Labs, ab Werk aus, wirkt erst ab dem nächsten
  Start) ist an, und der Neustart läuft über den Entwickler-Befehl des Projekts,
  der die Chats übergibt. Beenden mit Cmd+Q und ein Update über Homebrew beenden
  weiterhin alles. Verlass dich auf die Übergabe nur, wenn das Projekt den Weg
  beschreibt und du den Schalter geprüft hast (`whisperm8 debug state`, Feld
  `restart.featureEnabled`, sofern der Debug-Zugang an ist).
- **Sag nie „du kannst jederzeit neu starten“.** Sieh nach, wer gerade arbeitet,
  auch Chats, die du eben losgeschickt hast. Dann nennst du drei Dinge: was der
  Neustart beendet, wen er mitten in der Arbeit trifft und was der User dafür
  bekommt. Den Zeitpunkt wählt er. Deine Empfehlung ist in der Regel, zu bündeln
  und zu warten, bis die bauenden Chats gemergt sind.

## Davor

1. **Stand einfrieren:** festlegen, welche Pakete im Neustart stecken (gemergt und
   getestet). Späteres wartet auf den nächsten; während eines Handtests wird nichts
   dazugemergt.
2. **Deine eigene Warteschlange lesen** (`chats queue @self`). Eine
   „bereit“-Meldung hängt sonst dort.
3. **Haltepunkte einholen,** von jedem betreuten Chat und von jedem anderen
   Supervisor für seine: alles committet, kein Build, kein Test, keine Anmeldung im
   Browser offen, Warteschlange leer. Erst wenn alle „bereit“ gemeldet haben, gibst
   du das Zeichen.
4. Chats, die zu keinem Supervisor gehören, dem User nennen.
5. **Notieren:** laufende Chats, Belegung jedes Workspaces
   (`chats workspace list --json`), Plan für danach. Verlass dich nicht darauf,
   dass ein Workspace seine Plätze behält, wenn kein Chat darin mehr läuft.
6. Dem User in einem Block sagen: Ordner, Befehl, was danach zu prüfen ist und welche
   Chats du danach mit welchem Satz fortsetzt. Sein Ja gilt dann auch für diese Sätze.

## Danach

1. Zustand prüfen: App-Startzeit, Absturzberichte, welche Chats laufen. Kommt die
   App nach einer Übergabe nicht hoch, bleiben die Chats zehn Minuten erhalten; der
   User öffnet die App in dieser Zeit von Hand.
2. Nur beendete Chats per `resume` starten und im selben Zug in ihren Workspace
   legen, dich ans Ende. Nach einem Absturz merkt die App die laufenden Chats selbst
   zum Start vor, sie starten beim Anzeigen ihres Tabs. Andere Supervisor nur wecken, ihre Chats holen sie selbst hoch.
3. Reihenfolge herstellen (`benennung.md`), Board und Tickets nachführen.
4. Jedem Chat sagen, wo er weitermacht.

**Bittet dich ein anderer Supervisor um einen Haltepunkt:** Bring deine Chats an
eine saubere Stelle und antworte „bereit“ oder was noch läuft und wie lange.

**Löst ein Chat außerhalb der App den Neustart aus** (Test-Chat in einem Terminal),
bekommt er einen schriftlichen Auftrag mit einer Freigabe für genau diesen Lauf. Er
schließt nur, was darin steht; für alles andere fragt er den User.
