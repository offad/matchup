--!strict
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

local Packages = script.Parent

local Log = require(Packages.Log)
local Promise = require(Packages.Promise)
local Signal = require(Packages.Signal)
local Trove = require(Packages.Trove)

local Match = require(script.Match)
local MatchStore = require(script.MatchStore)
local Matcher = require(script.Matcher)
local Networking = require(script.Networking)
local Queue = require(script.Queue)
local Region = require(script.Region)
local RemoteQueue = require(script.RemoteQueue)
local Teleporter = require(script.Teleporter)
local Types = require(script.Types)

local logger = Log.new()

-- ============================================================================
-- Matchup class
-- ============================================================================

local Matchup = {}
Matchup.__index = Matchup

export type Matchup = typeof(setmetatable(
	{} :: {
		_serverId: string,
		_pollInterval: number,
		_defaultElo: number,
		_crossServer: boolean,
		_gamePlaceId: number,
		_minBenchSize: number,
		_benchDecayRate: number,
		_queue: typeof(Queue.new()),
		_remoteQueue: typeof(RemoteQueue.new()),
		_matchStore: typeof(MatchStore.new()),
		_networking: typeof(Networking.new("")),
		_region: typeof(Region.new()),
		_gamePlaceResolver: ((mode: string, subMode: string) -> number)?,
		_running: boolean,
		_pollPromise: any?,
		_trove: typeof(Trove.new()),
		_activeQueueKeys: { [string]: boolean },

		OnMatchReady: any,
		OnPlayerQueued: any,
		OnPlayerDequeued: any,
	},
	Matchup
))

--[[
	Create a new matchmaker instance.

	local matchup = Matchup.new({
		pollInterval = 2,
		defaultElo = 1000,
		crossServer = true,
		queueExpiration = 1200,
		minBenchSize = 3,
		benchDecayRate = 30,
	})
]]
function Matchup.new(config: Types.MatchupConfig?): Matchup
	local cfg = config or {} :: Types.MatchupConfig
	local self = setmetatable({} :: any, Matchup)

	self._serverId = if game.JobId ~= "" then game.JobId else HttpService:GenerateGUID(false)
	self._pollInterval = cfg.pollInterval or 2
	self._defaultElo = cfg.defaultElo or 1000
	self._crossServer = if cfg.crossServer ~= nil then cfg.crossServer else true
	self._gamePlaceId = cfg.gamePlaceId or game.PlaceId
	self._minBenchSize = cfg.minBenchSize or 0
	self._benchDecayRate = cfg.benchDecayRate or 30

	self._queue = Queue.new()
	self._remoteQueue = RemoteQueue.new(cfg.queueExpiration)
	self._matchStore = MatchStore.new(cfg.matchExpiration)
	self._networking = Networking.new(self._serverId)
	self._region = Region.new()
	self._gamePlaceResolver = nil
	self._running = false
	self._pollPromise = nil
	self._activeQueueKeys = {}

	local trove = Trove.new()
	self._trove = trove

	-- Signals
	self.OnMatchReady = trove:Construct(Signal) -- fires MatchData
	self.OnPlayerQueued = trove:Construct(Signal) -- fires QueueEntry
	self.OnPlayerDequeued = trove:Construct(Signal) -- fires Player

	-- When another server forms a match, check if our local players are in it
	trove:Connect(self._networking.OnMatchFormed, function(payload)
		self:_handleRemoteMatch(payload)
	end)

	-- Auto-retry failed teleports
	trove:Add(Teleporter.listenForFailedTeleports())

	-- Auto-cleanup when players leave
	trove:Connect(Players.PlayerRemoving, function(player: Player)
		self:StopQueue(player)
		self._region:clearCache(player.UserId)
	end)

	return self
end

-- ============================================================================
-- Public API: Queue
-- ============================================================================

