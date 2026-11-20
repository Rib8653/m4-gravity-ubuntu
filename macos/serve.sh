#!/bin/bash
# Serve ./out/installer on http://localhost:8000 for Gravity's installer.
# Keep this running until the installer has finished downloading.
# It runs Python in the build container, so nothing extra is needed on macOS.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IMAGE="${GRAVITY_BUILDER_IMAGE:-gravity-ubuntu-builder}"
PORT="${PORT:-8000}"
DIR="$REPO/out/installer"

[ -f "$DIR/installer_data.json" ] || { echo "error: no $DIR/installer_data.json; run macos/build.sh first" >&2; exit 1; }
RT="${GRAVITY_RUNTIME:-}"
if [ -z "$RT" ]; then
    for c in docker podman; do
        if command -v "$c" >/dev/null 2>&1 && "$c" info >/dev/null 2>&1; then RT="$c"; break; fi
    done
fi
[ -n "$RT" ] || { echo "error: start Docker Desktop, OrbStack or Colima first" >&2; exit 1; }

echo "Serving $DIR on http://localhost:$PORT (Ctrl-C to stop)."
echo "In another Terminal window, run:"
echo "  curl -fsSL http://localhost:$PORT/bootstrap-ubuntu.sh | sh"
exec "$RT" run --rm -i -p "127.0.0.1:$PORT:8000" -v "$DIR:/srv:ro" -w /srv \
    "$IMAGE" python3 -m http.server 8000
