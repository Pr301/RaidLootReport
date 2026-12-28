local _, ns = ...

-- The minimap button: click to open or close the report, drag to move it around the minimap.

local ICON = "Interface\\Icons\\INV_Box_02" -- also in the .toc, for the addon list
local DEFAULT_ANGLE = 200 -- degrees, counterclockwise from the right
local EDGE_DISTANCE = 5

local button

local function UpdatePosition()
  local angle = math.rad(ns.db.minimapAngle or DEFAULT_ANGLE)
  local x, y = math.cos(angle), math.sin(angle)
  if GetMinimapShape and GetMinimapShape() ~= "ROUND" then -- square: push the point out to the edge
    local scale = 1 / math.max(math.abs(x), math.abs(y))
    x, y = x * scale, y * scale
  end
  button:ClearAllPoints()
  button:SetPoint("CENTER", Minimap, "CENTER",
    x * (Minimap:GetWidth() / 2 + EDGE_DISTANCE), y * (Minimap:GetHeight() / 2 + EDGE_DISTANCE))
end

local function FollowCursor()
  local centerX, centerY = Minimap:GetCenter()
  local x, y = GetCursorPosition()
  local scale = Minimap:GetEffectiveScale()
  ns.db.minimapAngle = math.deg(math.atan2(y / scale - centerY, x / scale - centerX)) % 360
  UpdatePosition()
end

function ns.UpdateMinimapButton()
  button:SetShown(not ns.db.hideMinimapButton)
end

function ns.CreateMinimapButton()
  button = CreateFrame("Button", "GuildRaidLootTrackerMinimapButton", Minimap)
  button:SetSize(31, 31)
  button:SetFrameStrata("MEDIUM")
  button:SetFrameLevel(8)
  button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  button:RegisterForDrag("LeftButton")
  button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

  local background = button:CreateTexture(nil, "BACKGROUND")
  background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  background:SetSize(20, 20)
  background:SetPoint("TOPLEFT", 7, -5)
  local icon = button:CreateTexture(nil, "ARTWORK")
  icon:SetTexture(ICON)
  icon:SetTexCoord(0.05, 0.95, 0.05, 0.95) -- trim the icon's own border
  icon:SetSize(17, 17)
  icon:SetPoint("TOPLEFT", 7, -6)
  local border = button:CreateTexture(nil, "OVERLAY")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")

  button:SetScript("OnClick", function(_, mouseButton)
    if mouseButton == "RightButton" then ns.ShowOptions() else ns.Toggle() end
  end)
  button:SetScript("OnDragStart", function(self)
    GameTooltip:Hide()
    self:SetScript("OnUpdate", FollowCursor)
  end)
  button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  button:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("Guild Raid Loot Tracker")
    GameTooltip:AddLine("Click to open or close the report", 1, 1, 1)
    GameTooltip:AddLine("Right-click for options", 1, 1, 1)
    GameTooltip:AddLine("Drag to move this icon", 1, 1, 1)
    GameTooltip:Show()
  end)
  button:SetScript("OnLeave", GameTooltip_Hide)

  UpdatePosition()
  C_Timer.After(1, UpdatePosition) -- addons that change the minimap's shape may load after this one
  ns.UpdateMinimapButton()
end
