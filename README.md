# WoW Forever auction house tools

_README version 1.2.0, 31 Dec 2026_

Tools for tracking World of Warcraft: Forever auction prices and finding crafting profit.

| Branch | What it holds |
|---|---|
| `main` | **AH Ledger**: a game addon, plus a Windows sync tool that exchanges data with an AI server you run yourself |
| `ah-helper` | **AH Helper**: a standalone addon that runs entirely in the game, with no server |

## On this branch

- `ahledger/AddOn/`: the addon. Copy its `AHLedger` folder into `Interface\AddOns\`.
- `ahledger/downloads/`: the packaged addon and the one-file Windows sync tool with a menu.
- `ahledger/Sync/`: the same sync as a plain PowerShell script.
- `ahledger/README.md`: [the setup guide](ahledger/README.md).

The server software isn't included. Never commit an upload token.
