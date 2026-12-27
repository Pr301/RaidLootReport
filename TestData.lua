local _, ns = ...

-- Dummy raids for trying out the report: /rlr test adds them, /rlr cleartest removes them.
-- Each drop is { minutes after the start, boss, player, class, item ID, item, quality, quantity, notes }.
local RAIDS = {
  { day = 22, hour = 20, name = "Molten Core", loot = {
    { 12, nil, "Testadin", "PALADIN", 17011, "Lava Core", 3, 2 },
    { 25, "Lucifron", "Testmage", "MAGE", 16800, "Arcanist Boots", 4 },
    { 41, "Magmadar", "Testhunter", "HUNTER", 17069, "Striker's Mark", 4, 1, { Testhunter = "Won the roll with 98", Testmage = "Grats!" } },
    { 63, "Garr", "Testlock", "WARLOCK", 18820, "Talisman of Ephemeral Power", 4 },
    { 63, "Garr", "Testmage", "MAGE", 7910, "Star Ruby", 2, 3 },
    { 128, "Ragnaros", "Testwarrior", "WARRIOR", 17076, "Bonereaver's Edge", 4, 1, { Testwarrior = "Main spec" } },
    { 129, "Ragnaros", "Testrogue", "ROGUE", 17063, "Band of Accuria", 4 },
  } },
  { day = 23, hour = 18, name = "Onyxia's Lair", loot = {
    { 22, "Onyxia", "Testwarrior", "WARRIOR", 17068, "Deathbringer", 4 },
    { 22, "Onyxia", "Testpriest", "PRIEST", 16921, "Halo of Transcendence", 4 },
    { 23, "Onyxia", "Testdruid", "DRUID", 18205, "Eskhandar's Collar", 4, 1, { Testdruid = "Off spec" } },
  } },
  { day = 23, hour = 20, name = "Blackwing Lair", loot = {
    { 35, "Razorgore the Untamed", "Testwarrior", "WARRIOR", 19334, "The Untamed Blade", 4 },
    { 58, "Vaelastrasz the Corrupt", "Testshaman", "SHAMAN", 19360, "Lok'amir il Romathis", 4 },
    { 104, "Chromaggus", "Testrogue", "ROGUE", 19406, "Drake Fang Talisman", 4 },
    { 150, "Nefarian", "Testlock", "WARLOCK", 19379, "Neltharion's Tear", 4, 1, { Testlock = "Main spec" } },
    { 151, "Nefarian", "Testhunter", "HUNTER", 19364, "Ashkandi, Greatsword of the Brotherhood", 4 },
  } },
  { day = 24, hour = 19, name = "Zul'Gurub", loot = {
    { 15, nil, "Testdruid", "DRUID", 7910, "Star Ruby", 2 },
    { 72, "Hakkar", "Testwarrior", "WARRIOR", 19854, "Zin'rokh, Destroyer of Worlds", 4 },
    { 73, "Hakkar", "Testrogue", "ROGUE", 19852, "Ancient Hakkari Manslayer", 4 },
  } },
}

local COLORS = { [2] = "1eff00", [3] = "0070dd", [4] = "a335ee" }

-- Removes the dummy raids and returns how many there were.
function ns.ClearTestData()
  local removed = 0
  for i = #ns.db.raids, 1, -1 do
    if ns.db.raids[i].test then
      ns.DeleteRaid(ns.db.raids[i])
      removed = removed + 1
    end
  end
  return removed
end

-- Adds the dummy raids to the latest December in which all of them are in the past, replacing any from an earlier run.
function ns.AddTestData()
  ns.ClearTestData()
  local now = date("*t")
  local year = now.month == 12 and now.day >= 25 and now.year or now.year - 1
  for _, t in ipairs(RAIDS) do
    local start = time({ year = year, month = 12, day = t.day, hour = t.hour, min = 0, sec = 0 })
    local id = ns.NewID()
    local raid = { id = id, ids = { [id] = true }, name = t.name, start = start, last = start, loot = {}, bosses = {},
      members = { [UnitName("player")] = true }, test = true } -- no guild, so never synced
    for _, drop in ipairs(t.loot) do
      local minutes, boss, player, classFile, id, item, quality, quantity, texts = unpack(drop, 1, 9)
      raid.last = start + minutes * 60
      raid.lastBoss = boss or raid.lastBoss
      if boss then raid.bosses[boss] = true end
      local notes = {}
      for author, text in pairs(texts or {}) do
        notes[author] = { text = text, time = raid.last, class = author == player and classFile or "MAGE" }
      end
      table.insert(raid.loot, { time = raid.last, raid = t.name, boss = boss, player = player,
        class = LOCALIZED_CLASS_NAMES_MALE[classFile], id = id, quality = quality, quantity = quantity or 1,
        link = string.format("|cff%s|Hitem:%d::::::::60:::::|h[%s]|h|r", COLORS[quality], id, item), notes = notes })
    end
    table.insert(ns.db.raids, raid)
  end
  ns.Refresh()
  return #RAIDS, year
end
