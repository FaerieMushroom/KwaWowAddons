local addonName, MU = ...

-- Profitable crafts: tints recipe names in the professions recipe list by
-- vendor or Auctionator profit. A "Highlight" button on the recipe list cycles
-- None -> Vendor -> Auction -> None for the current session.
--
--   profit = output price * quantity - reagent cost
--
-- Output price is the vendor sell price (Vendor) or Auctionator's auction price
-- after the AH cut (Auction). Reagent costs come from Auctionator's price API,
-- matching Auctionator's own crafting-cost maths. Without Auctionator there is
-- no reliable reagent cost, so recipes stay unknown instead of being guessed.
--
-- Zero profit is white, the best listed craft is bright green, and the worst is
-- red. Endpoints are clamped at 5g so a single huge outlier does not wash out
-- the rest of the list. Unknown recipes keep Blizzard's own name colour.
--
-- This module only needs KwaLite (it is part of KwaMiscUtilities). Auctionator
-- is optional and every probe is feature-checked and pcall-wrapped.
--
-- Other code can set `MU.ProfitableCrafts.onRecipeClick` to receive a recipe ID
-- when a recipe row is clicked, and call `GetOutputItemID(recipeID)` to find the
-- item the recipe produces. The click handler works even while highlighting is
-- disabled.

local C_TradeSkillUI = C_TradeSkillUI
local C_Item = C_Item
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local setmetatable = setmetatable

local PROFIT_THRESHOLD = 0 -- profit strictly greater than this counts as profitable
local PROFIT_SCALE_MAX = 5 * 10000 -- clamp the color gradient at 5g profit / loss
local WHITE = { r = 1, g = 1, b = 1 }
local PROFIT_COLOR = { r = 0, g = 1, b = 0 } -- bright green at max profit
local LOSS_COLOR = { r = 1, g = 0, b = 0 } -- red at max loss

local MODES = { "none", "vendor", "auction" }
local MODE_LABEL = {
    none = "Highlight: None",
    vendor = "Highlight: Vendor",
    auction = "Highlight: Auction",
}

local mode = "none" -- "none" | "vendor" | "auction"
local enabled = false

local button

-- Item / recipe reading -------------------------------------------------------

