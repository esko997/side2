#!/usr/bin/env bash
# Install and enable the SIDE2 systemd --user services (`side2d.service` and
# companion `side2-ws.service` Phone Protocol v1 WebSocket bridge).
#
# Uses KillMode=process on `side2d.service` so `systemctl --user restart side2d`
# restarts ONLY `side2d daemon` (and linked `side2-ws.service`) and leaves every
# `side2d hold` terminal/agent PTY alive.
#
# Usage:
#   ./tools/install-service.sh              # install symlinks + enable units
#   ./tools/install-service.sh --switch     # stop any manual daemon & start/restart services
#   ./tools/install-service.sh --with-mcp   # also install MCP config for agy/claude/codex
#   ./tools/install-service.sh --no-ws      # skip installing/enabling side2-ws.service
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN_SRC="${SIDE2_BIN:-$REPO_DIR/dist/side2d}"
PREFIX_BIN="${PREFIX_BIN:-$HOME/.local/bin}"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT_PATH="$UNIT_DIR/side2d.service"
WS_UNIT_PATH="$UNIT_DIR/side2-ws.service"

DO_SWITCH=0
DO_MCP=0
DO_WS=1
for arg in "$@"; do
  case "$arg" in
    --switch|--restart) DO_SWITCH=1 ;;
    --with-mcp)         DO_MCP=1 ;;
    --no-ws)            DO_WS=0 ;;
    -h|--help)
      sed -n '2,12p' "$0"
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

if [ "$DO_WS" -eq 1 ]; then
  cat > "$WS_UNIT_PATH" <<'EOF'
[Unit]
Description=SIDE2 Phone WebSocket Bridge (Protocol v1)
After=side2d.service network-online.target
Wants=side2d.service
PartOf=side2d.service

[Service]
Type=simple
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
Environment=SIDE2_WS_PORT=8782
Environment=SIDE2_WS_OPTS=--fleet
EnvironmentFile=-%h/.config/side2/ws.env
ExecStart=/bin/sh -lc 'addr="${SIDE2_WS_LISTEN:-}"; if [ -z "$addr" ]; then ts=""; if command -v tailscale >/dev/null 2>&1; then for _ in 1 2 3 4 5 6 7 8 9 10; do ts="$(tailscale ip -4 2>/dev/null | head -n1)"; [ -n "$ts" ] && break; sleep 0.5; done; fi; addr="${ts:-127.0.0.1}:${SIDE2_WS_PORT:-8782}"; fi; exec "%h/.local/bin/side2ctl" ws-serve --listen "$addr" $SIDE2_WS_OPTS'
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target side2d.service
EOF
  echo "Wrote $WS_UNIT_PATH"
fi

systemctl --user daemon-reload
systemctl --user enable side2d.service
if [ "$DO_WS" -eq 1 ]; then
  systemctl --user enable side2-ws.service
fi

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
  if [ "$DO_WS" -eq 1 ]; then
    systemctl --user restart side2-ws.service
    sleep 0.3
    echo "WS bridge state: $(systemctl --user is-active side2-ws.service)"
    journalctl --user -u side2-ws.service -n 3 --no-pager -o cat 2>/dev/null | grep -E "listening|phone bridge" | tail -n 1 || true
  fi
fi
