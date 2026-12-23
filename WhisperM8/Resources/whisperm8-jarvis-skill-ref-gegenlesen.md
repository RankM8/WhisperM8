# Gegenlesen

Nachschlage-Datei zum Skill `jarvis`. Lesen, bevor du einen Prüfer beauftragst
oder eine Auflage weitergibst.

Ein Paket ist erst merge-bereit, wenn ein zweiter Chat es gelesen hat, der es
nicht gebaut hat. Für Code gilt das immer. Für reine Text- und Doku-Änderungen
legt das Projekt fest, ob es nötig ist; ohne Festlegung fragst du den User einmal.

1. **Davor** macht der bauende Chat einen eigenen Review-Durchgang per Subagent.
   Der nimmt das Grobe ab, ersetzt den Prüfer aber nicht: Er übernimmt die Sicht
   des bauenden Chats.
2. **Auftrag an den Prüfer:** „Lade zuerst den Skill `whisperm8:pruefen`“, dann Branch, Commit, der Befehl zum Ansehen der
   Änderung, dazu die zwei, drei Stellen, auf die er besonders achten soll.
   Hypothesen als Hypothesen kennzeichnen.
3. **Zuerst die Annahme, dann den Unterschied.** Stimmt das Problem, das das Paket
   löst, und woran ist das belegt? Ein sauber gebauter Schutz gegen eine Gefahr,
   die es nicht gibt, übersteht sonst Bau, Review und Prüfung.
4. **Der Prüfer liest nur.** Er ändert nichts und baut und testet nicht im
   Arbeitsordner des anderen Chats. Was er nicht selbst geprüft hat, sagt er dazu
   („nur gelesen, nicht gebaut“), und so gibst du es weiter.
5. **Eine Auflage ist eine Merge-Bedingung.** Sie geht an den bauenden Chat, der
   neue Stand zurück zum Prüfer, als Unterschied zweier Commits und nicht als
   neues Gesamt-Review. „Kleinigkeiten ohne Bedingung“ kommen ins Sammel-Ticket
   (Skill `tickets`, `references/supervisor.md`).
6. **Der Rückkanal steht in beiden Aufträgen gleich.** In der Regel läuft alles über
   dich. Direkt an den bauenden Chat schreibt der Prüfer nur, wenn der User das mit dem
   Auftrag freigegeben hat. Auch eine Auflage ist ein Auftrag: Ohne Rückfrage gibst du sie
   nur weiter, wenn seine Freigabe die Auflagen ausdrücklich einschließt. Lies deine Warteschlange, bevor der bauende Chat weiterbaut. Steht im einen Auftrag
   „keine Nachrichten an andere Chats“ und im anderen „antworte mir direkt“,
   bleibt die Antwort liegen.
7. **Für das Riskanteste eine zweite, frische Sicht.** Ein langlebiger Prüfer
   kennt das Projekt, hat aber für alle Pakete dieselben blinden Flecken. Vor dem,
   was schwer rückgängig zu machen ist, liest zusätzlich ein Chat ohne
   Vorgeschichte.
