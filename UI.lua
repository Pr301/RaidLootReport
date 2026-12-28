local _, ns = ...

local FRAME_WIDTH = 860
local LIST_WIDTH = FRAME_WIDTH - 48
local ROW_HEIGHT, HEADER_HEIGHT = 30, 26
local CELL_WIDTH, CELL_HEIGHT = 116, 62
local ENTRY_HEIGHT, ENTRIES_PER_DAY = 15, 3
local WEEKDAYS = { "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" }

local frame, titleText, statusText, viewButton, deleteButton, qualityLabel
local listScroll, listContent, emptyText             -- loot list
local rawScroll, editBox, formatButton, selectButton -- raw data
local calendar, monthText                            -- calendar
local optionsScroll, optionsContent, optionsButton, syncCheck, syncAllCheck, syncText, autoCheck, minimapCheck -- options
local raidChecks = {}
local qualityButtons, rows, headers, cells = {}, {}, {}, {}
local view = "list" -- "list", "raw", "calendar" or "options"
local selectedRaid  -- raid picked in the calendar; nil shows the latest one
local shownYear, shownMonth
local dayOffsets = {} -- day of the month -> first raid shown, for days with more raids than fit
local reportText = ""

local COPY_KEY = IsMacClient and IsMacClient() and "Cmd+C" or "Ctrl+C"

local function DeleteDialog(text, onAccept)
  return {
    text = text .. " This can't be undone.",
    button1 = YES,
    button2 = NO,
    OnAccept = onAccept,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
  }
end

StaticPopupDialogs.GUILDRAIDLOOTTRACKER_DELETE_ALL =
  DeleteDialog("Delete all recorded raids, with their loot and notes?", function() ns.DeleteAllRaids() end)

function ns.ConfirmDeleteAll() StaticPopup_Show("GUILDRAIDLOOTTRACKER_DELETE_ALL") end

StaticPopupDialogs.GUILDRAIDLOOTTRACKER_SYNC_ALL = {
  text = "Sync raids of any age? With a lot of data this can take a long time, and it may fail or stay incomplete if you or the sender log out or enter an instance.",
  button1 = YES,
  button2 = NO,
  OnAccept = function()
    ns.db.syncAll = true
    ns.Refresh()
    ns.SyncNow()
  end,
  OnCancel = function() ns.Refresh() end,
  timeout = 0,
  whileDead = true,
  hideOnEscape = true,
  preferredIndex = 3,
}

local function CreateButton(text, width, onClick)
  local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  b:SetSize(width, 22)
  b:SetText(text)
  b:SetScript("OnClick", onClick)
  return b
end

local function ShownRaid() return selectedRaid or ns.LatestRaid() end

local function RaidTitle(raid) return raid.name .. ", " .. date("%Y-%m-%d", raid.start) end

---------------------------------------------------------------------------
-- Loot list
---------------------------------------------------------------------------

