local ADDON, ns = ...

local LIMITS = { logs = 300, asks = 50, errors = 50, results = 50 }
local MAX_DEPTH, MAX_NODES, MAX_STRING = 8, 2000, 8000

-- Local time as text, so agents can compare it with file times.
function ns.Now()
    return date("%Y-%m-%d %H:%M:%S")
end

ns.clients = {}
ns.newErrors = 0
ns.toDeliver = 0

-- Saved as DebugolemReport: this session only. The next session moves its lists to the history.
ns.report = { startedAt = ns.Now(), logs = {}, asks = {}, errors = {}, results = {}, warnings = {} }

-- Saved as DebugolemDB; replaced by the saved table on ADDON_LOADED.
ns.db = { history = {}, executed = {}, config = {} }

function ns.Push(list, entry, max)
    list[#list + 1] = entry
    while #list > max do table.remove(list, 1) end
end

function ns.Record(key, entry)
    ns.Push(ns.report[key], entry, LIMITS[key])
end

-- Doubles every "|", since messages can contain text from agents, such as ids.
function ns.Print(text)
    print("|cff66ccffDebugolem|r: " .. text:gsub("|", "||"))
end

function ns.Refresh()
    if ns.UpdateButton then ns.UpdateButton() end
end

-- Sanitize -------------------------------------------------------------------

local function isSecret(v)
    return issecretvalue and issecretvalue(v)
end

local function describeObject(t)
    if type(rawget(t, 0)) ~= "userdata" then return nil end
    local ok, text = pcall(function()
        if t.IsForbidden and t:IsForbidden() then return "<forbidden frame>" end
        return ("<%s %s>"):format(t:GetObjectType(), t:GetDebugName() or "anonymous")
    end)
    if ok and not isSecret(text) then return text end
    return "<ui object>"
end

local walk

local function walkTable(t, state, depth)
    if canaccesstable and not canaccesstable(t) then return "<secret table>" end
    if state.seen[t] then return "<cycle>" end
    local object = describeObject(t)
    if object then return object end
    if depth >= state.maxDepth then return "<table: too deep>" end

    state.seen[t] = true
    local out = {}
    local ok, err = pcall(function()
        for k, v in pairs(t) do
            if state.nodes >= MAX_NODES then
                out["<truncated>"] = true
                break
            end
            state.nodes = state.nodes + 1
            local key = k
            if isSecret(k) then
                key = "<secret key " .. state.nodes .. ">"
            elseif type(k) ~= "number" and type(k) ~= "string" then
                key = tostring(k)
            end
            out[key] = walk(v, state, depth + 1)
        end
    end)
    if not ok then out["<error>"] = isSecret(err) and "<secret>" or tostring(err) end
    state.seen[t] = nil
    return out
end

walk = function(v, state, depth)
    if isSecret(v) then return "<secret>" end
    local kind = type(v)
    if kind == "string" then
        if #v > MAX_STRING then return v:sub(1, MAX_STRING) .. "...<truncated>" end
        return v
    elseif kind == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return tostring(v) end
        return v
    elseif kind == "boolean" or kind == "nil" then
        return v
    elseif kind == "table" then
        return walkTable(v, state, depth)
    end
    return "<" .. kind .. ">"
end

-- Returns a plain copy that is safe to save and encode.
function ns.Sanitize(v, maxDepth)
    return walk(v, { seen = {}, nodes = 0, maxDepth = maxDepth or MAX_DEPTH }, 0)
end

-- Public API -----------------------------------------------------------------

local Client = {}
Client.__index = Client

local seq = 0 -- orders logs and questions that share a second

local function record(client, key, event, data)
    seq = seq + 1
    ns.Record(key, {
        seq = seq,
        time = ns.Now(),
        addon = client.name,
        event = tostring(ns.Sanitize(event)),
        data = ns.Sanitize(data),
    })
end

function Client:Log(event, data)
    record(self, "logs", event, data)
end

function Client:Ask(question, data)
    record(self, "asks", question, data)
    ns.toDeliver = ns.toDeliver + 1
    ns.Refresh()
end

function Client:Watch(name, fn)
    assert(type(name) == "string" and type(fn) == "function", "usage: dbg:Watch(name, function)")
    self.watches[name] = fn
end

function Client:Command(name, def)
    assert(type(name) == "string" and type(def) == "table" and type(def.run) == "function",
        "usage: dbg:Command(name, { desc = string, args = table, run = function(args, reply) })")
    self.commands[name] = def
end

Debugolem = {}

function Debugolem:New(name)
    assert(type(name) == "string" and name ~= "", "usage: Debugolem:New(addonName)")
    local client = ns.clients[name]
    if not client then
        client = setmetatable({ name = name, watches = {}, commands = {} }, Client)
        ns.clients[name] = client
    end
    return client
end

-- Report ---------------------------------------------------------------------

local function readEnvironment()
    local version, build, _, interface = GetBuildInfo()
    local _, class = UnitClass("player")
    return ns.Sanitize({
        version = version,
        build = build,
        interface = interface,
        locale = GetLocale(),
        character = UnitName("player"),
        realm = GetRealmName(),
        class = class,
        level = UnitLevel("player"),
    })
end

local function listAddons()
    local out = {}
    for i = 1, C_AddOns.GetNumAddOns() do
        if C_AddOns.IsAddOnLoaded(i) then
            local name = C_AddOns.GetAddOnInfo(i)
            out[#out + 1] = { name = name, version = C_AddOns.GetAddOnMetadata(i, "Version") }
        end
    end
    return out
end

local function collectClients()
    local commands, watches = {}, {}
    for name, client in pairs(ns.clients) do
        for cmd, def in pairs(client.commands) do
            commands[#commands + 1] = {
                addon = name, name = cmd, desc = ns.Sanitize(def.desc), args = ns.Sanitize(def.args),
            }
        end
        for key, fn in pairs(client.watches) do
            local entry = { addon = name, name = key }
            local ok, value = pcall(fn)
            if ok then entry.value = ns.Sanitize(value) else entry.error = tostring(ns.Sanitize(value)) end
            watches[#watches + 1] = entry
        end
    end
    return commands, watches
end

local function finishReport()
    local report = ns.report
    report.endedAt = ns.Now()
    report.evalEnabled = ns.db.config.eval == true
    local ok, err = pcall(function()
        ns.FinishRunning()
        report.addons = listAddons()
        report.commands, report.watches = collectClients()
        report.waiting = {}
        for i, cmd in ipairs(ns.waiting) do report.waiting[i] = { id = cmd.id, on = cmd.on, when = cmd.when } end
    end)
    if not ok then
        table.insert(report.warnings, "the report is incomplete: " .. tostring(ns.Sanitize(err)))
    end
end

-- Lifecycle ------------------------------------------------------------------

local function adoptSavedVariables()
    local saved, last = DebugolemDB, DebugolemReport
    ns.hadSavedVariables = type(saved) == "table"
    if ns.hadSavedVariables then
        for key in pairs(ns.db) do
            if type(saved[key]) ~= "table" then saved[key] = {} end
        end
        ns.db = saved
    end
    local history = ns.db.history
    for key, limit in pairs(LIMITS) do
        history[key] = history[key] or {}
        for _, entry in ipairs(type(last) == "table" and last[key] or {}) do
            entry.session = last.startedAt
            ns.Push(history[key], entry, limit)
        end
    end
    DebugolemDB, DebugolemReport = ns.db, ns.report
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:SetScript("OnEvent", function(self, event, name)
    if event == "ADDON_LOADED" then
        if name ~= ADDON then return end
        self:UnregisterEvent(event)
        adoptSavedVariables()
        ns.CreateButton()
    elseif event == "PLAYER_ENTERING_WORLD" then
        self:UnregisterEvent(event)
        ns.report.environment = readEnvironment()
        -- Give addons that register commands on login a moment to do so.
        C_Timer.After(0.5, ns.ProcessInbox)
    elseif event == "PLAYER_LOGOUT" then
        finishReport()
    end
end)
