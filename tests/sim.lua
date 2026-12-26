-- Plays game sessions in memory with the real addon files. Every session gets
-- its own globals, holding only what the game client offers to addons.
local root = arg[0]:gsub("[^/\\]*$", "") .. "../addon/"

local LUA = {
    "assert", "error", "getmetatable", "ipairs", "math", "next", "newproxy", "pairs", "pcall", "rawget",
    "rawset", "select", "setfenv", "setmetatable", "string", "table", "tonumber", "tostring", "type", "unpack", "xpcall",
}

local Frame = {}
local frameMeta = {
    __index = function(_, key)
        return Frame[key] or (type(key) == "string" and key:match("^%u") and function() end) or nil
    end,
}
function Frame:GetObjectType() return self.kind end
function Frame:GetDebugName() return self.name end
function Frame:RegisterEvent(event)
    assert(event ~= "NO_SUCH_EVENT", "unknown event")
    -- Like the client, returns false if the frame already has the event.
    local added = not self.events[event]
    self.events[event] = true
    return added
end
function Frame:IsEventRegistered(event) return self.events[event] == true end
function Frame:UnregisterEvent(event) self.events[event] = nil end
function Frame:SetScript(name, fn) self.scripts[name] = fn end
function Frame:SetText(text) self.text = text end
function Frame:GetStringWidth() return #self.text * 6 end
function Frame:SetColorTexture(r, g, b) self.color = { r, g, b } end
function Frame:IsShown() return self.shown end
function Frame:SetShown(shown)
    if self.shown == shown then return end
    self.shown = shown
    local script = self.scripts[shown and "OnShow" or "OnHide"]
    if script then script(self) end
end
function Frame:Show() self:SetShown(true) end
function Frame:Hide() self:SetShown(false) end
function Frame:IsMouseOver() return self.mouseOver == true end
function Frame:SetPoint(...) self.point = { ... } end
function Frame:GetPoint() return unpack(self.point) end

