-- Events are bound to this disposable client's SDL window.
local ffi=require("ffi")
if not pcall(ffi.typeof,"Side2TestEvent") then
    ffi.cdef[[typedef union { uint32_t u[32]; float f[32]; char bytes[128]; } Side2TestEvent;
      bool SDL_PushEvent(Side2TestEvent*); void* SDL_GetWindowFromID(unsigned int);
      bool SDL_GetWindowSize(void*,int*,int*);]]
end
local function event(id,kind)
    local e=ffi.new("Side2TestEvent[1]")
    e[0].u[0]=kind; e[0].u[4]=id
    return e
end
-- SDL may dispatch after this Lua call returns.
local pending_text={}
return {
 text=function(id,value)
    local e=event(id,0x303)
    pending_text[#pending_text+1]=value
    ffi.cast("const char **",e[0].bytes+24)[0]=value
    assert(ffi.C.SDL_PushEvent(e))
 end,
 click=function(id,x,y,vw,vh)
    local size=ffi.new("int[2]")
    assert(ffi.C.SDL_GetWindowSize(ffi.C.SDL_GetWindowFromID(id),size,size+1))
    for _,kind in ipairs({0x401,0x402}) do
        local e=event(id,kind);e[0].u[6]=kind==0x401 and 257 or 1
        e[0].f[7]=x*size[0]/vw;e[0].f[8]=y*size[1]/vh
        assert(ffi.C.SDL_PushEvent(e))
    end
 end,
 key=function(id,scan,mods)
    local e=event(id,0x300);e[0].u[6]=scan;e[0].u[8]=mods or 0
    assert(ffi.C.SDL_PushEvent(e))
 end
}
