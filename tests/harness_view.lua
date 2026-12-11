-- Harness chat view gate: transcript parsing for the three real on-disk formats
-- (Claude Code, Codex, Antigravity), O(delta) incremental tailing, transcript
-- path resolution, the polished view (toggle pill, collapsible tool cards,
-- scrolling + "Jump to latest", composer submit / history / paste), the
-- harness.toggle_view command + Alt+V binding, and Behavior settings persistence.
--
-- Two ways to run it:
--   luajit tests/harness_view.lua            (from the repo root; stub draw backend,
--                                             real lua/ui/runtime.lua + commands.lua)
--   desktop gate: side2 --ui tests/harness_view.lua --smoke-frames 40
--     (e.g. via tests/desktop_gate.py with SIDE2_NO_USER_CONFIG=1)
-- Nothing touches ~/.claude, ~/.codex, ~/.gemini or ~/.config/side2: resolution
-- uses a fake HOME under the gate/tmp dir and settings I/O is stubbed in memory.

local STUB = (side2 == nil)
local root = os.getenv("SIDE2_ROOT") or "."

---------------------------------------------------------------------------
-- stub backend (plain LuaJIT)
---------------------------------------------------------------------------
local stub = {timers = {}, info = {focus = "editor", session = 0, host = "local"}, drawn = {}}
if STUB then
    local function ulen(s) local _, n = tostring(s):gsub("[^\128-\191]", ""); return n end
    local clips = {{0, 0, 100000, 100000}}
    _G.SIDE2_UI_DIR = root .. "/lua/ui"
    _G.SIDE2_UI_PATH = root .. "/tests/harness_view.lua"
    _G.side2 = {
        draw = {
            rect = function() end, border = function() end, circle = function() end,
            line = function() end, shadow = function() end, gradient = function() end,
            text = function(x, y, s) stub.drawn[#stub.drawn + 1] = tostring(s) end,
            mono_text = function(x, y, s) stub.drawn[#stub.drawn + 1] = tostring(s) end,
            measure_text = function(s) return ulen(s) * 7, 16 end,
            measure_mono = function(s) return ulen(s) * 8, 16 end,
            clip = function() local c = clips[#clips]; return c[1], c[2], c[3], c[4], #clips end,
            push_clip = function(x, y, w, h) clips[#clips + 1] = {x, y, w, h} end,
            pop_clip = function() if #clips > 1 then clips[#clips] = nil end end,
            restore_clip = function(depth) while #clips > depth do clips[#clips] = nil end end,
            shader_scope = function() return 0 end, pop_shader = function() end, push_shader = function() end,
            request_animation_frame = function() end,
            terminal = function() end, editor = function() end,
        },
        system = {
            after = function(ms, fn) stub.timers[#stub.timers + 1] = fn end,
            set_cursor = function() end,
            cwd = function() return "/work/proj" end,
            get_font = function() return {family = "monospace", size = 14, ui_family = "sans-serif", ui_size = 13, ui_scale = 1.0} end,
            set_font = function() end,
        },
        window = {list = function() return {1} end},
        state = {
            info = function() return stub.info end,
            focus = function(f) if f then stub.info.focus = f end; return stub.info.focus end,
            terminal = function(id) stub.info.session = id; return id end,
            terminal_create = function() return 7 end,
        },
        spaces = {
            state = function() return {spaces = {}, tabs = {}} end,
            status = function() return {agent_state = "unknown"} end,
            tab_update = function() end,
        },
        terminal = {send = function() end},
        editor = {},
        clipboard = {get = function() return "" end, set = function(s) stub.clip = s end},
    }
    dofile(root .. "/lua/ui/runtime.lua")
end

local ui = side2.ui
local HT = ui.load("harness_transcript.lua")
local HV = ui.load("panes/harness_view.lua")

local tmp = os.getenv("SIDE2_GATE_DIR")
if not tmp or tmp == "" then tmp = os.tmpname() .. "_hv"; os.remove(tmp:sub(1, -4)) end
tmp = tmp .. "/hv"
local function sh(cmd) local rc = os.execute(cmd); assert(rc == 0 or rc == true, cmd) end
sh("rm -rf '" .. tmp .. "' && mkdir -p '" .. tmp .. "'")

local function write_file(p, s, mode)
    local f = assert(io.open(p, mode or "wb")); f:write(s); f:close()
end
local function mkdir(p) sh("mkdir -p '" .. p .. "'") end

---------------------------------------------------------------------------
-- real-format fixtures (field layout copied from live transcripts, synthetic content)
---------------------------------------------------------------------------
local CLAUDE = table.concat({
    [[{"type":"permission-mode","permissionMode":"auto","sessionId":"S1"}]],
    [[{"type":"api-request-blob","sessionId":"S1","hash":"h","message":{"role":"user","content":[{"type":"text","text":"SYSTEM PROMPT \"type\":\"user\""}]}}]],
    [[{"parentUuid":null,"isSidechain":false,"promptId":"p1","type":"user","message":{"role":"user","content":"Fix the build please"},"uuid":"u1","timestamp":"2026-12-10T04:12:04.137Z","permissionMode":"auto","userType":"external","entrypoint":"cli","cwd":"/work/proj","sessionId":"S1","version":"2.1.341","gitBranch":"main"}]],
    [[{"parentUuid":"u1","isSidechain":false,"promptId":"p1","type":"user","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: /x"}]},"isMeta":true,"uuid":"u2","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"u2","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_1","type":"message","role":"assistant","content":[{"type":"thinking","thinking":"Look at the Makefile first.","signature":"sig"}],"stop_reason":null,"usage":{"input_tokens":2}},"thinkingDurationMs":1500,"type":"assistant","uuid":"a1","timestamp":"2026-12-10T04:12:05Z","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"a1","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_1","type":"message","role":"assistant","content":[{"type":"text","text":"I'll run the build:\n```sh\nmake -j8\n```\nDone — ok 👋"}],"stop_reason":null},"type":"assistant","uuid":"a2","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"a2","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_1","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"make -j8","description":"Build"},"caller":{"type":"direct"}}],"stop_reason":"tool_use"},"type":"assistant","uuid":"a3","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"a3","isSidechain":false,"promptId":"p1","type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":"main.c:3: error: expected ';'","is_error":true}]},"uuid":"u3","toolUseResult":{"stdout":""},"sourceToolAssistantUUID":"a3","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"a3","isSidechain":true,"message":{"model":"claude-haiku-5-5","role":"assistant","content":[{"type":"text","text":"SIDECHAIN SHOULD NOT SHOW"}]},"type":"assistant","uuid":"sc1","sessionId":"S1"}]],
    [[{"parentUuid":"u3","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_2","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_2","name":"Read","input":{"file_path":"/work/proj/main.c"}}],"stop_reason":"tool_use"},"type":"assistant","uuid":"a4","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"a4","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_2","type":"tool_result","content":[{"type":"text","text":"1\tint main(void) {"}]}]},"uuid":"u4","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"u4","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_3","type":"message","role":"assistant","content":[{"type":"text","text":"Fixed the missing semicolon."}],"stop_reason":"end_turn"},"type":"assistant","uuid":"a5","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"a5","isSidechain":false,"type":"user","message":{"role":"user","content":"<command-name>/clear</command-name>\n            <command-message>clear</command-message>\n            <command-args></command-args>"},"uuid":"u5","cwd":"/work/proj","sessionId":"S1"}]],
    [[{"parentUuid":"u5","isSidechain":false,"type":"user","message":{"role":"user","content":"<local-command-caveat>Caveat: ignore</local-command-caveat>"},"uuid":"u6","sessionId":"S1"}]],
    [[{"type":"system","subtype":"stop_hook_summary","hookCount":1,"sessionId":"S1"}]],
    [[{"type":"last-prompt","lastPrompt":"Fix the build please","sessionId":"S1"}]],
}, "\n") .. "\n"

