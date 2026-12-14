#!/usr/bin/env bash
# Build the OP-TEE QEMU v8 lab (TF-A + OP-TEE + U-Boot + Linux) inside a Docker container.
# Run on the Mac, from anywhere. Safe to re-run: every step is skipped when already done.
#
# Environment overrides (defaults in brackets):
#   IMAGE      Docker image name [qemu-trust-lab]
#   VOLUME     Docker volume holding the source tree [optee-src]
#   CONTAINER  long-lived build container [optee-dev]
#   OPTEE_TAG  OP-TEE manifest tag to pin [4.11.0]
#   JOBS       parallel make jobs for the main build [8]
set -euo pipefail

IMAGE="${IMAGE:-qemu-trust-lab}"
VOLUME="${VOLUME:-optee-src}"
CONTAINER="${CONTAINER:-optee-dev}"
OPTEE_TAG="${OPTEE_TAG:-4.11.0}"
JOBS="${JOBS:-8}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log()  { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

# Handle usage
usage() {
  cat <<EOF
Build the OP-TEE QEMU v8 lab inside a Docker container. Safe to re-run:
steps that are already done are skipped.

Usage:
  [VAR=value ...] scripts/build.sh [-h|--help]

Options:
  -h, --help   Show this help and exit

Environment variables (defaults in brackets):
  IMAGE        Docker image name [qemu-trust-lab]
  VOLUME       Docker volume holding the source tree [optee-src]
  CONTAINER    Long-lived build container [optee-dev]
  OPTEE_TAG    OP-TEE manifest tag to pin [4.11.0]
  JOBS         Parallel make jobs for the main build [8]

Examples:
  scripts/build.sh
  JOBS=4 scripts/build.sh
  VOLUME=optee-src-test CONTAINER=optee-test scripts/build.sh
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") ;; #no arguments, continue
  *) die "unknown argument: $1. Run with -h for help." ;;
esac

# Run a command inside the container, in a given directory.
dexec() { docker exec -w "$1" "$CONTAINER" bash -c "$2"; }

command -v docker >/dev/null 2>&1 || die "docker not found. Install Docker Desktop."
docker info >/dev/null 2>&1 || die "Docker engine is not running. Start Docker Desktop and retry."

mem_bytes="$(docker info --format '{{.MemTotal}}')"
if [ "$mem_bytes" -lt 10737418240 ]; then
  warn "Docker VM has under 10 GiB of memory. The build was tested with 15.6 GiB. If you see 'Killed', lower JOBS (for example JOBS=4) or raise memory in Docker Desktop."
fi

# 1. Image
if docker image inspect "$IMAGE" >/dev/null 2>&1; then
  log "image $IMAGE exists"
else
  log "building image $IMAGE"
  docker build --platform linux/arm64 -t "$IMAGE" -f "$ROOT/docker/Dockerfile" "$ROOT/docker"
fi

# 2. Volume (the source tree lives here, on the VM's Linux filesystem)
if docker volume inspect "$VOLUME" >/dev/null 2>&1; then
  log "volume $VOLUME exists"
else
  log "creating volume $VOLUME"
  docker volume create "$VOLUME" >/dev/null
fi

# 3. Container (long-lived, so docker exec can reuse it)
if ! docker container inspect "$CONTAINER" >/dev/null 2>&1; then
  log "creating container $CONTAINER"
  docker run -dit --name "$CONTAINER" --platform linux/arm64 -v "$VOLUME":/optee "$IMAGE" bash >/dev/null
elif [ "$(docker container inspect -f '{{.State.Running}}' "$CONTAINER")" != "true" ]; then
  log "starting container $CONTAINER"
  docker start "$CONTAINER" >/dev/null
fi
sleep 1
[ "$(docker container inspect -f '{{.State.Running}}' "$CONTAINER")" = "true" ] \
  || die "container $CONTAINER is not running. Inspect with: docker logs $CONTAINER (or remove it with: docker rm $CONTAINER)"

# 4. Source (repo init + sync), skipped if the tree already exists
if dexec /optee '[ -d .repo ]'; then
  log "source tree present (/optee/.repo exists); skipping repo init and sync"
else
  log "repo init (tag $OPTEE_TAG)"
  dexec /optee "repo init -u https://github.com/OP-TEE/manifest.git -m qemu_v8.xml -b $OPTEE_TAG"
  log "repo sync (this downloads a few GB)"
  dexec /optee "repo sync -j8"
fi

# 5. Toolchains (downloads only, nothing is compiled)
if dexec /optee '[ -d toolchains/aarch64/bin ]'; then
  log "toolchains present; skipping"
else
  log "downloading toolchains"
  dexec /optee/build "make -j3 toolchains"
fi

# 6. Main build (incremental, so a re-run is quick)
log "building with -j$JOBS (log: /optee/build.log inside the container)"
dexec /optee/build "set -o pipefail; time make -j$JOBS 2>&1 | tee /optee/build.log"

# 7. Check the artifacts
missing=0
for f in bl1.bin bl2.bin bl31.bin bl32.bin bl33.bin Image rootfs.cpio.gz; do
  if ! dexec /optee/out/bin "[ -e $f ]"; then
    warn "missing /optee/out/bin/$f"
    missing=1
  fi
done
[ "$missing" -eq 0 ] || die "build finished but expected images are missing; see /optee/build.log"

log "build OK. Boot it with: scripts/run.sh"
