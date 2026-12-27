-- RaidLootReport (WoW Forever): records who received which item in a raid, lists it in game and
-- builds a report that pastes into a spreadsheet.
--
-- Everything of Uncommon quality or better is stored; the chosen minimum quality only filters the
-- report, so it can be changed at any time without losing loot.

local ADDON, ns = ...

local PREFIX = "|cffffd100RaidLootReport:|r "
local LOWEST_QUALITY = 2  -- Uncommon
local RAID_GAP = 6 * 3600 -- seconds without activity after which the same raid counts as a new one
local MATCH_WINDOW = 60   -- seconds in which the two loot events can describe the same drop

ns.QUALITIES = { 2, 3, 4 } -- Uncommon, Rare, Epic
ns.COLUMNS = { "Date", "Time", "Raid", "Last boss", "Player", "Class", "Item", "Quality",
  "Item level", "Slot", "Quantity", "Item ID", "Note" }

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

-- Name of the raid you're in, or nil. A raid group inside a dungeon counts too.
local function CurrentRaid()
  local name, instanceType = GetInstanceInfo()
  if instanceType == "raid" or (instanceType == "party" and IsInRaid()) then return Safe(name) end
end

-- Each visit to a raid is one entry in db.raids: { name, start, last, loot, bosses, lastBoss }.
-- "last" is the time of the latest activity.
local function AddRaid(name, start)
  local raid = { name = name, start = start, last = start, loot = {}, bosses = {} }
  table.insert(db.raids, raid)
  return raid
end

-- The entry for the visit in progress, so coming back after a wipe or logout continues it.
local function ActiveRaid(name)
  local found
  for _, raid in ipairs(db.raids) do
    if raid.name == name and not raid.test and time() - raid.last <= RAID_GAP and (not found or raid.start >= found.start) then
      found = raid
    end
  end
  return found
end

-- Like ActiveRaid, but starts an entry if there is none, and marks it as active now.
local function TouchRaid(name)
  local raid = ActiveRaid(name) or AddRaid(name, time())
  raid.last = time()
  return raid
end

-- The most recent raid, or nil.
function ns.LatestRaid()
  local latest
  for _, raid in ipairs(db.raids) do
    if not latest or raid.last >= latest.last then latest = raid end
  end
  return latest
end

function ns.DeleteRaid(raid)
  for i, r in ipairs(db.raids) do
    if r == raid then table.remove(db.raids, i) break end
  end
  ns.Refresh()
end

function ns.DeleteAllRaids()
  wipe(db.raids)
  db.unreported = nil
  ns.Refresh()
  ns.Print("all raids deleted.")
end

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

local function ShortName(name)
  return (name:gsub("%-.*$", ""))
end
ns.ShortName = ShortName

-- The game can report one drop through two events. Each event confirms at most one record made
-- by the other, so two genuine drops of the same item to one player still count twice.
local function ConfirmExisting(raid, source, player, id)
  for i = #raid.loot, 1, -1 do
    local r = raid.loot[i]
    if time() - r.time > MATCH_WINDOW then return end
    if r.source ~= source and not r.confirmed and r.id == id and ShortName(r.player) == ShortName(player) then
      r.confirmed = true
      return r
    end
  end
end

local function Record(source, link, quantity, player, class)
  local raidName = CurrentRaid()
  local id = ItemID(link)
  if not raidName or not id then return end
  local quality = ItemQuality(link)
  if quality and quality < LOWEST_QUALITY then return end -- an unknown quality is kept and resolved later

  player = player or UnitName("player")
  local raid = TouchRaid(raidName)
  local existing = ConfirmExisting(raid, source, player, id)
  if existing then
    if source == "encounter" then existing.boss = raid.lastBoss or existing.boss end
    existing.class = existing.class or class
  else
    if not class then class = Safe((UnitClass(player))) end
    table.insert(raid.loot, { time = time(), raid = raidName, boss = raid.lastBoss, player = player, class = class,
      link = link, id = id, quality = quality, quantity = quantity, source = source })
    db.unreported = true
  end
  ns.Refresh()
end

---------------------------------------------------------------------------
-- Report
---------------------------------------------------------------------------

