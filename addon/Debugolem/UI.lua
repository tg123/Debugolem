local _, ns = ...

local NOTICE_SECONDS = 3
local MIN_WIDTH = 100 -- keeps the button from jumping when Shift changes its text
local COMBAT_NOTICE = "In combat! Shift-click again"
local COLORS = {
    idle = { 0.45, 0.45, 0.45 },
    deliver = { 1, 0.82, 0 },
    script = { 0.25, 0.65, 1 },
    error = { 1, 0.15, 0.1 },
}

local button, window
local onRun, onSkip, onNext

-- Text window ----------------------------------------------------------------

local function showText(title, text)
    if not window then
        window = CreateFrame("Frame", "DebugolemWindow", UIParent, "BasicFrameTemplateWithInset")
        window:SetSize(640, 420)
        window:SetPoint("CENTER")
        window:SetFrameStrata("DIALOG")
        window:SetMovable(true)
        window:SetClampedToScreen(true)
        window:EnableMouse(true)
        window:RegisterForDrag("LeftButton")
        window:SetScript("OnDragStart", window.StartMoving)
        window:SetScript("OnDragStop", window.StopMovingOrSizing)
        tinsert(UISpecialFrames, "DebugolemWindow")

        window.heading = window:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        window.heading:SetPoint("TOP", 0, -5)

        local scroll = CreateFrame("ScrollFrame", "DebugolemWindowScroll", window, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 12, -32)
        scroll:SetPoint("BOTTOMRIGHT", -32, 40)
        local edit = CreateFrame("EditBox", nil, scroll)
        edit:SetMultiLine(true)
        edit:SetAutoFocus(false)
        edit:SetFontObject("ChatFontNormal")
        edit:SetWidth(590)
        edit:SetScript("OnEscapePressed", function() window:Hide() end)
        -- Read-only: Run would not use changes made here.
        edit:SetScript("OnTextChanged", function(self, byUser)
            if byUser then self:SetText(window.text) end
        end)
        scroll:SetScrollChild(edit)
        window.edit = edit

        local function addButton(caption, x, onClick)
            local b = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
            b:SetSize(90, 22)
            b:SetPoint("BOTTOMLEFT", x, 10)
            b:SetText(caption)
            b:SetScript("OnClick", onClick)
            return b
        end
        window.run = addButton("Run now", 12, function() onRun() end)
        window.skip = addButton("Skip", 108, function() onSkip() end)
        window.next = addButton("Next", 204, function() onNext() end)
    end
    window.script = nil
    window.run:Hide()
    window.skip:Hide()
    window.next:Hide()
    window.text = text
    window.heading:SetText(title)
    window.edit:SetText(text)
    window:Show()
    window.edit:SetFocus()
    window.edit:HighlightText()
end

