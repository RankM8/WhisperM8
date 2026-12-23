---
name: tickets
description: Tickets aus Linear und die Chats, die daran arbeiten, über die WhisperM8-CLI (`whisperm8 tickets …`). Nutzen bei "an welchem Ticket arbeite ich", "häng dich ans Ticket", "Ticket auf Merge-bereit", "Ticket ist fertig", "Stand am Ticket eintragen", "welche Tickets haben keinen Agent", "wer arbeitet woran", "Ticket-Board", "was ist mir zugewiesen", "leg ein Ticket an", "Ticket zuweisen", sobald eine Ticket-Nummer wie ABC-12 fällt oder ein Chat eine Arbeit beginnt oder abschließt, die zu einem Ticket gehört. NICHT für Zyklen, Projekte, Dokumente oder Releases in Linear (dafür der Linear-MCP) und nicht für Jira.
argument-hint: "[ABC-12 | board | mine | list]"
---

# Tickets (`whisperm8:tickets`)

`whisperm8 tickets` verbindet die Tickets in Linear mit den Chats in WhisperM8. Ein Chat
hängt sich an sein Ticket; danach sieht der User am Board, wer woran sitzt und welche
Tickets niemanden haben. Hilfe: `whisperm8 tickets --help`. Jeder Befehl kennt `--json`.

- **Du bist der Supervisor** (Skill `jarvis`)? Lies zusätzlich `references/supervisor.md`.
- **Zugang fehlt, Ordner ohne Team, `doctor`:** `references/einrichtung.md`.

## Für jeden Chat, der an einem Ticket arbeitet

| Wann | Befehl |
|---|---|
| Arbeit beginnt | `whisperm8 tickets mine`, dann `whisperm8 tickets link ABC-12`, falls es nicht dasteht |
| Zwischenstand, der zählt | `whisperm8 tickets comment ABC-12 "Branch steht, Review läuft."` |
| Etwas wartet auf den User | `whisperm8 tickets assign ABC-12 me` und das Label des Projekts dafür: `whisperm8 tickets label ABC-12 --add <Label>` |
| Ein Punkt unter „Fertig, wenn“ ist erledigt | `whisperm8 tickets check ABC-12 2` (Nummer oder ein Stück Text; ohne Angabe zeigt der Befehl die Kästchen) |
| Der User hat entschieden | `whisperm8 tickets decide ABC-12 --question "…" --option "A" --option "B" --chosen "A" --by "<Name>"` |
| Gebaut und geprüft, Branch wartet auf den Merge | `whisperm8 tickets done ABC-12 --built "was gebaut wurde" --commit abc1234 --not "was nicht dazugehört" --test "Schritt für den Handtest" --status "Merge-bereit"` |
| Falsch verknüpft | `whisperm8 tickets unlink ABC-12` |

- `link` setzt ein Ticket, das noch nicht in Arbeit ist, auf den ersten „in Arbeit“-Status
  des Teams. `--no-status` lässt ihn stehen. Meist hat dich der Supervisor schon angehängt;
  doppelt schadet nicht.
- **Zwischenstände sind Kommentare.** Die Stand-Zeile oben im Ticket (`note`) führt der
  Supervisor.
- **Abgeben heißt zusammenfassen.** `--built` sind ein, zwei Sätze, die jemand ohne den
  Chat-Verlauf versteht. `--test` gibt es je Schritt einmal, die Schritte stehen dann als
  Kästchen am Ticket. Arbeit ohne Bau (Analyse, Entscheidung): `--no-summary`. Bricht
  `done` ab, nachdem der Kommentar schon steht, wiederhol es mit `--no-summary`, sonst
  steht der Abschluss doppelt.
- **`--image`** lädt ein Bild hoch, das jeder im Workspace sieht: keine Bildschirmfotos mit
  Schlüsseln, Kundendaten oder fremden Chats.
- **`decide` hält nur fest, was der User wirklich entschieden hat,** mit seinen
  Möglichkeiten und in seinen Worten. Eine Empfehlung ist keine Entscheidung. `--by` ist
  aus einem Chat Pflicht: der Name dessen, der entschieden hat; war es deine eigene
  technische Wahl, dein Rufname, nicht der des Users.
- **Kästchen** hakst du erst ab, wenn der Punkt erledigt und geprüft ist. Die
  Handtest-Kästchen im Abschluss-Kommentar hakt ab, wer testet.
