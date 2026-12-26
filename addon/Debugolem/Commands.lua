local _, ns = ...

local MAX_EXECUTED = 500
local MAX_AGE, MAX_AHEAD = 3600, 300 -- seconds
local POLL_SECONDS = 0.2
local EVAL_OFF = "eval is off; the user can turn it on in game with /golem eval on"
local running = {}

local function traceback(err)
    return tostring(ns.Sanitize(err)) .. "\n" .. (ns.Sanitize(debugstack(2)) or "")
end

-- Command state --------------------------------------------------------------

local function start(cmd, trigger)
    local result = {
        id = cmd.id,
        addon = cmd.addon,
        cmd = cmd.eval and "eval" or cmd.cmd,
        trigger = trigger,
        startedAt = ns.Now(),
        inCombat = InCombatLockdown() and true or false,
    }
    running[cmd.id] = result
    ns.toDeliver = ns.toDeliver + 1

    return function(status, value, err)
        if not running[cmd.id] then return end
        running[cmd.id] = nil
        result.status = status
        result.value = ns.Sanitize(value)
        result.error = err and tostring(ns.Sanitize(err)) or nil
        result.finishedAt = ns.Now()
        ns.Record("results", result)
        ns.Refresh()
    end, result
end

-- Called while the UI shuts down: a command that never replied still gets a result.
function ns.FinishRunning()
    for _, result in pairs(running) do
        result.status = "no_reply"
        result.error = "the handler returned nothing and did not call reply() before the UI reloaded"
        ns.Record("results", result)
    end
    wipe(running)
end

-- Registered commands --------------------------------------------------------

local function checkArgs(spec, args)
    if type(spec) ~= "table" then return nil end
    for name, wanted in pairs(spec) do
        local kind, optional = tostring(wanted):match("^(%a+)(%??)$")
        local value = args[name]
        if value == nil then
            if optional ~= "?" then return ("missing argument '%s' (%s)"):format(name, tostring(wanted)) end
        elseif kind and kind ~= "any" and type(value) ~= kind then
            return ("argument '%s' must be a %s, got %s"):format(name, kind, type(value))
        end
    end
    for name in pairs(args) do
        if spec[name] == nil then return ("unknown argument '%s'"):format(tostring(name)) end
    end
end

local function runRegistered(cmd, finish)
    local client = ns.clients[cmd.addon]
    local def = client and client.commands[cmd.cmd]
    if not def then
        return finish("error", nil, ("no command '%s' registered by '%s'"):format(tostring(cmd.cmd), tostring(cmd.addon)))
    end
    local args = type(cmd.args) == "table" and cmd.args or {}
    local problem = checkArgs(def.args, args)
    if problem then return finish("error", nil, problem) end

    local function reply(value) finish("ok", value) end
    local ok, value = xpcall(function() return def.run(args, reply) end, traceback)
    if not ok then
        finish("error", nil, value)
    elseif type(value) ~= "nil" then
        finish("ok", value)
    end
end

-- Eval -----------------------------------------------------------------------

local function pack(...)
    local out = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) == "nil" then out[i] = "<nil>" else out[i] = ns.Sanitize(v) end
    end
    return out
end

local function compile(code)
    local fn = loadstring("return " .. code, "=eval")
    if fn then return fn end
    return loadstring(code, "=eval")
end

local function runEval(cmd, finish, ...)
    if not ns.db.config.eval then return finish("error", nil, EVAL_OFF) end
    local fn, problem = compile(cmd.eval)
    if not fn then return finish("error", nil, problem) end
    local printed = {}
    setfenv(fn, setmetatable({
        print = function(...)
            local line = pack(...)
            for i, v in ipairs(line) do line[i] = type(v) == "table" and ns.Json.Encode(v) or tostring(v) end
            ns.Push(printed, table.concat(line, " "), 200)
        end,
    }, { __index = _G, __newindex = _G }))
    local args, count = { ... }, select("#", ...)
    local ok, returned = xpcall(function() return pack(fn(unpack(args, 1, count))) end, traceback)
    if ok then
        finish("ok", { returned = returned, printed = printed })
    else
        finish("error", { printed = printed }, returned)
    end
end

-- Running and waiting --------------------------------------------------------

-- Commands that wait for `on` (an event, or "click" for the player) and `when` (a
-- Lua condition). They count as executed only once they run, so a reload before
-- that makes them wait again.
ns.waiting = {}
local conditions = {} -- command -> compiled `when`
local watcher = CreateFrame("Frame")
local polling = false

local function wasExecuted(id)
    for _, seen in ipairs(ns.db.executed) do
        if seen == id then return true end
    end
end

local function run(cmd, trigger, ...)
    ns.Push(ns.db.executed, cmd.id, MAX_EXECUTED)
    local finish, result = start(cmd, trigger)
    if cmd.eval then runEval(cmd, finish, ...) else runRegistered(cmd, finish) end
    ns.Refresh()
    return result
end

local function refuse(cmd, status, why)
    ns.Push(ns.db.executed, cmd.id, MAX_EXECUTED)
    start(cmd)(status, nil, why)
end

-- Returns false if the command was not waiting any more.
local function stopWaiting(cmd)
    local found, eventNeeded = false, false
    for i = #ns.waiting, 1, -1 do
        if ns.waiting[i] == cmd then
            table.remove(ns.waiting, i)
            found = true
        elseif ns.waiting[i].on == cmd.on then
            eventNeeded = true
        end
    end
    if found and cmd.on and cmd.on ~= "click" and not eventNeeded then watcher:UnregisterEvent(cmd.on) end
    return found
end

function ns.RunWaiting(cmd)
    return stopWaiting(cmd) and run(cmd, "click") or nil
