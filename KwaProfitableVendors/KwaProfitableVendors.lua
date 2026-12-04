local addonName, PV = ...

-- Profitable Vendors: remembers every item seen on a vendor, then ranks those
-- items by the gap between the vendor's buy price and Auctionator's auction
-- value.
--
--   profit = auction value - cheapest known vendor buy price
--
-- Vendor stock and the vendor's zone/coordinates are recorded whenever a
-- merchant window opens. Auctionator is optional for logging (the vendor list
-- still works), but auction prices and therefore profits need it.
--
-- Right-clicking an item row offers a /way waypoint to the vendor. AzerothGPS
-- is used directly when it exposes its API; otherwise the normal /way command
-- (AzerothGPS or TomTom) is run, with the game's own user waypoint as a final
-- fallback.

if not (KwaLite and KwaLite.RegisterAddon and KwaLite.Util) then
    return
end

local Util = KwaLite.Util

local ADDON_ID = "KwaProfitableVendors"
local ADDON_LABEL = "Profitable Vendors"
local DB_VERSION = 1
local SEARCH_DEBOUNCE = 0.15
local REFRESH_MIN_INTERVAL = 0.2
local ROW_HEIGHT = 34
local PROFIT_WIDTH = 86
local SCAN_DELAY = 0.25
local SCAN_THROTTLE = 2
local DEFAULT_ICON = Util.DEFAULT_ICON
local DEFAULT_PRICE_DAYS = 7
local PRICE_BASES = {
    { days = 0, label = "Latest" },
    { days = 1, label = "1 day" },
    { days = 3, label = "3 days" },
    { days = 7, label = "7 days" },
    { days = 14, label = "14 days" },
    { days = 21, label = "21 days" },
}

local panel
local searchFrame
local searchBox
local searchPlaceholder
local UpdatePlaceholder
local onlyProfitableCheck
local onlyProfitableLabel
local priceButton
local statusLabel
local scroll
local content

local rowPool
local requestedItems = {}
local priceCache = {}
local lastRefresh = 0
local refreshScheduled = false
local searchToken = 0
local scanScheduled = false
local lastScan = 0
local registeredAuctionator = false
local lastScrollQuery

local function Print(message)
    local text = "|cff66ccff" .. ADDON_LABEL .. ":|r " .. tostring(message)
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        DEFAULT_CHAT_FRAME:AddMessage(text)
    else
        print(text)
    end
end

local function Now()
    if type(time) == "function" then
        return time()
    end
    return (GetTime and GetTime()) or 0
end

local function IsPriceDays(days)
    for _, basis in ipairs(PRICE_BASES) do
        if basis.days == days then return true end
    end
    return false
end

local function EnsureDB()
    if type(KwaProfitableVendorsDB) ~= "table" then
        KwaProfitableVendorsDB = {}
    end
    local db = KwaProfitableVendorsDB
    if type(db.vendors) ~= "table" then db.vendors = {} end
    if type(db.items) ~= "table" then db.items = {} end
    if db.version ~= DB_VERSION then
        db.version = DB_VERSION
    end
    if type(db.onlyProfitable) ~= "boolean" then
        db.onlyProfitable = true
    end
    if not IsPriceDays(db.priceDays) then
        db.priceDays = DEFAULT_PRICE_DAYS
    end
    return db
end

local function NormalizeIcon(icon)
    return Util.NormalizeIcon(icon) or DEFAULT_ICON
end

local function RequestItemData(itemID)
    if type(itemID) ~= "number" or requestedItems[itemID] then return end
    requestedItems[itemID] = true
    Util.RequestItemData(itemID)
end

-- Fill in the cached item metadata (name/quality/link/icon) from the client.
-- Merchant names are kept separately as a fallback so the list is readable
-- before the client has loaded the full item data.
local function EnsureItemMeta(itemID)
    if type(itemID) ~= "number" then return nil end
    local db = EnsureDB()
    local meta = db.items[itemID]
    if type(meta) ~= "table" then
        meta = {}
        db.items[itemID] = meta
    end
    Util.UpdateItemMeta(itemID, meta)
    if not meta.name then
        RequestItemData(itemID)
    end
    return meta
end

local function ItemDisplayName(itemID, meta)
    if meta then
        if type(meta.name) == "string" and meta.name ~= "" then return meta.name end
        if type(meta.fallbackName) == "string" and meta.fallbackName ~= "" then
            return meta.fallbackName
        end
    end
    return "Item " .. tostring(itemID)
