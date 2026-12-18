#!/usr/bin/env bash

set -euo pipefail

unset MAILBOX_SCRIPTS_DIR MAILBOX_SELF_ADDRESS MAILBOX_INTEGRATION ALLOW_ALL AGY_AGENT_STACK

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WRAPPER="${WRAPPER:-$ROOT/bin/agent}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PYTHON3_BIN="$(command -v python3)"
PTY_RUNNER="$TMP/run-with-pty.py"

HOME_DIR="$TMP/home"
BIN_DIR="$TMP/bin"
STATE_DIR="$TMP/tmux"
LOG="$TMP/tmux.log"
AUX_LOG="$TMP/aux.log"
mkdir -p "$HOME_DIR" "$BIN_DIR" "$STATE_DIR/sessions" "$STATE_DIR/options"

cat >"$PTY_RUNNER" <<'PYTHON'
import os
import pty
import sys

status = pty.spawn(sys.argv[1:])
if os.WIFEXITED(status):
    raise SystemExit(os.WEXITSTATUS(status))
if os.WIFSIGNALED(status):
    raise SystemExit(128 + os.WTERMSIG(status))
raise SystemExit(1)
PYTHON

for name in agent-stack copilot-agent claude-agent codex-agent grok-agent opencode-agent agy-agent agent ca cc co remote-agent mystery-agent; do
  ln -s "$WRAPPER" "$BIN_DIR/$name"
done

for name in copilot claude grok opencode agy; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN_DIR/$name"
  chmod +x "$BIN_DIR/$name"
done
cat >"$BIN_DIR/codex" <<'CODEX'
#!/usr/bin/env bash
if [ "${1:-}" = "app-server" ] && [ "${2:-}" = "--help" ]; then
  echo "--listen --ws-token-sha256"
elif [ "${1:-}" = "--help" ]; then
  echo "--remote --remote-auth-token-env"
fi
exit 0
CODEX
chmod +x "$BIN_DIR/codex"
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN_DIR/node"
chmod +x "$BIN_DIR/node"

cat > "$BIN_DIR/security" <<'FAKE_SECURITY'
#!/usr/bin/env bash
printf 'security|%s\n' "$*" >> "$FAKE_AUX_LOG"
FAKE_SECURITY
chmod +x "$BIN_DIR/security"

cat > "$BIN_DIR/tmux" <<'FAKE_TMUX'
#!/usr/bin/env bash
set -euo pipefail
command="$1"
shift
case "$command" in
  has-session)
    target="${*: -1}"
    target="${target#=}"
    [ -f "$FAKE_TMUX_STATE/sessions/$target" ]
    ;;
  display-message)
    target=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) target="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    case "$target" in
      =*:) target="${target#=}"; target="${target%:}" ;;
      *) echo "display-message requires an exact session-form target" >&2; exit 1 ;;
    esac
    cat "$FAKE_TMUX_STATE/sessions/$target"
    ;;
  show-options)
    target=""
    option="${*: -1}"
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) target="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    target="${target#=}"
    [ -f "$FAKE_TMUX_STATE/options/$target/$option" ] &&
      cat "$FAKE_TMUX_STATE/options/$target/$option"
    ;;
  new-session)
    session=""
    directory=""
    args="$*"
    while [ $# -gt 0 ]; do
      case "$1" in
        -s) session="$2"; shift 2 ;;
        -c) directory="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    printf '%s\n' "$directory" > "$FAKE_TMUX_STATE/sessions/$session"
    if [[ " $args " == *" @agent_stack_native_claude_mailbox true "* ]]; then
      mkdir -p "$FAKE_TMUX_STATE/options/$session"
      printf 'true\n' > \
        "$FAKE_TMUX_STATE/options/$session/@agent_stack_native_claude_mailbox"
    fi
    if [[ " $args " == *" @agent_stack_native_codex_mailbox true "* ]]; then
      mkdir -p "$FAKE_TMUX_STATE/options/$session"
      printf 'true\n' > \
        "$FAKE_TMUX_STATE/options/$session/@agent_stack_native_codex_mailbox"
    fi
    printf 'new-session|%s|%s|%s\n' "$session" "$directory" "$args" >> "$FAKE_TMUX_LOG"
    ;;
  switch-client|attach)
    printf '%s|%s\n' "$command" "$*" >> "$FAKE_TMUX_LOG"
    ;;
  list-panes)
    ;;
  capture-pane)
    printf '\n'
    ;;
  send-keys)
    printf 'send-keys|%s\n' "$*" >> "$FAKE_TMUX_LOG"
    ;;
  *)
    echo "unexpected fake tmux command: $command" >&2
    exit 1
    ;;
esac
FAKE_TMUX
chmod +x "$BIN_DIR/tmux"

COPILOT_BASE="$TMP/copilot-workspace"
CLAUDE_BASE="$TMP/claude-workspace"
CODEX_BASE="$TMP/codex-workspace"
GROK_BASE="$TMP/grok-workspace"
AGY_BASE="$TMP/agy-workspace"
mkdir -p "$COPILOT_BASE" "$CLAUDE_BASE" "$CODEX_BASE" "$GROK_BASE" "$AGY_BASE"

run_agent() {
  env -u TMUX -u ANTIGRAVITY_APP_DATA_DIR \
    HOME="$HOME_DIR" \
    XDG_CONFIG_HOME="$TMP/config" \
    XDG_CACHE_HOME="$TMP/cache" \
    PATH="$BIN_DIR:/usr/bin:/bin" \
    TMUX="fake" \
    FAKE_TMUX_STATE="$STATE_DIR" \
    FAKE_TMUX_LOG="$LOG" \
    FAKE_AUX_LOG="$AUX_LOG" \
    COPILOT_WORKSPACE_BASE="$COPILOT_BASE" \
    CLAUDE_WORKSPACE_BASE="$CLAUDE_BASE" \
    CODEX_WORKSPACE_BASE="$CODEX_BASE" \
    GROK_WORKSPACE_BASE="$GROK_BASE" \
    AGY_WORKSPACE_BASE="$AGY_BASE" \
    XDG_STATE_HOME="$TMP/state" \
    SESSION_WARN_MB=0 \
    "$@"
}

