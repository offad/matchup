# Matchup

Cross-server matchmaking library for Roblox. Supports ELO-sorted queues, faction-based matching with bench/tag-team, region-aware partitioning, and reserved server teleportation.

## Install

Add to your `wally.toml`:

```toml
Matchup = "offad/matchup@0.1.0"
```

Then run:

```sh
wally install
```

## Quick Start

### Hub Server (Lobby)

```lua
local Matchup = require(path.to.Matchup)

local matchup = Matchup.new({
    pollInterval = 2,
    defaultElo = 1000,
    crossServer = true,
    gamePlaceId = 123456789, -- default place for server reservation
})

-- Optional: resolve placeId per mode (for multiple maps)
matchup:SetGamePlaceResolver(function(mode, subMode)
    if subMode == "2v2" then return 111111111 end
    return 222222222
end)

-- Queue players
matchup:QueuePlayer(player, "Ranked", "1v1", 1200)
matchup:QueuePlayer({ player1, player2 }, "Ranked", "2v2", 1300)

-- Remove from queue
matchup:StopQueue(player)

-- Start the polling loop
matchup:StartMatchmaking()

-- Handle formed matches
matchup.OnMatchReady:Connect(function(matchData)
    local allPlayers = {}
    for _, team in matchData.teams do
        for _, p in team do
            table.insert(allPlayers, p)
        end
    end

    -- matchData.gamePlaceId is set by the resolver (or config default)
    Matchup.Teleporter.teleport(
        matchData.gamePlaceId,
        matchData.reservedCode,
        allPlayers
    )
end)
```

### Game Server

```lua
local Matchup = require(path.to.Matchup)

-- Wait for all players to arrive, then start the match.
-- Uses game.PrivateServerId to look up match data (no TeleportData needed).
local matchStore = Matchup.MatchStore.new()

matchStore:waitForMatch(game.PrivateServerId, 30):andThen(function(matchData)
    local match = Matchup.Match.new(matchData)
    match:Start()

    -- GetTeams() returns active players only (no bench in standard mode)
    for teamIndex, team in match:GetTeams() do
        for _, player in team do
            spawnCharacter(player, teamIndex)
        end
    end

    match.OnPlayerEliminated:Connect(function(player, teamIndex)
        -- Handle elimination
    end)

    match.OnCompleted:Connect(function(winningTeam)
        -- Handle match end
    end)
end)
```

## Faction Mode

Faction mode allows multiple factions to queue under the same mode. The hub sends all players to the game server, which splits them into active and bench rosters.

```lua
local matchup = Matchup.new({
    crossServer = true,
    minBenchSize = 3,    -- min bench per faction before match forms
    benchDecayRate = 30, -- relaxes by 1 every 30 seconds of wait time
})

-- Players choose their faction when queuing (5th parameter)
matchup:QueuePlayer(player, "Ranked", "2v2", 1200, "Soul Reapers")
matchup:QueuePlayer(player2, "Ranked", "2v2", 1100, "Quincies")
```

A match forms when `numTeams` factions (from the sub-mode, e.g. 2 for "2v2") each have at least `teamSize + relaxedMinBench` players. The bench requirement relaxes over time:

```text
relaxedMinBench = max(0, minBenchSize - floor(waitTime / benchDecayRate))
```

On the game server, `Match.new()` auto-splits each team into active (first `teamSize`) and bench (the rest):

```lua
matchStore:waitForMatch(game.PrivateServerId, 30):andThen(function(matchData)
    local match = Matchup.Match.new(matchData)
    -- Constructor auto-splits: e.g. "2v2" with 5 players per team
    -- → 2 active + 3 bench per team

    -- Set tag-team callback: who spawns when an active player is eliminated?
    match:SetShouldSpawnCallback(function(teamIndex, benchPlayers)
        return benchPlayers[1] -- first on bench spawns in
    end)

    match:Start()

    -- Spawn only active players (first teamSize per team)
    for teamIndex, team in match:GetTeams() do
        for _, player in team do
            spawnCharacter(player, teamIndex)
        end
    end

    -- Bench players wait — get them with:
    -- match:GetBench(teamIndex)     → bench for one team
    -- match:GetAllBenchPlayers()    → all bench players
    -- match:GetAllPlayers()         → active + bench combined
    -- match:IsBenchEnabled()        → true if any bench exists

    -- When an active player is eliminated, the shouldSpawn callback fires
    -- and automatically moves a bench player into the active roster.
    match.OnBenchPlayerSpawned:Connect(function(player, teamIndex)
        spawnCharacter(player, teamIndex)
    end)

    match.OnPlayerEliminated:Connect(function(player, teamIndex)
        despawnCharacter(player)
    end)
end)
```

## Configuration

```lua
Matchup.new({
    pollInterval = 2,        -- seconds between match attempts (default: 2)
    defaultElo = 1000,       -- ELO when none provided (default: 1000)
    crossServer = true,      -- enable cross-server matching (default: true)
    queueExpiration = 1200,  -- MemoryStore queue TTL in seconds (default: 1200)
    gamePlaceId = 0,         -- fallback place for server reservation (default: game.PlaceId)
    minBenchSize = 0,        -- min bench per faction (default: 0)
    benchDecayRate = 30,     -- seconds per 1 bench slot reduction (default: 30)
    matchExpiration = 1200,  -- MemoryStore match data TTL (default: 1200)
})
```

## Sub-Mode Format

The sub-mode string defines the match layout:

| Sub-Mode  | Team Size | Num Teams | Description          |
| --------- | --------- | --------- | -------------------- |
| `"1v1"`   | 1         | 2         | Solo duel            |
| `"2v2"`   | 2         | 2         | Two teams of two     |
| `"3v3v3"` | 3         | 3         | Three teams of three |
| `"5v5"`   | 5         | 2         | Five vs five         |

In faction mode, team size = active players per faction and num teams = number of factions needed.

## Signals

| Signal                       | Fires With                     | Description                            |
| ---------------------------- | ------------------------------ | -------------------------------------- |
| `matchup.OnMatchReady`       | `MatchData`                    | A match was formed                     |
| `matchup.OnPlayerQueued`     | `QueueEntry`                   | A player/group entered the queue       |
| `matchup.OnPlayerDequeued`   | `Player`                       | A player left the queue                |
| `match.OnPlayerEliminated`   | `Player, teamIndex`            | A player was eliminated (game server)  |
| `match.OnPlayerRemoved`      | `Player, teamIndex`            | A player was removed (e.g. disconnect) |
| `match.OnBenchPlayerSpawned` | `Player, teamIndex`            | A bench player replaced an eliminated  |
| `match.OnCompleted`          | `winningTeam: number?`         | The match ended                        |

## Re-Exports

```lua
Matchup.Match        -- Match class (game server)
Matchup.MatchStore   -- MemoryStore match data wrapper
Matchup.Teleporter   -- TeleportService utilities
Matchup.Types        -- Type definitions
```

## Development

```sh
wally install             # install dependencies
rojo serve test.project.json  # start dev server
selene src/               # lint
stylua src/               # format
```

## License

[MPL-2.0](LICENSE)
