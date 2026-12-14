#!/usr/bin/env bash
# Boot the lab: start QEMU inside tmux in the build container and attach to it.
# Run on the Mac, after scripts/build.sh. Stop with scripts/stop.sh.
#
# Why tmux: the build's console helper creates the normal-world and secure-world
# console windows only when the TMUX environment variable is set.
# Do not start your own `nc -l` listeners on the console ports; the helper's
# port check uses them up.
#
# Environment overrides (defaults in brackets):
#   CONTAINER  build container [optee-dev]
#   SESSION    tmux session name [lab]
set -euo pipefail

CONTAINER="${CONTAINER:-optee-dev}"
SESSION="${SESSION:-lab}"
NW_PORT=54320
SW_PORT=54321

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Handle usage
usage() {
  cat <<EOF
Boot the lab: start QEMU inside tmux in the build container and attach to it.
Run on the Mac, after scripts/build.sh. Stop with scripts/stop.sh.

Usage:
  [VAR=value ...] scripts/run.sh [-h|--help] [--no-attach]

Options:
  -h, --help   Show this help and exit
  --no-attach  Start the tmux session but do not attach to it

Environment variables (defaults in brackets):
  CONTAINER  build container [optee-dev]
  SESSION    tmux session name [lab]

Examples:
  scripts/run.sh
  scripts/run.sh --no-attach
  SESSION=crypto-session scripts/run.sh
  CONTAINER=optee-test scripts/run.sh
EOF
}

NO_ATTACH=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --no-attach) NO_ATTACH=1 ;; # for debugging, don't attach to tmux
    *) die "unknown argument: $1. Run with -h for help." ;;
  esac
  shift
done

if [[ ! "$SESSION" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  die "invalid session name: $SESSION. Only letters, digits, underscore and dash are allowed."
fi

command -v docker >/dev/null 2>&1 || die "docker not found."
docker info >/dev/null 2>&1 || die "Docker engine is not running. Start Docker Desktop and retry."
docker container inspect "$CONTAINER" >/dev/null 2>&1 || die "container $CONTAINER not found. Run scripts/build.sh first."
if [ "$(docker container inspect -f '{{.State.Running}}' "$CONTAINER")" != "true" ]; then
  log "starting container $CONTAINER"
  docker start "$CONTAINER" >/dev/null
  sleep 1
fi

dexec() { docker exec "$CONTAINER" bash -c "$1"; }

dexec '[ -e /optee/out/bin/bl1.bin ]' || die "no build output found. Run scripts/build.sh first."

if docker exec "$CONTAINER" tmux has-session -t "$SESSION" 2>/dev/null; then
  log "tmux session '$SESSION' already exists (stop it first with scripts/stop.sh to start fresh)"
else
  # Make sure no earlier QEMU or console script is holding the ports.
  if dexec "pgrep -f '[q]emu-system' >/dev/null"; then
    die "a QEMU process is already running outside tmux. Run scripts/stop.sh first."
  fi
  dexec "pkill -f '[s]oc_term.py' || true"
  sleep 1
  for p in "$NW_PORT" "$SW_PORT"; do
    if dexec "nc -z 127.0.0.1 $p"; then
      die "port $p is busy. Something else is listening. Run scripts/stop.sh and retry."
    fi
  done

  log "starting tmux session '$SESSION' and launching QEMU"
  docker exec -e SESSION="$SESSION" "$CONTAINER" bash -c '
    set -e
    tmux new-session -d -s "$SESSION" -n qemu
    tmux set -g history-limit 50000
    tmux set -g mouse on
    tmux set -g set-clipboard on
    tmux send-keys -t "$SESSION:qemu" "cd /optee/build && make run-only" Enter
  '
fi

if [ "$NO_ATTACH" -eq 0 ]; then 
  cat <<EOF

  Inside tmux:
    1. In the 'qemu' window, wait for the (qemu) prompt, type c and press Enter.
    2. Ctrl-b then w lists windows. The OPTEE_<n> window has two panes:
      normal world (port $NW_PORT, TF-A, U-Boot, Linux) and secure world (port $SW_PORT, OP-TEE).
    3. Log in as root in the normal-world pane, then run: xtest 4002
    Detach with Ctrl-b then d. Shut down with scripts/stop.sh.

EOF
  docker exec -it -e TERM="${TERM:-xterm-256color}" "$CONTAINER" tmux attach -t "$SESSION"
else
  log "not attaching to tmux session '$SESSION'."
  log "Use 'docker exec -it $CONTAINER tmux attach -t $SESSION' to attach later."
  log "In the 'qemu' window, wait for the (qemu) prompt, type c and press Enter."
fi
