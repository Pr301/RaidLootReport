-- GuildRaidLootTracker (WoW Forever): records who received which item in a raid, lists it in game and
-- builds a report that pastes into a spreadsheet.
--
-- Everything of Uncommon quality or better is stored; the chosen minimum quality only filters the
-- report, so it can be changed at any time without losing loot.

local ADDON, ns = ...

local PREFIX = "|cffffd100GuildRaidLootTracker:|r "
local LOWEST_QUALITY = 2  -- Uncommon
local RAID_GAP = 6 * 3600 -- seconds without activity after which the same raid counts as a new one
local MATCH_WINDOW = 60   -- seconds in which the two loot events can describe the same drop

ns.QUALITIES = { 2, 3, 4 } -- Uncommon, Rare, Epic
ns.COLUMNS = { "Date", "Time", "Raid", "Last boss", "Player", "Class", "Item", "Quality",
  "Item level", "Slot", "Quantity", "Item ID", "Note", "Icon", "Link" }
local FORMULA_COLUMNS = { Icon = true, Link = true }

-- Blizzard's image server takes the icon number that the game gives addons. Both formulas have a
-- single argument, because the separator between arguments depends on the spreadsheet's language.
local ICON_FORMULA = '=IMAGE("https://render.worldofwarcraft.com/us/icons/56/%d.jpg")'
local LINK_FORMULA = '=HYPERLINK("https://www.wowhead.com/forever/item=%d")'

-- The raids in WoW Forever (patch 1.60.1), so they can be chosen before your first visit. Any other
-- raid is added when you enter it. Map ID -> English name, used if the game can't give a localized one.
local KNOWN_RAIDS = { [3052] = "The Barrow Deeps", [2981] = "Hyjal Summit", [249] = "Onyxia's Lair" }

local db

function ns.Print(msg) print(PREFIX .. msg) end

-- Returns v unless it's a secret value we may not touch.
local function Safe(v)
  if v == nil or (issecretvalue and issecretvalue(v)) then return nil end
  return v
end

function ns.QualityName(quality)
  return quality and _G["ITEM_QUALITY" .. quality .. "_DESC"] or "Unknown"
end

---------------------------------------------------------------------------
-- Raid state
---------------------------------------------------------------------------

-- Characters in WoW Forever have a first name and a surname. UnitName returns them as two values,
-- where other versions of the game have the realm second. Names are stored as "First Surname".

function ns.FirstName(name) return name:match("^[^%s%-]+") or name end

function ns.HasSurname(name) return name:find(" ", 1, true) ~= nil end

local function UnitFullName(unit)
  local first, surname = UnitName(unit)
  first, surname = Safe(first), Safe(surname)
  if first and surname and surname ~= "" then return first .. " " .. surname end
  return first
end

function ns.PlayerFullName() return UnitFullName("player") end

local function RealmName() return (GetRealmName():gsub("[%s%-]", "")) end

