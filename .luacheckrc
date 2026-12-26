std = "lua51"
max_line_length = false
unused_args = false

exclude_files = { "tests" }

globals = {
    "Debugolem", "DebugolemDB", "DebugolemInbox", "DebugolemReport",
    "SLASH_DEBUGOLEM1", "SLASH_DEBUGOLEM2", "SlashCmdList",
}

read_globals = {
    "BugGrabber", "C_AddOns", "C_Timer", "CreateFrame", "EventRegistry",
    "GameTooltip", "GetBuildInfo", "GetCallstackHeight", "GetErrorCallstackHeight", "GetLocale",
    "GetRealmName", "InCombatLockdown", "IsShiftKeyDown", "RELOADUI", "ReloadUI", "UIParent",
    "UISpecialFrames", "UnitClass", "UnitLevel", "UnitName", "canaccesstable", "date", "debuglocals",
    "debugstack", "geterrorhandler", "issecretvalue", "seterrorhandler", "strtrim", "time", "tinsert", "wipe",
}
