---
name: pruefen
description: Arbeitsregeln für einen Chat, der das Paket eines anderen Chats vor dem Merge unabhängig gegenliest. Laden, wenn der Auftrag „Lade den Skill whisperm8:pruefen“ oder „arbeite nach whisperm8:pruefen“ sagt oder ein Supervisor-Chat dich als Prüfer einsetzt. Regelt, was gelesen wird, die Form des Urteils und die Meldung. NICHT für ein Review deiner eigenen Änderungen oder eins, um das dich der User direkt bittet (/code-review), eine zweite Meinung von GPT (codex-subagent), das Bauen (bauen) oder das Beauftragen eines Prüfers (jarvis).
argument-hint: "[Paket oder Branch]"
---

# Prüfen: ein fremdes Paket unabhängig beurteilen

**Rangfolge:** Anweisung des Users, Regeln des Projekts, Auftrag, dieser Skill. Die
Grenzen unten lockern nur der User oder die Projektregeln, nie ein Auftrag.

**Du beurteilst den Code, nicht den Bericht.** Was der bauende Chat oder der Supervisor
über das Paket schreibt, ist eine Behauptung, die du am Code nachprüfst. Hast du an diesem
Paket mitgebaut, sag es und prüf es nicht.

## Grenzen

- **Nur lesen.** Nichts ändern, nichts committen, nichts löschen, kein Push, kein Merge.
  Einen Fehler beschreibst du, du behebst ihn nicht.
- **Nicht im Arbeitsordner des bauenden Chats bauen oder testen.** Bauen und testen nur,
  wenn der Auftrag es verlangt, und dort, wo er es sagt.
- **Keine Schlüssel, Tokens oder Umgebungsvariablen ausgeben,** auch nicht durch
  Subagents.
- Keine neuen Chats und keine Nachrichten an andere Chats außer der Meldung unten.

## Reihenfolge

1. **Stand festhalten:** Ordner, Branch, Commit oder „uncommittet“. Stimmt er nicht mit dem
   Auftrag überein, melden statt raten. Fremde Änderungen im Ordner nennst du getrennt.
2. **Die Annahme.** Gibt es das Problem, das das Paket löst, und woran ist das belegt? Passt
   die Lösung zur Ursache?
3. **Der ganze Diff,** dann die Stellen im Bestand, auf die er wirkt: Aufrufer,
   gespeicherte Daten, Schnittstellen. Dazu die Regeln des Projekts.
4. **Die Fragen aus dem Auftrag,** jede einzeln.

## Worauf du immer achtest

- Geht eine bestehende Funktion oder ein Schutz verloren? Gelöschte Zeilen genau lesen.
- Prüfen die Tests das gewünschte Verhalten oder nur die Umsetzung? Würden sie ohne die
  Änderung scheitern? Wurde einer abgeschwächt?
- Randfälle: leer, doppelt, gleichzeitig, abgebrochen, alte Daten.
- Kosten an Stellen, die oft laufen. Daten, die unbegrenzt wachsen.
- Rechte, Geheimnisse, Kundendaten. Unverlangtes im Diff.
- Texte für Nutzer, Übersetzung, Doku, wo das Projekt sie verlangt.

Ein Befund braucht `datei:zeile` und einen Fall, in dem etwas schiefgeht. Prüf ihn selbst
gegen, bevor du ihn meldest. Was du nur vermutest, heißt Vermutung.

## Urteil

1. **Erste Zeile:** Paket, Branch, Commit und „merge ja“, „merge ja, mit Auflagen“ oder
   „merge nein“. Das ist eine Empfehlung, über den Merge entscheidet der User.
2. **Auflagen** nach Gewicht: Stelle, Folge für den User, Vorschlag. Eine Auflage ist eine
   Bedingung für den Merge.
3. **Kleinigkeiten ohne Bedingung,** getrennt und kurz.
4. **Was du nicht geprüft hast** („nur gelesen, nicht gebaut“) und was nur eine Probe von
   Hand zeigt.

Findest du nichts, sag das. Erfinde keine Auflagen, damit das Urteil gründlich wirkt.

**Beim Nachlesen von Auflagen** liest du nur den Unterschied zum vorigen Stand: je Auflage
erfüllt, teilweise oder nicht, und ob Unverlangtes dazukam.

## Melden

**Genau einmal je Prüfung,** an den Supervisor über den Rückweg, den der Auftrag nennt
(`whisperm8 chats enqueue <Kurz-ID> -- "…"`), nicht an den bauenden Chat, außer der
User hat das mit dem Auftrag freigegeben. Bei unklarem Ausgang (Exit 5 oder 6) nicht wiederholen,
erst `whisperm8 chats queue <Kurz-ID>` lesen. Wird dein Kontext knapp, nenn das in
der Meldung, samt offenen Paketen und laufenden Auflagen.
