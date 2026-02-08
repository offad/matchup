--!strict
--[[
	Represents a live match on the game server.

	The consumer creates a Match from MatchData (received via OnMatchReady
	or reconstructed from MatchStore) and drives gameplay through it.

	When a subMode like "2v2" is used and teams have more than teamSize
	players, the constructor auto-splits into active + bench.
	The consumer provides a shouldSpawn callback for tag-team spawning.

	local match = Match.new(matchData)
	match:SetShouldSpawnCallback(function(teamIndex, benchPlayers)
		return benchPlayers[1]
	end)
	match:Start()
	match:EliminatePlayer(player) -- triggers tag-team if bench exists
	match:Complete(2) -- team 2 wins
]]
local Packages = script.Parent.Parent

local Signal = require(Packages.Signal)
local Trove = require(Packages.Trove)

local Matcher = require(script.Parent.Matcher)
local Types = require(script.Parent.Types)

local Match = {}
Match.__index = Match

type Match = typeof(setmetatable(
	{} :: {
		_id: string,
		_mode: string,
		_subMode: string,
		_active: { { Player } }, -- active players per team
		_bench: { { Player } }, -- bench players per team
		_scores: { number },
		_playerTeam: { [number]: number }, -- userId -> team index (active)
		_playerBench: { [number]: number }, -- userId -> team index (bench)
		_status: string, -- "Waiting" | "InProgress" | "Completed"
		_shouldSpawn: ((teamIndex: number, benchPlayers: { Player }) -> Player?)?,
		_trove: typeof(Trove.new()),

		OnPlayerEliminated: any, -- (player: Player, teamIndex: number)
		OnPlayerRemoved: any, -- (player: Player, teamIndex: number)
		OnBenchPlayerSpawned: any, -- (player: Player, teamIndex: number)
		OnCompleted: any, -- (winningTeam: number?)
	},
	Match
))

function Match.new(matchData: Types.MatchData): Match
	local self = setmetatable({} :: any, Match)
	local trove = Trove.new()
	self._trove = trove

	self._id = matchData.id
	self._mode = matchData.mode
	self._subMode = matchData.subMode
	self._status = "Waiting"
	self._shouldSpawn = nil

	-- Parse teamSize from subMode for active/bench split
	local teamSize = Matcher.parseSubMode(matchData.subMode)

	-- Split teams into active + bench
	self._active = {}
	self._bench = {}
	self._playerTeam = {}
	self._playerBench = {}
	self._scores = {}

	for i, team in matchData.teams do
		self._scores[i] = 0

		if #team > teamSize then
			-- Split: first teamSize are active, rest are bench
			self._active[i] = {}
			self._bench[i] = {}

			for j, player in team do
				if j <= teamSize then
					table.insert(self._active[i], player)
					self._playerTeam[player.UserId] = i
				else
					table.insert(self._bench[i], player)
					self._playerBench[player.UserId] = i
				end
			end
		else
			-- No bench needed
			self._active[i] = table.clone(team)
			self._bench[i] = {}
			for _, player in team do
				self._playerTeam[player.UserId] = i
			end
		end
	end

	self.OnPlayerEliminated = trove:Construct(Signal)
	self.OnPlayerRemoved = trove:Construct(Signal)
	self.OnBenchPlayerSpawned = trove:Construct(Signal)
	self.OnCompleted = trove:Construct(Signal)

	return self
end

-- ============================================================================
-- Getters
-- ============================================================================

function Match.GetId(self: Match): string
	return self._id
end

function Match.GetMode(self: Match): string
	return self._mode
end

function Match.GetSubMode(self: Match): string
	return self._subMode
end

function Match.GetStatus(self: Match): string
	return self._status
end

-- Returns active players per team (does NOT include bench).
function Match.GetTeams(self: Match): { { Player } }
	return self._active
end

function Match.GetTeam(self: Match, teamIndex: number): { Player }?
	return self._active[teamIndex]
end

-- Returns bench players for a team.
function Match.GetBench(self: Match, teamIndex: number): { Player }
	return self._bench[teamIndex] or {}
end

-- Returns all bench players across all teams.
function Match.GetAllBenchPlayers(self: Match): { Player }
	local all: { Player } = {}
	for _, bench in self._bench do
		for _, player in bench do
			table.insert(all, player)
		end
	end
	return all
end