run_agent_without_tmux() {
  env -u TMUX -u ANTIGRAVITY_APP_DATA_DIR \
    HOME="$HOME_DIR" \
    XDG_CONFIG_HOME="$TMP/config" \
    XDG_CACHE_HOME="$TMP/cache" \
    PATH="$BIN_DIR:/usr/bin:/bin" \
    FAKE_TMUX_STATE="$STATE_DIR" \
    FAKE_TMUX_LOG="$LOG" \
    FAKE_AUX_LOG="$AUX_LOG" \
    COPILOT_WORKSPACE_BASE="$COPILOT_BASE" \
    CLAUDE_WORKSPACE_BASE="$CLAUDE_BASE" \
    CODEX_WORKSPACE_BASE="$CODEX_BASE" \
    GROK_WORKSPACE_BASE="$GROK_BASE" \
    AGY_WORKSPACE_BASE="$AGY_BASE" \
    XDG_STATE_HOME="$TMP/state" \
    SESSION_WARN_MB=0 \
    "$@"
}

run_agent_without_tmux_with_pty() {
  env -u TMUX \
    HOME="$HOME_DIR" \
    XDG_CONFIG_HOME="$TMP/config" \
    XDG_CACHE_HOME="$TMP/cache" \
    PATH="$BIN_DIR:/usr/bin:/bin" \
    FAKE_TMUX_STATE="$STATE_DIR" \
    FAKE_TMUX_LOG="$LOG" \
    FAKE_AUX_LOG="$AUX_LOG" \
    COPILOT_WORKSPACE_BASE="$COPILOT_BASE" \
    CLAUDE_WORKSPACE_BASE="$CLAUDE_BASE" \
    CODEX_WORKSPACE_BASE="$CODEX_BASE" \
    SESSION_WARN_MB=0 \
    "$PYTHON3_BIN" "$PTY_RUNNER" "$@"
}

reset_tmux() {
  rm -rf "$STATE_DIR/sessions" "$STATE_DIR/options"
  mkdir -p "$STATE_DIR/sessions" "$STATE_DIR/options"
  : > "$LOG"
  : > "$AUX_LOG"
}

assert_not_contains() {
  if grep -Fq -- "$2" "$1"; then
    echo "did not expect '$2' in $1" >&2
    cat "$1" >&2
    exit 1
  fi
}

assert_contains() {
  grep -Fq -- "$2" "$1" || {
    echo "expected '$2' in $1" >&2
    cat "$1" >&2
    exit 1
  }
}

assert_fails_with() {
  expected="$1"
  shift
  set +e
  run_agent "$@" >"$TMP/stdout" 2>"$TMP/stderr"
  status=$?
  set -e
  [ "$status" -eq "$expected" ] || {
    echo "expected status $expected, got $status: $*" >&2
    cat "$TMP/stderr" >&2
    exit 1
  }
}

reset_tmux
run_agent MAILBOX_INTEGRATION=true "$BIN_DIR/agent-stack" opencode alpha
assert_contains "$LOG" "new-session|opencode-alpha|$HOME_DIR/opencode-workspace/agent-alpha|"
assert_contains "$LOG" "opencode --continue $HOME_DIR/opencode-workspace/agent-alpha"
assert_not_contains "$LOG" "MAILBOX_SELF_ADDRESS="
run_agent "$BIN_DIR/opencode-agent" alpha
assert_contains "$LOG" 'switch-client|-t =opencode-alpha'
test "$(grep -c '^new-session|' "$LOG")" -eq 1
reset_tmux

run_agent "$BIN_DIR/agent-stack" --help >/dev/null
for backend in copilot claude codex grok; do
  run_agent "$BIN_DIR/agent-stack" "$backend" --help >/dev/null
  run_agent "$BIN_DIR/$backend-agent" --help >/dev/null
done
assert_fails_with 2 "$BIN_DIR/agent-stack"
assert_fails_with 2 "$BIN_DIR/agent-stack" unknown alpha
assert_fails_with 2 "$BIN_DIR/agent-stack" copilot alpha extra
assert_fails_with 2 "$BIN_DIR/agent-stack" copilot "x/../../claude-workspace/agent-victim"
[ ! -e "$TMP/claude-workspace/agent-victim" ]
assert_fails_with 2 "$BIN_DIR/ca" alpha
assert_contains "$TMP/stderr" "'ca' is retired"
assert_fails_with 2 "$BIN_DIR/cc" alpha
assert_contains "$TMP/stderr" "'cc' is retired"
assert_fails_with 2 "$BIN_DIR/co" alpha
assert_contains "$TMP/stderr" "'co' is retired"
assert_fails_with 2 "$BIN_DIR/mystery-agent" alpha

for backend in copilot claude codex grok; do
  reset_tmux
  run_agent "$BIN_DIR/agent-stack" "$backend" alpha
  expected_session="$backend-alpha"
  [ "$backend" = "copilot" ] && expected_session="alpha"
  assert_contains "$LOG" "new-session|$expected_session|$TMP/$backend-workspace/agent-alpha"
  assert_contains "$LOG" "$backend"
  if [ "$backend" = "copilot" ]; then
    assert_not_contains "$LOG" "--remote"
    assert_contains "$LOG" "env MAILBOX_SELF_ADDRESS=copilot:alpha copilot"
  else
    assert_contains "$LOG" "env MAILBOX_SELF_ADDRESS=$backend:alpha $backend"
  fi
  assert_not_contains "$LOG" "COPILOT_TASK_WAIT_TIMEOUT_SECONDS"
  if [ "$backend" = "claude" ]; then
    assert_not_contains "$LOG" "crossSessionInbound"
  fi
  if [ "$backend" = "codex" ]; then
    assert_not_contains "$LOG" "resume --last"
  fi
  if [ "$backend" = "grok" ]; then
    assert_not_contains "$LOG" "--continue"
  fi

  canonical_log="$(cat "$LOG")"
  reset_tmux
  run_agent "$BIN_DIR/$backend-agent" alpha
  [ "$(cat "$LOG")" = "$canonical_log" ] || {
    echo "$backend alias differs from canonical command" >&2
    exit 1
  }
