local addonName, MU = ...

local Util = KwaLite and KwaLite.Util
if not (KwaLite and KwaLite.RegisterAddon and Util) then
    print("|cffff0000[KwaMiscUtilities] KwaLite is required. Install the KwaLite addon to use Misc Utilities.|r")
    return
end

local ADDON_ID = "KwaMiscUtilities"
local TIME_TO_LEVEL_VIEW = "timeToLevel"
local PLUGIN_ICON = "Interface\\Icons\\inv_misc_dice_01"
local MINIMIZED_ICON = "Interface\\Icons\\misc_arrowlup"
local REFRESH_INTERVAL = 5

local panel
local settingsPanel
local timeToLevelCheckbox
local autoShareCheckbox
local vendorProfitCheckbox
local highlightCraftsCheckbox
local openCraftsCheckbox
local miniFrame
local miniLabel
local questFrame
local trackerFrame

local tracking = false
local sessionStart = 0
local sessionXp = 0
local lastPlayerXP
local lastPlayerXPMax
local lastPlayerLevel
local refreshElapsed = 0

-- Accepting several quests in one burst should share each one. Quest sharing
-- reads a selected quest, so queue bursts and share one at a time with a small
-- delay instead of selecting/pushing several quests in the same frame.
local shareQueue = {}
local shareScheduled = false
local inFlightQuestID
local QUEST_SHARE_DELAY = 0.3
local PumpShareQueue

local isSecret = function(v)
    return (issecretvalue and issecretvalue(v)) or false
end

local canAccess = function(v)
    return (canaccessvalue and canaccessvalue(v)) or true
end

local function SafeUnitNumber(api, unit)
    if type(api) ~= "function" then return nil end
    local ok, value = pcall(api, unit)
    if not ok or isSecret(value) or not canAccess(value) or type(value) ~= "number" then
        return nil
    end
    return value
end

local function ReadPlayerXP()
    return SafeUnitNumber(UnitXP, "player"),
        SafeUnitNumber(UnitXPMax, "player"),
        SafeUnitNumber(UnitLevel, "player")
end

local function FormatDuration(seconds)
    seconds = tonumber(seconds)
    if not seconds or seconds <= 0 or seconds == math.huge then
        return "--"
    end
    seconds = math.floor(seconds + 0.5)
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    local secs = seconds % 60
    if hours > 0 then
        return string.format("%dh %02dm", hours, minutes)
    end
    if minutes > 0 then
        return string.format("%dm %02ds", minutes, secs)
    end
    return string.format("%ds", secs)
end

local function EnsureDB()
    if type(KwaMiscUtilitiesDB) ~= "table" then
        KwaMiscUtilitiesDB = {}
    end
    if type(KwaMiscUtilitiesDB.autoShareQuests) ~= "boolean" then
        KwaMiscUtilitiesDB.autoShareQuests = false
    end
    if type(KwaMiscUtilitiesDB.vendorProfitLine) ~= "boolean" then
        KwaMiscUtilitiesDB.vendorProfitLine = true
    end
    if type(KwaMiscUtilitiesDB.profitableCrafts) ~= "boolean" then
        KwaMiscUtilitiesDB.profitableCrafts = true
    end
    if type(KwaMiscUtilitiesDB.openCraftsInAuctionSearch) ~= "boolean" then
        KwaMiscUtilitiesDB.openCraftsInAuctionSearch = false
    end
    return KwaMiscUtilitiesDB
end

-- Profession features ---------------------------------------------------------

local function OpenAuctionSearch(itemID)
    itemID = tonumber(itemID)
    if not itemID or itemID <= 0 then
        return false
    end
    local addon = KwaLite.GetAddon and KwaLite:GetAddon("KwaAuctionSearch")
    if not (addon and type(addon.OpenItem) == "function") then
        return false
    end
    if KwaLite.IsAddonEnabled and not KwaLite:IsAddonEnabled("KwaAuctionSearch") then
        return false
    end
    pcall(KwaLite.SetMinimized, KwaLite, false)
    pcall(KwaLite.Show, KwaLite)
    pcall(KwaLite.SelectAddon, KwaLite, "KwaAuctionSearch")
    local ok, shown = pcall(addon.OpenItem, itemID)
    return ok and shown and true or false
end

