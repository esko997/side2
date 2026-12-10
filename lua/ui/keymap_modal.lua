local editor, api = side2.editor, side2.state

-- Positions are zero-based byte offsets into a daemon-validated UTF-8 buffer.
local function continuation(t,p)
    local b=t:byte(p+1)
    return b and b>=128 and b<192
end
local function previous(t,p)
    p=math.max(0,p-1)
    while p>0 and continuation(t,p) do p=p-1 end
    return p
end
local function following(t,p)
    p=math.min(#t,p+1)
    while continuation(t,p) do p=p+1 end
    return p
end
local function first(t,p)
    while p>0 and t:byte(p)~=10 do p=p-1 end
    return p
end
local function limit(t,p)
    return (t:find("\n",p+1,true) or (#t+1))-1
end
local function class(t,p)
    local c=t:sub(p+1,p+1)
    if c=="" or c:match("%s") then return "space" end
    if c:byte()>=128 or c:match("[%w_]") then return "word" end
    return "punctuation"
end
local function motion(t,p,k)
    local a,b=first(t,p),limit(t,p)
    if k=="h" then return math.max(a,previous(t,p)) end
    if k=="l" then return math.min(math.max(a,previous(t,b)),following(t,p)) end
    if k=="0" then return a end
    if k=="$" then return math.max(a,previous(t,b)) end
    if k=="gg" then return 0 end
    if k=="G" then return first(t,#t>0 and t:byte(#t)==10 and #t-1 or #t) end
    if k=="j" or k=="k" then
        if (k=="j" and b==#t) or (k=="k" and a==0) then return p end
        local dest=k=="j" and b+1 or first(t,a-1)
        local stop=limit(t,dest)
        while a<p and following(t,dest)<stop do a=following(t,a);dest=following(t,dest) end
        return dest
    end
    if k=="b" then
        p=previous(t,p)
        while p>0 and class(t,p)=="space" do p=previous(t,p) end
        local kind=class(t,p)
        while p>0 and class(t,previous(t,p))==kind do p=previous(t,p) end
        return p
    end
    if k=="w" then
        local kind=class(t,p)
        while p<#t and class(t,p)==kind do p=following(t,p) end
        while p<#t and class(t,p)=="space" do p=following(t,p) end
        return p
    end
    if k=="e" then
        p=following(t,p)
        while p<#t and class(t,p)=="space" do p=following(t,p) end
        local kind=class(t,p)
        while following(t,p)<#t and class(t,following(t,p))==kind do p=following(t,p) end
        return p
    end
end
local function move(old,new)
    if old~=new then
        if editor.set_cursor then editor.set_cursor(new)
        else editor.replace(old,old,"",new) end
    end
end
local function normal(s,buffer_changed)
    s.mode="NORMAL";s.pending=nil;s.anchor=nil;s.command=""
    if not buffer_changed then editor.select() end
end
local function selected(s,t,p)
    local anchor=math.min(s.anchor or p,#t)
    while continuation(t,anchor) do anchor=anchor-1 end
    return math.min(p,anchor),following(t,math.max(p,anchor))
end
local function action(s,k)
    local t,p=editor.snapshot()
    if s.pending==" " and k=="h" then s.pending=" h";return end
    if s.pending then
        k=s.pending..k;s.pending=nil
    elseif k=="g" or (s.mode=="NORMAL" and (k==" " or k=="d" or k=="y" or k=="c" or k=="[" or k=="]")) then
        s.pending=k;return
    end
    if k=="K" then s.hover=editor.hover();return end
    if k=="gd" then local path,line,col=editor.definition();if path then editor.jump(path,line,col) end;return end
    if k=="]h" or k=="[h" or k==" ha" or k==" hr" then
        local hunks=editor.proposals()
        if #hunks==0 then return end
        table.sort(hunks,function(a,b) return a.start<b.start end)
        local chosen
        if k=="]h" then
            for _,h in ipairs(hunks) do if h.start>p then chosen=h;break end end
            chosen=chosen or hunks[1]
        elseif k=="[h" then
            for _,h in ipairs(hunks) do if h.start<p then chosen=h end end
            chosen=chosen or hunks[#hunks]
        else
            for _,h in ipairs(hunks) do if h.start<=p and p<=h.finish then chosen=h;break end end
            if chosen then editor.resolve_hunk(chosen.id,chosen.index,k==" ha") end
            return
        end
        move(p,chosen.start);return
    end
    if k=="]f" or k=="[f" then editor.ast_move(k=="]f" and "next_def" or "prev_def");return end
    local dest=motion(t,p,k)
    if dest then
        move(p,dest)
        if s.mode=="VISUAL" then editor.select(selected(s,t,dest)) end
        return
    end
    if s.mode=="VISUAL" then
        if k=="d" or k=="x" or k=="y" or k=="c" then
            local a,b=selected(s,t,p)
            s.register=t:sub(a+1,b);s.linewise=false
            if k~="y" then editor.replace(a,b,"",a) else move(p,a) end
            normal(s);if k=="c" then s.mode="INSERT" end
        elseif k=="v" then normal(s) end
        return
    end
    local a,b=first(t,p),limit(t,p)
    if k=="v" then
        s.mode="VISUAL";s.anchor=p;editor.select(selected(s,t,p))
    elseif k==":" then
        s.mode="COMMAND";s.command="";s.message=nil
    elseif k=="i" or k=="a" or k=="O" or k=="o" then
        if k=="a" then move(p,math.min(b,following(t,p)))
        elseif k=="O" then editor.replace(a,a,"\n",a)
        elseif k=="o" then editor.replace(b,b,"\n",b+1) end
        s.mode="INSERT"
    elseif k=="x" and p<b then
        local n=following(t,p)
        s.register=t:sub(p+1,n);s.linewise=false
        editor.replace(p,n,"",n==b and math.max(a,previous(t,p)) or p)
    elseif k=="cc" then
        editor.replace(a,b,"",a);s.mode="INSERT"
    elseif k=="dd" or k=="yy" then
        s.register=t:sub(a+1,b);s.linewise=true
        if k=="dd" then
            local start=(b==#t and a>0) and a-1 or a
            editor.replace(start,math.min(#t,b+1),"",start==a and a or first(t,start))
        end
    elseif k=="p" and s.register then
        if s.linewise then
            if #t==0 then editor.replace(0,0,s.register,0)
            elseif b==#t then editor.replace(b,b,"\n"..s.register,b+1)
            else editor.replace(b+1,b+1,s.register.."\n",b+1) end
        else
            local n=math.min(b,following(t,p))
            editor.replace(n,n,s.register,n+previous(s.register,#s.register))
        end
    elseif k=="u" then editor.undo() end
end
local function event(s,ev)
    if ev.kind~="text" and ev.kind~="key" then return end
    local info=api.info()
    if info.focus~="editor" or info.save_prompt then return end
    if s.buffer~=info.buffer then normal(s,true);s.buffer=info.buffer end
    local k=ev.key
    if ev.kind=="key" then
        if s.hover or s.completions then
            if s.completions and k=="Return" then
                local v=s.completions[s.choice];local _,p=editor.snapshot()
                if v then editor.replace(p,p,v.text,p+#v.text) end
            elseif s.completions and (k=="Down" or k=="Up") then
                s.choice=math.max(1,math.min(#s.completions,s.choice+(k=="Down" and 1 or -1)));return true
            end
            s.hover=nil;s.completions=nil
            if k=="Escape" or k=="Return" then return true end
        end
        if ev.ctrl and not ev.shift and not ev.alt and k=="Space" then s.completions=editor.complete();s.choice=1;return true end
        if k=="Escape" then
            if s.mode=="INSERT" then
                local t,p=editor.snapshot()
                if p>first(t,p) then move(p,previous(t,p)) end
            end
            normal(s);return true
        end
        if ev.ctrl and not ev.shift and not ev.alt and k=="R" and s.mode=="NORMAL" then editor.redo();return true end
        if ev.ctrl or ev.alt or ev.super then return false end
        if s.mode=="INSERT" then return false end
        if s.mode=="COMMAND" then
            if k=="Backspace" then s.command=s.command:sub(1,previous(s.command,#s.command))
            elseif k=="Return" or k=="Keypad Enter" then
                local cmd,arg=s.command:match("^%s*(%S+)%s*(.-)%s*$")
                normal(s)
                if cmd=="q" then
                    if info.dirty then s.message="Save changes before closing" else side2.window.close(ev.window) end
                elseif cmd=="w" then editor.save(arg)
                elseif cmd=="e" and arg~="" then editor.open(arg)
                else s.message="Unknown command" end
            end
        end
        return true
    end
    if s.mode=="INSERT" then return false end
    if s.mode=="COMMAND" then s.command=s.command..k;return true end
    s.message=nil
    for ch in k:gmatch("[^\128-\191][\128-\191]*") do
        if s.mode=="INSERT" then local _,p=editor.snapshot();editor.replace(p,p,ch,p+#ch)
        elseif s.mode=="COMMAND" then s.command=s.command..ch
        else action(s,ch) end
    end
    return true
end
return {
    init=function(s) normal(s);s.buffer=api.info().buffer end,
    on_event=function(s,ev)
        local ok,handled=pcall(event,s,ev)
        if not ok then s.message=tostring(handled);return true end
        return handled
    end,
    draw=function(s,d,r)
        if s.buffer~=api.info().buffer then normal(s,true);s.buffer=api.info().buffer end
        local label=s.message or (s.mode=="COMMAND" and ":"..s.command or s.mode)
        s.width=math.min(r.w,d.measure_text(label)+12)
        d.rect(r.x,r.y,s.width,r.h,s.mode=="INSERT" and 0x345548ff or 0x354654ff,4)
        d.text(r.x+6,r.y+1,label,0xe5ecf0ff)
    end
}
