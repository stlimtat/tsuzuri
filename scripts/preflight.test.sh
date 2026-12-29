#!/usr/bin/env bash
# Tests scripts/preflight.sh with stand-ins for every command that asks about this Mac or GitHub.
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
stub() { { echo '#!/usr/bin/env bash'; cat; } > "$work/bin/$1"; chmod +x "$work/bin/$1"; }
# Each stand-in describes a Mac that is ready, unless the case's variables say otherwise.
stub xcodebuild <<'S'
[[ -z "${NO_XCODE:-}" ]] || { echo "requires Xcode" >&2; exit 1; }
echo "Xcode 26.6"
S
stub xcrun <<'S'
[[ -z "${NO_LICENCE:-}" ]] || { echo "You have not agreed to the Xcode license agreements." >&2; exit 69; }
echo '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[{"name":"iPhone 17"},{"name":"'"${IPAD:-iPad Air 11-inch (M4)}"'"}]}}'
S
stub git <<'S'
case "$1" in
  config) case "${@: -1}" in commit.gpgsign) echo "${SIGNS:-true}" ;; gpg.ssh.program) echo "${SIGNER:-ssh-keygen}" ;; esac ;;
  commit-tree) [[ -z "${SIGN_HANGS:-}" ]] || sleep 30; [[ -z "${NO_SIGN:-}" ]] || { echo "agent refused" >&2; exit 128; } ;;
  push) [[ "$*" == *--dry-run* ]] || touch "$STUB_DIR/pushed"; [[ -z "${NO_PUSH:-}" ]] || { echo "Permission denied" >&2; exit 128; } ;;
  remote) echo "${URL:-git@github.com:stlimtat/tsuzuri.git}" ;;
  *) exit 9 ;;
esac
S
stub ssh <<'S'
echo "$2" > "$STUB_DIR/host"
[[ -z "${AGENT:-}" ]] || echo "identityagent $AGENT"
S
stub gh <<'S'
# As GitHub answers an empty create request: invalid where the token may write, forbidden where it may not.
[[ "$1 $2 $3 $#" == "api -X POST 4" ]] || touch "$STUB_DIR/pushed"
[[ "$4" == */"${READ_ONLY:-none}" ]] && echo "gh: Resource not accessible (HTTP 403)" || echo "gh: Invalid request. (HTTP 422)"
exit 1
S
stub op <<'S'
shift 3
exec "$@"
S
stub df <<'S'
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/disk 1 1 %s 1%% /\n' "$((${FREE_GB:-100} * 1048576))"
S
stub pmset <<'S'
echo "Now drawing from '${POWER:-AC Power}'"
S

failures=0
# expect <name> <ok|fails> <text its output must hold> [VARIABLE=value...] [-- argument...]
expect() {
  local name="$1" outcome="$2" text="$3" dir got=ok vars=()
  shift 3
  while (($#)) && [[ "$1" != -- ]]; do vars+=("$1"); shift; done
  (($# == 0)) || shift
  dir="$(mktemp -d "$work/case.XXXX")"
  env -u GH -u GH_REPO -u PREFLIGHT_MIN_GB -u PREFLIGHT_1PASSWORD_STAYS_UNLOCKED \
    STUB_DIR="$dir" SSH_AUTH_SOCK=/tmp/agent PREFLIGHT_TIMEOUT=10 PATH="$work/bin:$PATH" ${vars[@]+"${vars[@]}"} \
    bash scripts/preflight.sh "$@" > "$dir/log" 2>&1 || got=fails
  if [[ "$got" == "$outcome" && ! -e "$dir/pushed" ]] && grep -Fq -- "$text" "$dir/log"; then
    echo "ok: $name"
  else
    echo "FAILED: $name: $got, expected $outcome with '$text'" >&2
    cat "$dir/log" >&2
    failures=$((failures + 1))
  fi
}

op_agent="/Users/lead/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
expect "a Mac with everything is ready" ok "Ready."
expect "no Xcode" fails "Xcode isn't installed" NO_XCODE=1
expect "an Xcode whose licence nobody accepted" fails "can't be used: You have not agreed" NO_LICENCE=1
expect "a missing simulator is named" fails "No simulator is called 'iPad Air 11-inch (M4)'" IPAD="iPad mini"
expect "signing that fails says why" fails "can't be signed: agent refused" NO_SIGN=1
expect "signing that waits for an unlock is stopped" fails "no answer in 1 seconds" SIGN_HANGS=1 PREFLIGHT_TIMEOUT=1
expect "commits that needn't be signed" ok "aren't signed" SIGNS=false NO_SIGN=1
expect "no push access" fails "pushed to origin: Permission denied" NO_PUSH=1
expect "gh that can't open pull requests" fails "gh can't open and edit pull requests in stlimtat/tsuzuri: gh: Resource" READ_ONLY=pulls
expect "gh that can't label issues" fails "gh can't label and close issues" READ_ONLY=issues
expect "gh that can't merge" fails "gh can't merge" READ_ONLY=merges
expect "a full disk" fails "Only 5 GB" FREE_GB=5
expect "less disk space, when asked for" ok "Ready." FREE_GB=5 PREFLIGHT_MIN_GB=4
expect "on battery" fails "on battery" POWER="Battery Power"
expect "signing through 1Password" fails "this stops: signing." SIGNER=/Applications/1Password.app/Contents/MacOS/op-ssh-sign
expect "pushing through 1Password's agent" fails "this stops: pushing." AGENT="$op_agent"
expect "the agent in SSH_AUTH_SOCK counts too" fails "this stops: pushing." SSH_AUTH_SOCK="$op_agent"
expect "an HTTPS push doesn't use the agent" ok "Ready." AGENT="$op_agent" URL=https://github.com/stlimtat/tsuzuri.git
expect "gh through 1Password" fails "this stops: gh." GH="op plugin run -- gh"
expect "1Password that never locks" ok "Ready." AGENT="$op_agent" PREFLIGHT_1PASSWORD_STAYS_UNLOCKED=1
expect "somebody is there: battery and 1Password are fine" ok "Ready." AGENT="$op_agent" POWER="Battery Power" -- --attended
expect "every failure is reported, not only the first" fails "3 check(s) failed" NO_XCODE=1 NO_PUSH=1 FREE_GB=5
expect "an unknown argument" fails "usage:" -- --atended
exit "$((failures > 0))"
