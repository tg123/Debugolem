# Debugolem

Let an AI agent debug your World of Warcraft addons in the running game.

- **The agent sees** Lua errors, addon logs, state snapshots and questions from your code.
- **The agent acts** by running commands your addon registers, or any Lua if you allow it.
- **You click** one Reload button on screen, which is also how messages travel.

There is nothing to run outside the game: no program, no server. It is a Lua addon plus
a [skill](skills/debugolem/SKILL.md) that teaches your agent which files to read and write.

```
AI agent --> Debugolem_Inbox\Inbox.lua ----(reload)--> addon
         <-- SavedVariables\Debugolem.lua <-(reload)--
```

Addons have no network or file access, so both directions need a UI reload. A
command therefore takes **two clicks**: the first runs it, the second saves its
result. Reading errors and logs takes one.

## Install

1. Install [Debugolem from CurseForge](https://www.curseforge.com/wow/addons/debugolem),
   or copy both folders in `addon` to `World of Warcraft\_retail_\Interface\AddOns` (or
   another flavor). Then reload. If the button does not appear, restart WoW.
2. Copy `skills\debugolem` to your agent's skills folder, for example
   `~\.copilot\skills` or `~\.claude\skills`. The CurseForge version has it in
   `Interface\AddOns\Debugolem\skills`. Any other agent that can edit files works too:
   tell it to read `SKILL.md`.
3. Log in and Shift-click Reload once. Then ask your agent to debug your addon.
## In game

| Button light | Meaning |
|---|---|
| Grey | Nothing new |
| Blue | Scripts from your agent are waiting for your click |
| Yellow | Results or questions are waiting for a reload to reach the agent |
| Red | New errors in this session |

Shift-click reloads (in combat it asks for a second one), right-click opens
options, and dragging moves it. Left-click opens what matters most: scripts that wait
for you, new errors, or the log. The text on the button says what a click does, and
changes to Reload while you hold Shift.

An agent can have a command wait for the right moment: a game event, a Lua condition, or
your click. Scripts without a condition always wait for your click, and you see their code
before you choose **Run now** or **Skip**. Scripts with a condition run by themselves.

`/golem yolo on` skips the review: each left-click runs the next script at once and puts
its result in chat. For scripts that wait for a condition, it only says what they wait for. `/golem` lists the slash commands.

## Use it from your addon

Errors are captured without any setup. For logs, state and commands, add
`## OptionalDeps: Debugolem` to your TOC so it loads first. Without Debugolem
installed, `dbg` is nil and nothing else changes.

```lua
local dbg = Debugolem and Debugolem:New("MyAddon")
if dbg then
    -- Tell the agent something
    dbg:Log("import", { slots = 120, failed = 3 })
    dbg:Ask("Why did these slots fail?", failedSlots)
    dbg:Watch("settings", function() return MyAddonDB end) -- read at each reload

    -- Let the agent do something
    dbg:Command("export", {
        desc = "Export the current action bars",
        args = { spec = "number?" }, -- a Lua type or "any"; ? marks it optional
        run = function(args, reply)
            return Export(args.spec) -- or call reply(value) later
        end,
    })
end
```

Two commands are built in: `Debugolem say` shows the player a message, and
`Debugolem inspect` reads a global by path, such as `MyAddonDB.profile`.

## Safety

- It never clicks, types or reads game memory. You start every reload.
- Running any Lua is off until you turn it on with `/golem eval on`. This guards
  against surprises, not against an agent that can edit your addon files.
- Chat is not collected. Logs and watches may still contain text from other
  players, and the skill tells agents to treat it as data.
- Reports include your character name, realm, class and level, and are read by
  whichever AI agent you use.
- Values the client marks as secret are reported as `<secret>`.

## Limits

- Commands expire after an hour without a reload.
- The last session and the history before it each keep 300 logs, 50 questions,
  50 errors and 50 results.
- All agents share one `Inbox.lua`. Two that write it at the same moment can lose
  a command.
- Quitting the game also saves a report, but watches may be empty because the
  client clears character data first.

## Test

```powershell
luajit tests/run.lua   # runs the real addon in a simulated client
luacheck addon
```
