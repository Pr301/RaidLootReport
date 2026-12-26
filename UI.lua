local _, ns = ...

local frame, editBox, statusText, formatButton
local qualityButtons = {}
local reportText = ""

local COPY_KEY = IsMacClient and IsMacClient() and "Cmd+C" or "Ctrl+C"

StaticPopupDialogs.RAIDLOOTREPORT_RESET = {
  text = "Clear all recorded raid loot? This can't be undone.",
  button1 = YES,
  button2 = NO,
  OnAccept = function() ns.Reset() end,
  timeout = 0,
  whileDead = true,
  hideOnEscape = true,
  preferredIndex = 3,
}

function ns.ConfirmReset() StaticPopup_Show("RAIDLOOTREPORT_RESET") end

function ns.Refresh()
  if not (frame and frame:IsShown()) then return end
  local db = ns.db
  local text, shown, total = ns.BuildReport()
  if text ~= reportText then
    reportText = text
    editBox:SetText(text)
  end
  for quality, button in pairs(qualityButtons) do button:SetChecked(quality == db.minQuality) end
  formatButton:SetText(db.format == "csv" and "Format: CSV" or "Format: Tabs")
  local status = string.format("Showing %d of %d items. Click Select all, then press %s.", shown, total, COPY_KEY)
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

function ns.CreateUI()
  frame = CreateFrame("Frame", "RaidLootReportFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(720, 420)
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
  formatButton:SetPoint("TOPRIGHT", -14, -30)

  local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 14, -60)
  scroll:SetPoint("BOTTOMRIGHT", -34, 48)

  editBox = CreateFrame("EditBox", nil, scroll)
  editBox:SetMultiLine(true)
  editBox:SetMaxLetters(0)
  editBox:SetAutoFocus(false)
  editBox:SetFontObject(ChatFontNormal)
  editBox:SetWidth(660)
  editBox:SetScript("OnEscapePressed", editBox.ClearFocus)
  editBox:SetScript("OnTextChanged", function(self, userInput)
    if userInput then -- read-only: undo typing, keep it ready to copy
      self:SetText(reportText)
      self:HighlightText()
    end
  end)
  scroll:SetScrollChild(editBox)

  statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  statusText:SetPoint("BOTTOMLEFT", 16, 14)
  statusText:SetJustifyH("LEFT")

  local reset = CreateButton("Reset", 80, ns.ConfirmReset)
  reset:SetPoint("BOTTOMRIGHT", -14, 14)
  local select = CreateButton("Select all", 90, SelectAll)
  select:SetPoint("RIGHT", reset, "LEFT", -6, 0)

  frame:SetScript("OnShow", function()
    ns.Refresh()
    SelectAll()
  end)
end
