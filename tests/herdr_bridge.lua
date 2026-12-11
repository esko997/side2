-- Self-contained LuaJIT test for Herdr Live Bridge (lua/ui/herdr.lua).
local created_terms = {}
local created_tabs = {}
local updated_tabs = {}
local selected_tab = nil
local focused = nil

_G.side2 = {
    state = {
        terminal_create = function(cwd, argv)
            local id = 100 + #created_terms + 1
            created_terms[#created_terms + 1] = {id = id, cwd = cwd, argv = argv}
            return id
        end,
        terminal = function(id) return id end,
        focus = function(f) focused = f; return f end,
    },
    spaces = {
        state = function()
            return {
                active_space_id = 1,
                spaces = {{id = 1, name = "side2-hacking", cwd = "/home/swatson/Repos/side2", active_tab_id = 10}},
                tabs = {{
                    id = 10, space_id = 1, title = "Dev Split", pinned = false, active_leaf = 1,
                    nodes = {{is_split = false, kind = "terminal", session_id = 1, keep = {enabled = true, argv = {}}}},
                    labels = {}, meta = "",
                }},
            }
        end,
        create = function() return 1 end,
        select = function() end,
        tab_create = function(sid, spec)
            local tid = 20 + #created_tabs + 1
            created_tabs[#created_tabs + 1] = {space_id = sid, tab_id = tid, spec = spec}
            return tid
        end,
        tab_select = function(sid, tid) selected_tab = {sid, tid} end,
        tab_update = function(tid, spec) updated_tabs[#updated_tabs + 1] = {tab_id = tid, spec = spec} end,
    },
}

local root = os.getenv("SIDE2_ROOT") or "."
local herdr = dofile(root .. "/lua/ui/herdr.lua")

-- 1. JSON decode test
local parsed, err = herdr.json_decode('{"ok":true,"n":-42.5,"u":"a\\u0042\\n\\"x\\"","arr":[1,null,false],"obj":{"k":"v"}}')
assert(not err and parsed.ok == true and parsed.n == -42.5 and parsed.u == 'aB\n"x"', "json_decode basic")
assert(parsed.arr[1] == 1 and parsed.arr[2] == nil and parsed.arr[3] == false and parsed.obj.k == "v", "json_decode nested")

-- 2. hc ls --all parsing + filtering + ordering
herdr._hc_bin = "/fake/bin/hc"
local sample_ls = [[{
  "machines":[{"name":"steam-machine","state":"connected"},{"name":"pop-os","state":"connected"}],
  "terminals":[
    {"address":"t14","agent":"bash","cwd":"/home/swatson","state":"live","turn":0,"where":"side2-local / main"},
    {"address":"steam-machine/t37","agent":"antigravity","cwd":"/home/swatson/Repos/homebrew-dev","state":"live","status":"working","turn":37,"where":"LBLM / main"},
    {"address":"steam-machine/t34","agent":"fish","cwd":"/home/swatson/Repos/homebrew-dev","state":"finished","turn":0,"where":"homebrew-dev / 3"},
    {"address":"pop-os/t3","agent":"antigravity","cwd":"/home/swatson","state":"live","status":"done","turn":19,"where":"learningBox / box"}
  ]
}]]
local sample_get_agy = [[{
  "address":"steam-machine/t37",
  "cwd":"/home/swatson/Repos/homebrew-dev",
  "foreground":{"argv":["agy","--resume","35f03a28-3ddf-4549-b43c-a36c116290af"],"cwd":"/home/swatson/Repos/homebrew-dev","name":"agy","pid":123}
}]]
local sample_get_claude = [[{
  "address":"steam-machine/t28",
  "cwd":"/home/swatson/Repos/side2",
  "foreground":{"argv":["claude","--resume","sess-abc-123"],"cwd":"/home/swatson/Repos/side2","name":"claude","pid":456}
}]]

herdr._exec = function(cmd)
    if cmd:find("ls %-%-all") then return sample_ls
    elseif cmd:find("steam%-machine/t37") then return sample_get_agy
    elseif cmd:find("steam%-machine/t28") then return sample_get_claude
    end
    return ""
end

local live = herdr.list(false)
assert(live.available and #live.machines == 2 and #live.terminals == 3, "live filter")
assert(live.terminals[1].address == "steam-machine/t37" and live.terminals[1].status == "working", "working sorts first")
assert(live.terminals[1].space_name == "LBLM" and live.terminals[1].tab_name == "main", "where split")
assert(live.terminals[2].address == "pop-os/t3" and live.terminals[2].machine == "pop-os", "done sorts second")
assert(live.terminals[3].address == "t14" and live.terminals[3].machine == "local", "local machine")

local all = herdr.list(true)
assert(#all.terminals == 4 and all.terminals[4].state == "finished", "include_finished")

-- 3. Attach in new tab
local tid, aerr = herdr.attach_tab(live.terminals[1], {id = 1})
assert(tid == 21 and not aerr, "attach_tab ok")
assert(created_terms[1].argv[1] == "/fake/bin/hc" and created_terms[1].argv[2] == "attach" and created_terms[1].argv[3] == "steam-machine/t37", "attach argv")
assert(created_tabs[1].spec.labels.herdr_addr == "steam-machine/t37" and focused == "terminal", "attach tab labels & focus")

-- 4. Attach in split
local ws = side2.spaces.state()
local ok_sp, serr = herdr.attach_split(live.terminals[2], ws.tabs[1], 1, true)
assert(ok_sp and not serr and #updated_tabs == 1, "attach_split ok")
assert(updated_tabs[1].spec.nodes[1].is_split and updated_tabs[1].spec.nodes[1].vertical, "split node vertical")
assert(updated_tabs[1].spec.nodes[3].keep.argv[3] == "pop-os/t3", "split leaf attach argv")

-- 5. Graduate to native SIDE2 recoverable card (agy + claude)
local gtid, ginfo = herdr.graduate_to_native(live.terminals[1], {id = 1})
assert(gtid == 22 and ginfo.harness == "agy" and ginfo.external_session_id == "35f03a28-3ddf-4549-b43c-a36c116290af", "graduate agy")
assert(created_tabs[2].spec.nodes[1].session_id == 0 and created_tabs[2].spec.nodes[1].keep.enabled, "graduate creates recoverable card")

local gtid2, ginfo2 = herdr.graduate_to_native({address = "steam-machine/t28", machine = "steam-machine", short_id = "t28", tab_name = "4", name = "", cwd = "/home/swatson/Repos/side2"}, {id = 1})
assert(gtid2 == 23 and ginfo2.harness == "claude" and ginfo2.external_session_id == "sess-abc-123", "graduate claude")

print("herdr_bridge JSON, discovery, attach tab/split and graduate-to-native verified")
