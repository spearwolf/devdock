#!/usr/bin/env bash
# Prüft devdock secret (set, list, rm, import) mit dem Backend file und, wenn
# es hier läuft, systemd-creds, dazu, welche Secrets beim Betreten des
# Containers per exec -e ankommen. Braucht kein Docker: ein Stub im PATH
# schreibt mit, was devdock an docker übergibt.
set -euo pipefail

devdock=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")/../devdock")
tmp=$(mktemp -d)
trap 'kill "${sock_pid:-}" 2>/dev/null || true; pkill -f "ssh-agent.* -a $tmp/" || true; rm -rf "$tmp"' EXIT
export DEVDOCK_CONFIG=$tmp/config
mkdir -p "$DEVDOCK_CONFIG" "$tmp/ws" "$tmp/bin"
secrets=$DEVDOCK_CONFIG/secrets
fails=0

pass() { echo "ok    $1"; }
fail() { echo "FAIL  $1"; fails=$((fails + 1)); }
expect() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

# Ein Socket muss es geben (devdock prüft ihn), der Stub antwortet statt des Daemons
python3 -c 'import socket,sys,time; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); time.sleep(600)' \
  "$tmp/docker.sock" &
sock_pid=$!
for _ in $(seq 50); do [[ -S $tmp/docker.sock ]] && break; sleep 0.1; done
export DOCKER_HOST=unix://$tmp/docker.sock

