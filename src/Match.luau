--!strict
--[[
	Represents a live match on the game server.

	The consumer creates a Match from MatchData (received via OnMatchReady
	or reconstructed from teleport data) and drives gameplay through it.

	local match = Match.new(matchData)
	match:Start()
	match:EliminatePlayer(player)
	match:AddScore(1, 10)
	match:Complete(2) -- team 2 wins
]]
local Packages = script.Parent.Parent

local Signal = require(Packages.Signal)
local Trove = require(Packages.Trove)

local Types = require(script.Parent.Types)

local Match = {}
Match.__index = Match

type Match = typeof(setmetatable(
	{} :: {
		_id: string,
		_mode: string,
		_subMode: string,
		_teams: { { Player } },
		_scores: { number },
		_playerTeam: { [number]: number }, -- userId -> team index
		_status: string, -- "Waiting" | "InProgress" | "Completed"
		_trove: typeof(Trove.new()),

		OnPlayerEliminated: any, -- (player: Player, teamIndex: number)
		OnPlayerRemoved: any, -- (player: Player, teamIndex: number)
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

	-- Copy teams and build reverse lookup
	self._teams = {}
	self._playerTeam = {}
	self._scores = {}

	for i, team in matchData.teams do
		self._teams[i] = table.clone(team)
		self._scores[i] = 0
		for _, player in team do
			self._playerTeam[player.UserId] = i
		end
	end

	self.OnPlayerEliminated = trove:Construct(Signal)
	self.OnPlayerRemoved = trove:Construct(Signal)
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

function Match.GetTeams(self: Match): { { Player } }
	return self._teams
end

function Match.GetTeam(self: Match, teamIndex: number): { Player }?
	return self._teams[teamIndex]
end

function Match.GetAllPlayers(self: Match): { Player }
	local all: { Player } = {}
	for _, team in self._teams do
		for _, player in team do
			table.insert(all, player)
		end
	end
	return all
end

function Match.GetPlayerTeam(self: Match, player: Player): number?
	return self._playerTeam[player.UserId]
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

-- Remove a player from their team's active roster. Fires OnPlayerEliminated.
function Match.EliminatePlayer(self: Match, player: Player)
	local teamIndex = self._playerTeam[player.UserId]
	if not teamIndex then
		return
	end

	local team = self._teams[teamIndex]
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
end

-- Remove a player entirely (e.g. disconnect). Fires OnPlayerRemoved.
function Match.RemovePlayer(self: Match, player: Player)
	local teamIndex = self._playerTeam[player.UserId]
	if not teamIndex then
		return
	end

	local team = self._teams[teamIndex]
	if team then
		for i, p in team do
			if p.UserId == player.UserId then
				table.remove(team, i)
				break
			end
		end
	end

	self._playerTeam[player.UserId] = nil
	self.OnPlayerRemoved:Fire(player, teamIndex)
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
	table.clear(self._teams)
	table.clear(self._scores)
	table.clear(self._playerTeam)
end

return Match
