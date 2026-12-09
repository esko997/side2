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
    local rows = {("side2/1 %s %d %d %.4f"):format(api.focus(), s.term, s.buf, s.split)}
    local function escape(v) return (v:gsub("[^%w ]", function(c) return ("%%%02x"):format(c:byte()) end)) end
    for _, id in ipairs(side2.window.list()) do
        local w = side2.window.describe(id)
        rows[#rows + 1] = ("%d %d %s|%s"):format(w.width, w.height, escape(w.role), escape(w.title))
    end
    api.layout_set(table.concat(rows, "\n"))
end

return {
    init = function(s)
        local layout = api.layout_get()
        local focus, term, buf, split = layout:match("^[^\n]*"):match("^side2/1 (%a+) (%d+) (%d+) ?([%d.]*)$")
        s.split = math.max(0.1, math.min(0.9, tonumber(split) or default_split))
        s.default_split = default_split
        s.term = api.terminal(select_id(api.sessions(), tonumber(term)))
        s.buf = api.buffer(select_id(api.buffers(), tonumber(buf)))
        api.focus(focus == "terminal" and "terminal" or "editor")
        local primary = side2.window.list()[1]
        if primary then
            local function unescape(v) return (v:gsub("%%(%x%x)", function(c) return string.char(tonumber(c, 16)) end)) end
            for width, height, role, title in layout:gmatch("\n(%d+) (%d+) ([^|\n]*)|([^\n]*)") do
                local opts = {width=tonumber(width),height=tonumber(height),role=unescape(role),title=unescape(title)}
                if primary then
                    side2.window.configure(primary, opts.width, opts.height, opts.role)
                    side2.window.set_title(primary, opts.title)
                    primary = nil
                else side2.window.open(opts) end
            end
        end
        if layout == "" then persist(s) end
    end,

    on_new_window = function(s)
        side2.window.open({title="SIDE2 · Workspace", role="workspace"})
        persist(s)
    end,
    on_windows = persist,
    on_crt = function(s) s.crt=not s.crt end,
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
        if s.crt then d.push_shader("shaders/effects/crt.frag") end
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
        local timeline_h = line + 10
        d.shadow(split+pad,header+2,w-split-pad*2,timeline_h,4,3,0x00000066)
        side2.ui.mount("timeline",{x=split+pad,y=header,w=math.max(1,w-split-pad*2),h=timeline_h})
        local selected = api.info().session
        if selected~=s.term then s.term=selected;persist(s) end
        local body = math.max(1, h-header-footer-pad*2)
        local buffer=api.info().buffer
        if buffer~=s.buf then s.buf=buffer;persist(s) end
        d.editor(s.buf, pad, header+pad, math.max(1,split-pad*2), body)
        local terminal={x=split+pad,y=header+pad+timeline_h,w=math.max(1,w-split-pad*2),h=math.max(1,body-timeline_h)}
        d.terminal(s.term,terminal.x,terminal.y,terminal.w,terminal.h)
        side2.ui.mount("terminal_links",terminal,SIDE2_UI_DIR.."/overlays/terminal_links.lua")
        local active_buffer=api.info().buffer
        if active_buffer~=s.buf then s.buf=active_buffer;persist(s) end

        d.rect(0, h-footer, w, footer, 0x232d34ff)
        local status = ("Connected   /   %s   /   rev %d   byte %d   /   UI %d   /   %s%s")
            :format(info.focus, info.revision, info.cursor, info.reloads,
                    info.dirty and "Modified  " or "", path)
        local keymap = side2.ui.mount("keymap",{x=pad,y=h-footer+2,w=math.max(64,math.floor(w/4)),h=footer-4},SIDE2_UI_DIR.."/keymap_modal.lua")
        label(pad+(keymap.width or 80)+pad, h-footer+math.floor(pad/2), info.notice ~= "" and info.notice or status, muted)
        if info.diagnostics>0 then
            local badge=tostring(info.diagnostics).." diagnostics";local bw=d.measure_text(badge)+14
            d.rect(w-bw-pad,h-footer+2,bw,footer-4,0x503b3fff,5);label(w-bw-pad+7,h-footer+2,badge,ink)
        end
        side2.ui.mount("lsp",{x=pad,y=header+pad,w=math.max(1,split-pad*2),h=body})
        side2.ui.mount("picker",{x=0,y=0,w=w,h=h})
        side2.ui.mount("question",{x=0,y=0,w=w,h=h})
        if s.crt then d.pop_shader() end
    end,
}

