# Matchup — Roblox Cross-Server Matchmaking Library

## Tech Stack
- **Language:** Luau (Roblox) — `--!strict` in every file
- **Build:** Rojo (`src/` → Roblox)
- **Packages:** Wally — `wally install`
- **Lint:** Selene — `selene src/`
- **Format:** StyLua — `stylua src/` (tabs, 120 col, double quotes, Unix LF)

## Code Style
- Tabs, 120 char width, double quotes
- PascalCase for types/classes/public methods, camelCase for locals/privates
- `self` pattern via metatables, type: `typeof(setmetatable({} :: { fields }, ClassName))`
- Promise-based async (never raw `task.spawn`/`task.cancel`)
- Sort requires alphabetically (StyLua handles this)

## Architecture
```
src/
  init.luau         -- Matchup class: public API, orchestration, polling loop
  Types.luau        -- All shared type definitions (QueueEntry, MatchData, etc.)
  Queue.luau        -- Local sorted queue (ELO ascending), player tracking
  RemoteQueue.luau  -- MemoryStoreSortedMap wrapper for cross-server queue state
  Matcher.luau      -- Stateless matching: tryMatch (standard) + tryMatchFaction (faction-aware)
  Networking.luau   -- MessagingService pub/sub for cross-server match notifications
  Teleporter.luau   -- TeleportService utilities (reserve, teleport, retry, failed teleport listener)
  Match.luau        -- Game server match state: active/bench split, tag-team spawning, scores
  MatchStore.luau   -- MemoryStoreHashMap wrapper for match data persistence (keyed by access code)
  Region.luau       -- Shards wrapper, region cache per player
```

## Key Design Decisions

- **Sub-mode string IS the config**: "2v2" parses to teamSize=2, numTeams=2. "3v3v3" = teamSize=3, numTeams=3. No separate mode registration.
- **teamSize = active players per faction**, numTeams = number of factions needed to form a match.
- **Weakest-first**: Queue sorted by ELO ascending; lowest-rated players match first.
- **Groups stay together**: First-fit team assignment keeps party members on the same team.
- **Faction mode**: Players choose a faction when queuing. All factions pool into the same queue key. Matcher groups by faction, sends ALL faction players to the game server. Game server handles active/bench split.
- **Bench with time decay**: `minBenchSize` sets minimum bench players per faction. Relaxes over time: `max(0, minBenchSize - floor(waitTime / benchDecayRate))`.
- **MatchStore keyed by access code**: Hub writes match data with reserved server access code. Game server reads via `game.PrivateServerId` — no TeleportData needed.
- **Reserve before dequeue**: Cross-server reserves a server first; if reservation fails, entries stay queued.
- **Region partitioning**: Queues keyed by `mode:subMode:region`. Players only match within their shard.
- **Promise-based loop**: Matchmaking poll uses `Promise.defer` + `Promise.delay`, cancellable via `:cancel()`.

## Dependencies (wally.toml)

- `Log` — structured logging
- `Promise` — async/Promise (used for all async ops, retries via `Promise.retryWithDelay`)
- `Signal` — event signals (OnMatchReady, OnPlayerQueued, OnPlayerDequeued, etc.)
- `Shards` — geographic shard detection
- `TaskQueue` — deferred task batching
- `Trove` — cleanup/destructor management

## Rojo Projects

- `test.project.json` — dev project (nests `src/` as Matchup inside `Packages/`)
- `default.project.json` — publish project (`$path: src`)
- `.vscode/settings.json` points luau-lsp at `test.project.json`

## Rojo init.luau Path Resolution

- In `init.luau`: `script` = the folder itself, `script.Parent` = Packages
- In child modules: `script.Parent` = the folder, `script.Parent.Parent` = Packages
