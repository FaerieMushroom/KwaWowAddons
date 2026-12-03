local addonName, KwaLite = ...

local Util = KwaLite.Util

_G.KwaLite = KwaLite

local FRAME_WIDTH = 308
local FRAME_HEIGHT = 600
local TITLE_HEIGHT = 24
local TITLE_BUTTON_SIZE = 20
local OPTION_HEIGHT = 20
local PLUGIN_BUTTON_SIZE = 20
local PLUGIN_ICON_SIZE = 16
local PLUGIN_BUTTON_GAP = 2
local CONTENT_LEFT = 18
local CONTENT_RIGHT = 28
local MINIMIZED_HEIGHT = 24
local MINIMIZED_ICON_SIZE = 16
local MINIMIZED_ICON_GAP = 3
local MINIMIZED_WIDGET_GAP = 6
local MINIMIZED_LEFT_PADDING = 4
local MINIMIZED_RIGHT_PADDING = 6
local MINIMIZED_MIN_WIDTH = 30

local frame
local titleBar
local titleText
local minimizeButton
local expandButton
local pluginBar
local optionRow
local optionCheckboxPool = {}
local pageHost
local contextMenu
local contextOverlay
local contextMenuButtons = {}
local ReanchorFrame

local addons = {}
local addonsByID = {}
local pluginButtons = {}
local activeID
local minimized = false
local initialized = false
local addonOrder = 0
local loadedAddons = {}
local loginFired = false

local function EnsureDB()
    if type(KwaLiteDB) ~= "table" then
        KwaLiteDB = {}
    end
    if type(KwaLiteDB.addons) ~= "table" then
        KwaLiteDB.addons = {}
    end
    if type(KwaLiteDB.minimizeOnEscape) ~= "boolean" then
        KwaLiteDB.minimizeOnEscape = true
    end
    if type(KwaLiteDB.sidebarOnLeft) ~= "boolean" then
        KwaLiteDB.sidebarOnLeft = false
    end
    return KwaLiteDB
end

local function IsSidebarOnLeft()
    return EnsureDB().sidebarOnLeft == true
end

-- Content margins swap with the plugin bar so the page stays clear of it.
local function GetContentMargins()
    if IsSidebarOnLeft() then
        return CONTENT_RIGHT, CONTENT_LEFT
    end
    return CONTENT_LEFT, CONTENT_RIGHT
end

local function GetAddonDB(id)
    local db = EnsureDB()
    local entry = db.addons[id]
    if type(entry) ~= "table" then
        entry = {}
        db.addons[id] = entry
    end
    return entry
end

-- Shared per-plugin data table stored inside KwaLiteDB so lightweight plugins
-- do not need their own SavedVariables or ADDON_LOADED boilerplate.
function KwaLite:GetAddonData(id, defaults)
    if type(id) ~= "string" or id == "" then
        error("KwaLite:GetAddonData requires an addon id")
    end
    local entry = GetAddonDB(id)
    if type(entry.data) ~= "table" then
        entry.data = {}
    end
    if type(defaults) == "table" then
        for key, value in pairs(defaults) do
            if entry.data[key] == nil then
                entry.data[key] = value
            end
        end
    end
    return entry.data
end

-- A plugin can register several compact widgets. Legacy single-widget plugins
-- are normalized into one view whose state lives in `showMinimized`.
local function IsViewChecked(addon, view)
    local db = GetAddonDB(addon.id)
    if view.legacy then
        return db.showMinimized and true or false
    end
    return type(db.minimizedViews) == "table" and db.minimizedViews[view.id] and true or false
end

local function SetViewChecked(addon, view, state)
    local db = GetAddonDB(addon.id)
    if view.legacy then
        db.showMinimized = state and true or false
    else
        if type(db.minimizedViews) ~= "table" then db.minimizedViews = {} end
        db.minimizedViews[view.id] = state and true or false
    end
end

local function IsAddonEnabled(addon)
    return GetAddonDB(addon.id).enabled ~= false
end

local function IsAddonShown(addon)
    return GetAddonDB(addon.id).showInSidebar ~= false
end