--[[
	Queue a player or group for matchmaking.

	matchup:QueuePlayer(player, "Ranked", "1v1", 1200)
	matchup:QueuePlayer({ player1, player2 }, "Ranked", "2v2", 1300)
	matchup:QueuePlayer(player, "Ranked", "2v2", 1200, "Soul Reapers")

	ELO is optional; defaults to config.defaultElo (1000).
	Faction is optional; when set, enables faction-based matching.
	Returns a Promise<QueueEntry>.
]]
function Matchup.QueuePlayer(
	self: Matchup,
	playerOrPlayers: Player | { Player },
	mode: string,
	subMode: string,
	elo: number?,
	faction: string?
)
	local players: { Player } = if typeof(playerOrPlayers) == "Instance"
		then { playerOrPlayers :: Player }
		else playerOrPlayers :: { Player }

	-- Reject if any player is already queued
	for _, player in players do
		if self._queue:isQueued(player.UserId) then
			return Promise.reject(`{player.Name} is already in queue`)
		end
	end

	-- Non-faction mode: reject if group exceeds team size
	-- Faction mode: game server handles the split, so no group size check
	if not faction then
		local teamSize, _numTeams = Matcher.parseSubMode(subMode)
		if #players > teamSize then
			return Promise.reject(`Group size ({#players}) exceeds team size ({teamSize}) for sub-mode "{subMode}"`)
		end
	end

	return self._region:getRegion(players[1]):andThen(function(region: number)
		local queueKey = `{mode}:{subMode}:{region}`

		local entry: Types.QueueEntry = {
			id = HttpService:GenerateGUID(false),
			players = players,
			serverId = self._serverId,
			mode = mode,
			subMode = subMode,
			elo = elo or self._defaultElo,
			region = region,
			enqueuedAt = os.clock(),
			faction = faction,
		}

		-- Local queue (for tracking + local-only matching fallback)
		self._queue:insert(queueKey, entry)

		-- Track this queue key for polling
		if not self._activeQueueKeys[queueKey] then
			self._activeQueueKeys[queueKey] = true
			if self._crossServer then
				self._networking:subscribe(queueKey)
			end
		end

		self.OnPlayerQueued:Fire(entry)
		logger:AtDebug():Log(`Queued {#players} player(s) for {mode}/{subMode} (ELO {entry.elo})`)

		-- Cross-server: also write to MemoryStore
		if self._crossServer then
			return self._remoteQueue:enqueue(queueKey, entry):andThen(function()
				return entry
			end)
		end

		return entry
	end)
end

--[[
	Remove a player or group from the queue.
	If a player is in a group entry, the entire group is removed.

	matchup:StopQueue(player)
	matchup:StopQueue({ player1, player2 })
]]
function Matchup.StopQueue(self: Matchup, playerOrPlayers: Player | { Player })
	local players: { Player } = if typeof(playerOrPlayers) == "Instance"
		then { playerOrPlayers :: Player }
		else playerOrPlayers :: { Player }

	for _, player in players do
		local queueKey = self._queue:getPlayerQueueKey(player.UserId)
		local removed = self._queue:removePlayer(player)

		if removed then
			self.OnPlayerDequeued:Fire(player)

			-- Cross-server: also remove from MemoryStore
			if self._crossServer and queueKey then
				self._remoteQueue:dequeue(queueKey, removed.id)
			end
		end
	end
end

--[[
	Set a callback that resolves the game placeId for a match.
	Called during cross-server matching before reserving a server.
	Falls back to the config gamePlaceId if not set.

	matchup:SetGamePlaceResolver(function(mode, subMode)
		if subMode == "2v2" then return 123456789 end
		return 987654321
	end)
]]
function Matchup.SetGamePlaceResolver(self: Matchup, fn: (mode: string, subMode: string) -> number)
	self._gamePlaceResolver = fn
end

-- ============================================================================
-- Public API: Matchmaking loop
-- ============================================================================

-- Start the matchmaking polling loop.
function Matchup.StartMatchmaking(self: Matchup)
	if self._running then
		return
	end
	self._running = true

	self._pollPromise = Promise.defer(function(resolve, _, onCancel)
		logger:AtInfo():Log("Matchmaking started")

		local cancelled = false
		onCancel(function()
			cancelled = true
		end)

		while not cancelled do
			for queueKey in self._activeQueueKeys do
				if cancelled then
					break
				end

				if self._crossServer then
					self:_drainRemoteQueue(queueKey)
				else
					self:_drainLocalQueue(queueKey)
				end
			end
			Promise.delay(self._pollInterval):await()
		end

		resolve()
	end)
end

-- Stop the matchmaking polling loop.
function Matchup.StopMatchmaking(self: Matchup)
	if not self._running then
		return
	end
	self._running = false

	if self._pollPromise then
		self._pollPromise:cancel()
		self._pollPromise = nil
	end

	logger:AtInfo():Log("Matchmaking stopped")
end

-- Destroy the matchmaker and release all resources.
function Matchup.Destroy(self: Matchup)
	self:StopMatchmaking()
	self._trove:Destroy()
	self._queue:destroy()
	self._remoteQueue:destroy()
	self._matchStore:destroy()
	self._networking:destroy()
	self._region:destroy()
end

-- ============================================================================
-- Internal: detect faction mode
-- ============================================================================

-- Check if any entry in the list has a faction set.
local function hasFactions(entries: { Types.QueueEntry }): boolean
	for _, entry in entries do
		if entry.faction then
			return true
		end
	end
	return false
end

-- ============================================================================
-- Internal: local-only matching
-- ============================================================================

