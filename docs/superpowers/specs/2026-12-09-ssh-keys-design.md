# SSH-Keys automatisch in den Agent laden

## Warum

Im Container gibt es nur den Agent des Hosts. Fehlen dort Keys, fragt ssh im
Container nach dem Passwort, und man muss sich vorher an `ssh-add` erinnern;
fehlt der Agent ganz (Shell ohne `SSH_AUTH_SOCK`), muss man sich auch noch
erinnern, wie man einen startet. devdock soll beides selbst erledigen.

## Ziele

- `devdock secret set --ssh-key PATH` merkt sich einen Key des Hosts, analog
  zu `--from-env`: nur ein Verweis, keine Kopie des Keys.
- Bei jedem Aufruf lädt devdock gemerkte, fehlende Keys in den Agent.
- Fehlt unter Linux ein Agent, startet devdock einen eigenen und nutzt ihn
  wieder, solange er läuft.

## Nicht-Ziele

- Keine Filterung: der Container sieht weiterhin alle Keys des Agents.
- Keine Kopie des privaten Keys im Secret-Store (wäre ein späteres
  `--copy-ssh-key`).
- Kein eigener Agent auf macOS; launchd hat immer einen, Docker Desktop reicht
  ihn durch.

## Ansätze

- **A — Verweis auf die Key-Datei (gewählt).** Nur der Pfad wird gespeichert,
  der Key bleibt einmalig auf dem Host. Wenig Code, kein neues Risiko.
- B — Key verschlüsselt in den Secret-Store kopieren, beim Start
  `secret_read | ssh-add -`. Geht ohne Datei auf dem Host, aber Key doppelt und
  Public Key müsste für den Fingerprint-Vergleich mitgespeichert werden.
  Verworfen, weil kein Bedarf.

## Design

**Merken.** `secret set --ssh-key PATH` legt `secrets/NAME.sshkey` an, Inhalt:
der absolute Pfad (`~` aufgelöst). NAME ist der Dateiname des Keys
(Entscheidung von Claude). Vorher wird geprüft: Datei existiert, `ssh-keygen
-lf` liefert einen Fingerprint (über `PATH.pub`, wenn vorhanden). `secret list`
zeigt `NAME  ssh-key (PATH)`, `secret rm NAME` entfernt den Verweis. Diese
Namen gelten nicht als Umgebungsvariablen und werden nie per `exec -e`
weitergereicht.

**Agent.** Ist `SSH_AUTH_SOCK` gesetzt und der Socket erreichbar: wie heute.
Sonst unter Linux: devdock nutzt `$XDG_RUNTIME_DIR/devdock/ssh-agent.sock`;
antwortet dort kein Agent, startet es `ssh-agent -a` auf diesem Pfad. Der
Socket wird gemountet wie heute der des Hosts. Offline-Sandbox: kein Agent.

**Laden.** An der Stelle der heutigen Prüfung (Abschnitt SSH-Agent in
`devdock`): für jeden `.sshkey`-Eintrag, dessen Fingerprint nicht in `ssh-add
-l` steht, `ssh-add PATH` (Passphrase im Host-Terminal). Ohne Terminal oder bei
fehlender Datei nur eine Meldung, der Start läuft weiter. Die bestehende
Warnung „Agent hat keine Keys" bleibt für den Fall, dass er danach noch leer
ist.

**Drumherum.** `usage()` (englisch) und README nachziehen, Tests in
`tests/secrets.sh`, `tests/help.sh` muss grün bleiben.

## Dem Builder überlassen

Genaue Meldungstexte, Funktionsnamen, ob die Namensprüfung für `.sshkey`
eine eigene Funktion bekommt.