local function HandleRecipeClick(recipeID, itemID)
    if not EnsureDB().openCraftsInAuctionSearch then
        return
    end
    local crafts = MU.ProfitableCrafts
    if not itemID and crafts and crafts.GetOutputItemID then
        itemID = crafts.GetOutputItemID(recipeID)
    end
    if itemID then
        return OpenAuctionSearch(itemID)
    end
    return false
end

local function ApplyFeatureSettings()
    local db = EnsureDB()
    if MU.VendorProfit and MU.VendorProfit.SetEnabled then
        MU.VendorProfit.SetEnabled(db.vendorProfitLine)
    end
    if MU.ProfitableCrafts then
        MU.ProfitableCrafts.onRecipeClick = HandleRecipeClick
        if MU.ProfitableCrafts.SetEnabled then
            MU.ProfitableCrafts.SetEnabled(db.profitableCrafts)
        end
    end
end

-- Time to Level minimized view ------------------------------------------------

local function ActiveElapsed(now)
    local elapsed = (now or GetTime()) - sessionStart
    if elapsed < 1 then elapsed = 1 end
    return elapsed
end

local function GetXpPerHour(now)
    if sessionXp <= 0 then return 0 end
    return sessionXp / ActiveElapsed(now) * 3600
end

local function TimeToLevelText()
    local xp, xpMax = ReadPlayerXP()
    local remaining
    if xp and xpMax and xpMax > 0 then
        remaining = math.max(0, math.floor(xpMax) - math.floor(xp))
    elseif xpMax and xpMax <= 0 then
        remaining = 0
    end

    if remaining == 0 then return "MAX" end
    if not remaining then return "--" end

    local xpPerHour = GetXpPerHour(GetTime())
    if xpPerHour <= 0 then return "--" end
    return FormatDuration(remaining / (xpPerHour / 3600))
end

local function UpdateMinimizedText()
    if not miniFrame or not miniLabel then return end

    local text = "|cff9d9d9dTime to Level:|r " .. TimeToLevelText()
    miniLabel:SetText(text)

    local plain = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    local textWidth = 0
    if miniLabel.GetStringWidth then
        -- Measure without color codes and with plenty of room so the width is
        -- not clamped by the previous label width.
        miniLabel:SetWidth(2000)
        miniLabel:SetText(plain)
        local ok, width = pcall(miniLabel.GetStringWidth, miniLabel)
        if ok and type(width) == "number" then
            textWidth = width
        end
        miniLabel:SetText(text)
    end
    if textWidth <= 0 then
        textWidth = #plain * 6
    end

    local width = math.ceil(math.max(textWidth + 12, 60))
    miniFrame:SetWidth(width)
    miniLabel:SetWidth(width - 2)
end

local function RefreshTrackingDisplay()
    if KwaLite and KwaLite.RefreshMinimized then
        KwaLite:RefreshMinimized()
    else
        UpdateMinimizedText()
    end
end

local function ResetTrackingBaseline()
    lastPlayerXP, lastPlayerXPMax, lastPlayerLevel = ReadPlayerXP()
end

local function ResetTrackingSession()
    sessionStart = GetTime()
    sessionXp = 0
    refreshElapsed = 0
    ResetTrackingBaseline()
    RefreshTrackingDisplay()
end

local function TrackerOnUpdate(_, elapsed)
    refreshElapsed = refreshElapsed + (elapsed or 0)
    if refreshElapsed >= REFRESH_INTERVAL then
        refreshElapsed = 0
        RefreshTrackingDisplay()
    end
end

local function StartTracking()
    if tracking then return end
    tracking = true
    sessionStart = GetTime()
    sessionXp = 0
    refreshElapsed = 0
    ResetTrackingBaseline()

    if trackerFrame then
        trackerFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
        trackerFrame:RegisterEvent("PLAYER_LEVEL_UP")
        trackerFrame:RegisterEvent("PLAYER_XP_UPDATE")
        trackerFrame:SetScript("OnUpdate", TrackerOnUpdate)
    end

    RefreshTrackingDisplay()
end

local function StopTracking()
    if not tracking then return end
    tracking = false
    if trackerFrame then
        trackerFrame:UnregisterEvent("PLAYER_ENTERING_WORLD")
        trackerFrame:UnregisterEvent("PLAYER_LEVEL_UP")
        trackerFrame:UnregisterEvent("PLAYER_XP_UPDATE")
        trackerFrame:SetScript("OnUpdate", nil)
    end
end

