local _, ns = ...

-- Shares guild raids with guild members over hidden addon messages in the guild channel.
--
-- 1. After login, after a raid and after changes, an addon announces an index: the ID and a content
--    hash of each raid it has. Addons that have something the index lacks answer with their own.
-- 2. Whoever is missing a raid, or has a different version of it, requests it from the announcer.
-- 3. The raid is sent to the whole guild, and every addon merges it into its own copy.
--
-- Everyone in a raid records their own copy, with their own ID. Merging gives the same result in any
-- order, and the lowest ID wins, so all copies end up identical and the messages stop.
--
-- The game blocks addon messages inside instances, so messages wait until you're out.

local PREFIX = "GuildRaidLoot" -- at most 16 characters
local VERSION = "1"
local SYNC_DAYS = 30
local BODY_SIZE = 234          -- a message holds 255 bytes, and our header takes 21
local MAX_CHUNKS = 1500
local SEND_INTERVAL = 1.1      -- the game allows about one message per second
local TRANSFER_TIMEOUT = 180   -- seconds without a new part before giving up on a transfer
local ASK_AGAIN = 600          -- seconds before requesting the same version of a raid again
local DROP_WINDOW = 120        -- seconds between two players' records of the same drop
local KILL_WINDOW = 300        -- seconds between two players' records of the same kill
local RAID_SLACK = 1800        -- seconds two copies of a raid may be apart

local session = ns.NewID()     -- tells our own messages apart from others'
local queue, transferCount = {}, 0
local transfers = {}           -- sender and transfer -> { parts, count, total, time }
local asked, received = {}, {} -- "id:hash" -> time requested by anyone; true if we got it
local heardDigests = {}        -- digest of an index someone announced -> time
local syncAt, replyScope       -- pending announcement; pending answer to an index

---------------------------------------------------------------------------
-- Text format
---------------------------------------------------------------------------

