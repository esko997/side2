local api = side2.state
local spaces = side2.spaces

local M = {}

local function deep_copy_nodes(nodes)
    local out = {}
    for i, n in ipairs(nodes or {}) do
        local keep = {}
        if n.keep then
            keep = {
                enabled = n.keep.enabled and true or false,
                template = n.keep.template or "",
                cwd = n.keep.cwd or "",
                harness = n.keep.harness or "",
                external_session_id = n.keep.external_session_id or "",
                argv = {},
            }
            for j, a in ipairs(n.keep.argv or {}) do keep.argv[j] = a end
        end
        out[i] = {
            is_split = n.is_split and true or false,
            vertical = n.vertical and true or false,
            ratio = n.ratio or 0.5,
            first = n.first or 1,
            second = n.second or 1,
            kind = n.kind or "terminal",
            session_id = n.session_id or 0,
            buffer_id = n.buffer_id or 0,
            pane_name = n.pane_name or "",
            keep = keep,
        }
    end
    return out
end

M.copy_nodes = deep_copy_nodes

local function built_in_templates()
    return {
        {
            id = "shell",
            title = "Shell",
            icon = ">_",
            desc = "Interactive login shell in Space directory",
            kind = "terminal",
            argv = {},
            harness = "",
            keep = true,
        },
        {
            id = "claude",
            title = "Claude Code",
            icon = "CL",
            desc = "Launch official Claude CLI in Space directory",
            kind = "terminal",
            argv = {"claude"},
            harness = "claude",
            keep = true,
        },
        {
            id = "codex",
            title = "Codex CLI",
            icon = "CX",
            desc = "Launch official Codex CLI in Space directory",
            kind = "terminal",
            argv = {"codex"},
            harness = "codex",
            keep = true,
        },
        {
            id = "agy",
            title = "Antigravity CLI",
            icon = "AG",
            desc = "Launch official Antigravity CLI in Space directory",
            kind = "terminal",
            argv = {"agy"},
            harness = "agy",
            keep = true,
        },
        {
            id = "editor",
            title = "Editor",
            icon = "<>",
            desc = "Scratch or code buffer",
            kind = "editor",
        },
        {
            id = "dev-split",
            title = "Dev Split",
            icon = "||",
            desc = "Editor + Shell side by side",
            kind = "split",
        },
    }
end

local registry = built_in_templates()

