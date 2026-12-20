# Changelog

All notable changes to **iValue** are documented in this file.

## [1.0.1] - 2026-12-20

### Fixed
- **Direct Trade Logging on WoW Forever (`1.60.1`):** Fixed a race condition where post-accept teardown events (`TRADE_ACCEPT_UPDATE(0, 0)` and slot-clearing `TRADE_PLAYER_ITEM_CHANGED` / `TRADE_TARGET_ITEM_CHANGED`) emptied the staged offer right before `TRADE_CLOSED`, causing completed direct trades to be silently skipped.
- **Trade Completion & Item Parsing:** Added `TRADE_UPDATE`, `UI_ERROR_MESSAGE`, `CHAT_MSG_SYSTEM`, game error ID matching (`GetGameMessageInfo` / `LE_GAME_ERR_TRADE_COMPLETE` / `Enum.GameError.TradeComplete`), `C_TradeInfo` money fallbacks, and item-link name/ID fallbacks for random-suffix items.

### Added
- **`/iv tradedebug`:** Copyable event trace of the most recent direct trade session for fast troubleshooting.

## [1.0.0] - 2026-12-19

Initial public release of **iValue** for **WoW Forever** (`1.60.1`, Interface `16001`).

### Added
- **Account-Wide Character Tracking:** Automatically tracks all characters across your WoW Forever account with surname (`First Last`) support, blank-realm fallback (`Forever`), and login/logout gold protection.
- **Three-Locale Scanning:** Automatically scans **Carried Inventory** (bags `0–5` including Reagent Bag), **Character Bank** (`6–14`, Warband excluded), and **Mailbox** (attached gold and items, excluding unpaid C.O.D. mail). Last-known bank and mailbox snapshots are preserved when closed.
- **Auctionator Valuation:** Integrates with `Auctionator.API.v1` (link-first, itemID-fallback) with automatic re-valuation on AH scans, missing/stale price indicators, and a `>24h` freshness warning banner.
- **Smart Item Filtering:** Excludes equipped items, soulbound/quest-bound/account-bound items, poor-quality vendor trash, unauctionable lockboxes, and conjured items.
- **Trade Log:** Automatically records completed direct player-to-player trades (excluding conjured-only trades) and Auction House purchases via inbox buyer invoices.
- **Quick Gains & Daily Item Ledger:** Tracks compact daily account-wide item quantities and prices to highlight day-over-day price spikes, drops, and top stacks to sell for quick gold.
- **Minimalist UI:** Translucent (`25%` opacity, configurable via `/iv alpha`), movable, resizable window with a pinned **Account Total** row, top search bar across all characters, clickable character rows, native draggable minimap button, and `/iv` / `/ivalue` slash commands.
- **One-Click Google Sheets Export:** Generates a unified 15-column TSV export covering summaries, detailed inventory/bank/mail items, wealth history, daily item history, and trade logs, with automatic historical log pruning every 2 exports.