-- Lines end in "~" and fields in ";", both escaped in values.
local function Escape(value)
  return (tostring(value or ""):gsub("[%%;~|%c]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function Line(...)
  local fields = {}
  for i = 1, select("#", ...) do fields[i] = Escape((select(i, ...))) end
  return table.concat(fields, ";") .. "~"
end

local function ParseLine(line)
  local fields = {}
  for field in (line .. ";"):gmatch("(.-);") do
    local value = field:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
    table.insert(fields, value)
  end
  return fields
end

local function Hash(text)
  local h = 5381
  for i = 1, #text do h = (h * 33 + text:byte(i)) % 2147483648 end
  return string.format("%08x", h)
end

-- What other players send ends up in links and on screen, so remove anything with a special meaning.
local function CleanText(text, maxLength)
  text = (text or ""):gsub("[|%c]", ""):sub(1, maxLength)
  return text ~= "" and text or nil
end

local function CleanNumber(text, low, high)
  local n = tonumber(text)
  if n and n >= low and n <= high and n == math.floor(n) then return n end
end

local function CleanTime(text) return CleanNumber(text, 1000000000, time() + 300) end

local function ClassFile(className)
  for _, names in ipairs({ LOCALIZED_CLASS_NAMES_MALE or {}, LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
    for classFile, name in pairs(names) do
      if name == className then return classFile end
    end
  end
end

local function SortedKeys(t)
  local keys = {}
  for key in pairs(t) do table.insert(keys, key) end
  table.sort(keys)
  return keys
end

-- The raid as text. The same content always gives the same text.
local function Serialize(raid)
  local lines = { Line("R", raid.id, raid.mapID, raid.name, raid.start, raid.last) }
  for _, boss in ipairs(SortedKeys(raid.bosses)) do
    if type(raid.bosses[boss]) == "number" then table.insert(lines, Line("K", boss, raid.bosses[boss])) end
  end
  for _, member in ipairs(SortedKeys(raid.members)) do table.insert(lines, Line("M", member)) end

  local drops = {}
  for _, r in ipairs(raid.loot) do
    local item = r.link:match("|H(item:[%d:%-]+)")
    if item then
      local text = { Line("L", r.time, item, ns.ItemName(r.link), r.quality, r.quantity, r.player, ClassFile(r.class), r.boss) }
      for _, author in ipairs(SortedKeys(r.notes or {})) do
        local note = r.notes[author]
        table.insert(text, Line("N", author, note.time, note.class, note.text))
      end
      table.insert(drops, table.concat(text))
    end
  end
  table.sort(drops)
  return table.concat(lines) .. table.concat(drops)
end

-- Reads a raid sent by someone else, or returns nil if it isn't valid.
local function Deserialize(text)
  local raid, r
  for line in text:gmatch("([^~]*)~") do
    local f = ParseLine(line)
    if f[1] == "R" and not raid then
      local id, name = (f[2] or ""):match("^%x%x%x%x%x%x%x%x$"), CleanText(f[4], 100)
      local start, last = CleanTime(f[5]), CleanTime(f[6])
      if not (id and name and start and last and start <= last) then return end
      raid = { id = id, ids = { [id] = true }, mapID = CleanNumber(f[3], 1, 1000000), name = name, start = start,
        last = last, loot = {}, bosses = {}, members = {} }
    elseif not raid then
      return
    elseif f[1] == "K" then
      local boss, killed = CleanText(f[2], 100), CleanTime(f[3])
      if boss and killed then raid.bosses[boss] = killed end
    elseif f[1] == "M" then
      local member = CleanText(f[2], 60)
      if member then raid.members[member] = true end
    elseif f[1] == "L" then
      local dropped, item, name = CleanTime(f[2]), (f[3] or ""):match("^item:%d[%d:%-]*$"), CleanText(f[4], 150)
      local quality, quantity, player = CleanNumber(f[5], 0, 8), CleanNumber(f[6], 1, 100000), CleanText(f[7], 60)
      player = player and ns.CleanName(player)
      r = nil
      if dropped and item and name and quantity and player then
        local names = LOCALIZED_CLASS_NAMES_MALE or {}
        r = { time = dropped, raid = raid.name, boss = CleanText(f[9], 100), player = player,
          class = names[f[8] or ""], id = tonumber(item:match("%d+")), quality = quality, quantity = quantity,
          link = string.format("|cnIQ%d:|H%s|h[%s]|h|r", quality or 1, item, name) }
        table.insert(raid.loot, r)
      end
    elseif f[1] == "N" and r then
      local author, written = CleanText(f[2], 100), CleanTime(f[3])
      if author and written then
        r.notes = r.notes or {}
        r.notes[author] = { time = written, class = CleanText(f[4], 20), text = CleanText(f[5], 1020) or "" }
      end
    end
  end
  return raid
end

---------------------------------------------------------------------------
-- Recognizing and merging copies of a raid
---------------------------------------------------------------------------

-- Who was in the raid. Raids recorded before members were stored fall back to who got loot.
function ns.Roster(raid)
  if next(raid.members) then return raid.members end
  local roster = {}
  for _, r in ipairs(raid.loot or {}) do roster[r.player] = true end
  return roster
end

-- Up to version 1.1.0, your own name was stored without the surname. Rosters are compared by first
-- name, and a name without a surname can be anyone with that first name.
local function FirstNames(roster)
  local names = {}
  for name in pairs(roster) do names[ns.FirstName(name)] = true end
  return names
end

function ns.IsSamePlayer(a, b)
  if a == b then return true end
  return not (ns.HasSurname(a) and ns.HasSurname(b)) and ns.FirstName(a) == ns.FirstName(b)
end

local function FullerName(a, b)
  if ns.HasSurname(a) ~= ns.HasSurname(b) then return ns.HasSurname(a) and a or b end
  return a < b and a or b
end

-- Whether two entries are copies of one raid: same place and time, no boss killed at two different
-- times, and at least half of the smaller group in both.
local function IsSameRaid(a, b)
  if a.test or b.test then return false end
  if a.mapID and b.mapID then
    if a.mapID ~= b.mapID then return false end
  elseif a.name ~= b.name then
    return false
  end
  if a.start > b.last + RAID_SLACK or b.start > a.last + RAID_SLACK then return false end
  for boss, killed in pairs(a.bosses) do
    local other = b.bosses[boss]
    if type(killed) == "number" and type(other) == "number" and math.abs(killed - other) > KILL_WINDOW then return false end
  end
  local rosterA, rosterB, sizeA, sizeB, shared = FirstNames(ns.Roster(a)), FirstNames(ns.Roster(b)), 0, 0, 0
  for name in pairs(rosterA) do
    sizeA = sizeA + 1
    if rosterB[name] then shared = shared + 1 end
  end
  for _ in pairs(rosterB) do sizeB = sizeB + 1 end
  return shared > 0 and shared * 2 >= math.min(sizeA, sizeB)
end

local function SharesID(a, b)
  for id in pairs(a.ids) do
    if b.ids[id] then return true end
  end
  return false
end

-- These pick the same value whichever side it comes from.
local function Lowest(a, b)
  if a == nil or b == nil then return a or b end
  return a < b and a or b
end

local function Highest(a, b)
  if a == nil or b == nil then return a or b end
  return a > b and a or b
end

local function MergeNotes(r, other)
  for author, note in pairs(other.notes or {}) do
    r.notes = r.notes or {}
    local mine = r.notes[author]
    if not mine or note.time > mine.time or (note.time == mine.time and note.text > mine.text) then
      r.notes[author] = note
    end
  end
end

local function MergeRecord(r, other)
  r.time = math.min(r.time, other.time)
  -- Compare without the color, which can be written in two ways.
  if other.link:match("|H.*") < r.link:match("|H.*") then r.link = other.link end
  r.quality = Highest(r.quality, other.quality)
  r.quantity = math.max(r.quantity, other.quantity)
  r.player = FullerName(r.player, other.player)
  r.class = Lowest(r.class, other.class)
  r.boss = Lowest(r.boss, other.boss)
  MergeNotes(r, other)
end

local function SortLoot(loot)
  table.sort(loot, function(a, b)
    if a.time ~= b.time then return a.time < b.time end
    if a.id ~= b.id then return a.id < b.id end
    return a.player < b.player
  end)
end

-- Finds the record of the same drop as r among loot[1..count], preferring the exact name and then
-- the closest time.
local function FindDrop(loot, count, r, isCandidate)
  local best, bestExact, bestGap
  for i = 1, count do
    local other = loot[i]
    local gap, exact = math.abs(other.time - r.time), other.player == r.player
    if other.id == r.id and gap <= DROP_WINDOW and ns.IsSamePlayer(other.player, r.player) and isCandidate(other)
      and (not best or (exact and not bestExact) or (exact == bestExact and gap < bestGap)) then
      best, bestExact, bestGap = other, exact, gap
    end
  end
  return best
end

-- Merges another copy of the raid's loot. Each record pairs with at most one of the other copy, so
-- two real drops of one item to one player stay two.
local function MergeLoot(raid, other)
  local paired, count = {}, #raid.loot
  for _, o in ipairs(other.loot) do
    local match = FindDrop(raid.loot, count, o, function(r) return not paired[r] end)
    if match then
      paired[match] = true
      MergeRecord(match, o)
    else
      table.insert(raid.loot, o)
    end
  end
  SortLoot(raid.loot)
end

-- Repairs names that version 1.1.0 stored without the surname: merges the double entries this
-- caused, and completes the other names where only one person in the raid fits.
function ns.FixNames(raid)
  local paired, loot = {}, {}
  for _, r in ipairs(raid.loot) do
    local match = not ns.HasSurname(r.player) and FindDrop(raid.loot, #raid.loot, r, function(other)
      return ns.HasSurname(other.player) and not paired[other]
    end)
    if match then
      paired[match] = true
      MergeRecord(match, r)
    else
      table.insert(loot, r)
    end
  end
  wipe(raid.loot)
  for i, r in ipairs(loot) do raid.loot[i] = r end

  local me = ns.PlayerFullName()
  local fullNames = {} -- first name -> full name, or false if several people have it
  local function Learn(name)
    if not ns.HasSurname(name) then return end
    local first = ns.FirstName(name)
    if fullNames[first] == nil then fullNames[first] = name elseif fullNames[first] ~= name then fullNames[first] = false end
  end
  for name in pairs(raid.members) do Learn(name) end
  for _, r in ipairs(raid.loot) do
    Learn(r.player)
    for author in pairs(r.notes or {}) do Learn(author) end
  end
  if raid.mine then Learn(me) end
  if fullNames[ns.FirstName(me)] == nil then Learn(me) end
  local function Complete(name)
    return not ns.HasSurname(name) and fullNames[ns.FirstName(name)] or name
  end

  local members = {}
  for name in pairs(raid.members) do members[Complete(name)] = true end
  raid.members = members
  for _, r in ipairs(raid.loot) do
    r.player = Complete(r.player)
    if r.notes then
      local notes = r.notes
      r.notes = {}
      for author, note in pairs(notes) do
        -- Version 1.1.0 stored note authors as "First-Realm".
        local name = Complete(ns.HasSurname(author) and author or ns.FirstName(author))
        MergeNotes(r, { notes = { [name] = note } })
      end
    end
  end
  SortLoot(raid.loot)
end

local function MergeRaid(raid, other)
  for id in pairs(other.ids) do raid.ids[id] = true end
  raid.id = Lowest(raid.id, other.id)
  raid.mapID = raid.mapID or other.mapID
  raid.name = Lowest(raid.name, other.name)
  raid.start = math.min(raid.start, other.start)
  raid.last = math.max(raid.last, other.last)
  raid.mine = raid.mine or other.mine
  raid.guild = raid.guild or other.guild
  raid.hidden = raid.hidden or other.hidden
  raid.lastBoss = raid.lastBoss or other.lastBoss
  for boss, killed in pairs(other.bosses) do
    local own = raid.bosses[boss]
    raid.bosses[boss] = type(own) == "number" and type(killed) == "number" and math.min(own, killed)
      or type(own) == "number" and own or killed
  end
  for member in pairs(other.members) do raid.members[member] = true end
  MergeLoot(raid, other)
  for _, r in ipairs(raid.loot) do r.raid = raid.name end
  ns.FixNames(raid)
end

-- Adds a raid received from a guild member, or merges it into the copy we have.
local function Receive(raid, sender)
  local db = ns.db
  local target
  for i = #db.raids, 1, -1 do
    local own = db.raids[i]
    -- A raid can match two entries here if one was received before we recorded our own. Each is
    -- compared with the result so far, so two different raids are never joined.
    if SharesID(own, raid) or IsSameRaid(own, target or raid) then
      if not target then
        MergeRaid(own, raid)
        target = own
      elseif own.mine and not target.mine then
        MergeRaid(own, target)
        for j, r in ipairs(db.raids) do
          if r == target then table.remove(db.raids, j) break end
        end
        target = own
      else
        MergeRaid(target, own)
        table.remove(db.raids, i)
      end
    end
  end

  if not target then
    for _, deleted in ipairs(db.deleted) do
      if SharesID(deleted, raid) or IsSameRaid(deleted, raid) then
        deleted.ids[raid.id] = true
        return
      end
    end
    for boss, killed in pairs(raid.bosses) do
      if not raid.lastBoss or killed > raid.bosses[raid.lastBoss] then raid.lastBoss = boss end
    end
    ns.FixNames(raid)
    raid.from = sender
    table.insert(db.raids, raid)
    target = raid
  end
  target.guild = (GetGuildInfo("player"))
  ns.RememberRaid(target.mapID, target.name)
end

---------------------------------------------------------------------------
-- Index
---------------------------------------------------------------------------

local function InScope(start, all) return all or start >= time() - SYNC_DAYS * 86400 end

-- Raids that can be shared with your current guild.
local function SharedRaids(all)
  local list, guild = {}, GetGuildInfo("player")
  for _, raid in ipairs(ns.db.raids) do
    if guild and raid.guild == guild and not raid.test and InScope(raid.start, all) then
      table.insert(list, { raid = raid, id = raid.id, hash = Hash(Serialize(raid)) })
    end
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  return list
end

local function Digest(entries)
  local parts = {}
  for i, entry in ipairs(entries) do parts[i] = entry.id .. entry.hash end
  return Hash(table.concat(parts))
end

---------------------------------------------------------------------------
-- Sending
---------------------------------------------------------------------------

local function CanSend()
  return ns.db.sync and IsInGuild() and not ns.CurrentRaid() and not InCombatLockdown() and not IsInInstance()
    and not (C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown())
end

-- Queues a text in parts. key stops the same thing from being queued twice.
local function Send(text, key)
  for _, item in ipairs(queue) do
    if item.key == key then return end
  end
  local total = math.ceil(#text / BODY_SIZE)
  if total > MAX_CHUNKS then return end
  transferCount = (transferCount + 1) % 65536
  table.insert(queue, { text = text, key = key, total = total, nextPart = 1, transfer = transferCount })
  -- Short messages first, so that a long transfer doesn't hold up requests.
  table.sort(queue, function(a, b)
    local aStarted, bStarted = a.nextPart > 1, b.nextPart > 1
    if a.total ~= b.total then return a.total < b.total end
    if aStarted ~= bStarted then return aStarted end
    return a.transfer < b.transfer
  end)
end

local function SendNextPart()
  local item = queue[1]
  if not item or not CanSend() then return end
  local first = (item.nextPart - 1) * BODY_SIZE + 1
  local message = string.format("%s%s%04x%04x%04x", VERSION, session, item.transfer, item.nextPart, item.total)
    .. item.text:sub(first, first + BODY_SIZE - 1)
  local result = C_ChatInfo.SendAddonMessage(PREFIX, message, "GUILD")
  if result == false or (type(result) == "number" and result ~= 0) then return end -- throttled: try again later
  item.nextPart = item.nextPart + 1
  if item.nextPart > item.total then table.remove(queue, 1) end
end

-- kind is "H" (hello: others answer if they have something else) or "A" (answer).
local function SendIndex(kind, all)
  local entries = SharedRaids(all)
  local lines = { Line(kind, all and 1 or 0, Digest(entries)) }
  for _, e in ipairs(entries) do table.insert(lines, Line(e.id, e.hash, e.raid.start, e.raid.mapID)) end
  Send(table.concat(lines), kind)
end

-- Announces our raids in about the given number of seconds. Repeated calls postpone it.
function ns.ScheduleSync(delay)
  syncAt = GetTime() + delay * (1 + math.random())
end

function ns.SyncNow()
  if not ns.db.sync then
    ns.Print("guild sync is off. You can turn it on in /grlt options.")
  elseif not IsInGuild() then
    ns.Print("you're not in a guild.")
  else
    wipe(asked)
    syncAt = nil
    SendIndex("H", ns.db.syncAll)
    ns.Print(CanSend() and "checking for raids from guild members who are online." or "the sync will start once you're out of combat and out of the instance.")
  end
end

---------------------------------------------------------------------------
-- Receiving
---------------------------------------------------------------------------

local function MarkSynced(sender)
  ns.db.lastSync = { time = time(), name = ns.CleanName(sender) }
  ns.Refresh()
  ns.RefreshOptions()
end

local function HandleIndex(kind, all, digest, lines, senderSession, sender)
  heardDigests[digest] = GetTime()
  local theirs = {}
  local wanted = {}
  for i = 2, #lines do
    local f = ParseLine(lines[i])
    local id, hash, start, mapID = f[1], f[2], tonumber(f[3]), tonumber(f[4])
    if id and hash and start then
      theirs[id] = hash
      local key, own, deleted = id .. ":" .. hash, nil, false
      for _, raid in ipairs(ns.db.raids) do
        if raid.ids[id] then own = raid end
      end
      for _, raid in ipairs(ns.db.deleted) do deleted = deleted or raid.ids[id] end
      local same = own and own.id == id and Hash(Serialize(own)) == hash
      if not same and (own or not deleted) and not received[key] and InScope(start, ns.db.syncAll)
        and ns.IsTracked(mapID) and not (asked[key] and GetTime() - asked[key] < ASK_AGAIN) then
        table.insert(wanted, { id = id, hash = hash, key = key })
      end
    end
  end

  for _, want in ipairs(wanted) do
    -- Wait a random moment: if someone else asks first, their answer reaches us too.
    C_Timer.After(1 + math.random() * 4, function()
      if received[want.key] or (asked[want.key] and GetTime() - asked[want.key] < ASK_AGAIN) then return end
      asked[want.key] = GetTime()
      Send(Line("Q", senderSession, want.id, want.hash), want.key)
    end)
  end
  if #wanted == 0 then MarkSynced(sender) end

  if kind ~= "H" then return end
  for _, entry in ipairs(SharedRaids(all)) do
    if theirs[entry.id] ~= entry.hash then
      replyScope = { all = all }
      C_Timer.After(2 + math.random() * 8, function()
        if not replyScope then return end
        local scope = replyScope.all
        replyScope = nil
        local heard = heardDigests[Digest(SharedRaids(scope))]
        if heard and GetTime() - heard < 60 then return end -- someone else with the same raids answered
        SendIndex("A", scope)
      end)
      return
    end
  end
end

local function HandleRaid(text, sender)
  local raid = Deserialize(text)
  if not raid then return end
  if not ns.IsTracked(raid.mapID, raid.name) then return end
  local known = false
  for _, own in ipairs(ns.db.raids) do known = known or SharesID(own, raid) end
  if not known and not InScope(raid.start, ns.db.syncAll) then return end

  local before = Digest(SharedRaids(true))
  received[raid.id .. ":" .. Hash(text)] = true
  Receive(raid, ns.CleanName(sender))
  MarkSynced(sender)
  -- Pass on what changed, unless another member announces the same result first.
  if Digest(SharedRaids(true)) ~= before then ns.ScheduleSync(30) end
end

local function HandleText(text, senderSession, sender)
  local lines = {}
  for line in text:gmatch("([^~]*)~") do table.insert(lines, line) end
  local f = ParseLine(lines[1] or "")
  if (f[1] == "H" or f[1] == "A") and f[3] then
    HandleIndex(f[1], f[2] == "1", f[3], lines, senderSession, sender)
  elseif f[1] == "Q" and f[3] and f[4] then
    asked[f[3] .. ":" .. f[4]] = GetTime()
    if f[2] ~= session then return end
    for _, entry in ipairs(SharedRaids(true)) do
      if entry.raid.ids[f[3]] then Send(Serialize(entry.raid), "raid" .. entry.id) return end
    end
  elseif f[1] == "R" then
    HandleRaid(text, sender)
  end
end

local function HandleMessage(message, sender)
  local version, senderSession, transfer, part, total, body =
    message:match("^(%d)(%x%x%x%x%x%x%x%x)(%x%x%x%x)(%x%x%x%x)(%x%x%x%x)(.*)$")
  if version ~= VERSION or senderSession == session then return end
  part, total = tonumber(part, 16), tonumber(total, 16)
  if part < 1 or part > total or total > MAX_CHUNKS then return end

  local key = sender .. senderSession .. transfer
  local t = transfers[key]
  if not t then
    t = { parts = {}, count = 0, total = total }
    transfers[key] = t
  end
  t.time = GetTime()
  if t.total ~= total or t.parts[part] then return end
  t.parts[part] = body
  t.count = t.count + 1
  if t.count == total then
    transfers[key] = nil
    HandleText(table.concat(t.parts), senderSession, sender)
  end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)

local events = CreateFrame("Frame")
events:RegisterEvent("CHAT_MSG_ADDON")
events:SetScript("OnEvent", function(_, _, prefix, message, channel, sender)
  if issecretvalue and (issecretvalue(prefix) or issecretvalue(message) or issecretvalue(channel) or issecretvalue(sender)) then return end
  if prefix ~= PREFIX or channel ~= "GUILD" or not (ns.db and ns.db.sync) then return end
  HandleMessage(message, sender)
end)

C_Timer.NewTicker(SEND_INTERVAL, function()
  if not ns.db then return end
  if not ns.db.sync then wipe(queue) return end
  local now = GetTime()
  for key, t in pairs(transfers) do
    if now - t.time > TRANSFER_TIMEOUT then transfers[key] = nil end
  end
  if syncAt and now >= syncAt and CanSend() and GetGuildInfo("player") then
    syncAt = nil
    local heard = heardDigests[Digest(SharedRaids(ns.db.syncAll))]
    if not heard or now - heard > 120 then SendIndex("H", ns.db.syncAll) end
  end
  SendNextPart()
end)
