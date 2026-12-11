#!/usr/bin/env bash
# Atomically deploy dist/side2d + latest Lua to a remote host and restart side2d.service.
# Note: on Switchyard-managed hosts, run under `switchyard lease run <host> --scope "..." -- ...`.
#
# Usage:
#   ./tools/deploy-host.sh swatson@192.168.1.32 [remote_repo_dir]
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <user@host> [remote_repo_dir]" >&2
  exit 2
fi

TARGET="$1"
REMOTE_REPO="${2:-~/Repos/side2}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCAL_BIN="$REPO_DIR/dist/side2d"

if [ ! -x "$LOCAL_BIN" ]; then
  echo "error: local binary missing: $LOCAL_BIN" >&2
  exit 1
fi

echo "=== Syncing dist/side2d -> $TARGET:$REMOTE_REPO/dist/side2d ==="
rsync -a "$LOCAL_BIN" "$TARGET:$REMOTE_REPO/dist/side2d"

echo "=== Pulling main & switching side2d.service on $TARGET ==="
ssh "$TARGET" bash -s -- "$REMOTE_REPO" <<'EOF'
set -euo pipefail
REPO="${1/#\~/$HOME}"
cd "$REPO"
git pull --ff-only origin main
chmod +x ./tools/install-service.sh
./tools/install-service.sh --switch
EOF
