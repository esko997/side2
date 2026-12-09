# SIDE2 — Phased Implementation Plan

*Companion to [SPEC.md](./SPEC.md) — 2026-12-09.*

This plan sequences SIDE2 as an **end-to-end thin vertical slice first** (proving the daemon/client split, `libghostty-vt`, Vulkan rendering, LuaJIT panes, and the rebuild-and-reattach north-star test early), then layers on shader juice, multi-OS-window, the daily-driver modal editor, scriptable MCP, official agent hooks, and the native Kotlin/Compose Android companion.

---

## 0. Toolchain & Environment Baseline (`steam-machine`)

Observed on `steam-machine` on 2026-12-09:
- **Already installed:** `clang++`, `g++`, `lld`, `make`, `pkg-config`, `vulkan` (1.4.363), `sdl3` (3.4.20), `freetype2` (26.7.20), `harfbuzz` (15.2.0), `luajit` (2.1), `shaderc` (2026.4.1, `glslc`, `glslangValidator`).
- **Packages to install before Phase 0:**
  - `cmake`, `ninja` (fast incremental C++20 builds)
  - `vulkan-headers` (`/usr/include/vulkan/vulkan.h`)
  - `zig` (required by Ghostty's CMake wrapper to build `ghostty-vt-static`; no Zig code written by SIDE2)
  - Optional quality-of-life: `ccache` or `mold` for sub-3-second rebuilds.
- **Fetched/vendored via CMake `FetchContent` (pinned tags/commits):**
  - `ghostty` (`v1.4.0`, commit `83fb95624b0439ee660c2679b43b38c8b63769cd`, `ghostty-vt-static` target for `libghostty-vt`; support `FETCHCONTENT_SOURCE_DIR_GHOSTTY` for offline reuse + `DOWNLOAD_EXTRACT_TIMESTAMP TRUE`)
  - `Vulkan-Headers` (pinned `1.4.x` fallback when `/usr/include/vulkan/vulkan.h` is not installed system-wide) + `volk` + `VulkanMemoryAllocator`
  - `tree-sitter` (core C runtime + initial language grammars: C++, Lua, Kotlin, JSON, Markdown, Bash)
  - Lightweight JSON/WebSocket libs (e.g., `nlohmann/json` or `yyjson` + minimal WebSocket server—selected in Phase 3/4).
- **Portable bootstrap tools in `.tools/` (verified in Phase 0):** CMake `3.31.6`, Ninja `1.12.1`, Zig `0.17.0` (exact pin for Ghostty v1.4.0). If `steam-machine` has < 8 GiB `MemAvailable` and `agent-heavy` defers (exit 75), offload builds to `chungus2` under a Switchyard compute lease.

---

## 1. Proposed Repository Structure

```text
side2/
├── CMakeLists.txt
├── SPEC.md
├── IMPLEMENTATION_PLAN.md
├── shared/                # Wire protocol (daemon ↔ client ↔ hook), IDs, ring buffers, logging
├── daemon/                # side2d: PTYs, libghostty-vt, buffers, Tree-sitter, LSP, MCP, WS API, Daemon LuaJIT
├── client/                # side2: SDL3 multi-window, Vulkan 2D/shader engine, FreeType/HarfBuzz, UI LuaJIT
├── hook/                  # side2-hook: tiny fast binary invoked by official claude/codex/agy hooks
├── lua/
│   ├── ui/                # Built-in panes (terminal, editor, timeline, picker, diff review), modal keymaps
│   └── daemon/            # Built-in MCP extensions, hook normalizers, phone card builders
├── shaders/               # Core SDF/text/cell GLSL shaders + optional juice shaders (crt.frag, cursor.frag)
├── android/               # side2-android: Kotlin + Jetpack Compose companion app (Gradle project)
└── tests/                 # Unit tests (buffer/revisions/epoch guards) + headless daemon/IPC integration tests
```

---

## 2. Phase 0 — Feasibility Spikes *(Completed 2026-12-09)*

1. **Spike 0A — `libghostty-vt` CMake + C++20 Smoke (`spikes/phase0-vt/`): PASSED.**
   - Ghostty `v1.4.0` (`83fb95624b0439ee660c2679b43b38c8b63769cd`) + Zig `0.17.0` built statically (`libghostty-vt.a`, 21.6 MB) under `agent-heavy` on leased `chungus2` (peak 2.73 GiB; clean 128.9 s; C++ incremental recompile/relink/run **0.421 s**).
   - Real `openpty()` smoke passed on both `chungus2` and `steam-machine`: SGR/RGB/palette/UTF-8/wide cells, dirty-row iteration + `ghostty_render_state_clean` + alternate screen restore, scrollback history reads, and native callbacks for OSC 133 (`A/B/C/D;0`), OSC 9, and standalone BEL. Also confirmed `ghostty_key_encoder_*` is exported.
2. **Spike 0B — Official Harness Hooks (`spikes/phase0-hooks/`): DOCUMENTARY CONTRACT COMPLETE + CLAUDE STARTUP VERIFIED.**
   - Verified installed versions: `claude 2.1.340`, `codex-cli 0.175.0`, `agy 1.5.27`.
   - Empirically verified offline `claude --init-only` `Setup` & `SessionStart` hooks propagate `SIDE2_SESSION_ID` in Bubblewrap isolation; verified 5 synthetic logger cases.
   - Identified critical design constraints folded into `SPEC.md §7`: actionable 1-tap cards require an atomic single-resolver path (SIDE2-MCP first; native hooks start informational + 1-tap terminal); Codex async `PostToolUse` marks publication not answer; Claude `PermissionRequest` omits `tool_use_id`; Antigravity `1.5.27` `PreToolUse` `allow` doc conflict must be verified in a separately authorized interactive test before registering a passive observer.
   - **Deferred interactive gate (to Phase 4):** Live interactive capture of permission request, synchronous/async question, desktop answer, Escape/denial, repeated identical prompts, and disconnect across authorized sessions of `claude`, `codex`, and `agy`.

---

## 3. Phase 1 — Thin Vertical Slice (The Rebuild-and-Reattach Proof)

Build the smallest real end-to-end system across `side2d` and `side2`:

- **`shared/`:** Framed binary/length-prefixed IPC over Unix domain socket (`~/.local/state/side2/side2d.sock`), canonical `(daemon_id, session_id, buffer_id)` types.
- **`daemon/` (`side2d`):**
  - Spawn and manage PTYs (`forkpty`, `epoll`), inject `SIDE2_SESSION_ID` + `SIDE2_SOCKET`.
  - Feed PTY bytes into `libghostty-vt`; broadcast dirty row updates to attached clients.
  - Hold one or more in-memory text buffers with `buffer_rev`, simple edits, cursor state, and an append-only local recovery journal.
  - Persist minimal workspace layout snapshot on change.
- **`client/` (`side2`):**
  - Single `SDL3` + Vulkan window (`volk`, `VMA`).
  - `FreeType` + `HarfBuzz` monospace glyph atlas + batched Vulkan shader for solid/rounded rects and text/terminal cells.
  - Minimal embedded **UI LuaJIT** runtime that lays out a split containing one `ctx:terminal(...)` and one `ctx:editor(...)`, plus a reload keybinding (`Ctrl+Shift+R`).

**Phase 1 Exit Gate (North-Star Test):**
1. Launch `side2d` and `side2`.
2. Start an interactive agent session (or prompt-waiting process) in the SIDE2 terminal pane and type unsaved edits into the SIDE2 editor pane.
3. Modify a C++ string/color in `client/`, run `ninja` inside SIDE2's own terminal pane, close `side2`, and launch the rebuilt `side2`.
4. Confirm: reconnect < 200 ms, agent prompt is still live and answerable, unsaved buffer and cursor position are restored exactly.

---

## 4. Phase 2 — Programmable GUI, Multi-OS-Window & Shader Juice

Make the desktop environment genuinely fun to live-hack and visually expressive:

- **Stateful Hot-Reloadable UI Panes (UI LuaJIT):**
  - Persistent per-pane `state` table across script reloads, clean error boundary overlay on Lua errors.
  - Complete immediate-mode `ctx` API: text measurement, SDF rounded rects/borders/shadows/gradients/lines, clip stack, hit targets, mouse/wheel/keyboard routing, native `ctx:terminal` & `ctx:editor` embedding.
  - Build the first real custom Lua pane: **Session Timeline Pane** (marks per session, click to switch terminal below, reload script without dropping sessions).
- **First-Class Shader Juice (`shaderc`):**
  - Offscreen per-pane and full-window `VkImage` render targets with previous-frame history texture support.
  - Live GLSL → SPIR-V compilation + file watcher (keeps last valid pipeline on compile error).
  - Expose `ctx:push_shader(path, uniforms)` to LuaJIT; ship starter `crt.frag` (curvature, scanlines, subtle bloom/phosphor) and smooth cursor trail shader.
  - Verify dirty-driven idle sleep (~0% GPU when no animations or events are active).
- **Multi-OS-Window (Day One Architecture):**
  - Extend `side2` to manage N `SDL3` windows sharing one `VkDevice`, glyph atlas, and UI LuaJIT runtime.
  - Support spawning/tearing off any pane or workspace into a new OS window (persisted in `side2d`'s layout snapshot).
- **Deeply Scriptable Terminal Overlays:**
  - Expose visible rows, bounded scrollback reads, and OSC-133 command blocks to UI LuaJIT.
  - Build starter Lua overlays: clickable `file:line` jump links, command-block exit-code badges, and quick copy/rerun actions.

**Phase 2 Exit Gate:** Reload a custom Lua pane + edit `crt.frag` live at 120 Hz across two OS windows with zero dropped terminals and ~0% idle GPU when animations pause.

---

## 5. Phase 3 — Daily-Driver Modal Editor & Scriptable MCP

Turn the minimal editor into Simon's real daily coding environment and wire deep agent collaboration:

- **Buffer Engine Upgrade:** Piece table/rope with fast line lookup, full undo/redo tree, large-file handling, and verified crash-journal recovery.
- **Modal Editing (LuaJIT Keymaps):** Vim/Helix-style default modal state machine (normal, insert, visual/select, command modes, motions, operators, registers) wired over core editor commands so any binding can be hacked live.
- **Tree-sitter & LSP (in `side2d`):**
  - Incremental Tree-sitter parsing for syntax highlighting and structural motions/text objects.
  - Async LSP client supporting diagnostics, go-to-definition, hover, references, and completions.
- **Fast Fuzzy Picker (LuaJIT pane + `side2d` index):** Files, ripgrep search, open buffers, LSP symbols, commands, and terminal sessions.
- **Inline Diff / Hunk Review & Disk Reconciliation:**
  - Revision-checked (`base_rev`) inline diff proposals with accept/reject/edit-hunk controls.
  - Filesystem watcher reconciling on-disk agent edits cleanly with clean vs. dirty buffers.
- **Daemon LuaJIT VM + Scriptable MCP Server:**
  - Built-in MCP tools covering all six v1 domains (buffer/selection diff proposals, live context/LSP/git, UI navigation, native structured questions, annotations/custom panels, permission-gated terminal inspection).
  - Hot-reloadable `side2.mcp.register_tool(...)` registry in Daemon LuaJIT with `tools/list_changed` emission.

**Phase 3 Exit Gate:** Dogfood editing SIDE2 itself in SIDE2, and run the **selection-vs-disk agent edit comparison experiment** (measuring tool calls, tokens/text exchanged, and human review effort).

---

## 6. Phase 4 — Official Agent Hooks & Native Android Companion

Bring the ToS-safe agent inbox and mobile terminal workflow online:

- **`side2-hook` & `side2d` Prompt State Machine:**
  - Installable official hook configs for `claude`, `codex`, and `agy` (plus generic OSC-9/BEL watcher for ordinary shells).
  - Daemon LuaJIT normalizers converting each harness's hook JSON into unified structured prompt cards.
  - Enforce `(daemon_id, session_id, prompt_id, prompt_epoch, vt_screen_digest)` stale-tap rejection and immediate desktop-answer cancellation.
- **`side2d` Phone WebSocket API:**
  - Authenticated WebSocket server reachable over LAN (`watson.lan`) and Tailscale.
  - Streams Agent Inbox updates, structured prompt cards, and compact `libghostty-vt` grid snapshots/diffs; handles card responses and terminal keystrokes.
  - Implements desktop-primary vs. opt-in phone-fit terminal sizing policy.
- **`side2-android` (Kotlin + Jetpack Compose):**
  - Paired connection flow (QR / manual Tailscale host + token).
  - **Agent Inbox + Large Tap-Target Prompt Cards** with haptic feedback and stale-card dismissal.
  - **1-Tap Live Terminal** with crisp monospace canvas rendering, scrollback, and a phone-ergonomic modifier/navigation/macro keybar (`Esc`, `Ctrl`, `Tab`, arrows, custom buttons).

**Phase 4 Exit Gate:**
1. **SIDE2-owned MCP 1-tap question (first actionable card):** Trigger a 3-option MCP question, confirm it renders simultaneously in desktop overlay and on Android over Tailscale, and prove all six safety cases: (a) 1-tap phone answer delivers once, (b) duplicate tap returns stored idempotent result, (c) desktop-first answer dismisses card and late phone tap returns `already_resolved`, (d) Escape/denial cancels cleanly, (e) client disconnect cancels/recovers cleanly, and (f) consecutive visually identical prompts never collide.
2. **Native harness cards (`claude`, `codex`, `agy`):** Verify informational prompt/attention cards appear promptly on Android with 1-tap jump into the live terminal; run the deferred interactive empirical probe per harness before enabling any native 1-tap answer adapter.

---

## 7. Phase 5 — Fleet Multi-Daemon, Background Push & Polish

- **Multi-Daemon Attachment:** Connect `side2` desktop and `side2-android` simultaneously to multiple `side2d` instances across the home fleet (`steam-machine`, `bazzite`, `chungus2`, `inspiron`) over Tailscale/SSH.
- **Optional Background Push Wake-Ups:** Self-hosted Android foreground service or `ntfy` / UnifiedPush wake alerts (with desktop-active suppression so the phone stays quiet while Simon is typing at the desk).
- **Performance & Profiling Pass:** Measure typing-to-photon latency, frame pacing under heavy PTY flood (`yes` / compile logs), and memory footprint.
- **Optional macOS / Metal Backend:** Implement `GfxBackend` over Metal/MoltenVK once Linux Vulkan is mature.

---

## 8. Immediate Next Action

Phase 0 is complete. Proceed to **Phase 1** in two clean, reviewable slices:
1. **Phase 1A (`delegate/astra2a.md`):** Root CMake build + `shared/` framed Unix-socket IPC protocol + `side2d` headless daemon (multi-PTY + `libghostty-vt` generation-tracked damage & OSC-133/OSC-9/BEL + revisioned buffers with recovery journal + layout snapshots + headless disconnect/reconnect proof).
2. **Phase 1B (`delegate/astra2b.md`):** `side2` SDL3/Vulkan client (`volk`/`VMA`/`FreeType`/`HarfBuzz` batched rects+text) + minimal UI LuaJIT split (`ctx:terminal` + `ctx:editor`) + live Lua reload + the full **rebuild-and-reattach north-star proof**.
