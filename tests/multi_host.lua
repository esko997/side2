-- Stage 3 multi-host bridge verification:
-- Connects to local daemon + remote daemon over `side2ctl --socket <remote> connect`,
-- verifies remote Spaces appear, drops remote daemon, confirms local stays responsive,
-- and verifies automatic reconnect when remote daemon returns.
local app = dofile(os.getenv("SIDE2_ROOT") .. "/lua/ui/init.lua")
local orig_init, orig_draw = app.init, app.draw

local remote_sock = os.getenv("SIDE2_REMOTE_SOCK")
local ctl = os.getenv("SIDE2_CTL")
local gate_dir = os.getenv("SIDE2_GATE_DIR")

local function host_entry(id)
    for _, h in ipairs(side2.hosts.list()) do
        if h.id == id then return h end
    end
    return nil
end

app.init = function(s)
    orig_init(s)
    local hosts = side2.ui.load("hosts.lua")
    local spec = {id = 'test"host', ssh = "host", auto_connect = false}
    hosts.edit(spec.id, spec)
    local saved = assert(loadstring(side2.system.config_read("hosts.lua")))()
    assert(saved[1].id == spec.id and saved[1].auto_connect == false)
    side2.hosts.remove(spec.id)
    app.on_reload(s)
    assert(host_entry(spec.id), "reload restores configured host")
    hosts.edit(spec.id)
    assert(#assert(loadstring(side2.system.config_read("hosts.lua")))() == 0)
    side2.hosts.add({id="bad", cmd={"sh","-c","printf 'ssh: fake failure' >&2; exit 42"}})
    s._stage = "connecting"
    s._ticks = 0
    side2.hosts.add({
        id = "remote",
        label = "RemoteBox",
        cmd = {ctl, "--socket", remote_sock, "connect"},
        auto_connect = true,
    })
end

app.draw = function(s, w, h, id)
    orig_draw(s, w, h, id)
    s._ticks = s._ticks + 1
    local rh = host_entry("remote")
    assert(rh, "remote host registered")
    if s._stage == "connecting" then
        if rh.status == "connected" and host_entry("bad").error ~= "" then
            assert(host_entry("bad").error == "ssh: fake failure")
            side2.hosts.remove("bad")
            assert(side2.hosts.select("remote"), "selected remote host")
            local st = side2.spaces.state()
            local found = false
            for _, sp in ipairs(st.spaces or {}) do
                if sp.name == "remote-box" then found = true end
            end
            assert(found, "remote Space 'remote-box' visible through bridge")
            -- Signal desktop_gate.py to kill & restart the remote daemon
            local f = assert(io.open(gate_dir .. "/kill-remote", "w"))
            f:write("1")
            f:close()
            s._stage = "wait_drop"
        else
            side2.draw.request_animation_frame()
        end
    elseif s._stage == "wait_drop" then
        if rh.status == "reconnecting" then
            -- Must have safely fallen back to local host without crashing!
            assert(side2.hosts.active_label() == "Local", "fell back to local on disconnect")
            assert(#(side2.spaces.state().spaces or {}) >= 1, "local spaces remain live")
            local f = assert(io.open(gate_dir .. "/revive-remote", "w"))
            f:write("1")
            f:close()
            s._stage = "wait_reconnect"
        else
            side2.draw.request_animation_frame()
        end
    elseif s._stage == "wait_reconnect" then
        if rh.status == "connected" then
            assert(side2.hosts.select("remote"), "re-selected reconnected remote host")
            local st = side2.spaces.state()
            local found = false
            for _, sp in ipairs(st.spaces or {}) do
                if sp.name == "remote-box" then found = true end
            end
            assert(found, "remote Space restored after auto-reconnect")
            -- Verify resume argv helper matches official ToS-clean CLI flags
            local tpl = side2.ui.load("templates.lua")
            local ca = tpl.resume_argv({harness = "claude", external_session_id = "c1"})
            local cx = tpl.resume_argv({harness = "codex", external_session_id = "x1"})
            local ag = tpl.resume_argv({harness = "agy", external_session_id = "a1"})
            assert(ca[1] == "claude" and ca[2] == "--resume" and ca[3] == "c1")
            assert(cx[1] == "codex" and cx[2] == "resume" and cx[3] == "x1")
            assert(ag[1] == "agy" and ag[2] == "--resume" and ag[3] == "a1")
            print("multi_host bridge, disconnect fallback, auto-reconnect and resume flags verified")
            s._stage = "done"
        else
            side2.draw.request_animation_frame()
        end
    end
end

return app