local function GetVisibleAddons()
    local list = {}
    for _, addon in ipairs(addons) do
        if IsAddonEnabled(addon) and IsAddonShown(addon) then
            list[#list + 1] = addon
        end
    end
    return list
end

local function HideContextMenu()
    if contextMenu then contextMenu:Hide() end
    if contextOverlay then contextOverlay:Hide() end
end

local function CloseWindow()
    KwaLite:Hide()
end

local escapeSink

-- A hidden 1x1 `UISpecialFrames` entry makes Blizzard's `CloseAllWindows()`
-- return true on Escape, so it does not fall through to `ShowUIPanel(GameMenuFrame)`.
-- Key propagation stays enabled; this does not block other frames/addons from
-- receiving or handling Escape. Blizzard's `CloseSpecialWindows` hides the sink,
-- so it is shown again on the next frame. Bag/profession/other windows still close.
local function EnsureEscapeSink()
    if not escapeSink then
        escapeSink = CreateFrame("Frame", "KwaLiteEscapeSink", UIParent)
        escapeSink:SetSize(1, 1)
        escapeSink:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -2, 2)
        escapeSink:SetAlpha(0)
        escapeSink:EnableMouse(false)
        escapeSink:EnableKeyboard(false)
    end

    if type(_G.UISpecialFrames) == "table" then
        local found = false
        for _, name in ipairs(_G.UISpecialFrames) do
            if name == "KwaLiteEscapeSink" then
                found = true
                break
            end
        end
        if not found then
            _G.UISpecialFrames[#_G.UISpecialFrames + 1] = "KwaLiteEscapeSink"
        end
    end

    escapeSink:Show()
    return escapeSink
end

local function RearmEscapeSink()
    if not (C_Timer and C_Timer.After) then
        return
    end
    C_Timer.After(0, function()
        if escapeSink then escapeSink:Show() end
    end)
end

local function EnsureContextMenuButton(index)
    local button = contextMenuButtons[index]
    if button then return button end

    button = CreateFrame("Button", nil, contextMenu)
    button:SetHeight(20)

    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(1, 1, 1, 0.08)
    background:Hide()
    button.background = background

    local text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("LEFT", button, "LEFT", 8, 0)
    text:SetPoint("RIGHT", button, "RIGHT", -8, 0)
    text:SetJustifyH("LEFT")
    text:SetWordWrap(false)
    button.text = text

    button:SetScript("OnEnter", function(self)
        if not self.disabled then self.background:Show() end
    end)
    button:SetScript("OnLeave", function(self)
        self.background:Hide()
    end)
    button:SetScript("OnClick", function(self)
        if self.disabled then return end
        local entry = self.entry
        HideContextMenu()
        if entry and type(entry.onClick) == "function" then
            pcall(entry.onClick, entry)
        end
    end)

    contextMenuButtons[index] = button
    return button
end

local function CreateContextMenu()
    if contextMenu then return contextMenu end

    contextOverlay = CreateFrame("Frame", nil, UIParent)
    contextOverlay:SetAllPoints(UIParent)
    contextOverlay:SetFrameStrata("DIALOG")
    contextOverlay:EnableMouse(true)
    contextOverlay:Hide()
    contextOverlay:SetScript("OnMouseDown", function()
        HideContextMenu()
    end)

    contextMenu = CreateFrame("Frame", "KwaLiteContextMenu", UIParent, "BackdropTemplate")
    contextMenu:SetFrameStrata("TOOLTIP")
    contextMenu:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile = true,
        tileSize = 16,
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    contextMenu:SetBackdropColor(0.055, 0.055, 0.07, 0.98)
    contextMenu:SetBackdropBorderColor(0.24, 0.24, 0.3, 1)
    contextMenu:SetSize(170, 28)
    contextMenu:EnableMouse(true)
    contextMenu:SetScript("OnHide", function()
        if contextOverlay then contextOverlay:Hide() end
    end)
    contextMenu:Hide()

    return contextMenu
end

local function NormalizeContextEntries(entries)
    local list = {}
    if type(entries) ~= "table" then return list end
    for _, entry in ipairs(entries) do
        if type(entry) == "string" then
            list[#list + 1] = { text = entry }
        elseif type(entry) == "table" and type(entry.text) == "string" and entry.text ~= "" then
            list[#list + 1] = entry
        end
    end
    return list
end

-- Shows a small click menu at the cursor. Entries are `{ text, onClick, disabled }`
-- tables. Called with no entries it shows the default window menu.
local function ShowContextMenu(entries)
    local items
    if entries == nil then
        items = { { text = "Close Kwa", onClick = CloseWindow } }
    else
        items = NormalizeContextEntries(entries)
    end
    if #items == 0 then return end

    local menu = CreateContextMenu()
    for index, entry in ipairs(items) do
        local button = EnsureContextMenuButton(index)
        button.entry = entry
        button.disabled = entry.disabled == true or entry.enabled == false
        button.background:Hide()
        button.text:SetText(entry.text)
        if button.disabled then
            button.text:SetTextColor(0.5, 0.5, 0.5)
        else
            button.text:SetTextColor(1, 1, 1)
        end
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", menu, "TOPLEFT", 4, -(4 + (index - 1) * 22))
        button:SetPoint("TOPRIGHT", menu, "TOPRIGHT", -4, -(4 + (index - 1) * 22))
        button:Show()
    end
    for index = #items + 1, #contextMenuButtons do
        contextMenuButtons[index]:Hide()
    end

    menu:SetHeight(#items * 22 + 6)

    local scale = UIParent:GetEffectiveScale() or 1
    local x, y = GetCursorPosition()
    x = (x or 0) / scale
    y = (y or 0) / scale

    local menuWidth = menu:GetWidth() or 170
    local uiWidth = UIParent:GetWidth() or 1920
    if x + menuWidth + 5 > uiWidth then x = uiWidth - menuWidth - 5 end
    if x < 5 then x = 5 end
    if y < menu:GetHeight() + 5 then y = menu:GetHeight() + 5 end

    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
    contextOverlay:Show()
    menu:Show()
end

-- Minimized view menus can be declared as a table of entries or a function
-- returning them. Right-clicking the view widget opens the menu.
local function ShowViewContextMenu(addon, view)
    local menu = view.contextMenu
    if type(menu) == "function" then
        local ok, result = pcall(menu, addon, view)
        if not ok then return end
        menu = result
    end
    if type(menu) == "table" and next(menu) ~= nil then
        ShowContextMenu(menu)
    end
end

local function RefreshMinimizedWidgets()
    for _, addon in ipairs(addons) do
        if IsAddonEnabled(addon) then
            for _, view in ipairs(addon.minimizedViews or {}) do
                if view.widget and IsViewChecked(addon, view) then
                    if view.legacy then
                        if addon.refreshMinimized then
                            pcall(addon.refreshMinimized, view.widget, addon)
                        end
                    elseif view.refresh then
                        pcall(view.refresh, view.widget, addon, view)
                    end
                end
            end
        end
    end
end

local function GetViewIcon(addon, view)
    local icon = view.iconTexture
    if not icon and titleBar then
        icon = titleBar:CreateTexture(nil, "ARTWORK")
        icon:SetSize(MINIMIZED_ICON_SIZE, MINIMIZED_ICON_SIZE)
        view.iconTexture = icon
    end
    if icon then
        icon:SetTexture(view.icon or addon.icon or Util.DEFAULT_ICON)
    end
    return icon
end

-- Title text and the minimize/expand buttons follow the selected sidebar side.
local function LayoutChrome()
    if not titleBar then return end

    local leftSide = IsSidebarOnLeft()

    if titleText then
        titleText:ClearAllPoints()
        titleText:SetPoint("LEFT", titleBar, "LEFT",
            leftSide and CONTENT_RIGHT or CONTENT_LEFT, 0)
    end

    if minimizeButton then
        minimizeButton:ClearAllPoints()
        if leftSide then
            minimizeButton:SetPoint("TOPLEFT", titleBar, "TOPLEFT", 4, -2)
        else
            minimizeButton:SetPoint("TOPRIGHT", titleBar, "TOPRIGHT", -4, -2)
        end
    end

    if expandButton then
        expandButton:ClearAllPoints()
        if leftSide then
            expandButton:SetPoint("TOPLEFT", titleBar, "TOPLEFT", 4, -2)
        else
            expandButton:SetPoint("TOPRIGHT", titleBar, "TOPRIGHT", -4, -2)
        end
    end
end

local function LayoutMinimized()
    if not frame then return end

    LayoutChrome()

    local leftSide = IsSidebarOnLeft()
    local x = MINIMIZED_LEFT_PADDING
    if leftSide then
        -- Leave room for the expand button, which now sits on the left.
        x = x + TITLE_BUTTON_SIZE + MINIMIZED_ICON_GAP
    end
    for _, addon in ipairs(addons) do
        for _, view in ipairs(addon.minimizedViews or {}) do
            local widget = view.widget
            local icon = view.iconTexture
            if widget and IsAddonEnabled(addon) and IsViewChecked(addon, view) then
                icon = GetViewIcon(addon, view)
                icon:ClearAllPoints()
                icon:SetPoint("LEFT", titleBar, "LEFT", x, 0)
                icon:Show()
                x = x + MINIMIZED_ICON_SIZE + MINIMIZED_ICON_GAP

                widget:ClearAllPoints()
                widget:SetPoint("LEFT", titleBar, "LEFT", x, 0)
                widget:SetHeight(MINIMIZED_HEIGHT - 4)
                widget:Show()
                local width = widget:GetWidth() or 0
                if width <= 0 then width = 72 end
                x = x + width + MINIMIZED_WIDGET_GAP
            else
                if widget then widget:Hide() end
                if icon then icon:Hide() end
            end
        end
    end

    local width
    if leftSide then
        width = math.ceil(x + MINIMIZED_RIGHT_PADDING)
    else
        -- Reserve the right edge for the expand button.
        width = math.ceil(x + TITLE_BUTTON_SIZE + MINIMIZED_RIGHT_PADDING)
    end
    if width < MINIMIZED_MIN_WIDTH then width = MINIMIZED_MIN_WIDTH end
    local maxWidth = (UIParent and UIParent:GetWidth() or 1920) - 20
    if width > maxWidth then width = maxWidth end

    -- The window itself keeps its full expanded size so its anchor and the
    -- minimize/expand button never move. Only the title bar is resized to the
    -- compact bar.
    if titleBar then
        titleBar:ClearAllPoints()
        if leftSide then
            titleBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
        else
            titleBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1)
        end
        titleBar:SetWidth(width)
    end
end

local function GetOptionCheckbox(index)
    local checkbox = optionCheckboxPool[index]
    if not checkbox then
        checkbox = CreateFrame("CheckButton", nil, optionRow, "UICheckButtonTemplate")
        checkbox:SetPoint("TOPLEFT", optionRow, "TOPLEFT", 0, -((index - 1) * OPTION_HEIGHT))
        checkbox:SetSize(20, 20)
        checkbox:SetScript("OnClick", function(self)
            local addon = addonsByID[activeID]
            local view = self.view
            if not addon or not view then return end

            local state = self:GetChecked() and true or false
            SetViewChecked(addon, view, state)
            RefreshMinimizedWidgets()
            if minimized then LayoutMinimized() end
            if type(view.onToggle) == "function" then
                pcall(view.onToggle, state, addon, view)
            end
        end)
        checkbox:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine("Minimized bar", 1, 0.82, 0)
            local label = self.view and self.view.label or "this view"
            GameTooltip:AddLine("Checked: show " .. label .. " while Kwa Lite is minimized.", 1, 1, 1, true)
            GameTooltip:AddLine("Unchecked: hide it from the minimized bar.", 1, 1, 1, true)
            GameTooltip:Show()
        end)
        checkbox:SetScript("OnLeave", function()
            GameTooltip:Hide()
        end)

        local label = optionRow:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("LEFT", checkbox, "RIGHT", 1, 0)
        label:SetJustifyH("LEFT")
        checkbox.label = label

        optionCheckboxPool[index] = checkbox
    end
    return checkbox
end

local function UpdateOptionRow()
    if not optionRow then return end

    local addon = addonsByID[activeID]
    if not addon then
        optionRow:Hide()
        if titleText then titleText:SetText("|cffffd100Kwa Lite|r") end
        for _, checkbox in ipairs(optionCheckboxPool) do
            checkbox.view = nil
            checkbox:Hide()
            checkbox.label:Hide()
        end
        return
    end

    if titleText then
        titleText:SetText("|cffffd100" .. addon.name .. "|r")
    end

    if addon.renderMinimizedOptions == false then
        optionRow:Hide()
        for _, checkbox in ipairs(optionCheckboxPool) do
            checkbox.view = nil
            checkbox:Hide()
            checkbox.label:Hide()
        end
        return
    end

    local shown = 0
    for _, view in ipairs(addon.minimizedViews or {}) do
        if view.widget then
            shown = shown + 1
            local checkbox = GetOptionCheckbox(shown)
            checkbox.view = view
            checkbox:SetChecked(IsViewChecked(addon, view))
            checkbox.label:SetText("Minimized window: " .. (view.label or addon.name))
            checkbox:Show()
            checkbox.label:Show()
        end
    end

    for index = shown + 1, #optionCheckboxPool do
        local checkbox = optionCheckboxPool[index]
        checkbox.view = nil
        checkbox:Hide()
        checkbox.label:Hide()
    end

    if shown == 0 then
        optionRow:Hide()
    else
        optionRow:SetHeight(shown * OPTION_HEIGHT)
        optionRow:Show()
    end
end

local function UpdatePluginButtons()
    local visible = GetVisibleAddons()
    for index, addon in ipairs(visible) do
        local button = pluginButtons[index]
        if not button then
            button = CreateFrame("Button", nil, pluginBar)
            button:SetSize(PLUGIN_BUTTON_SIZE, PLUGIN_BUTTON_SIZE)

            local background = button:CreateTexture(nil, "BACKGROUND")
            background:SetAllPoints()
            background:SetColorTexture(1, 1, 1, 0.14)
            button.background = background

            local icon = button:CreateTexture(nil, "ARTWORK")
            icon:SetSize(PLUGIN_ICON_SIZE, PLUGIN_ICON_SIZE)
            icon:SetPoint("CENTER", button, "CENTER", 0, 0)
            button.icon = icon

            button:SetScript("OnClick", function(self)
                if self.addonID then
                    KwaLite:SelectAddon(self.addonID)
                end
            end)
            button:SetScript("OnEnter", function(self)
                self.background:Show()
                GameTooltip:SetOwner(self, IsSidebarOnLeft() and "ANCHOR_RIGHT" or "ANCHOR_LEFT")
                GameTooltip:AddLine(self.addonName or "Addon", 1, 0.82, 0)
                GameTooltip:Show()
            end)
            button:SetScript("OnLeave", function(self)
                if self.addonID == activeID then
                    self.background:Show()
                else
                    self.background:Hide()
                end
                GameTooltip:Hide()
            end)

            pluginButtons[index] = button
        end

        button.addonID = addon.id
        button.addonName = addon.name
        button.icon:SetTexture(addon.icon or Util.DEFAULT_ICON)
        button:Show()
        button.background:SetShown(addon.id == activeID)
    end

    for index = #visible + 1, #pluginButtons do
        pluginButtons[index]:Hide()
    end

    for index = 1, #visible do
        local button = pluginButtons[index]
        button:ClearAllPoints()
        button:SetPoint("TOP", pluginBar, "TOP", 0, -((index - 1) * (PLUGIN_BUTTON_SIZE + PLUGIN_BUTTON_GAP)))
    end
end

local function LayoutExpanded()
    if not frame then return end

    if titleBar then
        titleBar:ClearAllPoints()
        titleBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
        titleBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1)
    end

    LayoutChrome()

    local contentLeft, contentRight = GetContentMargins()
    local y = TITLE_HEIGHT
    local visibleCount = #GetVisibleAddons()
    if visibleCount > 0 then
        pluginBar:ClearAllPoints()
        if IsSidebarOnLeft() then
            pluginBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 4, -(TITLE_HEIGHT + 4))
        else
            pluginBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -(TITLE_HEIGHT + 4))
        end
        pluginBar:SetWidth(PLUGIN_BUTTON_SIZE)
        pluginBar:SetHeight((visibleCount * (PLUGIN_BUTTON_SIZE + PLUGIN_BUTTON_GAP)) - PLUGIN_BUTTON_GAP)
        pluginBar:Show()
    else
        pluginBar:Hide()
    end

    local active = addonsByID[activeID]
    local viewCount = 0
    if active and active.renderMinimizedOptions ~= false then
        for _, view in ipairs(active.minimizedViews or {}) do
            if view.widget then viewCount = viewCount + 1 end
        end
    end

    optionRow:ClearAllPoints()
    if viewCount > 0 then
        local optionsHeight = viewCount * OPTION_HEIGHT
        optionRow:SetPoint("TOPLEFT", frame, "TOPLEFT", contentLeft, -y)
        optionRow:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -contentRight, -y)
        optionRow:SetHeight(optionsHeight)
        optionRow:Show()
        y = y + optionsHeight
    else
        optionRow:Hide()
    end

    pageHost:ClearAllPoints()
    pageHost:SetPoint("TOPLEFT", frame, "TOPLEFT", contentLeft, -y)
    pageHost:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -contentRight, 4)
    pageHost:Show()
