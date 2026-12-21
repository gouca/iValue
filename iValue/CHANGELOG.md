# Changelog

All notable changes to **iValue** are documented in this file.

## [1.2.0] - 2026-12-21

### Added
- **Gold Flow by Source (`GOLD_FLOW`):** Automatically classifies `PLAYER_MONEY` gains and spending into **Loot**, **Quest**, **Vendor**, **Repair**, **AH**, **Mail**, **Trade**, **Services**, and **Other** daily aggregates for **iValue Auron**.
- **Explicit `META` Header Row & Per-Install ID:** First export row declares addon version, Gold unit, decimal separator, and a persistent install ID (`IV-XXXXXX`) so **iValue Auron** automatically routes exports to the right WoW account.
- **19-Column Structured Export:** Promoted `Auctions`, `Transit`, `Missing`, and `Stale` into dedicated numeric columns instead of free-text `Notes`.

### Changed
- **Safe 30-Day Rolling History:** Replaced the destructive 2-export wipe with safe 30-day rolling retention that never destroys recent snapshots, transactions, item history, or gold flow (and always preserves the latest snapshot per character).
- **Gold-Only Exports:** Removed the unused Copper export toggle for cleaner, consistent exports into **iValue Auron**.

## [1.1.1] - 2026-12-20

### Fixed
- Active Auction House listings now refresh automatically when posting or cancelling directly from **Auctionator** (or TSM) tabs without needing to click Blizzard's default Auctions tab.
- Added throttle-aware background owned-auction querying (`AUCTION_HOUSE_THROTTLED_SYSTEM_READY`) and included Active Auctions in `/iv scan`.

## [1.1.0] - 2026-12-20

### Added
- Active Auction House listing tracking (`Location = AH`) so posted items stay counted in net worth.
- Completed Auction House sale tracking (`RecordType = AH_SALE`) from mailbox invoices, including net gold after the 5% AH cut.
- In-transit alt mail tracking (`Location = Transit`) via `SendMail` until the recipient opens their mailbox.
- Zero-config 3-tier pricing fallback: **Auctionator -> TradeSkillMaster -> Vendor sell price floor**.
- Gentle banner tip when any tracked alt has an unscanned bank or mailbox.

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