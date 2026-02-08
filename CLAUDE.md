# Matchup — Roblox Matchmaking Library

## Tech Stack
- **Language:** Luau (Roblox) — `--!strict` in every file
- **Build:** Rojo (`src/` → Roblox)
- **Packages:** Wally — `wally install`
- **Lint:** Selene — `selene src/`
- **Format:** StyLua — `stylua src/` (tabs, 120 col, double quotes, Unix LF)

## Code Style
- Tabs, 120 char width, double quotes
- PascalCase for types/classes/public methods, camelCase for locals/privates
- `self` pattern via metatables
- Promise-based async (never raw `task.spawn`/`task.cancel`)
- Sort requires alphabetically (StyLua handles this)

## Architecture
```
src/
  init.luau      -- Matchup class: public API, orchestration
  Types.luau     -- All shared type definitions
  Region.luau    -- Shards wrapper, region cache per player
  Queue.luau     -- Sorted queue data structure, player tracking
  Matcher.luau   -- Stateless matching algorithm (first-fit, ELO-sorted)
```

## Consumer API
```lua
local Matchup = require(path.to.matchup)

local match = Matchup.new({ pollInterval = 2, defaultElo = 1000 })

match:StartMatchmaking()

match:QueuePlayer(player, "Ranked", "1v1", 1200)
match:QueuePlayer({ p1, p2 }, "Ranked", "2v2", 1300)

match:StopQueue(player)
match:StopQueue({ p1, p2 })

match.OnMatchReady:Connect(function(matchData)
    -- matchData.teams, matchData.mode, matchData.subMode, etc.
end)

match:StopMatchmaking()
match:Destroy()
```

## Key Design Decisions
- **Sub-mode string IS the config**: "1v1" parses to teamSize=1, numTeams=2. No separate mode registration.
- **Weakest-first**: Queue sorted by ELO ascending; lowest-rated players match first.
- **Groups stay together**: First-fit team assignment keeps party members on the same team.
- **Group validation**: Group size must be ≤ team size; rejected at queue time.
- **Region partitioning**: Queues keyed by `mode:subMode:region`. Players only match within their shard.
- **Promise-based loop**: Matchmaking poll uses `Promise.defer` + `Promise.delay`, cancellable via `:cancel()`.

## Dependencies (wally.toml)
- `Log` — structured logging
- `Promise` — async/Promise (used for all async ops)
- `Signal` — event signals (OnMatchReady, OnPlayerQueued, OnPlayerDequeued)
- `Shards` — geographic shard detection
- `TaskQueue` — deferred task batching (reserved for future cross-server)
- `Trove` — cleanup/destructor management

## Planned (not yet implemented)
- Cross-server via MemoryStoreService + MessagingService
- TeleportService reserved server flow
- Game server side (GetGameData, StartGame, UpdateRatings)
- Faction/bench system for tag-team modes
