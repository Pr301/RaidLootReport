local _, ns = ...

-- The addon's page in the game's options, under AddOns.

local CONTENT_WIDTH = 600
local RAID_COLUMNS, RAID_COLUMN_WIDTH, RAID_ROW_HEIGHT = 2, 290, 26
local RAIDS_TOP = 290 -- where the list of raids starts

local panel, content, category
local syncCheck, syncAllCheck, syncText, autoCheck, minimapCheck
local raidChecks = {}

StaticPopupDialogs.GUILDRAIDLOOTTRACKER_SYNC_ALL = {
  text = "Sync raids of any age? With a lot of data this can take a long time, and it may fail or stay incomplete if you or the sender log out or enter an instance.",
  button1 = YES,
  button2 = NO,
  OnAccept = function()
    ns.db.syncAll = true
    ns.RefreshOptions()
    ns.SyncNow()
  end,
  timeout = 0,
  whileDead = true,
  hideOnEscape = true,
  preferredIndex = 3,
}

local function CreateHeading(text, y)
  local heading = content:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  heading:SetPoint("TOPLEFT", 10, y)
  heading:SetText(text)
end

local function CreateCheck(text, width, x, y, onClick)
  local check = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
  check:SetSize(24, 24)
  check:SetPoint("TOPLEFT", x, y)
  check:SetHitRectInsets(0, -width, 0, 0) -- make the label clickable
  check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  check.label:SetPoint("LEFT", check, "RIGHT", 4, 0)
  check.label:SetText(text)
  check:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
  return check
end

local function CreateRaidCheck(index)
  local column, row = (index - 1) % RAID_COLUMNS, math.floor((index - 1) / RAID_COLUMNS)
  local check
  check = CreateCheck("", 240, 8 + column * RAID_COLUMN_WIDTH, -RAIDS_TOP - row * RAID_ROW_HEIGHT, function(checked)
    ns.db.untracked[check.key] = not checked or nil
  end)
  return check
end

function ns.RefreshOptions()
  if not (panel and panel:IsVisible()) then return end
  local db = ns.db
  syncCheck:SetChecked(db.sync)
  syncAllCheck:SetChecked(db.syncAll)
  autoCheck:SetChecked(db.openAfterRaid)
  minimapCheck:SetChecked(not db.hideMinimapButton)
  syncText:SetText(db.lastSync and string.format("Last synced with %s, %s", db.lastSync.name, date("%Y-%m-%d %H:%M", db.lastSync.time))
    or "Not synced with anyone yet")

  local raids = ns.TrackableRaids()
  for i, raid in ipairs(raids) do
    raidChecks[i] = raidChecks[i] or CreateRaidCheck(i)
    raidChecks[i].key = raid.key
    raidChecks[i].label:SetText(raid.name)
    raidChecks[i]:SetChecked(not db.untracked[raid.key])
  end
  content:SetHeight(RAIDS_TOP + math.ceil(#raids / RAID_COLUMNS) * RAID_ROW_HEIGHT + 10)
end

function ns.OpenOptions()
  if InCombatLockdown() then
    ns.Print("the options can't be opened in combat.")
    return
  end
  ns.Hide() -- the report would cover the options
  Settings.OpenToCategory(category:GetID())
end

function ns.CreateOptions()
  panel = CreateFrame("Frame")
  panel:Hide()
  local scroll = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 0, -4)
  scroll:SetPoint("BOTTOMRIGHT", -28, 4)
  content = CreateFrame("Frame", nil, scroll)
  content:SetSize(CONTENT_WIDTH, 1)
  scroll:SetScrollChild(content)

  CreateHeading("Guild sync", -10)
  syncCheck = CreateCheck("Share guild raids with guild members who have this addon", 420, 8, -34, function(checked)
    ns.db.sync = checked
    if checked then ns.ScheduleSync(5) end
  end)
  syncAllCheck = CreateCheck("Also sync raids older than 30 days (may be slow or fail with a lot of data)", 520, 8, -60, function(checked)
    if checked then StaticPopup_Show("GUILDRAIDLOOTTRACKER_SYNC_ALL") else ns.db.syncAll = false end
    ns.RefreshOptions() -- stays unticked until the warning is accepted
  end)
  local syncNow = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
  syncNow:SetSize(90, 22)
  syncNow:SetPoint("TOPLEFT", 10, -92)
  syncNow:SetText("Sync now")
  syncNow:SetScript("OnClick", ns.SyncNow)
  syncText = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  syncText:SetPoint("LEFT", syncNow, "RIGHT", 10, 0)

  CreateHeading("Report", -134)
  autoCheck = CreateCheck("Open the report when you leave a raid", 300, 8, -158, function(checked) ns.db.openAfterRaid = checked end)
  minimapCheck = CreateCheck("Show the minimap icon", 200, 8, -184, function(checked)
    ns.db.hideMinimapButton = not checked
    ns.UpdateMinimapButton()
  end)

  CreateHeading("Raids to track", -228)
  local hint = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  hint:SetPoint("TOPLEFT", 10, -252)
  hint:SetWidth(CONTENT_WIDTH - 20)
  hint:SetJustifyH("LEFT")
  hint:SetText("Unticked raids aren't recorded or received. Raids you already have are kept. Other raids are added here on your first visit.")

  panel:SetScript("OnShow", ns.RefreshOptions)
  category = Settings.RegisterCanvasLayoutCategory(panel, "Guild Raid Loot Tracker")
  Settings.RegisterAddOnCategory(category)
end