end

local function ItemDisplayIcon(meta)
    if meta then
        return NormalizeIcon(meta.icon or meta.fallbackIcon)
    end
    return DEFAULT_ICON
end

local function AuctionatorAPI()
    return Auctionator and Auctionator.API and Auctionator.API.v1
end

-- Cached Auctionator price stats. A false cache entry means "asked and there
-- is no price", so repeated refreshes do not keep hitting the API.
local function AuctionStats(itemID)
    local cached = priceCache[itemID]
    if cached ~= nil then
        return cached or nil
    end

    local stats = Util.GetAuctionPriceStats(itemID, EnsureDB().priceDays)
    if not stats then
        -- Fall back to the public API if the internal price DB is not exposed.
        local api = AuctionatorAPI()
        if api and type(api.GetAuctionPriceByItemID) == "function" then
            local ok, value = pcall(api.GetAuctionPriceByItemID, ADDON_ID, itemID)
            value = ok and tonumber(value) or nil
            if value and value > 0 then
                stats = { latest = value, sampleDays = 0 }
            end
        end
    end

    priceCache[itemID] = stats or false
    return stats
end

-- The price the profit column uses: latest scan, or the daily average when a
-- history window is selected. Falls back to the other when one is missing.
local function PriceFromStats(stats)
    if not stats then return nil end
    local days = EnsureDB().priceDays
    local price
    if days > 0 then
        price = stats.mean or stats.latest
    else
        price = stats.latest or stats.mean
    end
    if price and price > 0 then return price end
    return nil
end

local function PriceBasisLabel(days)
    if type(days) ~= "number" or days <= 0 then return "Latest scan" end
    return string.format("%d-day average", days)
end

local function PriceButtonText()
    local days = EnsureDB().priceDays
    if days <= 0 then return "Price: Latest" end
    return string.format("Price: %dd avg", days)
end

local function RegisterAuctionator()
    if registeredAuctionator then return end
    local api = AuctionatorAPI()
    if not (api and type(api.RegisterForDBUpdate) == "function") then return end

    local ok = pcall(api.RegisterForDBUpdate, ADDON_ID, function()
        priceCache = {}
        if panel and panel:IsShown() then
            if PV.Refresh then PV.Refresh() end
        end
    end)
    if ok then registeredAuctionator = true end
end

-- Vendor location ------------------------------------------------------------

local function PlayerLocation()
    local mapID
    if C_Map and C_Map.GetBestMapForUnit then
        local ok, value = pcall(C_Map.GetBestMapForUnit, "player")
        if ok then mapID = tonumber(value) end
    end

    local zone
    if mapID and C_Map and C_Map.GetMapInfo then
        local ok, info = pcall(C_Map.GetMapInfo, mapID)
        if ok and type(info) == "table" then zone = info.name end
    end
    if (not zone or zone == "") and type(GetZoneText) == "function" then
        zone = GetZoneText()
    end

    local x, y
    if mapID and C_Map and C_Map.GetPlayerMapPosition then
        local ok, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
        if ok and pos then
            local gotX, px = pcall(function() return pos.x end)
            local gotY, py = pcall(function() return pos.y end)
            if gotX and gotY and type(px) == "number" and type(py) == "number" then
                x, y = px, py
            elseif type(pos) == "table" and type(pos.GetXY) == "function" then
                local got, gx, gy = pcall(pos.GetXY, pos)
                if got then x, y = gx, gy end
            end
        end
    end
    if not x and type(GetPlayerMapPosition) == "function" then
        local ok, px, py = pcall(GetPlayerMapPosition, "player")
        if ok then x, y = px, py end
    end

    if type(x) ~= "number" or type(y) ~= "number" or (x == 0 and y == 0) then
        x, y = nil, nil
    end
    return { mapID = mapID, zone = zone, x = x, y = y }
end

local function NpcIDFromGUID(guid)
    if type(guid) ~= "string" then return nil end
    local id = guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)")
    if id then return tonumber(id) end
    if type(strsplit) ~= "function" then return nil end
    local _, _, _, _, _, tail = strsplit("-", guid)
    return tonumber(tail)
end

local function MerchantIdentity()
    local guid = UnitGUID and UnitGUID("npc")
    local name = UnitName and UnitName("npc")
    if not guid then
        guid = UnitGUID and UnitGUID("target")
        name = UnitName and UnitName("target")
    end
    if type(name) ~= "string" or name == "" then
        local npcID = NpcIDFromGUID(guid)
        name = npcID and ("Vendor " .. tostring(npcID)) or "Vendor"
    end
    return name, guid, NpcIDFromGUID(guid)