# Der Stub protokolliert jedes exec samt den Werten der per -e gereichten Variablen
cat >"$tmp/bin/docker" <<'STUB'
#!/usr/bin/env bash
if [[ " $* " == *" exec "* && " $* " != *" infocmp "* ]]; then
  echo EXEC >>"$DOCKER_STUB_LOG"
  args=("$@")
  for ((i = 0; i < ${#args[@]}; i++)); do
    if [[ ${args[i]} == -e && ${args[i+1]} != *=* ]]; then
      name=${args[i+1]}
      echo "ENV $name=${!name-<unset>}" >>"$DOCKER_STUB_LOG"
    fi
  done
fi
exit 0
STUB
chmod +x "$tmp/bin/docker"
export PATH=$tmp/bin:$PATH DOCKER_STUB_LOG=$tmp/exec.log
# Nichts aus der echten Umgebung soll den Store überdecken
unset GH_TOKEN OPENROUTER_API_KEY CLAUDE_CODE_OAUTH_TOKEN TS_AUTHKEY LLM_PROXY_KEY 2>/dev/null || true
# Nie den Agent des Users füllen oder in seinem Runtime-Verzeichnis einen starten
unset SSH_AUTH_SOCK
mkdir -p "$tmp/run" && chmod 700 "$tmp/run"
export XDG_RUNTIME_DIR=$tmp/run

run() { "$devdock" -w "$tmp/ws" "$@"; }
exec_env() { : >"$DOCKER_STUB_LOG"; run "$@" exec true >/dev/null 2>&1 || true; cat "$DOCKER_STUB_LOG"; }

# --- Backend file ------------------------------------------------------------
export DEVDOCK_SECRET_BACKEND=file
echo ghp_one | run secret set GH_TOKEN >/dev/null 2>&1
expect "set: Datei angelegt" '[[ -f $secrets/GH_TOKEN.secret ]]'
expect "set: Wert steht drin" '[[ $(<"$secrets/GH_TOKEN.secret") == ghp_one ]]'
expect "set: Datei nur für den User" '[[ $(stat -c %a "$secrets/GH_TOKEN.secret") == 600 ]]'
expect "set: Verzeichnis nur für den User" '[[ $(stat -c %a "$secrets") == 700 ]]'
expect "set: leerer Wert scheitert" '! printf "\n" | run secret set OPENAI_API_KEY >/dev/null 2>&1'
expect "set: leerer Wert legt nichts an" '[[ ! -e $secrets/OPENAI_API_KEY.secret ]]'
expect "set: ungültiger Name scheitert" '! echo x | run secret set gh_token >/dev/null 2>&1'
expect "set: DEVDOCK_* ist kein Secret" '! echo x | run secret set DEVDOCK_ENV >/dev/null 2>&1'
expect "set: PATH ist kein Secret" '! echo x | run secret set PATH >/dev/null 2>&1'
expect "set: unbekanntes Backend scheitert" '! echo x | DEVDOCK_SECRET_BACKEND=vault run secret set FOO >/dev/null 2>&1'
COPY_KEY=copied-1 run secret set --copy-from-env COPY_KEY </dev/null >/dev/null 2>&1
expect "set --copy-from-env: Wert kopiert" '[[ $(<"$secrets/COPY_KEY.secret") == copied-1 ]]'
expect "set --copy-from-env: ungesetzt scheitert" '! (unset BAR_KEY; run secret set --copy-from-env BAR_KEY </dev/null >/dev/null 2>&1)'
expect "set --copy-from-env: ungesetzt legt nichts an" '[[ ! -e $secrets/BAR_KEY.secret ]]'
REF_KEY=now run secret set --from-env REF_KEY </dev/null >/dev/null 2>&1
expect "set --from-env: nur leere Markerdatei" '[[ -f $secrets/REF_KEY.env && ! -s $secrets/REF_KEY.env ]]'
expect "set --from-env: list nennt env" 'run secret list 2>/dev/null | grep -qE "^REF_KEY +env$"'
expect "set --from-env: Wert beim Aufruf aus der Shell" 'REF_KEY=later exec_env | grep -qx "ENV REF_KEY=later"'
expect "set --from-env: ungesetzt geht nicht durch" '! exec_env | grep -q REF_KEY'
echo copied-2 | run secret set REF_KEY >/dev/null 2>&1
expect "set: ersetzt den Verweis" '[[ ! -e $secrets/REF_KEY.env && -f $secrets/REF_KEY.secret ]]'
run secret rm COPY_KEY REF_KEY >/dev/null 2>&1
echo sk-or-1 | run secret set OPENROUTER_API_KEY >/dev/null 2>&1

list=$(run secret list 2>&1)
expect "list: Namen und Backend" '[[ $list == *"GH_TOKEN"*file* && $list == *OPENROUTER_API_KEY* ]]'
expect "list: keine Werte" '[[ $list != *ghp_one* && $list != *sk-or-1* ]]'
expect "list ist der Default" '[[ $(run secret 2>&1) == "$list" ]]'
expect "secret ohne Docker-Socket" 'DOCKER_HOST=unix:///nonexistent run secret list >/dev/null 2>&1'

# --- Durchreichen ------------------------------------------------------------
log=$(exec_env)
expect "exec: GH_TOKEN aus dem Store" '[[ $log == *"ENV GH_TOKEN=ghp_one"* ]]'
expect "exec: OPENROUTER_API_KEY aus dem Store" '[[ $log == *"ENV OPENROUTER_API_KEY=sk-or-1"* ]]'
expect "exec: nicht gespeichertes fehlt" '[[ $log != *OPENAI_API_KEY* && $log != *CLAUDE_CODE_OAUTH_TOKEN* ]]'
log=$(GH_TOKEN=from-host exec_env)
expect "exec: Host-Variable schlägt den Store" '[[ $log == *"ENV GH_TOKEN=from-host"* ]]'
echo tskey-1 | run secret set TS_AUTHKEY >/dev/null 2>&1
log=$(exec_env)
expect "exec: TS_AUTHKEY nicht an dev" '[[ $log != *TS_AUTHKEY* ]]'
log=$(exec_env --offline-sandbox)
expect "Sandbox: kein Secret" '[[ $log == *EXEC* && $log != *"ENV "* ]]'
: >"$secrets/EMPTY_KEY.secret"
log=$(exec_env)
expect "exec: leeres Secret fehlt" '[[ $log != *EMPTY_KEY* ]]'
rm "$secrets/EMPTY_KEY.secret"

# --- rm ------------------------------------------------------------------------
run secret rm OPENROUTER_API_KEY >/dev/null 2>&1
expect "rm: Datei weg" '[[ ! -e $secrets/OPENROUTER_API_KEY.secret ]]'
log=$(exec_env)
expect "rm: nicht mehr durchgereicht" '[[ $log != *OPENROUTER_API_KEY* ]]'
expect "rm: unbekannter Name ist kein Fehler" 'run secret rm NOPE >/dev/null 2>&1'

# --- import --------------------------------------------------------------------
cat >"$DEVDOCK_CONFIG/.env" <<'ENV'
# Kommentar bleibt
GH_TOKEN=ghp_from_env
export OPENAI_API_KEY="sk-quoted"
ANTHROPIC_API_KEY=
NODE_OPTIONS=--max-old-space-size=8192
ENV
list=$(run secret list 2>&1)
expect "list: warnt vor Klartext in .env" '[[ $list == *"Klartext"*GH_TOKEN*OPENAI_API_KEY* ]]'
expect "list: leerer Eintrag ist kein Klartext-Secret" '[[ $list != *"Klartext"*ANTHROPIC_API_KEY* ]]'
run secret import >/dev/null 2>&1
env_now=$(<"$DEVDOCK_CONFIG/.env")
expect "import: GH_TOKEN aus .env im Store" '[[ $(<"$secrets/GH_TOKEN.secret") == ghp_from_env ]]'
expect "import: Quotes entfernt" '[[ $(<"$secrets/OPENAI_API_KEY.secret") == sk-quoted ]]'
expect "import: Werte aus .env entfernt" '[[ $env_now != *ghp_from_env* && $env_now != *sk-quoted* ]]'
expect "import: Kommentar an ihrer Stelle" '[[ $env_now == *"# GH_TOKEN: im Secret-Store"* ]]'
expect "import: Rest bleibt" '[[ $env_now == *"# Kommentar bleibt"* && $env_now == *NODE_OPTIONS=--max* && $env_now == *"ANTHROPIC_API_KEY="* ]]'
expect "import: leerer Eintrag nicht im Store" '[[ ! -e $secrets/ANTHROPIC_API_KEY.secret ]]'

# --- SSH-Keys ----------------------------------------------------------------
export DEVDOCK_SECRET_BACKEND=file
ssh-keygen -q -t ed25519 -N '' -C test -f "$tmp/id_test"
run secret set --ssh-key "$tmp/id_test" >/dev/null 2>&1 || true
expect "ssh-key: Marker angelegt" '[[ -f $secrets/id_test.sshkey ]]'
expect "ssh-key: Pfad steht drin" '[[ $(<"$secrets/id_test.sshkey") == "$tmp/id_test" ]]'
expect "ssh-key: fehlende Datei scheitert" '! run secret set --ssh-key "$tmp/nope" >/dev/null 2>&1'
echo kein-key >"$tmp/junk"
expect "ssh-key: kein Key scheitert" '! run secret set --ssh-key "$tmp/junk" >/dev/null 2>&1'
list=$(run secret list 2>&1)
expect "ssh-key: list zeigt Pfad" '[[ $list == *"id_test"*"ssh-key ($tmp/id_test)"* ]]'
log=$(exec_env)
expect "ssh-key: kein exec -e" '[[ $log != *"ENV id_test"* ]]'
expect "ssh-key: rm mit Pfadtrick scheitert" '! run secret rm ../secrets/id_test >/dev/null 2>&1'
run secret rm id_test >/dev/null 2>&1 || true
expect "ssh-key: rm entfernt Marker" '[[ ! -e $secrets/id_test.sshkey ]]'

# Kein Agent: devdock startet seinen eigenen und lädt den Key ohne Passphrase
ssh-keygen -q -t ed25519 -N '' -f "$tmp/id_plain"
ssh-keygen -q -t ed25519 -N 'geheim' -f "$tmp/id_locked"
run secret set --ssh-key "$tmp/id_plain" >/dev/null 2>&1 || true
run secret set --ssh-key "$tmp/id_locked" >/dev/null 2>&1 || true
fp_plain=$(ssh-keygen -lf "$tmp/id_plain.pub" | awk '{print $2}')
agent=$tmp/run/devdock/ssh-agent.sock
out=$(run exec true </dev/null 2>&1 || true)
expect "agent: eigener Agent gestartet" '[[ -S $agent ]]'
expect "agent: Key geladen" '[[ $(SSH_AUTH_SOCK=$agent ssh-add -l 2>&1) == *"$fp_plain"* ]]'
expect "agent: Passphrase-Key ohne Terminal nur gemeldet" '[[ $out == *id_locked* ]]'
pid1=$(pgrep -f "ssh-agent.* -a $agent" || true)
run exec true </dev/null >/dev/null 2>&1 || true
expect "agent: wiederverwendet" '[[ -n $pid1 && $(pgrep -f "ssh-agent.* -a $agent") == "$pid1" ]]'
log=$(SSH_AUTH_SOCK=$tmp/dead.sock exec_env </dev/null)
expect "agent: toter Socket fällt zurück" '[[ $(pgrep -f "ssh-agent.* -a $agent") == "$pid1" ]] && SSH_AUTH_SOCK=$agent ssh-add -l >/dev/null 2>&1'

# Gelöschte Key-Datei: Meldung, kein Abbruch
mv "$tmp/id_plain" "$tmp/id_plain.bak"
SSH_AUTH_SOCK=$agent ssh-add -D >/dev/null 2>&1 || true
rc=0; out=$(run exec true </dev/null 2>&1) || rc=$?
expect "agent: fehlende Datei gemeldet" '[[ $out == *id_plain* ]]'
expect "agent: Start läuft weiter" '[[ $rc == 0 ]]'

# Passphrase-Key mit Terminal, aber stdin umgeleitet: ssh-add darf nicht über /dev/tty fragen
mv "$tmp/id_plain.bak" "$tmp/id_plain"
rc=0; timeout 10 script -qec "$devdock -w $tmp/ws exec true </dev/null" /dev/null </dev/null >/dev/null 2>&1 || rc=$?
expect "agent: kein Prompt über /dev/tty" '[[ $rc != 124 ]]'

# Ein zweiter Key mit gleichem Dateinamen überschreibt den ersten nicht still
mkdir -p "$tmp/other" && ssh-keygen -q -t ed25519 -N '' -f "$tmp/other/id_plain"
expect "ssh-key: gleicher Name, anderer Pfad scheitert" '! run secret set --ssh-key "$tmp/other/id_plain" >/dev/null 2>&1'
expect "ssh-key: erster Pfad bleibt" '[[ $(<"$secrets/id_plain.sshkey") == "$tmp/id_plain" ]]'

# Nicht beschreibbares XDG_RUNTIME_DIR: ohne Agent weiter, statt abzubrechen
mkdir -p "$tmp/ro" && chmod 500 "$tmp/ro"
rc=0; XDG_RUNTIME_DIR=$tmp/ro run exec true </dev/null >/dev/null 2>&1 || rc=$?
expect "agent: XDG_RUNTIME_DIR schreibgeschützt bricht nicht ab" '[[ $rc == 0 ]]'

# Nur wer in den Container geht, lädt Keys; down fragt nie nach einer Passphrase
SSH_AUTH_SOCK=$agent ssh-add -D >/dev/null 2>&1 || true
run down </dev/null >/dev/null 2>&1 || true
expect "agent: down lädt keine Keys" '[[ $(SSH_AUTH_SOCK=$agent ssh-add -l 2>&1) != *"$fp_plain"* ]]'

# Symlink: Name und Pfad des Links, nicht des Ziels
ln -s "$tmp/id_plain" "$tmp/id_link"
run secret set --ssh-key "$tmp/id_link" >/dev/null 2>&1 || true
expect "ssh-key: Symlink unter eigenem Namen" '[[ $(<"$secrets/id_link.sshkey") == "$tmp/id_link" ]]'
out=$(run secret rm id_link 2>&1) || true
expect "ssh-key: Symlink entfernbar" '[[ ! -e $secrets/id_link.sshkey ]]'
rc=0; out=$(run secret rm id_nope 2>&1) || rc=$?
expect "ssh-key: rm unbekannter Key-Name ist kein Fehler" '[[ $rc == 0 && $out == *"nicht gespeichert"* ]]'

# Die Meldung nennt den wahren Grund (hier: Rechte 0644)
cp "$tmp/id_plain" "$tmp/id_open" && cp "$tmp/id_plain.pub" "$tmp/id_open.pub" && chmod 644 "$tmp/id_open"
run secret set --ssh-key "$tmp/id_open" >/dev/null 2>&1 || true
out=$(run exec true </dev/null 2>&1 || true)
expect "agent: Meldung nennt den Grund" '[[ $out == *id_open*ignored* ]]'
run secret rm id_open >/dev/null 2>&1 || true

# Der eigene Agent hat eine Lebensdauer, Keys bleiben nicht bis zum Neustart
expect "agent: mit Lebensdauer gestartet" '[[ $(pgrep -af "ssh-agent.* -a $agent") == *" -t "* ]]'

# Ein Socket, der nicht antwortet, gilt als kein Agent; devdock startet seinen neu
pkill -f "ssh-agent.* -a $agent" || true
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$tmp/dead.sock"
SSH_AUTH_SOCK=$tmp/dead.sock run exec true </dev/null >/dev/null 2>&1 || true
expect "agent: nicht antwortender Socket fällt zurück" 'ssh_alive=0; SSH_AUTH_SOCK=$agent ssh-add -l >/dev/null 2>&1 || ssh_alive=$?; ((ssh_alive <= 1))'

# Zwei gleichzeitige erste Aufrufe starten genau einen Agent
mkdir -p "$tmp/run2" && chmod 700 "$tmp/run2"
pids=()
for _ in 1 2 3; do XDG_RUNTIME_DIR=$tmp/run2 run exec true </dev/null >/dev/null 2>&1 & pids+=($!); done
wait "${pids[@]}" || true
expect "agent: kein doppelter Start" '[[ $(pgrep -fc "ssh-agent.* -a $tmp/run2/") == 1 ]]'

# --- systemd-creds -------------------------------------------------------------
if command -v systemd-creds >/dev/null \
  && printf x | systemd-creds --user encrypt --name=probe - "$tmp/probe.cred" >/dev/null 2>&1; then
  export DEVDOCK_SECRET_BACKEND=systemd-creds
  echo ghp_enc | run secret set GH_TOKEN >/dev/null 2>&1
  expect "systemd-creds: .cred angelegt" '[[ -f $secrets/GH_TOKEN.cred ]]'
  expect "systemd-creds: Klartext-Datei entfernt" '[[ ! -e $secrets/GH_TOKEN.secret ]]'
  expect "systemd-creds: kein Klartext in der Datei" '! grep -q ghp_enc "$secrets/GH_TOKEN.cred"'
  log=$(exec_env)
  expect "systemd-creds: entschlüsselt durchgereicht" '[[ $log == *"ENV GH_TOKEN=ghp_enc"* ]]'
else
  echo "skip  systemd-creds --user nicht verfügbar"
fi

((fails == 0)) || { echo "$fails Fehler"; exit 1; }
