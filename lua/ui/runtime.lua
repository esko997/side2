local d = side2.draw
local windows, modules = {}, {}
local current, scope
local ui = {}
side2.ui = ui
ui.request_animation_frame=d.request_animation_frame

local function window(id)
    windows[id] = windows[id] or {panes={}, hits={}, x=-1, y=-1}
    return windows[id]
end
local function inside(r,x,y)
    return x>=r.x and x<r.x+r.w and y>=r.y and y<r.y+r.h
end
local function load_module(path)
    local chunk, err = loadfile(path)
    if not chunk then return {error=err} end
    local ok, mod = pcall(chunk)
    if not ok then return {error=tostring(mod)} end
    if type(mod)~="table" or type(mod.draw)~="function" then return {error="Pane needs draw(state, ctx, rect)"} end
    return mod
end
local function invoke(p, name, ...)
    local fn = modules[p.path][name]
    if not fn or p.error then return end
    local ok, result = pcall(fn, p.state, ...)
    if not ok then p.error=tostring(result); return end
    return result
end
function ui.state(name) local p=current and current.panes[name];return p and p.state end
function ui.hit(id,x,y,w,h)
    local cx,cy,cw,ch=d.clip()
    local key=(scope or "").."/"..tostring(id)
    local r={x=math.max(cx,x),y=math.max(cy,y),key=key}
    r.w=math.min(cx+cw,x+w)-r.x
    r.h=math.min(cy+ch,y+h)-r.y
    current.hits[#current.hits+1]=r
    local clicked=current.clicked==key
    if clicked then current.clicked=nil end
    return {hovered=inside(r,current.x,current.y),pressed=current.pressed==key,clicked=clicked}
end
function ui.mount(name,r,path)
    path=path or SIDE2_UI_DIR.."/panes/"..name..".lua"
    local p=current.panes[name]
    if not p then
        modules[path]=modules[path] or load_module(path)
        p={path=path,state={},error=modules[path].error}
        current.panes[name]=p
        invoke(p,"init")
    end
    current.order[#current.order+1]=p
    p.rect=r
    local _,_,_,_,depth=d.clip()
    d.push_clip(r.x,r.y,r.w,r.h)
    local parent=scope
    scope=name
    local before=d.shader_scope()
    invoke(p,"draw",d,r)
    while d.shader_scope()>before do d.pop_shader() end
    scope=parent
    d.restore_clip(depth)
    if p.error then
        d.push_clip(r.x,r.y,r.w,r.h)
        d.rect(r.x,r.y,r.w,r.h,0x792f3cff,4)
        d.text(r.x+5,r.y+2,name.."  "..p.error,0xffffffff)
        d.pop_clip()
    end
    return p.state,p.error
end
function side2_wrap(root)
    local draw,event,reload=root.draw,root.on_event,root.on_reload
    root.draw=function(s,w,h,id)
        current=window(id);current.hits={};current.order={};scope=nil
        for _,p in pairs(current.panes) do p.rect=nil end
        draw(s,w,h,id)
        current.clicked=nil
    end
    root.on_event=function(s,ev)
        current=window(ev.window)
        local pointer=ev.kind~="key" and ev.kind~="text"
        if pointer then
            current.x,current.y=ev.x,ev.y
            local target
            for i=#current.hits,1,-1 do
                if inside(current.hits[i],ev.x,ev.y) then target=current.hits[i].key;break end
            end
            if ev.kind=="down" then current.pressed=target
            elseif ev.kind=="up" then
                if current.pressed==target then current.clicked=target end
                current.pressed=nil
            end
        end
        for i=#(current.order or {}),1,-1 do
            local p=current.order[i]
            if p.rect and (not pointer or inside(p.rect,ev.x,ev.y)) and invoke(p,"on_event",ev) then return true end
        end
        return event and event(s,ev)
    end
    root.on_reload=function(s)
        for path in pairs(modules) do modules[path]=load_module(path) end
        for _,w in pairs(windows) do
            for _,p in pairs(w.panes) do p.error=modules[p.path].error;invoke(p,"on_reload") end
        end
        if reload then reload(s) end
    end
    local changed=root.on_windows
    root.on_windows=function(s)
        local alive={}
        for _,id in ipairs(side2.window.list()) do alive[id]=true end
        for id in pairs(windows) do if not alive[id] then windows[id]=nil end end
        if changed then changed(s) end
    end
    return root
end
