# AH Helper 1.0.0

_README version 1.0.0, 23 Dec 2026_

A World of Warcraft: Forever addon for auction prices, trends and crafting profit. It runs entirely inside the game: no server, no sync tool, no API key, no AI. It is a separate fork of AH Ledger, and both can be installed at once.

## Install

1. Close WoW, or be ready to restart it (a new addon isn't picked up by `/reload`).
2. Copy the `AHHelper` folder into `<WoW folder>\Interface\AddOns\`, so you have `...\AddOns\AHHelper\AHHelper.toc`. The zip holds the same folder, for sharing.
3. Start the game, open the auction house and click **Scan AH**.
4. Open each profession window once on each character, so the addon learns who knows what.

If you use AH Ledger, type `/ahh import` once to copy its auction mail, vendors and known recipes. Prices aren't copied.

## Getting good numbers

Prices come only from your own scans and searches.

| Feature | Needs |
|---|---|
| Current prices, crafting profit | One full scan |
| Sold per day | Scans less than 12 hours apart, adding up to 2 hours or more |
| Price spike warnings | 4 scans |
| 24h forecast | 7 days with a scan, most of them back to back |
| Blackwater comparison | A scan at a goblin auctioneer |

A scan every hour or two while you play works best. The game allows one full scan every 15 minutes, shared by all addons. If another addon starts one while the auction house is open, AH Helper reads it too.

Searches you run at the auction house update those items' prices straight away.

## What you see

- **Item tooltips:** current and typical price, sales estimate, spike or bargain warning, forecast, Blackwater comparison, vendor price, crafting cost and profit, your own sales over 30 days, and which of your characters know a recipe.
- **Panel beside the auction house:** the 16 best crafts for your level. Click one to search for it. The Crafts button hides the panel.

## Commands

| Command | Does |
|---|---|
| `/ahh` | Status and command list |
| `/ahh scan` | Full scan |
| `/ahh price <item>` | Prints an item's tooltip lines in chat |
| `/ahh market` | Shows or hides the crafts panel |
| `/ahh ledger 30` | Your sales, purchases and deposits over 30 days |
| `/ahh recipes` | Professions and saved recipes per character |
| `/ahh house` | Switches the open auction house between your faction's and Blackwater, if it was identified wrongly |
| `/ahh deposit 24` | Listing time used for the deposit in crafting profit: 0, 2, 8 or 24 hours |
| `/ahh import` | One-time copy from AH Ledger |

## How the numbers work

- **Crafting profit** = sale price, minus the 5% cut, minus one deposit, minus reagents. Reagent cost walks up the listings for the full quantity. A vendor price is used when it is cheaper. If the item is listed at over 1.5x its typical price, the typical price is used.
- **Deposit** is 5%, 20% or 60% of the vendor price for 2, 8 or 24 hours. That rule is reported by Wowhead; players have seen exceptions. Blackwater's cut is taken as 15%, which Blizzard hasn't confirmed for Forever.
- **Typical price** is the median day of the last two weeks.
- **Sold per day** counts listings that vanished between two scans and can't have expired. The game doesn't say whether a listing was bought or cancelled, so cancelled ones are counted too. Anything listed and sold between scans is missed.
- **Forecast** is plain math: prices drift back toward their usual level at the speed that item has shown. It is hidden when the range is too wide.
- **Recipes:** 2,311 recipes from Blizzard's game data (build 1.60.1) ship inside the addon. Opening a profession window corrects any that have changed.
- **Vendor reagents:** 45 common ones (thread, vials, dyes, flux and so on) have standard prices built in. Others, including Forever's new dyes, are learned when you visit a vendor that sells them.

## Limits

- Tested in a simulated game client, not in the live game yet. If chat shows "AH Helper: ... error", send that line.
- Sellers' names aren't kept, because the game hides them in full scans.
- Raw search results and scans aren't stored. Only price summaries are.
- Data is saved at logout or `/reload`, in `WTF\Account\<ACCOUNT>\SavedVariables\AHHelper.lua`. Characters on the same account share it.

Recipe and item data © Blizzard Entertainment.