-- Returns all players (active + bench).
function Match.GetAllPlayers(self: Match): { Player }
	local all: { Player } = {}
	for _, team in self._active do
		for _, player in team do
			table.insert(all, player)
		end
	end
	for _, bench in self._bench do
		for _, player in bench do
			table.insert(all, player)
		end
	end
	return all
end

-- Returns the team index for a player (checks both active and bench).
function Match.GetPlayerTeam(self: Match, player: Player): number?
	return self._playerTeam[player.UserId] or self._playerBench[player.UserId]
end

-- Returns true if any team has bench players.
function Match.IsBenchEnabled(self: Match): boolean
	for _, bench in self._bench do
		if #bench > 0 then
			return true
		end
	end
	return false
end

-- ============================================================================
-- Bench
-- ============================================================================

-- Set the callback that decides which bench player spawns when an active player is eliminated.
-- Return nil to skip tag-team for that elimination.
function Match.SetShouldSpawnCallback(self: Match, fn: (teamIndex: number, benchPlayers: { Player }) -> Player?)
	self._shouldSpawn = fn
end

-- ============================================================================
-- Scores
-- ============================================================================

function Match.SetScore(self: Match, teamIndex: number, score: number)
	self._scores[teamIndex] = score
end

function Match.GetScore(self: Match, teamIndex: number): number
	return self._scores[teamIndex] or 0
end

function Match.AddScore(self: Match, teamIndex: number, delta: number)
	self._scores[teamIndex] = (self._scores[teamIndex] or 0) + delta
end

function Match.GetScores(self: Match): { number }
	return self._scores
end

-- ============================================================================
-- Lifecycle
-- ============================================================================

function Match.Start(self: Match)
	self._status = "InProgress"
end

function Match.IsComplete(self: Match): boolean
	return self._status == "Completed"
end

--[[
	Remove a player from active roster via elimination. Fires OnPlayerEliminated.
	If a bench exists for that team and a shouldSpawn callback is set,
	triggers tag-team spawning.
]]
function Match.EliminatePlayer(self: Match, player: Player)
	local teamIndex = self._playerTeam[player.UserId]
	if not teamIndex then
		return
	end

	-- Remove from active roster
	local team = self._active[teamIndex]
	if team then
		for i, p in team do
			if p.UserId == player.UserId then
				table.remove(team, i)
				break
			end
		end
	end

	self._playerTeam[player.UserId] = nil
	self.OnPlayerEliminated:Fire(player, teamIndex)

	-- Tag-team: try to spawn a bench player
	local bench = self._bench[teamIndex]
	if bench and #bench > 0 and self._shouldSpawn then
		local replacement = self._shouldSpawn(teamIndex, bench)
		if replacement then
			-- Remove from bench
			for i, p in bench do
				if p.UserId == replacement.UserId then
					table.remove(bench, i)
					break
				end
			end
			self._playerBench[replacement.UserId] = nil

			-- Add to active
			table.insert(self._active[teamIndex], replacement)
			self._playerTeam[replacement.UserId] = teamIndex

			self.OnBenchPlayerSpawned:Fire(replacement, teamIndex)
		end
	end
end

--[[
	Remove a player entirely (e.g. disconnect). Fires OnPlayerRemoved.
	Checks both active and bench. No tag-team on disconnect.
]]
function Match.RemovePlayer(self: Match, player: Player)
	local userId = player.UserId

	-- Check active first
	local teamIndex = self._playerTeam[userId]
	if teamIndex then
		local team = self._active[teamIndex]
		if team then
			for i, p in team do
				if p.UserId == userId then
					table.remove(team, i)
					break
				end
			end
		end
		self._playerTeam[userId] = nil
		self.OnPlayerRemoved:Fire(player, teamIndex)
		return
	end

	-- Check bench
	local benchIndex = self._playerBench[userId]
	if benchIndex then
		local bench = self._bench[benchIndex]
		if bench then
			for i, p in bench do
				if p.UserId == userId then
					table.remove(bench, i)
					break
				end
			end
		end
		self._playerBench[userId] = nil
		self.OnPlayerRemoved:Fire(player, benchIndex)
	end
end

-- End the match with an optional winning team index.
function Match.Complete(self: Match, winningTeam: number?)
	if self._status == "Completed" then
		return
	end
	self._status = "Completed"
	self.OnCompleted:Fire(winningTeam)
end

function Match.Destroy(self: Match)
	self._trove:Destroy()
	table.clear(self._active)
	table.clear(self._bench)
	table.clear(self._scores)
	table.clear(self._playerTeam)
	table.clear(self._playerBench)
end

return Match
