--!strict
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

local Packages = script.Parent.Parent

local Log = require(Packages.Log)
local Promise = require(Packages.Promise)
local Signal = require(Packages.Signal)
local Trove = require(Packages.Trove)

local Matcher = require(script.Matcher)
local Queue = require(script.Queue)
local Region = require(script.Region)
local Types = require(script.Types)

local logger = Log.new()

-- ============================================================================
-- Matchup class
-- ============================================================================

local Matchup = {}
Matchup.__index = Matchup

export type Matchup = typeof(setmetatable(
	{} :: {
		_pollInterval: number,
		_defaultElo: number,
		_queue: typeof(Queue.new()),
		_region: typeof(Region.new()),
		_running: boolean,
		_pollPromise: any?,
		_trove: typeof(Trove.new()),

		OnMatchReady: any,
		OnPlayerQueued: any,
		OnPlayerDequeued: any,
	},
	Matchup
))

-- Create a new matchmaker instance.
--
--   local matchup = Matchup.new({
--       pollInterval = 2,
--       defaultElo = 1000,
--   })
function Matchup.new(config: Types.MatchupConfig?): Matchup
	local cfg = config or {} :: Types.MatchupConfig
	local self = setmetatable({} :: any, Matchup)

	self._pollInterval = cfg.pollInterval or 2
	self._defaultElo = cfg.defaultElo or 1000

	self._queue = Queue.new()
	self._region = Region.new()
	self._running = false
	self._pollPromise = nil

	local trove = Trove.new()
	self._trove = trove

	-- Signals
	self.OnMatchReady = trove:Construct(Signal) -- fires MatchData
	self.OnPlayerQueued = trove:Construct(Signal) -- fires QueueEntry
	self.OnPlayerDequeued = trove:Construct(Signal) -- fires Player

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

-- Queue a player or group for matchmaking.
--
--   matchup:QueuePlayer(player, "Ranked", "1v1", 1200)
--   matchup:QueuePlayer({ player1, player2 }, "Ranked", "2v2", 1300)
--
-- ELO is optional; defaults to config.defaultElo (1000).
-- Returns a Promise<QueueEntry>.
function Matchup.QueuePlayer(
	self: Matchup,
	playerOrPlayers: Player | { Player },
	mode: string,
	subMode: string,
	elo: number?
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

	-- Reject if the group is too large for the sub-mode
	local teamSize, _numTeams = Matcher.parseSubMode(subMode)
	if #players > teamSize then
		return Promise.reject(`Group size ({#players}) exceeds team size ({teamSize}) for sub-mode "{subMode}"`)
	end

	return self._region:getRegion(players[1]):andThen(function(region: number)
		local queueKey = `{mode}:{subMode}:{region}`

		local entry: Types.QueueEntry = {
			id = HttpService:GenerateGUID(false),
			players = players,
			mode = mode,
			subMode = subMode,
			elo = elo or self._defaultElo,
			region = region,
			enqueuedAt = os.clock(),
		}

		self._queue:insert(queueKey, entry)
		self.OnPlayerQueued:Fire(entry)
		logger:AtDebug():Log(`Queued {#players} player(s) for {mode}/{subMode} (ELO {entry.elo})`)
		return entry
	end)
end

-- Remove a player or group from the queue.
-- If a player is in a group entry, the entire group is removed.
--
--   matchup:StopQueue(player)
--   matchup:StopQueue({ player1, player2 })
function Matchup.StopQueue(self: Matchup, playerOrPlayers: Player | { Player })
	local players: { Player } = if typeof(playerOrPlayers) == "Instance"
		then { playerOrPlayers :: Player }
		else playerOrPlayers :: { Player }

	for _, player in players do
		local removed = self._queue:removePlayer(player)
		if removed then
			self.OnPlayerDequeued:Fire(player)
		end
	end
end

-- ============================================================================
-- Public API: Matchmaking loop
-- ============================================================================

-- Start the matchmaking polling loop.
-- Checks all active queues every pollInterval seconds.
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
			for _, queueKey in self._queue:getQueueKeys() do
				if cancelled then
					break
				end
				self:_drainQueue(queueKey)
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
	self._region:destroy()
end

-- ============================================================================
-- Internal: matching
-- ============================================================================

-- Keep forming matches from a queue until no more can be made.
function Matchup._drainQueue(self: Matchup, queueKey: string)
	while true do
		local entries = self._queue:getEntries(queueKey)
		if not entries or #entries == 0 then
			break
		end

		local subMode = entries[1].subMode
		local matchData, consumed = Matcher.tryMatch(entries, subMode)

		if not matchData or not consumed then
			break
		end

		-- Remove consumed entries from the queue
		self._queue:removeBatch(queueKey, consumed)
		self.OnMatchReady:Fire(matchData)
	end
end

-- Re-export
Matchup.Types = Types

return Matchup
