local api,ui=side2.state,side2.ui
return {
    init=function(s) s.offset=0 end,
    on_event=function(s,ev)
        if ev.kind=="wheel" then s.offset=math.max(0,s.offset-math.floor(ev.delta));return true end
    end,
    draw=function(s,d,r)
        local sessions=api.summaries()
        local active=api.info().session
        local h=r.h-8
        local add=ui.hit("add",r.x+3,r.y+3,h,h)
        d.border(r.x+3,r.y+3,h,h,add.hovered and 0x354b49ff or 0x232f35ff,4,1,0x59716aff)
        local cx,cy=r.x+3+h/2,r.y+3+h/2
        d.line(cx-4,cy,cx+4,cy,1.5,0xd8e9e4ff)
        d.line(cx,cy-4,cx,cy+4,1.5,0xd8e9e4ff)
        if add.clicked then api.terminal();return end
        local x=r.x+h+12
        local step=math.max(54,h*2)
        local visible=math.max(1,math.floor((r.w-h-12)/step))
        s.offset=math.min(s.offset,math.max(0,#sessions-visible))
        for i=s.offset+1,math.min(#sessions,s.offset+visible) do
            local t=sessions[i]
            local hit=ui.hit(t.id,x,r.y+3,step-4,h)
            local chosen=t.id==active
            d.gradient(x,r.y+3,step-4,h,hit.hovered and 0x395054ff or 0x29383eff,0x20292fff,false,4)
            if chosen then d.rect(x+4,r.y+h,step-12,2,0x94dec3ff,1) end
            d.circle(x+8,cy,3,t.alive and 0x94dec3ff or 0x83909aff)
            d.text(x+15,r.y+3,tostring(t.id),0xe5ecf0ff)
            if t.unread then d.circle(x+step-11,r.y+9,3,0xf2b46dff) end
            if hit.clicked then api.terminal(t.id) end
            x=x+step
        end
    end
}
