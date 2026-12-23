# Dateien-Ansicht neu: Funktionsliste (WM8-184)

Abgehakt am Ende des Umbaus gegen den neuen Code. Stand vor dem Umbau, gelesen aus `ChatShelfList`, `RegieFilePreview`, `ChatFileReader`,
`ShelfDocument`, `ShelfReading` und `ChatSidePanel` (Version 2.29.0). Rechts steht der Platz in der
neuen Ansicht. Entwurf: [dateien-neu.html](../design/dateien-neu.html).

## Übersicht

- [x] Suche im Dateinamen, mit ⌘F und Löschen → Lupe in der Leiste, ⌘F, Esc
- [x] „Keine passenden Dateien“ mit „Suche löschen“ → gleich
- [x] Sortieren nach Aufnahme, Name, Typ, je Chat gemerkt → „…“-Menü
- [x] Angeheftete zuerst → Dokumente oben, Bilder am Anfang ihrer Runde, eigener Filter
- [x] Mehrere Dateien hinzufügen → „+“, bei schmaler Spalte im „…“-Menü
- [x] Ablage leeren nach Rückfrage, auch ausgefilterte → „…“-Menü
- [x] Zeile mit Symbol, Name, Pin, Größe (breit), Uhrzeit oder Datum → Dokumentzeilen
- [x] Hinweis auf gesicherte Kopie und Pfad → Tooltip, VoiceOver, Dateiinformationen
- [x] Mit den Pfeiltasten durch die Dateien → Pfeile, Eingabe und Leertaste in der Übersicht
- [x] Je Datei: groß lesen, anheften, Informationen, Finder, entfernen → Rechtsklick, Dokumentkopf, Großansicht, Auswahlleiste
- [x] Dateiinformationen mit Format, Größe, Datum, Herkunft, Pfad → Rechtsklick, Dokumentkopf, Großansicht
- [x] Miniaturen nur aus geprüften Daten, ohne Auswahlwechsel → Galerie
- [x] Neue Datei rückt in den Blick → Übersicht springt nach oben

## Meldungen und Schutz

- [x] Leere Ablage mit Erklärung, „Datei hinzufügen“ und ⇧⌘-Klick-Hinweis
- [x] Hinweis, wenn einzelne Dateien nicht aufgenommen wurden
- [x] Fehlertext je Ursache, mit Finder-Weg oder „Neu laden“
- [x] Entfernen mit Rückfrage, danach zehn Sekunden Rückgängig
- [x] Erneute Prüfung, wenn sich die Ablage während der Rückfrage geändert hat
- [x] Konflikthinweis nach Rückgängig („Neuere Fassungen behalten“, „Frühere Kopie“)
- [x] Hinweis auf eine behaltene, veränderte Kopie
- [x] Laufendes HTML bleibt stehen, wenn sich nur die Liste ändert
- [x] Verspätete Ladeergebnisse und fremde Chats werden verworfen

„Rückgängig“ holt ein entferntes Dokument in die Übersicht zurück, öffnet es aber nicht mehr von
selbst.

## Dokument

- [x] Vorschau und Quelltext für Markdown, CSV, TSV → Umschalter im Dokument
- [x] HTML startet statisch, „Interaktiv“ nur per Klick, „Quelltext“
- [x] Tabellen mit Kürzungs- und Fehlerhinweis
- [x] Große Dokumente nur als Quelltext, mit Hinweis
- [x] „Aa“: drei Schriften, 13 bis 22 Punkte
- [x] Lesestelle je Fassung, getrennt nach Vorschau und Quelltext
- [x] Inhalt kopieren mit Rückmeldung
- [x] Im Finder zeigen
- [x] Lesemodus → „Groß lesen“ über das ganze Fenster, Esc zurück
- [x] Liste ein- und ausblenden → entfällt, das Dokument hat die Spalte für sich; Zurück-Knopf und Esc
- [x] Fußzeile mit Format, Größe, Wörtern, Lesefortschritt
- [x] Herkunft (Original oder gesicherte Kopie) → Fußzeile und Dateiinformationen

## Bild

- [x] Vergrößern und einpassen → Großansicht
- [x] Geändertes Original lädt per Klick die neue Fassung → Öffnen in der Großansicht

## Reiterzeile

- [x] Änderungen, Dateien, Tickets; Zähler, „99+“, Ziehfläche für das Fenster, VoiceOver
