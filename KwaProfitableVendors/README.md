# KwaProfitableVendors

Vendor stock logger and profit list for **KwaLite** on **WoW Forever (16001)**.

## What it does

- Records every item sold by every vendor you open, including the vendor's
  name, zone, map and coordinates.
- Compares each item's **vendor buy price** with its **Auctionator auction
  value** and shows the difference as profit.
- The **Price** button chooses how the auction value is calculated:
  - **Latest** uses the most recent scan.
  - **1/3/7/14/21 days** averages that many days of Auctionator's daily low
    prices. The 7-day average is the default because it is much steadier than a
    single scan.
- Lists all known items sorted by profit, highest first. The cheapest vendor
  for each item is shown on the row.
- The search box filters by item name, vendor name or zone.
- **Only profitable** (on by default) hides items whose auction value is not
  higher than the vendor price. Untick it to see every priced item, including
  losses.
- Hover an item to see vendor price, auction value, profit and every vendor
  that sells it with their coordinates.
- Left-click an item to open it in **KwaAuctionSearch** when that plugin is
  installed.
- Right-click an item for a context menu with **Set /way waypoint** and
  **Open in Auction Search**.

## Waypoints

Right-clicking a row sets a waypoint at the vendor that sells the item.

1. If **AzerothGPS** is installed, its public `RouteToStops` API is used.
2. Otherwise the normal `/way` command is run (AzerothGPS or TomTom).
3. If neither is available, the game's own user waypoint is set.

Vendor coordinates are recorded when the merchant window is open, so they are
as accurate as where you were standing at that moment.

## Data

Everything is stored account-wide in `KwaProfitableVendorsDB`. The client only
exposes a vendor's stock while its merchant window is open, so visit a vendor
once to log it.

Auction prices come from Auctionator's price database and need Auctionator to
be installed. Without it, vendors are still logged but no profit list can be
built.

Auctionator keeps one low/high price per day (about 21 days by default), not one
entry per scan, so the averages are daily-low averages. The shared helper lives
in `KwaLite.Util.GetAuctionPriceStats(itemID, days)` for other plugins to use.

## Notes

- The plugin is enabled by default.
- Vendor items bought with tokens or other currencies are skipped, since they
  have no gold buy price to compare.
- `/kwavendors` prints how many vendors and listings are logged.
- `/kwavendors rescan` schedules another scan of the currently open merchant.