- **`whisperm8 tickets open ABC-12` nur, wenn der User ausdrücklich darum bittet,** ein
  Ticket gezeigt zu bekommen, nie von dir aus vor einer Frage: Der Befehl holt die App nach
  vorn und schaltet das aktive Fenster aufs Board. Deine Frage ist dann aus dem Blick, und
  Diktate gehen an den Board-Chat. „Vorgemerkt“ heißt, das Board lädt noch.
- Gibt es kein Ticket zu deiner Arbeit: dem Supervisor melden. Chats legen keine an.

## Wer welchen Status setzt

| Ereignis | Wer | Status |
|---|---|---|
| Chat beginnt | über `link` | in Arbeit (automatisch) |
| Fertig, Branch steht | der Chat, über `done --built … --status` | Merge-bereit |
| Branch ist gemergt | der Supervisor | Done, oder der Zwischenstatus des Projekts für „noch nicht ausgeliefert“ |
| Arbeit ohne Merge erledigt | der Supervisor | Done |
| Ticket überholt | der Supervisor, nach Ja des Users | Canceled |

„Fertig gebaut“ ist nicht „erledigt“. Ein Chat setzt nie selbst auf „erledigt“ oder
„verworfen“. Bei „erledigt“ erinnert die Kommandozeile mit einer Absage, bei „verworfen“ nicht;
eine Sperre ist beides nicht.
`--force` nur, wenn der User es ausdrücklich von diesem Chat verlangt.

Die Namen hier („Merge-bereit“, „Done“, `ABC-12`) sind Beispiele. Team, Status und Labels
nennt die Doku des Projekts; `whisperm8 tickets show <Ticket> --json` zeigt unter
`statuses` die echten.

## Was in ein Ticket gehört

```
**Stand 14.11.2026:** ein Satz zum Stand.

## Ziel
Wer will was und warum. Nicht, wie es gebaut wird.

## Fertig, wenn
- [ ] ein prüfbarer Punkt je Kästchen, mit „ja“ oder „nein“ zu beantworten

## Hinweise
Branch, Plan-Datei, Abhängigkeiten.
```

- **Für den User geschrieben,** in Alltagssprache. Dateinamen, Funktionsnamen und
  Messdetails kommen in einen eingeklappten Abschnitt am Ende.
- **Alles dort ist für alle im Workspace lesbar,** auch der Titel deines Chats, denn die
  Verknüpfung zeigt ihn. Keine Schlüssel, Tokens oder Passwörter, keine Kundeninhalte, keine
  rohen Logs oder Verläufe. Bei `@datei` vorher wissen, was darin steht.
- **Keine Hinweise auf KI-Beteiligung,** kein Chat-Name und kein „laut Chat X“ in
  Beschreibung, Stand-Zeile und Kommentaren. Was die Kommandozeile selbst anhängt („Chat: …“,
  „Festgehalten von“), bleibt; Board und Ansichten lesen es. Diese Anhänge nicht von Hand
  ändern oder über den MCP anlegen.
- Text direkt, `-` für stdin oder `@datei`, höchstens 64 KB, Markdown. Beginnt er selbst mit
  `-` oder `@`, gehört er hinter `--`:
  `whisperm8 tickets comment ABC-12 -- "@alle bitte prüfen"`.

## Grenzen und Fehler

- **Team:** folgt aus dem Projekt des aktuellen Ordners, sonst `--team ABC`. Steht deine
  Shell in einem Ordner ohne Team (`/tmp`, Scratchpad), nenn das Team deines Projekts; rate
  keines.
- **Mehrere Workspaces** (mehrere Firmen): Du schreibst nur in den deines Projekts, lesen
  geht überall. Sonst kommt Exit 4. `--other-workspace` nur, wenn der User das Schreiben nach
  drüben ausdrücklich verlangt. Gehört die Arbeit ins andere Projekt: dem Supervisor melden.
  Dieselbe Regel gilt, wo kein Werkzeug sie prüft (MCP, Browser).
- **Ohne laufende App** gehen alle Befehle außer `open`; das Board zeigt dann „Zustand
  unbekannt“.
- **Exit-Codes:** `0` ok, `1` Aufruf falsch, `3` nicht gefunden, `4` mehrdeutig oder
  abgelehnt, `5` Linear nicht eingerichtet, nicht erreichbar oder lehnt ab (bei `open` auch:
  App nicht erreichbar), `6` nur bei `open`: Ausgang unklar, nicht wiederholen.
- Zyklen, Vorhaben, Dokumente, Meilensteine und Releases: der Linear-MCP. Bei mehreren
  Workspaces vor dem Schreiben prüfen, welcher Server zum Projekt gehört.
