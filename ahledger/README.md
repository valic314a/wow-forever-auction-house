# AH Ledger: setup

_Guide version 1.6.1, 31 Dec 2026_

AH Ledger is a small WoW Forever addon that records your own auction house activity and, when you click **Scan AH**, every listing in the auction house. A sync tool on your gaming PC can upload what it saved to an AI server you run yourself, and download that server's market prices for the addon to show in game. The server software isn't part of this repository. Recording and scanning work without it; market prices and the crafts panel need it.

## What's in this folder

| Path | Goes to |
|---|---|
| `AddOn\AHLedger\` | `<WoW folder>\Interface\AddOns\AHLedger\` |
| `downloads\AHLedger-addon-1.6.1.zip` | The same addon, packaged |
| `downloads\AHLedgerSync.cmd` | Any folder on the gaming PC. The sync tool with a menu (recommended) |
| `Sync\` | Any folder on the gaming PC. The same uploads as a plain script, without the price download |

## What it records

Everything except the scan is passive: it only reads what the game already shows you because you clicked something.

- **Auction mail:** each sale with its price, AH cut and refunded deposit; purchases ("Auction won"); expired and cancelled auctions; outbid notices. Recorded when you open your mailbox, whether or not you take the mail.
- **Your postings:** item, quantity, price, duration, the deposit the game quotes, and the money actually taken (this measures Forever's real deposit rule).
- **Your purchases at the AH window**, with the quoted price and the money taken.
- **Search results from searches you run:** the browse list, the full commodity order book when you click a commodity, and every listing when you click an item, plus seller names and seller counts where the game includes them.
- **Full AH scan:** click **Scan AH** (above the top right corner of the auction window) or type `/ahl scan`. It records every listing: item, quantity, buyout, bid, time left, and the seller name where the game gives one. The game allows one full scan every 15 minutes; the button counts down. Reading a big scan takes a few seconds, done in small batches so the game doesn't freeze. Stay at the auction house until it says "full scan saved". The last 2 scans are kept in the game file.
- **Your own active auctions** when you open the Auctions tab.
- **Vendor price lists** whenever you open a merchant, including NPC, zone and coordinates.

It never searches, buys, posts or cancels by itself, and each full scan starts from your click, which keeps it within Blizzard's addon policy. Search snapshots older than 30 days and sales older than 400 days are pruned from the game file at login. The AI server keeps everything it was sent.

In game: `/ahl` shows record counts, `/ahl scan` runs a full scan, `/ahl keep 14` changes how many days of searches stay in the game file, `/ahl prune` prunes now.

### About seller names
Blizzard's web API never includes sellers. In game, retail WoW's full scan returns no seller names except on your own auctions, and Forever uses the same auction house system, so expect few or none there. After your first scan the addon tells you how many listings had a seller name ("full scan saved: N listings, M with a seller name"). If M is 0, seller tracking from scans isn't possible on Forever; the item search results may still list sellers, and those are recorded too.

## Setup

### 1. Install the addon
1. Copy the `AddOn\AHLedger` folder into `<WoW folder>\Interface\AddOns\`, so you end up with `...\Interface\AddOns\AHLedger\AHLedger.toc`. The WoW folder is usually `C:\Program Files (x86)\World of Warcraft\_forever_`. If you have an older version, replace all its files.
2. Start WoW. At character select, click **AddOns** and make sure **AH Ledger** is ticked. If it says "Out of date", tick **Load out of date AddOns**.
3. In game type `/ahl`. You should see the record counts.

### 2. Set up the sync tool (optional, needs your own AI server)
1. Install Tailscale on both machines, signed in with the same account.
2. Double-click `AHLedgerSync.cmd`. It looks for your WoW folder by itself.
3. Choose **4 Settings** and enter your server's address, such as `http://ai-server:8765` or `http://100.x.y.z:8765`.
4. Choose **3 Set upload token** and paste the server's token. It is stored in your Windows user's `AHLEDGER_TOKEN` environment variable, not in the tool.
5. Choose **2 Test connection**, then **1 Sync now**. Option 5 turns on a background sync every 10 minutes.

Settings and the log are in `%LOCALAPPDATA%\AHLedgerSync`.

If you use `Sync\AHLedgerSync.ps1` instead, set `$WowRoot` and `$ServerUrl` at the top of the script first.

### What the server has to provide
| Request | Purpose |
|---|---|
| `POST /upload` | Receives the raw `AHLedger.lua` file |
| `GET /status` | Returns JSON with the last imports and table sizes |
| `GET /prices?house=114` | Returns the `AHLedgerPrices.lua` file |

Every request carries the token in an `X-AHLedger-Token` header.

## Day to day
Play normally. Data reaches the game file when you log out or `/reload`, and the server at the next sync. After a full scan, `/reload` writes it right away.

## Known limits
- Written against WoW Forever's modern auction house API and tested against a simulated game environment, not the live client yet. If something errors in game, the addon prints "AH Ledger: … error" in chat.
- Sale mail names the item but not its ID.
- Expired, cancelled and outbid mail is recognized by the game's own subject text, so it works in any client language.
- A different addon on CurseForge is also called "AHledger". Don't install both, since they'd share the folder name.

## AI server prices in game (version 1.3)

The sync tool now also downloads a price file from the AI server (`GET /prices?house=114`,
token required) and saves it as `Interface\AddOns\AHLedger\AHLedgerPrices.lua`.
The game reads it at login or `/reload`, so prices are as fresh as your last sync.

- **Tooltips:** hover any item for the current lowest price and listed quantity,
  the typical price (median of the hourly lowest prices, about 5 days so far),
  an estimated sold-per-day (it counts cancelled listings too), a spike warning
  when the price is 2x typical or more, a 24h forecast when its range is tight,
  crafting cost and profit if it's crafted, and your own scan/search price if newer.
- **Market panel:** beside the auction house, the 16 best crafts by profit per day
  (cooldown recipes and items that don't sell are left out). Click one to search for it.
  The Market button next to Scan AH shows or hides it.
- **Chat:** `/ahl price <item link, id or name>`, `/ahl market`.
- **Sync tool:** option 1 uploads and downloads prices, option 7 downloads prices only,
  option 4 sets the auction house (114 = Horde Normal). Background sync refreshes them too.
- Reinstalling the addon zip resets the price file to an empty placeholder; sync again.

## Vendor prices and known recipes (version 1.4)

- **Vendor prices:** every vendor window you open is saved (this was already recorded).
  Item tooltips now show the cheapest vendor you've seen selling the item, its zone, and
  whether the AH is dearer or cheaper. Only vendors you've visited with the addon on are known.
- **Known recipes, account wide:** each character's profession levels are saved at login,
  and its known recipes when it opens a profession window (do this once per profession, per
  character). Recipe tooltips then show "Known by", "Can learn it" (with the skill it still
  needs), and characters whose recipes aren't saved yet. `/ahl recipes` lists what's saved.
- WoW shares this data between characters on the same WoW account (the WTF\Account folder).
