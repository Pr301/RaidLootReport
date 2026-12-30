local _, ns = ...

-- Dummy raids for trying out the report: /grlt test adds them, /grlt cleartest removes them.
-- Each drop is { minutes after the start, boss, player, class, item ID, item, quality, quantity, notes }.
local RAIDS = {
  { day = 22, hour = 20, name = "Hyjal Summit", loot = {
    { 9, nil, "Testadin", "PALADIN", 7910, "Star Ruby", 2, 2 },
    { 24, "Bandalar", "Testmage", "MAGE", 278203, "Moonwoven Leggings", 4 },
    { 24, "Bandalar", "Testhunter", "HUNTER", 278205, "Longwatch Handguards", 4, 1, { Testhunter = "Won the roll with 98", Testmage = "Grats!" } },
    { 51, "Ancient of Decay", "Testwarrior", "WARRIOR", 278216, "Bulwark of Lost Seasons", 4, 1, { Testwarrior = "Main spec" } },
    { 78, "Elder Minderel", "Testwarrior", "WARRIOR", 278222, "Beastbreaker", 4 },
    { 110, "Anara Chillwind", "Testrogue", "ROGUE", 278221, "Eventide Blade", 4 },
    { 111, "Anara Chillwind", "Testpriest", "PRIEST", 278299, "Robe of Veiled Stars", 4 },
  } },
  { day = 23, hour = 18, name = "Onyxia's Lair", loot = {
    { 22, "Onyxia", "Testwarrior", "WARRIOR", 17068, "Deathbringer", 4 },
    { 22, "Onyxia", "Testlock", "WARLOCK", 17067, "Ancient Cornerstone Grimoire", 4 },
    { 23, "Onyxia", "Testdruid", "DRUID", 17064, "Shard of the Scale", 4, 1, { Testdruid = "Off spec" } },
    { 23, "Onyxia", "Testadin", "PALADIN", 15138, "Onyxia Scale Cloak", 3 },
  } },
  { day = 23, hour = 20, name = "The Barrow Deeps", loot = {
    { 18, "Elder Tangleclaw", "Testshaman", "SHAMAN", 278947, "Hands of the Ancestors", 4 },
    { 40, "Chillhowl", "Testdruid", "DRUID", 18204, "Eskhandar's Pelt", 4 },
    { 66, "Khalith the Dreadspinner", "Testlock", "WARLOCK", 278659, "Webwoven Sash", 4 },
    { 95, "Well of Sorrow", "Testadin", "PALADIN", 278661, "Hexcalibur", 4, 1, { Testadin = "Main spec" } },
    { 131, "Amethrax", "Testwarrior", "WARRIOR", 278658, "Crystalline Rampart", 4 },
  } },
  { day = 24, hour = 19, name = "Hyjal Summit", loot = {
    { 31, "Lady Starsong", "Testdruid", "DRUID", 278457, "Starsong Circlet", 4 },
    { 74, "The Wild King", "Testhunter", "HUNTER", 280213, "Darkened Apotheosis Signet", 4 },
    { 142, "Noruu", "Testdruid", "DRUID", 266153, "Taldramir, the Whispering Wood", 5, 1, { Testdruid = "Finally!", Testmage = "Grats!" } },
  } },
}

local COLORS = { [2] = "1eff00", [3] = "0070dd", [4] = "a335ee", [5] = "ff8000" }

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
      members = { [ns.PlayerFullName()] = true }, test = true } -- no guild, so never synced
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
