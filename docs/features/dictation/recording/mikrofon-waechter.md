---
status: aktiv
updated: 2026-12-23
---

# Mikrofonwahl und Mikrofon-Wächter

Bluetooth-Kopfhörer können nicht zugleich in Stereo abspielen und aufnehmen.
Öffnet eine App ihr Mikrofon, wechseln sie ins Headset-Profil (24 kHz statt
48 kHz, dumpf und mono). Das ist während eines Diktats oder Calls richtig.
Hängen sie danach fest, holt WhisperM8 sie zurück.

## Regel

Solange ein Mikrofon benutzt wird, bleibt alles, wie es ist. Nutzt es niemand
mehr und der Bluetooth-Ausgang steht weiter im Headset-Profil, stellt WhisperM8
den **System-Eingang** auf ein Mikrofon ohne Bluetooth. macOS wechselt dann von
selbst auf Stereo zurück.

| Weg | Wann |
|---|---|
| Wächter (Einstellungen > Recording, ab Werk aus, `audioInputGuardEnabled`) | nach 5 s ununterbrochenem Hänger |
| „Repair Audio“ (Menüleiste und Einstellungen) | sofort, Ergebnis als Mitteilung |

Beide lesen direkt vor dem Umschalten alles neu und brechen ab, wenn
inzwischen ein Mikrofon läuft oder ein Diktat startet. Danach prüfen sie bis zu
8 s, ob der Ausgang wieder in Stereo ist.

## Welches Mikrofon

`AudioInputPolicy` entscheidet, gespeichert wird die UID
(`selectedAudioDeviceUID`).

| Wahl „Dictation Microphone“ | Aufnahme mit |
|---|---|
| nichts gespeichert = Automatic | eingebautes, sonst kabelgebundenes Mikrofon |
| bestimmtes Gerät | genau dieses; fehlt es, wie Automatic |
| Bluetooth-Gerät | über den System-Eingang, den WhisperM8 vor dem Diktat darauf stellt |
| Same as system (`system-default`) | aktueller System-Eingang |

Bei geschlossenem Deckel (`AppleClamshellState`) fällt das eingebaute Mikrofon
weg. iPhone-Mikrofone und virtuelle Geräte nimmt „Automatic“ nie. Gibt es kein
Mikrofon ohne Bluetooth, ändert der Wächter nichts. Bis Dezember 2026 hieß
„nichts gespeichert“: dem System folgen.

„System Microphone“ in der Menüleiste stellt den Eingang für alle Apps um.

## Erkennung

- **Headset-Profil:** Bluetooth-Ausgang unter 32 kHz. Das AirPods-Mikrofon ist
  ein eigenes Gerät und steht immer auf 24 kHz, es taugt nicht als Zeichen.
- **Mikrofon in Benutzung:** `kAudioProcessPropertyIsRunningInput` eines
  beliebigen Prozesses oder `DeviceIsRunningSomewhere` am Bluetooth-Eingang.
- **Kein Polling:** Listener auf Standard-Ein-/Ausgang, Geräteliste, Rate des
  Ausgangs und die Prozesse, die gerade ein Mikrofon nutzen. So löst das Ende
  eines Calls die Prüfung aus.
- CoreAudio läuft auf einer eigenen Queue: Während des Profilwechsels kann
  coreaudiod Anfragen hinhalten.

## Anlass

Am 23.12.2026 schaltete WhatsApp die AirPods Max 0,2 s nach dem Verbinden ins
Headset-Profil, ohne dass ein Mikrofon lief (Systemlog:
`kBluetoothAudioDevicePropertyFormat request 0 ->1`). Auch nach dem Ende der
Wiedergabe blieben sie dort, bis der System-Eingang wechselte. Ein festes
Diktat-Mikrofon allein hilft gegen solche Fälle nicht.

Gemessen am selben Tag mit dieser Umsetzung an hängenden AirPods Max: kein
Prozess mit laufender Eingabe, nach dem Umstellen in rund 0,5 s von 24 auf
48 kHz, 8 s später unverändert. Auslöser war laut Systemlog erneut WhatsApp.

## Offen (Handtest)

- Meldet macOS bei einem stummgeschalteten Call das Mikrofon weiter als benutzt?
  Falls nicht, könnte der Wächter mitten im Call umschalten. Deshalb ab Werk aus.
- AirPods Max und Pro 3: Rate vor, während und nach einem Diktat.

## Schlüsseldateien

- `WhisperM8/Services/Shared/AudioInputPolicy.swift`: Regeln, rein und getestet.
- `WhisperM8/Services/Shared/AudioInputGuard.swift`: Wächter und Reparatur.
- `WhisperM8/Services/Shared/CoreAudioRouteController.swift`: Systemzugriffe, Listener, Deckel.
- `WhisperM8/Views/MicrophonePickers.swift`: Abschnitt in der Menüleiste.
- `Tests/WhisperM8Tests/AudioInputGuardTests.swift`

## Keywords

AirPods, Bluetooth, Headset-Modus, HFP, A2DP, mono, dumpf, 24 kHz, Mikrofon,
Diktat-Mikrofon, System-Mikrofon, Audio reparieren, Wächter, Deckel