done

reset_tmux
run_agent "$BIN_DIR/agent-stack" copilot "o'brien"
assert_contains "$LOG" "MAILBOX_SELF_ADDRESS=copilot:o\\'brien"

reset_tmux
mkdir -p "$COPILOT_BASE/agent-alpha"
printf '%s\n' "$COPILOT_BASE/agent-alpha" > "$STATE_DIR/sessions/alpha"
run_agent "$BIN_DIR/agent-stack" copilot alpha
assert_contains "$LOG" "switch-client|-t =alpha"

reset_tmux
mkdir -p "$COPILOT_BASE/agent-alpha"
printf '%s\n' "$COPILOT_BASE/agent-alpha" > "$STATE_DIR/sessions/copilot-alpha"
run_agent "$BIN_DIR/agent-stack" copilot alpha
assert_contains "$LOG" "switch-client|-t =copilot-alpha"

reset_tmux
mkdir -p "$TMP/other"
printf '%s\n' "$TMP/other" > "$STATE_DIR/sessions/alpha"
assert_fails_with 1 "$BIN_DIR/agent-stack" copilot alpha
[ ! -s "$LOG" ]
assert_contains "$TMP/stderr" "belongs to another workspace"

reset_tmux
mkdir -p "$CLAUDE_BASE/agent-alpha" "$TMP/other"
printf '%s\n' "$TMP/other" > "$STATE_DIR/sessions/claude-alpha"
assert_fails_with 1 "$BIN_DIR/agent-stack" claude alpha
[ ! -s "$LOG" ]
assert_contains "$TMP/stderr" "belongs to another workspace"

reset_tmux
mkdir -p "$CLAUDE_BASE/agent-alpha"
ln -s "$CLAUDE_BASE/agent-alpha" "$TMP/claude-agent-link"
printf '%s\n' "$TMP/claude-agent-link" > "$STATE_DIR/sessions/claude-alpha"
run_agent "$BIN_DIR/agent-stack" claude alpha
assert_contains "$LOG" "switch-client|-t =claude-alpha"

reset_tmux
printf '%s\n' "$CLAUDE_BASE/agent-alpha" > "$STATE_DIR/sessions/claude-alpha"
run_agent_without_tmux "$BIN_DIR/agent-stack" claude alpha >"$TMP/stdout" 2>"$TMP/stderr" || status=$?
[ "${status:-0}" -eq 1 ]
assert_contains "$TMP/stderr" "refusing to attach"
unset status

reset_tmux
mkdir -p "$HOME_DIR/.copilot/session-state/selected" "$COPILOT_BASE/agent-selected"
cat > "$HOME_DIR/.copilot/session-state/selected/workspace.yaml" <<EOF
id: 11111111-1111-1111-1111-111111111111
cwd: $COPILOT_BASE/agent-selected
updated_at: 2026-08-02T10:00:00Z
summary_count: 2
EOF
run_agent "$BIN_DIR/agent-stack" copilot selected >"$TMP/stdout" 2>"$TMP/stderr"
assert_contains "$LOG" "--session-id='11111111-1111-1111-1111-111111111111'"
assert_not_contains "$LOG" "--remote"
assert_contains "$TMP/stderr" "Scanning Copilot session metadata"
assert_contains "$TMP/stderr" "Session scan complete"
assert_not_contains "$TMP/stdout" "Scanning"

reset_tmux
run_agent "$BIN_DIR/agent-stack" copilot selected >"$TMP/stdout" 2>"$TMP/stderr"
assert_contains "$LOG" "--session-id='11111111-1111-1111-1111-111111111111'"
assert_contains "$TMP/stderr" "1 reused, 0 read"
[ -f "$TMP/cache/remote-agent-stack/copilot-sessions-v1.json" ]

write_copilot_session() {
  mkdir -p "$HOME_DIR/.copilot/session-state/$1"
  printf 'id: %s\ncwd: %s\nupdated_at: %s\nsummary_count: %s\n' \
    "$2" "$3" "$4" "$5" > "$HOME_DIR/.copilot/session-state/$1/workspace.yaml"
}

write_copilot_session real-new 22222222-2222-2222-2222-222222222222 \
  "$COPILOT_BASE/agent-selected" 2026-08-03T10:00:00Z 1
write_copilot_session retired 33333333-3333-3333-3333-333333333333 \
  "$COPILOT_BASE/agent-selected" 2026-08-04T10:00:00Z 3
write_copilot_session empty-new 44444444-4444-4444-4444-444444444444 \
  "$COPILOT_BASE/agent-selected" 2026-08-05T10:00:00Z 0
write_copilot_session other-workspace 55555555-5555-5555-5555-555555555555 \
  "$COPILOT_BASE/agent-other" 2026-08-06T10:00:00Z 9
printf '%s\n' 33333333-3333-3333-3333-333333333333 > "$COPILOT_BASE/agent-selected/.ca-retired-sessions"
mkdir -p "$HOME_DIR/.copilot/session-state/missing-metadata"
reset_tmux
run_agent "$BIN_DIR/agent-stack" copilot selected
assert_contains "$LOG" "--session-id='22222222-2222-2222-2222-222222222222'"

printf '%s\n' 22222222-2222-2222-2222-222222222222 >> "$COPILOT_BASE/agent-selected/.ca-retired-sessions"
reset_tmux
run_agent "$BIN_DIR/agent-stack" copilot selected
assert_contains "$LOG" "--session-id='11111111-1111-1111-1111-111111111111'"

