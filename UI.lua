local _, ns = ...

local FRAME_WIDTH = 860
local LIST_WIDTH = FRAME_WIDTH - 48
local ROW_HEIGHT, HEADER_HEIGHT = 30, 26
local NEW_RAID_GAP = 6 * 3600 -- seconds without loot after which the same boss gets a new heading

local frame, statusText, viewButton
local listScroll, listContent, emptyText             -- loot list
local rawScroll, editBox, formatButton, selectButton -- raw data
local qualityButtons, rows, headers = {}, {}, {}
local showRaw = false
local reportText = ""

local COPY_KEY = IsMacClient and IsMacClient() and "Cmd+C" or "Ctrl+C"

StaticPopupDialogs.RAIDLOOTREPORT_RESET = {
  text = "Clear all recorded raid loot and notes? This can't be undone.",
  button1 = YES,
  button2 = NO,
  OnAccept = function() ns.Reset() end,
  timeout = 0,
  whileDead = true,
  hideOnEscape = true,
  preferredIndex = 3,
}

function ns.ConfirmReset() StaticPopup_Show("RAIDLOOTREPORT_RESET") end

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

-- An edit box that saves to the row's record as you type.
local function CreateNoteBox(row)
  local box = CreateFrame("EditBox", nil, row)
  box:SetPoint("LEFT", 540, 0)
  box:SetSize(204, 22)
  box:SetFontObject(GameFontHighlightSmall)
  box:SetTextInsets(6, 6, 0, 0)
  box:SetAutoFocus(false)
  box:SetMaxLetters(255)
  local background = box:CreateTexture(nil, "BACKGROUND")
  background:SetAllPoints()
  background:SetColorTexture(1, 1, 1, 0.05)
  local hint = CreateText(box, "GameFontDisableSmall", 6, 192)
  hint:SetText("Add note")

  local function UpdateHint() hint:SetShown(box:GetText() == "" and not box:HasFocus()) end
  box:SetScript("OnTextChanged", function(self, userInput)
    if userInput and row.record then
      local note = self:GetText():match("^%s*(.-)%s*$")
      row.record.note = note ~= "" and note or nil
    end
    UpdateHint()
  end)
  box:SetScript("OnEditFocusGained", function()
    GameTooltip:Hide()
    UpdateHint()
  end)
  box:SetScript("OnEditFocusLost", function(self)
    self:SetCursorPosition(0) -- show the start of a long note again
    UpdateHint()
  end)
  box:SetScript("OnEnterPressed", box.ClearFocus)
  box:SetScript("OnEscapePressed", box.ClearFocus)
  box:SetScript("OnEnter", function(self) -- long notes don't fit in the column
    if self:GetText() == "" or self:HasFocus() then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(self:GetText(), 1, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  box:SetScript("OnLeave", GameTooltip_Hide)
  return box
end

-- Points a row at another record. New loot refreshes the list, so a note being typed for the same
-- record is left alone.
local function SetRowRecord(row, record)
  if row.record ~= record then
    row.note:ClearFocus()
    row.record = record
  end
  if not row.note:HasFocus() then
    row.note:SetText(record and record.note or "")
    row.note:SetCursorPosition(0)
  end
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
  row.item = CreateText(row, "GameFontHighlight", 40, 270)
  row.slot = CreateText(row, "GameFontDisableSmall", 318, 90)
  row.player = CreateText(row, "GameFontHighlight", 414, 120)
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
  header.boss = CreateText(header, "GameFontNormal", 6, 400)
  header.raid = CreateText(header, "GameFontDisableSmall", 414, 390)
  header.raid:SetJustifyH("RIGHT")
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
    if not previous or r.raid ~= previous.raid or r.boss ~= previous.boss or r.time - previous.time > NEW_RAID_GAP then
      headerCount = headerCount + 1
      local header = Place(headers, headerCount, CreateHeader, HEADER_HEIGHT)
      header.boss:SetText(r.boss or "Before the first boss")
      header.raid:SetText(r.raid .. ", " .. date("%Y-%m-%d", r.time))
    end
    previous = r

    local row = Place(rows, i, CreateRow, ROW_HEIGHT)
    row.link = r.link
    SetRowRecord(row, r)
    row.icon:SetTexture(select(5, C_Item.GetItemInfoInstant(r.id)) or "Interface\\Icons\\INV_Misc_QuestionMark")
    local name = ns.ItemName(r.link) or ("Item " .. r.id)
    row.item:SetText(r.quantity > 1 and (name .. " x" .. r.quantity) or name)
    SetColor(row.item, r.quality and ITEM_QUALITY_COLORS[r.quality])
    row.slot:SetText(ns.ItemSlot(r.id))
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
-- Window
---------------------------------------------------------------------------

function ns.Refresh()
  if not (frame and frame:IsShown()) then return end
  local db = ns.db
  local loot, total = ns.VisibleLoot()

  listScroll:SetShown(not showRaw)
  emptyText:SetShown(not showRaw and #loot == 0)
  rawScroll:SetShown(showRaw)
  formatButton:SetShown(showRaw)
  selectButton:SetShown(showRaw)
  viewButton:SetText(showRaw and "Loot list" or "Raw data")

  local status = string.format("Showing %d of %d items.", #loot, total)
  if showRaw then
    local text = ns.BuildReport(loot)
    if text ~= reportText then
      reportText = text
      editBox:SetText(text)
    end
    formatButton:SetText(db.format == "csv" and "Format: CSV" or "Format: Tabs")
    status = status .. string.format(" Click Select all, then press %s.", COPY_KEY)
  else
    RefreshList(loot)
    emptyText:SetText(total == 0 and "No raid loot recorded yet." or "No recorded loot of this quality.")
  end

  for quality, button in pairs(qualityButtons) do button:SetChecked(quality == db.minQuality) end
  if db.hidden then
    status = status .. string.format("\n|cffff8800The game hid %d loot messages, so some items may be missing.|r", db.hidden)
  end
  statusText:SetText(status)
end

function ns.Show()
  if frame:IsShown() then ns.Refresh() else frame:Show() end
end

function ns.Toggle() frame:SetShown(not frame:IsShown()) end
RaidLootReport_Toggle = ns.Toggle -- for the addon compartment (## AddonCompartmentFunc)

local function CreateButton(text, width, onClick)
  local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  b:SetSize(width, 22)
  b:SetText(text)
  b:SetScript("OnClick", onClick)
  return b
end

local function SelectAll()
  editBox:SetFocus()
  editBox:HighlightText()
end

local function SetRaw(raw)
  showRaw = raw
  ns.Refresh()
  if raw then SelectAll() else editBox:ClearFocus() end
end

local function CreateScroll()
  local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 14, -60)
  scroll:SetPoint("BOTTOMRIGHT", -34, 48)
  return scroll
end

function ns.CreateUI()
  frame = CreateFrame("Frame", "RaidLootReportFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(FRAME_WIDTH, 420)
  frame:SetPoint("CENTER")
  frame:SetFrameStrata("HIGH")
  frame:SetMovable(true)
  frame:SetClampedToScreen(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:Hide()
  tinsert(UISpecialFrames, "RaidLootReportFrame") -- close with Escape

  local title = frame.TitleText or frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("TOP", 0, -5)
  title:SetText("Raid Loot Report")

  local label = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("TOPLEFT", 16, -36)
  label:SetText("Minimum quality:")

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
  viewButton = CreateButton("", 90, function() SetRaw(not showRaw) end)
  viewButton:SetPoint("TOPRIGHT", -14, -30)
  formatButton:SetPoint("RIGHT", viewButton, "LEFT", -6, 0)

  listScroll = CreateScroll()
  listContent = CreateFrame("Frame", nil, listScroll)
  listContent:SetSize(LIST_WIDTH, 1)
  listScroll:SetScrollChild(listContent)
  emptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  emptyText:SetPoint("CENTER", listScroll)

  rawScroll = CreateScroll()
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

  local reset = CreateButton("Reset", 80, ns.ConfirmReset)
  reset:SetPoint("BOTTOMRIGHT", -14, 14)
  selectButton = CreateButton("Select all", 90, SelectAll)
  selectButton:SetPoint("RIGHT", reset, "LEFT", -6, 0)

  frame:SetScript("OnShow", function() SetRaw(false) end) -- always open on the loot list
end
