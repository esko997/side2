local d, api = side2.draw, side2.state
return {
    init = function(s)
        s.frame = 0
        s.timer_fired = false
        s.cmd_ran = false
        s.t1 = api.terminal_create(os.getenv("SIDE2_GATE_DIR"), {"/bin/sh", "-c", "echo LEFT_TERM; sleep 10"})
        s.t2 = api.terminal_create(os.getenv("SIDE2_GATE_DIR"), {"/bin/sh", "-c", "echo RIGHT_TERM; sleep 10"})
        assert(s.t1 > 0 and s.t2 > 0 and s.t1 ~= s.t2, "created two distinct terminals")
        s.space = side2.spaces.create("multi", os.getenv("SIDE2_GATE_DIR"), {role = "test"}, "")
        s.tab = side2.spaces.tab_create(s.space, {
            title = "Split",
            nodes = {
                {is_split = true, vertical = true, ratio = 0.5, first = 2, second = 3},
                {is_split = false, kind = "terminal", session_id = s.t1},
                {is_split = false, kind = "terminal", session_id = s.t2},
            },
        })
        local st = side2.spaces.state()
        assert(#st.spaces == 1 and #st.tabs == 1 and #st.tabs[1].nodes == 3, "spaces state synced")
        side2.clipboard.set("side2-clip-test")
        assert(side2.clipboard.get() == "side2-clip-test", "clipboard roundtrip")
        local base = side2.ui.font_size()
        local px = side2.ui.zoom(2)
        assert(px == base + 2 and side2.ui.font_size() == base + 2, "font zoom in")
        assert(side2.ui.zoom(0) == 14, "font zoom reset")
        side2.commands.register("test.ping", {
            title = "Test Ping",
            category = "Test",
            run = function() s.cmd_ran = true end,
        })
        assert(side2.commands.run("test.ping") and s.cmd_ran, "command registry")
        side2.ui.after(1, function() s.timer_fired = true end)
    end,
    draw = function(s, w, h)
        s.frame = s.frame + 1
        local half = math.floor(w / 2)
        d.rect(0, 0, w, h, 0x11161bff)
        d.terminal(s.t1, 4, 4, math.max(1, half - 8), math.max(1, h - 8))
        d.terminal(s.t2, half + 4, 4, math.max(1, w - half - 8), math.max(1, h - 8))
        if s.frame == 5 then
            assert(s.timer_fired, "side2.ui.after timer fired")
            print("multi_view primitives verified")
        end
    end,
}
