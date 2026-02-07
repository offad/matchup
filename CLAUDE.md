# Matchup — Roblox Cross-Server Matchmaking Library

## Project Overview
Matchup is a server-side Luau matchmaking module for Roblox, distributed via Wally. It supports faction-based matchmaking (1v1v1...N factions), party/bench systems, cross-server teleportation, region-aware ping optimization, and MMR-based queue sorting.

## Tech Stack
- **Language:** Luau (Roblox)
- **Build:** Rojo (syncs `src/` into Roblox)
- **Packages:** Wally (see `wally.toml` for deps)
- **Linting:** Selene (std = roblox)
- **Formatting:** StyLua (tabs, 120 col, Unix line endings, double quotes)
- **Runtime:** Lune for testing/scripts outside Roblox

## Code Style
- Tabs for indentation, 120 char line width
- Double quotes preferred
- `call_parentheses = "Always"` — always use parens on function calls
- Sort requires alphabetically (StyLua `sort_requires = true`)
- Use `--!strict` type checking at top of every file
- Use PascalCase for types/classes, camelCase for variables/functions
- Roblox API conventions: `self` pattern via metatables, Promise-based async

## Architecture (Planned)
```
src/
  init.luau            -- Public API, re-exports
  Types.luau           -- All shared type definitions
  Queue.luau           -- Queue data structure + sorted insertion
  Party.luau           -- Party creation, bench management
  Matcher.luau         -- Core matching algorithm (faction-aware)
  MMR.luau             -- MMR storage, retrieval, per-mode+faction
  Region.luau          -- Region detection + ping bucketing
  Networking.luau      -- MessagingService cross-server pub/sub
  Teleporter.luau      -- TeleportService reserved server logic
  Match.luau           -- Active match state, tag-team spawn callbacks
```

## Key Design Decisions
- **Weakest-first default:** Sorted queue pops lowest MMR first; comparator is overridable
- **Bench system:** Faction modes allow parties > active slot count; extras sit on bench. Regular modes (1v1, 2v2) reject oversized parties outright
- **Tag-team callback:** Consumer provides `shouldSpawn(match, bench) -> Player?` callback; matchup calls it on elimination/event
- **Cross-server flow:** Servers publish queue entries via MessagingService → coordinator logic picks matches → all matched players teleport to a reserved server
- **MMR keyed by `gameMode:faction`** — consumer can override the key function
- **Win condition:** Consumer supplies `checkWin(match) -> Faction?` callback

## Dependencies (from wally.toml)
- `log` — structured logging
- `promise` — async/Promise pattern
- `signal` — event/signal system
- `shards` — cross-server data coordination
- `taskQueue` — deferred task batching
- `trove` — cleanup/destructor management

## Commands
- `wally install` — install deps into `Packages/`
- `rojo serve` — start Rojo dev server
- `selene src/` — lint
- `stylua src/` — format
- `lune run <script>` — run Lune test scripts
