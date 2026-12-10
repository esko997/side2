local cmds = {}
local order = {}
local bindings = {}

local commands = {}
local keys = {}

local function normalize_chord(chord)
    local parts = {}
    local ctrl, shift, alt, super = false, false, false, false
    local main = ""
    for tok in tostring(chord):gmatch("[^+]+") do
        local lo = tok:lower():gsub("^%s+", ""):gsub("%s+$", "")
        if lo == "ctrl" or lo == "control" then ctrl = true
        elseif lo == "shift" then shift = true
        elseif lo == "alt" or lo == "meta" then alt = true
        elseif lo == "super" or lo == "gui" or lo == "cmd" then super = true
        else main = lo end
    end
    if ctrl then parts[#parts + 1] = "ctrl" end
    if shift then parts[#parts + 1] = "shift" end
    if alt then parts[#parts + 1] = "alt" end
    if super then parts[#parts + 1] = "super" end
    parts[#parts + 1] = main
    return table.concat(parts, "+")
end

local function event_chord(ev)
    local parts = {}
    if ev.ctrl then parts[#parts + 1] = "ctrl" end
    if ev.shift then parts[#parts + 1] = "shift" end
    if ev.alt then parts[#parts + 1] = "alt" end
    if ev.super then parts[#parts + 1] = "super" end
    local k = (ev.key or ""):lower()
    if k == "=" or k == "keypad +" then k = "=" end
    if k == "-" or k == "keypad -" then k = "-" end
    parts[#parts + 1] = k
    return table.concat(parts, "+")
end

function commands.register(id, spec)
    assert(type(id) == "string" and type(spec) == "table", "commands.register(id, spec)")
    if not cmds[id] then order[#order + 1] = id end
    spec.id = id
    spec.title = spec.title or id
    spec.category = spec.category or "General"
    cmds[id] = spec
    if spec.shortcut then
        keys.bind(spec.shortcut, id, {when = spec.when})
    end
    return spec
end

function commands.get(id)
    return cmds[id]
end

function commands.list()
    local out = {}
    for _, id in ipairs(order) do
        if cmds[id] then out[#out + 1] = cmds[id] end
    end
    return out
end

function commands.run(id, ctx)
    local c = cmds[id]
    if not c or type(c.run) ~= "function" then return false end
    local ok, res = pcall(c.run, ctx)
    if not ok then
        error("command " .. id .. ": " .. tostring(res))
    end
    return res ~= false
end

function keys.bind(chord, target, opts)
    opts = opts or {}
    local norm = normalize_chord(chord)
    bindings[norm] = bindings[norm] or {}
    -- Replace existing binding for same scope.
    local scope = opts.when or "global"
    for i, b in ipairs(bindings[norm]) do
        if b.when == scope then
            bindings[norm][i] = {target = target, when = scope, chord = chord}
            return
        end
    end
    bindings[norm][#bindings[norm] + 1] = {target = target, when = scope, chord = chord}
end

function keys.unbind(chord, scope)
    local norm = normalize_chord(chord)
    if not scope then bindings[norm] = nil; return end
    local list = bindings[norm]
    if not list then return end
    for i = #list, 1, -1 do
        if list[i].when == scope then table.remove(list, i) end
    end
end

function keys.dispatch(ev, root_state)
    local norm = event_chord(ev)
    local list = bindings[norm]
    if not list then return false end
    local focus = side2.state and side2.state.focus() or "editor"
    -- Prefer focus-specific binding, then global.
    for _, want in ipairs({focus, "global"}) do
        for i = #list, 1, -1 do
            local b = list[i]
            if b.when == want then
                if type(b.target) == "function" then
                    if b.target(root_state, ev) ~= false then return true end
                elseif type(b.target) == "string" then
                    if commands.run(b.target, root_state) then return true end
                end
            end
        end
    end
    return false
end

side2.commands = commands
side2.keys = keys

-- Built-in core commands (can be overridden by shell or ~/.config/side2/init.lua).
commands.register("ui.reload", {
    title = "Reload Lua UI",
    category = "System",
    shortcut = "Ctrl+Shift+R",
    run = function() side2.ui.reload() end,
})
commands.register("daemon.reload", {
    title = "Reload Daemon Lua",
    category = "System",
    shortcut = "Ctrl+Shift+M",
    run = function() side2.ui.daemon_reload() end,
})
commands.register("window.new", {
    title = "New Window",
    category = "Window",
    shortcut = "Ctrl+Shift+N",
    run = function(s)
        side2.window.open({title = "SIDE2 · Workspace", role = "workspace"})
        if s and s._persist then s._persist() end
    end,
})
commands.register("clipboard.copy", {
    title = "Copy Selection",
    category = "Edit",
    shortcut = "Ctrl+Shift+C",
    run = function(s)
        if side2.terminal.copy() then return true end
        -- Backwards compatibility: if nothing selected and script handles CRT, let fallback toggle CRT.
        return false
    end,
})
commands.register("clipboard.paste", {
    title = "Paste Clipboard",
    category = "Edit",
    shortcut = "Ctrl+Shift+V",
    run = function() return side2.terminal.paste() end,
})
commands.register("view.crt_toggle", {
    title = "Toggle CRT Shader Effect",
    category = "View",
    shortcut = "Ctrl+Alt+C",
    run = function(s)
        if s then s.crt = not s.crt end
    end,
})
commands.register("view.zoom_in", {
    title = "Zoom Font In",
    category = "View",
    shortcut = "Ctrl+=",
    run = function() side2.ui.zoom(2) end,
})
commands.register("view.zoom_out", {
    title = "Zoom Font Out",
    category = "View",
    shortcut = "Ctrl+-",
    run = function() side2.ui.zoom(-2) end,
})
commands.register("view.zoom_reset", {
    title = "Reset Font Size",
    category = "View",
    shortcut = "Ctrl+0",
    run = function() side2.ui.zoom(0) end,
})
commands.register("focus.toggle", {
    title = "Switch Editor / Terminal Focus",
    category = "Navigation",
    shortcut = "Ctrl+Tab",
    run = function()
        local f = side2.state.focus()
        side2.state.focus(f == "editor" and "terminal" or "editor")
    end,
})
commands.register("focus.editor", {
    title = "Focus Editor",
    category = "Navigation",
    shortcut = "Alt+H",
    run = function() side2.state.focus("editor") end,
})
commands.register("focus.terminal", {
    title = "Focus Terminal",
    category = "Navigation",
    shortcut = "Alt+L",
    run = function() side2.state.focus("terminal") end,
})

return {commands = commands, keys = keys}
