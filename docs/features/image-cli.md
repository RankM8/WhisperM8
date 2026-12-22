# Bilder aus der Kommandozeile (`whisperm8 image`)

Stand: 22.12.2026.

## Was es ist

Ein direkter Weg zum Bildmodell `gpt-image-2` des ChatGPT-Abos. Vorher startete
jedes Bild einen vollständigen Codex-Subagent mit Skills, MCP-Servern und
Dateizugriff.

| Je Bild, Farm-Motive mit Layout-Vorlage | Dauer | Eingabe-Tokens |
|---|---|---|
| Codex-Subagent (12 Läufe) | 83 bis 90 s | 141.000 bis 201.000 |
| Schlanker Codex-Aufruf (2 Läufe), heute Ersatzweg | 60 bis 63 s | 37.000 |
| Direkt über den GPT-Proxy (6 Läufe) | 39 bis 44 s, einmal 96 s | rund 2.000 |

Gemessen am 22.12.2026. Kleine Stichprobe, die Spannen sind eine Größenordnung.
Größe und Qualität legt der Dienst selbst fest (zuletzt 1672 × 941, `medium`),
mitgeschickte Angaben übergeht er. Der Befehl bietet sie deshalb nicht an.

## Ablauf

1. `ImagePlan` liest Aufruf oder Plandatei und prüft alles vor dem ersten
   Bild: Namen, Beschreibungen, Vorlagen (lesbar, höchstens fünf je Bild).
2. `ImageProxySetup` nimmt Proxy-Programm und Umgebung vom
   `ClaudeCodeProxyManager`, also das in der App gewählte GPT-Konto.
3. `ImageProxyPool` startet eigene, kurzlebige Proxys auf freien Ports mit
   `CCP_CODEX_IMAGES_API=1`. Ein Proxy nimmt nur zwei Bilder gleichzeitig an,
   deshalb einer je zwei Bilder. Die Proxys der App laufen ohne diese Route und
   werden nie angefasst, an ihnen hängen GPT-Chats.
4. `ImageProxyCall` schickt Beschreibung und eingebettete Vorlagen an
   `/v1/images/generations` bzw. `/v1/images/edits`.
5. Vorübergehende Fehler werden einmal wiederholt. Limit, Ablehnung und
   Login-Fehler nicht.
6. In einem Chat der App kommen die Bilder über `session.preview` unter
   „Dateien“, bei mehreren zuletzt ein Blatt mit allen Bildern und Namen.

`--json` nennt in `account` den Profilnamen des verwendeten GPT-Backends, auch `main`.
Bei `via: "codex"` ist `account` immer `null`: Der separate Codex-Login belegt keinen
Profilnamen der App. Es werden keine E-Mail-Adresse oder Zugangsdaten ausgegeben.

Vorhandene Dateien überschreibt der Befehl nie, das neue Bild bekommt eine Nummer.

### Grenzen, die Absicht sind

- **Kein Proxy ohne Aufsicht:** Eine kleine Shell beendet ihn, sobald die
  Leitung zum Befehl schließt, auch nach `kill -9`.
- **Login-Schutz:** Läuft der Login in weniger als 30 Minuten ab, startet kein
  zweiter Proxy. Erneuerten zwei Prozesse denselben Login gleichzeitig, könnte
  einer ihn abmelden.
- **Ersatzweg:** Ohne nutzbaren Proxy ruft `CodexImageCall` `codex exec` mit
  leerem Ordner, Sandbox `read-only` und ohne Nutzer-Config auf. Nur mit
  ChatGPT-Anmeldung und ohne geerbte API-Schlüssel, damit nie Kosten je Bild
  entstehen. Als Erfolg zählt dort nur eine Bilddatei.
- Die Bild-Schnittstelle ist ein interner Dienst von ChatGPT und kein
  zugesagter Vertrag. Ändert er sich, meldet der Befehl den Fehler je Bild.

## Dateien

- `WhisperM8/CLI/ImageCLICommand.swift`: Hilfe, Ablauf, Ausgabe, Ablage im Chat
- `WhisperM8/CLI/ImagePlan.swift`: Aufruf, Plandatei, Prüfung
- `WhisperM8/CLI/ImageProxy.swift`: Proxys, direkter Aufruf
- `WhisperM8/CLI/ImageGenerator.swift`: Runde, Übersicht, Ersatzweg über Codex
- `WhisperM8/Resources/whisperm8-image-skill.md`: Skill `whisperm8:image`
- `Tests/WhisperM8Tests/ImageCLITests.swift`