printf '%s\n' 11111111-1111-1111-1111-111111111111 >> "$COPILOT_BASE/agent-selected/.ca-retired-sessions"
reset_tmux
run_agent "$BIN_DIR/agent-stack" copilot selected
assert_contains "$LOG" "--session-id='44444444-4444-4444-4444-444444444444'"

write_copilot_session tie-a 66666666-6666-6666-6666-666666666666 \
  "$COPILOT_BASE/agent-selected" 2026-08-07T10:00:00Z 1
write_copilot_session tie-z 77777777-7777-7777-7777-777777777777 \
  "$COPILOT_BASE/agent-selected" 2026-08-07T10:00:00Z 1
reset_tmux
run_agent "$BIN_DIR/agent-stack" copilot selected
assert_contains "$LOG" "--session-id='66666666-6666-6666-6666-666666666666'"

reset_tmux
touch "$HOME_DIR/.copilot/session-state/tie-a/rotation.barrier"
run_agent "$BIN_DIR/agent-stack" copilot selected
assert_contains "$LOG" "--session-id='77777777-7777-7777-7777-777777777777'"
[ -f "$HOME_DIR/.copilot/session-state/tie-a/rotation.barrier" ]

write_copilot_session descendant 88888888-8888-8888-8888-888888888888 \
  "$COPILOT_BASE/agent-selected/github-replica" 2026-08-08T10:00:00Z 1
write_copilot_session prefix-sibling 99999999-9999-9999-9999-999999999999 \
  "$COPILOT_BASE/agent-selected-other" 2026-08-09T10:00:00Z 1
reset_tmux
run_agent "$BIN_DIR/agent-stack" copilot selected
assert_contains "$LOG" "--session-id='88888888-8888-8888-8888-888888888888'"

reset_tmux
fallback="$(python3 -c "import uuid; print(uuid.uuid5(uuid.NAMESPACE_URL, 'remote-agent-stack/native-retired-fallback'))")"
mkdir -p "$HOME_DIR/.copilot/session-state/$fallback"
touch "$HOME_DIR/.copilot/session-state/$fallback/rotation.barrier"
run_agent "$BIN_DIR/agent-stack" copilot native-retired-fallback
assert_not_contains "$LOG" "--session-id='$fallback'"
assert_contains "$LOG" "--session-id='"
[ -f "$HOME_DIR/.copilot/session-state/$fallback/rotation.barrier" ]

reset_tmux
fallback="$(python3 -c "import uuid; print(uuid.uuid5(uuid.NAMESPACE_URL, 'remote-agent-stack/wrapper-retired-fallback'))")"
mkdir -p "$COPILOT_BASE/agent-wrapper-retired-fallback"
printf '%s\n' "$fallback" > "$COPILOT_BASE/agent-wrapper-retired-fallback/.ca-retired-sessions"
run_agent "$BIN_DIR/agent-stack" copilot wrapper-retired-fallback
assert_not_contains "$LOG" "--session-id='$fallback'"

reset_tmux
mkdir -p "$HOME_DIR/Library/Keychains"
touch "$HOME_DIR/Library/Keychains/login.keychain-db"
run_agent "$BIN_DIR/agent-stack" copilot keychain >"$TMP/stdout" 2>"$TMP/stderr"
assert_contains "$AUX_LOG" "security|unlock-keychain"
assert_contains "$TMP/stderr" "Unlocking the login keychain"

reset_tmux
MAILBOX_REPO_ROOT="$HOME_DIR/.copilot/installed-plugins/_direct/dfrysinger--skills"
MAILBOX_DIR="$MAILBOX_REPO_ROOT/skills/mailbox/scripts"
mkdir -p "$MAILBOX_DIR" "$MAILBOX_REPO_ROOT/extensions/session-control"
printf '// Test fixture.\n' >"$MAILBOX_REPO_ROOT/extensions/session-control/diagnostics.mjs"
cat > "$MAILBOX_DIR/mailbox-poke.sh" <<'MAILBOX'
#!/usr/bin/env bash
# supports --tmux-session
printf 'mailbox|%s\n' "$*" >> "$FAKE_AUX_LOG"
MAILBOX
chmod +x "$MAILBOX_DIR/mailbox-poke.sh"
MAILBOX_INTEGRATION=true run_agent "$BIN_DIR/agent-stack" copilot mailbox
for _ in 1 2 3 4 5 6 7 8 9 10; do
  grep -Fq "mailbox|copilot:mailbox --tmux-session mailbox --wait" "$AUX_LOG" 2>/dev/null && break
  sleep 0.1
done
assert_contains "$AUX_LOG" "mailbox|copilot:mailbox --tmux-session mailbox --wait"

reset_tmux
for file in claude-mailbox-hook.mjs claude-mailbox-adapter.mjs \
  claude-mailbox-watcher.mjs mailbox-core.mjs; do
  printf '// Test fixture.\n' >"$MAILBOX_DIR/$file"
done
MAILBOX_INTEGRATION=true run_agent "$BIN_DIR/agent-stack" claude mailbox
assert_contains "$LOG" "MAILBOX_SELF_ADDRESS=claude:mailbox claude --settings"
assert_contains "$LOG" "claude-mailbox-hook.mjs"
assert_contains "$LOG" "MAILBOX_SCRIPTS_DIR=$MAILBOX_DIR"
assert_contains "$LOG" "crossSessionInbound"
assert_contains "$LOG" "accept"
assert_contains "$LOG" "set-option -t claude-mailbox @agent_stack_native_claude_mailbox true"
assert_not_contains "$LOG" "CLAUDE_CODE_MESSAGING_TOKEN"
assert_not_contains "$AUX_LOG" "mailbox|claude:mailbox"

