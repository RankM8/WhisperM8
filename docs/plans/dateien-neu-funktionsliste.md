# Dateien-Ansicht neu: Funktionsliste (WM8-184)

Stand vor dem Umbau, gelesen aus `ChatShelfList`, `RegieFilePreview`, `ChatFileReader`,
`ShelfDocument`, `ShelfReading` und `ChatSidePanel` (Version 2.29.0). Rechts steht der Platz in der
neuen Ansicht. Entwurf: [dateien-neu.html](../design/dateien-neu.html).

## Übersicht

- [ ] Suche im Dateinamen, mit ⌘F und Löschen → Lupe in der Leiste, ⌘F, Esc
- [ ] „Keine passenden Dateien“ mit „Suche löschen“ → gleich
- [ ] Sortieren nach Aufnahme, Name, Typ, je Chat gemerkt → „…“-Menü
- [ ] Angeheftete zuerst → Dokumente oben, Bilder am Anfang ihrer Runde, eigener Filter
- [ ] Mehrere Dateien hinzufügen → „+“, bei schmaler Spalte im „…“-Menü
- [ ] Ablage leeren nach Rückfrage, auch ausgefilterte → „…“-Menü
- [ ] Zeile mit Symbol, Name, Pin, Größe (breit), Uhrzeit oder Datum → Dokumentzeilen
- [ ] Hinweis auf gesicherte Kopie und Pfad → Tooltip, VoiceOver, Dateiinformationen
- [ ] Mit den Pfeiltasten durch die Dateien → Pfeile, Eingabe und Leertaste in der Übersicht
- [ ] Je Datei: groß lesen, anheften, Informationen, Finder, entfernen → Rechtsklick, Dokumentkopf, Großansicht, Auswahlleiste
- [ ] Dateiinformationen mit Format, Größe, Datum, Herkunft, Pfad → Rechtsklick, Dokumentkopf, Großansicht
- [ ] Miniaturen nur aus geprüften Daten, ohne Auswahlwechsel → Galerie
- [ ] Neue Datei rückt in den Blick → Übersicht springt nach oben

## Meldungen und Schutz

- [ ] Leere Ablage mit Erklärung, „Datei hinzufügen“ und ⇧⌘-Klick-Hinweis
- [ ] Hinweis, wenn einzelne Dateien nicht aufgenommen wurden
- [ ] Fehlertext je Ursache, mit Finder-Weg oder „Neu laden“
- [ ] Entfernen mit Rückfrage, danach zehn Sekunden Rückgängig
- [ ] Erneute Prüfung, wenn sich die Ablage während der Rückfrage geändert hat
- [ ] Konflikthinweis nach Rückgängig („Neuere Fassungen behalten“, „Frühere Kopie“)
- [ ] Hinweis auf eine behaltene, veränderte Kopie
- [ ] Laufendes HTML bleibt stehen, wenn sich nur die Liste ändert
- [ ] Verspätete Ladeergebnisse und fremde Chats werden verworfen

## Dokument

- [ ] Vorschau und Quelltext für Markdown, CSV, TSV → Umschalter im Dokument
- [ ] HTML startet statisch, „Interaktiv“ nur per Klick, „Quelltext“
- [ ] Tabellen mit Kürzungs- und Fehlerhinweis
- [ ] Große Dokumente nur als Quelltext, mit Hinweis
- [ ] „Aa“: drei Schriften, 13 bis 22 Punkte
- [ ] Lesestelle je Fassung, getrennt nach Vorschau und Quelltext
- [ ] Inhalt kopieren mit Rückmeldung
- [ ] Im Finder zeigen
- [ ] Lesemodus → „Groß lesen“ über das ganze Fenster, Esc zurück
- [ ] Liste ein- und ausblenden → entfällt, das Dokument hat die Spalte für sich; Zurück-Knopf und Esc
- [ ] Fußzeile mit Format, Größe, Wörtern, Lesefortschritt
- [ ] Herkunft (Original oder gesicherte Kopie) → Fußzeile und Dateiinformationen

## Bild

- [ ] Vergrößern und einpassen → Großansicht
- [ ] Geändertes Original lädt per Klick die neue Fassung → Öffnen in der Großansicht

## Reiterzeile

- [ ] Änderungen, Dateien, Tickets; Zähler, „99+“, Ziehfläche für das Fenster, VoiceOver
