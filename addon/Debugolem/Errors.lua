local _, ns = ...

local function text(v)
    v = ns.Sanitize(v)
    return v ~= nil and tostring(v) or nil
end

-- details() is only called for errors not seen yet this session.
local function add(kind, message, details)
    message = text(message) or "<no message>"
    for _, err in ipairs(ns.report.errors) do
        if err.message == message then
            err.count = err.count + 1
            err.lastTime = ns.Now()
            return
        end
    end
    local stack, locals
    if details then stack, locals = details() end
    ns.Record("errors", {
        kind = kind,
        message = message,
        stack = text(stack),
        locals = text(locals),
        count = 1,
        time = ns.Now(),
        lastTime = ns.Now(),
    })
    ns.newErrors = ns.newErrors + 1
    ns.Refresh()
end

local function watchBugGrabber()
    local function grabbed(...)
        for i = 1, select("#", ...) do
            local err = select(i, ...)
            if type(err) == "table" and err.message then
                return add("error", err.message, function() return err.stack, err.locals end)
            end
        end
    end
    if BugGrabber.RegisterCallback then
        BugGrabber.RegisterCallback(ns, "BugGrabber_BugGrabbed", grabbed)
    elseif EventRegistry then
        EventRegistry:RegisterCallback("BugGrabber.BugGrabbed", grabbed, ns)
    end
    -- Errors it caught before Debugolem loaded.
    pcall(function()
        for _, err in ipairs(BugGrabber:GetDB()) do
            if err.session == BugGrabber:GetSessionId() then grabbed(err) end
        end
    end)
end

local function errorDetails()
    local level = 5 -- the failing function: errorDetails, add, pcall, handler, then it
    local height = GetErrorCallstackHeight and GetErrorCallstackHeight()
    if height then level = GetCallstackHeight() - (height - 1) end
    return debugstack(level), debuglocals and debuglocals(level, true)
end

local function hookErrorHandler()
    local previous = geterrorhandler()
    local busy = false
    seterrorhandler(function(message, ...)
        if not busy then
            busy = true
            pcall(add, "error", message, errorDetails)
            busy = false
        end
        if previous then return previous(message, ...) end
    end)

    local frame = CreateFrame("Frame")
    for _, event in ipairs({ "LUA_WARNING", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    frame:SetScript("OnEvent", function(_, event, ...)
        if event == "LUA_WARNING" then
            -- Older clients pass a warning type before the text.
            add("warning", (select(select("#", ...), ...)))
        else
            local addon, func = ...
            add("blocked", ("%s: %s tried to call %s"):format(event, tostring(text(addon)), tostring(text(func))),
                function() return debugstack(4) end)
        end
    end)
end

if BugGrabber then watchBugGrabber() else hookErrorHandler() end
