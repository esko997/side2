local root=os.getenv("SIDE2_ROOT")
local path=os.getenv("SIDE2_GATE_DIR").."/modal.txt"
local input=dofile(root.."/tests/sdl_input.lua")
local editor,api=side2.editor,side2.state
return {
 init=function(s) api.buffer();api.focus("editor");s.phase=1 end,
 draw=function(s,w,h,id)
    side2.draw.editor(api.info().buffer,0,0,w,h-32)
    local state,err=side2.ui.mount("keymap",{x=0,y=h-32,w=w,h=32},SIDE2_UI_DIR.."/keymap_modal.lua")
    assert(not err,err)
    assert(not state.message,state.message)
    local function text(k) input.text(id,k) end
    local function escape() input.key(id,41) end
    local function enter() input.key(id,40) end
    local function check(mode,expected,cursor)
        local t,p=editor.snapshot()
        assert(state.mode==mode and t==expected and p==cursor,
            ("mode %s, text %q, byte %d; expected %s, %q, %d"):format(state.mode,t,p,mode,expected,cursor))
    end
    if s.phase==1 then
        check("NORMAL","",0);text("i")
    elseif s.phase==2 then
        check("INSERT","",0);text("écho beta");escape();text("0vl");s.state=state;input.key(id,21,0x41)
    elseif s.phase==3 then
        check("VISUAL","écho beta",2);assert(s.state==state and state.anchor==0 and api.info().reloads>0)
        text("d")
    elseif s.phase==4 then
        check("NORMAL","ho beta",0);text("u")
    elseif s.phase==5 then
        check("NORMAL","écho beta",2);input.key(id,21,0x40)
    elseif s.phase==6 then
        check("NORMAL","ho beta",0);text("webyypGdd");text(":w "..path);enter()
    elseif s.phase==7 then
        check("NORMAL","ho beta",0);assert(not api.info().dirty and api.info().path==path)
        text("o");text("next");escape();text("ggO");text("top");escape();text("G0khj$xa");text("!");escape()
    elseif s.phase==8 then
        check("NORMAL","top\nho beta\nnex!",15)
        text(":e "..path..".other");enter()
    elseif s.phase==9 then
        check("NORMAL","",0);text(":e "..path);enter()
    elseif s.phase==10 then
        check("NORMAL","top\nho beta\nnex!",15)
        print("modal transitions, visual UTF-8 deletion, reload, undo/redo, commands and file switching verified")
    end
    s.phase=s.phase+1
 end
}
