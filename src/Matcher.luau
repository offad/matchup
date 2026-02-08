--!strict
local HttpService = game:GetService("HttpService")

local Packages = script.Parent.Parent

local Log = require(Packages.Log)

local Types = require(script.Parent.Types)

local logger = Log.new()

local Matcher = {}

-- Parse sub-mode string into team layout.
--   "1v1"   -> teamSize = 1, numTeams = 2
--   "2v2"   -> teamSize = 2, numTeams = 2
--   "3v3v3" -> teamSize = 3, numTeams = 3
function Matcher.parseSubMode(subMode: string): (number, number)
	local parts = string.split(subMode, "v")
	local teamSize = tonumber(parts[1]) or 1
	return teamSize, #parts
end

-- Attempt to form one match from a sorted entry list.
--
-- Algorithm:
--   1. Entries are pre-sorted by ELO ascending (weakest first).
--   2. Prepare empty teams based on the sub-mode layout.
--   3. Walk entries front-to-back, placing each into the first team
--      with enough remaining capacity. Groups stay on the same team.
--   4. If all teams are full, return the MatchData and consumed indices.
--      Otherwise return nil (not enough players).
function Matcher.tryMatch(entries: { Types.QueueEntry }, subMode: string): (Types.MatchData?, { number }?)
	if #entries == 0 then
		return nil, nil
	end

	local teamSize, numTeams = Matcher.parseSubMode(subMode)
	local totalNeeded = teamSize * numTeams

	-- Quick check: enough player-slots in the queue?
	local totalAvailable = 0
	for _, entry in entries do
		totalAvailable += #entry.players
	end
	if totalAvailable < totalNeeded then
		return nil, nil
	end

	-- Build empty teams with capacity tracking
	local teams: { { Player } } = {}
	local capacity: { number } = {}
	for i = 1, numTeams do
		teams[i] = {}
		capacity[i] = teamSize
	end

	-- Greedy first-fit assignment
	local consumed: { number } = {}
	local filled = 0

	for i, entry in entries do
		if filled >= totalNeeded then
			break
		end

		local groupSize = #entry.players
		local placed = false

		for t = 1, numTeams do
			if capacity[t] >= groupSize then
				for _, player in entry.players do
					table.insert(teams[t], player)
				end
				capacity[t] -= groupSize
				filled += groupSize
				placed = true
				break
			end
		end

		if placed then
			table.insert(consumed, i)
		end
	end

	-- All teams must be exactly full
	for t = 1, numTeams do
		if capacity[t] > 0 then
			return nil, nil
		end
	end

	local first = entries[consumed[1]]
	local matchData: Types.MatchData = {
		id = HttpService:GenerateGUID(false),
		mode = first.mode,
		subMode = first.subMode,
		teams = teams,
		region = first.region,
		createdAt = os.clock(),
	}

	logger:AtInfo():Log(`Match formed: {matchData.id} ({first.mode}/{first.subMode})`)
	return matchData, consumed
end

return Matcher
