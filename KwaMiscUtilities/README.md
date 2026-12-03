# KwaMiscUtilities

Miscellaneous utility plugin for **KwaLite** on **WoW Forever (16001)**. Requires the `KwaLite` addon. Auctionator and KwaAuctionSearch are optional; profession features light up when their data or plugin is available.

## Features

- **Time to Level minimized view** — an optional compact entry in the Kwa Lite minimized bar showing an estimated time to the next level. The tracker only runs while this view is enabled.
- **Auto share newly accepted quests** — optional, disabled by default. When enabled, shareable quests you accept are pushed to your party or raid. Works only while grouped and never in a battleground.
- **Vendor profit line** — adds a Vendor Profit line below Auctionator's crafting cost line on the professions crafting page. Enabled by default.
- **Craft profit highlights** — adds a **Highlight** button to the recipe list that cycles None, Vendor profit, and Auction profit. Recipe names are tinted from white through green (profit) or red (loss); the best and worst listed crafts stand out. Enabled by default.
- **Open crafts in Auction Search** — optional, disabled by default. Clicking a recipe opens its crafted item in the Auction Search plugin, when Auctionator has price data for it.

## Usage

- `/kwa` or `/kwalite` opens the Kwa Lite window.
- Select the **Misc Utilities** plugin from the right-side icon bar.
- Tick **Time to Level** under **Minimized Displays** to show the compact time-to-level readout while Kwa Lite is minimized. Unticking it stops the XP tracker entirely. Right-click the minimized readout and choose **Reset XP session** to restart the XP/hour calculation from the current moment.
- Tick **Auto share newly accepted quests** under **Functionality** to share new quests with your group.
- Use the **Professions** checkboxes to control the vendor profit line, craft profit highlights, and opening crafts in Auction Search.

## Options

Open the Misc Utilities settings page from Kwa Lite's Settings. **Show in sidebar** (default on) controls whether the plugin icon appears in the right-side plugin bar. When off, the icon is hidden but all features keep working.

## Dependencies

- **KwaLite** — required.
- **Auctionator** — optional. Needed for reagent costs, auction prices, the Vendor Profit line, and the Auction highlight mode.
- **KwaAuctionSearch** — optional. Needed for **Open crafts in Auction Search**.

The old KwaUtils addon has been merged into this plugin; its two profession modules now live here.