local function OnTimeToLevelToggle(checked)
    if checked then
        StartTracking()
    else
        StopTracking()
    end
end

local function CreateMinimized(parent)
    if miniFrame then return miniFrame end

    miniFrame = CreateFrame("Frame", nil, parent)
    miniFrame:SetHeight(20)
    miniFrame:SetWidth(80)
    miniFrame:EnableMouse(false)

    miniLabel = miniFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    miniLabel:SetPoint("LEFT", miniFrame, "LEFT", 0, 0)
    miniLabel:SetJustifyH("LEFT")
    miniLabel:SetJustifyV("MIDDLE")
    miniLabel:SetWordWrap(false)

    UpdateMinimizedText()
    return miniFrame
end

-- Auto share newly accepted quests -------------------------------------------

local function CountGroupMembers()
    if GetNumGroupMembers then
        local ok, count = pcall(GetNumGroupMembers)
        if ok and type(count) == "number" then return count end
    end
    if GetNumSubgroupMembers then
        local ok, count = pcall(GetNumSubgroupMembers)
        if ok and type(count) == "number" then return count + 1 end
    end
    return 0
end

local function FindQuestLogIndex(questID)
    if type(questID) ~= "number" and type(questID) ~= "string" then return nil end
    questID = tonumber(questID)
    if not questID then return nil end

    if C_QuestLog then
        if C_QuestLog.GetLogIndexForQuestID then
            local ok, index = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
            if ok and type(index) == "number" and index > 0 then return index end
        end

        if C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo then
            local ok, count = pcall(C_QuestLog.GetNumQuestLogEntries)
            if ok and type(count) == "number" then
                for index = 1, count do
                    local infoOk, info = pcall(C_QuestLog.GetInfo, index)
                    if infoOk and type(info) == "table" and info.questID == questID then
                        return index
                    end
                end
            end
        end
    end

    if GetNumQuestLogEntries and GetQuestLogTitle then
        local ok, count = pcall(GetNumQuestLogEntries)
        if ok and type(count) == "number" then
            for index = 1, count do
                local titleOk, _, _, _, _, _, _, _, id = pcall(GetQuestLogTitle, index)
                if titleOk and tonumber(id) == questID then return index end
            end
        end
    end

    return nil
end

local function IsQuestPushable(questID, index)
    if C_QuestLog and C_QuestLog.IsPushableQuest then
        local ok, pushable = pcall(C_QuestLog.IsPushableQuest, questID)
        if ok and pushable ~= nil then return pushable and true or false end
    end

    if GetQuestLogPushable and SelectQuestLogEntry then
        pcall(SelectQuestLogEntry, index)
        local ok, pushable = pcall(GetQuestLogPushable)
        if ok then return pushable and true or false end
    end

    return false
end

local function CanShareQuest(questID)
    if not questID or CountGroupMembers() <= 1 then return false end
    if UnitInBattleground and UnitInBattleground("player") then return false end
    if type(QuestLogPushQuest) ~= "function" then return false end
    return true
end

local function ShareQuest(questID)
    if not CanShareQuest(questID) then return false end

    local index = FindQuestLogIndex(questID)
    if not index then return false end
    if not IsQuestPushable(questID, index) then return false end

    -- QuestLogPushQuest shares the selected quest. Classic selects by log
    -- index; the modern client can also select by quest ID. Try both, each
    -- guarded separately so one failing selection cannot swallow the push.
    if SelectQuestLogEntry then
        pcall(SelectQuestLogEntry, index)
    end
    if C_QuestLog and C_QuestLog.SetSelectedQuest then
        pcall(C_QuestLog.SetSelectedQuest, questID)
    end

    local ok = pcall(QuestLogPushQuest, index)
    return ok and true or false
end

local function ScheduleSharePump()
    if shareScheduled then return end
    shareScheduled = true
    if C_Timer and C_Timer.After then
        C_Timer.After(QUEST_SHARE_DELAY, function()
            shareScheduled = false
            PumpShareQueue()
        end)
    else
        shareScheduled = false
        PumpShareQueue()
    end
end

PumpShareQueue = function()
    inFlightQuestID = nil
    if #shareQueue == 0 then return end
    if InCombatLockdown and InCombatLockdown() then return end

    -- Do not retain quests accepted while solo, in a battleground, or on a
    -- client without quest sharing. Shareable quests are only shared once.
    while #shareQueue > 0 and not CanShareQuest(shareQueue[1]) do
        table.remove(shareQueue, 1)
    end
    if #shareQueue == 0 then return end

    local questID = table.remove(shareQueue, 1)
    inFlightQuestID = questID
    ShareQuest(questID)
    ScheduleSharePump()
