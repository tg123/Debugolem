-- usage: luajit tests/run.lua
local Game = dofile((arg[0]:gsub("[^/\\]*$", "")) .. "sim.lua")

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

local function equal(got, want, what)
    if got ~= want then error(("%s: got %s, want %s"):format(what or "value", tostring(got), tostring(want)), 2) end
end

local function has(text, part)
    if not tostring(text):find(part, 1, true) then error(("%q is not in %s"):format(part, tostring(text)), 2) end
end

local function id(suffix, offset) return os.date("%Y%m%d-%H%M%S", os.time() + (offset or 0)) .. "-" .. suffix end

local function resultOf(report, suffix)
    for _, result in ipairs(report.results) do
        if result.id:match("%-(%w+)$") == suffix then return result end
    end
    return {}
end

-- A game that has saved once, so it accepts commands.
local function started()
    local game = Game.new()
    game:play()
    return game
end

local function echo()
    local dbg = Debugolem:New("Demo")
    dbg:Command("echo", { args = { text = "string", n = "number?" }, run = function(args)
        dbg:Log("ran", args)
        return args
    end })
end

test("a command runs once and keeps its arguments", function()
    local game = started()
    game.inbox = ([==[DebugolemInbox = {
        { id = "%s", addon = "Demo", cmd = "echo", args = { text = [[引号" 反斜杠\ 🐛]] .. "\n\t]]", n = 1.5 } },
    }]==]):format(id("a"))
    local report = game:play(echo)
    local result = resultOf(report, "a")
    equal(result.status, "ok")
    equal(result.value.text, "引号\" 反斜杠\\ 🐛\n\t]]")
    equal(result.value.n, 1.5)

    local later, db = game:play(echo)
    equal(#later.results, 0, "results after another reload")
    equal(#later.logs, 0, "runs after another reload")
    equal(db.history.results[1].id, result.id)
    equal(db.history.results[1].session, report.startedAt)
end)

test("every command outcome is reported", function()
    local game = started()
    game.inbox = ([[DebugolemInbox = {
        { id = "@-async", addon = "Demo", cmd = "async" },
        { id = "@-silent", addon = "Demo", cmd = "silent" },
        { id = "@-throws", addon = "Demo", cmd = "throws" },
        { id = "@-missing", addon = "Demo", cmd = "echo" },
        { id = "@-type", addon = "Demo", cmd = "echo", args = { text = 5 } },
        { id = "@-extra", addon = "Demo", cmd = "echo", args = { text = "a", nope = 1 } },
        { id = "@-unknown", addon = "Demo", cmd = "nothing" },
        { id = "@-inspect", addon = "Debugolem", cmd = "inspect", args = { path = "DEMO.list.2" } },
    }]]):gsub("@", (os.date("%Y%m%d-%H%M%S")))
    local report = game:play(function()
        DEMO = { list = { "a", "b" } }
        local dbg = Debugolem:New("Demo")
        dbg:Command("echo", { args = { text = "string" }, run = function() end })
        local later
        dbg:Command("async", { run = function(_, reply) later = reply end })
        dbg:Command("silent", { run = function() end })
        dbg:Command("throws", { run = function() error("boom") end })
        SIM.afterLogin = function()
            assert(DebugolemReloadButton.label.text == "Log", DebugolemReloadButton.label.text)
            SIM.shift = true
            SIM.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
            assert(DebugolemReloadButton.label.text == "Reload UI (8)", DebugolemReloadButton.label.text)
            later("done")
            later("ignored")
        end
    end)
    for suffix, want in pairs({
        async = { "ok", "done" },
        silent = { "no_reply", nil, "did not call reply" },
        throws = { "error", nil, "boom" },
        missing = { "error", nil, "missing argument 'text'" },
        type = { "error", nil, "must be a string, got number" },
        extra = { "error", nil, "unknown argument 'nope'" },
        unknown = { "error", nil, "no command 'nothing'" },
        inspect = { "ok", "b" },
    }) do
        local result = resultOf(report, suffix)
        equal(result.status, want[1], suffix)
        equal(result.value, want[2], suffix)
        if want[3] then has(result.error, want[3]) end
    end
end)

test("commands with bad, repeated or old ids do not run", function()
    local game = started()
    local twice = id("twice")
    game.inbox = ([[DebugolemInbox = {
        { id = "1", addon = "Demo", cmd = "echo", args = { text = "bad" } },
        { addon = "Demo", cmd = "echo", args = { text = "none" } },
        { id = "%s", addon = "Demo", cmd = "echo", args = { text = "first" } },
        { id = "%s", addon = "Demo", cmd = "echo", args = { text = "second" } },
        { id = "%s", addon = "Demo", cmd = "echo", args = { text = "old" } },
        { id = "%s", addon = "Demo", cmd = "echo", args = { text = "future" } },
    }]]):format(twice, twice, id("old", -3700), id("future", 7200))
    local report = game:play(echo)
    equal(#report.logs, 1, "runs")
    equal(report.logs[1].data.text, "first")
    equal(resultOf(report, "old").status, "expired")
    equal(resultOf(report, "future").status, "expired")
    equal(#report.warnings, 3, "warnings")
    has(report.warnings[1], "command 1 was skipped: its id must start with")
    has(report.warnings[2], "command 2 was skipped: its id must start with")
    has(report.warnings[3], "used twice")
end)

test("an unreadable inbox is reported", function()
    local game = started()
    game.inbox = "DebugolemInbox = { { id = "
    has(game:play().warnings[1], "syntax error")
end)

test("commands wait until saved variables exist", function()
    local game = Game.new()
    game.inbox = ('DebugolemInbox = { { id = "%s", addon = "Demo", cmd = "echo", args = { text = "a" } } }'):format(id("a"))
    local report = game:play(echo)
    equal(#report.results, 0, "results in the first session")
    has(report.warnings[1], "skipped")
    equal(#game:play(echo, { brokenSaves = true }).results, 0, "results when saves are not loaded")
    equal(resultOf(game:play(echo), "a").status, "ok")
end)

test("eval needs the player's permission", function()
    local game = started()
    game.inbox = ('DebugolemInbox = { { id = "%s", eval = "1 + 1" } }'):format(id("denied"))
    local report = game:play(function()
        SIM.afterLogin = function() SlashCmdList.DEBUGOLEM(" Eval ON ") end
    end)
    equal(report.evalEnabled, true)
    equal(resultOf(report, "denied").status, "error")
    has(resultOf(report, "denied").error, "eval is off")

    game.inbox = ([==[DebugolemInbox = {
        { id = "%s", eval = [[print('hi', {1}) GLOBAL = 7 return GLOBAL, nil, 'x']] },
        { id = "%s", eval = "1 + 1" },
    }]==]):format(id("statements"), id("expression"))
    report = game:play(function()
        SIM.afterLogin = function()
            assert(GLOBAL == nil, "scripts must not run by themselves")
            assert(DebugolemReloadButton.label.text == "Run script (2)", DebugolemReloadButton.label.text)
            SIM.click()
            local window = DebugolemWindow
            assert(window.edit.text:find("GLOBAL = 7", 1, true), "the code is shown first")
            window.run.scripts.OnClick()
            assert(GLOBAL == 7)
            assert(window.edit.text:find('ok\nhi [1]\n= [7,"<nil>","x"]', 1, true), window.edit.text)
            assert(not window.run.shown and window.next.shown)
            window.next.scripts.OnClick()
            window.run.scripts.OnClick()
            assert(not window.next.shown)
            SIM.click()
            assert(not window.shown, "a second click closes the window")
        end
    end)
    equal(resultOf(report, "statements").trigger, "click")
    local value = resultOf(report, "statements").value
    equal(value.printed[1], "hi [1]")
    equal(table.concat(value.returned, ","), "7,<nil>,x")
    equal(resultOf(report, "expression").value.returned[1], 2)
end)

-- A game with eval on and these commands; @ stands for the start of an id.
local function withScripts(commands)
    local game = started()
    game:play(function() SlashCmdList.DEBUGOLEM("eval on") end)
    game.inbox = "DebugolemInbox = {" .. commands:gsub("@", (os.date("%Y%m%d-%H%M%S"))) .. "}"
    return game
end

test("a script waits for its event and condition, across reloads", function()
    local game = withScripts([[
        { id = "@-event", on = "BAG_UPDATE", when = "... == 3 and READY", eval = "'bag', ..." },
        { id = "@-command", on = "BAG_UPDATE", addon = "Demo", cmd = "echo", args = { text = "a" } },
    ]])
    local report = game:play(echo)
    equal(#report.results, 0, "results before the event")
    equal(#report.waiting, 2, "waiting")
    equal(report.waiting[1].on, "BAG_UPDATE")

    report = game:play(function()
        Debugolem:New("Demo"):Command("echo", { args = { text = "string" }, run = function(args) return args.text end })
        SIM.afterLogin = function()
            assert(DebugolemReloadButton.label.text == "Scripts (2)", "nothing to click")
            SIM.fire("BAG_UPDATE", 3)
            READY = true
            SIM.fire("BAG_UPDATE", 2)
            SIM.fire("BAG_UPDATE", 3)
            SIM.fire("BAG_UPDATE", 3)
        end
    end)
    equal(#report.results, 2, "results")
    equal(#report.waiting, 0, "waiting")
    equal(table.concat(resultOf(report, "event").value.returned, ","), "bag,3")
    equal(resultOf(report, "event").trigger, "BAG_UPDATE")
    equal(resultOf(report, "command").value, "a")
    equal(#game:play(echo).results, 0, "results after another reload")
end)

test("scripts that share an event wait for their own conditions", function()
    local report = withScripts([[
        { id = "@-first", on = "BAG_UPDATE", when = "... == 1", eval = "..." },
        { id = "@-second", on = "BAG_UPDATE", when = "... == 2", eval = "..." },
    ]]):play(function()
        SIM.afterLogin = function()
            SIM.fire("BAG_UPDATE", 1)
            SIM.fire("BAG_UPDATE", 2)
        end
    end)
    equal(resultOf(report, "first").value.returned[1], 1)
    equal(resultOf(report, "second").value.returned[1], 2)
end)

test("a script waits for a condition without an event", function()
    local report = withScripts([[
        { id = "@-poll", when = "READY", eval = "READY" },
        { id = "@-broken", when = "NOTHING.x", eval = "1" },
    ]]):play(function()
        SIM.afterLogin = function()
            SIM.runTimers()
            READY = "yes"
            SIM.runTimers()
            assert(#SIM.timers == 0, "checking stops when nothing waits")
        end
    end)
    equal(resultOf(report, "poll").value.returned[1], "yes")
    equal(resultOf(report, "poll").trigger, "when")
    has(resultOf(report, "broken").error, "the condition failed")
end)

test("scripts that can never run are refused at once", function()
    local report = withScripts([[
        { id = "@-event", on = "NO_SUCH_EVENT", eval = "1" },
        { id = "@-syntax", on = "BAG_UPDATE", eval = "if" },
        { id = "@-when", when = "if", eval = "1" },
        { id = "@-both", on = "click", when = "true", eval = "1" },
        { id = "@-type", on = 5, eval = "1" },
    ]]):play()
    equal(#report.waiting, 0, "waiting")
    for suffix, why in pairs({ event = "NO_SUCH_EVENT", syntax = "eval:1", when = "when:1", both = "not both", type = "'on' must be" }) do
        equal(resultOf(report, suffix).status, "error", suffix)
        has(resultOf(report, suffix).error, why)
    end
end)

test("the player can skip scripts and turn them off", function()
    local report = withScripts([[
        { id = "@-skip", eval = "SKIPPED_RAN = true" },
        { id = "@-off", on = "BAG_UPDATE", eval = "OFF_RAN = true" },
        { id = "@-colors", eval = "'|cff000000hidden|r'" },
    ]]):play(function()
        SIM.afterLogin = function()
            SIM.click()
            DebugolemWindow.skip.scripts.OnClick()
            assert(DebugolemWindow.edit.text:find("||cff000000hidden||r", 1, true), DebugolemWindow.edit.text)
            SlashCmdList.DEBUGOLEM("eval off")
            SIM.fire("BAG_UPDATE")
            assert(not SKIPPED_RAN and not OFF_RAN)
        end
    end)
    equal(resultOf(report, "skip").status, "skipped")
    has(resultOf(report, "off").error, "eval is off")
    equal(#report.waiting, 1, "waiting")
end)

test("YOLO mode runs one script per click without showing it", function()
    local report = withScripts([[
        { id = "@-first", eval = "print('hi') return RUNS" },
        { id = "@-second", eval = "RUNS + 1" },
    ]]):play(function()
        RUNS = 1
        SIM.afterLogin = function()
            assert(DebugolemReloadButton.label.text == "Run script (2)")
            SIM.shift = true
            SIM.fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
            assert(DebugolemReloadButton.label.text == "Reload UI", "Shift shows what a Shift-click does")
            SIM.shift = false
            SlashCmdList.DEBUGOLEM("yolo on")
            SIM.click()
            assert(not DebugolemWindow, "no window")
            assert(SIM.chat[#SIM.chat]:find("ok hi = [1]", 1, true), SIM.chat[#SIM.chat])
            assert(DebugolemReloadButton.label.text == "Run script (1)", "one click, one script")
        end
    end)
    equal(resultOf(report, "first").status, "ok")
    equal(#report.waiting, 1, "waiting")
end)

test("YOLO mode opens no window for scripts that wait for a condition", function()
    local report = withScripts([[ { id = "@-later", on = "BAG_UPDATE", when = "READY", eval = "1" } ]]):play(function()
        SIM.afterLogin = function()
            SlashCmdList.DEBUGOLEM("yolo on")
            SIM.click()
            assert(not DebugolemWindow, "no window")
            assert(SIM.chat[#SIM.chat]:find("no click needed. It waits for: event BAG_UPDATE, condition READY", 1, true), SIM.chat[#SIM.chat])
            READY = true
            SIM.fire("BAG_UPDATE")
        end
    end)
    equal(resultOf(report, "later").trigger, "BAG_UPDATE")
end)

test("ids cannot put color codes into the chat", function()
    local report = withScripts([[
        { id = "@-|cff000000click", eval = "'|cff000000result'" },
        { id = "@-|cff000000event", on = "BAG_UPDATE", eval = "1" },
        { id = "@-|cff000000event", eval = "1" },
    ]]):play(function()
        SIM.afterLogin = function()
            local function said(text)
                local line = SIM.chat[#SIM.chat]
                assert(line:find(text, 1, true), line)
            end
            said("-||cff000000event' is used twice")
            SlashCmdList.DEBUGOLEM("yolo on")
            SIM.click()
            said("-||cff000000click': ok = [\"||cff000000result\"]")
            SIM.click()
            said("-||cff000000event' runs by itself")
            SIM.fire("BAG_UPDATE")
            said("-||cff000000event' (BAG_UPDATE)")
        end
    end)
    has(report.warnings[1], "-|cff000000event' is used twice")
end)

test("errors are captured once per session", function()
    local game = Game.new()
    local report = game:play(function()
        local function brokenFunction() error("bad slot") end
        SIM.call(brokenFunction)
        SIM.call(brokenFunction)
        SIM.fire("ADDON_ACTION_BLOCKED", "Demo", "CastSpell()")
        assert(#SIM.handled == 2, "the original error handler must still run")
        local red = DebugolemReloadButton.light.color
        assert(red[1] == 1 and red[2] < 0.5, "the button must turn red")
        assert(DebugolemReloadButton.label.text == "Errors (2)", DebugolemReloadButton.label.text)
    end)
    equal(#report.errors, 2, "errors")
    equal(report.errors[1].count, 2, "count")
    has(report.errors[1].message, "bad slot")
    assert(report.errors[1].stack:find("^%s*stack traceback:%s*%[C%]: in function 'error'%s*%S*run%.lua:%d+"),
        "the stack must start where the error happened: " .. report.errors[1].stack)
    equal(report.errors[2].kind, "blocked")

    local clean, db = game:play()
    equal(#clean.errors, 0, "errors in a clean session")
    equal(#db.history.errors, 2, "errors in the history")
    equal(db.history.errors[1].session, report.startedAt)
end)

test("errors before saved variables load belong to the session", function()
    local game = Game.new()
    for session = 1, 3 do
        local report, db = game:play(nil, { earlyError = true })
        equal(#report.errors, 1, "errors")
        equal(#db.history.errors, session - 1, "history")
    end
end)

test("the history is limited", function()
    local game = Game.new()
    for _ = 1, 3 do
        game:play(function()
            local dbg = Debugolem:New("Demo")
            for i = 1, 200 do dbg:Log("line", i) end
        end)
    end
    local _, db = game:play()
    equal(#db.history.logs, 300)
    equal(db.history.logs[300].data, 200)
end)

test("awkward values can be saved", function()
    local report = Game.new():play(function()
        local dbg = Debugolem:New("Demo")
        local loop = { name = "loop" }
        loop.self = loop
        dbg:Log("odd", { loop = loop, secret = SECRET, fn = print, frame = UIParent, nan = 0 / 0, sparse = { [3] = "c" } })
        dbg:Log(SECRET, SECRET)
        dbg:Ask("why?", { 1, 2 })
        dbg:Watch("state", function() return { ready = true } end)
        dbg:Watch("broken", function() error("no state") end)
    end)
    local odd = report.logs[1].data
    equal(odd.loop.self, "<cycle>")
    equal(odd.secret, "<secret>")
    equal(odd.fn, "<function>")
    equal(odd.frame, "<Frame UIParent>")
    equal(type(odd.nan), "string")
    equal(odd.sparse[3], "c")
    equal(report.logs[2].event, "<secret>")
    equal(report.logs[2].data, "<secret>")
    equal(report.asks[1].event, "why?")
    local watches = {}
    for _, watch in ipairs(report.watches) do watches[watch.name] = watch end
    equal(watches.state.value.ready, true)
    has(watches.broken.error, "no state")
end)

test("the log and error windows show and clear every session", function()
    local game = Game.new()
    game:play(function()
        Debugolem:New("Demo"):Log("older", { 1 })
        SIM.call(function() error("older error") end)
    end)
    local _, db = game:play(function()
        Debugolem:New("Demo"):Ask("newer?")
        SlashCmdList.DEBUGOLEM("log")
        local text = DebugolemWindow.edit.text
        assert(text:find("older %[1%].*newer%?"), text)
        SlashCmdList.DEBUGOLEM("errors")
        assert(DebugolemWindow.edit.text:find("older error"), DebugolemWindow.edit.text)
        SlashCmdList.DEBUGOLEM("clear")
        SlashCmdList.DEBUGOLEM("log")
        assert(DebugolemWindow.edit.text == "No log entries.", DebugolemWindow.edit.text)
    end)
    equal(#db.history.logs + #db.history.errors, 0, "entries after clearing")
end)

test("the reload button", function()
    local game = Game.new()
    game:play(function()
        local button = DebugolemReloadButton
        SIM.click()
        assert(SIM.reloads == 0 and DebugolemWindow.heading.text == "Debugolem log", "a plain click shows the log")
        SIM.click()
        SIM.call(function() error("oops") end)
        SIM.click()
        assert(DebugolemWindow.heading.text == "Debugolem errors", "or the errors, if there are new ones")
        SlashCmdList.DEBUGOLEM("clear")
        SIM.shift = true
        SIM.click()
        assert(SIM.reloads == 1, "a Shift-click reloads")
        SIM.combat = true
        SIM.click()
        assert(SIM.reloads == 1 and button.label.text:find("combat"), "combat asks first")
        SIM.click()
        assert(SIM.reloads == 2, "the second click reloads")
        SIM.runTimers()
        assert(button.label.text == "Reload UI")
        SIM.click()
        assert(SIM.reloads == 2, "the confirmation expires")
        button.point = { "LEFT", nil, "LEFT", 10, 20 }
        button.scripts.OnDragStop(button)
        SlashCmdList.DEBUGOLEM("hide")
    end)
    game:play(function()
        local button = DebugolemReloadButton
        assert(button.point[1] == "LEFT" and button.point[4] == 10, "the position is remembered")
        assert(button.shown == false, "hidden is remembered")
    end)
end)

test("the menu", function()
    Game.new():play(function()
        MenuUtil = { CreateContextMenu = function() error("Blizzard menus get addons blocked in the gamepad UI") end }
        local function choose(text)
            SIM.click("RightButton")
            for _, row in ipairs(DebugolemMenu.rows) do
                if row.label.text:find(text) then return row.scripts.OnClick(row) end
            end
            error("not in the menu: " .. text)
        end
        choose("any Lua: OFF")
        assert(DebugolemDB.config.eval == true and not DebugolemMenu:IsShown(), "a choice runs and closes the menu")
        choose("any Lua: ON")
        assert(DebugolemDB.config.eval == false)
        choose("Show log")
        assert(DebugolemWindow:IsShown())

        SIM.click("RightButton")
        DebugolemMenu.mouseOver = true
        SIM.fire("GLOBAL_MOUSE_DOWN", "LeftButton")
        assert(DebugolemMenu:IsShown(), "a click inside keeps it open")
        DebugolemMenu.mouseOver = false
        SIM.fire("GLOBAL_MOUSE_DOWN", "LeftButton")
        assert(not DebugolemMenu:IsShown(), "a click outside closes it")
        SIM.click("RightButton")
        SIM.click("RightButton")
        assert(not DebugolemMenu:IsShown(), "a second right-click closes it")
        assert(#SIM.handled == 0)
    end)
end)

local failed = 0
for _, t in ipairs(tests) do
    local ok, err = xpcall(t.fn, debug.traceback)
    print((ok and "ok    " or "FAIL  ") .. t.name)
    if not ok then
        failed = failed + 1
        print(err)
    end
end
print(("%d passed, %d failed"):format(#tests - failed, failed))
os.exit(failed == 0 and 0 or 1)
