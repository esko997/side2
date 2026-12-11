-- Mount inside the editor rect, after drawing the buffer. bid identifies the
-- leaf; optional top is the zero-based native editor viewport's first line.
local M = {}

local function lines(text)
    local result, pos = {}, 1
    while pos <= #text do
        local nl = text:find("\n", pos, true)
        -- Keep terminators: adding the final newline is a real modification.
        result[#result+1] = text:sub(pos, nl or #text)
        if not nl then break end
        pos = nl + 1
    end
    return result
end

-- Strip common ends, then find a longest increasing sequence of lines unique
-- on both sides (patience diff). Small repeated-line gaps use exact LCS.
function M.diff(before, after)
    local old, new = lines(before), lines(after)
    local hunks = {}
    local function gap(a, ae, b, be, depth)
        while a <= ae and b <= be and old[a] == new[b] do a=a+1; b=b+1 end
        while a <= ae and b <= be and old[ae] == new[be] do ae=ae-1; be=be-1 end
        if a > ae and b > be then return end
        local anchors = {}
        if a <= ae and b <= be and depth < 16 then
            if (ae-a+1)*(be-b+1) <= 8192 then
                local table_lcs = {[ae+1]={}}
                for i=ae,a,-1 do
                    local row, below = {}, table_lcs[i+1]
                    table_lcs[i] = row
                    for j=be,b,-1 do
                        row[j] = old[i] == new[j] and 1+(below[j+1] or 0)
                            or math.max(below[j] or 0, row[j+1] or 0)
                    end
                end
                local i,j=a,b
                while i<=ae and j<=be do
                    if old[i]==new[j] then
                        anchors[#anchors+1]={i,j}; i=i+1; j=j+1
                    elseif (table_lcs[i+1][j] or 0) >= (table_lcs[i][j+1] or 0) then i=i+1
                    else j=j+1 end
                end
            else
                local left, right, tails = {}, {}, {}
                for i=a,ae do left[old[i]] = left[old[i]] and -1 or i end
                for j=b,be do right[new[j]] = right[new[j]] and -1 or j end
                for i=a,ae do
                    local j = right[old[i]]
                    if left[old[i]] == i and j and j > 0 then
                        local lo,hi=1,#tails+1
                        while lo<hi do
                            local mid=math.floor((lo+hi)/2)
                            if tails[mid][2]<j then lo=mid+1 else hi=mid end
                        end
                        tails[lo]={i,j,tails[lo-1]}
                    end
                end
                local node=tails[#tails]
                for i=#tails,1,-1 do anchors[i]=node; node=node[3] end
            end
        end
        if #anchors == 0 then
            hunks[#hunks+1]={a=a,ae=ae,b=b,be=be, mark=a>ae and "+" or (b>be and "-" or "~")}
            return
        end
        for _, pair in ipairs(anchors) do
            gap(a,pair[1]-1,b,pair[2]-1,depth+1)
            a,b=pair[1]+1,pair[2]+1
        end
        gap(a,ae,b,be,depth+1)
    end
    gap(1,#old,1,#new,0)
    return hunks, old, new
end

local colors = {["+"]=0x70caa2ff, ["-"]=0xf68988ff, ["~"]=0xeab86aff}

function M.draw(s,d,r,bid,top)
    local info=side2.state.info()
    if bid ~= info.buffer then return end -- snapshot() follows the selected buffer
    if s.host~=info.host or s.bid~=bid or s.path~=info.path then
        s.host,s.bid,s.path=info.host,bid,info.path
        s.rev,s.base,s.open=nil,nil,nil
    end
    if s.rev~=info.revision or s.dirty~=info.dirty then
        local text=side2.editor.snapshot()
        s.rev,s.dirty,s.open=info.revision,info.dirty,nil
        s.groups=nil
        if not info.dirty then
            s.base,s.hunks,s.old,s.new=text,{},nil,nil
        else
            if info.host=="local" and info.path~="" and side2.editor.is_file(info.path) then
                local file=io.open(info.path,"rb")
                if file then
                    local size=file:seek("end")
                    if size and size<=8*1024*1024 and file:seek("set") then
                        s.base=file:read("*a")
                    end
                    file:close()
                end
            end
            if s.base or info.path=="" or info.host=="local" then
                s.hunks,s.old,s.new=M.diff(s.base or "",text)
            else
                -- A previously dirty remote buffer has no known disk snapshot.
                s.hunks={}
            end
        end
    end
    if not s.hunks or #s.hunks==0 then return end
    top = top or info.editor_top
    local lh=info.line
    local rows=math.max(1,math.floor(r.h/lh))
    local count=math.max(1,#s.new)
    -- Without native scroll geometry a full-document overview keeps changes
    -- reachable even when the saved buffer was reopened already dirty.
    local function row_for(n)
        if top then return n-1-top end
        return count<=rows and n-1 or math.floor((n-1)*rows/count)
    end
    local x=r.x+r.w-math.min(r.w,lh)
    local sl = side2.editor and side2.editor.screen_lines and side2.editor.screen_lines(bid) or nil
    if sl and #sl > 0 then
        local sig = table.concat(sl, ",")
        if not s.groups or s.rows~=rows or s.sl_sig~=sig then
            s.groups,s.rows,s.top,s.sl_sig,s.open={},rows,top,sig,nil
            local line_rows = {}
            local limit = math.min(rows, #sl)
            for row=0,limit-1 do
                local src = sl[row+1] + 1
                local list = line_rows[src]
                if not list then list = {}; line_rows[src] = list end
                list[#list+1] = row
            end
            for i,h in ipairs(s.hunks) do
                local first=math.min(count,h.b)
                local last=math.min(count,math.max(h.b,h.be))
                for src=first,last do
                    local list = line_rows[src]
                    if list then
                        for _,row in ipairs(list) do
                            local group=s.groups[row]
                            if not group then group={}; s.groups[row]=group end
                            group[#group+1]=i
                        end
                    end
                end
            end
        end
    elseif not s.groups or s.rows~=rows or s.top~=top or s.sl_sig~=nil then
        s.groups,s.rows,s.top,s.sl_sig,s.open={},rows,top,nil,nil
        for i,h in ipairs(s.hunks) do
            local first=row_for(math.min(count,h.b))
            local last=row_for(math.min(count,math.max(h.b,h.be)))
            for row=math.max(0,first),math.min(rows-1,last) do
                local group=s.groups[row]
                if not group then
                    group={}
                    s.groups[row]=group
                end
                group[#group+1]=i
            end
        end
    end
    local row_groups=s.groups
    for row=0,rows-1 do
        local group=row_groups[row]
        if group then
            local h=s.hunks[group[1]]
            local y=r.y+row*lh
            d.rect(x,y,r.x+r.w-x,lh,0x202831ef)
            d.text(x+2,y,h.mark,colors[h.mark])
            if side2.ui.hit("diff_"..row,x,y,r.x+r.w-x,lh).clicked then
                s.open=s.open~=row and row or nil
            end
        end
    end
    local group=row_groups[s.open]
    if not group then return end
    local preview={}
    local function append(prefix, source, first, last)
        for i=first,last do
            if #preview>=rows then return end
            preview[#preview+1]={prefix,source[i]:gsub("[\r\n]+$","")}
        end
    end
    for _,i in ipairs(group) do
        local h=s.hunks[i]
        append("-",s.old,h.a,h.ae)
        append("+",s.new,h.b,h.be)
    end
    local width=math.min(x-r.x,420)
    local height=math.min(r.h,#preview*lh+4)
    local left=x-width
    local y=math.min(r.y+s.open*lh,r.y+r.h-height)
    d.push_clip(left,y,width,height)
    d.rect(left,y,width,height,0x19212aff)
    for i, item in ipairs(preview) do
        d.text(left+4,y+2+(i-1)*lh,item[1].." "..item[2],colors[item[1]])
    end
    d.pop_clip()
end
return M
