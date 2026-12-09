local base = dofile(os.getenv("SIDE2_ROOT").."/lua/ui/init.lua")
local stage = os.getenv("SIDE2_STAGE")
local original_init, original_draw = base.init, base.draw
local secondary, frames = nil, 0
base.init = function(s)
    original_init(s)
    local ids = side2.window.list()
    if stage == "open" then
        assert(#ids == 1)
        base.on_new_window(s)
    elseif stage == "close" then
        assert(#ids == 2 and side2.window.describe(ids[2]).title == "SIDE2 · Workspace")
        secondary = ids[2]
    else assert(#ids == 1) end
end
base.draw = function(s,w,h,id)
    original_draw(s,w,h,id)
    if stage == "close" then
        if id == secondary then
            frames = frames + 1
            if frames == 4 then side2.window.close(id) end
        elseif frames >= 4 then assert(#side2.window.list() == 1) end
    end
end
return base
