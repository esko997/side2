local api = side2.state
local function active_root()
    if os.getenv("SIDE2_WORKSPACE") and os.getenv("SIDE2_WORKSPACE") ~= "" then
        return os.getenv("SIDE2_WORKSPACE")
    end
    if side2.spaces and side2.spaces.state then
        local ws = side2.spaces.state()
        for _, sp in ipairs(ws.spaces or {}) do
            if sp.id == ws.active_space_id and sp.cwd and sp.cwd ~= "" then
                return sp.cwd
            end
        end
    end
    return "."
end

local function refresh(s)
    s.root = active_root()
    s.items = {}
    for _, mode in ipairs(s.mode == "context" and {"symbols", "buffers", "sessions"} or {s.mode}) do
        local items = api.search(mode, s.query, s.root, mode == "symbols")
        for _, item in ipairs(items) do
            item.mode = mode
            s.items[#s.items + 1] = item
        end
    end
    s.index = 1
end

local function activate(s)
    local item = s.items[s.index]
    if not item then return end
    if item.session > 0 then
        api.terminal(item.session)
        api.focus("terminal")
    elseif item.mode == "buffers" then
        api.buffer(item.buffer)
        api.focus("editor")
    else
        side2.editor.jump(item.path, item.line, item.col)
    end
    s.mode = nil
end

return {
    open = function(s, mode)
        s.mode = mode
        s.query = ""
        refresh(s)
        return true
    end,

    on_event = function(s, e)
        -- Plain Ctrl+P only opens the file picker from the editor; terminals keep
        -- every plain Ctrl+<letter>. Ctrl+Shift+F (grep) and Alt+P (files) are
        -- global commands registered in init.lua (picker.grep / picker.files).
        if e.kind == "key" and e.ctrl and not e.alt and (
            (e.key == "P" and not e.shift and not s.mode and api.focus() == "editor")
            or (e.shift and e.key == "O")) then
            s.mode = e.key == "P" and "files" or "context"
            s.query = ""
            refresh(s)
            return true
        end
        if not s.mode then return end
        if e.kind == "text" then
            s.query = s.query .. e.key
            refresh(s)
        elseif e.kind == "key" then
            if e.key == "Escape" then s.mode = nil
            elseif e.key == "Backspace" then
                s.query = s.query:gsub("[^\128-\191][\128-\191]*$", "")
                refresh(s)
            elseif e.key == "Down" or (e.ctrl and e.key == "N") then
                s.index = math.min(#s.items, s.index + 1)
            elseif e.key == "Up" or (e.ctrl and e.key == "P") then
                s.index = math.max(1, s.index - 1)
            elseif e.key == "Return" and e.ctrl then
                if side2.commands and side2.commands.run then
                    local res_state = side2.ui.state("results")
                    local mod = side2.ui.load("panes/results.lua")
                    if res_state and mod and mod.set_search then
                        mod.set_search(res_state, s.query, s.items)
                    end
                    side2.commands.run("view.results_open")
                end
                s.mode = nil
            elseif e.key == "Return" then
                activate(s)
            end
        end
        return true
    end,

    draw = function(s, d, r)
        if not s.mode then return end
        local line = (api.info().ui_line or api.info().line) + 8
        local w = math.min(740, r.w * 0.8)
        local count = math.min(#s.items, math.max(0, math.min(12, math.floor(r.h * 0.7 / line) - 2)))
        local x, y = math.floor((r.w - w) / 2), math.floor(r.h * 0.12)
        local h = (count + 2) * line + 16
        d.shadow(x, y, w, h, 8, 14, 0x000000aa)
        d.border(x, y, w, h, 0x1c232bff, 8, 1, 0x32404aff)
        d.push_clip(x + 6, y + 4, w - 12, h - 8)
        local host_lbl = (side2.hosts and side2.hosts.active_label and side2.hosts.active_label()) or "Local"
        local header = ("%s · %d   (%s · %s)   Ctrl+Enter -> Results"):format(s.mode, #s.items, host_lbl, s.root or ".")
        d.text(x + 12, y + 6, header, 0x94dec3ff)
        d.border(x + 8, y + line + 4, w - 16, line, 0x10151bff, 5, 1, 0x94dec3ff)
        d.text(x + 14, y + line + 7, s.query, 0xe5ecf0ff)
        local first = math.max(1, s.index - count + 1)
        for j = 1, count do
            local i = first + j - 1
            local item = s.items[i]
            local yy = y + (j + 1) * line + 8
            if i == s.index then d.rect(x + 8, yy, w - 16, line, 0x263440ff, 5) end
            d.text(x + 14, yy + 3, item.label .. "   " .. item.detail, 0xe5ecf0ff)
            if side2.ui.hit("item" .. i, x + 8, yy, w - 16, line).clicked then
                s.index = i
                activate(s)
                break
            end
        end
        d.pop_clip()
    end,
}