: >"$LOG"
: >"$AUX_LOG"
MAILBOX_INTEGRATION=true \
  run_agent_without_tmux_with_pty "$BIN_DIR/agent-stack" claude mailbox
assert_contains "$LOG" "attach"
assert_not_contains "$AUX_LOG" "mailbox|claude:mailbox"

reset_tmux
printf '%s\n' "$CLAUDE_BASE/agent-legacy-native-mailbox" \
  >"$STATE_DIR/sessions/claude-legacy-native-mailbox"
MAILBOX_INTEGRATION=true \
  run_agent "$BIN_DIR/agent-stack" claude legacy-native-mailbox
for _ in 1 2 3 4 5 6 7 8 9 10; do
  grep -Fq "mailbox|claude:legacy-native-mailbox" "$AUX_LOG" 2>/dev/null && break
  sleep 0.1
done
assert_contains "$AUX_LOG" "mailbox|claude:legacy-native-mailbox"

reset_tmux
for file in codex-mailbox-watcher.mjs codex-mailbox-adapter.mjs; do
  printf '// Test fixture.\n' >"$MAILBOX_DIR/$file"
done
MAILBOX_INTEGRATION=true run_agent "$BIN_DIR/agent-stack" codex native-mailbox
assert_contains "$LOG" "--internal-codex-mailbox-launch"
assert_contains "$LOG" "$MAILBOX_DIR/codex-mailbox-watcher.mjs"
assert_contains "$LOG" "codex:native-mailbox"
assert_contains "$LOG" "set-option -t codex-native-mailbox @agent_stack_native_codex_mailbox true"
assert_contains "$LOG" "false false"
assert_not_contains "$LOG" "--dangerously-bypass-approvals-and-sandbox"
assert_not_contains "$AUX_LOG" "mailbox|codex:native-mailbox"

: >"$LOG"
: >"$AUX_LOG"
MAILBOX_INTEGRATION=true \
  run_agent_without_tmux_with_pty "$BIN_DIR/agent-stack" codex native-mailbox
assert_contains "$LOG" "attach"
assert_not_contains "$AUX_LOG" "mailbox|codex:native-mailbox"

reset_tmux
printf '%s\n' "$CODEX_BASE/agent-legacy-native-mailbox" \
  >"$STATE_DIR/sessions/codex-legacy-native-mailbox"
MAILBOX_INTEGRATION=true \
  run_agent "$BIN_DIR/agent-stack" codex legacy-native-mailbox
for _ in 1 2 3 4 5 6 7 8 9 10; do
  grep -Fq "mailbox|codex:legacy-native-mailbox" "$AUX_LOG" 2>/dev/null && break
  sleep 0.1
done
assert_contains "$AUX_LOG" "mailbox|codex:legacy-native-mailbox"

reset_tmux
mkdir -p "$HOME_DIR/.codex/sessions/2026/11/04"
printf '{"type":"session_meta","payload":{"cwd":"%s"}}\n' \
  "$CODEX_BASE/agent-native-resume" \
  > "$HOME_DIR/.codex/sessions/2026/11/04/native-resume.jsonl"
MAILBOX_INTEGRATION=true ALLOW_ALL=true \
  run_agent "$BIN_DIR/agent-stack" codex native-resume
assert_contains "$LOG" "--internal-codex-mailbox-launch"
assert_contains "$LOG" "true true"
assert_not_contains "$LOG" "--dangerously-bypass-approvals-and-sandbox"

cp "$BIN_DIR/codex" "$BIN_DIR/codex-supported"
printf '#!/usr/bin/env bash\nexit 0\n' >"$BIN_DIR/codex"
chmod +x "$BIN_DIR/codex"
reset_tmux
MAILBOX_INTEGRATION=true run_agent "$BIN_DIR/agent-stack" codex unsupported-native \
  >"$TMP/stdout" 2>"$TMP/stderr"
assert_not_contains "$LOG" "--internal-codex-mailbox-launch"
assert_contains "$TMP/stderr" "Upgrade Codex"
assert_contains "$TMP/stderr" "guarded tmux fallback"
mv "$BIN_DIR/codex-supported" "$BIN_DIR/codex"

reset_tmux
rm "$MAILBOX_DIR/claude-mailbox-watcher.mjs"
MAILBOX_INTEGRATION=true run_agent "$BIN_DIR/agent-stack" claude fallback \
  >"$TMP/stdout" 2>"$TMP/stderr"
assert_not_contains "$LOG" "--settings"
assert_contains "$TMP/stderr" "using the guarded tmux fallback"
printf '// Test fixture.\n' >"$MAILBOX_DIR/claude-mailbox-watcher.mjs"

reset_tmux
CUSTOM_SKILLS_ROOT="$TMP/custom-skills"
CUSTOM_MAILBOX_DIR="$CUSTOM_SKILLS_ROOT/skills/mailbox/scripts"
mkdir -p "$CUSTOM_MAILBOX_DIR" "$CUSTOM_SKILLS_ROOT/extensions/session-control"
printf '// Test fixture.\n' >"$CUSTOM_SKILLS_ROOT/extensions/session-control/diagnostics.mjs"
cp "$MAILBOX_DIR/mailbox-poke.sh" "$CUSTOM_MAILBOX_DIR/mailbox-poke.sh"
MAILBOX_INTEGRATION=true MAILBOX_SCRIPTS_DIR="$CUSTOM_MAILBOX_DIR" \
  run_agent "$BIN_DIR/agent-stack" claude incomplete-candidate \
  >"$TMP/stdout" 2>"$TMP/stderr"
assert_not_contains "$LOG" "--settings"
assert_contains "$TMP/stderr" "using the guarded tmux fallback"

reset_tmux
EMPTY_MAILBOX_DIR="$TMP/empty-mailbox"
mkdir -p "$EMPTY_MAILBOX_DIR"
MAILBOX_INTEGRATION=true MAILBOX_SCRIPTS_DIR="$EMPTY_MAILBOX_DIR" \
  run_agent "$BIN_DIR/agent-stack" claude pending-only \
  >"$TMP/stdout" 2>"$TMP/stderr"