-- C_Item.GetItemInfo (Forever) / GetItemInfo return either many values
-- (name, link, quality, ..., sellPrice as #11) or one table; normalize.
local function ItemInfo(item)
    local fn = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not fn or item == nil then
        return nil
    end
    local ok, a, b, c, d, e, f, g, h, i, j, k = pcall(fn, item)
    if not ok then
        return nil
    end
    if type(a) == "table" then
        return a
    end
    return {
        name = a, link = b, quality = c, itemLevel = d, requiredLevel = e,
        class = f, subclass = g, maxStack = h, equipLoc = i, texture = j,
        sellPrice = k,
    }
end

local function GetSellPrice(itemID)
    if not itemID or itemID == 0 then
        return nil
    end
    local info = ItemInfo(itemID)
    local price = info and info.sellPrice
    if type(price) == "number" and price >= 0 then
        return price
    end
    return nil
end

local function GetSchematic(recipeID)
    if not (C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic) then
        return nil
    end
    local ok, schematic = pcall(C_TradeSkillUI.GetRecipeSchematic, recipeID, false)
    if ok and type(schematic) == "table" then
        return schematic
    end
    return nil
end

local function GetRecipeInfo(recipeID)
    if not (C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo) then
        return nil
    end
    local ok, info = pcall(C_TradeSkillUI.GetRecipeInfo, recipeID)
    if ok and type(info) == "table" then
        return info
    end
    return nil
end

local function EnchantOutputItemID(recipeID)
    local A = Auctionator and Auctionator.CraftingInfo
    if not A then
        return nil
    end
    local map = A.EnchantSpellsToItems or A.EnchantSpellsToItemData
    local entry = map and map[recipeID]
    if type(entry) == "number" then
        return entry
    end
    if type(entry) == "table" then
        return tonumber(entry.itemID or entry[1])
    end
    return nil
end

-- Output item ID for vendor sale, plus the schematic (for reagents / quantity).
local function GetOutputItemID(recipeID)
    recipeID = tonumber(recipeID) or recipeID
    local schematic = GetSchematic(recipeID)
    local output = schematic and tonumber(schematic.outputItemID)
    if output and output > 0 then
        return output, schematic
    end

    local info = GetRecipeInfo(recipeID)
    local recipeOutput = info and tonumber(info.outputItemID or info.itemID)
    if recipeOutput and recipeOutput > 0 then
        return recipeOutput, schematic
    end
    local hyperlinkID = info and type(info.hyperlink) == "string"
        and tonumber(info.hyperlink:match("item:(%d+)")) or nil
    if hyperlinkID and hyperlinkID > 0 then
        return hyperlinkID, schematic
    end

    local isEnchant = (schematic and schematic.isEnchantingRecipe)
        or (info and info.isEnchantingRecipe)
    if isEnchant then
        local itemID = EnchantOutputItemID(recipeID)
        if itemID and itemID > 0 then
            return itemID, schematic
        end
    end

    if C_TradeSkillUI and C_TradeSkillUI.GetRecipeOutputItemData then
        local ok, data = pcall(C_TradeSkillUI.GetRecipeOutputItemData, recipeID)
        if ok and type(data) == "table" then
            local itemID = tonumber(data.itemID) or tonumber(data.itemID2)
            if itemID and itemID > 0 then
                return itemID, schematic
            end
            if type(data.hyperlink) == "string" then
                local id = tonumber(data.hyperlink:match("item:(%d+)"))
                if id and id > 0 then
                    return id, schematic
                end
            end
        end
    end

    return nil, schematic
end

-- Reagent cost ----------------------------------------------------------------

local function AuctionatorV1()
    return Auctionator and Auctionator.API and Auctionator.API.v1
end

local function UnitPrice(itemID)
    local A = AuctionatorV1()
    if not A or not itemID then
        return nil
    end
    local label = _G.AUCTIONATOR_L_REAGENT_SEARCH or "Auctionator"
    local vendor, auction
    if type(A.GetVendorPriceByItemID) == "function" then
        local ok, v = pcall(A.GetVendorPriceByItemID, label, itemID)
        if ok and type(v) == "number" then
            vendor = v
        end
    end
    if type(A.GetAuctionPriceByItemID) == "function" then
        local ok, a = pcall(A.GetAuctionPriceByItemID, label, itemID)
        if ok and type(a) == "number" then
            auction = a
        end
    end
    local unit = vendor or auction
    if vendor and auction and vendor > 5 * auction then
        unit = auction
    end
    if type(unit) == "number" then
        return unit
    end
    return nil
end

-- Total reagent cost per craft. A missing schematic, or basic reagent slots
-- without Auctionator to price them, makes the cost unknown (nil). No basic
-- reagents costs 0. With Auctionator present, an unpriced reagent contributes 0,
-- matching Auctionator's own cheapest-option calculation.
local function ReagentCost(schematic)
    if not schematic then
        return nil
    end
    local slots = schematic.reagentSlotSchematics
    if type(slots) ~= "table" then
        return 0
    end
    local basicType = Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Basic
    local total, hasBasic = 0, false
    for _, slot in ipairs(slots) do
        local reagents = slot.reagents
        if reagents and #reagents > 0 then
            local required = tonumber(slot.quantityRequired) or 0
            local isBasic
            if basicType ~= nil and slot.reagentType ~= nil then
                isBasic = slot.reagentType == basicType
            else
                isBasic = slot.required
            end
            if isBasic and required > 0 then
                hasBasic = true
                local min = nil
                local priced = false
                for _, reagent in ipairs(reagents) do
                    local itemID = tonumber(reagent.itemID)
                    if itemID then
                        local price = UnitPrice(itemID)
                        if price then
                            priced = true
                            local value = price * required
                            if not min or value < min then
                                min = value
                            end
                        end
                    end
                end
                if priced then
                    total = total + (min or 0)
                end
            end
        end
    end
    if hasBasic and not AuctionatorV1() then
        return nil
    end
    return total
end

-- Output auction value from Auctionator (auction price of the crafted item).
local function AuctionOutputPrice(outputItemID)
    local A = AuctionatorV1()
    if not A or not outputItemID or type(A.GetAuctionPriceByItemID) ~= "function" then
        return nil
    end
    local label = _G.AUCTIONATOR_L_REAGENT_SEARCH or "Auctionator"
    local ok, price = pcall(A.GetAuctionPriceByItemID, label, outputItemID)
    if ok and type(price) == "number" and price > 0 then
        -- Apply the auction house cut like Auctionator's own profit does.
        local cut = Auctionator and Auctionator.Constants
            and Auctionator.Constants.AfterAHCut
        if type(cut) == "number" and cut > 0 then
            return price * cut
        end
        return price
    end
    return nil
end

-- Craft profit in copper for `kind` ("vendor" | "auction"), or nil when unknown.
--   vendor:  output vendor sell price * qty - reagent cost
--   auction: output auction value * Auctionator.Constants.AfterAHCut * qty - reagent cost
local function CraftProfit(recipeID, kind)
    if not recipeID then
        return nil
    end
    local outputItemID, schematic = GetOutputItemID(recipeID)
    if not outputItemID then
        return nil
    end
    local outputPrice
    if kind == "auction" then
        outputPrice = AuctionOutputPrice(outputItemID)
    else
        outputPrice = GetSellPrice(outputItemID)
        if outputPrice == 0 then
            outputPrice = nil -- nothing to sell to a vendor
        end
    end
    if not outputPrice or outputPrice <= 0 then
        return nil
    end
    local quantity = 1
    if schematic then
        quantity = tonumber(schematic.quantityMin) or tonumber(schematic.quantityMax) or 1
    end
    if quantity < 1 then
        quantity = 1
    end
    local cost = ReagentCost(schematic or GetSchematic(recipeID))
    if cost == nil then
        return nil
    end
    return outputPrice * quantity - cost
end

-- Vendor profit in copper, or nil when unknown (also used by /kwaprofit).
local function VendorProfit(recipeID)
    return CraftProfit(recipeID, "vendor")
end

-- Auction profit in copper, or nil when unknown.
local function AuctionProfit(recipeID)
    return CraftProfit(recipeID, "auction")
end

-- Profitability cache, invalidated on events ----------------------------------

local profitCache = {}
local UNKNOWN_PROFIT = false -- sentinel; a cached number (including 0) is a real profit

local function GetProfit(recipeID, kind)
    if not recipeID or not kind or kind == "none" then
        return nil
    end
    local key = tostring(recipeID) .. ":" .. kind
    local cached = profitCache[key]
    if cached ~= nil then
        return cached == UNKNOWN_PROFIT and nil or cached
    end
    local profit = CraftProfit(recipeID, kind)
    if profit == nil then
        profitCache[key] = UNKNOWN_PROFIT
        return nil
    end
    profitCache[key] = profit
    return profit
end

local function IsProfitable(recipeID, kind)
    local profit = GetProfit(recipeID, kind)
    return profit ~= nil and profit > PROFIT_THRESHOLD
end

-- White at zero, blending toward bright green for profit and red for loss.
-- `posMax` / `negMax` are the displayed extremes; when omitted the scale falls
-- back to the 5g clamp. The most profitable listed craft is always full green
-- and the least profitable full red, unless the extreme exceeds 5g (then 5g is
-- the endpoint so huge outliers don't wash out the rest of the list).
local function ProfitColor(profit, posMax, negMax)
    local span = profit >= 0 and (posMax or PROFIT_SCALE_MAX)
        or (negMax or PROFIT_SCALE_MAX)
    if not span or span <= 0 then
        span = PROFIT_SCALE_MAX
    elseif span > PROFIT_SCALE_MAX then
        span = PROFIT_SCALE_MAX
    end
    local t = math.min(math.abs(profit) / span, 1)
    local target = profit >= 0 and PROFIT_COLOR or LOSS_COLOR
    return WHITE.r + (target.r - WHITE.r) * t,
        WHITE.g + (target.g - WHITE.g) * t,
        WHITE.b + (target.b - WHITE.b) * t
end

-- Endpoints for the list currently being painted, filled by UpdateScale.
local scalePos, scaleNeg = PROFIT_SCALE_MAX, PROFIT_SCALE_MAX

local function Invalidate()
    profitCache = {}
end

-- Recipe list access ----------------------------------------------------------

local function RecipeList()
    local frame = _G.ProfessionsFrame
    local page = frame and frame.CraftingPage
    return page and page.RecipeList
end

local function ScrollBox()
    local list = RecipeList()
    return list and list.ScrollBox
end

local function NodeData(node)
    if not node then
        return nil
    end
    if node.GetData then
        return node:GetData()
    end
    return node.data
end

local function RowRecipeID(row)
    if not row then
        return nil
    end
    local node = row.GetElementData and row:GetElementData()
    local data = NodeData(node)
    local info = data and data.recipeInfo
    return info and info.recipeID
end

-- Profit range of the recipes currently listed ----------------------------------

local function NodeChildren(node)
    if not (node and node.GetNodes) then
        return nil
    end
    local ok, children = pcall(node.GetNodes, node)
    if ok and type(children) == "table" then
        return children
    end
    return nil
end

-- Walk the list's data provider (read-only) for the most positive / negative
-- profit among the listed recipes. Returns nil when the provider can't be read.
local function ProviderProfitRange(box)
    local provider = box and box.GetDataProvider and box:GetDataProvider()
    if not (provider and provider.GetRootNode) then
        return nil
    end
    local ok, root = pcall(provider.GetRootNode, provider)
    if not ok or not root then
        return nil
    end
    local found, pos, neg = false, 0, 0
    local function walk(node)
        local data = NodeData(node)
        local info = data and data.recipeInfo
        local id = info and info.recipeID
        if id then
            found = true
            local profit = GetProfit(id, mode)
            if profit then
                if profit > pos then
                    pos = profit
                end
                if profit < neg then
                    neg = profit
                end
            end
        end
        for _, child in ipairs(NodeChildren(node) or {}) do
            walk(child)
        end
    end
    for _, top in ipairs(NodeChildren(root) or {}) do
        walk(top)
    end
    if found then
        return pos, neg
    end
    return nil
end

-- Update the gradient endpoints: best listed craft (capped at 5g) at full
-- green, worst at full red. Falls back to the realized rows when the provider
-- isn't readable.
local function UpdateScale(box)
    local pos, neg = ProviderProfitRange(box)
    if not pos then
        pos, neg = 0, 0
        if box and box.ForEachFrame then
            box:ForEachFrame(function(row)
                local profit = GetProfit(RowRecipeID(row), mode)
                if profit then
                    if profit > pos then
                        pos = profit
                    end
                    if profit < neg then
                        neg = profit
                    end
                end
            end)
        end
    end
    scalePos = pos > 0 and math.min(pos, PROFIT_SCALE_MAX) or PROFIT_SCALE_MAX
    scaleNeg = neg < 0 and math.min(-neg, PROFIT_SCALE_MAX) or PROFIT_SCALE_MAX
end

-- Highlight -------------------------------------------------------------------

local tinted = setmetatable({}, { __mode = "k" })
local originalColor = setmetatable({}, { __mode = "k" })

local function SetLabelColor(row, r, g, b)
    local label = row.Label
    if label and label.SetVertexColor then
        label:SetVertexColor(r, g, b)
    end
end

local function RestoreLabel(row)
    local orig = originalColor[row]
    originalColor[row] = nil
    if orig then
        SetLabelColor(row, orig[1], orig[2], orig[3])
    else
        SetLabelColor(row, 1, 1, 1)
    end
end

local function Paint(row)
    if not enabled or not row or not row.Label then
        return
    end
    local profit = mode ~= "none" and GetProfit(RowRecipeID(row), mode) or nil
    if profit ~= nil then
        if not tinted[row] then
            local label = row.Label
            if label.GetVertexColor then
                local r, g, b = label:GetVertexColor()
                originalColor[row] = { r, g, b }
            end
            tinted[row] = true
        end
        SetLabelColor(row, ProfitColor(profit, scalePos, scaleNeg))
    elseif tinted[row] then
        tinted[row] = nil
        RestoreLabel(row)
    end
end

-- Called after Blizzard's Init / OnLeave has just set the row's own color.
-- Forget the cached color first: a recycled row may still carry the color of
-- the recipe it showed before, and restoring that would overwrite the fresh
-- color Blizzard just applied.
local function RepaintRow(row)
    tinted[row] = nil
    originalColor[row] = nil
    Paint(row)
end

local function RepaintAll(box)
    if not enabled then
        return
    end
    box = box or ScrollBox()
    if not box then
        return
    end
    if mode ~= "none" then
        UpdateScale(box)
    end
    if box.ForEachFrame then
        box:ForEachFrame(function(row) Paint(row) end)
    end
end

local function ClearTint()
    for row in pairs(tinted) do
        tinted[row] = nil
        RestoreLabel(row)
    end
end

-- Hooking ---------------------------------------------------------------------

local rowHooked = setmetatable({}, { __mode = "k" })
local mixinHooked = false

local lastClickKey
local lastClickAt = 0
local MAX_CLICK_RETRIES = 3
local CLICK_RETRY_DELAY = 0.15

local RecipeRowClicked

local function ScheduleRecipeRetry(row, recipeID, attempt, delay)
    if attempt >= MAX_CLICK_RETRIES or not (C_Timer and C_Timer.After) then
        return
    end
    C_Timer.After(delay, function()
        RecipeRowClicked(row, recipeID, attempt + 1)
    end)
end

function RecipeRowClicked(row, recipeID, attempt)
    attempt = attempt or 1
    recipeID = recipeID or RowRecipeID(row)
    if not recipeID then
        -- A recycled row can be clicked just before Blizzard restores its data.
        ScheduleRecipeRetry(row, nil, attempt, CLICK_RETRY_DELAY)
        return
    end
    local module = MU.ProfitableCrafts
    local handler = module and module.onRecipeClick
    if not handler then
        return
    end

    local itemID = GetOutputItemID(recipeID)
    local now = (GetTime and GetTime()) or 0
    local key = tostring(recipeID) .. ":" .. tostring(itemID)
    -- Duplicated row/mixin hooks can fire for one physical click; collapse
    -- those into one Auction Search open.
    if key == lastClickKey and now - lastClickAt < 0.1 then
        return
    end
    lastClickKey = key
    lastClickAt = now

    local ok, opened = pcall(handler, recipeID, itemID)

    if not itemID or not ok or not opened then
        -- The first click can arrive before the selected recipe's schematic,
        -- output item, cached item data, or Auctionator index is ready. Retry
        -- the same recipe instead of requiring a second click.
        ScheduleRecipeRetry(row, recipeID, attempt, CLICK_RETRY_DELAY)
    end
end

-- Run after Blizzard has finished its own OnClick. Opening KwaLite from inside
-- the recipe row's click handler can fire Blizzard profession layout updates
-- before its crafting transaction has been rebuilt.
local function QueueRecipeRowClicked(row)
    local recipeID = RowRecipeID(row)
    if C_Timer and C_Timer.After then
        C_Timer.After(0.05, function() RecipeRowClicked(row, recipeID, 1) end)
    else
        RecipeRowClicked(row, recipeID, 1)
    end
end

local function HookClick(row)
    if not row then
        return
    end
    if row.HookScript then
        pcall(row.HookScript, row, "OnClick", function(self) QueueRecipeRowClicked(self) end)
    end
    if type(row.OnClick) == "function" then
        pcall(hooksecurefunc, row, "OnClick", function(...) QueueRecipeRowClicked(row) end)
    end
end

local function HookRow(row, mixin)
    if not row then
        return
    end
    -- Re-add click hooks on every re-init; Blizzard may replace the frame
    -- script when a row is recycled. `lastClick*` prevents duplicate opens.
    HookClick(row)
    if rowHooked[row] then
        return
    end
    rowHooked[row] = true
    if row.Init and (not mixin or row.Init ~= mixin.Init) then
        hooksecurefunc(row, "Init", function(self) RepaintRow(self) end)
    end
    if row.OnLeave and (not mixin or row.OnLeave ~= mixin.OnLeave) then
        hooksecurefunc(row, "OnLeave", function(self) RepaintRow(self) end)
    end
end

local function HookRows(box)
    local mixin = _G.ProfessionsRecipeListRecipeMixin
    if mixin and not mixinHooked then
        mixinHooked = true
        if mixin.Init then
            hooksecurefunc(mixin, "Init", function(self)
                RepaintRow(self)
                HookRow(self, mixin)
            end)
        end
        if mixin.OnLeave then
            hooksecurefunc(mixin, "OnLeave", function(self) RepaintRow(self) end)
        end
        if type(mixin.OnClick) == "function" then
            pcall(hooksecurefunc, mixin, "OnClick", function(self) QueueRecipeRowClicked(self) end)
        end
    end
    if box and box.ForEachFrame then
        box:ForEachFrame(function(row) HookRow(row, mixin) end)
    end
end

local CreateButton

local function EnsureHooked()
    local box = ScrollBox()
    if not box then
        return
    end
    HookRows(box)
    CreateButton(RecipeList())
end

-- UI button -------------------------------------------------------------------

-- One font for normal/hover/disabled so the label never grows on mouseover and
-- never gets squeezed; keep it clear of the right-edge arrow/cap.
local BUTTON_FONT = "GameFontNormalSmall"
local BUTTON_RIGHT_PAD = 24 -- space for the template's right cap / arrow

local function HideArrow(b)
    local names = { "Arrow", "DropDownArrow", "ArrowButton", "RightArrow", "DownArrow", "ArrowDown" }
    for _, name in ipairs(names) do
        local part = b[name]
        if part and part.Hide then
            part:Hide()
        end
    end
    if b.GetRegions then
        for _, region in ipairs({ b:GetRegions() }) do
            local n = region.GetName and region:GetName()
            if n and n:lower():find("arrow", 1, true) and region.Hide then
                region:Hide()
            end
        end
    end
    if b.GetChildren then
        for _, child in ipairs({ b:GetChildren() }) do
            local n = child.GetName and child:GetName()
            if n and n:lower():find("arrow", 1, true) and child.Hide then
                child:Hide()
            end
        end
    end
end

local function SetButtonFont(b)
    if b.SetNormalFontObject then
        b:SetNormalFontObject(BUTTON_FONT)
    end
    if b.SetHighlightFontObject then
        b:SetHighlightFontObject(BUTTON_FONT)
    end
    if b.SetDisabledFontObject then
        b:SetDisabledFontObject(BUTTON_FONT)
    end
end

local function FitButton(b)
    b:SetText(MODE_LABEL[mode])
    local label = b.GetFontString and b:GetFontString()
    local textWidth = label and label.GetStringWidth and label:GetStringWidth() or 80
    b:SetWidth(math.max(120, math.ceil(textWidth) + 16 + BUTTON_RIGHT_PAD))
    if b.SetTextInsets then
        pcall(b.SetTextInsets, b, 8, BUTTON_RIGHT_PAD, 0, 0)
    end
end

CreateButton = function(list)
    if button or not list then
        return
    end
    local ok, frame = pcall(
        CreateFrame, "Button", "KwaProfitableCraftsToggle", list, "UIPanelButtonTemplate"
    )
    if not ok or not frame then
        frame = CreateFrame("Button", "KwaProfitableCraftsToggle", list)
    end
    button = frame
    button:SetHeight(22)
    button:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", -4, 4)
    if list.GetFrameLevel then
        button:SetFrameLevel((list:GetFrameLevel() or 0) + 30)
    end
    SetButtonFont(button)
    HideArrow(button)
    FitButton(button)
    button:SetShown(enabled)
    button:SetScript("OnClick", function() CycleMode() end)
end

local function UpdateButton()
    if button then
        SetButtonFont(button)
        FitButton(button)
    end
end

-- Events ----------------------------------------------------------------------
-- Event storms are coalesced into one deferred refresh per frame; in off mode
-- refresh is a cheap no-op; nothing re-enters Blizzard (hooksecurefunc, no
-- SetDataProvider, no item-load requests).

local Refresh
local scheduled = false

local function runRefresh()
    scheduled = false
    pcall(function()
        EnsureHooked()
        if not enabled or mode == "none" then
            return
        end
        Invalidate()
        RepaintAll()
    end)
end

Refresh = function()
    if scheduled then
        return
    end
    scheduled = true
    if C_Timer and C_Timer.After then
        C_Timer.After(0, runRefresh)
    else
        runRefresh()
    end
end

local function RepaintOnly()
    EnsureHooked()
    if enabled and mode ~= "none" then
        Invalidate()
        RepaintAll()
    end
end

-- Mode ------------------------------------------------------------------------

function CycleMode() -- global for the button; safe no-op if called early
    if not enabled then
        return
    end
    local index = 1
    for i, name in ipairs(MODES) do
        if name == mode then
            index = i
            break
        end
    end
    mode = MODES[(index % #MODES) + 1]
    if mode == "none" then
        ClearTint()
    end
    UpdateButton()
    Invalidate()
    EnsureHooked()
    Refresh()
end

-- Events ----------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("TRADE_SKILL_SHOW")
eventFrame:RegisterEvent("TRADE_SKILL_LIST_UPDATE")
pcall(eventFrame.RegisterEvent, eventFrame, "GET_ITEM_INFO_RECEIVED")
pcall(eventFrame.RegisterEvent, eventFrame, "ITEM_DATA_LOAD_RESULT")
eventFrame:RegisterEvent("MERCHANT_SHOW")
eventFrame:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_SHOW")

eventFrame:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "ADDON_LOADED" then
        if arg1 == "Blizzard_Professions" or arg1 == "Auctionator" then
            Refresh()
        end
        return
    end
    if event == "TRADE_SKILL_LIST_UPDATE" then
        RepaintOnly()
        return
    end
    if event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
        if not (Enum and Enum.PlayerInteractionType)
            or arg1 == Enum.PlayerInteractionType.Merchant then
            if C_Timer and C_Timer.After then
                C_Timer.After(1, Refresh)
            else
                Refresh()
            end
        end
        return
    end
    if event == "MERCHANT_SHOW" then
        -- Auctionator caches vendor buy prices asynchronously.
        if C_Timer and C_Timer.After then
            C_Timer.After(1, Refresh)
        else
            Refresh()
        end
        return
    end
    -- PLAYER_LOGIN, TRADE_SKILL_SHOW, GET_ITEM_INFO_RECEIVED, ITEM_DATA_LOAD_RESULT
    Refresh()
end)

-- /kwaprofit diagnostic: print the profit breakdown for the selected recipe.
local function SelectedRecipeID()
    local frame = _G.ProfessionsFrame
    local page = frame and frame.CraftingPage
    local form = page and page.SchematicForm
    local info = form and form.GetRecipeInfo and form:GetRecipeInfo()
    return info and info.recipeID
end

local function PrintBreakdown()
    local function out(msg)
        if _G.DEFAULT_CHAT_FRAME then
            _G.DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffKwaProfit|r " .. tostring(msg))
        else
            print("KwaProfit " .. tostring(msg))
        end
    end
    local recipeID = SelectedRecipeID()
    out("mode=" .. mode .. " Auctionator=" .. tostring(Auctionator ~= nil)
        .. " APIv1=" .. tostring(AuctionatorV1() ~= nil))
    if not recipeID then
        out("no selected recipe")
        return
    end
    local outputItemID, schematic = GetOutputItemID(recipeID)
    local info = GetRecipeInfo(recipeID)
    local sellPrice = outputItemID and GetSellPrice(outputItemID) or nil
    local cost = ReagentCost(schematic or GetSchematic(recipeID))
    local profit = VendorProfit(recipeID)
    out(string.format(
        "recipeID=%s name=%s learned=%s",
        tostring(recipeID), tostring(info and info.name), tostring(info and info.learned)))
    out(string.format(
        "outputItemID=%s sellPrice=%s qtyMin=%s",
        tostring(outputItemID), tostring(sellPrice),
        tostring(schematic and schematic.quantityMin)))
    local auctionProfit = AuctionProfit(recipeID)
    out(string.format(
        "reagentSlots=%s reagentCost=%s vendorProfit=%s auctionProfit=%s",
        tostring(schematic and schematic.reagentSlotSchematics
            and #schematic.reagentSlotSchematics or 0),
        tostring(cost), tostring(profit), tostring(auctionProfit)))
    out(string.format("profitable(vendor)=%s profitable(auction)=%s",
        tostring(IsProfitable(recipeID, "vendor")),
        tostring(IsProfitable(recipeID, "auction"))))
end

_G.SLASH_KWAPROFIT1 = "/kwaprofit"
_G.SLASH_KWAMISCPROFIT1 = "/kwamiscprofit"
_G.SlashCmdList = _G.SlashCmdList or {}
_G.SlashCmdList["KWAPROFIT"] = function() pcall(PrintBreakdown) end
_G.SlashCmdList["KWAMISCPROFIT"] = function() pcall(PrintBreakdown) end

local function SetEnabled(state)
    state = state and true or false
    if enabled == state then
        return
    end
    enabled = state
    if enabled then
        if button then button:Show() end
        UpdateButton()
    else
        ClearTint()
        if button then button:Hide() end
    end
    Invalidate()
    EnsureHooked()
    Refresh()
end

-- Public API. `onRecipeClick(recipeID, itemID)` is set by KwaMiscUtilities to
-- open the crafted item in Auction Search.
MU.ProfitableCrafts = {
    VendorProfit = VendorProfit,
    AuctionProfit = AuctionProfit,
    CraftProfit = CraftProfit,
    GetProfit = GetProfit,
    IsProfitable = IsProfitable,
    ProfitColor = ProfitColor,
    ReagentCost = ReagentCost,
    GetOutputItemID = GetOutputItemID,
    GetSellPrice = GetSellPrice,
    SetEnabled = SetEnabled,
    IsEnabled = function() return enabled end,
    CycleMode = function() CycleMode() end,
    GetMode = function() return mode end,
    RepaintAll = RepaintAll,
    PROFIT_THRESHOLD = PROFIT_THRESHOLD,
}

Refresh()