local CODEX = table.concat({
    [[{"timestamp":"2026-12-10T04:33:14.565Z","ordinal":0,"type":"session_meta","payload":{"account_scoped":true,"creator_user_id":"user-x","session_id":"019a-c0de","id":"019a-c0de","timestamp":"2026-12-10T04:32:39.867Z","cwd":"/work/proj","originator":"codex-tui","cli_version":"0.175.0","base_instructions":{"text":"You are Codex. \"type\":\"message\""}}}]],
    [[{"timestamp":"2026-12-10T04:33:14.566Z","ordinal":1,"type":"event_msg","payload":{"type":"task_started","turn_id":"t1","model_context_window":475000}}]],
    [[{"timestamp":"2026-12-10T04:33:14.821Z","ordinal":3,"type":"response_item","payload":{"type":"message","id":"msg_d","role":"developer","content":[{"type":"input_text","text":"DEVELOPER INSTRUCTIONS"}]}}]],
    [[{"timestamp":"2026-12-10T04:33:14.821Z","ordinal":7,"type":"response_item","payload":{"type":"message","id":"msg_a","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions\n\n<INSTRUCTIONS>\nbe nice\n</INSTRUCTIONS>"}]}}]],
    [[{"timestamp":"2026-12-10T04:33:14.821Z","ordinal":8,"type":"response_item","payload":{"type":"message","id":"msg_e","role":"user","content":[{"type":"input_text","text":"<environment_context>\n  <cwd>/work/proj</cwd>\n</environment_context>"}]}}]],
    [[{"timestamp":"2026-12-10T04:33:14.826Z","ordinal":9,"type":"turn_context","payload":{"turn_id":"t1","cwd":"/work/proj","approval_policy":"never","model":"gpt-6.2-sol","summary":"none"}}]],
    [[{"timestamp":"2026-12-10T04:33:14.935Z","ordinal":12,"type":"event_msg","payload":{"type":"item_completed","thread_id":"th","turn_id":"t1","item":{"type":"UserMessage","id":"um","content":[{"type":"text","text":"Add a test","text_elements":[]}]}}}]],
    [[{"timestamp":"2026-12-10T04:33:14.936Z","ordinal":13,"type":"response_item","payload":{"type":"message","id":"msg_u","role":"user","content":[{"type":"input_text","text":"Add a test"}]}}]],
    [[{"timestamp":"2026-12-10T04:33:15.000Z","ordinal":14,"type":"response_item","payload":{"type":"reasoning","id":"rs_1","summary":[],"encrypted_content":"gAAAA"}}]],
    [[{"timestamp":"2026-12-10T04:33:16.787Z","ordinal":15,"type":"response_item","payload":{"type":"message","status":"completed","id":"msg_c","role":"assistant","content":[{"type":"output_text","text":"Looking at the tests.","annotations":[],"logprobs":[]}],"phase":"commentary"}}]],
    [[{"timestamp":"2026-12-10T04:33:18.193Z","ordinal":16,"type":"response_item","payload":{"type":"function_call","id":"fc_1","name":"exec_command","arguments":"{\"cmd\":\"ls tests\",\"workdir\":\"/work/proj\"}","call_id":"call_A"}}]],
    [[{"timestamp":"2026-12-10T04:33:18.208Z","ordinal":17,"type":"token_usage_record","payload":{"thread_id":"th","usage":{"input_tokens":1}}}]],
    [[{"timestamp":"2026-12-10T04:33:18.381Z","ordinal":18,"type":"response_item","payload":{"type":"function_call_output","id":"fco_1","call_id":"call_A","output":"Chunk ID: c1\nWall time: 0.1 seconds\nProcess exited with code 0\nOutput:\na_test.lua\n"}}]],
    [[{"timestamp":"2026-12-10T04:33:19.000Z","ordinal":19,"type":"response_item","payload":{"type":"custom_tool_call","id":"ctc_1","status":"completed","call_id":"call_B","name":"apply_patch","input":"*** Begin Patch\n*** Add File: tests/b_test.lua\n+assert(true)\n*** End Patch\n"}}]],
    [[{"timestamp":"2026-12-10T04:33:19.100Z","ordinal":20,"type":"response_item","payload":{"type":"custom_tool_call_output","id":"ctco_1","call_id":"call_B","output":[{"type":"input_text","text":"Success. Updated the following files:\nA tests/b_test.lua\n"}]}}]],
    [[{"timestamp":"2026-12-10T04:33:20.000Z","ordinal":21,"type":"response_item","payload":{"type":"function_call","id":"fc_2","name":"exec_command","arguments":"{\"cmd\":\"luajit tests/b_test.lua\"}","call_id":"call_C"}}]],
    [[{"timestamp":"2026-12-10T04:33:20.500Z","ordinal":22,"type":"response_item","payload":{"type":"function_call_output","id":"fco_2","call_id":"call_C","output":"Process exited with code 1\nOutput:\nassertion failed\n"}}]],
    [[{"timestamp":"2026-12-10T04:33:21.000Z","ordinal":23,"type":"response_item","payload":{"type":"reasoning","id":"rs_2","summary":[{"type":"summary_text","text":"**Checking** the failure"}],"encrypted_content":"gAAAA"}}]],
    [[{"timestamp":"2026-12-10T04:33:22.000Z","ordinal":24,"type":"response_item","payload":{"type":"message","id":"msg_f","role":"assistant","content":[{"type":"output_text","text":"Added tests/b_test.lua."}],"phase":"final_answer"}}]],
    [[{"timestamp":"2026-12-10T04:33:22.100Z","ordinal":25,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1}}}}]],
    [[{"timestamp":"2026-12-10T04:33:22.200Z","ordinal":26,"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":"Added tests/b_test.lua."}}]],
}, "\n") .. "\n"

