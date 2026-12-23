# Tickets einrichten und prüfen

Nachschlage-Datei zum Skill `tickets`. Lesen, wenn der Zugang fehlt, ein Ordner keinem
Team zugeordnet ist, `doctor` etwas meldet oder die Regel eines Boards geändert werden
soll. Einrichten macht der User oder der Supervisor mit ihm.

- **Zugang:** `pbpaste | whisperm8 tickets setup --key-stdin`, je Workspace ein Key; der
  Workspace ergibt sich daraus. Den Key nie ausgeben, nie in eine Datei, nie in den Chat.
- **Zuordnung:** `whisperm8 tickets setup --team ABC --project <Ordner>`. Mit
  `--areas <Datei>` nennst du die Doku-Datei mit der Tabelle Bereich, Ordner, Projekt,
  gegen die `doctor` prüft.
- **Prüfen:** `whisperm8 tickets doctor` prüft Zugang, Zuordnung und App und nennt als
  Hinweise („ACHTE“), was Ordnung braucht: Tickets ohne Projekt, eingeplant ohne „Fertig,
  wenn“, in Arbeit ohne Chat, seit Wochen unberührt, Abweichungen zwischen Doku-Tabelle
  und Ticket-Werkzeug, unbekannte Statusnamen in der Regel des Teams.
- **Team verschwunden** (gelöscht, umbenannt, kein Zugriff):
  `whisperm8 tickets setup --remove-team ABC`. Hängt noch ein Ordner daran, bricht der
  Befehl ab und nennt die Folgen. `--with-projects` und das Umhängen in einen anderen
  Workspace (`--reassign`) entscheidet der User, nicht du.
- **Regel des Teams für das Board** (was ein Status bedeutet, wann ein Ticket auf den User
  wartet):

  ```
  whisperm8 tickets setup --team ABC --status "Merge-bereit=wartet" \
      --status "Wartet aufs Ausliefern=fertig" --waiting-labels Entscheidung,Handtest
  ```

  Bedeutungen: `wartet`, `arbeit`, `fertig`. `NAME=` nimmt eine weg, `--show-rule` zeigt
  die Regel, `--clear-rule` löscht sie. Was ein Status bedeutet, entscheidet der User;
  nicht raten.
