# KwaAuctionSearch

Auctionator-powered item price search plugin for **KwaLite** on **WoW Forever (16001)**.

This addon is optional: it only registers itself when **Auctionator** is installed. If Auctionator is missing, the plugin is not shown in Kwa Lite and nothing errors.

## Features

- RuneLite-style item search panel inside Kwa Lite.
- Search by item name across the items stored in Auctionator's price database.
- Results are capped at **50 entries** to keep the panel responsive; the status line reports how many matched in total.
- Item names that are not yet cached by the client are loaded in the background. The status line shows **Searching** while that happens, and results fill in as names arrive instead of waiting for the whole database.
- Each row shows the item icon, quality-colored name, and price data:
  - **Value** — the last seen minimum price.
  - **Low** — the lowest price ever seen in the stored history.
  - **Max** — the highest price ever seen in the stored history.
  - **Avg** — Auctionator's mean price when available.
- Hover an item for its full tooltip.
- Click an item to open its **price history** page: a chart of the stored daily low/max prices, plus **Recent**, **Avg**, **Low**, and **High** values. Hover the chart to see each date's low and max at its vertex; use the `<` button to return to the results.
- Other Kwa plugins can open a specific item with `addon.OpenItem(itemID)` (for example Misc Utilities' **Open crafts in Auction Search** checkbox); it opens the price-history page when Auctionator has data for that item.
- The item page also shows Auctionator's `a` data as a second **Available listed** graph: highest quantity listed per scan day, latest count, average, and max. Hover the second graph for each date's listed count.
- Shift-click a row to insert the item link into chat.
- Results update once Auctionator finishes a new scan.
- No minimized-bar display; the search panel is only available in the expanded window.

## Usage

- `/kwa` or `/kwalite` opens Kwa Lite.
- Select **Auction Search** from the right-side plugin bar.
- Type an item name in the search field and press Enter (or wait for the short debounce).
- Prices come from Auctionator's stored scan data, so the Auction House does not need to be open.

## Notes

- The item index is built from Auctionator's price database and cached for the session, then resolved in small chunks so searching stays responsive.
- Only items with prices in Auctionator's database are searchable.
- Each Auctionator DB key is separate: random-enchant suffix variants such as `X of the Eagle` are not merged with base `X` or with other suffixes.
- Auctionator is not bundled; install it separately.