assert_not_contains "$LOG" "--settings"
assert_contains "$TMP/stderr" "mailbox envelopes will remain pending"

reset_tmux
for file in claude-mailbox-hook.mjs claude-mailbox-adapter.mjs \
  claude-mailbox-watcher.mjs mailbox-core.mjs; do
  cp "$MAILBOX_DIR/$file" "$CUSTOM_MAILBOX_DIR/$file"
done
MAILBOX_INTEGRATION=true MAILBOX_SCRIPTS_DIR="$CUSTOM_MAILBOX_DIR" \
  run_agent "$BIN_DIR/agent-stack" claude custom-mailbox
assert_contains "$LOG" "$CUSTOM_MAILBOX_DIR/claude-mailbox-hook.mjs"

reset_tmux
LEGACY_MAILBOX_DIR="$TMP/legacy-mailbox"
mkdir -p "$LEGACY_MAILBOX_DIR"
cat >"$LEGACY_MAILBOX_DIR/mailbox-poke.sh" <<'MAILBOX'
#!/usr/bin/env bash
printf 'legacy-mailbox|%s\n' "$*" >> "$FAKE_AUX_LOG"
MAILBOX
chmod +x "$LEGACY_MAILBOX_DIR/mailbox-poke.sh"
MAILBOX_INTEGRATION=true MAILBOX_SCRIPTS_DIR="$LEGACY_MAILBOX_DIR" \
  run_agent "$BIN_DIR/agent-stack" copilot legacy
for _ in 1 2 3 4 5 6 7 8 9 10; do
  grep -Fq "legacy-mailbox|legacy --wait" "$AUX_LOG" 2>/dev/null && break
  sleep 0.1
done
assert_contains "$AUX_LOG" "legacy-mailbox|legacy --wait"

reset_tmux
MAILBOX_INTEGRATION=true MAILBOX_SCRIPTS_DIR="$LEGACY_MAILBOX_DIR" \
  run_agent "$BIN_DIR/agent-stack" claude legacy-claude \
  >"$TMP/stdout" 2>"$TMP/stderr"
assert_not_contains "$TMP/stderr" "guarded tmux fallback"
assert_contains "$TMP/stderr" "mailbox envelopes will remain pending"

reset_tmux
INCOMPLETE_CODEX_DIR="$TMP/incomplete-codex"
mkdir -p "$INCOMPLETE_CODEX_DIR"
cp "$MAILBOX_DIR/mailbox-poke.sh" "$INCOMPLETE_CODEX_DIR/mailbox-poke.sh"
MAILBOX_INTEGRATION=true MAILBOX_SCRIPTS_DIR="$INCOMPLETE_CODEX_DIR" \
  run_agent "$BIN_DIR/agent-stack" codex codex-fallback \
  >"$TMP/stdout" 2>"$TMP/stderr"
assert_not_contains "$LOG" "--internal-codex-mailbox-launch"
assert_contains "$LOG" "MAILBOX_SELF_ADDRESS=codex:codex-fallback codex"
assert_contains "$TMP/stderr" "using the guarded tmux fallback"

reset_tmux
cat >"$BIN_DIR/python3" <<'PYTHON'
#!/usr/bin/env bash
exit 9
PYTHON
chmod +x "$BIN_DIR/python3"
MAILBOX_INTEGRATION=true run_agent "$BIN_DIR/agent-stack" claude python-fallback \
  >"$TMP/stdout" 2>"$TMP/stderr"
assert_not_contains "$LOG" "--settings"
assert_contains "$TMP/stderr" "settings could not be generated"
assert_contains "$TMP/stderr" "Using the guarded tmux fallback"
rm "$BIN_DIR/python3"

reset_tmux
mkdir -p "$HOME_DIR/.claude/projects/$(printf '%s' "$CLAUDE_BASE/agent-alpha" | sed 's|/|-|g')"
touch "$HOME_DIR/.claude/projects/$(printf '%s' "$CLAUDE_BASE/agent-alpha" | sed 's|/|-|g')/session.jsonl"
run_agent "$BIN_DIR/agent-stack" claude alpha
assert_contains "$LOG" "claude --continue"

reset_tmux
mkdir -p "$HOME_DIR/.codex/sessions/2026/08/02"
printf '{"type":"session_meta","payload":{"cwd":"%s"}}\n' \
  "$CODEX_BASE/agent-alpha" > "$HOME_DIR/.codex/sessions/2026/08/02/rollout.jsonl"
run_agent "$BIN_DIR/agent-stack" codex alpha
assert_contains "$LOG" "codex resume --last"

NATIVE_LOG="$TMP/native-codex.log"
NATIVE_SERVER_PID="$TMP/native-server.pid"
NATIVE_WATCHER_PID="$TMP/native-watcher.pid"
NATIVE_ENV_LOG="$TMP/native-env.log"
CANARY_TOKEN="synthetic-codex-capability-do-not-log"
cat >"$BIN_DIR/native-codex" <<'NATIVE_CODEX'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "app-server" ]; then
  printf 'server|%s|self=%s\n' "$*" "${MAILBOX_SELF_ADDRESS:-}" >>"$NATIVE_LOG"
  printf '%s\n' "$$" >"$NATIVE_SERVER_PID"
  trap 'exit 0' INT TERM HUP
  while :; do sleep 1; done
fi
printf 'tui|%s|token-set=%s\n' "$*" "${CODEX_AGENT_STACK_REMOTE_TOKEN:+true}" \
  >>"$NATIVE_LOG"
printf 'tui-scripts|%s\n' "${MAILBOX_SCRIPTS_DIR:-}" >>"$NATIVE_LOG"
exit 0
NATIVE_CODEX
chmod +x "$BIN_DIR/native-codex"