-- Turns a name from the game into "First Surname". The surname can follow a space or a hyphen, and
-- the realm can follow either.
function ns.CleanName(name)
  local realm = "-" .. RealmName()
  if name:sub(-#realm) == realm then name = name:sub(1, -#realm - 1) end
  local first, rest = name:match("^([^%s%-]+)[%s%-](.+)$")
  if not first then return name end
  return first .. " " .. rest:match("^[^%-]+")
end

-- Unit IDs of everyone in the group, you included.
local function GroupUnits()
  local units, prefix = { "player" }, IsInRaid() and "raid" or "party"
  for i = 1, GetNumGroupMembers() do table.insert(units, prefix .. i) end
  return units
end

-- Full name and class of someone in the group. Without a surname, only if one person fits.
local function GroupMember(name)
  name = ns.CleanName(name)
  local match, matchUnit
  for _, unit in ipairs(GroupUnits()) do
    local full = UnitFullName(unit)
    if full == name then return full, Safe((UnitClass(unit))) end
    if full and not ns.HasSurname(name) and ns.FirstName(full) == name and full ~= match then
      if match then return name end
      match, matchUnit = full, unit
    end
  end
  if match then return match, Safe((UnitClass(matchUnit))) end
  return name
end

-- Name and map ID of the raid you're in, or nil. A raid group inside a dungeon counts too.
local function CurrentRaid()
  local name, instanceType, _, _, _, _, _, mapID = GetInstanceInfo()
  if instanceType == "raid" or (instanceType == "party" and IsInRaid()) then return Safe(name), Safe(mapID) end
end
ns.CurrentRaid = CurrentRaid

function ns.IsTracked(mapID, name)
  return not (mapID and db.untracked[mapID] or name and db.untracked[name])
end

-- Like CurrentRaid, but nil if you chose not to track that raid.
local function TrackedRaid()
  local name, mapID = CurrentRaid()
  if name and ns.IsTracked(mapID, name) then return name, mapID end
end

-- Remembers a raid so that it can be chosen in the options.
function ns.RememberRaid(mapID, name)
  if name then db.seenRaids[mapID or name] = name end
end

-- Returns { key, name } for each raid that can be tracked, by name.
function ns.TrackableRaids()
  local names, list = {}, {}
  for mapID, name in pairs(KNOWN_RAIDS) do
    local localized = GetRealZoneText(mapID)
    names[mapID] = localized and localized ~= "" and localized or name
  end
  for key, name in pairs(db.seenRaids) do names[key] = name end
  for key, name in pairs(names) do table.insert(list, { key = key, name = name }) end
  table.sort(list, function(a, b) return a.name < b.name end)
  return list
end

function ns.NewID()
  return string.format("%08x", math.random(0, 2 ^ 31 - 1))
end

-- Each visit to a raid is one entry in db.raids:
--   name, mapID, start, last (time of the latest activity)
--   loot      list of records, see Record
--   bosses    boss name -> time of the kill, or true if that's unknown
--   members   full name -> true for everyone seen in the group
--   guild     name of the guild most of the group is in; only such raids are synced
--   mine      true if this character recorded it, from: who it was received from otherwise
--   id, ids   ID shared with guild members, and all IDs it has had (see Sync.lua)
local function AddRaid(name, start, mapID)
  local id = ns.NewID()
  local raid = { id = id, ids = { [id] = true }, name = name, mapID = mapID, start = start, last = start,
    loot = {}, bosses = {}, members = {}, mine = true }
  table.insert(db.raids, raid)
  return raid
end

-- The entry for the visit in progress, so coming back after a wipe or logout continues it.
local function ActiveRaid(name, mapID)
  local found
  for _, raid in ipairs(db.raids) do
    local same = raid.name == name or (mapID and raid.mapID == mapID)
    if same and raid.mine and time() - raid.last <= RAID_GAP and (not found or raid.start >= found.start) then
      found = raid
    end
  end
  return found
end

-- Notes who is in the group, and whether it's a guild raid.
local function UpdateMembers(raid)
  local total, guildMembers = 0, 0
  local counted = {}
  for _, unit in ipairs(GroupUnits()) do
    local name = UnitFullName(unit)
    if name and not counted[name] then
      counted[name] = true
      raid.members[name] = true
      total = total + 1
      if unit == "player" and IsInGuild() or unit ~= "player" and Safe(UnitIsInMyGuild(unit)) then guildMembers = guildMembers + 1 end
    end
  end
  total = math.max(total, GetNumGroupMembers())
  if guildMembers * 2 > total then raid.guild = Safe((GetGuildInfo("player"))) or raid.guild end
end

-- Like ActiveRaid, but starts an entry if there is none, and marks it as active now.
local function TouchRaid(name, mapID)
  local raid = ActiveRaid(name, mapID) or AddRaid(name, time(), mapID)
  raid.last = time()
  UpdateMembers(raid)
  return raid
end

-- The most recent raid, or nil. With mineOnly, skips raids received from guild members.
function ns.LatestRaid(mineOnly)
  local latest
  for _, raid in ipairs(db.raids) do
    if (raid.mine or not mineOnly) and (not latest or raid.last >= latest.last) then latest = raid end
  end
  return latest
end

-- Keeps what's needed to recognize a deleted raid, so that syncing doesn't bring it back.
local function RememberDeleted(raid)
  if raid.test then return end
  table.insert(db.deleted, { ids = raid.ids, name = raid.name, mapID = raid.mapID, start = raid.start,
    last = raid.last, bosses = raid.bosses, members = ns.Roster(raid) })
end

function ns.DeleteRaid(raid)
  for i, r in ipairs(db.raids) do
    if r == raid then
      table.remove(db.raids, i)
      RememberDeleted(raid)
      break
    end
  end
  ns.Refresh()
end

function ns.DeleteAllRaids()
  for _, raid in ipairs(db.raids) do RememberDeleted(raid) end
  wipe(db.raids)
  db.unreported = nil
  ns.Refresh()
  ns.Print("all raids deleted.")
end

---------------------------------------------------------------------------
-- Notes
---------------------------------------------------------------------------

-- Each player has one note per item: r.notes[full name] = { text, time, class }. A cleared note
-- stays as empty text, so that clearing it reaches guild members too.

function ns.OwnNote(r)
  local note = r.notes and r.notes[ns.PlayerFullName()]
  return note and note.text or ""
end

function ns.SetOwnNote(r, text)
  text = text:gsub("[|%c]", ""):match("^%s*(.-)%s*$")
  if text == ns.OwnNote(r) then return end
  local me = ns.PlayerFullName()
  r.notes = r.notes or {}
  local previous = r.notes[me]
  local _, class = UnitClass("player")
  r.notes[me] = { text = text, class = class, time = math.max(time(), previous and previous.time + 1 or 0) }
  ns.ScheduleSync(30)
end

-- Returns { name, text, class } for each note on the item, by name.
function ns.Notes(r)
  local list = {}
  for author, note in pairs(r.notes or {}) do
    if note.text ~= "" then table.insert(list, { name = author, text = note.text, class = note.class }) end
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  return list
end

local function NotesText(r)
  local parts = {}
  for i, note in ipairs(ns.Notes(r)) do parts[i] = note.name .. ": " .. note.text end
  return table.concat(parts, "; ")
end

---------------------------------------------------------------------------
-- Upgrading saved data
---------------------------------------------------------------------------

-- Version 1.0 kept the loot of all raids in one list. Splits it into raids.
local function MigrateLoot()
  local raid
  for _, r in ipairs(db.loot or {}) do
    if not raid or raid.name ~= r.raid or r.time - raid.last > RAID_GAP then raid = AddRaid(r.raid, r.time) end
    table.insert(raid.loot, r)
    raid.last = r.time
    if r.boss then
      raid.bosses[r.boss] = true
      raid.lastBoss = r.boss
    end
  end
  if raid then raid.hidden = db.hidden end
  db.loot, db.lastBoss, db.hidden = nil, nil, nil
end

-- Fills in what earlier versions didn't store.
local function UpgradeRaids()
  local mapIDs = {}
  for _, raid in ipairs(ns.TrackableRaids()) do
    if type(raid.key) == "number" then mapIDs[raid.name] = raid.key end
  end
  for _, raid in ipairs(db.raids) do
    raid.id = raid.id or ns.NewID()
    raid.ids = raid.ids or { [raid.id] = true }
    raid.members = raid.members or {}
    raid.mapID = raid.mapID or mapIDs[raid.name]
    if raid.mine == nil and not raid.from and not raid.test then raid.mine = true end
    for _, r in ipairs(raid.loot) do
      r.player = ns.CleanName(r.player)
      if r.note then
        local text = r.note:gsub("[|%c]", "")
        local _, class = UnitClass("player")
        r.notes = { [ns.PlayerFullName()] = { text = text, time = r.time, class = class } }
        r.note = nil
      end
    end
    if not raid.test then ns.FixNames(raid) end
  end
end

---------------------------------------------------------------------------
-- Reading loot messages
---------------------------------------------------------------------------

-- Turns a localized format such as "%s receives loot: %sx%d." into a Lua pattern, plus the
-- meaning of each capture (some languages reorder them, as in "%2$s ... %1$s").
local function Compile(format, fields)
  local order, n = {}, 0
  local pattern = format:gsub("%%(%d*)%$?([sd])", function(position, kind)
    n = n + 1
    order[n] = fields[tonumber(position) or n]
    return kind == "d" and "\1" or "\2"
  end)
  pattern = pattern:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
  pattern = pattern:gsub("\1", "(%%d+)"):gsub("\2", "(.+)")
  return { pattern = "^" .. pattern .. "$", order = order }
end

local MESSAGES = {}
do
  local self1, selfN = { "item" }, { "item", "quantity" }
  local other1, otherN = { "player", "item" }, { "player", "item", "quantity" }
  -- Order matters: the "xN" forms also match their single-item form, and own loot goes first.
  for _, m in ipairs({
    { "LOOT_ITEM_SELF_MULTIPLE", selfN }, { "LOOT_ITEM_PUSHED_SELF_MULTIPLE", selfN },
    { "LOOT_ITEM_BONUS_ROLL_SELF_MULTIPLE", selfN },
    { "LOOT_ITEM_SELF", self1 }, { "LOOT_ITEM_PUSHED_SELF", self1 }, { "LOOT_ITEM_BONUS_ROLL_SELF", self1 },
    { "LOOT_ITEM_MULTIPLE", otherN }, { "LOOT_ITEM_PUSHED_MULTIPLE", otherN },
    { "LOOT_ITEM_BONUS_ROLL_MULTIPLE", otherN },
    { "LOOT_ITEM", other1 }, { "LOOT_ITEM_PUSHED", other1 }, { "LOOT_ITEM_BONUS_ROLL", other1 },
  }) do
    local format = _G[m[1]]
    if type(format) == "string" then table.insert(MESSAGES, Compile(format, m[2])) end
  end
end

-- Returns item link, quantity, player (nil player means you).
local function ParseLootMessage(text)
  for _, m in ipairs(MESSAGES) do
    local captures = { text:match(m.pattern) }
    if captures[1] then
      local found = {}
      for i, field in ipairs(m.order) do found[field] = captures[i] end
      if found.item and found.item:find("|Hitem:", 1, true) then
        return found.item, tonumber(found.quantity) or 1, found.player
      end
    end
  end
end

---------------------------------------------------------------------------
-- Item details
---------------------------------------------------------------------------

local COLOR_QUALITY = { ["9d9d9d"] = 0, ["ffffff"] = 1, ["1eff00"] = 2, ["0070dd"] = 3, ["a335ee"] = 4, ["ff8000"] = 5 }

local function ItemQuality(link)
  local quality = tonumber(link:match("|cnIQ(%d+):"))
    or COLOR_QUALITY[(link:match("|c%x%x(%x%x%x%x%x%x)") or ""):lower()]
  return quality or Safe(C_Item.GetItemQualityByID(link))
end

function ns.ItemName(link) return link:match("|h%[(.-)%]|h") end

function ns.ItemSlot(id)
  local _, _, _, equipLoc = C_Item.GetItemInfoInstant(id)
  return equipLoc and equipLoc ~= "" and _G[equipLoc] or ""
end

local function ItemID(link) return tonumber(link:match("|Hitem:(%d+)")) end

---------------------------------------------------------------------------
-- Recording
---------------------------------------------------------------------------

-- The game can report one drop through two events. Each event confirms at most one record made
-- by the other, so two genuine drops of the same item to one player still count twice.
local function ConfirmExisting(raid, source, player, id)
  for i = #raid.loot, 1, -1 do
    local r = raid.loot[i]
    if time() - r.time > MATCH_WINDOW then return end
    if r.source ~= source and not r.confirmed and r.id == id and ns.IsSamePlayer(r.player, player) then
      r.confirmed = true
      return r
    end
  end
end

local function Record(source, link, quantity, player, class)
  local raidName, mapID = TrackedRaid()
  local id = ItemID(link)
  if not raidName or not id then return end
  local quality = ItemQuality(link)
  if quality and quality < LOWEST_QUALITY then return end -- an unknown quality is kept and resolved later

  local groupClass
  player, groupClass = GroupMember(player or ns.PlayerFullName())
  class = class or groupClass
  local raid = TouchRaid(raidName, mapID)
  local existing = ConfirmExisting(raid, source, player, id)
  if existing then
    if source == "encounter" then existing.boss = raid.lastBoss or existing.boss end
    existing.class = existing.class or class
  else
    table.insert(raid.loot, { time = time(), raid = raidName, boss = raid.lastBoss, player = player, class = class,
      link = link, id = id, quality = quality, quantity = quantity, source = source })
    db.unreported = true
  end
  ns.Refresh()
end

---------------------------------------------------------------------------
-- Report
---------------------------------------------------------------------------

local function Cell(value, csv, isFormula)
  value = tostring(value or ""):gsub("[\t\r\n]", " ")
  -- Names can come from guild members; don't let a spreadsheet run them as formulas.
  if not isFormula and value:find("^[=+@%-]") then value = "'" .. value end
  if csv and value:find('[,"]') then value = '"' .. value:gsub('"', '""') .. '"' end
  return value
end

local function Row(values, csv)
  local cells = {}
  for i, column in ipairs(ns.COLUMNS) do cells[i] = Cell(values[i], csv, FORMULA_COLUMNS[column]) end
  return table.concat(cells, csv and "," or "\t")
end

-- Returns the raid's records that pass the minimum quality, and how many it has in total.
function ns.VisibleLoot(raid)
  local visible, total = {}, 0
  for _, r in ipairs(raid and raid.loot or {}) do
    r.quality = r.quality or ItemQuality(r.link)
    if not r.quality or r.quality >= LOWEST_QUALITY then total = total + 1 end
    if not r.quality or r.quality >= db.minQuality then table.insert(visible, r) end
  end
  return visible, total
end

-- Returns the given records as text for a spreadsheet.
function ns.BuildReport(loot)
  local csv = db.format == "csv"
  local lines = { Row(ns.COLUMNS, csv) }
  for _, r in ipairs(loot) do
    local icon = select(5, C_Item.GetItemInfoInstant(r.id))
    table.insert(lines, Row({ date("%Y-%m-%d", r.time), date("%H:%M:%S", r.time), r.raid, r.boss,
      r.player, r.class, ns.ItemName(r.link), ns.QualityName(r.quality),
      (C_Item.GetDetailedItemLevelInfo(r.link)), ns.ItemSlot(r.id), r.quantity, r.id, NotesText(r),
      icon and ICON_FORMULA:format(icon), LINK_FORMULA:format(r.id) }, csv))
  end
  return table.concat(lines, "\n")
end

-- If that's turned on, opens the report once you've left the raid with loot you haven't been shown yet.
local function ShowIfRaidOver()
  if not db.unreported or CurrentRaid() or UnitIsDeadOrGhost("player") then return end
  if InCombatLockdown() then return end -- PLAYER_REGEN_ENABLED tries again
  db.unreported = nil
  if not db.openAfterRaid then return end
  local raid = ns.LatestRaid(true)
  if #ns.VisibleLoot(raid) > 0 then ns.Show(raid) end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
local handlers = {}
local lastRaid
local inRaid = true -- so that logging in outside a raid counts as leaving one

function handlers.ADDON_LOADED(name)
  if name ~= ADDON then return end
  GuildRaidLootTrackerDB = GuildRaidLootTrackerDB or {}
  db = GuildRaidLootTrackerDB
  ns.db = db
  db.raids = db.raids or {}
  db.untracked = db.untracked or {} -- map ID or name -> true
  db.seenRaids = db.seenRaids or {} -- map ID or name -> name
  db.deleted = db.deleted or {}
  if db.sync == nil then db.sync = true end
  MigrateLoot()
  UpgradeRaids()
  db.minQuality = db.minQuality or 3
  db.format = db.format or "tsv"
  db.openAfterRaid = db.openAfterRaid or false
  db.autoShow = nil -- the same setting up to version 1.1.0, which was on by default
  ns.CreateUI()
  ns.CreateOptions()
  ns.CreateMinimapButton()
  events:UnregisterEvent("ADDON_LOADED")
end

function handlers.PLAYER_ENTERING_WORLD()
  local raid, mapID = CurrentRaid()
  if raid and raid ~= lastRaid then
    ns.RememberRaid(mapID, raid)
    ns.Print(string.format(TrackedRaid() and "recording loot in %s." or "not tracking %s. You can change that in /grlt options.", raid))
  end
  if raid then lastRaid = raid end
  if inRaid and not raid then ns.ScheduleSync(15) end
  inRaid = raid ~= nil
  C_Timer.After(3, ShowIfRaidOver)
end

handlers.PLAYER_REGEN_ENABLED = ShowIfRaidOver
handlers.PLAYER_UNGHOST = ShowIfRaidOver

function handlers.ENCOUNTER_END(_, encounterName, _, _, success)
  encounterName = Safe(encounterName)
  local name, mapID = TrackedRaid()
  if Safe(success) ~= 1 or not encounterName or not name then return end
  local raid = ActiveRaid(name, mapID)
  -- A boss dies once per raid, so killing it again means this is a new one.
  if raid and raid.bosses[encounterName] then AddRaid(name, time(), mapID) end
  raid = TouchRaid(name, mapID)
  raid.bosses[encounterName] = time()
  raid.lastBoss = encounterName
  ns.Refresh()
end

function handlers.CHAT_MSG_LOOT(text)
  local name, mapID = TrackedRaid()
  if not name then return end
  if not Safe(text) then
    local raid = TouchRaid(name, mapID)
    raid.hidden = (raid.hidden or 0) + 1
    ns.Refresh()
    return
  end
  local link, quantity, player = ParseLootMessage(text)
  if link then Record("chat", link, quantity, player) end
end

function handlers.ENCOUNTER_LOOT_RECEIVED(_, _, link, quantity, player, classFile)
  link, player, classFile = Safe(link), Safe(player), Safe(classFile)
  if not link or not player or not ItemID(link) then return end
  local names = LOCALIZED_CLASS_NAMES_MALE
  Record("encounter", link, Safe(quantity) or 1, player, classFile and names and names[classFile])
end

for event in pairs(handlers) do events:RegisterEvent(event) end
events:SetScript("OnEvent", function(_, event, ...) handlers[event](...) end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local COMMANDS = {
  { "/grlt", "open or close the report" },
  { "/grlt options", "open the options: guild sync, auto-open and raids to track" },
  { "/grlt sync", "check guild members for missing raids now" },
  { "/grlt uncommon, rare or epic", "set the minimum quality shown in the report" },
  { "/grlt auto", "turn opening the report when you leave a raid on or off" },
  { "/grlt reset", "delete all recorded raids, after a confirmation" },
  { "/grlt help", "show this list" },
}

local QUALITY_ARGS = { uncommon = 2, rare = 3, epic = 4 }

SLASH_GUILDRAIDLOOTTRACKER1 = "/grlt"
SLASH_GUILDRAIDLOOTTRACKER2 = "/rlt"
SlashCmdList.GUILDRAIDLOOTTRACKER = function(arg)
  arg = (arg or ""):lower():match("^%s*(.-)%s*$")
  if arg == "" then
    ns.Toggle()
  elseif arg == "reset" then
    ns.ConfirmDeleteAll()
  elseif arg == "options" then
    ns.OpenOptions()
  elseif arg == "sync" then
    ns.SyncNow()
  elseif arg == "test" then -- for development, so this and cleartest aren't in the help
    local count, year = ns.AddTestData()
    ns.Print(string.format("added %d test raids to December %d. /grlt cleartest removes them.", count, year))
  elseif arg == "cleartest" then
    ns.Print(string.format("removed %d test raids.", ns.ClearTestData()))
  elseif QUALITY_ARGS[arg] then
    db.minQuality = QUALITY_ARGS[arg]
    ns.Refresh()
    ns.Print(string.format("reporting %s and better.", ns.QualityName(db.minQuality)))
  elseif arg == "auto" then
    db.openAfterRaid = not db.openAfterRaid
    ns.RefreshOptions()
    ns.Print("opening the report when you leave a raid is " .. (db.openAfterRaid and "on." or "off."))
  else
    ns.Print("commands:")
    for _, command in ipairs(COMMANDS) do print("  |cffffd100" .. command[1] .. "|r - " .. command[2]) end
  end
end