end

local function HasExtendedCost(value)
    if value == true then return true end
    return type(value) == "number" and value > 0
end

-- The client exposes the merchant list either through the legacy globals or the
-- newer C_MerchantFrame table. Normalize both to the same fields.
local function MerchantItemInfo(index)
    local fn = _G.GetMerchantItemInfo
    if type(fn) == "function" then
        local ok, name, texture, price, stack, available, _, _, extended = pcall(fn, index)
        if ok then
            return name, texture, price, stack, available, extended
        end
    end

    local api = _G.C_MerchantFrame
    if api and type(api.GetItemInfo) == "function" then
        local ok, info = pcall(api.GetItemInfo, index)
        if ok and type(info) == "table" then
            return info.name, info.texture, info.price,
                (info.stack or info.stackCount), info.numAvailable,
                (info.hasExtendedCost or info.extendedCost)
        end
    end
    return nil
end

local function ScanMerchant()
    local getCount = _G.GetMerchantNumItems
    local count = type(getCount) == "function" and tonumber(getCount()) or 0
    if not count or count <= 0 then return end

    local getID = _G.GetMerchantItemID
    local getLink = _G.GetMerchantItemLink
    local name, guid, npcID = MerchantIdentity()
    local location = PlayerLocation()
    local zone = location.zone or "Unknown"

    local db = EnsureDB()
    local key = tostring(npcID or guid or name) .. "|" .. tostring(zone)
    local vendor = db.vendors[key]
    if type(vendor) ~= "table" then
        vendor = {}
        db.vendors[key] = vendor
    end
    if type(vendor.items) ~= "table" then vendor.items = {} end

    vendor.name = name
    vendor.guid = guid
    vendor.npcID = npcID
    vendor.zone = zone
    vendor.lastSeen = Now()
    if location.mapID then vendor.mapID = location.mapID end
    if location.x and location.y then
        vendor.x, vendor.y = location.x, location.y
    end

    for index = 1, count do
        local itemID = type(getID) == "function" and tonumber(getID(index)) or nil
        if not itemID or itemID <= 0 then
            local link = type(getLink) == "function" and getLink(index) or nil
            if type(link) == "string" then
                itemID = tonumber(link:match("item:(%d+)"))
            end
        end

        if itemID and itemID > 0 then
            local itemName, texture, price, stack, available, extended =
                MerchantItemInfo(index)

            -- Token/currency purchases cannot be compared with a gold vendor
            -- price, so they are not part of the profit list.
            if not HasExtendedCost(extended) then
                price = tonumber(price) or 0
                stack = tonumber(stack) or 1
                if stack < 1 then stack = 1 end

                vendor.items[itemID] = {
                    price = price / stack,
                    stack = stack,
                    available = tonumber(available),
                    seen = Now(),
                }

                local meta = db.items[itemID]
                if type(meta) ~= "table" then
                    meta = {}
                    db.items[itemID] = meta
                end
                if type(itemName) == "string" and itemName ~= "" then
                    meta.fallbackName = itemName
                end
                if texture ~= nil then
                    meta.fallbackIcon = texture
                end
            end
        end
    end
end

local function ScheduleScan(delay)
    if scanScheduled then return end
    local now = Now()
    local wait = delay or SCAN_DELAY
    if now - lastScan < SCAN_THROTTLE then
        wait = math.max(wait, SCAN_THROTTLE - (now - lastScan))
    end

    local function run()
        scanScheduled = false
        lastScan = Now()
        pcall(ScanMerchant)
        if panel and panel:IsShown() and PV.Refresh then
            PV.Refresh()
        end
    end

    scanScheduled = true
    if C_Timer and C_Timer.After then
        C_Timer.After(wait, run)
    else
        run()
    end
end

-- List building ---------------------------------------------------------------

