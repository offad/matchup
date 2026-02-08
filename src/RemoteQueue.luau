--!strict
--[[
	MemoryStoreService SortedMap wrapper for cross-server queue state.

	Entries are serialized to JSON (playerIds, not Player objects).
	One SortedMap per "region:mode:subMode" key, sorted by ELO ascending.
]]
local HttpService = game:GetService("HttpService")
local MemoryStoreService = game:GetService("MemoryStoreService")
local Players = game:GetService("Players")

local Packages = script.Parent.Parent

local Log = require(Packages.Log)
local Promise = require(Packages.Promise)

local Types = require(script.Parent.Types)

local logger = Log.new()

local RemoteQueue = {}
RemoteQueue.__index = RemoteQueue

type RemoteQueue = typeof(setmetatable(
	{} :: {
		_maps: { [string]: MemoryStoreSortedMap },
		_expiration: number,
	},
	RemoteQueue
))

function RemoteQueue.new(expirationSeconds: number?)
	local self = setmetatable({} :: any, RemoteQueue)
	self._maps = {}
	self._expiration = expirationSeconds or 1200
	return self
end

-- Get or create the SortedMap for a queue key.
function RemoteQueue._getMap(self: RemoteQueue, queueKey: string): MemoryStoreSortedMap
	if not self._maps[queueKey] then
		self._maps[queueKey] = MemoryStoreService:GetSortedMap(`matchup:{queueKey}`)
	end
	return self._maps[queueKey]
end

-- Serialize a QueueEntry for MemoryStore (Player refs -> userIds).
local function serialize(entry: Types.QueueEntry): string
	local playerIds = {}
	for _, player in entry.players do
		table.insert(playerIds, player.UserId)
	end

	return HttpService:JSONEncode({
		id = entry.id,
		playerIds = playerIds,
		serverId = entry.serverId,
		mode = entry.mode,
		subMode = entry.subMode,
		elo = entry.elo,
		region = entry.region,
		enqueuedAt = entry.enqueuedAt,
		faction = entry.faction,
	})
end

-- Deserialize a MemoryStore value back into a QueueEntry.
-- Remote players (not on this server) are excluded from the `players` array.
local function deserialize(json: string): Types.QueueEntry
	local data = HttpService:JSONDecode(json)
	local players: { Player } = {}

	for _, userId in data.playerIds do
		local player = Players:GetPlayerByUserId(userId)
		if player then
			table.insert(players, player)
		end
	end

	return {
		id = data.id,
		players = players,
		serverId = data.serverId,
		mode = data.mode,
		subMode = data.subMode,
		elo = data.elo,
		region = data.region,
		enqueuedAt = data.enqueuedAt,
		faction = data.faction,
	}
end

-- Write an entry to MemoryStore. Sort key = ELO.
function RemoteQueue.enqueue(self: RemoteQueue, queueKey: string, entry: Types.QueueEntry)
	local map = self:_getMap(queueKey)

	return Promise.new(function(resolve, reject)
		local ok, err = pcall(map.SetAsync, map, entry.id, serialize(entry), self._expiration, entry.elo)

		if ok then
			logger:AtDebug():Log(`Remote enqueue: {entry.id}`)
			resolve()
		else
			logger:AtError():Log(`Remote enqueue failed: {err}`)
			reject(err)
		end
	end)
end

-- Remove an entry from MemoryStore.
function RemoteQueue.dequeue(self: RemoteQueue, queueKey: string, entryId: string)
	local map = self:_getMap(queueKey)

	return Promise.new(function(resolve)
		local ok, err = pcall(map.RemoveAsync, map, entryId)

		if not ok then
			logger:AtWarning():Log(`Remote dequeue failed for {entryId}: {err}`)
		end
		resolve()
	end)
end

-- Remove multiple entries (best-effort parallel).
function RemoteQueue.dequeueBatch(self: RemoteQueue, queueKey: string, entryIds: { string })
	local promises = {}
	for _, entryId in entryIds do
		table.insert(promises, self:dequeue(queueKey, entryId))
	end
	return Promise.all(promises)
end

--[[
	Fetch entries sorted by ELO ascending (weakest first).
	Returns deserialized QueueEntry objects.
	Remote players in `entry.players` will only include those on this server.
]]
function RemoteQueue.getEntries(self: RemoteQueue, queueKey: string, limit: number?)
	local map = self:_getMap(queueKey)
	local fetchLimit = limit or 100

	return Promise.new(function(resolve, reject)
		local ok, result = pcall(map.GetRangeAsync, map, Enum.SortDirection.Ascending, fetchLimit)

		if ok then
			local entries: { Types.QueueEntry } = {}
			for _, item in result do
				table.insert(entries, deserialize(item.value))
			end
			resolve(entries)
		else
			logger:AtError():Log(`Remote getEntries failed for {queueKey}: {result}`)
			reject(result)
		end
	end)
end

function RemoteQueue.destroy(self: RemoteQueue)
	table.clear(self._maps)
end

return RemoteQueue
