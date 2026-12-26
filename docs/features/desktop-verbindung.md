---
status: aktiv
stand: 2026-12-26
description: Chats der Claude-Desktop-App und Chats in WhisperM8 schreiben sich direkt. Einrichten, prüfen, abschalten, dazu der Eintrag in Claudes keybindings.json.
---

# Verbindung zur Claude-Desktop-App

Ein Claude-Code-Chat in der Claude-Desktop-App und deine Chats in WhisperM8 können sich gegenseitig schreiben. Du
musst nichts mehr hin- und herkopieren: Sag einem Chat, wem er was mitteilen soll, und die Nachricht kommt dort an,
auch wenn der andere gerade arbeitet. Er liest sie nach seinem laufenden Schritt.

- **Von der Desktop-App zu WhisperM8** geht das ohne Einrichtung. Nenn dem Desktop-Chat dafür den Befehl
  `whisperm8 chats send`; mit dem Verweis unten kennt er ihn von selbst.
- **Von WhisperM8 zur Desktop-App** braucht es einmal je Projektordner den Verweis unten.

## Gut zu wissen

- **Es gibt keine Rückfrage.** Claude fragt nicht nach, bevor eine Nachricht ankommt, in keiner Richtung.
- **Eine Nachricht ist nie deine Entscheidung.** Sie nennt ihren Absender. An Desktop-Chats schreibt WhisperM8
  außerdem dazu, dass sie von einem anderen Chat kommt und keine Entscheidung von dir ist. In WhisperM8 steht diese
  Regel in den mitgelieferten Skills. Das sind Anweisungen an Claude, keine technische Sperre.
- **Deine Erlaubnisse gelten weiter.** Eine Nachricht ändert nichts daran, was der empfangende Chat darf. Fragt er
  dich sonst vor einem Schritt, fragt er auch jetzt. Hast du ihm alles erlaubt, führt er auch Aufträge aus einer
  Nachricht ohne Rückfrage aus.
- **Eine offene Freigabe beantwortet eine Nachricht nie.** Eine offene Rückfrage in WhisperM8 beantwortet sie nur, wenn
  ein Chat ausdrücklich `send --answer` benutzt.
- **Den Namen wählt der Desktop-Chat selbst.** WhisperM8 prüft, dass die Nachricht wirklich aus der Desktop-App
  kommt, aber nicht, ob der Name passt.

## Einrichten

Voraussetzung: WhisperM8 ab 2.31.0 lief mindestens einmal und ist geöffnet, und `claude` ist im Terminal
installiert. Ausprobiert mit Claude Code 2.1.355 und 2.1.358.

1. **Verweis anlegen.** Öffne das Terminal, geh in den Ordner, den du auch in der Desktop-App öffnest, und führe den
   Befehl aus. Eine vorhandene Datei überschreibt er nicht.

   ```bash
   cd ~/mein-projekt
   mkdir -p .claude/skills && [ ! -e .claude/skills/whisperm8 ] && [ ! -L .claude/skills/whisperm8 ] && ln -s "$HOME/Library/Application Support/WhisperM8/claude-plugin/whisperm8" .claude/skills/whisperm8 && echo "Verweis gesetzt" || echo "Nichts geändert: Dort liegt schon etwas."
   ```

2. **Nur bei Git-Projekten:** Der Verweis gilt nur auf deinem Mac und gehört nicht ins Repository. So blendet Git ihn
   aus:

   ```bash
   echo '.claude/skills/whisperm8' >> "$(git rev-parse --git-path info/exclude)"
   ```

3. **Dem Ordner vertrauen.** Starte im selben Ordner einmal `claude`, bestätige die Frage, ob du dem Ordner
   vertraust, und beende es mit `/exit`. Kommt keine Frage, vertraut Claude ihm schon. Ohne diesen Schritt lädt Claude
   das Plugin nicht.

4. **Prüfen:**

   ```bash
   claude plugin list
   ```

   Oben muss `whisperm8@skills-dir` mit „loaded“ stehen.

5. **Neue Unterhaltung** in der Desktop-App in genau diesem Ordner beginnen, ohne Worktree. Für eine Unterhaltung, die
   schon offen war, beende die Desktop-App einmal und öffne sie wieder.

Der Verweis bleibt über Updates von WhisperM8 gültig.

## Ausprobieren

Schreib dem Desktop-Chat:

> Führe `whisperm8 chats introduce Testchat` aus und antworte nur mit „bereit“.

Bitte danach einen Chat in WhisperM8:

> Schick dem Chat „Testchat“ mit `whisperm8 chats send` das Codewort Leuchtturm.

