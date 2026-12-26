---
status: aktiv
stand: 2026-07-09
---

# Feature-Dokumentation

Die Doku ist in **fünf Bereiche** organisiert — die vier Produkt-Säulen der App plus die App-Hülle. Jeder Unterordner ist ein abgeschlossenes Teilsystem mit `README.md` (fachlich: was, wie, warum) und `ARCHITECTURE.md` (Komponenten, Datenflüsse, Invarianten) plus Keywords-Sektion zum Wiederfinden.

## Säulen

| Säule | Inhalt | Unterordner |
|---|---|---|
| [`dictation/`](dictation/) | Diktieren: Hotkey → Aufnahme → STT → AI-Nachbearbeitung → Einfügen | `recording/`, `transcription/`, `ai-output/`, `visual-context/` |
| [`agent-chats/`](agent-chats/) | Das Agent-Chats-Fenster: Sessions verwalten, beobachten, spawnen | `ui/`, `sessions/`, `sub-agents/`, `background-agents/`, `codex-exec/`, [`gpt-konten.md`](agent-chats/gpt-konten.md) |
| [`cli/`](cli/) | Das `whisperm8`-Binary: transcribe / agent / agent-supervise | — |
| [`settings/`](settings/) | Einstellungen: 10-Seiten-Struktur, Settings-Kit, Routing | — |
| [`app-shell/`](app-shell/) | App-Hülle: Profile (Dock/MenuBar), Onboarding, Menüleiste, Updates, Fenster-Routing | — |

## Einzeldokumente

Features, die quer zu den Säulen liegen und (noch) keinen eigenen Unterordner haben:

| Dokument | Inhalt |
|---|---|
| [`agent-chats-cli.md`](agent-chats-cli.md) | `whisperm8 chats` — Agent-Sessions aus einem Chat heraus sehen und steuern |
| [`desktop-verbindung.md`](desktop-verbindung.md) | Direkte Nachrichten zwischen der Claude-Desktop-App und WhisperM8: einrichten, prüfen, abschalten, Eintrag in `keybindings.json` |
| [`voice-gate.md`](voice-gate.md) | Codewort-Steuerung der Codex-Sprachsitzung („Codex Voice Agent") |
| [`notch.md`](notch.md) | Statusanzeige an der Notch und an der Kamera-Insel (Dynamic Island): Zähler, „braucht dich", Liste mit Sprung in den Chat |
| [`image-cli.md`](image-cli.md) | `whisperm8 image`: Bilder und Bildrunden direkt über das ChatGPT-Abo, Ablage unter „Dateien“ |
| [`clipboard-history.md`](clipboard-history.md) | Zwischenablage-Verlauf (Maccy-Ersatz) mit Hotkey-Fenster, Datenschutz-Regeln, `whisperm8 clipboard` und Plugin-Tool |
| [`statistics.md`](statistics.md) | Statistik-Seite: aktive Zeit, Agenten-Zeit, Token je Modell, API-Gegenwert in Euro, Limits, Chats, Diktate, Git |
| [`keyboard-cleaning.md`](keyboard-cleaning.md) | Tastatur zum Reinigen per Mausklick sperren: Event-Tap, Entsperr-Panel, Auto-Entsperren |
| [`ui-testing.md`](ui-testing.md) | UI-Tests ohne Computer Use: UI-Snapshots (`make snapshots`), Debug-Steuerkanal |

## Konventionen

- **Fachlich vor codezeilengetrieben:** Schlüsseldateien werden als *Pfad + Rolle* genannt, ohne Zeilennummern.
- **Keywords-Sektion** in jeder README: deutsche Begriffe + Code-Bezeichner, damit Suche (`/DOC:search`, grep) trifft.
- **Ist-Zustand only:** Offene Vorhaben liegen in [`../plans/`](../plans/), Historisches in [`../archive/`](../archive/).
- Querschnitts-Infrastruktur (LoginShellEnvironment, Permissions, Keychain, Signposts) dokumentiert die Top-Level-[`../ARCHITECTURE.md`](../ARCHITECTURE.md).
