# Board: Felder, Wecken, Ansagen

Nachschlage-Datei zum Skill `jarvis`. Lesen, bevor du den ersten Board-Eintrag
schreibst oder wenn dich ein Weckruf überrascht oder ausbleibt.

Das Board ist der Kasten über deinem Prompt. Die Liste pflegst du, die App hält
sie. Aus deinen Einträgen zeigt sie außerdem an jedem Board-Chat im Grid eine
Notiz-Karte am Kachelkopf, solange du läufst. Der User liest sie, statt in den
Chat zu gehen: kurz und ohne Fachjargon schreiben.

## Felder

| Feld | Inhalt | Ändert sich | Gut | Zu detailliert |
|---|---|---|---|---|
| `mission` | Auftrag des Chats, ein Satz | nur mit einem neuen Auftrag | „Begrüßungs-Mails verbessern“ | |
| `work` | Ergebnis, das in 30 Minuten bis wenigen Stunden fertig wird | wenn das nächste Paket beginnt | „Baut die letzte Variante der Listen-Ansicht“ | „Macht Screenshots“, „führt Tests aus“ |
| `milestone` | nur Ergebnisse: Commit, Tests grün, Entscheidung, Blocker gelöst | wenn eins erreicht ist | „Regeln gelockert, 1.090 Tests grün“ | „Datei gelesen“ |
| `needs` | nur bei `needsYou`: die Frage an den User, in wenigen Wörtern. Im Kasten ist Platz für etwa 30 bis 50 Zeichen | entsteht, erledigt (dann leeren) | „Ticket dafür anlegen?“ | |
| `blocker` | was den Chat aufhält, ohne dass der User gefragt ist | entsteht, erledigt (dann leeren) | „Wartet auf Test-Deploy“ | |

Texte sind einzeilig und höchstens 160 Zeichen lang.

```bash
whisperm8 chats board set <ref> --light running --mission "…" --work "…"
whisperm8 chats board set <ref> --light needsYou --needs "…"
whisperm8 chats board milestone <ref> "<Ergebnis>"
whisperm8 chats board remove <ref>
```

- **Faustregel:** Würde sich der Satz in zehn Minuten wieder ändern, ist er zu
  detailliert.
- **Wann schreiben:** wenn dich die Mod ohnehin weckt **und** sich etwas wirklich
  geändert hat. Höchstens ein `set` und ein `milestone` je Chat und Weckruf, nie
  nach der Uhr. Erwartung: ein bis drei Änderungen pro Chat und Stunde.
- **Vorher lesen:** `whisperm8 chats show <ref> --recap` (Claudes eigener
  Rückblick) reicht meist. Fehlt er, den `tail`. Codex-Chats haben keinen Rückblick.
- Ein Chat mit `done` bleibt stehen, bis der User ihn zur Kenntnis genommen hat,
  dann `remove`.

## Was dich weckt

Wechselt ein Board-Chat auf „wartet auf dich“ oder beendet er seinen Turn, bekommst
du einen Prompt `[Board] „<Name>“ (<ref>): …`.

**Nicht** geweckt wirst du, wenn

- der Chat nicht auf dem Board steht oder dort geparkt ist,
- in seinem Turn gestartete Hintergrund-Befehle noch laufen (Testlauf). Erst das
  Turn-Ende ohne offenen Befehl zählt; ruht er danach 30 Minuten unverändert,
  kommt einmal „ruht, Hintergrund-Lauf läuft noch“,
- er dir nur kurz auf eine Nachricht geantwortet hat oder dir am Ende des Turns
  selbst geschrieben hat. **Antworten auf deine Fragen siehst du deshalb nur, wenn
  du nachsiehst** (`tail`) oder der Chat sie per `enqueue` schickt. Verlang das im
  Auftrag.

„Wartet auf dich“ weckt auch bei laufendem Hintergrund-Befehl. Solange du arbeitest, hält die Mod Weckrufe zurück
(„wartet auf dich“ höchstens eine Minute, anderes höchstens zehn), vorgemerkte
Meldungen kommen zuerst. **Hast du selbst eine offene Frage an den User, hält sie
alle Weckrufe zurück, bis er antwortet.** Lass deshalb keine Frage lange stehen.

Der User bedient den Kasten mit `/board an | aus | zu | auf`; `/board` klappt ein
und aus.

## Ansagen

Beim ersten Laden gilt „immer“. Eine Wahl des Users bleibt, auch „aus“.

- **Die App spricht selbst,** nie zusätzlich das Tool aufrufen. Das kurze Ergebnis
  steht zuerst, Wichtiges beginnt mit „Wichtig:“ oder „Blockiert:“.
- **Eine Entscheidung pro `AskUserQuestion`,** Optionen mit Folgen und, falls
  vorhanden, Empfehlung `(Recommended)`. Auf die Antwort warten. Nur ohne
  Frage-Werkzeug als „Frage: …“ mit den Optionen darunter.
- **Hören und Sehen gehören zusammen.** Die Frage enthält alles, was der User zum
  Entscheiden braucht; er hört sie vielleicht, ohne den Text darüber gelesen zu haben.
  Keine Frage ankündigen („gleich frage ich dich“) und keine rhetorische Frage ans Ende.
- **Hört der User nichts,** prüfe der Reihe nach: Ansagen in den Einstellungen an,
  „Ansagen stummschalten“ aus, die Glocke der
  Seitenleiste (Ton aus oder alles aus) und der Modus dieses Chats (Skill `callout`).
  Umschalten macht er selbst.
- **Wartet ein Chat auf den User,** spricht die App die Frage oder einmal „X wartet
  auf dich“, auch bei Freigaben. Diesen Hinweis nicht selbst wiederholen.
- **Reine Routine** nach einem Weckruf endet mit genau „Board abgeglichen.“ Direkte
  Antworten und echte Ergebnisse normal schreiben.

Ändern und einmal vorlesen: Skill `callout`.
