#!/usr/bin/env bash
# Install and enable the SIDE2 systemd --user service (`side2d.service`).
#
# Uses KillMode=process so `systemctl --user restart side2d` restarts ONLY
# `side2d daemon` and leaves every `side2d hold` terminal/agent PTY alive.
#
# Usage:
#   ./tools/install-service.sh              # install symlinks + enable unit
#   ./tools/install-service.sh --switch     # stop any manual daemon & start/restart service
#   ./tools/install-service.sh --with-mcp   # also install MCP config for agy/claude/codex
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN_SRC="${SIDE2_BIN:-$REPO_DIR/dist/side2d}"
PREFIX_BIN="${PREFIX_BIN:-$HOME/.local/bin}"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT_PATH="$UNIT_DIR/side2d.service"

DO_SWITCH=0
DO_MCP=0
for arg in "$@"; do
  case "$arg" in
    --switch|--restart) DO_SWITCH=1 ;;
    --with-mcp)         DO_MCP=1 ;;
    -h|--help)
      sed -n '2,11p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

if [ ! -x "$BIN_SRC" ]; then
  echo "error: binary not found or not executable: $BIN_SRC" >&2
  echo "Build or rsync dist/side2d first, or set SIDE2_BIN=/path/to/side2d." >&2
  exit 1
fi

mkdir -p "$PREFIX_BIN" "$UNIT_DIR"
ln -sf "$BIN_SRC" "$PREFIX_BIN/side2d"
ln -sf "$BIN_SRC" "$PREFIX_BIN/side2ctl"
ln -sf "$BIN_SRC" "$PREFIX_BIN/side2"
echo "Symlinks updated in $PREFIX_BIN -> $BIN_SRC"

cat > "$UNIT_PATH" <<'EOF'
[Unit]
Description=SIDE2 Workspace Daemon
After=default.target

[Service]
Type=simple
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
Environment=SIDE2_DAEMON_OPTS=--allow-mcp-terminal-read
EnvironmentFile=-%h/.config/side2/daemon.env
ExecStart=/bin/sh -lc 'exec "%h/.local/bin/side2d" daemon $SIDE2_DAEMON_OPTS'
KillMode=process
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
EOF
echo "Wrote $UNIT_PATH"

systemctl --user daemon-reload
systemctl --user enable side2d.service

# Enable lingering so remote/headless hosts keep side2d running across logouts.
linger="$(loginctl show-user "$USER" -p Linger --value 2>/dev/null || true)"
if [ "$linger" != "yes" ]; then
  if loginctl enable-linger "$USER" 2>/dev/null; then
    echo "Enabled systemd user lingering for $USER"
  else
    echo "Note: could not auto-enable lingering (run 'loginctl enable-linger $USER' if needed)."
  fi
fi

if [ "$DO_MCP" -eq 1 ]; then
  for harness in agy claude codex; do
    "$PREFIX_BIN/side2ctl" mcp-install "$harness" >/dev/null 2>&1 && \
      echo "Installed MCP config for $harness" || true
  done
fi

if [ "$DO_SWITCH" -eq 1 ]; then
  # Find any non-systemd manual `side2d daemon` process (never touch `side2d hold`/`ui`/`connect`).
  svc_pid="$(systemctl --user show -p MainPID --value side2d.service 2>/dev/null || echo 0)"
  manual_pids=()
  while read -r pid cmd; do
    [ -n "$pid" ] || continue
    [ "$pid" = "$svc_pid" ] && continue
    # Match `side2d` with no subcommand or `side2d daemon ...` only (never `hold`, `ui`, `connect`, `mcp`).
    if [[ "$cmd" =~ (^|/)side2d([[:space:]]+daemon([[:space:]]|$)|[[:space:]]+--|$) ]]; then
      manual_pids+=("$pid")
    fi
  done < <(ps -eo pid=,args= -u "$USER")

  if [ "${#manual_pids[@]}" -gt 0 ]; then
    echo "Stopping manual side2d daemon PID(s): ${manual_pids[*]} (held terminals stay alive)"
    kill -TERM "${manual_pids[@]}" 2>/dev/null || true
    for _ in $(seq 1 50); do
      still=0
      for p in "${manual_pids[@]}"; do
        kill -0 "$p" 2>/dev/null && still=1
      done
      [ "$still" -eq 0 ] && break
      sleep 0.1
    done
  fi

  systemctl --user restart side2d.service
  for _ in $(seq 1 50); do
    if "$PREFIX_BIN/side2ctl" status >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done
  echo "Service state: $(systemctl --user is-active side2d.service)"
  "$PREFIX_BIN/side2ctl" status
fi
