-- Stage 2 dogfood shell verification: exercises full init.lua Spaces/Tabs/SplitTree/Explorer/Palette/Overview/Templates.
local app = dofile(os.getenv("SIDE2_ROOT") .. "/lua/ui/init.lua")
local orig_init, orig_draw = app.init, app.draw

app.init = function(s)
    orig_init(s)
    s._gate_frame = 0
end

app.draw = function(s, w, h, id)
    orig_draw(s, w, h, id)
    s._gate_frame = s._gate_frame + 1
    local f = s._gate_frame
    if f == 1 then
        -- Default Space + Dev Split tab auto-bootstrapped
        local st = side2.spaces.state()
        assert(#st.spaces >= 1 and #st.tabs >= 1, "default space bootstrapped")
        -- Create a second Space and spawn a Shell tab + split right
        local s2 = side2.spaces.create("second", os.getenv("SIDE2_GATE_DIR"), {env = "gate"}, "")
        side2.spaces.select(s2)
        local tpl = side2.ui.load("templates.lua")
        local st2 = side2.spaces.state()
        local sp2
        for _, sp in ipairs(st2.spaces) do if sp.id == s2 then sp2 = sp end end
        assert(sp2, "second space found")
        local t2 = tpl.spawn_tab("shell", sp2)
        assert(t2 > 0, "spawned shell tab")
    elseif f == 2 then
        -- Split active tab right + toggle explorer & palette
        assert(side2.commands.run("pane.split_right", s), "split right ran")
        assert(side2.commands.run("view.explorer_toggle", s) and s.explorer_open, "explorer opened")
        assert(side2.commands.run("palette.open", s), "palette opened")
    elseif f == 3 then
        -- Toggle Mission Control Overview
        assert(side2.commands.run("palette.open", s), "palette closed")
        assert(side2.commands.run("view.overview_toggle", s), "overview opened")
    elseif f == 4 then
        -- Close overview, zoom pane, switch back to Space 1 via command
        assert(side2.commands.run("view.overview_toggle", s), "overview closed")
        assert(side2.commands.run("pane.zoom_toggle", s) and s.zoomed, "zoom toggled")
        assert(side2.commands.run("space.switch_1", s), "switched to space 1")
    elseif f == 5 then
        local st = side2.spaces.state()
        assert(#st.spaces == 2 and #st.tabs >= 2, "two spaces persisted")
        print("dogfood_shell spaces, tabs, splits, explorer, palette, overview verified")
    end
end

return app