local function SplitQuery(query)
    local terms = {}
    for term in (query or ""):lower():gmatch("%S+") do
        terms[#terms + 1] = term
    end
    return terms
end

local function MatchesTerms(haystack, terms)
    for index = 1, #terms do
        if not haystack:find(terms[index], 1, true) then
            return false
        end
    end
    return true
end

local function AddVendorToList(list, vendor, price)
    list[#list + 1] = { vendor = vendor, price = price }
end

local function BuildEntries(query, onlyProfitable)
    local db = EnsureDB()
    local terms = SplitQuery(query)
    local bestByItem = {}
    local vendorsByItem = {}

    for _, vendor in pairs(db.vendors) do
        if type(vendor) == "table" and type(vendor.items) == "table" then
            for itemID, record in pairs(vendor.items) do
                local price = type(record) == "table" and tonumber(record.price) or nil
                if type(itemID) == "number" and price then
                    local vendors = vendorsByItem[itemID]
                    if not vendors then
                        vendors = {}
                        vendorsByItem[itemID] = vendors
                    end
                    AddVendorToList(vendors, vendor, price)

                    local best = bestByItem[itemID]
                    if not best or price < best.price then
                        bestByItem[itemID] = { vendor = vendor, price = price }
                    end
                end
            end
        end
    end

    local entries = {}
    for itemID, best in pairs(bestByItem) do
        local stats = AuctionStats(itemID)
        local auctionPrice = PriceFromStats(stats)
        if auctionPrice then
            local profit = auctionPrice - best.price
            if not onlyProfitable or profit > 0 then
                local meta = EnsureItemMeta(itemID)
                local itemName = ItemDisplayName(itemID, meta)
                local vendors = vendorsByItem[itemID] or {}
                table.sort(vendors, function(a, b)
                    if a.price ~= b.price then return a.price < b.price end
                    local aName = (a.vendor and a.vendor.name) or ""
                    local bName = (b.vendor and b.vendor.name) or ""
                    return aName < bName
                end)

                local haystack = itemName:lower() .. " " .. tostring(itemID)
                for _, entry in ipairs(vendors) do
                    local vendor = entry.vendor
                    if vendor then
                        haystack = haystack .. " "
                            .. tostring(vendor.name or ""):lower() .. " "
                            .. tostring(vendor.zone or ""):lower()
                    end
                end

                if #terms == 0 or MatchesTerms(haystack, terms) then
                    entries[#entries + 1] = {
                        itemID = itemID,
                        meta = meta,
                        itemName = itemName,
                        bestVendor = best.vendor,
                        vendorPrice = best.price,
                        auctionPrice = auctionPrice,
                        auctionStats = stats,
                        profit = profit,
                        vendors = vendors,
                    }
                end
            end
        end
    end

    table.sort(entries, function(a, b)
        if a.profit ~= b.profit then return a.profit > b.profit end
        local aName = a.itemName:lower()
        local bName = b.itemName:lower()
        if aName ~= bName then return aName < bName end
        return a.itemID < b.itemID
    end)

    return entries
end

local function CountVendorsAndItems()
    local db = EnsureDB()
    local vendors, items = 0, 0
    for _, vendor in pairs(db.vendors) do
        if type(vendor) == "table" and type(vendor.items) == "table" then
            vendors = vendors + 1
            for itemID in pairs(vendor.items) do
                if type(itemID) == "number" then items = items + 1 end
            end
        end
    end
    return vendors, items
end

-- Waypoints -------------------------------------------------------------------

local function HasWaypointLocation(vendor)
    return vendor
        and type(vendor.mapID) == "number" and vendor.mapID > 0
        and type(vendor.x) == "number"
        and type(vendor.y) == "number"
end

local function FormatCoords(x, y)
    if type(x) ~= "number" or type(y) ~= "number" then return nil end
    return string.format("%.1f, %.1f", x * 100, y * 100)
end

local function CleanWaypointText(text)
    text = tostring(text or "Vendor")
    text = text:gsub("[%c|]", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then text = "Vendor" end
    return text
end

local function WaypointCommand(mapID, x, y, label)
    return string.format("#%d %.1f %.1f %s",
        mapID, x * 100, y * 100, CleanWaypointText(label))
end

local function FindWaySlash()
    local commands = _G.SlashCmdList
    if type(commands) ~= "table" then return nil end
    for key, handler in pairs(commands) do
        if type(handler) == "function" then
            for index = 1, 9 do
                local command = _G["SLASH_" .. key .. index]
                if not command then break end
                if type(command) == "string" and command:lower() == "/way" then
                    return handler, key
                end
            end
        end
    end
    return nil
end

local function RunWayCommand(mapID, x, y, label, zone)
    local handler, key = FindWaySlash()
    if not handler then return false end

    -- AzerothGPS understands "#mapID x y text"; TomTom prefers a zone name.
    -- A zone name works for both when AzerothGPS is hooked onto TomTom's /way.
    if key ~= "AZEROTHGPSWAY" and type(zone) == "string" and zone ~= ""
        and zone ~= "Unknown" then
        local named = string.format("%s %.1f %.1f %s",
            zone, x * 100, y * 100, CleanWaypointText(label))
        if pcall(handler, named) then return true end
    end

    if pcall(handler, WaypointCommand(mapID, x, y, label)) then return true end

    local currentMap = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if currentMap == mapID then
        local stripped = string.format("%.1f %.1f %s", x * 100, y * 100, CleanWaypointText(label))
        if pcall(handler, stripped) then return true end
    end
    return false
end

local function SetVendorWaypoint(vendor, label)
    if not HasWaypointLocation(vendor) then return false, "no coordinates" end

    -- The normal /way route stop (AzerothGPS or TomTom).
    if RunWayCommand(vendor.mapID, vendor.x, vendor.y, label, vendor.zone) then
        return true
    end

    -- AzerothGPS's public API uses map-relative 0..1 coordinates.
    local agps = _G.AzerothGPS
    if agps and type(agps.RouteToStops) == "function" then
        local ok, success = pcall(agps.RouteToStops, {
            {
                map = vendor.mapID,
                x = vendor.x,
                y = vendor.y,
                name = CleanWaypointText(label),
            },
        }, { fastest = false })
        if ok and success then return true end
    end

    -- The game's own waypoint, when no /way addon is installed.
    if C_Map and C_Map.SetUserWaypoint and _G.UiMapPoint
        and type(UiMapPoint.CreateFromCoordinates) == "function" then
        if not C_Map.CanSetUserWaypointOnMap
            or C_Map.CanSetUserWaypointOnMap(vendor.mapID) then
            local ok = pcall(C_Map.SetUserWaypoint,
                UiMapPoint.CreateFromCoordinates(vendor.mapID, vendor.x, vendor.y))
            if ok then return true end
        end
    end

    return false, "no waypoint addon"
end

local function SetWaypointForEntry(entry)
    local vendor = entry and entry.bestVendor
    local ok, reason = SetVendorWaypoint(vendor, entry and entry.itemName)
    if ok then
        local coords = vendor and FormatCoords(vendor.x, vendor.y)
        Print(string.format("Waypoint set: %s%s%s",
            tostring(vendor and vendor.name or "Vendor"),
            vendor and vendor.zone and (" (" .. vendor.zone .. ")") or "",
            coords and (" " .. coords) or ""))
    else
        Print("Could not set a waypoint: " .. tostring(reason or "unknown error"))
    end
end

local function OpenItemInAuctionSearch(itemID)
    local addon = KwaLite.GetAddon and KwaLite:GetAddon("KwaAuctionSearch")
    if not (addon and type(addon.OpenItem) == "function") then return false end

    if KwaLite.Show then pcall(KwaLite.Show, KwaLite) end
    if KwaLite.SelectAddon then
        pcall(KwaLite.SelectAddon, KwaLite, "KwaAuctionSearch")
    end
    local ok, shown = pcall(addon.OpenItem, itemID)
    return ok and shown
end

local function ShowItemMenu(entry)
    if not entry then return end
    local hasLocation = HasWaypointLocation(entry.bestVendor)
    local auctionAddon = KwaLite.GetAddon and KwaLite:GetAddon("KwaAuctionSearch")
    local canOpen = auctionAddon and type(auctionAddon.OpenItem) == "function"

    local menu = {
        {
            text = "Set /way waypoint",
            disabled = not hasLocation,
            onClick = function() SetWaypointForEntry(entry) end,
        },
        {
            text = "Open in Auction Search",
            disabled = not canOpen,
            onClick = function() OpenItemInAuctionSearch(entry.itemID) end,
        },
    }

    if KwaLite.ShowContextMenu then
        KwaLite:ShowContextMenu(menu)
    end
end

-- UI --------------------------------------------------------------------------

local function ProfitText(entry)
    local profit = entry.profit or 0
    local money = Util.FormatMoney(math.abs(profit), math.abs(profit) > 10000)
    if profit >= 0 then
        return "|cff4cff4c" .. money .. "|r"
    end
    return "|cffff5555" .. money .. "|r"
end

local function CreateItemRow()
    local row = Util.CreateItemRow(content, {
        height = ROW_HEIGHT,
        iconSize = 22,
        nameRightOffset = -PROFIT_WIDTH,
    })

    row.name:ClearAllPoints()
    row.name:SetPoint("TOPLEFT", row.icon, "RIGHT", 6, -2)
    row.name:SetPoint("TOPRIGHT", row, "RIGHT", -PROFIT_WIDTH, -2)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.vendorText = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.vendorText:SetPoint("TOPLEFT", row.name, "BOTTOMLEFT", 0, -1)
    row.vendorText:SetPoint("TOPRIGHT", row, "RIGHT", -PROFIT_WIDTH, 0)
    row.vendorText:SetJustifyH("LEFT")
    row.vendorText:SetWordWrap(false)

    row.profitText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.profitText:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.profitText:SetWidth(PROFIT_WIDTH)
    row.profitText:SetJustifyH("RIGHT")
    row.profitText:SetWordWrap(false)

    if row.RegisterForClicks then
        pcall(row.RegisterForClicks, row, "LeftButtonUp", "RightButtonUp")
    end

    row:SetScript("OnClick", function(self, button)
        if not self.entry then return end
        if button == "RightButton" then
            ShowItemMenu(self.entry)
        else
            OpenItemInAuctionSearch(self.entry.itemID)
        end
    end)

    row:SetScript("OnEnter", function(self)
        local entry = self.entry
        if not entry then return end

        local meta = entry.meta or EnsureItemMeta(entry.itemID)
        local shown = Util.ShowItemTooltip(self, entry.itemID,
            meta and meta.link, "ANCHOR_LEFT")
        if not shown then
            GameTooltip:AddLine(entry.itemName or ("Item " .. tostring(entry.itemID)), 1, 0.82, 0)
            GameTooltip:AddLine("Item ID: " .. tostring(entry.itemID), 1, 1, 1)
        end

        local days = EnsureDB().priceDays
        local stats = entry.auctionStats

        GameTooltip:AddLine(" ")
        GameTooltip:AddDoubleLine("Vendor buy price:", Util.FormatMoney(entry.vendorPrice),
            1, 1, 1, 1, 0.82, 0)
        GameTooltip:AddDoubleLine(
            days > 0 and ("Auction value (" .. PriceBasisLabel(days) .. "):") or "Auction value:",
            Util.FormatMoney(entry.auctionPrice),
            1, 1, 1, 0.45, 0.75, 1)
        if days > 0 and stats and stats.latest and stats.mean then
            GameTooltip:AddDoubleLine("Latest scan:",
                Util.FormatMoney(stats.latest), 1, 1, 1, 0.7, 0.7, 0.7)
            if stats.meanDays then
                GameTooltip:AddDoubleLine("History used:",
                    string.format("%d day%s", stats.meanDays,
                        stats.meanDays == 1 and "" or "s"),
                    1, 1, 1, 0.7, 0.7, 0.7)
            end
        end
        GameTooltip:AddDoubleLine("Profit:", ProfitText(entry):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""),
            1, 1, 1, entry.profit >= 0 and 0.3 or 1, entry.profit >= 0 and 1 or 0.33,
            entry.profit >= 0 and 0.3 or 0.33)

        local vendors = entry.vendors or {}
        if #vendors > 0 then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Sold by:", 1, 0.82, 0)
            local limit = math.min(#vendors, 8)
            for index = 1, limit do
                local vendorEntry = vendors[index]
                local vendor = vendorEntry.vendor
                local coords = vendor and FormatCoords(vendor.x, vendor.y)
                GameTooltip:AddDoubleLine(
                    vendor and vendor.name or "Vendor",
                    string.format("%s%s", vendor and vendor.zone or "Unknown",
                        coords and (" (" .. coords .. ")") or ""),
                    1, 1, 1, 0.75, 0.75, 0.75)
            end
            if #vendors > limit then
                GameTooltip:AddLine(string.format("...and %d more", #vendors - limit),
                    0.5, 0.5, 0.5)
            end
        end

        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Right-click for a /way waypoint.", 0.5, 0.5, 0.5)
        GameTooltip:Show()
    end)

    row:SetScript("OnLeave", function()
        Util.HideTooltip()
    end)

    return row
end

rowPool = Util.CreateRowPool(CreateItemRow)

local function UpdateContentWidth()
    Util.FitContentWidth(scroll, content, panel, 26, 220)
end

local function Refresh()
    if not content or not searchBox or not statusLabel then return end
    lastRefresh = Now()

    local query = searchBox:GetText() or ""
    local scrollY = 0
    if scroll and query == lastScrollQuery then
        scrollY = scroll:GetVerticalScroll() or 0
    end

    local db = EnsureDB()
    local entries = BuildEntries(query, db.onlyProfitable)
    local width = scroll and scroll:GetWidth() or 0
    if width < 50 then width = (panel and panel:GetWidth()) or 220 end
    content:SetWidth(math.max(100, width - 26))

    local y = 0
    for index, entry in ipairs(entries) do
        local row = rowPool:Get(index)
        row.entry = entry
        row.itemID = entry.itemID
        row.icon:SetTexture(ItemDisplayIcon(entry.meta))
        row.icon:Show()
        row.name:SetText(Util.ColorName(entry.itemName,
            entry.meta and entry.meta.quality or 1))

        local vendor = entry.bestVendor
        local coords = vendor and FormatCoords(vendor.x, vendor.y)
        local subtitle = vendor and vendor.name or "Vendor"
        if vendor and vendor.zone then subtitle = subtitle .. " - " .. vendor.zone end
        if coords then subtitle = subtitle .. " (" .. coords .. ")" end
        row.vendorText:SetText("|cff9d9d9d" .. subtitle .. "|r")
        row.profitText:SetText(ProfitText(entry))

        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
        row:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)
        row:Show()
        y = y + ROW_HEIGHT
    end

    rowPool:Trim(#entries, function(row)
        row.entry = nil
        row.itemID = nil
    end)

    content:SetHeight(math.max(y, 1))

    if priceButton then priceButton:SetText(PriceButtonText()) end

    local vendors, totalItems = CountVendorsAndItems()
    if #entries == 0 then
        if not (Auctionator and Auctionator.API and Auctionator.API.v1) then
            statusLabel:SetText("|cff9d9d9dNo auction prices - Auctionator is not loaded.|r")
        elseif vendors == 0 then
            statusLabel:SetText("|cff9d9d9dNo vendors logged yet. Open a merchant window.|r")
        else
            statusLabel:SetText("|cff9d9d9dNo items match this filter.|r")
        end
    else
        local days = db.priceDays
        statusLabel:SetFormattedText(
            "|cff9d9d9d%d item%s - %d vendor%s, %d listing%s - %s|r",
            #entries, #entries == 1 and "" or "s",
            vendors, vendors == 1 and "" or "s",
            totalItems, totalItems == 1 and "" or "s",
            days > 0 and (days .. "d avg") or "latest")
    end

    if scroll then
        local range = scroll:GetVerticalScrollRange() or 0
        scrollY = math.min(math.max(scrollY, 0), range)
        scroll:SetVerticalScroll(scrollY)
        lastScrollQuery = query
    end
end

PV.Refresh = Refresh

local function ScheduleRefresh()
    if refreshScheduled then return end
    local now = Now()
    local wait = REFRESH_MIN_INTERVAL - (now - lastRefresh)
    if wait <= 0 then
        Refresh()
        return
    end

    refreshScheduled = true
    if C_Timer and C_Timer.After then
        C_Timer.After(wait, function()
            refreshScheduled = false
            pcall(Refresh)
        end)
    else
        refreshScheduled = false
        Refresh()
    end
end

local function ScheduleSearch()
    searchToken = searchToken + 1
    local token = searchToken
    if C_Timer and C_Timer.After then
        C_Timer.After(SEARCH_DEBOUNCE, function()
            if token == searchToken then Refresh() end
        end)
    else
        Refresh()
    end
end

local function SetPriceDays(days)
    local db = EnsureDB()
    if db.priceDays == days then return end
    db.priceDays = days
    priceCache = {}
    if priceButton then priceButton:SetText(PriceButtonText()) end
    Refresh()
end

local function ShowPriceMenu()
    local current = EnsureDB().priceDays
    local menu = {}
    for _, basis in ipairs(PRICE_BASES) do
        local days = basis.days
        menu[#menu + 1] = {
            text = days <= 0 and "Latest scan" or (basis.label .. " average"),
            disabled = days == current,
            onClick = function() SetPriceDays(days) end,
        }
    end
    if KwaLite.ShowContextMenu then
        KwaLite:ShowContextMenu(menu)
    end
end

local function CreatePanel(parent)
    if panel then return panel end
    panel = CreateFrame("Frame", nil, parent)

    searchFrame, searchBox, searchPlaceholder, UpdatePlaceholder =
        Util.CreateSearchBox(panel, {
            maxLetters = 80,
            placeholder = "Search items, vendors, zones...",
            onChanged = function() ScheduleSearch() end,
            onEnter = function() Refresh() end,
        })

    onlyProfitableCheck = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    onlyProfitableCheck:SetSize(20, 20)
    onlyProfitableCheck:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -25)
    onlyProfitableCheck:SetScript("OnClick", function(self)
        EnsureDB().onlyProfitable = self:GetChecked() and true or false
        Refresh()
    end)
    onlyProfitableCheck:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Only profitable", 1, 0.82, 0)
        GameTooltip:AddLine("Show only items whose auction value is higher than the cheapest vendor buy price.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    onlyProfitableCheck:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    onlyProfitableLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    onlyProfitableLabel:SetPoint("LEFT", onlyProfitableCheck, "RIGHT", 1, 0)
    onlyProfitableLabel:SetText("Only profitable")

    priceButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    priceButton:SetSize(104, 20)
    priceButton:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, -24)
    priceButton:SetText(PriceButtonText())
    priceButton:SetScript("OnClick", function() ShowPriceMenu() end)
    priceButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Auction price basis", 1, 0.82, 0)
        GameTooltip:AddLine(
            "Latest uses the most recent scan. A day range averages that many days of Auctionator daily low prices, which is steadier than a single scan.",
            1, 1, 1, true)
        GameTooltip:Show()
    end)
    priceButton:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    statusLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    statusLabel:SetPoint("TOPLEFT", panel, "TOPLEFT", 1, -47)
    statusLabel:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -1, -47)
    statusLabel:SetJustifyH("LEFT")

    scroll, content = Util.CreateScrollPanel(panel, { top = 64 })

    onlyProfitableCheck:SetChecked(EnsureDB().onlyProfitable)

    panel:SetScript("OnShow", function()
        UpdateContentWidth()
        Refresh()
    end)

    UpdateContentWidth()
    if UpdatePlaceholder then UpdatePlaceholder() end
    return panel