end

local function SetFrameChromeShown(shown)
    if not frame then return end
    if shown then
        frame:SetBackdropColor(0.055, 0.055, 0.07, 0.95)
        frame:SetBackdropBorderColor(0.24, 0.24, 0.3, 1)
        frame:EnableMouse(true)
    else
        -- Keep the window's footprint but make it invisible and click-through,
        -- so minimizing never resizes or shifts the frame.
        frame:SetBackdropColor(0, 0, 0, 0)
        frame:SetBackdropBorderColor(0, 0, 0, 0)
        frame:EnableMouse(false)
    end
end

local function ApplyMinimizedState()
    if not frame then return end

    if minimized then
        frame:SetSize(FRAME_WIDTH, FRAME_HEIGHT)
        SetFrameChromeShown(false)
        if titleBar then titleBar:SetHeight(MINIMIZED_HEIGHT - 2) end
        if titleText then titleText:Hide() end
        if minimizeButton then minimizeButton:Hide() end
        if expandButton then expandButton:Show() end
        if pluginBar then pluginBar:Hide() end
        if optionRow then optionRow:Hide() end
        if pageHost then pageHost:Hide() end

        RefreshMinimizedWidgets()
        LayoutMinimized()
    else
        frame:SetSize(FRAME_WIDTH, FRAME_HEIGHT)
        SetFrameChromeShown(true)
        if titleBar then titleBar:SetHeight(TITLE_HEIGHT) end
        if titleText then titleText:Show() end
        if minimizeButton then minimizeButton:Show() end
        if expandButton then expandButton:Hide() end
        for _, addon in ipairs(addons) do
            for _, view in ipairs(addon.minimizedViews or {}) do
                if view.widget then view.widget:Hide() end
                if view.iconTexture then view.iconTexture:Hide() end
            end
        end
        LayoutExpanded()
        UpdateOptionRow()
        UpdatePluginButtons()
        KwaLite:RefreshCurrent()
    end