function Matchup._drainLocalQueue(self: Matchup, queueKey: string)
	while true do
		local entries = self._queue:getEntries(queueKey)
		if not entries or #entries == 0 then
			break
		end

		local subMode = entries[1].subMode
		local matchData, consumed

		if hasFactions(entries) then
			matchData, consumed = Matcher.tryMatchFaction(entries, subMode, self._minBenchSize, self._benchDecayRate)
		else
			matchData, consumed = Matcher.tryMatch(entries, subMode)
		end

		if not matchData or not consumed then
			break
		end

		self._queue:removeBatch(queueKey, consumed)
		self.OnMatchReady:Fire(matchData)
	end
end

-- ============================================================================
-- Internal: cross-server matching
-- ============================================================================

--[[
	Read entries from MemoryStore (all servers), run matching, then:
	1. Reserve a game server (bail if this fails — entries stay queued)
	2. Write match data to MatchStore (keyed by access code)
	3. Remove consumed entries from both MemoryStore and local queue
	4. Broadcast MatchFormed so other servers teleport their players
	5. Fire OnMatchReady with full MatchData including reservedCode
]]
function Matchup._drainRemoteQueue(self: Matchup, queueKey: string)
	local ok, entries = self._remoteQueue:getEntries(queueKey):await()
	if not ok or not entries or #entries == 0 then
		return
	end

	local subMode = entries[1].subMode
	local matchData, consumed

	if hasFactions(entries) then
		matchData, consumed = Matcher.tryMatchFaction(entries, subMode, self._minBenchSize, self._benchDecayRate)
	else
		matchData, consumed = Matcher.tryMatch(entries, subMode)
	end

	if not matchData or not consumed then
		return
	end

	-- Resolve the target placeId via callback or config default
	local gamePlaceId = self._gamePlaceId
	if self._gamePlaceResolver then
		gamePlaceId = self._gamePlaceResolver(matchData.mode, matchData.subMode)
	end

	-- Reserve a server before committing — if this fails, entries stay queued
	local reserveOk, reservedCode = Teleporter.reserveServer(gamePlaceId):await()
	if not reserveOk then
		logger:AtError():Log(`Failed to reserve server for match {matchData.id}`)
		return
	end
	matchData.reservedCode = reservedCode
	matchData.gamePlaceId = gamePlaceId

	-- Persist match data to MemoryStore keyed by access code.
	-- The game server reads it via game.PrivateServerId (no TeleportData needed).
	self._matchStore:writeMatch(reservedCode, matchData)

	-- Collect the entry IDs that were consumed
	local consumedIds: { string } = {}
	for _, idx in consumed do
		table.insert(consumedIds, entries[idx].id)
	end

	-- Remove from MemoryStore
	self._remoteQueue:dequeueBatch(queueKey, consumedIds)

	-- Remove any of our local entries that were consumed
	for _, entryId in consumedIds do
		self._queue:removeEntry(queueKey, entryId)
	end

	-- Notify other servers so they can teleport their local players
	self._networking:publishMatchFormed(queueKey, {
		matchId = matchData.id,
		entryIds = consumedIds,
		reservedCode = reservedCode,
		gamePlaceId = gamePlaceId,
	})

	self.OnMatchReady:Fire(matchData)
end

--[[
	Handle a MatchFormed message from another server.
	Remove any locally-queued players that were consumed,
	and fire OnMatchReady so the consumer can teleport them.
]]
function Matchup._handleRemoteMatch(
	self: Matchup,
	payload: {
		matchId: string,
		entryIds: { string },
		reservedCode: string,
		gamePlaceId: number?,
	}
)
	local localPlayers: { Player } = {}
	local mode, subMode = "", ""
	local region = 0

	for _, entryId in payload.entryIds do
		for queueKey in self._activeQueueKeys do
			local removed = self._queue:removeEntry(queueKey, entryId)
			if removed then
				mode = removed.mode
				subMode = removed.subMode
				region = removed.region
				for _, player in removed.players do
					table.insert(localPlayers, player)
					self.OnPlayerDequeued:Fire(player)
				end
				break
			end
		end
	end

	if #localPlayers > 0 then
		logger:AtInfo():Log(`Remote match {payload.matchId} includes {#localPlayers} local player(s)`)

		self.OnMatchReady:Fire({
			id = payload.matchId,
			mode = mode,
			subMode = subMode,
			teams = { localPlayers },
			region = region,
			createdAt = os.clock(),
			reservedCode = payload.reservedCode,
			gamePlaceId = payload.gamePlaceId,
		} :: Types.MatchData)
	end
end

-- Re-export
Matchup.Match = Match
Matchup.MatchStore = MatchStore
Matchup.Teleporter = Teleporter
Matchup.Types = Types

return Matchup