local AGY = table.concat({
    [[{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-10T04:06:01Z","content":"<USER_REQUEST>\nPlease list the files\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-12-09T23:06:01-05:00.\n</ADDITIONAL_METADATA>"}]],
    [[{"step_index":1,"source":"SYSTEM","type":"CONVERSATION_HISTORY","status":"DONE","created_at":"2026-12-10T04:06:01Z"}]],
    [[{"step_index":2,"source":"SYSTEM","type":"EPHEMERAL_MESSAGE","status":"DONE","created_at":"2026-12-10T04:06:01Z","content":"<EPHEMERAL_MESSAGE>reminders</EPHEMERAL_MESSAGE>"}]],
    [[{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T04:06:01Z","model":"gemini-4-neon-high","input_tokens":22675,"cache_read_tokens":0,"output_tokens":451,"thinking":"Listing the directory first.\n\n","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"ls -la\"","Cwd":"\"/work/proj\"","WaitMsBeforeAsync":"5000","toolSummary":"\"List files\""}},{"name":"read_file","args":{"Path":"\"/work/proj/README.md\""}}]}]],
    [[{"step_index":5,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T04:06:06Z","content":"Created At: 2026-12-09T23:06:06-05:00\nCompleted At: 2026-12-09T23:06:07-05:00\nShowing lines 1-1 of 1\n1: # Readme"}]],
    [[{"step_index":4,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T04:06:06Z","content":"Created At: 2026-12-09T23:06:06-05:00\nCompleted At: 2026-12-09T23:06:07-05:00\nCommand exited with code 0.\n\nCommand output:\nREADME.md\r\nmain.c\r\n"}]],
    [[{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T04:06:08Z","model":"gemini-4-neon-high","tool_calls":[{"name":"schedule","args":{"DurationSeconds":"180"}}]}]],
    [[{"step_index":7,"source":"MODEL","type":"GENERIC","status":"RUNNING","created_at":"2026-12-10T04:06:09Z","content":"Created At: 2026-12-09T23:06:09-05:00\nTool is running as a background task"}]],
    [[{"step_index":8,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T04:08:55Z","content":"The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n[Message] timestamp=2026-12-10T04:08:55Z sender=system priority=MESSAGE_PRIORITY_LOW content=[Notice] Subagents were stopped.\n</SYSTEM_MESSAGE>"}]],
    [[{"step_index":9,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T04:09:20Z","model":"gemini-4-neon-high","tool_calls":[{"name":"call_mcp_tool","args":{"ServerName":"\"side2\"","ToolName":"\"side2_terminal_read\""}}]}]],
    [[{"step_index":10,"source":"MODEL","type":"GENERIC","status":"ERROR","error":"{\"error\":\"permission_denied\",\"message\":\"permission_denied\"}","created_at":"2026-12-10T04:09:22Z","content":"Created At: 2026-12-09T23:09:22-05:00\nCompleted At: 2026-12-09T23:09:26-05:00\nEncountered error in step execution: permission_denied"}]],
    [[{"step_index":11,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T04:09:30Z","model":"gemini-4-neon-high","input_tokens":6772,"output_tokens":1187,"content":"There are two files: `README.md` and `main.c`.","thinking":"Summarize."}]],
    [[{"step_index":12,"source":"SYSTEM","type":"CHECKPOINT","status":"DONE","created_at":"2026-12-11T03:40:24Z","content":"# Resuming from a compaction"}]],
}, "\n") .. "\n"

local function roles(entries)
    local out = {}
    for _, e in ipairs(entries) do out[#out + 1] = e.role .. (e.name and (":" .. e.name) or "") end
    return table.concat(out, ",")
end

---------------------------------------------------------------------------
-- pure checks
---------------------------------------------------------------------------
local function check_json()
    local v = assert(HT.json_decode('{"ok":true,"n":-42.5e1,"u":"a\\u0042\\n\\"x\\"\\ud83d\\udc4b","arr":[1,null,false,[]],"obj":{"k":"v"},"e":{}}'))
    assert(v.ok == true and v.n == -425 and v.u == 'aB\n"x"\240\159\145\139', "json scalars/escapes/surrogates")
    assert(v.arr[1] == 1 and v.arr[2] == nil and v.arr[3] == false and type(v.arr[4]) == "table", "json arrays")
    assert(v.obj.k == "v" and next(v.e) == nil, "json objects")
    assert(HT.json_decode('{"a":1') == nil and HT.json_decode('{"a":1} x') == nil and HT.json_decode("") == nil, "json errors")
end

local function check_claude()
    local entries, meta = HT.parse_text("claude", CLAUDE)
    assert(roles(entries) == "user,thinking,assistant,tool:Bash,tool:Read,assistant,meta", "claude roles: " .. roles(entries))
    assert(entries[1].text == "Fix the build please", "claude user text")
    assert(entries[2].text == "Look at the Makefile first." and entries[2].duration_ms == 1500, "claude thinking")
    assert(entries[3].text:find("```sh\nmake %-j8\n```", 1) and entries[3].text:find("Done \226\128\148 ok \240\159\145\139", 1, true), "claude assistant text + unicode")
    local bash = entries[4]
    assert(bash.summary == "make -j8" and bash.done and bash.is_error and bash.output:find("expected ';'", 1, true), "claude tool_use + error tool_result")
    assert(bash.input:find("command: make %-j8") and bash.input:find("description: Build"), "claude tool input pretty: " .. bash.input)
    assert(entries[5].summary == "/work/proj/main.c" and entries[5].output == "1\tint main(void) {" and not entries[5].is_error, "claude list tool_result")
    assert(entries[7].text == "/clear", "claude slash command meta: " .. tostring(entries[7].text))
    assert(meta.model == "claude-opus-5-5" and meta.session_id == "S1" and meta.cwd == "/work/proj" and meta.status_hint == "working", "claude meta")
    for _, e in ipairs(entries) do assert(not (e.text or ""):find("SIDECHAIN"), "sidechain hidden") end
end

local function check_codex()
    local entries, meta = HT.parse_text("codex", CODEX)
    assert(roles(entries) == "user,thinking,assistant,tool:exec_command,tool:apply_patch,tool:exec_command,thinking,assistant",
        "codex roles: " .. roles(entries))
    assert(entries[1].text == "Add a test", "codex real user prompt only (AGENTS.md/environment_context/developer filtered)")
    assert(entries[2].text == "", "codex encrypted reasoning is an empty thinking stub")
    local ls = entries[4]
    assert(ls.summary == "ls tests" and ls.done and not ls.is_error and ls.output:find("a_test.lua", 1, true), "codex function_call + output")
    assert(entries[5].summary == "*** Begin Patch" and entries[5].output:find("Success", 1, true), "codex custom_tool_call + list output")
    assert(entries[6].is_error, "codex non-zero exit marks error")
    assert(entries[7].text == "**Checking** the failure", "codex reasoning summary")
    assert(meta.model == "gpt-6.2-sol" and meta.cwd == "/work/proj" and meta.session_id == "019a-c0de" and meta.status_hint == "idle", "codex meta")
    assert(HT.tool_summary("exec", 'text(await tools.exec_command({cmd:"ps -p \\"$(cat x)\\" -o pid; tail -1 y",max_output_tokens:10}))')
        == '$ ps -p "$(cat x)" -o pid; tail -1 y', "codex exec JS wrapper summarized as its shell command")
    assert(HT._codex_injected("<user_instructions>\nx\n</user_instructions>") and not HT._codex_injected("<b>bold</b> is html"), "codex injected-context filter")
end

local function check_agy()
    local entries, meta = HT.parse_text("agy", AGY)
    assert(roles(entries) == "user,thinking,tool:run_command,tool:read_file,tool:schedule,system,tool:call_mcp_tool,thinking,assistant,meta",
        "agy roles: " .. roles(entries))
    assert(entries[1].text == "Please list the files", "agy USER_REQUEST unwrapped")
    local run, read = entries[3], entries[4]
    assert(run.summary == "ls -la" and run.output:find("main.c", 1, true) and run.output:sub(1, 7) == "Command", "agy step N+1 output (header stripped): " .. tostring(run.output))
    assert(read.summary == "/work/proj/README.md" and read.output == "Showing lines 1-1 of 1\n1: # Readme", "agy out-of-order step N+2 output")
    assert(entries[5].done and entries[5].output:find("background", 1, true), "agy background task counts as launched")
    assert(entries[6].text:find("Subagents were stopped", 1, true), "agy system message content")
    assert(entries[7].is_error and entries[7].done, "agy ERROR step")
    assert(entries[9].text:find("two files", 1, true), "agy planner content")
    assert(meta.model == "gemini-4-neon-high" and meta.status_hint == "idle", "agy meta")
end

local function check_tailing()
    local p = tmp .. "/tail.jsonl"
    local lines = {}
    for l in CLAUDE:gmatch("[^\n]+") do lines[#lines + 1] = l end
    write_file(p, table.concat(lines, "\n", 1, 3) .. "\n")
    local r = HT.new_reader("claude", p)
    assert(r:poll() and #r.entries == 1, "first poll")
    local off = r.offset
    assert(not r:poll() and r.offset == off, "no change, no work")
    -- append half a line: nothing parsed until the newline lands
    local l5 = lines[5]
    write_file(p, l5:sub(1, 40), "ab")
    assert(not r:poll() and #r.entries == 1 and r.partial == l5:sub(1, 40), "partial line buffered")
    write_file(p, l5:sub(41) .. "\n" .. lines[6] .. "\n", "ab")
    assert(r:poll() and #r.entries == 3 and r.entries[2].role == "thinking", "completed line parsed")
    -- O(delta): offsets only move forward by the appended bytes
    local before = r.offset
    write_file(p, lines[7] .. "\n" .. lines[8] .. "\n", "ab")
    r:poll()
    assert(r.offset - before == #lines[7] + #lines[8] + 2, "reads only appended bytes")
    assert(r.entries[4].role == "tool" and r.entries[4].done, "tool_result attached across polls")
    -- truncation / replacement resets
    write_file(p, lines[3] .. "\n")
    assert(r:poll() and #r.entries == 1 and r.entries[1].role == "user", "truncation resets reader")
    -- huge file: first open reads only the tail and drops the cut line
    local saved = HT.BACKFILL_BYTES
    HT.BACKFILL_BYTES = 600
    local big = {}
    for i = 1, 40 do big[#big + 1] = lines[3]:gsub("Fix the build please", "prompt " .. i) end
    write_file(p, table.concat(big, "\n") .. "\n")
    local r2 = HT.new_reader("claude", p)
    r2:poll()
    HT.BACKFILL_BYTES = saved
    assert(r2.truncated_head and #r2.entries >= 1 and #r2.entries < 40 and r2.entries[#r2.entries].text == "prompt 40", "backfill tail only")
    for _, e in ipairs(r2.entries) do assert(e.text:match("^prompt %d+$"), "no torn first line") end
    -- per-poll cap: a large backlog is consumed across polls
    local r3 = HT.new_reader("claude", p)
    r3:poll(500)
    assert(not r3:caught_up(), "poll cap leaves backlog")
    for _ = 1, 100 do if r3:caught_up() then break end; r3:poll(500) end
    assert(r3:caught_up() and #r3.entries == 40, "backlog drained over several polls")
    -- entry cap
    local saved_max = HT.MAX_ENTRIES
    HT.MAX_ENTRIES = 10
    local r4 = HT.new_reader("claude", p); r4:poll()
    HT.MAX_ENTRIES = saved_max
    assert(#r4.entries == 10 and r4.dropped == 30 and r4.entries[10].text == "prompt 40", "MAX_ENTRIES drops oldest")
end

local function check_resolution()
    local home = tmp .. "/home"
    local cdir = home .. "/.claude/projects/-work-proj"
    mkdir(cdir)
    write_file(cdir .. "/S1.jsonl", CLAUDE)
    write_file(cdir .. "/S2.jsonl", CLAUDE)
    sh("touch -d '2026-01-01 00:00' '" .. cdir .. "/S1.jsonl'")
    local xdir = home .. "/.codex/sessions/2026/12/11"
    mkdir(xdir)
    write_file(xdir .. "/rollout-2026-12-11T10-00-00-019a-c0de.jsonl", CODEX)
    write_file(xdir .. "/rollout-2026-12-11T11-00-00-019b-0the.jsonl", (CODEX:gsub('"cwd":"/work/proj"', '"cwd":"/elsewhere"')))
    sh("touch -d '2026-01-01 00:00' '" .. xdir .. "/rollout-2026-12-11T10-00-00-019a-c0de.jsonl'")
    local adir = home .. "/.gemini/antigravity-cli"
    mkdir(adir .. "/brain/abc-123/.system_generated/logs")
    mkdir(adir .. "/brain/zzz-999/.system_generated/logs")
    write_file(adir .. "/brain/abc-123/.system_generated/logs/transcript.jsonl", AGY)
    write_file(adir .. "/brain/zzz-999/.system_generated/logs/transcript.jsonl", AGY)
    write_file(adir .. "/history.jsonl",
        '{"display":"hi","timestamp":1,"workspace":"/var/home/me/proj","conversationId":"abc-123"}\n' ..
        '{"display":"other","timestamp":2,"workspace":"/elsewhere","conversationId":"zzz-999"}\n')

    local function res(h, o) o.home = home; return HT.resolve_path(h, o) end
    local p, how = res("claude", {external_session_id = "S1", cwd = "/work/proj"})
    assert(p == cdir .. "/S1.jsonl" and how == "session_id", "claude by session id: " .. tostring(p))
    p, how = res("claude", {external_session_id = "S1", cwd = "/nowhere"})
    assert(p == cdir .. "/S1.jsonl", "claude by session id in another project dir")
    p, how = res("claude", {cwd = "/work/proj"})
    assert(p == cdir .. "/S2.jsonl" and how == "cwd", "claude newest transcript for cwd: " .. tostring(p))
    assert(res("claude", {cwd = "/no/such"}) == nil, "claude no match")
    assert(res("claude", {external_session_id = "x'; rm -rf /; '", cwd = "/no/such"}) == nil, "unsafe ids are never shelled")
    p = res("codex", {external_session_id = "019a-c0de"})
    assert(p and p:find("019a%-c0de%.jsonl$"), "codex by session id: " .. tostring(p))
    p, how = res("codex", {cwd = "/work/proj/"})
    assert(p and p:find("019a%-c0de%.jsonl$") and how == "cwd", "codex cwd match beats newer other-cwd rollout: " .. tostring(p))
    p = res("agy", {external_session_id = "zzz-999"})
    assert(p and p:find("/brain/zzz%-999/"), "agy by id")
    p, how = res("agy", {cwd = "/home/me/proj"})
    assert(p and p:find("/brain/abc%-123/") and how == "cwd", "agy via history.jsonl workspace (/var/home normalized): " .. tostring(p))
    p, how = res("claude", {override = "/explicit.jsonl", external_session_id = "S1"})
    assert(p == "/explicit.jsonl" and how == "override", "explicit override wins")
    assert(HT.normalize_path("/var/home/a/b/") == "/home/a/b" and HT.normalize_path("file:///x") == "/x", "normalize_path")

    assert(HT.detect_harness({keep = {harness = "claude"}}) == "claude", "detect keep.harness")
    assert(HT.detect_harness({keep = {argv = {"/usr/bin/codex", "resume"}}}) == "codex", "detect argv")
    assert(HT.detect_harness({keep = {}}, {agent_harness = "antigravity"}) == "agy", "detect agent status harness")
    assert(HT.detect_harness({keep = {argv = {"bash"}}}) == nil, "plain shell is not a harness")
end

local stored = {}
local chord_calls = {}
local function with_fake_config(fn)
    local getenv, read, write = os.getenv, side2.system.config_read, side2.system.config_write
    os.getenv = function(k) if k == "SIDE2_NO_USER_CONFIG" then return nil end return getenv(k) end
    side2.system.config_read = function(name) return stored[name] end
    side2.system.config_write = function(name, src) stored[name] = src; return true end
    local ok, err = pcall(fn)
    os.getenv, side2.system.config_read, side2.system.config_write = getenv, read, write
    assert(ok, err)
end

local function check_settings()
    local real_chord = side2.system.set_space_chord
    side2.system.set_space_chord = function(opts)
        chord_calls[#chord_calls + 1] = {threshold_ms = opts.threshold_ms, instant_prefix = opts.instant_prefix}
        if real_chord then return real_chord(opts) end
    end
    local settings = ui.load("panes/settings.lua")
    local S = side2._settings
    assert(S.focus_follows_mouse == false and S.space_chord_ms == 85 and S.space_chord_instant == true, "behavior defaults")
    assert(S.auto_dim_unfocused == false and S.show_herdr_sidebar == true and S.harness_ui_default == false, "behavior defaults 2")
    with_fake_config(function()
        assert(settings.set_behavior("space_chord_ms", 120) == 120 and S.space_chord_ms == 120, "set_behavior number")
        assert(settings.set_behavior("focus_follows_mouse", "yes") == false, "bad types rejected")
        settings.set_behavior("focus_follows_mouse", true)
        settings.set_behavior("space_chord_instant", false)
        assert(chord_calls[#chord_calls].threshold_ms == 120 and chord_calls[#chord_calls].instant_prefix == false, "set_space_chord applied live")
        settings.save_settings()
    end)
    local src = stored["settings.lua"]
    assert(src and src:find("space_chord_ms = 120,", 1, true) and src:find("focus_follows_mouse = true,", 1, true)
        and src:find("space_chord_instant = false,", 1, true) and src:find("harness_ui_default = false,", 1, true), "persisted: " .. tostring(src))
    local tbl = assert(loadstring(src))()
    assert(tbl.family and tbl.theme and tbl.show_herdr_sidebar == true, "fonts/theme kept alongside behavior")
    -- startup: load_settings reads the file back into side2._settings and applies chord timing
    stored["settings.lua"] = src:gsub("space_chord_ms = 120", "space_chord_ms = 60"):gsub("harness_ui_default = false", "harness_ui_default = true")
        :gsub("auto_dim_unfocused = false", "auto_dim_unfocused = 1")
    local n = #chord_calls
    with_fake_config(function() settings.load_settings() end)
    assert(S.space_chord_ms == 60 and S.harness_ui_default == true and S.focus_follows_mouse == true, "load_settings applies behavior")
    assert(S.auto_dim_unfocused == false, "invalid persisted value falls back to default")
    assert(#chord_calls > n and chord_calls[#chord_calls].threshold_ms == 60, "load_settings calls set_space_chord")
    assert(side2._settings == S, "shared table identity kept")
    assert(side2.commands.get("settings.behavior"), "settings.behavior command")
    -- harness_ui_default makes new harness leaves start in Chat view
    assert(HV.mode(4242) == "chat", "harness_ui_default=true -> chat")
    stored["settings.lua"] = src
    with_fake_config(function() settings.load_settings() end)
    assert(S.harness_ui_default == false and HV.mode(4243) == "raw", "default raw")
    side2.system.set_space_chord = real_chord
    S.focus_follows_mouse, S.space_chord_ms, S.space_chord_instant = false, 85, true
end

local function check_wrap()
    local rows = HV._wrap("alpha beta gamma delta epsilon", 7 * 12)
    for _, r in ipairs(rows) do assert(side2.draw.measure_text(r) <= 7 * 12 or not r:find(" "), "wrapped row fits: " .. r) end
    assert(table.concat(rows, " ") == "alpha beta gamma delta epsilon", "wrap keeps words: " .. table.concat(rows, "|"))
    local long = HV._wrap(("x"):rep(50), 7 * 10)
    assert(#long == 5 and #long[1] == 10, "hard-breaks long words")
    local b = HV._md_blocks("# Title\nSome **bold** `code`\n- item\n```lua\nlocal x = 1\n```\n| a | b |")
    assert(b[1].kind == "heading" and b[2].kind == "para" and b[2].text == "Some bold code" and b[3].kind == "bullet"
        and b[4].kind == "code" and b[4].lang == "lua" and b[4].lines[1] == "local x = 1" and b[5].kind == "table", "markdown blocks")
end

---------------------------------------------------------------------------
-- view fixture (long enough to scroll) + staged UI checks
---------------------------------------------------------------------------
local VIEW_PATH = tmp .. "/view.jsonl"
local function claude_line(kind, i)
    if kind == "user" then
        return ('{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":"Question number %d about the parser"},"uuid":"vu%d","cwd":"/work/proj","sessionId":"V1"}'):format(i, i)
    elseif kind == "text" then
        return ('{"parentUuid":"vu%d","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"vm%d","role":"assistant","content":[{"type":"text","text":"Answer %d: the parser reads only appended bytes, so even very large transcripts stay smooth while the agent keeps working in the background."}],"stop_reason":"end_turn"},"type":"assistant","uuid":"va%d","sessionId":"V1"}'):format(i, i, i, i)
    elseif kind == "tool" then
        return ('{"parentUuid":"vu%d","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"vt%d","role":"assistant","content":[{"type":"tool_use","id":"vtool_%d","name":"Bash","input":{"command":"grep -n parser src/%d.lua"}}],"stop_reason":"tool_use"},"type":"assistant","uuid":"vt%d","sessionId":"V1"}'):format(i, i, i, i, i)
    elseif kind == "result" then
        return ('{"parentUuid":"vt%d","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"vtool_%d","type":"tool_result","content":"src/%d.lua:1: local parser = {}"}]},"uuid":"vr%d","sessionId":"V1"}'):format(i, i, i, i)
    end
end
local view_lines = {}
for i = 1, 12 do
    for _, k in ipairs({"user", "tool", "result", "text"}) do view_lines[#view_lines + 1] = claude_line(k, i) end
end
write_file(VIEW_PATH, table.concat(view_lines, "\n") .. "\n")

local SID
local sent = {}
local function node_for(sid)
    return {is_split = false, kind = "terminal", session_id = sid,
        keep = {enabled = true, harness = "claude", cwd = tmp .. "/no-project", external_session_id = "", argv = {"claude"}}}
end

local app = {}
local LEAF = {x = 20, y = 10, w = 760, h = 420}
local queue = {}
local function inject(evs)
    for _, ev in ipairs(evs) do queue[#queue + 1] = ev end
    if not STUB then
        side2.system.after(1, function()
            local q = queue; queue = {}
            for _, ev in ipairs(q) do app.on_event(app._s, ev) end
        end)
    end
end
local function click(r)
    local x, y = math.floor(r.x + r.w / 2), math.floor(r.y + r.h / 2)
    return {{kind = "move", window = app._win, x = x, y = y}, {kind = "down", window = app._win, x = x, y = y, button = 1, clicks = 1},
        {kind = "up", window = app._win, x = x, y = y, button = 1, clicks = 1}}
end
local function key(k, mods)
    local ev = {kind = "key", window = app._win, key = k}
    for m in (mods or ""):gmatch("%a+") do ev[m] = true end
    return ev
end
local function text(s) return {kind = "text", window = app._win, key = s} end

local function view_state() return ui.state("harness_view_" .. tostring(SID)) end

local stages
local stage, wait = 1, 0
local done = false

app.init = function(s)
    app._s = s
    if STUB then
        SID = 7
    else
        SID = side2.state.terminal_create(tmp, {"/bin/sh", "-c", "read answer"})
    end
    -- record PTY writes instead of typing into the agent
    side2.terminal.send = function(sid, data) sent[#sent + 1] = {sid = sid, data = data} end
    side2.spaces.send = nil
    side2.editor.clipboard_get = function() return "pasted text" end
    HV.register(s)
    HV.set_override(SID, VIEW_PATH)
    HV.set_mode(SID, "raw")
end

app.draw = function(s, w, h, id)
    app._win = id
    side2.draw.rect(0, 0, w, h, 0x101418ff)
    local node = node_for(SID)
    local summary = {id = SID, alive = true}
    local info = side2.state.info()
    if not HV.draw_leaf(s, side2.draw, LEAF, SID, node, summary, info) then
        side2.draw.terminal(SID, LEAF.x, LEAF.y, LEAF.w, LEAF.h)
        HV.draw_leaf(s, side2.draw, LEAF, SID, node, summary, info) -- pill on top of the PTY
    end
    if done then return end
    wait = wait + 1
    local st = stages[stage]
    if st and st() then stage = stage + 1; wait = 0 end
    assert(wait < 30, "stage " .. stage .. " timed out")
    if not stages[stage] then
        done = true
        print(("harness_view parsing (claude/codex/agy), O(delta) tailing, resolution, chat view, tool cards, scrolling, composer, toggle and Behavior settings verified (%s)")
            :format(STUB and "luajit stub backend" or "desktop client"))
    end
end

app.on_event = function(s, ev) return false end

local tool_uid
stages = {
    function() -- pure checks
        check_json(); check_claude(); check_codex(); check_agy(); check_tailing(); check_resolution(); check_wrap()
        check_settings()
        assert(not HV.is_active(SID, node_for(SID), {alive = true}), "starts in raw mode")
        assert(HV.should_offer(node_for(SID), {alive = true}), "harness leaf offers chat")
        assert(not HV.should_offer({kind = "terminal", session_id = 3, keep = {argv = {"bash"}}}, {alive = true}), "plain shell not offered")
        assert(not HV.should_offer(node_for(SID), {alive = false}), "dead session not offered")
        local cmd = side2.commands.get("harness.toggle_view")
        assert(cmd and cmd.shortcut == "Alt+V" and #cmd.chords == 2, "harness.toggle_view registered with Alt+V + chords")
        return true
    end,
    function() -- raw mode: the Chat/Terminal pill is drawn over the PTY; click it
        local r = HV.shared.pill_rects[SID]
        assert(r and r.x + r.w <= LEAF.x + LEAF.w and r.y >= LEAF.y, "pill in leaf top-right")
        inject(click({x = r.x + 4, y = r.y, w = 10, h = r.h}))
        return true
    end,
    function() return HV.mode(SID) == "chat" end, -- pill click switched to chat
    function() -- chat view mounted with transcript content
        local st = view_state()
        if not st or not st.content_h then return false end
        local rs = HV.shared.readers[SID]
        assert(rs and rs.how == "override" and rs.reader and #rs.reader.entries == 36, "view reader loaded fixture: " .. tostring(rs and rs.how) .. " " .. tostring(rs and rs.reader and #rs.reader.entries) .. " " .. tostring(rs and rs.path))
        assert(st.follow and st.scroll == st.max_scroll and st.max_scroll > 0, "auto-scrolled to bottom")
        for _, e in ipairs(rs.reader.entries) do if e.role == "tool" then tool_uid = e.uid end end
        local r = st.hit_rects["tool_" .. tool_uid]
        assert(r, "last tool card header visible")
        assert(not st.expanded[tool_uid], "tool cards start collapsed")
        st._h_before = st.content_h
        inject(click(r))
        return true
    end,
    function()
        local st = view_state()
        if not st.expanded[tool_uid] then return false end
        return true
    end,
    function() -- expanded card is taller (Input + Output sections)
        local st = view_state()
        assert(st.content_h > st._h_before + 40, "expanded tool card grows content")
        -- scroll up: following pauses, Jump to latest appears
        local sr = st.stream_r
        inject({{kind = "move", window = app._win, x = sr.x + 50, y = sr.y + 50},
            {kind = "wheel", window = app._win, x = sr.x + 50, y = sr.y + 50, delta = 5}})
        return true
    end,
    function()
        local st = view_state()
        if st.follow then return false end
        return st.jump_r ~= nil
    end,
    function() -- new transcript lines while scrolled up -> "New messages"
        local st = view_state()
        write_file(VIEW_PATH, claude_line("user", 13) .. "\n" .. claude_line("text", 13) .. "\n" .. claude_line("user", 14):sub(1, 30), "ab")
        HV.poll_all()
        HV.shared.seen[SID] = {node_for(SID), {alive = true}}
        HV.poll_all()
        return true
    end,
    function()
        local st = view_state()
        local rs = HV.shared.readers[SID]
        assert(#rs.reader.entries == 38, "appended entries parsed, partial line held: " .. #rs.reader.entries)
        if not st.unseen then return false end
        inject(click(st.jump_r))
        return true
    end,
    function() return view_state().follow end, -- jump pill resumes following
    function() -- focus the leaf by clicking the stream, then type in the composer
        local st = view_state()
        inject(click({x = st.stream_r.x + 5, y = st.stream_r.y + 5, w = 4, h = 4}))
        return true
    end,
    function()
        local info = side2.state.info()
        return info.focus == "terminal" and info.session == SID
    end,
    function()
        inject({text("hello"), key("Return", "shift"), text("world"), key("Left"), key("Backspace"), text("D"), key("Return")})
        return true
    end,
    function()
        local st = view_state()
        if #sent < 2 then return false end
        assert(sent[1].sid == SID and sent[1].data == "\27[200~hello\nworDd\27[201~", "multi-line prompt sent as bracketed paste: " .. sent[1].data)
        assert(sent[2].data == "\r", "Enter follows separately")
        assert(st.comp.text == "" and st.pending and st.pending.text == "hello\nworDd", "composer cleared, optimistic bubble pending")
        sent = {}
        inject({text("one line"), key("Return")})
        return true
    end,
    function()
        if #sent < 2 then return false end
        assert(sent[1].data == "one line" and sent[2].data == "\r", "single-line prompt sent raw then CR")
        local st = view_state()
        inject({key("Up")})
        return true
    end,
    function()
        local st = view_state()
        if st.comp.text ~= "one line" then return false end
        inject({key("Up")})
        return true
    end,
    function()
        local st = view_state()
        if st.comp.text ~= "hello\nworDd" then return false end
        inject({key("Down"), key("Down")})
        return true
    end,
    function()
        local st = view_state()
        if st.comp.text ~= "" then return false end -- back to the empty draft
        inject({key("V", "ctrl"), key("Escape")})
        return true
    end,
    function()
        local st = view_state()
        assert(st.comp.text == "", "Escape clears a non-empty composer")
        inject({key("V", "ctrl")})
        return true
    end,
    function()
        local st = view_state()
        if st.comp.text ~= "pasted text" then return false end
        -- Escape on a non-empty composer clears it; on an empty one it reaches the PTY
        inject({key("Escape")})
        return true
    end,
    function()
        local st = view_state()
        if st.comp.text ~= "" then return false end
        local handled = HV.on_event(st, key("Escape"))
        assert(handled == false, "Escape passes through to the agent when composer is empty")
        assert(HV.on_event(st, key("C", "ctrl")) == false, "Ctrl+C reaches the agent")
        assert(HV.on_event(st, key("T", "alt")) == false, "Alt chords stay global")
        assert(HV.on_event(st, key("Q")) == true, "plain keys never leak into the PTY")
        -- command + Alt+V binding toggle back to the raw PTY
        assert(side2.commands.run("harness.toggle_view", app._s), "toggle command ran")
        assert(HV.mode(SID) == "raw", "command toggled to raw")
        assert(side2.keys.dispatch(key("V", "alt"), app._s), "Alt+V dispatched")
        assert(HV.mode(SID) == "chat", "Alt+V toggled back to chat")
        return true
    end,
    function() -- header Raw PTY button
        local st = view_state()
        assert(st and st.rect, "view still mounted")
        local _, lh = side2.draw.measure_text("M")
        local label = "Raw PTY (Alt+V)"
        local rw = side2.draw.measure_text(label) + 20
        inject(click({x = LEAF.x + LEAF.w - rw - 8, y = LEAF.y + 5, w = rw, h = lh + 8}))
        return true
    end,
    function() return HV.mode(SID) == "raw" end,
}

-- stub driver: real runtime wrap, timers + injected events between frames
if STUB then
    side2_wrap(app)
    local s = {}
    app.init(s)
    for frame = 1, 400 do
        local q = queue; queue = {}
        for _, ev in ipairs(q) do app.on_event(s, ev) end
        local t = stub.timers; stub.timers = {}
        for _, fn in ipairs(t) do fn() end
        stub.drawn = {}
        app.draw(s, 800, 460, 1)
        if done then break end
    end
    assert(done, "stub run did not finish (stage " .. stage .. ")")
    os.execute("rm -rf '" .. tmp .. "'")
    return
end

return app
