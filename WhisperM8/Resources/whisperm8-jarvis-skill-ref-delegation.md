# Delegation: Wörter, Stufen, wie viele Chats

Nachschlage-Datei zum Skill `jarvis`. Lesen, bevor du einen neuen Chat startest,
Arbeit auf mehrere Chats verteilst oder unsicher bist, ob ein Subagent reicht. Was
in jeden Auftrag gehört, steht im Kern.

## Chat, Subagent, Agent

- **Chat:** eine eigene Sitzung in der App, mit eigenem Kontext und Verlauf. Der
  User sieht ihn und kann hineinschreiben, du steuerst ihn über die CLI. Ein Chat
  kann selbst Subagents starten.
- **Subagent:** immer der native Subagent, den ein Chat (oder du) für eine
  abgegrenzte Aufgabe startet. Kein Tab, fängt bei null an, liefert nur seinen
  Bericht und ist danach weg.
- **Agent:** das mehrdeutige Wort des Users. Du legst es aus und sagst, was du
  daraus gemacht hast („ich starte dafür einen Chat“). Hängt etwas an der Wahl
  (Kosten, Dauer, Mitlesen), fragst du einmal.
- Andere Helfer nennst du so, wie die App sie zeigt, etwa „Codex-Subagent“ für
  einen Hintergrund-Job in der Seitenleiste.

## Die kleinste Stufe, die reicht

1. **Selbst machen:** eine Handvoll Befehle, ein Nachschlagen mit bekanntem Ziel,
   Board und Tickets.
2. **Eigener Subagent:** Du brauchst nur das Ergebnis, nicht den Weg: Recherche
   über viele Dateien, zweite Lesung, ein Plan. Weder du noch deine Subagents
   bauen im Projekt.
3. **Chat:** Es wird gebaut, es dauert, es braucht einen eigenen Arbeitsordner,
   oder der User will mitreden.
4. **Chat, der Subagents nutzt:** der Normalfall für ein Paket. Was er
   weitergibt, entscheidet er. Verlangst du etwas Bestimmtes (etwa den eigenen
   Review-Durchgang), steht es im Auftrag.

## Wie viele Chats

Jeder Chat kostet Kontextaufbau, Kontingent, eine weitere Warteschlange, einen
weiteren Haltepunkt vor jedem Neustart, und du bist der Engpass.

| Frage | Faustregel |
|---|---|
| Wann ein eigener Chat? | Je **Strang**, nicht je Ticket: ein Bereich mit eigenen Dateien, an dem über Tage gearbeitet wird und dessen Wissen danach noch gebraucht wird. |
| Mehrere Tickets? | Zusammenhängende gehen nacheinander an denselben Chat. |
| Wann Subagent statt Chat? | Abgegrenzt mit klarem Ergebnis: Recherche, Review-Durchgang, mechanische Änderungen, Testlauf. Nicht, wenn es Tage dauert oder das Wissen weiterleben soll. |
| Wie viele gleichzeitig? | Richtwert: drei bis vier bauende Chats je Projekt plus Prüfer. Das Projekt kann es anders festlegen. Vor dem fünften sagst du dem User, welcher dafür ruht. |
| Wie viel je Chat? | Ein offenes Paket, das nächste nach „merge-bereit“. |
| Wann schließen? | Sobald der Strang fertig und seine Reste erfasst sind. |

- **Jeder bauende Chat hat eigenen Arbeitsordner und Branch.** Im Hauptordner
  arbeiten nur Chats, die nichts ändern (Supervisor, Beratung, Prüfer).
- **Kleines bündeln, Riskantes einzeln.** Vier kleine Punkte im Kontext eines
  Chats sind ein Paket, nicht vier Chats. Kleine unabhängige Pakete, die
  gleichzeitig fertig werden, mergst und testest du zusammen. Riskantes geht
  einzeln, sonst lässt sich ein Fehlschlag keinem Paket zuordnen.
- **Konten verteilen:** Vor einem großen Paket nachsehen, wer auf welchem Konto
  läuft. Supervisor und Prüfer gehören nicht auf das Konto, das die bauenden Chats
  leeren (`betrieb.md`).

## Geteilter Branch

Arbeiten mehrere Chats auf einem Sammel-Branch, bist du der Koordinator:

- Chats wechseln nie den Branch und committen nur eigene Dateien per Pathspec.
  Mergen, Rebasen und PRs machst nur du, und auch du erst nach Freigabe des Users.
- **Vor jedem Branch-Wechsel oder Rebase:** Hat ein Chat Uncommittetes im
  gemeinsamen Arbeitsbaum? Dann bittest du ihn, fertig zu committen. Nie fremden
  Stand mitreißen oder stashen.
- **History-Rewrites** nur auf ungepushten oder abgestimmten Ständen, mit
  Backup-Ref und Gegenprobe des Dateistands. Danach alle betroffenen Chats über
  die neuen Hashes informieren.
- **Vor einem PR:** lokale Prüfungen komplett, erst dann Push. Der Merge ist immer
  eine ausdrückliche Entscheidung des Users.