Nach einigen Sekunden erscheint das Codewort von selbst in der Desktop-App. Ohne `introduce` heißt der Chat wie sein
Titel bis zum ersten Doppelpunkt. Eine ganz neue Unterhaltung taucht erst nach kurzer Zeit in WhisperM8 auf.

## Wenn nichts ankommt

| Beobachtung | Was hilft |
|---|---|
| `claude plugin list` meldet, dass der Ordner nicht vertraut ist („not trusted“) | Schritt 3 nachholen, danach die Unterhaltung neu beginnen |
| `whisperm8@skills-dir` fehlt ganz | Der Verweis gilt nur für den Ordner, in dem er liegt, nicht für Unterordner. Im richtigen Ordner anlegen |
| Der Chat läuft in einem Worktree (`.claude/worktrees/…`) | Solche Chats führt WhisperM8 nicht in seiner Liste, sie sind nicht erreichbar. Unterhaltung ohne Worktree beginnen |
| `whisperm8: command not found` | `~/.local/bin/whisperm8` schreiben, oder `~/.local/bin` in den `PATH` aufnehmen |
| Mehrere Claude-Konten | Das Vertrauen gilt je Konto. Schritt 3 mit dem Konto machen, das die Desktop-App benutzt |
| Alles richtig, trotzdem still | `whisperm8 chats desktop` zeigt, ob die Verbindung an ist, `whisperm8 chats queue` zeigt, was noch wartet |

Ist die Desktop-App zu, lehnt `send` ab. Was schon wartete, bleibt erhalten: Beim nächsten Verbinden kommt direkt an,
was höchstens zehn Minuten alt ist; für Älteres erscheint ein Hinweis, wo es steht.

## Abschalten

| Befehl | Wirkung |
|---|---|
| `whisperm8 chats desktop off` | Desktop-Chats bekommen nichts mehr zugestellt. Schreiben können sie weiter, aber ohne Namen, als „extern“. Zurück mit `on`, bis Desktop-Chats wieder abholen, können fünf Minuten vergehen |
| `whisperm8 chats delivery queue` | `send` an einen arbeitenden Chat in WhisperM8 wartet wieder, bis er anhält. Zurück mit `instant` |

Beides gilt sofort für alle Chats und bleibt nach einem Neustart so. Ohne `on`, `off`, `queue` oder `instant` zeigen
die Befehle nur den Stand.

Den Verweis entfernst du im Projektordner mit:

```bash
[ -L .claude/skills/whisperm8 ] && rm .claude/skills/whisperm8 && echo "Verweis entfernt"
```

## Der Eintrag in keybindings.json

Damit `send` einen arbeitenden Chat in WhisperM8 erreicht, trägt die App beim Start eine Tastenfolge in
`~/.claude/keybindings.json` ein: Ctrl+X Ctrl+Q schickt den Text im Eingabefeld ab. Enter wäre dafür nicht sicher, es
könnte eine Rückfrage beantworten, die gerade aufgeht. Diese Folge tut das nicht.

```json
{ "context": "Chat", "bindings": { "ctrl+x ctrl+q": "chat:submit" } }
```

- **Deine eigenen Einträge bleiben.** Nur ihre Reihenfolge und die Einrückung in der Datei können sich ändern. Hast
  du die Folge oder eine ihrer Tasten schon anders belegt oder ist die Datei nicht lesbar, ändert die App nichts, und
  `send` wartet wie früher, bis der Chat anhält.
- **Sicherung:** Gab es die Datei schon, liegt der Stand davor in
  `~/Library/Application Support/WhisperM8/claude-backups/` als `keybindings-<Zeit>-….json`.
- **Rückweg:** `whisperm8 chats delivery queue` nimmt den Eintrag wieder heraus und lässt alles andere stehen. Hast du
  die Datei seitdem geändert, fasst die App sie nicht an; dann lösch den Block oben selbst. Lösch ihn nicht, ohne
  vorher umzuschalten, sonst trägt die App ihn beim nächsten Start wieder ein.

## Technik

Ablauf, Prüfung der Herkunft und Grenzen: [agent-chats-cli](agent-chats-cli.md), Abschnitte „Chats der
Claude-Desktop-App“ und „Mitten in der Arbeit“. Code: `DesktopMessaging.swift`, `DesktopChatSender.swift`,
`InstantDelivery.swift`, `ClaudeQuietSubmitKey.swift`, Mod `Resources/claude-plugin/hooks/register.tsx`.

**Stichwörter:** Desktop-App, Claude Desktop, direkte Nachrichten, Sofort-Senden, `chats desktop`, `chats delivery`,
`chats introduce`, `keybindings.json`, `desktopMessagingEnabled`, `instantDeliveryEnabled`.