end

-- Re-run all side-dependent layout after changing the sidebar side or addons.
local function ApplyLayout()
    if not frame then return end
    ReanchorFrame()
    LayoutChrome()
    if minimized then
        LayoutMinimized()
    else
        LayoutExpanded()
        UpdateOptionRow()
        UpdatePluginButtons()
    end
end

local function SavePosition()
    if not frame then return end
    local point, _, relativePoint, x, y = frame:GetPoint(1)
    if point then
        local db = EnsureDB()
        db.position = {
            point = point,
            relativePoint = relativePoint,
            x = x,
            y = y,
        }
    end
end

-- Anchor the window by its top edge on the same side as the sidebar. A
-- top-anchored frame keeps its top edge (and the minimize/expand button) in
-- place when the height changes, so minimizing cannot make the bar jump down.
-- Horizontal anchoring follows the sidebar so expanding grows away from it.
ReanchorFrame = function()
    if not frame then return end

    local point = frame:GetPoint(1)
    if not point then return end

    local wantLeft = IsSidebarOnLeft()
    local wantPoint = wantLeft and "TOPLEFT" or "TOPRIGHT"
    if point == wantPoint then return end

    local left, right, top = frame:GetLeft(), frame:GetRight(), frame:GetTop()
    local uiLeft, uiRight, uiTop = UIParent:GetLeft(), UIParent:GetRight(), UIParent:GetTop()
    if not (left and right and top and uiLeft and uiRight and uiTop) then
        return
    end

    frame:ClearAllPoints()
    if wantLeft then
        frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", left - uiLeft, -(uiTop - top))
    else
        frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", right - uiRight, -(uiTop - top))
    end
    SavePosition()
