local api=side2.state
local function answer(s,p,i)
    local ok,result=pcall(api.answer,p.id,p.epoch,i)
    if ok and result==(i==-1 and "cancelled" or "answered") then
        s.error=nil
    else
        s.error="Answer failed — "..tostring(result or "host disconnected")
        s.error_id,s.error_epoch=p.id,p.epoch
    end
end
return {
 on_event=function(s,e)
    if e.kind=="text" and s.swallow==e.key then s.swallow=nil;return true end
    if e.kind=="key" then s.swallow=nil end
    local p=api.prompt();if not p then return end
    if e.kind=="key" and e.key=="Escape" then answer(s,p,-1)
    elseif e.kind=="key" or e.kind=="text" then
        local i=tonumber(e.key)
        if i and i>=1 and i<=#p.options and i==math.floor(i) then
            if e.kind=="key" then s.swallow=e.key end
            answer(s,p,i-1)
        end
    end
    return true
 end,
 draw=function(s,d,r)
    local p=api.prompt();s.prompt=p
    if not p then s.error=nil;return end
    if p.id~=s.error_id or p.epoch~=s.error_epoch then s.error=nil end
    local line=api.info().line;local w=math.max(1,math.min(600,r.w-20));local rows={""}
    for word in p.question:gmatch("%S+") do
        local prev=rows[#rows];local next_line=prev=="" and word or prev.." "..word
        if prev~="" and d.measure_text(next_line)>w-32 then
            rows[#rows+1]=word
        else rows[#rows]=next_line end
    end
    local maxrows=math.max(1,math.floor((r.h-40-(#p.options+1)*(line+4))/line))
    local lines=math.min(maxrows,#rows)
    local button=math.max(line+3,math.min(52,math.floor((r.h-40-(lines+1)*line)/(#p.options+1))))
    local h=math.min(r.h,(lines+1)*line+(#p.options+1)*button+16)
    local x,y=(r.w-w)/2,(r.h-h)/2
    d.rect(0,0,r.w,r.h,0x080d13aa);d.shadow(x,y,w,h,9,16,0x000000aa)
    d.border(x,y,w,h,0x212d36ff,9,1,0x82aa9eff);d.push_clip(x+8,y+4,w-16,h-8)
    for i=1,lines do d.text(x+16,y+8+(i-1)*line,rows[i],0xf0f2f3ff) end
    for i=1,#p.options+1 do
        local yy=y+8+lines*line+(i-1)*button
        local hit=side2.ui.hit(p.id.."/"..p.epoch.."/"..i,x+12,yy,w-24,button-3)
        d.rect(x+12,yy,w-24,button-3,hit.hovered and 0x45665dff or 0x304541ff,5)
        d.text(x+24,yy+math.max(1,(button-line-3)/2),p.options[i] and (i.."   "..p.options[i]) or "Esc   Cancel",0xe5eeeaff)
        if hit.clicked then answer(s,p,p.options[i] and i-1 or -1);break end
    end
    if s.error then d.text(x+16,y+h-line-8,s.error,0xf27d72ff) end
    d.pop_clip()
 end
}