-- Records hold the class as a localized name, so look up which class that is.
local function ClassColor(className)
  if not className then return end
  for _, names in ipairs({ LOCALIZED_CLASS_NAMES_MALE or {}, LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
    for classFile, name in pairs(names) do
      if name == className then return RAID_CLASS_COLORS[classFile] end
    end
  end
end

local function SetColor(fontString, color)
  if color then fontString:SetTextColor(color.r, color.g, color.b) else fontString:SetTextColor(1, 1, 1) end
end

local function CreateText(parent, font, x, width)
  local text = parent:CreateFontString(nil, "OVERLAY", font)
  text:SetPoint("LEFT", x, 0)
  text:SetWidth(width)
  text:SetJustifyH("LEFT")
  text:SetWordWrap(false)
  return text
end

local function ColorName(name, classFile)
  local color = classFile and RAID_CLASS_COLORS[classFile]
  if not color then return name end
  return string.format("|cff%02x%02x%02x%s|r", math.floor(color.r * 255), math.floor(color.g * 255),
    math.floor(color.b * 255), name)
end

-- Shows everyone's notes on one line. While you type, it's an edit box with only your own note,
-- which saves as you type.
local function CreateNoteBox(row)
  local box = CreateFrame("EditBox", nil, row)
  box:SetPoint("LEFT", 480, 0)
  box:SetSize(264, 22)
  box:SetFontObject(GameFontHighlightSmall)
  box:SetTextInsets(6, 6, 0, 0)
  box:SetAutoFocus(false)
  box:SetMaxLetters(255)
  local background = box:CreateTexture(nil, "BACKGROUND")
  background:SetAllPoints()
  background:SetColorTexture(1, 1, 1, 0.05)
  box.summary = CreateText(box, "GameFontHighlightSmall", 6, 252)

  function box:ShowNotes()
    local parts = {}
    for i, note in ipairs(row.record and ns.Notes(row.record) or {}) do
      parts[i] = ColorName(note.name, note.class) .. ": " .. note.text
    end
    self.summary:SetText(#parts > 0 and table.concat(parts, ", ") or "|cff808080Add note|r")
    self.summary:SetShown(not self:HasFocus())
  end

  box:SetScript("OnTextChanged", function(self, userInput)
    if userInput and row.record then ns.SetOwnNote(row.record, self:GetText()) end
  end)
  box:SetScript("OnEditFocusGained", function(self)
    GameTooltip:Hide()
    self:SetText(row.record and ns.OwnNote(row.record) or "")
    self.summary:Hide()
  end)
  box:SetScript("OnEditFocusLost", function(self)
    self:SetText("")
    self:ShowNotes()
    self.summary:Show()
  end)
  box:SetScript("OnEnterPressed", box.ClearFocus)
  box:SetScript("OnEscapePressed", box.ClearFocus)
  box:SetScript("OnEnter", function(self)
    local notes = row.record and ns.Notes(row.record) or {}
    if #notes == 0 or self:HasFocus() then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText("Notes")
    for _, note in ipairs(notes) do
      GameTooltip:AddLine(ColorName(note.name, note.class) .. ": " .. note.text, 1, 1, 1, true)
    end
    GameTooltip:Show()
  end)
  box:SetScript("OnLeave", GameTooltip_Hide)
  return box
end

-- Points a row at another record. New loot and syncing refresh the list, so a note being typed for
-- the same record is left alone.
local function SetRowRecord(row, record)
  if row.record ~= record then
    row.note:ClearFocus()
    row.record = record
  end
  row.note:ShowNotes()
end

local function CreateRow()
  local row = CreateFrame("Button", nil, listContent)
  row:SetSize(LIST_WIDTH, ROW_HEIGHT)
  local highlight = row:CreateTexture(nil, "HIGHLIGHT")
  highlight:SetAllPoints()
  highlight:SetColorTexture(1, 1, 1, 0.08)

  row.icon = row:CreateTexture(nil, "ARTWORK")
  row.icon:SetSize(26, 26)
  row.icon:SetPoint("LEFT", 6, 0)
  row.item = CreateText(row, "GameFontHighlight", 40, 300)
  row.player = CreateText(row, "GameFontHighlight", 346, 126)
  row.time = CreateText(row, "GameFontDisableSmall", 752, 52)
  row.time:SetJustifyH("RIGHT")
  row.note = CreateNoteBox(row)

  row:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
    GameTooltip:SetHyperlink(self.link)
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", GameTooltip_Hide)
  row:SetScript("OnClick", function(self) HandleModifiedItemClick(self.link) end) -- Shift: link in chat
  return row
end

local function CreateHeader()
  local header = CreateFrame("Frame", nil, listContent)
  header:SetSize(LIST_WIDTH, HEADER_HEIGHT)
  header.boss = CreateText(header, "GameFontNormal", 6, 600)
  local line = header:CreateTexture(nil, "ARTWORK")
  line:SetColorTexture(1, 0.82, 0, 0.25)
  line:SetHeight(1)
  line:SetPoint("BOTTOMLEFT", 6, 2)
  line:SetPoint("BOTTOMRIGHT", -6, 2)
  return header
end

-- Lists the records in the order they dropped, under a heading per boss.
local function RefreshList(loot)
  local y, headerCount, previous = 0, 0, nil
  local function Place(pool, index, create, height)
    local f = pool[index] or create()
    pool[index] = f
    f:SetPoint("TOPLEFT", 0, -y)
    f:Show()
    y = y + height
    return f
  end

  for i, r in ipairs(loot) do
    if not previous or r.boss ~= previous.boss then
      headerCount = headerCount + 1
      local header = Place(headers, headerCount, CreateHeader, HEADER_HEIGHT)
      header.boss:SetText(r.boss or "Before the first boss")
    end
    previous = r

    local row = Place(rows, i, CreateRow, ROW_HEIGHT)
    row.link = r.link
    SetRowRecord(row, r)
    row.icon:SetTexture(select(5, C_Item.GetItemInfoInstant(r.id)) or "Interface\\Icons\\INV_Misc_QuestionMark")
    local name = ns.ItemName(r.link) or ("Item " .. r.id)
    row.item:SetText(r.quantity > 1 and (name .. " x" .. r.quantity) or name)
    SetColor(row.item, r.quality and ITEM_QUALITY_COLORS[r.quality])
    row.player:SetText(ns.ShortName(r.player))
    SetColor(row.player, ClassColor(r.class))
    row.time:SetText(date("%H:%M", r.time))
  end

  for i = #loot + 1, #rows do
    SetRowRecord(rows[i], nil)
    rows[i]:Hide()
  end
  for i = headerCount + 1, #headers do headers[i]:Hide() end
  listContent:SetHeight(math.max(y, 1))
end

---------------------------------------------------------------------------
-- Calendar
---------------------------------------------------------------------------

local SetView

local function WasThere(raid) return raid.mine or raid.members[UnitName("player")] ~= nil end

local function ShowMonth(year, month)
  if month < 1 then year, month = year - 1, 12 elseif month > 12 then year, month = year + 1, 1 end
  shownYear, shownMonth = year, month
  wipe(dayOffsets)
end

local function CreateEntry(cell, index)
  local entry = CreateFrame("Button", nil, cell)
  entry:SetSize(CELL_WIDTH - 6, ENTRY_HEIGHT)
  entry:SetPoint("TOPLEFT", 3, -15 - (index - 1) * ENTRY_HEIGHT)
  local highlight = entry:CreateTexture(nil, "HIGHLIGHT")
  highlight:SetAllPoints()
  highlight:SetColorTexture(1, 1, 1, 0.15)
  entry.text = CreateText(entry, "GameFontNormalSmall", 3, CELL_WIDTH - 12)

  entry:SetScript("OnClick", function(self)
    if self.raid then
      selectedRaid = self.raid
      listScroll:SetVerticalScroll(0)
      SetView("list")
    else -- "more": page through the day's raids
      dayOffsets[cell.day] = self.nextOffset
      ns.Refresh()
    end
  end)
  entry:SetScript("OnEnter", function(self)
    local raid = self.raid
    if not raid then return end
    local loot, total = ns.VisibleLoot(raid)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(raid.name)
    GameTooltip:AddLine(date("%Y-%m-%d, %H:%M", raid.start) .. " to " .. date("%H:%M", raid.last), 1, 1, 1)
    GameTooltip:AddLine(string.format("%d of %d items shown", #loot, total), 1, 1, 1)
    if raid.lastBoss then GameTooltip:AddLine("Last boss: " .. raid.lastBoss, 1, 1, 1) end
    if not WasThere(raid) then GameTooltip:AddLine("You weren't in this raid") end
    if raid.from then GameTooltip:AddLine("Received from " .. raid.from, 0.6, 0.6, 0.6) end
    GameTooltip:Show()
  end)
  entry:SetScript("OnLeave", GameTooltip_Hide)
  return entry
end

local function CreateCell(index)
  local cell = CreateFrame("Frame", nil, calendar)
  cell:SetSize(CELL_WIDTH - 2, CELL_HEIGHT - 2)
  cell:SetPoint("TOPLEFT", (index - 1) % 7 * CELL_WIDTH, -46 - math.floor((index - 1) / 7) * CELL_HEIGHT)
  cell.background = cell:CreateTexture(nil, "BACKGROUND")
  cell.background:SetAllPoints()
  cell.number = cell:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  cell.number:SetPoint("TOPRIGHT", -4, -3)
  cell.entries = {}
  for i = 1, ENTRIES_PER_DAY do cell.entries[i] = CreateEntry(cell, i) end
  return cell
end

local function RefreshCell(cell, day, raids, isToday)
  cell.day = day
  cell.number:SetText(day)
  if isToday then cell.background:SetColorTexture(1, 0.82, 0, 0.18) else cell.background:SetColorTexture(1, 1, 1, 0.05) end

  local paged = #raids > ENTRIES_PER_DAY
  local perPage = paged and ENTRIES_PER_DAY - 1 or ENTRIES_PER_DAY
  local offset = dayOffsets[day] or 0
  if offset >= #raids then offset = 0 end
  for i, entry in ipairs(cell.entries) do
    entry.raid = i <= perPage and raids[offset + i] or nil
    if entry.raid then
      entry.text:SetText(entry.raid.name)
      entry.text:SetAlpha(WasThere(entry.raid) and 1 or 0.55)
    elseif paged and i == ENTRIES_PER_DAY then
      local left = #raids - offset - perPage
      entry.text:SetAlpha(1)
      entry.nextOffset = left > 0 and offset + perPage or 0
      entry.text:SetText(left > 0 and string.format("%d more...", left) or "Back to first")
    end
    entry:SetShown(entry.raid ~= nil or (paged and i == ENTRIES_PER_DAY))
  end
end

local function RefreshCalendar()
  local firstDay = time({ year = shownYear, month = shownMonth, day = 1, hour = 12 })
  monthText:SetText(date("%B %Y", firstDay))

  local byDay = {}
  for _, raid in ipairs(ns.db.raids) do
    local t = date("*t", raid.start)
    if t.year == shownYear and t.month == shownMonth then
      byDay[t.day] = byDay[t.day] or {}
      table.insert(byDay[t.day], raid)
    end
  end

  local blanks = (date("*t", firstDay).wday + 5) % 7 -- days before the 1st in a week that starts on Monday
  local days = 28
  while days < 31 and date("*t", firstDay + days * 86400).month == shownMonth do days = days + 1 end
  local today = date("*t")
  for i = 1, 42 do
    cells[i] = cells[i] or CreateCell(i)
    local day = i - blanks
    local inMonth = day >= 1 and day <= days
    cells[i]:SetShown(inMonth)
    if inMonth then
      local raids = byDay[day] or {}
      table.sort(raids, function(a, b) return a.start < b.start end)
      RefreshCell(cells[i], day, raids, today.year == shownYear and today.month == shownMonth and today.day == day)
    end
  end
end

---------------------------------------------------------------------------
-- Options
---------------------------------------------------------------------------

local function CreateCheck(text, width, onClick)
  local check = CreateFrame("CheckButton", nil, optionsContent, "UICheckButtonTemplate")
  check:SetSize(24, 24)
  check:SetHitRectInsets(0, -width, 0, 0) -- make the label clickable
  check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  check.label:SetPoint("LEFT", check, "RIGHT", 4, 0)
  check.label:SetText(text)
  check:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
  return check
end

local function CreateOptionText(font, text, y)
  local fontString = optionsContent:CreateFontString(nil, "OVERLAY", font)
  fontString:SetPoint("TOPLEFT", 10, y)
  fontString:SetText(text)
  return fontString
end

local function CreateOptions()
  optionsContent = CreateFrame("Frame", nil, optionsScroll)
  optionsContent:SetSize(LIST_WIDTH, 1)
  optionsScroll:SetScrollChild(optionsContent)

  CreateOptionText("GameFontNormalLarge", "Guild sync", -6)
  syncCheck = CreateCheck("Share guild raids with guild members who have this addon", 420, function(checked)
    ns.db.sync = checked
    if checked then ns.ScheduleSync(5) end
    ns.Refresh()
  end)
  syncCheck:SetPoint("TOPLEFT", 8, -30)
  syncAllCheck = CreateCheck("Also sync raids older than 30 days (may be slow or fail with a lot of data)", 520, function(checked)
    if checked then
      StaticPopup_Show("GUILDRAIDLOOTTRACKER_SYNC_ALL")
    else
      ns.db.syncAll = false
    end
    ns.Refresh() -- stays unticked until the warning is accepted
  end)
  syncAllCheck:SetPoint("TOPLEFT", 8, -56)
  local syncNow = CreateButton("Sync now", 90, ns.SyncNow)
  syncNow:SetParent(optionsContent)
  syncNow:SetPoint("TOPLEFT", 10, -88)
  syncText = optionsContent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  syncText:SetPoint("LEFT", syncNow, "RIGHT", 10, 0)

  CreateOptionText("GameFontNormalLarge", "Report", -128)
  autoCheck = CreateCheck("Open the report when you leave a raid", 300, function(checked) ns.db.openAfterRaid = checked end)
  autoCheck:SetPoint("TOPLEFT", 8, -152)
  minimapCheck = CreateCheck("Show the minimap icon", 200, function(checked)
    ns.db.hideMinimapButton = not checked
    ns.UpdateMinimapButton()
  end)
  minimapCheck:SetPoint("TOPLEFT", 8, -178)

  CreateOptionText("GameFontNormalLarge", "Raids to track", -220)
  CreateOptionText("GameFontHighlightSmall",
    "Unticked raids aren't recorded or received. Raids you already have are kept. Other raids are added here on your first visit.", -242)
end

local function RefreshOptions()
  local db = ns.db
  syncCheck:SetChecked(db.sync)
  syncAllCheck:SetChecked(db.syncAll)
  autoCheck:SetChecked(db.openAfterRaid)
  minimapCheck:SetChecked(not db.hideMinimapButton)
  syncText:SetText(db.lastSync and string.format("Last synced with %s, %s", db.lastSync.name, date("%Y-%m-%d %H:%M", db.lastSync.time))
    or "Not synced with anyone yet")

  local raids = ns.TrackableRaids()
  for i, raid in ipairs(raids) do
    local check = raidChecks[i]
    if not check then
      check = CreateCheck("", 220, function(checked)
        ns.db.untracked[raidChecks[i].key] = not checked or nil
      end)
      check:SetPoint("TOPLEFT", 8 + (i - 1) % 3 * 260, -264 - math.floor((i - 1) / 3) * 26)
      raidChecks[i] = check
    end
    check.key = raid.key
    check.label:SetText(raid.name)
    check:SetChecked(not db.untracked[raid.key])
  end
  optionsContent:SetHeight(272 + math.ceil(#raids / 3) * 26)
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------

local function RefreshReport(raid)
  local loot, total = ns.VisibleLoot(raid)
  local status = string.format("Showing %d of %d items.", #loot, total)
  if view == "raw" then
    local text = ns.BuildReport(loot)
    if text ~= reportText then
      reportText = text
      editBox:SetText(text)
    end
    formatButton:SetText(ns.db.format == "csv" and "Format: CSV" or "Format: Tabs")
    status = status .. string.format(" Click Select all, then press %s.", COPY_KEY)
  else
    RefreshList(loot)
    emptyText:SetText(total == 0 and "No raid loot recorded yet." or "No recorded loot of this quality.")
    emptyText:SetShown(#loot == 0)
  end
  if raid and raid.hidden then
    status = status .. string.format("\n|cffff8800The game hid %d loot messages, so some items may be missing.|r", raid.hidden)
  end
  return status
end

function ns.Refresh()
  if not (frame and frame:IsShown()) then return end
  if selectedRaid and not tContains(ns.db.raids, selectedRaid) then selectedRaid = nil end -- deleted
  local raid = ShownRaid()
  local inCalendar, inOptions, inRaw = view == "calendar", view == "options", view == "raw"
  local inReport = not inCalendar and not inOptions

  calendar:SetShown(inCalendar)
  optionsScroll:SetShown(inOptions)
  listScroll:SetShown(view == "list")
  rawScroll:SetShown(inRaw)
  emptyText:Hide()
  formatButton:SetShown(inRaw)
  selectButton:SetShown(inRaw)
  viewButton:SetShown(inReport)
  viewButton:SetText(inRaw and "Loot list" or "Raw data")
  optionsButton:SetText(inOptions and "Loot list" or "Options")
  deleteButton:SetShown(inReport and raid ~= nil)
  qualityLabel:SetShown(inReport)
  for quality, button in pairs(qualityButtons) do
    button:SetShown(inReport)
    button:SetChecked(quality == ns.db.minQuality)
  end

  if inOptions then
    titleText:SetText("Guild Raid Loot Tracker: Options")
    RefreshOptions()
    statusText:SetText("Changes are saved right away.")
  elseif inCalendar then
    titleText:SetText("Guild Raid Loot Tracker")
    RefreshCalendar()
    statusText:SetText(string.format("%d raids recorded. Click a raid to see its loot.", #ns.db.raids))
  else
    titleText:SetText(raid and "Guild Raid Loot Tracker: " .. RaidTitle(raid) or "Guild Raid Loot Tracker")
    statusText:SetText(RefreshReport(raid))
  end
end

-- Opens the window on the given raid's loot.
function ns.Show(raid)
  frame:Show()
  selectedRaid = raid
  SetView("list")
end

function ns.ShowOptions()
  frame:Show()
  SetView("options")
end

function ns.Toggle() frame:SetShown(not frame:IsShown()) end
GuildRaidLootTracker_Toggle = ns.Toggle -- for the addon compartment (## AddonCompartmentFunc)

local function SelectAll()
  editBox:SetFocus()
  editBox:HighlightText()
end

function SetView(newView)
  view = newView
  ns.Refresh()
  if view == "raw" then SelectAll() else editBox:ClearFocus() end
end

local function OpenCalendar()
  local t = date("*t", ShownRaid() and ShownRaid().start or time())
  ShowMonth(t.year, t.month)
  SetView("calendar")
end

StaticPopupDialogs.GUILDRAIDLOOTTRACKER_DELETE =
  DeleteDialog("Delete %s, with its loot and notes?", function(_, raid)
    OpenCalendar()
    ns.DeleteRaid(raid)
  end)

-- Draws a small calendar page showing today's date.
local function CreateCalendarButton()
  local b = CreateFrame("Button", nil, frame)
  b:SetSize(22, 22)
  local page = b:CreateTexture(nil, "BACKGROUND")
  page:SetAllPoints()
  page:SetColorTexture(0.93, 0.89, 0.78)
  local band = b:CreateTexture(nil, "ARTWORK")
  band:SetPoint("TOPLEFT")
  band:SetPoint("TOPRIGHT")
  band:SetHeight(6)
  band:SetColorTexture(0.7, 0.12, 0.1)
  local highlight = b:CreateTexture(nil, "HIGHLIGHT")
  highlight:SetAllPoints()
  highlight:SetColorTexture(1, 1, 1, 0.3)
  local day = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  day:SetPoint("CENTER", 0, -3)
  day:SetTextColor(0.15, 0.1, 0.05)
  day:SetShadowOffset(0, 0)
  b:SetScript("OnShow", function() day:SetText(date("*t").day) end)
  day:SetText(date("*t").day)

  b:SetScript("OnClick", function()
    if view == "calendar" then SetView("list") else OpenCalendar() end
  end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Raid calendar")
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", GameTooltip_Hide)
  return b
end

local function CreateCalendar()
  calendar = CreateFrame("Frame", nil, frame)
  calendar:SetPoint("TOPLEFT", 24, -32)
  calendar:SetSize(CELL_WIDTH * 7, 46 + CELL_HEIGHT * 6)
  monthText = calendar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  monthText:SetPoint("TOP", 0, -4)

  for _, arrow in ipairs({ { "<", -110, -1 }, { ">", 110, 1 } }) do
    local b = CreateButton(arrow[1], 26, function()
      ShowMonth(shownYear, shownMonth + arrow[3])
      ns.Refresh()
    end)
    b:SetParent(calendar)
    b:SetPoint("TOP", arrow[2], 0)
  end
  for i, name in ipairs(WEEKDAYS) do
    local text = calendar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("TOP", calendar, "TOPLEFT", (i - 0.5) * CELL_WIDTH, -30)
    text:SetText(name)
  end
end

local function CreateScroll()
  local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 14, -60)
  scroll:SetPoint("BOTTOMRIGHT", -34, 48)
  return scroll
end

function ns.CreateUI()
  frame = CreateFrame("Frame", "GuildRaidLootTrackerFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(FRAME_WIDTH, 510)
  frame:SetPoint("CENTER")
  frame:SetFrameStrata("HIGH")
  frame:SetMovable(true)
  frame:SetClampedToScreen(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:Hide()
  tinsert(UISpecialFrames, "GuildRaidLootTrackerFrame") -- close with Escape

  titleText = frame.TitleText or frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  titleText:SetPoint("TOP", 0, -5)

  qualityLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  qualityLabel:SetPoint("TOPLEFT", 16, -36)
  qualityLabel:SetText("Minimum quality:")

  local x = 130
  for _, quality in ipairs(ns.QUALITIES) do
    local b = CreateFrame("CheckButton", nil, frame, "UIRadioButtonTemplate")
    b:SetPoint("TOPLEFT", x, -34)
    b:SetHitRectInsets(0, -75, 0, 0) -- make the label clickable
    local text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("LEFT", b, "RIGHT", 3, 0)
    text:SetText(ns.QualityName(quality))
    local color = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
    if color then text:SetTextColor(color.r, color.g, color.b) end
    b:SetScript("OnClick", function()
      ns.db.minQuality = quality
      ns.Refresh()
    end)
    qualityButtons[quality] = b
    x = x + 100
  end

  formatButton = CreateButton("", 110, function()
    ns.db.format = ns.db.format == "csv" and "tsv" or "csv"
    ns.Refresh()
  end)
  viewButton = CreateButton("", 90, function() SetView(view == "raw" and "list" or "raw") end)
  local calendarButton = CreateCalendarButton()
  calendarButton:SetPoint("TOPRIGHT", -16, -30)
  optionsButton = CreateButton("", 80, function() SetView(view == "options" and "list" or "options") end)
  optionsButton:SetPoint("RIGHT", calendarButton, "LEFT", -8, 0)
  viewButton:SetPoint("RIGHT", optionsButton, "LEFT", -6, 0)
  formatButton:SetPoint("RIGHT", viewButton, "LEFT", -6, 0)

  listScroll = CreateScroll()
  listContent = CreateFrame("Frame", nil, listScroll)
  listContent:SetSize(LIST_WIDTH, 1)
  listScroll:SetScrollChild(listContent)
  emptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  emptyText:SetPoint("CENTER", listScroll)

  rawScroll = CreateScroll()
  optionsScroll = CreateScroll()
  CreateOptions()
  editBox = CreateFrame("EditBox", nil, rawScroll)
  editBox:SetMultiLine(true)
  editBox:SetMaxLetters(0)
  editBox:SetAutoFocus(false)
  editBox:SetFontObject(ChatFontNormal)
  editBox:SetWidth(LIST_WIDTH - 12)
  editBox:SetScript("OnEscapePressed", editBox.ClearFocus)
  editBox:SetScript("OnTextChanged", function(self, userInput)
    if userInput then -- read-only: undo typing, keep it ready to copy
      self:SetText(reportText)
      self:HighlightText()
    end
  end)
  rawScroll:SetScrollChild(editBox)

  statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  statusText:SetPoint("BOTTOMLEFT", 16, 14)
  statusText:SetJustifyH("LEFT")

  CreateCalendar()

  deleteButton = CreateButton("Delete raid", 90, function()
    local raid = ShownRaid()
    StaticPopup_Show("GUILDRAIDLOOTTRACKER_DELETE", RaidTitle(raid), nil, raid)
  end)
  deleteButton:SetPoint("BOTTOMRIGHT", -14, 14)
  selectButton = CreateButton("Select all", 90, SelectAll)
  selectButton:SetPoint("RIGHT", deleteButton, "LEFT", -6, 0)

  frame:SetScript("OnShow", function() -- always open on the latest raid's loot
    selectedRaid = nil
    SetView("list")
  end)
end
