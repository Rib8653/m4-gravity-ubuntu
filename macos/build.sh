#!/bin/bash
# Build Ubuntu for the M4 Mac mini from macOS.
#
# The build itself runs in a native arm64 Linux container (Docker Desktop,
# OrbStack or Colima). The kernel needs a case-sensitive filesystem and
# GNU/ELF tools, and the image step needs dpkg, apt and chroot. All build
# state lives on a Docker volume (ext4, case-sensitive). Only the finished
# installer files are copied back to ./out/installer on your Mac.
#
#   macos/build.sh                   # everything: packages, image, installer
#   macos/build.sh --flavor kubuntu  # ubuntu (GNOME, default), kubuntu, server
#   macos/build.sh kernel mesa       # just some steps (Makefile targets)
#   macos/build.sh --shell           # a shell in the build container
#   macos/build.sh --clean           # delete the build volume (frees disk space)
#
# Then:  macos/serve.sh   and, on this Mac:
#        curl -fsSL http://localhost:8000/bootstrap-ubuntu.sh | sh
#
# Written for macOS's own /bin/bash 3.2: no mapfile, no associative arrays.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IMAGE="${GRAVITY_BUILDER_IMAGE:-gravity-ubuntu-builder}"
VOLUME="${GRAVITY_WORK_VOLUME:-gravity-ubuntu-work}"
FLAVOR="${FLAVOR:-ubuntu}"
BASE_URL="${BASE_URL:-http://localhost:8000}"
MODE=build
TARGETS=""

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --flavor)   FLAVOR="${2:?--flavor needs ubuntu, kubuntu or server}"; shift 2 ;;
        --flavor=*) FLAVOR="${1#*=}"; shift ;;
        --base-url)   BASE_URL="${2:?--base-url needs a URL}"; shift 2 ;;
        --base-url=*) BASE_URL="${1#*=}"; shift ;;
        --shell) MODE=shell; shift ;;
        --clean) MODE=clean; shift ;;
        -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) die "unknown option $1 (see --help)" ;;
        *)  TARGETS="$TARGETS $1"; shift ;;
    esac
done
case "$FLAVOR" in ubuntu|kubuntu|server) ;; *) die "--flavor must be ubuntu, kubuntu or server" ;; esac
TARGETS="${TARGETS:-all}"

# --------------------------------------------------------------- the host
[ "$(uname -s)" = Darwin ] || warn "this script is meant for macOS; on Linux use make directly (see README)"
if [ "$(uname -s)" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" != 1 ]; then
    warn "this is an Intel Mac: the build will run under emulation and be very slow"
fi

# ------------------------------------------------------ container runtime
RT="${GRAVITY_RUNTIME:-}"
if [ -z "$RT" ]; then
    for c in docker podman; do
        if command -v "$c" >/dev/null 2>&1 && "$c" info >/dev/null 2>&1; then RT="$c"; break; fi
    done
fi
if [ -z "$RT" ]; then
    cat >&2 <<'EOF'
error: no running Docker-compatible container runtime found.

Install and start one of these, then run this script again:
  * OrbStack        https://orbstack.dev            (light, recommended)
  * Docker Desktop  https://www.docker.com/products/docker-desktop/
  * Colima          brew install colima docker && colima start --cpu 8 --memory 12 --disk 150

Give it at least 8 GB of memory and 120 GB of disk: the kernel and Mesa
builds plus the desktop image need about 80 GB while building.
EOF
    exit 1
fi
say "Using $RT"

if [ "$MODE" = clean ]; then
    "$RT" volume rm "$VOLUME" && say "Deleted the build volume $VOLUME"
    exit 0
fi

# Resources of the Linux VM behind the runtime (Docker reports these).
if [ "$RT" = docker ]; then
    ncpu="$(docker info --format '{{.NCPU}}' 2>/dev/null || echo 0)"
    mem="$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)"
    mem_gb=$((mem / 1024 / 1024 / 1024))
    say "Build VM: $ncpu CPUs, ${mem_gb} GB memory"
    if [ "$mem_gb" -lt 7 ]; then
        warn "less than 8 GB of memory for containers; the kernel and Mesa builds may fail. Raise it in your runtime's settings."
    fi
fi

# ------------------------------------------------------------ builder image
if ! "$RT" image inspect "$IMAGE" >/dev/null 2>&1 || [ "${REBUILD_IMAGE:-0}" = 1 ]; then
    say "Building the build environment image ($IMAGE); this happens once"
    "$RT" build --platform linux/arm64 -t "$IMAGE" "$REPO/docker"
fi
"$RT" volume inspect "$VOLUME" >/dev/null 2>&1 || "$RT" volume create "$VOLUME" >/dev/null

tty_flags="-i"
[ -t 0 ] && [ -t 1 ] && tty_flags="-it"

# The repository is mounted at /src (macOS files, case-insensitive: fine for
# this repository). Sources, build trees, packages and images stay on the
# volume at /work, which is case-sensitive, as the Linux kernel tree requires.
run() {
    "$RT" run --rm $tty_flags --platform linux/arm64 --privileged \
        -v "$REPO:/src" -v "$VOLUME:/work" -w /src \
        -e WORK=/work -e OUT=/work/out \
        -e FLAVOR="$FLAVOR" -e FLAVORS="$FLAVOR" -e BASE_URL="$BASE_URL" \
        -e MESA_RESUME="${MESA_RESUME:-0}" \
        "$IMAGE" bash -c "git config --global --add safe.directory /src; $1"
}

if [ "$MODE" = shell ]; then
    say "Shell in the build container: the repository is /src, build state is /work"
    run "exec bash"
    exit 0
fi

say "Building:$TARGETS (flavor $FLAVOR, served from $BASE_URL)"
# Copy the results back after each run, even a partial one.
run "status=0; make $TARGETS || status=\$?
     if [ -d /work/out/installer ]; then
         rm -rf /src/out/installer && mkdir -p /src/out && cp -a /work/out/installer /src/out/
     fi
     for f in /work/out/*.config /work/out/mesa-not-installed.txt; do
         [ -e \"\$f\" ] && mkdir -p /src/out && cp \"\$f\" /src/out/
     done
     exit \$status"

if [ -f "$REPO/out/installer/installer_data.json" ]; then
    say "Done. Installer files are in $REPO/out/installer"
    say "Next: macos/serve.sh, then in another Terminal window:"
    say "  curl -fsSL $BASE_URL/bootstrap-ubuntu.sh | sh"
fi
