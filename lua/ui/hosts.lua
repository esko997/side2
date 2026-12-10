local M = {}

local function configured()
    local src = side2.system.config_read("hosts.lua")
    if not src then return {} end
    local list = assert(loadstring(src, "@hosts.lua"))()
    assert(type(list) == "table", "hosts.lua must return a list")
    return list
end

-- Preserve bridge argv and auto_connect when editing a neighboring SSH entry.
local function entry(h)
    local fields = {"id = " .. string.format("%q", h.id)}
    for _, key in ipairs({"label", "ssh"}) do
        if h[key] then fields[#fields+1] = key .. " = " .. string.format("%q", h[key]) end
    end
    if h.cmd then
        local args = {}
        for i, arg in ipairs(h.cmd) do args[i] = string.format("%q", arg) end
        fields[#fields+1] = "cmd = {" .. table.concat(args, ", ") .. "}"
    end
    if h.auto_connect ~= nil then fields[#fields+1] = "auto_connect = " .. tostring(h.auto_connect) end
    return "    {" .. table.concat(fields, ", ") .. "},"
end

function M.edit(id, spec)
    if id == "" or id == "local" then return end
    if not os.getenv("SIDE2_NO_USER_CONFIG") then
        local lines = {"return {"}
        for _, h in ipairs(configured()) do
            if h.id ~= id then lines[#lines+1] = entry(h) end
        end
        if spec then lines[#lines+1] = entry(spec) end
        lines[#lines+1] = "}\n"
        side2.system.config_write("hosts.lua", table.concat(lines, "\n"))
    end
    if spec then side2.hosts.add(spec) else side2.hosts.remove(id) end
end

function M.reload(s)
    if not side2.hosts or os.getenv("SIDE2_NO_USER_CONFIG") then return end
    local ok, list = pcall(configured)
    if not ok then print("SIDE2 host configuration: " .. tostring(list)); return end
    local ids = {}
    for _, h in ipairs(list) do
        if type(h) == "table" and type(h.id) == "string" then
            ids[h.id] = true
            side2.hosts.add(h)
        end
    end
    for id in pairs(s.configured_hosts or {}) do
        if not ids[id] then side2.hosts.remove(id) end
    end
    s.configured_hosts = ids
end

return M
