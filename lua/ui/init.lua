local d, api = side2.draw, side2.state
local default_split = 0.5
local accent = 0x94dec3ff

local function select_id(ids, preferred)
    for _, id in ipairs(ids) do
        if id == preferred then return id end
    end
    return ids[1]
end

local function persist(s)
    api.layout_set(("side2/1 %s %d %d %.4f"):format(api.focus(), s.term, s.buf, s.split))
end

return {
    init = function(s)
        local layout = api.layout_get()
        local focus, term, buf, split = layout:match("^side2/1 (%a+) (%d+) (%d+) ?([%d.]*)$")
        s.split = math.max(0.1, math.min(0.9, tonumber(split) or default_split))
        s.default_split = default_split
        s.term = api.terminal(select_id(api.sessions(), tonumber(term)))
        s.buf = api.buffer(select_id(api.buffers(), tonumber(buf)))
        api.focus(focus == "terminal" and "terminal" or "editor")
        if layout == "" then persist(s) end
    end,

    on_reload = function(s)
        if s.default_split ~= default_split then
            s.split = math.max(0.1, math.min(0.9, default_split))
            s.default_split = default_split
            persist(s)
        end
    end,

    on_focus = function(s, name)
        if api.focus() ~= name then
            api.focus(name)
            persist(s)
        end
    end,

    draw = function(s, w, h)
        local info = api.info()
        local line = info.line
        local pad = math.ceil(line * 0.65)
        local header, footer = line + 2*pad, line + pad
        local split = math.floor(w * s.split)
        local paper, shell = 0x171c22ff, 0x11161bff
        local muted, ink = 0x96a4afff, 0xe5ecf0ff
        local path = info.path ~= "" and info.path or "Scratch"
        local function label(x, y, value, color) d.text(x, y, value, color) end

        d.rect(0, 0, split, h-footer, paper)
        d.rect(split, 0, w-split, h-footer, shell)
        d.rect(split-1, 0, 1, h-footer, 0x36424aff)
        d.rect(0, header-1, w, 1, 0x303b43ff)
        local active_x = info.focus == "editor" and 0 or split
        d.rect(active_x+pad, header-2, line*2, 2, accent, 1)
        d.push_clip(0,0,split,header)
        label(pad, pad, path:match("[^/]+$") or path, ink)
        d.pop_clip()
        label(split+pad, pad, "Terminal  "..s.term, ink)
        local body = math.max(1, h-header-footer-pad*2)
        d.editor(s.buf, pad, header+pad, math.max(1,split-pad*2), body)
        d.terminal(s.term, split+pad, header+pad, math.max(1,w-split-pad*2), body)

        d.rect(0, h-footer, w, footer, 0x232d34ff)
        local status = ("Connected   /   %s   /   rev %d   byte %d   /   UI %d   /   %s%s")
            :format(info.focus, info.revision, info.cursor, info.reloads,
                    info.dirty and "Modified  " or "", path)
        label(pad, h-footer+math.floor(pad/2), info.notice ~= "" and info.notice or status, muted)
    end,
}