-- Allow user-defined templates in ~/.config/side2/templates.lua
local function load_user_templates()
    if os.getenv("SIDE2_NO_USER_CONFIG") then return end
    local home = os.getenv("HOME")
    if not home or home == "" then return end
    local path = home .. "/.config/side2/templates.lua"
    local f = io.open(path, "r")
    if not f then return end
    f:close()
    local chunk = loadfile(path)
    if not chunk then return end
    local ok, extra = pcall(chunk, M)
    if ok and type(extra) == "table" then
        for _, t in ipairs(extra) do
            if type(t) == "table" and t.id then
                local replaced = false
                for i, cur in ipairs(registry) do
                    if cur.id == t.id then registry[i] = t; replaced = true; break end
                end
                if not replaced then registry[#registry + 1] = t end
            end
        end
    end
end

load_user_templates()

function M.list()
    return registry
end

function M.get(id)
    for _, t in ipairs(registry) do
        if t.id == id then return t end
    end
    return registry[1]
end

function M.resume_argv(keep)
    if not keep then return {} end
    local h = (keep.harness or ""):lower()
    local ext = keep.external_session_id or ""
    if h == "claude" and ext ~= "" then
        return {"claude", "--resume", ext}
    elseif h == "codex" and ext ~= "" then
        return {"codex", "resume", ext}
    elseif h == "agy" and ext ~= "" then
        return {"agy", "--resume", ext}
    elseif keep.argv and #keep.argv > 0 then
        return keep.argv
    end
    return {}
end

function M.spawn_tab(template_id, space)
    local is_remote = api.info and ((api.info().host or "local") ~= "local")
    if not space then
        local host_lbl = (side2.hosts and side2.hosts.active_label and side2.hosts.active_label()) or "Workspace"
        local sid = spaces.create(host_lbl, "", {}, "")
        spaces.select(sid)
        local ws = spaces.state()
        for _, sp in ipairs(ws.spaces or {}) do
            if sp.id == sid then space = sp; break end
        end
        if not space then return nil end
    end
    local tpl = M.get(template_id)
    local cwd = (space and space.cwd and space.cwd ~= "") and space.cwd
        or ((not is_remote and side2.ui.cwd and side2.ui.cwd()) or "")
    local nodes = {}
    local labels = {template = tpl.id}
    if tpl.kind == "editor" then
        local bid = api.buffer()
        nodes = {{is_split = false, kind = "editor", buffer_id = bid}}
        api.focus("editor")
    elseif tpl.kind == "split" then
        local bid = api.buffer()
        local sid = api.terminal_create(cwd, {})
        nodes = {
            {is_split = true, vertical = true, ratio = 0.5, first = 2, second = 3},
            {is_split = false, kind = "editor", buffer_id = bid},
            {
                is_split = false,
                kind = "terminal",
                session_id = sid,
                keep = {enabled = true, template = "shell", cwd = cwd, argv = {}},
            },
        }
        api.focus("terminal")
    else
        local sid = api.terminal_create(cwd, tpl.argv or {})
        nodes = {
            {
                is_split = false,
                kind = "terminal",
                session_id = sid,
                keep = {
                    enabled = tpl.keep and true or false,
                    template = tpl.id,
                    cwd = cwd,
                    harness = tpl.harness or "",
                    argv = tpl.argv or {},
                },
            },
        }
        api.focus("terminal")
    end
    local tid = spaces.tab_create(space.id, {
        title = tpl.title,
        pinned = false,
        nodes = nodes,
        labels = labels,
        meta = "",
    })
    spaces.tab_select(space.id, tid)
    return tid
end

function M.split_leaf(tab, leaf_idx, vertical, new_kind, cwd)
    if not tab or not tab.nodes or #tab.nodes == 0 then return false end
    local nodes = deep_copy_nodes(tab.nodes)
    local idx = math.max(1, math.min(#nodes, leaf_idx or tab.active_leaf or 1))
    if nodes[idx].is_split then
        -- Find first leaf
        for i, n in ipairs(nodes) do
            if not n.is_split then idx = i; break end
        end
    end
    local old_leaf = nodes[idx]
    local new_leaf
    if new_kind == "editor" then
        new_leaf = {is_split = false, kind = "editor", buffer_id = api.buffer()}
        api.focus("editor")
    else
        local sid = api.terminal_create(cwd or "", {})
        new_leaf = {
            is_split = false,
            kind = "terminal",
            session_id = sid,
            keep = {enabled = true, template = "shell", cwd = cwd or "", argv = {}},
        }
        api.focus("terminal")
    end
    local first_idx = #nodes + 1
    local second_idx = #nodes + 2
    nodes[first_idx] = old_leaf
    nodes[second_idx] = new_leaf
    nodes[idx] = {
        is_split = true,
        vertical = vertical and true or false,
        ratio = 0.5,
        first = first_idx,
        second = second_idx,
    }
    spaces.tab_update(tab.id, {
        title = tab.title,
        pinned = tab.pinned,
        active_leaf = second_idx,
        nodes = nodes,
        labels = tab.labels,
        meta = tab.meta,
    })
    return true
end

function M.close_leaf(tab, leaf_idx)
    if not tab or not tab.nodes or #tab.nodes <= 1 then
        if tab then spaces.tab_close(tab.id) end
        return true
    end
    local nodes = deep_copy_nodes(tab.nodes)
    local idx = leaf_idx or tab.active_leaf or 1
    local parent_idx, sibling_idx
    for i, n in ipairs(nodes) do
        if n.is_split then
            if n.first == idx then parent_idx = i; sibling_idx = n.second; break
            elseif n.second == idx then parent_idx = i; sibling_idx = n.first; break end
        end
    end
    if not parent_idx then
        spaces.tab_close(tab.id)
        return true
    end
    -- Replace parent with sibling subtree and compact reachable nodes.
    nodes[parent_idx] = nodes[sibling_idx]
    local compacted = {}
    local map = {}
    local function clone_sub(old_i)
        local n = nodes[old_i]
        local new_i = #compacted + 1
        map[old_i] = new_i
        compacted[new_i] = {}
        if n.is_split then
            local f = clone_sub(n.first)
            local s = clone_sub(n.second)
            compacted[new_i] = {
                is_split = true,
                vertical = n.vertical,
                ratio = n.ratio,
                first = f,
                second = s,
            }
        else
            compacted[new_i] = n
        end
        return new_i
    end
    clone_sub(1)
    local next_leaf = 1
    for i, n in ipairs(compacted) do
        if not n.is_split then next_leaf = i; break end
    end
    spaces.tab_update(tab.id, {
        title = tab.title,
        pinned = tab.pinned,
        active_leaf = next_leaf,
        nodes = compacted,
        labels = tab.labels,
        meta = tab.meta,
    })
    return true
end

return M
