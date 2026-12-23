---
name: codex-subagent
description: GPT-Subagents und Codex-Jobs starten. Nutzen bei „GPT-Subagent“, „starte GPT-Agents“, „lass GPT reviewen“, „zweite Meinung“, „frag Codex“, „delegiere an GPT/Codex“. Standard ist der native Agent-Typ `gpt`. Der CLI-Weg (`whisperm8 agent`) gilt nur bei ausdrücklichem `--cli`, detachten, in der App sichtbaren Jobs, Browser-QA mit Playwright-State oder Jobverwaltung. NICHT für Bilder (image) und nicht für große Multi-Agent-Reviews (gpt-workflow).
argument-hint: "[Aufgabe für GPT] [--cli]"
---

# GPT-Subagents: nativ (Standard) oder Codex-CLI (ausdrücklich)

Zwei Wege führen zu GPT. **Standard ist der native Agent-Typ `gpt`**: schnell, in der
Sitzung, mit allen Werkzeugen. Die CLI ist die Spezialvariante für das, was nur Codex-Jobs
können.

| Anlass | Weg |
|---|---|
| „GPT-Subagent“, zweite Meinung, Review, parallele Teilaufgabe | **nativ** (`subagent_type: "gpt"`) |
| Schritt in einem Dynamic Workflow | **nativ**: `agent(prompt, {agentType: "gpt", schema})` |
| Großes Review mit vielen GPT-Agents | Skill `gpt-workflow` |
| Bilder | Skill `image` (`whisperm8 image`), nie ein Subagent |
| User sagt „CLI“, „whisperm8 agent“, „Job“ oder gibt `--cli` an | **CLI** |
| Langläufer, der in der Seitenleiste sichtbar ist und einen App-Neustart übersteht | **CLI** |
| Browser-QA mit Playwright-State, 1Password-Abläufe | **CLI** |

`/codex-subagent <aufgabe>` heißt nativ, `/codex-subagent --cli <aufgabe>` erzwingt die CLI.

## Nativer Weg

Normales Agent-Werkzeug mit `subagent_type: "gpt"`, ein Aufruf je Teilaufgabe, parallele
Aufrufe ausdrücklich erwünscht. WhisperM8 verwaltet die Definition (`agents/gpt.md`) für
jedes Konto. Welches Modell dahintersteht, legen die GPT-Backend-Einstellungen fest,
ab Werk das neueste Codex-Modell. Die Denktiefe ist die der Sitzung.

## Grundregeln für jede GPT-Delegation

Diese Stelle ist maßgeblich. `gpt-coworker` und `gpt-workflow` verweisen mit den fetten
Namen hierher; Änderungen nur hier.

- **Model-Parameter-Whitelist:** Der Parameter `model` des Agent-Werkzeugs kennt nur
  Claude-Namen und lehnt GPT ab. GPT geht nur über den Agent-**Typ**.
- **Modell-Deklaration:** Den Typ nie weglassen und nie nur im Prompt behaupten, dass GPT
  arbeitet. Ein eigener Agent behält seinen Typ, wenn seine Definition ausdrücklich
  `model: gpt-auto` (neuestes Codex-Modell) oder eine GPT-ID aus dem Katalog setzt; vorher
  nachsehen. Eine bestimmte Katalog-ID nur auf Wunsch des Users. Niemals Haiku und nie ein
  still geerbtes Modell; im Zweifel den verwalteten Typ `gpt`.
- **Ergebnis-Meldepflicht:** Jeden GPT-Agent anweisen, sein Ergebnis immer in der letzten
  Antwort zu melden, sonst enden manche ohne Inhalt. In Workflows zusätzlich per `schema`
  und mit dem Satz „Antworte NUR über das StructuredOutput-Tool.“
- **Kein Commit durch GPT-Agents:** Native GPT-Subagents committen und pushen nie und
  führen keine git-Befehle aus, die etwas ändern. Committet wird erst nach dem Review durch
  das Orchestrierungsmodell. (Ausdrücklich beauftragte CLI-Jobs dürfen committen, nie von
  sich aus pushen.)
- **Modell-Nachweis:** Die Selbstauskunft ist wertlos, GPT-Subagents halten sich für Claude.
  Es zählen nur die `"model"`-Felder im Verlauf (`projects/<ordner>/…jsonl` im
  Konfig-Ordner des Kontos; bei Workflows die `agent-*.jsonl`).
- **Kontextfenster:** GPT-Subagents bekommen das in WhisperM8 eingestellte GPT-Fenster (272k
  oder 900k), auch aus einem Claude-Chat heraus. Verlass dich nicht darauf, dass ein
  Subagent rechtzeitig verdichtet: Wer sein Fenster füllt, endet mit „Prompt is too long“,
  und sein Ergebnis ist weg. Große Aufgaben vorher teilen, Diffs und Dateien nennen statt
  einbetten.
- **Kosten:** GPT schont Claude-Limits, ist aber nicht gratis. Ein aktiver Fast-Modus
  verbraucht deutlich mehr ChatGPT-Guthaben. Bei größeren Fan-outs dem User die Zahl der
  Agents nennen.
- **Diagnose „Agent type 'gpt' not found“:** Agent-Typen lädt Claude Code beim Start der
  Sitzung. Ist sie älter als die Definition, hilft nur eine neue Sitzung. Sonst ist das
  GPT-Backend aus (Einstellungen › GPT-Backend). Dem User melden, **nicht von selbst auf die
  CLI wechseln**.

## CLI-Weg: `whisperm8 agent`

**Vor jedem Einsatz `references/codex-cli.md` lesen**: Befehle, Optionen, Exit-Codes,
Arbeitsregeln, Fehlerbilder. Kurz: `whisperm8 agent run` startet einen Codex-Lauf, der
unabhängig weiterarbeitet und in der App als „Codex-Subagent“ in der Seitenleiste steht.
`agent send` führt denselben Job mit seinem Kontext weiter.

Je nach Aufgabe dazu:

- `references/playwright-browser-qa.md`: Browser-Prüfungen
- `references/1password-cli.md`: Anmelde-Zustände erzeugen, ohne ein Passwort zu sehen
- `references/claude-workflows.md`: CLI-Jobs als Schritte in Dynamic Workflows
