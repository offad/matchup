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

--[[
	Faction-aware matching. Groups entries by faction, then checks if
	enough factions have sufficient players (accounting for bench decay).

	Algorithm:
	  1. Group entries by faction name.
	  2. For each faction, compute total players and oldest wait time.
	  3. relaxedMinBench = max(0, minBenchSize - floor(waitTime / benchDecayRate))
	  4. Required per faction = teamSize + relaxedMinBench
	  5. Select numTeams factions that meet the requirement (longest-waiting first).
	  6. Consume ALL entries for each selected faction (hub sends everyone).
	  7. Build MatchData: teams[i] = all players from faction i.

	Returns (MatchData?, consumedIndices?) — indices into the original entries array.
]]
function Matcher.tryMatchFaction(
	entries: { Types.QueueEntry },
	subMode: string,
	minBenchSize: number,
	benchDecayRate: number
): (Types.MatchData?, { number }?)
	if #entries == 0 then
		return nil, nil
	end

	local teamSize, numTeams = Matcher.parseSubMode(subMode)

	-- Group entries by faction
	type FactionGroup = { indices: { number }, totalPlayers: number, oldestEnqueuedAt: number }
	local factions: { [string]: FactionGroup } = {}

	for i, entry in entries do
		local faction = entry.faction
		if not faction then
			continue
		end

		if not factions[faction] then
			factions[faction] = {
				indices = {},
				totalPlayers = 0,
				oldestEnqueuedAt = entry.enqueuedAt,
			}
		end

		local group = factions[faction]
		table.insert(group.indices, i)
		group.totalPlayers += #entry.players
		if entry.enqueuedAt < group.oldestEnqueuedAt then
			group.oldestEnqueuedAt = entry.enqueuedAt
		end
	end

	-- Build sorted list of qualifying factions (longest wait first)
	type FactionCandidate = { name: string, group: FactionGroup }
	local candidates: { FactionCandidate } = {}
	local now = os.clock()

	for name, group in factions do
		local waitTime = now - group.oldestEnqueuedAt
		local relaxedMinBench = math.max(0, minBenchSize - math.floor(waitTime / benchDecayRate))
		local required = teamSize + relaxedMinBench

		if group.totalPlayers >= required then
			table.insert(candidates, { name = name, group = group })
		end
	end

	if #candidates < numTeams then
		return nil, nil
	end

	-- Sort by oldest wait time descending (longest-waiting faction first)
	table.sort(candidates, function(a, b)
		return a.group.oldestEnqueuedAt < b.group.oldestEnqueuedAt
	end)

	-- Select the first numTeams qualifying factions
	local teams: { { Player } } = {}
	local consumed: { number } = {}

	for t = 1, numTeams do
		local candidate = candidates[t]
		local teamPlayers: { Player } = {}

		for _, idx in candidate.group.indices do
			local entry = entries[idx]
			for _, player in entry.players do
				table.insert(teamPlayers, player)
			end
			table.insert(consumed, idx)
		end

		teams[t] = teamPlayers
	end

	-- Sort consumed indices ascending for consistent removal
	table.sort(consumed)

	local first = entries[consumed[1]]
	local matchData: Types.MatchData = {
		id = HttpService:GenerateGUID(false),
		mode = first.mode,
		subMode = first.subMode,
		teams = teams,
		region = first.region,
		createdAt = os.clock(),
	}

	logger:AtInfo():Log(`Faction match formed: {matchData.id} ({first.mode}/{first.subMode}) with {numTeams} factions`)
	return matchData, consumed
end

return Matcher