cat >"$BIN_DIR/native-node" <<'NATIVE_NODE'
#!/usr/bin/env bash
set -euo pipefail
printf 'watcher|%s|endpoint=%s|token-set=%s|launcher=%s|allow=%s\n' \
  "$*" "$CODEX_APP_SERVER_ENDPOINT" "${CODEX_APP_SERVER_TOKEN:+true}" \
  "$CODEX_LAUNCHER_PID" "$CODEX_ALLOW_ALL" >>"$NATIVE_LOG"
printf '%s\n' "$$" >"$NATIVE_WATCHER_PID"
trap 'exit 0' INT TERM HUP
while :; do sleep 1; done
NATIVE_NODE
chmod +x "$BIN_DIR/native-node"

cat >"$BIN_DIR/native-listener" <<'NATIVE_LISTENER'
#!/usr/bin/env bash
printf 'inspect-pid|%s\n' "$1" >>"$NATIVE_LOG"
case "${FAKE_LISTENER_MODE:-one}" in
  one) printf '127.0.0.1:43123\n' ;;
  multiple) printf '127.0.0.1:43123\n127.0.0.1:43124\n' ;;
  none) ;;
esac
NATIVE_LISTENER
chmod +x "$BIN_DIR/native-listener"

cat >"$BIN_DIR/native-token" <<NATIVE_TOKEN
#!/usr/bin/env bash
printf '%s' '$CANARY_TOKEN'
NATIVE_TOKEN
chmod +x "$BIN_DIR/native-token"

cat >"$BIN_DIR/env" <<'NATIVE_ENV'
#!/usr/bin/env bash
for argument in "$@"; do
  case "$argument" in
    CODEX_APP_SERVER_TOKEN=*|CODEX_AGENT_STACK_REMOTE_TOKEN=*)
      printf 'token-on-env-argv\n' >>"$NATIVE_ENV_LOG"
      ;;
  esac
done
exec /usr/bin/env "$@"
NATIVE_ENV
chmod +x "$BIN_DIR/env"
: >"$NATIVE_ENV_LOG"

run_native_launcher() {
  /usr/bin/env -u TMUX -u TMUX_PANE \
    PATH="$BIN_DIR:/usr/bin:/bin" \
    NATIVE_LOG="$NATIVE_LOG" \
    NATIVE_SERVER_PID="$NATIVE_SERVER_PID" \
    NATIVE_WATCHER_PID="$NATIVE_WATCHER_PID" \
    NATIVE_ENV_LOG="$NATIVE_ENV_LOG" \
    CODEX_LISTENER_INSPECTOR="$BIN_DIR/native-listener" \
    CODEX_TOKEN_GENERATOR="$BIN_DIR/native-token" \
    CODEX_LISTENER_ATTEMPTS=2 \
    CODEX_LISTENER_DELAY_SECONDS=0.01 \
    "$@"
}

: >"$NATIVE_LOG"
run_native_launcher "$WRAPPER" --internal-codex-mailbox-launch \
  "$BIN_DIR/native-codex" "$BIN_DIR/native-node" \
  "$MAILBOX_DIR/codex-mailbox-watcher.mjs" "$CODEX_BASE/agent-native" \
  codex:native false false >"$TMP/stdout" 2>"$TMP/stderr"
assert_contains "$NATIVE_LOG" \
  "server|app-server --listen ws://127.0.0.1:0 --ws-auth capability-token --ws-token-sha256"
assert_contains "$NATIVE_LOG" "|self=codex:native"
assert_contains "$NATIVE_LOG" "inspect-pid|$(cat "$NATIVE_SERVER_PID")"
assert_contains "$NATIVE_LOG" \
  "watcher|$MAILBOX_DIR/codex-mailbox-watcher.mjs|endpoint=ws://127.0.0.1:43123|token-set=true"
assert_contains "$NATIVE_LOG" \
  "tui|-c ephemeral=false --cd $CODEX_BASE/agent-native --remote ws://127.0.0.1:43123 --remote-auth-token-env CODEX_AGENT_STACK_REMOTE_TOKEN|token-set=true"
assert_contains "$NATIVE_LOG" "tui-scripts|$MAILBOX_DIR"
assert_not_contains "$NATIVE_LOG" "$CANARY_TOKEN"
assert_not_contains "$TMP/stdout" "$CANARY_TOKEN"
assert_not_contains "$TMP/stderr" "$CANARY_TOKEN"
assert_not_contains "$NATIVE_ENV_LOG" "token-on-env-argv"
! kill -0 "$(cat "$NATIVE_SERVER_PID")" 2>/dev/null
! kill -0 "$(cat "$NATIVE_WATCHER_PID")" 2>/dev/null

: >"$NATIVE_LOG"
run_native_launcher "$WRAPPER" --internal-codex-mailbox-launch \
  "$BIN_DIR/native-codex" "$BIN_DIR/native-node" \
  "$MAILBOX_DIR/codex-mailbox-watcher.mjs" "$CODEX_BASE/agent-native" \
  codex:native true true >"$TMP/stdout" 2>"$TMP/stderr"
assert_contains "$NATIVE_LOG" \
  "tui|resume --last --cd $CODEX_BASE/agent-native --remote ws://127.0.0.1:43123 --remote-auth-token-env CODEX_AGENT_STACK_REMOTE_TOKEN|token-set=true"
assert_contains "$NATIVE_LOG" "|allow=true"
assert_not_contains "$NATIVE_LOG" "$CANARY_TOKEN"
assert_not_contains "$NATIVE_ENV_LOG" "token-on-env-argv"

