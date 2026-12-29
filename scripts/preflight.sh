#!/usr/bin/env bash
# Checks that this Mac can carry an agent's run from build to pushed pull request, before the run starts. Every check
# runs, each failure says how to fix it, and one failure makes the script fail. It changes nothing on GitHub.
# Usage: scripts/preflight.sh [--attended]
# --attended leaves out what matters only while nobody is there: mains power, and 1Password, which locks itself and then
# stops commits, pushes and gh. If yours is set never to lock, PREFLIGHT_1PASSWORD_STAYS_UNLOCKED=1 says so.
# GH overrides the gh command, e.g. GH="op plugin run -- gh". PREFLIGHT_MIN_GB is the free disk space asked for (20).
# PREFLIGHT_TIMEOUT is how many seconds signing, pushing and gh each get (30), as a locked 1Password leaves them waiting.
set -euo pipefail
cd "$(dirname "$0")/.."

attended=""
case "$#:${1:-}" in
  0:) ;;
  1:--attended) attended=1 ;;
  *) echo "usage: $0 [--attended]" >&2; exit 2 ;;
esac
repo="${GH_REPO:-stlimtat/tsuzuri}"
read -ra gh <<< "${GH:-gh}"
out="$(mktemp)"
trap 'rm -f "$out"' EXIT

failures=0
ok() { echo "ok    $1"; }
fail() { # fail <what is wrong> <how to fix it>
  echo "FAIL  $1"
  echo "      $2"
  failures=$((failures + 1))
}

# Runs a command with no terminal to ask on, its output in $out, and stops it and its children after the time limit.
limited() {
  python3 -I -c '
import os, signal, subprocess, sys
child = subprocess.Popen(sys.argv[2:], stdin=subprocess.DEVNULL, start_new_session=True)
try:
    sys.exit(1 if child.wait(timeout=float(sys.argv[1])) else 0)
except subprocess.TimeoutExpired:
    os.killpg(child.pid, signal.SIGKILL)
    child.wait()
    print("no answer in " + sys.argv[1] + " seconds")
    sys.exit(1)' "${PREFLIGHT_TIMEOUT:-30}" "$@" > "$out" 2>&1
}
said() { tail -1 "$out" | cut -c1-200; }

# The simulators CI's UI jobs use, which the verifier runs both suites on.
if ! xcodebuild -version > "$out" 2>&1; then
  fail "Xcode isn't installed or selected, so the app, its tests and the simulator can't run." \
    "Install Xcode, then: sudo xcode-select -s /Applications/Xcode.app"
elif version="$(head -1 "$out")"; ! xcrun simctl list devices available -j > "$out" 2>&1; then
  # A new Xcode gives its version, but builds nothing until its licence is accepted.
  fail "$version is installed but can't be used: $(said)" \
    "Open Xcode once, or run: sudo xcodebuild -license, then sudo xcodebuild -runFirstLaunch"
else
  ok "$version"
  devices="$(cat "$out")"
  for name in "iPhone 17" "iPad Air 11-inch (M4)"; do
    if python3 -I -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
found = any(d["name"] == sys.argv[1] for r, ds in devices.items() if ".iOS-" in r for d in ds)
sys.exit(0 if found else 1)' "$name" <<< "$devices" 2>/dev/null; then
      ok "simulator: $name"
    else
      fail "No simulator is called '$name'." "Add an iOS runtime in Xcode > Settings > Components, then the simulator."
    fi
  done
fi

# Signs a commit object that no branch points to, the way git commit would.
if [[ "$(git config --type=bool commit.gpgsign || true)" != true ]]; then
  ok "commits aren't signed here"
elif limited git commit-tree -S -m "preflight: can this Mac sign?" 'HEAD^{tree}'; then
  ok "commits can be signed"
else
  fail "A commit can't be signed: $(said)" "Unlock the signing key's agent, or set a key that needs no unlocking."
fi

if limited git push --dry-run --no-verify origin HEAD:refs/heads/preflight-check; then
  ok "branches can be pushed (dry run)"
else
  fail "Nothing can be pushed to origin: $(said)" "Check the SSH key or its agent."
fi

# The repository's own answer is the account's role, whatever the token may do. So ask to create nothing: GitHub refuses
# the empty request as invalid (422) when the token may write there, and as forbidden (403) when it may not.
for write in "pulls:open and edit pull requests" "issues:label and close issues" "merges:merge"; do
  limited "${gh[@]}" api -X POST "repos/$repo/${write%%:*}" || true
  if grep -q "HTTP 422" "$out"; then
    ok "gh can ${write#*:} in $repo"
  else
    fail "gh can't ${write#*:} in $repo: $(said)" \
      "Give its token read and write access to contents, issues and pull requests, or set GH (see the top of this script)."
  fi
done

min="${PREFLIGHT_MIN_GB:-20}"
free="$(df -Pk . | awk 'NR == 2 { print int($4 / 1048576) }')"
if ((free >= min)); then
  ok "$free GB of disk space free"
else
  fail "Only $free GB of disk space is free, of the $min GB asked for." "Remove merged worktrees and old build output."
fi

if [[ -z "$attended" ]]; then
  if [[ "$(pmset -g batt)" == *"'AC Power'"* ]]; then
    ok "on mains power (keep the lid open: closing it still puts the Mac to sleep)"
  else
    fail "The Mac is on battery." "Plug it in, and keep the lid open."
  fi

  needs=()
  [[ "$(git config gpg.ssh.program || true)" != *op-ssh-sign* ]] || needs+=("signing")
  # git@host:path and host:path are SSH too, and the host may be an alias from ~/.ssh/config.
  url="$(git remote get-url --push origin)"
  if [[ "$url" == ssh://* || "$url" != *://* ]]; then
    host="${url#ssh://}"; host="${host#*@}"; host="${host%%[:/]*}"
    agent="$(ssh -G "$host" 2>/dev/null | awk '$1 == "identityagent" { $1 = ""; print }')"
    [[ -n "$agent" && "$agent" != *SSH_AUTH_SOCK* ]] || agent="${SSH_AUTH_SOCK:-}"
    [[ "$agent" != *1password* ]] || needs+=("pushing")
  fi
  [[ "${gh[0]##*/}" != op ]] || needs+=("gh")
  if ((${#needs[@]} == 0)); then
    ok "nothing here waits on 1Password"
  elif [[ "${PREFLIGHT_1PASSWORD_STAYS_UNLOCKED:-}" == 1 ]]; then
    ok "1Password is said to stay unlocked, for: ${needs[*]}"
  else
    fail "1Password locks itself, and then this stops: ${needs[*]}." \
      "Use keys and a token kept outside 1Password for agents, or see --attended at the top of this script."
  fi
fi

if ((failures)); then
  echo "$failures check(s) failed: don't start the run." >&2
  exit 1
fi
echo "Ready."
