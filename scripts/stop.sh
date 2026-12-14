#!/usr/bin/env bash
# Stop the lab: end the tmux session, QEMU and the console scripts, then confirm the ports are free.
# Add --container to also stop the build container (the source volume is kept).
set -euo pipefail

CONTAINER="${CONTAINER:-optee-dev}"
SESSION="${SESSION:-lab}"
NW_PORT=54320
SW_PORT=54321

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "docker not found."
docker info >/dev/null 2>&1 || die "Docker engine is not running."

if [ "$(docker container inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null || echo false)" != "true" ]; then
  log "container $CONTAINER is not running; nothing to stop"
  exit 0
fi

log "stopping tmux session, QEMU and console scripts"
docker exec -e SESSION="$SESSION" "$CONTAINER" bash -c '
  tmux kill-session -t "$SESSION" 2>/dev/null || true
  pkill -f "[q]emu-system" || true
  pkill -f "[s]oc_term.py" || true
  sleep 1
'

for p in "$NW_PORT" "$SW_PORT"; do
  if docker exec "$CONTAINER" nc -z 127.0.0.1 "$p"; then
    echo "port $p: busy"
  else
    echo "port $p: free"
  fi
done

if [ "${1:-}" = "--container" ]; then
  log "stopping container $CONTAINER (source volume is kept)"
  docker stop "$CONTAINER" >/dev/null
fi