end

local function CreateUI()
    if initialized and frame then return frame end
    initialized = true
    EnsureEscapeSink()

    frame = CreateFrame("Frame", "KwaLiteFrame", UIParent, "BackdropTemplate")
    frame:SetSize(FRAME_WIDTH, FRAME_HEIGHT)
    frame:SetFrameStrata("MEDIUM")
    frame:SetToplevel(true)
    -- Do not clamp to the screen: expanding near an edge should not shove the
    -- window back inward. It may sit partially offscreen, like other windows.
    frame:SetClampedToScreen(false)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:EnableKeyboard(true)
    frame:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile = true,
        tileSize = 16,
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    frame:SetBackdropColor(0.055, 0.055, 0.07, 0.95)
    frame:SetBackdropBorderColor(0.24, 0.24, 0.3, 1)

    local db = EnsureDB()
    local position = db.position
    if (not position or not position.point) and type(KwaTrackerDB) == "table" then
        position = KwaTrackerDB.position
    end
    if position and position.point then
        frame:SetPoint(position.point, UIParent, position.relativePoint or position.point, position.x or 0, position.y or 0)
    elseif IsSidebarOnLeft() then
        frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 80, -100)
    else
        frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -80, -100)
    end
    -- Convert an old saved anchor to the top-anchored layout.
    ReanchorFrame()

    titleBar = CreateFrame("Frame", nil, frame)
    titleBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
    titleBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1)
    titleBar:SetHeight(TITLE_HEIGHT)
    titleBar:EnableMouse(true)
    titleBar:RegisterForDrag("LeftButton")
    titleBar:SetScript("OnDragStart", function() frame:StartMoving() end)
    titleBar:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
        SavePosition()
    end)
    titleBar:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" then
            ShowContextMenu()
        end
    end)

    local titleBackground = titleBar:CreateTexture(nil, "BACKGROUND")
    titleBackground:SetAllPoints()
    titleBackground:SetColorTexture(0.10, 0.10, 0.13, 0.95)

    titleText = titleBar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleText:SetPoint("LEFT", titleBar, "LEFT", CONTENT_LEFT, 0)
    titleText:SetText("|cffffd100Kwa Lite|r")

    minimizeButton = CreateFrame("Button", nil, titleBar, "UIPanelButtonTemplate")
    minimizeButton:SetSize(20, 20)
    minimizeButton:SetPoint("TOPRIGHT", titleBar, "TOPRIGHT", -4, -2)
    minimizeButton:SetFrameLevel(titleBar:GetFrameLevel() + 5)
    minimizeButton:SetText("-")
    minimizeButton:SetScript("OnClick", function()
        KwaLite:SetMinimized(true)
    end)

    expandButton = CreateFrame("Button", nil, titleBar, "UIPanelButtonTemplate")
    expandButton:SetSize(20, 20)
    expandButton:SetPoint("TOPRIGHT", titleBar, "TOPRIGHT", -4, -2)
    expandButton:SetFrameLevel(titleBar:GetFrameLevel() + 5)
    expandButton:SetText("+")
    expandButton:Hide()
    expandButton:SetScript("OnClick", function()
        KwaLite:SetMinimized(false)
    end)

    pluginBar = CreateFrame("Frame", nil, frame)
    pluginBar:Hide()

    optionRow = CreateFrame("Frame", nil, frame)
    optionRow:SetHeight(OPTION_HEIGHT)

    pageHost = CreateFrame("Frame", nil, frame)
    pageHost:Hide()

    frame:SetScript("OnKeyDown", function(self, key)
        local handled = (key == "ESCAPE" or key == "ESC")
            and not minimized
            and self:IsShown()
            and KwaLite:IsMinimizeOnEscape()
        if self.SetPropagateKeyboardInput then
            pcall(self.SetPropagateKeyboardInput, self, true)
        end
        if handled then
            HideContextMenu()
            KwaLite:SetMinimized(true)
            RearmEscapeSink()
        end
    end)
    frame:SetScript("OnShow", function()
        ReanchorFrame()
        if minimized then
            ApplyMinimizedState()
        else
            KwaLite:RefreshCurrent()
        end
    end)
    frame:SetScript("OnHide", function()
        HideContextMenu()
    end)
    frame:Hide()

    LayoutExpanded()
    return frame
