# Aktiv-Workspace, Stoppen, Tabs

Nachschlage-Datei zum Skill `jarvis`. Lesen, bevor du einen Chat stoppst, einen
Tab schließt oder den Workspace umbaust. Die Grundregel steht im Kern: Laufende
Chats, die du betreust, liegen drin, gestoppte draußen, du im letzten Platz. Hat der
User etwas anderes festgelegt, geht das vor: Sollen etwa gestoppte Chats mit frischer
Arbeit bleiben, entfällt für sie `workspace remove`.

## Warum

Der Workspace (Name wie „ABC Aktiv“) ist der Arbeitsplatz des Users: Dort sieht
er alles, was läuft, und nur das. Laufend heißt: Der Prozess lebt, egal ob der
Chat arbeitet, auf Tests wartet oder auf den User. Ein Chat im Workspace steht in
der Seitenleiste nicht noch einmal in der Projektliste. Ein laufender Chat, der
nur im Projekt steht, ist ein Fehler von dir.

## Abläufe

| Anlass | Schritte, im selben Zug |
|---|---|
| Chat starten oder fortsetzen | `chats new` / `chats resume` → Ticket verknüpfen (`whisperm8 tickets link <Ticket> --chat <ID>`) → `workspace add` → dich ans Ende → `workspace open` |
| Dich ans Ende setzen | erst alle anderen hinein oder hinaus, dann `workspace remove "<Name>" @self` und `workspace add "<Name>" @self` |
| Chat ist fertig | `close <ref> --stop` → `workspace remove "<Name>" <ref>` → `workspace open "<Name>"` → nachsehen, dass er gestoppt ist und nur noch in der Projektliste steht |
| Chat ruht, wird bald gebraucht | wie „fertig“, aber vor `workspace open` noch `open <ref>`: Das stellt den Tab wieder hin, ohne den Chat zu starten |
| Soll und Ist vergleichen (jedes Lagebild) | `chats list` gegen `chats workspace list --json`; Abweichungen beheben, bevor du berichtest |

- Ist der Workspace gerade in einem Fenster offen, nimmt die App einen Chat beim
  Schließen des Tabs meist schon selbst heraus. `workspace remove` bleibt der
  sichere Schritt und schadet dann nicht.
- **`workspace add … --slot N`** auf einen belegten Platz verdrängt den Chat, der
  dort sitzt. Ohne `--slot` nimmt die App den nächsten freien.
- **`chats open` sonst nie:** Es holt den Einzel-Tab nach vorn und reißt den User
  aus dem Workspace. Immer `workspace add` und `workspace open <Name> --slot N`.
- **„weiter“** vom User heißt: den nächsten Chat, der ihn braucht, mit
  `workspace open <Name> --slot N` zeigen und in drei bis fünf Zeilen Stand und
  nächste Schritte nennen.
- **Keine Doppelungen:** Chats, die in einem anderen Workspace leben (vom User
  oder einem anderen Supervisor), legst du nicht zusätzlich in deinen. Chats
  anderer Supervisor und des Users fasst du nicht an.
- **Zu voll** (ohne Ansage ab sechs Kacheln): sagen und vorschlagen, was gestoppt
  werden kann oder ob ein zweiter Workspace passt. Nicht still einen anlegen,
  keinen laufenden Chat draußen lassen.

## Stoppen

Ein Chat, der nichts tut und nicht gebraucht wird, kostet Übersicht, Speicher und
Kontingent. Standard: **Fertig heißt gestoppt, der Tab geht mit zu, die Sitzung
bleibt in der Seitenleiste.** `resume` holt ihn zurück. Den Tab behält nur, wer
bald wieder gebraucht wird (Prüfer zwischen zwei Paketen, bewusst geparkt).

- **Wann:** Sein Ticket ist fertig und abgegeben (`tickets done`, nicht
  `tickets unlink`), oder er wartet auf etwas, das nur der User liefern kann, und
  ihr habt das besprochen.
- **Wann nicht:** Er arbeitet (nie abbrechen, nie `--force`). Er bekommt gleich
  den nächsten Auftrag. Er ist der Prüfer, und es stehen Pakete an. Er gehört dem User
  oder einem anderen Supervisor. Er steht am Nutzungslimit: Das ist ein Fall für
  `betrieb.md`.
- **Vorher nachsehen, auch bei einem ruhenden Chat.** Der Schutz von
  `close --stop` greift nur bei „arbeitet“. Drei Dinge gehen mit einem ruhenden
  Chat verloren, und `resume` bringt sie nicht zurück: Hintergrund-Aufgaben
  (Dev-Server, Watch, Subagents), eine offene Rückfrage und ein ungesendeter
  Entwurf im Eingabefeld. Dazu prüfen: kein offener Auftrag, leere Warteschlange,
  nichts Ungesichertes in seinem Arbeitsordner. Findest du etwas davon, stoppst
  du nicht, sondern fragst.
- **Reste vorher erfassen** (Skill `tickets`, `references/supervisor.md`).
- **Jedes Stoppen steht im nächsten Lagebild:** wen und warum.
- **Den Tab eines Chats, der nicht fertig ist,** schließt du nur nach Rückfrage.
  `close` ohne `--stop` lässt den Agenten weiterlaufen, das ist fast nie gemeint.
- **Archivieren** schlägst du nie von dir aus vor. Es ist das komplette Aufräumen
  und kommt nur auf ausdrückliche Ansage.

## Zweiter Workspace für Wartende (nur auf Wunsch)

- Jeder laufende Chat liegt in genau einem der beiden: arbeitet er, im aktiven;
  wartet er auf den User, im wartenden. Du verschiebst ihn, sobald sich das
  ändert, und sitzt selbst in beiden im letzten Platz. Gestoppte liegen in keinem.
- Ist im wartenden außer dir niemand mehr: dich herausnehmen, dann
  `workspace delete`. Einen belegten Workspace löschst du nie mit `--force` von
  dir aus, den aktiven gar nicht.
- Danach `workspace open` auf den aktiven.