local function showLog()
    local entries, lines = {}, {}
    for _, source in ipairs({ ns.db.history, ns.report }) do
        for _, key in ipairs({ "logs", "asks" }) do
            for _, entry in ipairs(source[key]) do entries[#entries + 1] = entry end
        end
    end
    table.sort(entries, function(a, b)
        if a.time ~= b.time then return a.time < b.time end
        return a.seq < b.seq
    end)
    for i, entry in ipairs(entries) do
        lines[i] = ("%s [%s] %s %s"):format(entry.time, entry.addon, entry.event,
            entry.data ~= nil and ns.Json.Encode(entry.data) or "")
    end
    showText("Debugolem log", #lines > 0 and table.concat(lines, "\n") or "No log entries.")
end

local function showErrors()
    local lines = {}
    for _, source in ipairs({ ns.report, ns.db.history }) do
        for i = #source.errors, 1, -1 do
            local err = source.errors[i]
            lines[#lines + 1] = ("%dx %s\n%s"):format(err.count, err.message, err.stack or "")
        end
    end
    showText("Debugolem errors", #lines > 0 and table.concat(lines, "\n") or "No errors.")
end

-- Agent scripts --------------------------------------------------------------

local function countClicks()
    local count = 0
    for _, cmd in ipairs(ns.waiting) do
        if cmd.on == "click" then count = count + 1 end
    end
    return count
end

local function indexOf(cmd)
    for i, other in ipairs(ns.waiting) do
        if other == cmd then return i end
    end
end

local function showScript(index)
    local cmd = ns.waiting[index]
    if not cmd then
        showText("Agent scripts", "No scripts are waiting.")
        return window.edit:ClearFocus()
    end
    local lines = { "-- " .. cmd.id }
    if cmd.on == "click" then
        lines[2] = "-- Waits for you to click Run now."
    else
        if cmd.on then lines[#lines + 1] = "-- Runs by itself on the event " .. cmd.on end
        if cmd.when then lines[#lines + 1] = "-- Runs by itself when: " .. cmd.when end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = cmd.eval
        or ("%s: %s %s"):format(tostring(cmd.addon), tostring(cmd.cmd), ns.Json.Encode(ns.Sanitize(cmd.args or {})))
    -- Doubled, so that color codes and links in the code cannot hide any of it.
    showText(("Agent script %d of %d"):format(index, #ns.waiting), (table.concat(lines, "\n"):gsub("|", "||")))
    window.edit:ClearFocus()
    window.script = cmd
    window.run:Show()
    window.skip:Show()
    window.next:SetShown(#ns.waiting > 1)
end

local function showNextToClick()
    for i, cmd in ipairs(ns.waiting) do
        if cmd.on == "click" then return showScript(i) end
    end
    showScript(1)
end

local function describeResult(result)
    local lines = { result.status or "Still running. The result will be in the next report." }
    local value = result.value
    if result.cmd == "eval" and type(value) == "table" then
        for _, line in ipairs(value.printed) do lines[#lines + 1] = line end
        value = value.returned
    end
    if value ~= nil then lines[#lines + 1] = "= " .. ns.Json.Encode(value) end
    lines[#lines + 1] = result.error
    return table.concat(lines, "\n")
end

local function showResult(result)
    showText("Script result", (describeResult(result):gsub("|", "||")))
    window.edit:ClearFocus()
    window.next:SetShown(#ns.waiting > 0)
end

-- YOLO mode: runs the next script without showing its code. The result goes to
-- chat, since a window would be in the way.
local function runNextUnseen()
    for _, cmd in ipairs(ns.waiting) do
        if cmd.on == "click" then
            local text = describeResult(ns.RunWaiting(cmd)):gsub("\n", " ")
            if #text > 300 then text = text:sub(1, 300) .. "..." end
            return ns.Print(("ran '%s': %s"):format(cmd.id, (text:gsub("|", "||"))))
        end
    end
end

-- YOLO mode: no window for scripts that need no click. Running them now would
-- be too early for what they test; the menu can still open them.
local function printWaiting()
    for _, cmd in ipairs(ns.waiting) do
        local what = {}
        if cmd.on then what[#what + 1] = "event " .. cmd.on end
        if cmd.when then what[#what + 1] = "condition " .. cmd.when end
        ns.Print(("'%s' runs by itself, no click needed. It waits for: %s"):format(cmd.id,
            (table.concat(what, ", "):gsub("|", "||"))))
    end
end

onRun = function()
    local result = ns.RunWaiting(window.script)
    -- Nothing to show if its condition was met while the window was open.
    if result then showResult(result) else showNextToClick() end
end

onSkip = function()
    ns.SkipWaiting(window.script)
    if #ns.waiting > 0 then showNextToClick() else window:Hide() end
end

onNext = function()
    local current = indexOf(window.script)
    if current then showScript(current % #ns.waiting + 1) else showNextToClick() end
end

-- Settings -------------------------------------------------------------------

local function setEval(on)
    ns.db.config.eval = on
    ns.Print(on and "agents may now run any Lua code. Turn this off with /golem eval off."
        or "agents can only run commands that addons registered.")
end

local function setYolo(on)
    ns.db.config.yolo = on
    ns.Print(on and "YOLO: left-click now runs agent scripts without showing you the code. Turn this off with /golem yolo off."
        or "left-click shows you the code of agent scripts before they run.")
end

local function setHidden(hidden)
    ns.db.config.hidden = hidden
    button:SetShown(not hidden)
    if hidden then ns.Print("button hidden. Use /golem show to bring it back.") end
end

local function clear()
    for _, key in ipairs({ "logs", "asks", "errors" }) do
        wipe(ns.report[key])
        wipe(ns.db.history[key])
    end
    ns.newErrors = 0
    ns.Refresh()
end

local function resetPosition()
    ns.db.config.position = nil
    button:ClearAllPoints()
    button:SetPoint("TOP", UIParent, "TOP", 0, -120)
end

local HELP = "/golem show, hide, reset, log, errors, clear, eval on, eval off, yolo on, yolo off"

-- Menu -----------------------------------------------------------------------

local ROW_HEIGHT = 20
local menu

local MENU = {
    { "Agent scripts", showNextToClick },
    { "Show log", showLog },
    { "Copy errors", showErrors },
    { "Clear log and errors", clear },
    { function() return "Agents may run any Lua: " .. (ns.db.config.eval and "ON" or "OFF") end,
        function() setEval(not ns.db.config.eval) end },
    { function() return "Run scripts without review (YOLO): " .. (ns.db.config.yolo and "ON" or "OFF") end,
        function() setYolo(not ns.db.config.yolo) end },
    { "Hide button", function() setHidden(true) end },
}

-- Not MenuUtil: on clients with the gamepad UI, closing a Blizzard menu that an
-- addon opened calls a protected function and gets the addon blocked.
local function createMenu()
    menu = CreateFrame("Frame", "DebugolemMenu", UIParent)
    menu:Hide()
    menu:SetFrameStrata("FULLSCREEN_DIALOG")
    menu:SetClampedToScreen(true)
    menu:EnableMouse(true)
    menu:SetPoint("TOPLEFT", button, "BOTTOMLEFT", 0, -2)
    menu:SetHeight(#MENU * ROW_HEIGHT + 8)
    tinsert(UISpecialFrames, "DebugolemMenu")
    local background = menu:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(0, 0, 0, 0.9)

    menu.rows = {}
    for i, item in ipairs(MENU) do
        local row = CreateFrame("Button", nil, menu)
        row:SetPoint("TOPLEFT", 4, -4 - (i - 1) * ROW_HEIGHT)
        row:SetPoint("RIGHT", -4, 0)
        row:SetHeight(ROW_HEIGHT)
        local highlight = row:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetAllPoints()
        highlight:SetColorTexture(1, 1, 1, 0.15)
        row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.label:SetPoint("LEFT", 6, 0)
        row:SetScript("OnClick", function()
            menu:Hide()
            item[2]()
        end)
        menu.rows[i] = row
    end

    menu:SetScript("OnShow", function(self) self:RegisterEvent("GLOBAL_MOUSE_DOWN") end)
    menu:SetScript("OnHide", function(self) self:UnregisterEvent("GLOBAL_MOUSE_DOWN") end)
    menu:SetScript("OnEvent", function(self)
        if not self:IsMouseOver() and not button:IsMouseOver() then self:Hide() end
    end)
end

local function toggleMenu()
    if not menu then createMenu() end
    if menu:IsShown() then return menu:Hide() end
    local width = 0
    for i, item in ipairs(MENU) do
        local label = menu.rows[i].label
        label:SetText(type(item[1]) == "function" and item[1]() or item[1])
        width = math.max(width, label:GetStringWidth())
    end
    menu:SetWidth(width + 20)
    menu:Show()
end

-- Reload button --------------------------------------------------------------

-- Shows a hint on the button for a moment.
local function notice(text)
    button.notice = text
    ns.UpdateButton()
    C_Timer.After(NOTICE_SECONDS, function()
        if button.notice ~= text then return end
        button.notice = nil
        ns.UpdateButton()
    end)
end

local function reload()
    if InCombatLockdown() and button.notice ~= COMBAT_NOTICE then return notice(COMBAT_NOTICE) end
    ReloadUI()
end

-- What a left-click does now: its label, a count and the action.
local function leftClickAction()
    local clicks = countClicks()
    if clicks > 0 then return "Run script", clicks, showNextToClick end
    if ns.newErrors > 0 then return "Errors", ns.newErrors, showErrors end
    if #ns.waiting > 0 then return "Scripts", #ns.waiting, showNextToClick end
    return "Log", 0, showLog
end

local function leftClick()
    if ns.db.config.yolo and countClicks() > 0 then return runNextUnseen() end
    if window and window:IsShown() then return window:Hide() end
    local _, _, action = leftClickAction()
    if ns.db.config.yolo and action == showNextToClick then return printWaiting() end
    action()
    -- An accidental click must not take the movement keys away.
    window.edit:ClearFocus()
end

local function showTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Debugolem")
    if ns.newErrors > 0 then
        GameTooltip:AddLine(("New errors: %d"):format(ns.newErrors), unpack(COLORS.error))
    end
    if ns.toDeliver > 0 then
        GameTooltip:AddLine(("Waiting to reach the agent: %d"):format(ns.toDeliver), unpack(COLORS.deliver))
    end
    local clicks = countClicks()
    if clicks > 0 then
        GameTooltip:AddLine(("Scripts waiting for you: %d"):format(clicks), unpack(COLORS.script))
    end
    if #ns.waiting > clicks then
        GameTooltip:AddLine(("Scripts waiting for a condition: %d"):format(#ns.waiting - clicks), unpack(COLORS.script))
    end
    if ns.db.config.eval then GameTooltip:AddLine("Agents may run any Lua", 1, 0.5, 0) end
    if ns.db.config.yolo then GameTooltip:AddLine("YOLO: scripts run without review", 1, 0.5, 0) end
    GameTooltip:AddLine("Shift-click to reload and sync with the agent", 1, 1, 1)
    GameTooltip:AddLine("Left-click for scripts, errors or the log", 1, 1, 1)
    GameTooltip:AddLine("Right-click for options, drag to move", 1, 1, 1)
    GameTooltip:Show()
end

function ns.UpdateButton()
    if not button then return end
    local color = COLORS.idle
    if ns.newErrors > 0 then
        color = COLORS.error
    elseif countClicks() > 0 then
        color = COLORS.script
    elseif ns.toDeliver > 0 then
        color = COLORS.deliver
    end
    button.light:SetColorTexture(color[1], color[2], color[3], 1)

    local label, count = leftClickAction()
    if button.notice then
        label, count = button.notice, 0
    elseif IsShiftKeyDown() then
        label, count = RELOADUI or "Reload UI", ns.toDeliver
    end
    button.label:SetText(count > 0 and ("%s (%d)"):format(label, count) or label)
    button:SetWidth(math.max(MIN_WIDTH, button.label:GetStringWidth() + 44))
end
function ns.CreateButton()
    button = CreateFrame("Button", "DebugolemReloadButton", UIParent)
    button:SetHeight(24)
    button:SetFrameStrata("HIGH")
    button:SetMovable(true)
    button:SetClampedToScreen(true)
    button:RegisterForDrag("LeftButton")
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(0, 0, 0, 0.75)
    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.15)
    button.light = button:CreateTexture(nil, "ARTWORK")
    button.light:SetPoint("LEFT")
    button.light:SetSize(4, 24)
    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("LEFT", 8, 0)
    icon:SetSize(18, 18)
    icon:SetTexture("Interface\\Icons\\INV_Misc_Gear_01")
    button.label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    button.label:SetPoint("LEFT", icon, "RIGHT", 6, 0)

    button:SetScript("OnClick", function(self, mouse)
        if mouse == "RightButton" then
            toggleMenu()
        elseif IsShiftKeyDown() then
            reload()
        else
            leftClick()
        end
    end)
    button:RegisterEvent("MODIFIER_STATE_CHANGED")
    button:SetScript("OnEvent", ns.UpdateButton)
    button:SetScript("OnEnter", showTooltip)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    button:SetScript("OnDragStart", button.StartMoving)
    button:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relativePoint, x, y = self:GetPoint(1)
        ns.db.config.position = { point, relativePoint, x, y }
    end)

    local position = ns.db.config.position
    if position then
        button:SetPoint(position[1], UIParent, position[2], position[3], position[4])
    else
        resetPosition()
    end
    button:SetShown(not ns.db.config.hidden)
    ns.UpdateButton()
end

-- Slash commands -------------------------------------------------------------

local ACTIONS = {
    show = function() setHidden(false) end,
    hide = function() setHidden(true) end,
    reset = resetPosition,
    log = showLog,
    errors = showErrors,
    clear = clear,
    ["eval on"] = function() setEval(true) end,
    ["eval off"] = function() setEval(false) end,
    ["yolo on"] = function() setYolo(true) end,
    ["yolo off"] = function() setYolo(false) end,
}

SLASH_DEBUGOLEM1 = "/golem"
SLASH_DEBUGOLEM2 = "/debugolem"
SlashCmdList.DEBUGOLEM = function(input)
    local action = ACTIONS[strtrim(input):lower()]
    if action then action() else ns.Print(HELP) end
end