: >"$NATIVE_LOG"
assert_fails_with_native() {
  set +e
  FAKE_LISTENER_MODE=multiple run_native_launcher \
    "$WRAPPER" --internal-codex-mailbox-launch \
    "$BIN_DIR/native-codex" "$BIN_DIR/native-node" \
    "$MAILBOX_DIR/codex-mailbox-watcher.mjs" "$CODEX_BASE/agent-native" \
    codex:native false true >"$TMP/stdout" 2>"$TMP/stderr"
  status=$?
  set -e
  [ "$status" -eq 1 ] || {
    echo "expected ambiguous listener launch to fail, got $status" >&2
    exit 1
  }
}
assert_fails_with_native
assert_contains "$TMP/stderr" "listener ownership is ambiguous; no client started"
assert_not_contains "$NATIVE_LOG" "watcher|"
assert_not_contains "$NATIVE_LOG" "tui|"
assert_not_contains "$NATIVE_LOG" "$CANARY_TOKEN"
assert_not_contains "$NATIVE_ENV_LOG" "token-on-env-argv"
! kill -0 "$(cat "$NATIVE_SERVER_PID")" 2>/dev/null

: >"$NATIVE_ENV_LOG"
: >"$NATIVE_LOG"
set +e
FAKE_LISTENER_MODE=none run_native_launcher \
  "$WRAPPER" --internal-codex-mailbox-launch \
  "$BIN_DIR/native-codex" "$BIN_DIR/native-node" \
  "$MAILBOX_DIR/codex-mailbox-watcher.mjs" "$CODEX_BASE/agent-native" \
  codex:native false false >"$TMP/stdout" 2>"$TMP/stderr"
status=$?
set -e
[ "$status" -eq 1 ]
assert_contains "$TMP/stderr" "loopback listener was not proven; no client started"
assert_not_contains "$NATIVE_LOG" "watcher|"
assert_not_contains "$NATIVE_LOG" "tui|"
assert_not_contains "$NATIVE_LOG" "$CANARY_TOKEN"
assert_not_contains "$NATIVE_ENV_LOG" "token-on-env-argv"
! kill -0 "$(cat "$NATIVE_SERVER_PID")" 2>/dev/null
rm "$BIN_DIR/env"

reset_tmux
mkdir -p "$HOME_DIR/.grok/sessions/other-workspace/session-1"
printf '%s\n' "$GROK_BASE/agent-other" > "$HOME_DIR/.grok/sessions/other-workspace/.cwd"
printf '{}\n' > "$HOME_DIR/.grok/sessions/other-workspace/session-1/summary.json"
run_agent "$BIN_DIR/agent-stack" grok alpha
assert_not_contains "$LOG" "--continue"

reset_tmux
python3 - "$HOME_DIR/.grok/sessions" "$GROK_BASE/agent-alpha" <<'PY'
import os
import sys
import urllib.parse

root, cwd = sys.argv[1:]
session = os.path.join(root, urllib.parse.quote(cwd, safe=""), "session-1")
os.makedirs(session, exist_ok=True)
with open(os.path.join(session, "summary.json"), "w", encoding="utf-8") as stream:
    stream.write("{}\n")
PY
run_agent "$BIN_DIR/agent-stack" grok alpha
assert_contains "$LOG" "grok --continue"

reset_tmux
mkdir -p "$HOME_DIR/.grok/sessions/slug-hash/session-1"
printf '%s\n' "$GROK_BASE/agent-slug" > "$HOME_DIR/.grok/sessions/slug-hash/.cwd"
printf '{}\n' > "$HOME_DIR/.grok/sessions/slug-hash/session-1/summary.json"
run_agent "$BIN_DIR/agent-stack" grok slug
assert_contains "$LOG" "grok --continue"

reset_tmux
mkdir -p "$TMP/config/remote-agent-stack"
cat > "$TMP/config/remote-agent-stack/config" <<'EOF'
COPILOT_TASK_WAIT_TIMEOUT_SECONDS="1200"
EOF
run_agent "$BIN_DIR/agent-stack" copilot legacy-timeout
assert_contains "$LOG" "env MAILBOX_SELF_ADDRESS=copilot:legacy-timeout copilot"
assert_not_contains "$LOG" "COPILOT_TASK_WAIT_TIMEOUT_SECONDS"
rm -f "$TMP/config/remote-agent-stack/config"

for backend in copilot claude codex grok agy; do
  reset_tmux
  ALLOW_ALL=true run_agent "$BIN_DIR/agent-stack" "$backend" permissions
  case "$backend" in
    copilot) flag="--allow-all" ;;
    claude) flag="--dangerously-skip-permissions" ;;
    codex) flag="--dangerously-bypass-approvals-and-sandbox" ;;
    grok) flag="--permission-mode bypassPermissions" ;;
    agy) flag="--dangerously-skip-permissions" ;;
  esac
  assert_contains "$LOG" "$flag"
done

# Antigravity CLI (agy) launcher alias, mailbox env, and workspace-scoped resume
reset_tmux
run_agent "$BIN_DIR/agy-agent" alpha
assert_contains "$LOG" "new-session|agy-alpha|$AGY_BASE/agent-alpha|-d -s agy-alpha -c $AGY_BASE/agent-alpha"
assert_contains "$LOG" "MAILBOX_SELF_ADDRESS=agy:alpha AGY_AGENT_STACK=1 agy"
assert_not_contains "$LOG" "--conversation"

reset_tmux
AGY_WS_KEY="$("$PYTHON3_BIN" -c 'import hashlib, os, sys; print(hashlib.sha256(os.path.realpath(sys.argv[1]).encode("utf-8")).hexdigest()[:32])' "$AGY_BASE/agent-alpha")"
mkdir -p "$TMP/state/remote-agent-stack/agy-sessions" "$HOME_DIR/.gemini/antigravity-cli/brain/conv-agy-123"
printf '{"version":1,"conversationId":"conv-agy-123","cwd":"%s"}\n' "$AGY_BASE/agent-alpha" \
  > "$TMP/state/remote-agent-stack/agy-sessions/$AGY_WS_KEY.json"
run_agent "$BIN_DIR/agent-stack" agy alpha
assert_contains "$LOG" "agy --conversation conv-agy-123"

echo "agent wrapper tests passed"