end

-- Events ----------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("MERCHANT_SHOW")
events:RegisterEvent("MERCHANT_UPDATE")
pcall(events.RegisterEvent, events, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
pcall(events.RegisterEvent, events, "GET_ITEM_INFO_RECEIVED")
pcall(events.RegisterEvent, events, "ITEM_DATA_LOAD_RESULT")

events:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 == "Auctionator" then
            priceCache = {}
            RegisterAuctionator()
            if panel and panel:IsShown() then ScheduleRefresh() end
        end
        return
    end

    if event == "PLAYER_LOGIN" then
        RegisterAuctionator()
        if panel and panel:IsShown() then ScheduleRefresh() end
        return
    end

    if event == "MERCHANT_SHOW" or event == "MERCHANT_UPDATE" then
        ScheduleScan()
        return
    end

    if event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
        if not (Enum and Enum.PlayerInteractionType)
            or arg1 == Enum.PlayerInteractionType.Merchant then
            ScheduleScan()
        end
        return
    end

    if event == "GET_ITEM_INFO_RECEIVED" or event == "ITEM_DATA_LOAD_RESULT" then
        local itemID = tonumber(arg1)
        if itemID then
            requestedItems[itemID] = nil
            if EnsureDB().items[itemID] then
                EnsureItemMeta(itemID)
            end
            if panel and panel:IsShown() then ScheduleRefresh() end
        end
    end
end)

local addon = KwaLite:RegisterAddon({
    id = ADDON_ID,
    name = ADDON_LABEL,
    icon = "Interface\\Icons\\INV_Misc_Coin_02",
    priority = 998,
    createPanel = CreatePanel,
    refresh = Refresh,
})

PV.addon = addon

_G.SLASH_KWAVENDORS1 = "/kwavendors"
_G.SlashCmdList = _G.SlashCmdList or {}
_G.SlashCmdList["KWAVENDORS"] = function(message)
    local command = (message or ""):lower():match("^%s*(.-)%s*$")
    if command == "rescan" then
        ScheduleScan(0)
    end
    local vendors, items = CountVendorsAndItems()
    Print(string.format("%d vendor%s, %d listing%s logged. Auctionator: %s.",
        vendors, vendors == 1 and "" or "s",
        items, items == 1 and "" or "s",
        (Auctionator and Auctionator.API and Auctionator.API.v1) and "loaded" or "not loaded"))
    if command == "rescan" then
        Print("Merchant rescan scheduled. Open a vendor for best results.")
    end
end

EnsureDB()
RegisterAuctionator()
