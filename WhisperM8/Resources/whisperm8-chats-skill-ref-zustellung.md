# Zustellung: vorgemerkt, liegengeblieben, Stau

Nachschlage-Datei zum Skill `whisperm8-chats`. Lesen, wenn `send`, `enqueue`,
`submit` oder `resume` etwas anderes meldet als „delivered“, wenn ein Auftrag nicht
ankommt oder der User einen Auftrag zurückzieht.

## Was `send` meldet

| Meldung | Bedeutung | Was tun |
|---|---|---|
| `delivered` | eingefügt und abgeschickt | fertig. Ob der Chat arbeitet, sagt erst `--wait-started` |
| „eingereiht“ (Exit 0, `receipt: queued`) | Der Chat arbeitet und hat den Text angenommen, liest ihn aber erst nach dem laufenden Schritt | **nichts nachschicken**. `tail` zeigt solche Nachrichten nicht |
| „vorgemerkt als Nr. N“ (Exit 0) | Der Chat startet, arbeitet mit belegtem Eingabefeld, hat eine Rückfrage, eine Freigabe oder einen Entwurf offen oder steht am Limit. Der Auftrag kommt, sobald er kann | **nichts nachschicken**, auch kein `enqueue`: Er käme doppelt |
| Der Text steht im Eingabefeld, Enter fehlt (Exit 4) | eingefügt, aber nicht abgeschickt | nie neu senden, nie vormerken. `submit <ref>` |
| `--wait-started` meldet „nicht angekommen“ (Exit 4 oder 124) | Der Text ist meist schon zugestellt, nur der Start fehlt (Limit, Rückfrage, Wartezeit um) | **nicht neu senden**. Erst `queue <ref>` und `tail <ref>` |
| Andere Absage mit Exit 4 | nur bei `--no-queue`, `--if-status`, `--answer`, `--no-submit`, bei gestopptem Chat (`resume` nehmen) oder an dich selbst | Grund nennen, Optionen zeigen |
| Exit 5, Exit 6 oder „Zustand unklar“ | Die App hat es vielleicht schon ausgeführt | nicht wiederholen. Erst `chats queue <ref>` und `tail <ref>`; bei einem arbeitenden Chat sagt nur ein Blick in den Tab, ob der Text ankam |

- **Direkt oder warten:** `send` erreicht einen arbeitenden Claude-Chat nach seinem laufenden
  Schritt, `enqueue` wartet, bis er anhält. Macht das Probleme: `whisperm8 chats delivery
  queue` stellt für alle Chats auf Warten um, `delivery` zeigt den Stand.
- **Nie `send … || enqueue …`** und nie eine Schleife um einen Sendebefehl.
- **`enqueue` und `resume` mit Auftrag brauchen dieselbe Bestätigung wie `send`** (Regel 1
  im Skill). Muss ein Text nach einer Absage anders lauten, lass die neue Fassung wieder
  bestätigen.
- `send <ref> --wait-started -- "…"` wartet (ab Werk 20 Sekunden, sonst `=N`), bis der
  Chat arbeitet, und nennt sonst den Grund. Besser als `send` und danach `wait`: `wait`
  meldet einen Chat nicht, der schon ruht, und hängt dann bis zum Timeout.
- Eine vorgemerkte Meldung kommt höchstens einmal, in der Reihenfolge des Eingangs.
  Bleibt sie im Feld stehen, bekommst du als Absender eine Nachricht mit dem Hinweis
  auf `submit`.
- Zurücknehmen: `dequeue <ref> <Kurz-ID>`. Nimm die Kurz-ID aus `queue <ref>`, nicht die
  Nummer: Die verschiebt sich, sobald vorn zugestellt wird. Einen Eintrag mit unklarem
  Ausgang erst im Chat prüfen, dann per ID entfernen.

## Liegengebliebener Text: `submit`

`submit <ref>` drückt nur Enter in einem ruhenden Claude-Chat, ohne neuen Text und nie
in eine offene Freigabe. Hat eine Freigabe das Enter deines Auftrags zurückgehalten,
schickt `submit` ihn nach der Freigabe ab, solange niemand im Feld weitergeschrieben
hat. Lehnt `submit` ab, weil sich das Feld geändert hat, kannst du den Inhalt nicht
prüfen:

- **Direkt gesendeter Auftrag:** dem User melden, er schickt ihn mit Enter ab.
- **Vorgemerkter Auftrag** (steht noch in `queue <ref>`): Enter durch den User genügt,
  die Warteschlange verbucht ihn. Oder `interrupt <ref> --clear-input --force`, dann
  geht er von selbst neu raus; `--force` nur nach Rückfrage.

## Zurückgezogener Auftrag

Nach einem Abbruch (ESC, Ctrl+C) legt Claude den alten Prompt zurück ins Eingabefeld.
**Ein Enter darauf führt ihn erneut aus**, davor schützt nichts. Biete deshalb
`interrupt <ref> --clear-input` an: Es leert das Feld danach. Das löscht auch einen
Entwurf des Users und braucht seine Bestätigung. Ein `send` direkt danach ist
unbedenklich. Bei Antigravity gibt es `--clear-input` nicht.

## Stau erkennen, nicht erzwingen

Fließt eine Warteschlange nicht ab, zuerst `show <ref> --json` und
`tail <ref> --turns 1`. `queue.blockReason` nennt oft den Grund. Zeigt der Chat
`working`, obwohl kein neuer Turn begonnen hat und der Verlauf nicht wächst, ist der
Status unglaubwürdig, und der Auftrag wird nicht zugestellt.

- Melde den Stau klar („Chat X meldet seit N min working, der Verlauf steht, zwei
  Aufträge warten“) und nenne dem User die Optionen. **Nie eigenmächtig `interrupt`,
  `--force` oder `close --stop`**, das bricht womöglich echte Arbeit ab.
- Bei manchen Chats löst die App einen Stau nach einem Abbruch selbst (nach Sekunden,
  spätestens nach etwa drei Minuten Stille). Hält er länger, ist es ein langer
  Werkzeug-Lauf oder ein neuer Befund.
- Ein Chat, der nur auf Subagents oder Hintergrund-Aufgaben wartet, gilt als `working`.

## Antigravity

Aufträge gehen nur hinein, wenn agy sicher ruht, sonst werden sie vorgemerkt. Eine
offene Freigabe oder einen offenen Plan entscheidet der User im Tab. Exit 6 mit
`unconfirmed` heißt: eingefügt, aber nicht bestätigt. Nicht wiederholen, erst im Chat
nachsehen.
