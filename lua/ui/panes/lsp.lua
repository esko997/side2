return {draw=function(s,d,r)
    local keymap=side2.ui.state("keymap")
    if not keymap or not(keymap.hover or keymap.completions) then return end
    local rows={}
    if keymap.hover then
        for line in (keymap.hover.."\n"):gmatch("(.-)\n") do rows[#rows+1]=line;if #rows==8 then break end end
    else
        local first=math.max(1,keymap.choice-7)
        for i=first,math.min(#keymap.completions,first+7) do
            rows[#rows+1]=(i==keymap.choice and "› " or "  ")..keymap.completions[i].label
        end
    end
    if #rows==0 then rows[1]="No results" end
    local line=side2.state.info().line+4;local width=math.min(r.w,500);local height=math.min(r.h,line*#rows+12)
    d.shadow(r.x,r.y,width,height,6,8,0x00000077);d.border(r.x,r.y,width,height,0x27343eff,6,1,0x718a91ff)
    d.push_clip(r.x+4,r.y+4,width-8,height-8)
    for i,label in ipairs(rows) do d.text(r.x+8,r.y+5+(i-1)*line,label,0xe5ecf0ff) end
    d.pop_clip()
end}