end

function ns.SkipWaiting(cmd)
    if stopWaiting(cmd) then refuse(cmd, "skipped", "the player chose not to run it") end
end

-- Runs a waiting command if its condition holds.
local function try(cmd, ...)
    local condition, problem = conditions[cmd], nil
    if (condition or cmd.eval) and not ns.db.config.eval then
        problem = EVAL_OFF
    elseif condition then
        local ok, met = pcall(function(...) return condition(...) and true or false end, ...)
        if not ok then
            problem = "the condition failed: " .. tostring(ns.Sanitize(met))
        elseif not met then
            return
        end
    end
    if not stopWaiting(cmd) then return end
    if problem then return refuse(cmd, "error", problem) end
    run(cmd, cmd.on or "when", ...)
    ns.Print(("ran '%s' (%s). Shift-click the button to send the result."):format(cmd.id, cmd.on or "condition met"))
end

local function tryAll(matches, ...)
    local due = {}
    for _, cmd in ipairs(ns.waiting) do
        if matches(cmd) then due[#due + 1] = cmd end
    end
    for _, cmd in ipairs(due) do try(cmd, ...) end
end

watcher:SetScript("OnEvent", function(_, event, ...)
    tryAll(function(cmd) return cmd.on == event end, ...)
end)

local function isPolled(cmd) return not cmd.on end

local function poll()
    if polling then return end
    for _, cmd in ipairs(ns.waiting) do
        if isPolled(cmd) then
            polling = true
            return C_Timer.After(POLL_SECONDS, function()
                polling = false
                tryAll(isPolled)
                poll()
            end)
        end
    end
end

-- Returns why the command can never run, or nil. Finding out now saves the
-- player from setting up a situation for nothing.
local function prepare(cmd)
    for _, key in ipairs({ "eval", "on", "when" }) do
        if cmd[key] ~= nil and type(cmd[key]) ~= "string" then return ("'%s' must be a string"):format(key) end
    end
    if (cmd.eval or cmd.when) and not ns.db.config.eval then return EVAL_OFF end
    if cmd.eval then
        local fn, err = compile(cmd.eval)
        if not fn then return err end
        if not cmd.on and not cmd.when then cmd.on = "click" end
    end
    if cmd.when then
        if cmd.on == "click" then return "use either on = \"click\" or when, not both" end
        local fn, err = loadstring("return " .. cmd.when, "=when")
        if not fn then return err end
        conditions[cmd] = fn
    end
    if cmd.on and cmd.on ~= "click" then
        -- RegisterEvent also returns false if another command already waits for the event.
        local ok, registered = pcall(function()
            return watcher:RegisterEvent(cmd.on) or watcher:IsEventRegistered(cmd.on)
        end)
        if not ok or not registered then return ("cannot wait for the event '%s'"):format(cmd.on) end
    end
end

-- Inbox ----------------------------------------------------------------------

local function warn(message)
    table.insert(ns.report.warnings, message)
    ns.Print(message)
end

-- An id starts with the local time it was written, YYYYMMDD-HHMMSS, which also
-- makes forgotten commands expire. Such times compare correctly as text.
local function isCurrent(id)
    local written = id:sub(1, 15)
    return written >= date("%Y%m%d-%H%M%S", time() - MAX_AGE)
        and written <= date("%Y%m%d-%H%M%S", time() + MAX_AHEAD)
end

function ns.ProcessInbox()
    local commands = DebugolemInbox
    if type(commands) ~= "table" then
        return warn("no agent commands: Debugolem_Inbox is missing or disabled, or its Inbox.lua has a syntax error")
    end
    -- Without saved variables there is no record of what already ran, so every
    -- reload would run the same commands again.
    if #commands > 0 and not ns.hadSavedVariables then
        return warn("agent commands were skipped: there are no saved variables yet to record what already ran. "
            .. "This is normal in the first session; they run at the next reload")
    end

    local seen = {}
    for i, cmd in ipairs(commands) do
        local id = type(cmd) == "table" and cmd.id
        if type(id) ~= "string" or not id:match("^%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d") then
            warn(("command %d was skipped: its id must start with the local time, like %s-1"):format(i, date("%Y%m%d-%H%M%S")))
        elseif seen[id] then
            warn(("command %d was skipped: id '%s' is used twice"):format(i, id))
        elseif not wasExecuted(id) then
            local problem = isCurrent(id) and prepare(cmd)
            if problem == false then
                refuse(cmd, "expired", "not run: the time in its id is not within the last hour; it is now " .. ns.Now())
            elseif problem then
                refuse(cmd, "error", problem)
            elseif cmd.on or cmd.when then
                ns.waiting[#ns.waiting + 1] = cmd
            else
                run(cmd)
            end
        end
        if id then seen[id] = true end
    end
    poll()
    ns.Refresh()
end

-- Built-in commands ----------------------------------------------------------

local builtin = Debugolem:New("Debugolem")

builtin:Command("say", {
    desc = "Show a message to the player in the chat window",
    args = { text = "string" },
    run = function(args)
        ns.Print(args.text)
        return true
    end,
})

builtin:Command("inspect", {
    desc = "Read a global value by path, for example MyAddonDB.profile.1",
    args = { path = "string", depth = "number?" },
    run = function(args)
        local value = _G
        for key in args.path:gmatch("[^.]+") do
            if type(value) ~= "table" then error("nothing to index at '" .. key .. "'", 0) end
            local child = value[key]
            if type(child) == "nil" and tonumber(key) then child = value[tonumber(key)] end
            value = child
        end
        if type(value) == "nil" then return "<nil>" end
        return ns.Sanitize(value, args.depth)
    end,
})
