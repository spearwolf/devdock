#!/usr/bin/env bash
# Startet die Offline-Sandbox auf einem verlinkten Worktree und prüft, dass Git
# darin arbeitet, ohne den Haupt-Clone oder andere Worktrees zu beschädigen.
# Braucht docker und das Image devdock:latest (./devdock build); ohne Image
# wird übersprungen. Die Sandbox hat weder Netz noch Docker-Socket.
set -euo pipefail

devdock=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")/../devdock")
if ! docker image inspect devdock:latest >/dev/null 2>&1; then
  echo "skip  kein Image devdock:latest"
  exit 0
fi

tmp=$(mktemp -d)
export DEVDOCK_CONFIG=$tmp/config
mkdir -p "$DEVDOCK_CONFIG"
wt=$tmp/wt
cleanup() {
  "$devdock" --offline-sandbox -w "$wt" down >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
fails=0

pass() { echo "ok    $1"; }
fail() { echo "FAIL  $1"; fails=$((fails + 1)); }

git init -q "$tmp/main"
git -C "$tmp/main" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
git -C "$tmp/main" worktree add -q "$wt"
git -C "$tmp/main" worktree add -q "$tmp/other"
gd=$tmp/main/.git

# inside NAME SKRIPT: SKRIPT läuft im Container im Worktree und muss gelingen
inside() {
  if "$devdock" --offline-sandbox -w "$wt" exec bash -c "$2" </dev/null >"$tmp/out" 2>&1; then
    pass "$1"
  else
    fail "$1"
    sed 's/^/      /' "$tmp/out"
  fi
}

inside "git status im Worktree" 'git status --short'
inside "Commit im Worktree" 'echo a >a && git add a && git -c user.name=t -c user.email=t@t commit -qm a'
[[ $(git -C "$tmp/main" log -1 --format=%s wt) == a ]] && pass "Commit auf dem Host sichtbar" || fail "Commit auf dem Host sichtbar"

"$devdock" --offline-sandbox -w "$wt" exec git worktree prune </dev/null >/dev/null 2>&1 || true
[[ -d $gd/worktrees/other ]] && pass "prune lässt fremde Worktrees stehen" || fail "prune lässt fremde Worktrees stehen"
git -C "$tmp/other" status --short >/dev/null 2>&1 && pass "fremder Worktree bleibt benutzbar" || fail "fremder Worktree bleibt benutzbar"

"$devdock" --offline-sandbox -w "$wt" exec bash -c "echo x >'$gd/hooks/post-checkout'; git config core.hooksPath /tmp" </dev/null >/dev/null 2>&1 || true
[[ ! -e $gd/hooks/post-checkout ]] && pass "hooks/ nicht beschreibbar" || fail "hooks/ nicht beschreibbar"
[[ -z $(git -C "$tmp/main" config --get core.hooksPath) ]] && pass "config nicht beschreibbar" || fail "config nicht beschreibbar"

((fails == 0)) || { echo "$fails Prüfung(en) gescheitert"; exit 1; }
echo "alle Prüfungen bestanden"