end

local function QueueShare(questID)
    if not questID then return end

    -- QUEST_ACCEPTED can fire more than once for the same quest. Ignore
    -- duplicates that are queued or currently being shared, while still
    -- allowing the same quest ID again later if it is re-accepted.
    if inFlightQuestID == questID then return end
    for index = #shareQueue, 1, -1 do
        if shareQueue[index] == questID then return end
    end

    shareQueue[#shareQueue + 1] = questID
    ScheduleSharePump()
end

local function UpdateQuestSharing()
    if not questFrame then return end
    if EnsureDB().autoShareQuests then
        questFrame:RegisterEvent("QUEST_ACCEPTED")
        questFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
    else
        questFrame:UnregisterEvent("QUEST_ACCEPTED")
        questFrame:UnregisterEvent("PLAYER_REGEN_ENABLED")
        shareQueue = {}
        inFlightQuestID = nil
    end
end

local function SyncPanelState()
    if timeToLevelCheckbox then
        timeToLevelCheckbox:SetChecked(KwaLite:IsMinimizedViewShown(ADDON_ID, TIME_TO_LEVEL_VIEW))
    end
    if autoShareCheckbox then
        autoShareCheckbox:SetChecked(EnsureDB().autoShareQuests)
    end
    if vendorProfitCheckbox then
        vendorProfitCheckbox:SetChecked(EnsureDB().vendorProfitLine)
    end
    if highlightCraftsCheckbox then
        highlightCraftsCheckbox:SetChecked(EnsureDB().profitableCrafts)
    end
    if openCraftsCheckbox then
        openCraftsCheckbox:SetChecked(EnsureDB().openCraftsInAuctionSearch)
    end
end

local function CreatePanel(parent)
    if panel then return panel end

    panel = CreateFrame("Frame", nil, parent)

    -- Minimized Displays
    local minimizedHeader = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    minimizedHeader:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)
    minimizedHeader:SetText("|cffffd100Minimized Displays|r")

    timeToLevelCheckbox = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    timeToLevelCheckbox:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -28)
    timeToLevelCheckbox:SetSize(20, 20)
    timeToLevelCheckbox:SetChecked(KwaLite:IsMinimizedViewShown(ADDON_ID, TIME_TO_LEVEL_VIEW))
    timeToLevelCheckbox:SetScript("OnClick", function(self)
        KwaLite:SetMinimizedViewShown(ADDON_ID, TIME_TO_LEVEL_VIEW, self:GetChecked() and true or false)
    end)
    timeToLevelCheckbox:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Time to Level", 1, 0.82, 0)
        GameTooltip:AddLine("Checked: show time to level in the minimized bar.", 1, 1, 1, true)
        GameTooltip:AddLine("Unchecked: hide it and stop the tracker.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    timeToLevelCheckbox:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    local timeToLevelLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    timeToLevelLabel:SetPoint("LEFT", timeToLevelCheckbox, "RIGHT", 1, 0)
    timeToLevelLabel:SetJustifyH("LEFT")
    timeToLevelLabel:SetText("Time to Level")

    -- Functionality
    local functionalityHeader = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    functionalityHeader:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -56)
    functionalityHeader:SetText("|cffffd100Functionality|r")

    autoShareCheckbox = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    autoShareCheckbox:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -84)
    autoShareCheckbox:SetSize(20, 20)
    autoShareCheckbox:SetChecked(EnsureDB().autoShareQuests)
    autoShareCheckbox:SetScript("OnClick", function(self)
        EnsureDB().autoShareQuests = self:GetChecked() and true or false
        UpdateQuestSharing()
    end)
    autoShareCheckbox:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Auto share quests", 1, 0.82, 0)
        GameTooltip:AddLine("Checked: share newly accepted quests with your party or raid.", 1, 1, 1, true)
        GameTooltip:AddLine("Unchecked: never share quests automatically.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    autoShareCheckbox:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    local checkboxLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    checkboxLabel:SetPoint("LEFT", autoShareCheckbox, "RIGHT", 1, 0)
    checkboxLabel:SetJustifyH("LEFT")
    checkboxLabel:SetText("Auto share newly accepted quests")

    local description = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    description:SetPoint("TOPLEFT", autoShareCheckbox, "BOTTOMLEFT", 0, -6)
    description:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -8, -110)
    description:SetJustifyH("LEFT")
    description:SetWordWrap(true)
    description:SetText("When enabled, quests you accept are pushed to your group. Only works while grouped and only for shareable quests. Disabled by default.")

    -- Professions
    local professionsHeader = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    professionsHeader:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -160)
    professionsHeader:SetText("|cffffd100Professions|r")

    vendorProfitCheckbox = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    vendorProfitCheckbox:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -188)
    vendorProfitCheckbox:SetSize(20, 20)
    vendorProfitCheckbox:SetChecked(EnsureDB().vendorProfitLine)
    vendorProfitCheckbox:SetScript("OnClick", function(self)
        EnsureDB().vendorProfitLine = self:GetChecked() and true or false
        ApplyFeatureSettings()
    end)
    vendorProfitCheckbox:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Vendor profit line", 1, 0.82, 0)
        GameTooltip:AddLine("Adds a Vendor Profit line below Auctionator's crafting cost line.", 1, 1, 1, true)
        GameTooltip:AddLine("Requires Auctionator's crafting info frame.", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    vendorProfitCheckbox:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    local vendorProfitLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    vendorProfitLabel:SetPoint("LEFT", vendorProfitCheckbox, "RIGHT", 1, 0)
    vendorProfitLabel:SetJustifyH("LEFT")
    vendorProfitLabel:SetText("Vendor profit line")

    highlightCraftsCheckbox = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    highlightCraftsCheckbox:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -216)
    highlightCraftsCheckbox:SetSize(20, 20)
    highlightCraftsCheckbox:SetChecked(EnsureDB().profitableCrafts)
    highlightCraftsCheckbox:SetScript("OnClick", function(self)
        EnsureDB().profitableCrafts = self:GetChecked() and true or false
        ApplyFeatureSettings()
    end)
    highlightCraftsCheckbox:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Craft profit highlights", 1, 0.82, 0)
        GameTooltip:AddLine("Adds a Highlight button to the recipe list.", 1, 1, 1, true)
        GameTooltip:AddLine("It cycles None, Vendor profit, and Auction profit.", 1, 1, 1, true)
        GameTooltip:AddLine("Requires Auctionator for reagent prices.", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    highlightCraftsCheckbox:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    local highlightCraftsLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    highlightCraftsLabel:SetPoint("LEFT", highlightCraftsCheckbox, "RIGHT", 1, 0)
    highlightCraftsLabel:SetJustifyH("LEFT")
    highlightCraftsLabel:SetText("Craft profit highlights")

    openCraftsCheckbox = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    openCraftsCheckbox:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -244)
    openCraftsCheckbox:SetSize(20, 20)
    openCraftsCheckbox:SetChecked(EnsureDB().openCraftsInAuctionSearch)
    openCraftsCheckbox:SetScript("OnClick", function(self)
        EnsureDB().openCraftsInAuctionSearch = self:GetChecked() and true or false
        ApplyFeatureSettings()
    end)
    openCraftsCheckbox:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Open crafts in Auction Search", 1, 0.82, 0)
        GameTooltip:AddLine("Clicking a recipe opens its crafted item in the Auction Search plugin.", 1, 1, 1, true)
        GameTooltip:AddLine("Requires the Auction Search plugin and Auctionator price data.", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    openCraftsCheckbox:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    local openCraftsLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    openCraftsLabel:SetPoint("LEFT", openCraftsCheckbox, "RIGHT", 1, 0)
    openCraftsLabel:SetJustifyH("LEFT")
    openCraftsLabel:SetText("Open crafts in Auction Search")

    local professionsDescription = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    professionsDescription:SetPoint("TOPLEFT", openCraftsCheckbox, "BOTTOMLEFT", 0, -6)
    professionsDescription:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -8, -272)
    professionsDescription:SetJustifyH("LEFT")
    professionsDescription:SetWordWrap(true)
    professionsDescription:SetText("Profession features need Auctionator price data. Open crafts in Auction Search also needs the Auction Search plugin enabled.")

    return panel