local function Cell(value, csv)
  value = tostring(value or ""):gsub("[\t\r\n]", " ")
  if csv and value:find('[,"]') then value = '"' .. value:gsub('"', '""') .. '"' end
  return value
end

local function Row(values, csv)
  local cells = {}
  for i = 1, #ns.COLUMNS do cells[i] = Cell(values[i], csv) end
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
    table.insert(lines, Row({ date("%Y-%m-%d", r.time), date("%H:%M:%S", r.time), r.raid, r.boss,
      r.player, r.class, ns.ItemName(r.link), ns.QualityName(r.quality),
      (C_Item.GetDetailedItemLevelInfo(r.link)), ns.ItemSlot(r.id), r.quantity, r.id, r.note }, csv))
  end
  return table.concat(lines, "\n")
end

-- Opens the report once you've left the raid with loot you haven't been shown yet.
local function ShowIfRaidOver()
  if not (db.autoShow and db.unreported) or CurrentRaid() or UnitIsDeadOrGhost("player") then return end
  if InCombatLockdown() then return end -- PLAYER_REGEN_ENABLED tries again
  db.unreported = nil
  if #ns.VisibleLoot(ns.LatestRaid()) > 0 then ns.Show() end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
local handlers = {}
local lastRaid

function handlers.ADDON_LOADED(name)
  if name ~= ADDON then return end
  RaidLootReportDB = RaidLootReportDB or {}
  db = RaidLootReportDB
  ns.db = db
  db.raids = db.raids or {}
  MigrateLoot()
  db.minQuality = db.minQuality or 3
  db.format = db.format or "tsv"
  if db.autoShow == nil then db.autoShow = true end
  ns.CreateUI()
  events:UnregisterEvent("ADDON_LOADED")
end

function handlers.PLAYER_ENTERING_WORLD()
  local raid = CurrentRaid()
  if raid and raid ~= lastRaid then
    ns.Print(string.format("recording loot in %s.", raid))
  end
  if raid then lastRaid = raid end
  C_Timer.After(3, ShowIfRaidOver)
end

handlers.PLAYER_REGEN_ENABLED = ShowIfRaidOver
handlers.PLAYER_UNGHOST = ShowIfRaidOver

function handlers.ENCOUNTER_END(_, encounterName, _, _, success)
  encounterName = Safe(encounterName)
  local name = CurrentRaid()
  if Safe(success) ~= 1 or not encounterName or not name then return end
  local raid = ActiveRaid(name)
  -- A boss dies once per raid, so killing it again means this is a new one.
  if raid and raid.bosses[encounterName] then AddRaid(name, time()) end
  raid = TouchRaid(name)
  raid.bosses[encounterName] = true
  raid.lastBoss = encounterName
  ns.Refresh()
end

function handlers.CHAT_MSG_LOOT(text)
  local name = CurrentRaid()
  if not name then return end
  if not Safe(text) then
    local raid = TouchRaid(name)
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

local QUALITY_ARGS = { uncommon = 2, rare = 3, epic = 4 }

SLASH_RAIDLOOTREPORT1 = "/rlr"
SLASH_RAIDLOOTREPORT2 = "/raidloot"
SlashCmdList.RAIDLOOTREPORT = function(arg)
  arg = (arg or ""):lower():match("^%s*(.-)%s*$")
  if arg == "" then
    ns.Toggle()
  elseif arg == "reset" then
    ns.ConfirmDeleteAll()
  elseif arg == "test" then
    local count, year = ns.AddTestData()
    ns.Print(string.format("added %d test raids to December %d. /rlr cleartest removes them.", count, year))
  elseif arg == "cleartest" then
    ns.Print(string.format("removed %d test raids.", ns.ClearTestData()))
  elseif QUALITY_ARGS[arg] then
    db.minQuality = QUALITY_ARGS[arg]
    ns.Refresh()
    ns.Print(string.format("reporting %s and better.", ns.QualityName(db.minQuality)))
  elseif arg == "auto" then
    db.autoShow = not db.autoShow
    ns.Print("opening the report when you leave a raid is " .. (db.autoShow and "on." or "off."))
  else
    ns.Print("/rlr (open), /rlr uncommon | rare | epic, /rlr reset, /rlr auto, /rlr test, /rlr cleartest")
  end
end