end

local function CreateAddonWidgets(addon)
    if addon.page then return end

    local page = addon.createPanel(pageHost, addon)
    if page and page.SetAllPoints then
        page:SetAllPoints(pageHost)
    end
    addon.page = page

    addon.minimizedWidget = nil
    for _, view in ipairs(addon.minimizedViews or {}) do
        local widget = view.create(titleBar, addon, view)
        if widget then
            if widget.SetHeight then widget:SetHeight(MINIMIZED_HEIGHT - 8) end
            if widget.SetFrameLevel and titleBar then
                widget:SetFrameLevel(titleBar:GetFrameLevel() + 1)
            end
            widget:Hide()
        end
        view.widget = widget
        if widget and not addon.minimizedWidget then
            addon.minimizedWidget = widget
        end

        if widget and view.contextMenu then
            if widget.EnableMouse then widget:EnableMouse(true) end
            if widget.HookScript then
                widget:HookScript("OnMouseUp", function(_, button)
                    if button == "RightButton" then
                        ShowViewContextMenu(addon, view)
                    end
                end)
            end
        end
    end

    if page then
        page:SetShown(addon.id == activeID)
    end
end

function KwaLite:RegisterAddon(config)
    if type(config) ~= "table" then
        error("KwaLite:RegisterAddon expects a table")
    end
    if not config.id or config.id == "" then
        error("KwaLite:RegisterAddon requires an id")
    end
    if type(config.createPanel) ~= "function" then
        error("KwaLite:RegisterAddon requires createPanel(parent)")
    end
    if config.createMinimized ~= nil and type(config.createMinimized) ~= "function" then
        error("KwaLite:RegisterAddon createMinimized must be a function when provided")
    end
    if config.minimizedViews ~= nil and type(config.minimizedViews) ~= "table" then
        error("KwaLite:RegisterAddon minimizedViews must be a table when provided")
    end
    if config.createSettings ~= nil and type(config.createSettings) ~= "function" then
        error("KwaLite:RegisterAddon createSettings must be a function when provided")
    end
    if config.onLoad ~= nil and type(config.onLoad) ~= "function" then
        error("KwaLite:RegisterAddon onLoad must be a function when provided")
    end
    if config.onLogin ~= nil and type(config.onLogin) ~= "function" then
        error("KwaLite:RegisterAddon onLogin must be a function when provided")
    end
    if addonsByID[config.id] then
        return addonsByID[config.id]
    end

    -- Normalize both registration styles into a single list of minimized views.
    local minimizedViews = {}
    if type(config.minimizedViews) == "table" and #config.minimizedViews > 0 then
        for index, entry in ipairs(config.minimizedViews) do
            if type(entry) ~= "table" or not entry.id or entry.id == "" then
                error("KwaLite:RegisterAddon minimizedViews entries require an id")
            end
            if type(entry.create) ~= "function" then
                error("KwaLite:RegisterAddon minimizedViews entries require create(parent)")
            end
            if entry.refresh ~= nil and type(entry.refresh) ~= "function" then
                error("KwaLite:RegisterAddon minimizedViews refresh must be a function")
            end
            if entry.onToggle ~= nil and type(entry.onToggle) ~= "function" then
                error("KwaLite:RegisterAddon minimizedViews onToggle must be a function")
            end
            if entry.contextMenu ~= nil
                and type(entry.contextMenu) ~= "function"
                and type(entry.contextMenu) ~= "table" then
                error("KwaLite:RegisterAddon minimizedViews contextMenu must be a table or function")
            end
            minimizedViews[#minimizedViews + 1] = {
                id = entry.id,
                label = entry.label or entry.id,
                icon = entry.icon,
                create = entry.create,
                refresh = entry.refresh,
                onToggle = entry.onToggle,
                contextMenu = entry.contextMenu,
                showByDefault = entry.showByDefault,
                legacy = false,
                order = index,
            }
        end
    elseif type(config.createMinimized) == "function" then
        minimizedViews[1] = {
            id = config.id,
            label = config.minimizedLabel or config.name or config.id,
            icon = config.minimizedIcon or config.icon,
            create = config.createMinimized,
            refresh = config.refreshMinimized,
            showByDefault = config.showMinimizedByDefault,
            legacy = true,
        }
    end

    local addon = {
        id = config.id,
        name = config.name or config.id,
        icon = config.icon,
        priority = tonumber(config.priority) or 0,
        createPanel = config.createPanel,
        createMinimized = config.createMinimized,
        refresh = config.refresh,
        refreshMinimized = config.refreshMinimized,
        createSettings = config.createSettings,
        onLoad = config.onLoad,
        onLogin = config.onLogin,
        minimizedViews = minimizedViews,
        renderMinimizedOptions = config.renderMinimizedOptions,
    }
    addonOrder = addonOrder + 1
    addon.order = addonOrder
    addons[#addons + 1] = addon
    addonsByID[addon.id] = addon

    -- Lower priority values appear first. Tie-break on registration order so
    -- the list stays deterministic.
    table.sort(addons, function(a, b)
        if a.priority ~= b.priority then
            return a.priority < b.priority
        end
        return a.order < b.order
    end)

    local db = GetAddonDB(addon.id)
    if type(db.showMinimized) ~= "boolean" then
        db.showMinimized = config.showMinimizedByDefault ~= false
    end
    if type(db.minimizedViews) ~= "table" then
        db.minimizedViews = {}
    end
    for _, view in ipairs(addon.minimizedViews) do
        if not view.legacy and type(db.minimizedViews[view.id]) ~= "boolean" then
            db.minimizedViews[view.id] = view.showByDefault ~= false
        end
    end
    if type(db.enabled) ~= "boolean" then
        db.enabled = config.enabledByDefault ~= false
    end
    if type(db.showInSidebar) ~= "boolean" then
        db.showInSidebar = config.showInSidebarByDefault ~= false
    end

    if not activeID and db.enabled ~= false then activeID = addon.id end

    CreateUI()
    CreateAddonWidgets(addon)
    if not minimized then
        LayoutExpanded()
    end
    UpdatePluginButtons()
    UpdateOptionRow()

    if addon.id == activeID then
        if addon.page then addon.page:Show() end
        self:RefreshCurrent()
    end

    -- Late-registered plugins (e.g. gated on PLAYER_LOGIN) still receive
    -- lifecycle hooks if login has already fired.
    if loginFired then
        if not loadedAddons[addon.id] then
            loadedAddons[addon.id] = true
            if addon.onLoad then pcall(addon.onLoad, addon) end
        end
        if addon.onLogin then pcall(addon.onLogin, addon) end
        self:RefreshCurrent()
        self:RefreshMinimized()
    end

    return addon
end

function KwaLite:SelectAddon(id)
    local addon = addonsByID[id]
    if not addon or not IsAddonEnabled(addon) then return end

    activeID = id
    for _, entry in ipairs(addons) do
        if entry.page then
            entry.page:SetShown(entry.id == id)
        end
    end

    UpdatePluginButtons()
    UpdateOptionRow()
    if not minimized then
        LayoutExpanded()
    end
    self:RefreshCurrent()
end

function KwaLite:GetAddons()
    local list = {}
    for _, addon in ipairs(addons) do
        list[#list + 1] = addon
    end
    return list
end

function KwaLite:GetAddon(id)
    return addonsByID[id]
end

function KwaLite:IsAddonEnabled(id)
    local addon = addonsByID[id]
    if not addon then return false end
    return IsAddonEnabled(addon)
end

function KwaLite:SetAddonEnabled(id, state)
    local addon = addonsByID[id]
    if not addon then return end

    local enabled = state and true or false
    GetAddonDB(id).enabled = enabled

    if not enabled and activeID == id then
        if addon.page then addon.page:Hide() end
        activeID = nil
        for _, entry in ipairs(addons) do
            if IsAddonEnabled(entry) and IsAddonShown(entry) then
                activeID = entry.id
                if entry.page then entry.page:Show() end
                break
            end
        end
    end

    UpdatePluginButtons()
    UpdateOptionRow()
    if minimized then
        LayoutMinimized()
    else
        LayoutExpanded()
    end
    self:RefreshCurrent()
end

function KwaLite:IsAddonShownInSidebar(id)
    local addon = addonsByID[id]
    if not addon then return false end
    return IsAddonShown(addon)
end

function KwaLite:SetAddonShownInSidebar(id, state)
    local addon = addonsByID[id]
    if not addon then return end

    GetAddonDB(id).showInSidebar = state and true or false
    UpdatePluginButtons()
    if minimized then
        LayoutMinimized()
    else
        LayoutExpanded()
    end
end

function KwaLite:HasAddonSettings(id)
    local addon = addonsByID[id]
    return addon ~= nil and type(addon.createSettings) == "function"
end

-- Builds a plugin's settings panel inside the caller-provided parent. Returns
-- nil when the plugin did not register settings.
function KwaLite:CreateAddonSettings(id, parent)
    local addon = addonsByID[id]
    if not addon or type(addon.createSettings) ~= "function" then return nil end
    if not addon.settingsPage then
        addon.settingsPage = addon.createSettings(parent, addon)
    end
    return addon.settingsPage
end

function KwaLite:RefreshCurrent()
    local addon = addonsByID[activeID]
    if addon and addon.page and addon.page:IsShown() and addon.refresh then
        pcall(addon.refresh, addon.page, addon)
    end
end

function KwaLite:RefreshMinimized()
    RefreshMinimizedWidgets()
    if minimized then
        LayoutMinimized()
    end
end

-- Opens KwaLite's shared cursor menu at the pointer. Entries are tables of
-- `{ text, onClick, disabled }`, or plain strings for labels without actions.
function KwaLite:ShowContextMenu(entries)
    ShowContextMenu(entries)
end

-- True when the given minimized view is enabled and shown in the minimized
-- bar. Plugins can use this to avoid doing work for hidden views.
function KwaLite:IsMinimizedViewShown(addonID, viewID)
    local addon = addonsByID[addonID]
    if not addon then return false end
    for _, view in ipairs(addon.minimizedViews or {}) do
        if view.id == viewID then
            return IsViewChecked(addon, view)
        end
    end
    return false
end

function KwaLite:SetMinimizedViewShown(addonID, viewID, checked)
    local addon = addonsByID[addonID]
    if not addon then return false end

    local target
    for _, view in ipairs(addon.minimizedViews or {}) do
        if view.id == viewID then
            target = view
            break
        end
    end
    if not target then return false end

    local state = checked and true or false
    SetViewChecked(addon, target, state)
    RefreshMinimizedWidgets()
    if minimized then LayoutMinimized() end
    if type(target.onToggle) == "function" then
        pcall(target.onToggle, state, addon, target)
    end
    return true
end

function KwaLite:IsMinimized()
    return minimized
end

function KwaLite:SetMinimized(state)
    minimized = state and true or false
    ApplyMinimizedState()
end

function KwaLite:IsMinimizeOnEscape()
    return EnsureDB().minimizeOnEscape ~= false
end

function KwaLite:SetMinimizeOnEscape(state)
    EnsureDB().minimizeOnEscape = state and true or false
end

function KwaLite:IsSidebarOnLeft()
    return IsSidebarOnLeft()
end

function KwaLite:SetSidebarOnLeft(state)
    EnsureDB().sidebarOnLeft = state and true or false
    if frame then ApplyLayout() end
end

function KwaLite:Show()
    local f = CreateUI()
    f:Show()
end

function KwaLite:Hide()
    if frame then frame:Hide() end
end

function KwaLite:Toggle()
    local f = CreateUI()
    if f:IsShown() then
        f:Hide()
    else
        f:Show()
    end
end

-- Move the window back to the middle of the screen. Saved so it stays there.
function KwaLite:Recenter()
    local f = CreateUI()
    f:ClearAllPoints()
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    SavePosition()
end

SLASH_KWA1 = "/kwa"
SLASH_KWA2 = "/kwalite"
SlashCmdList["KWA"] = function()
    local wasShown = frame and frame:IsShown()
    KwaLite:Toggle()
    -- Opening via the slash command always recenters, so a window dragged
    -- offscreen can be recovered without hunting for it.
    if not wasShown then
        KwaLite:Recenter()
    end
end

-- Dispatch plugin lifecycle hooks once SavedVariables / login state are ready,
-- and open the window automatically once per login/reload. PLAYER_ENTERING_WORLD
-- also fires when zoning, so guard it to avoid reopening a closed window.
local startupShown = false
local startupFrame = CreateFrame("Frame")
pcall(startupFrame.RegisterEvent, startupFrame, "ADDON_LOADED")
pcall(startupFrame.RegisterEvent, startupFrame, "PLAYER_LOGIN")
startupFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
startupFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        local addon = addonsByID[arg1]
        if addon and not loadedAddons[arg1] then
            loadedAddons[arg1] = true
            if addon.onLoad then
                pcall(addon.onLoad, addon)
            end
            if addon.id == activeID and addon.page and addon.page:IsShown() and addon.refresh then
                pcall(addon.refresh, addon.page, addon)
            end
        end
        return
    end

    if event == "PLAYER_LOGIN" then
        startupFrame:UnregisterEvent("PLAYER_LOGIN")
        loginFired = true
        for _, addon in ipairs(addons) do
            if addon.onLogin then
                pcall(addon.onLogin, addon)
            end
        end
        KwaLite:RefreshCurrent()
        KwaLite:RefreshMinimized()
        return
    end

    if startupShown then return end
    startupShown = true
    KwaLite:Show()
    KwaLite:SetMinimized(true)
end)