end

local function CreateSettings(parent)
    if settingsPanel then return settingsPanel end

    settingsPanel = CreateFrame("Frame", nil, parent)

    local heading = settingsPanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    heading:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 0, 0)
    heading:SetText("|cffffd100Sidebar|r")

    local showSidebarCheckbox = CreateFrame("CheckButton", nil, settingsPanel, "UICheckButtonTemplate")
    showSidebarCheckbox:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 0, -28)
    showSidebarCheckbox:SetSize(20, 20)
    showSidebarCheckbox:SetChecked(KwaLite:IsAddonShownInSidebar(ADDON_ID))
    showSidebarCheckbox:SetScript("OnClick", function(self)
        KwaLite:SetAddonShownInSidebar(ADDON_ID, self:GetChecked() and true or false)
    end)

    local showSidebarLabel = settingsPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    showSidebarLabel:SetPoint("LEFT", showSidebarCheckbox, "RIGHT", 1, 0)
    showSidebarLabel:SetJustifyH("LEFT")
    showSidebarLabel:SetText("Show in sidebar")

    local description = settingsPanel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    description:SetPoint("TOPLEFT", showSidebarCheckbox, "BOTTOMLEFT", 0, -6)
    description:SetPoint("TOPRIGHT", settingsPanel, "TOPRIGHT", -8, -58)
    description:SetJustifyH("LEFT")
    description:SetWordWrap(true)
    description:SetText("When unchecked, the Misc Utilities icon is hidden from the plugin bar, but features keep working.")

    return settingsPanel