local function newClient()
    local env = {}
    for _, name in ipairs(LUA) do env[name] = _G[name] end
    env._G = env

    local sim = { reloads = 0, combat = false, shift = false, chat = {}, handled = {}, timers = {}, frames = {} }
    env.SIM = sim

    function env.CreateFrame(kind, name)
        local frame = setmetatable({ [0] = newproxy(), kind = kind, name = name, shown = true, events = {}, scripts = {} }, frameMeta)
        frame.CreateTexture = function() return env.CreateFrame("Texture") end
        frame.CreateFontString = function() return env.CreateFrame("FontString") end
        sim.frames[#sim.frames + 1] = frame
        if name then env[name] = frame end
        return frame
    end

    env.UIParent = env.CreateFrame("Frame", "UIParent")
    env.GameTooltip = env.CreateFrame("GameTooltip", "GameTooltip")
    env.UISpecialFrames, env.SlashCmdList = {}, {}
    env.time, env.date, env.tinsert = os.time, os.date, table.insert
    function env.loadstring(code, name)
        local fn, err = loadstring(code, name)
        return fn and setfenv(fn, env), err
    end
    function env.wipe(t) for k in pairs(t) do t[k] = nil end end
    function env.strtrim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
    function env.print(...) sim.chat[#sim.chat + 1] = table.concat({ ... }, " ") end
    function env.ReloadUI() sim.reloads = sim.reloads + 1 end
    function env.InCombatLockdown() return sim.combat end
    function env.IsShiftKeyDown() return sim.shift end
    function env.GetBuildInfo() return "12.1.7", "71586", "Dec 1 2026", 120107 end
    function env.GetLocale() return "zhCN" end
    function env.UnitName() return "测试" end
    function env.UnitClass() return "Mage", "MAGE" end
    function env.UnitLevel() return 90 end
    function env.GetRealmName() return "Realm" end
    -- The parentheses prevent a tail call, which would shift the levels by one.
    function env.debugstack(level) return (debug.traceback("", (level or 1) + 1)) end
    function env.debuglocals() return "x = 1" end
    env.C_Timer = { After = function(_, fn) sim.timers[#sim.timers + 1] = fn end }
    env.C_AddOns = {
        GetNumAddOns = function() return 2 end,
        IsAddOnLoaded = function(i) return i == 1 end,
        GetAddOnInfo = function(i) return i == 1 and "Debugolem" or "Disabled" end,
        GetAddOnMetadata = function() return "0.1.0" end,
    }

    local errorHandler = function(message) sim.handled[#sim.handled + 1] = message end
    function env.geterrorhandler() return errorHandler end
    function env.seterrorhandler(fn) errorHandler = fn end

    env.SECRET = newproxy()
    function env.issecretvalue(v) return v == env.SECRET end

    function sim.fire(event, ...)
        for _, frame in ipairs(sim.frames) do
            if frame.events[event] then frame.scripts.OnEvent(frame, event, ...) end
        end
    end
    function sim.runTimers()
        local due = sim.timers
        sim.timers = {}
        for _, fn in ipairs(due) do fn() end
    end
    -- Runs fn the way the client runs scripts: errors go to the error handler.
    function sim.call(fn) return xpcall(fn, function(...) return errorHandler(...) end) end
    function sim.click(mouse)
        local button = env.DebugolemReloadButton
        button.scripts.OnClick(button, mouse or "LeftButton")
    end
    return env
end

local function loadAddon(env, name, override)
    local ns = {}
    for line in io.lines(root .. name .. "/" .. name .. ".toc") do
        local file = line:match("^([^#%s]+%.lua)%s*$")
        if file then
            local chunk, err
            if override then chunk, err = loadstring(override, file) else chunk, err = loadfile(root .. name .. "/" .. file) end
            -- The client logs files it cannot parse and carries on.
            if chunk then setfenv(chunk, env)(name, ns) elseif not override then error(err) end
        end
    end
end

-- Same layout and escaping as the client.
local function write(v)
    if type(v) == "string" then
        return '"' .. v:gsub('[\\"]', "\\%0"):gsub("\n", "\\n"):gsub("\r", "\\r") .. '"'
    elseif type(v) == "table" then
        local out = {}
        for k, item in pairs(v) do out[#out + 1] = "[" .. write(k) .. "] = " .. write(item) .. ",\n" end
        return "{\n" .. table.concat(out) .. "}"
    end
    assert(type(v) == "number" or type(v) == "boolean", "the client cannot save a " .. type(v))
    return tostring(v)
end

-- A game installation: `inbox` is the text of Inbox.lua, `saved` of the saved variables.
local Game = {}
Game.__index = Game

function Game.new() return setmetatable({}, Game) end

-- Runs one session from login to reload. `addon` is the code of an addon that
-- uses Debugolem; it sees the session's globals. Returns the saved globals.
function Game:play(addon, options)
    options = options or {}
    local env = newClient()
    loadAddon(env, "Debugolem_Inbox", self.inbox)
    loadAddon(env, "Debugolem")
    if options.earlyError then env.geterrorhandler()("early error") end
    -- Saved variables arrive after an addon's own files.
    if self.saved and not options.brokenSaves then setfenv(assert(loadstring(self.saved)), env)() end
    env.SIM.fire("ADDON_LOADED", "Debugolem")
    if addon then setfenv(addon, env)() end
    env.SIM.fire("PLAYER_ENTERING_WORLD")
    env.SIM.runTimers()
    if env.SIM.afterLogin then env.SIM.afterLogin() end
    env.SIM.fire("PLAYER_LOGOUT")

    self.saved = "\nDebugolemReport = " .. write(env.DebugolemReport) .. "\nDebugolemDB = " .. write(env.DebugolemDB) .. "\n"
    local out = {}
    setfenv(assert(loadstring(self.saved)), out)()
    return out.DebugolemReport, out.DebugolemDB
end

return Game