end

-- Registration ---------------------------------------------------------------

if KwaLite and KwaLite.RegisterAddon and KwaLite.Util then
    KwaLite:RegisterAddon({
        id = ADDON_ID,
        name = "Misc Utilities",
        icon = PLUGIN_ICON,
        priority = 999,
        showInSidebarByDefault = true,
        createPanel = CreatePanel,
        createSettings = CreateSettings,
        renderMinimizedOptions = false,
        minimizedViews = {
            {
                id = TIME_TO_LEVEL_VIEW,
                label = "Time to Level",
                icon = MINIMIZED_ICON,
                showByDefault = false,
                create = CreateMinimized,
                refresh = function() UpdateMinimizedText() end,
                onToggle = OnTimeToLevelToggle,
                contextMenu = function()
                    return {
                        {
                            text = "Reset XP session",
                            onClick = ResetTrackingSession,
                        },
                    }
                end,
            },
        },
        refresh = function() SyncPanelState() end,
        onLoad = function()
            UpdateQuestSharing()
            ApplyFeatureSettings()
            SyncPanelState()
        end,
        onLogin = function()
            UpdateQuestSharing()
            ApplyFeatureSettings()
            SyncPanelState()
        end,
    })
end

trackerFrame = CreateFrame("Frame")
trackerFrame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_ENTERING_WORLD" then
        ResetTrackingBaseline()
        RefreshTrackingDisplay()
    elseif event == "PLAYER_LEVEL_UP" then
        RefreshTrackingDisplay()
    elseif event == "PLAYER_XP_UPDATE" then
        local xp, xpMax, level = ReadPlayerXP()
        if not xp or not xpMax then return end

        if lastPlayerXP == nil or lastPlayerLevel == nil then
            lastPlayerXP, lastPlayerXPMax, lastPlayerLevel = xp, xpMax, level
            RefreshTrackingDisplay()
            return
        end

        local delta
        if level and lastPlayerLevel and level > lastPlayerLevel then
            delta = math.max(0, (lastPlayerXPMax or xpMax) - lastPlayerXP) + xp
        else
            delta = xp - lastPlayerXP
        end

        lastPlayerXP, lastPlayerXPMax, lastPlayerLevel = xp, xpMax, level

        if delta > 0 then
            sessionXp = sessionXp + delta
        end
        RefreshTrackingDisplay()
    end
end)

questFrame = CreateFrame("Frame")
questFrame:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "PLAYER_REGEN_ENABLED" then
        PumpShareQueue()
    elseif event == "QUEST_ACCEPTED" then
        if not EnsureDB().autoShareQuests then return end
        -- Forever sends only the quest ID; Classic sends log index then ID.
        local questID = arg2 or arg1
        QueueShare(questID)
    end
end)

if type(KwaMiscUtilitiesDB) == "table" then
    UpdateQuestSharing()
    ApplyFeatureSettings()
end

if KwaLite:IsMinimizedViewShown(ADDON_ID, TIME_TO_LEVEL_VIEW) then
    StartTracking()
end
