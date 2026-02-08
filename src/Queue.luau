--!strict
local Types = require(script.Parent.Types)

local Queue = {}
Queue.__index = Queue

type Queue = typeof(setmetatable(
	{} :: {
		-- Queues keyed by "mode:subMode:region" -> sorted array of entries (ELO ascending)
		_queues: { [string]: { Types.QueueEntry } },
		-- Reverse lookup: userId -> queueKey
		_playerMap: { [number]: string },
	},
	Queue
))

function Queue.new()
	local self = setmetatable({} :: any, Queue)
	self._queues = {}
	self._playerMap = {}
	return self
end

-- Insert an entry into sorted position (ascending ELO).
-- Groups all go under the same queue key.
function Queue.insert(self: Queue, queueKey: string, entry: Types.QueueEntry)
	if not self._queues[queueKey] then
		self._queues[queueKey] = {}
	end

	local queue = self._queues[queueKey]
	local insertAt = #queue + 1

	for i, existing in queue do
		if entry.elo < existing.elo then
			insertAt = i
			break
		end
	end

	table.insert(queue, insertAt, entry)

	-- Track every player in the entry
	for _, player in entry.players do
		self._playerMap[player.UserId] = queueKey
	end
end

--[[
	Remove a player from the queue. 
	If the player is in a group entry, the entire group is removed.
	Returns the removed entry, or nil if the player wasn't queued.
]]
function Queue.removePlayer(self: Queue, player: Player): Types.QueueEntry?
	local queueKey = self._playerMap[player.UserId]
	if not queueKey then
		return nil
	end

	local queue = self._queues[queueKey]
	if not queue then
		self._playerMap[player.UserId] = nil
		return nil
	end

	for i = #queue, 1, -1 do
		local entry = queue[i]
		local found = false

		for _, p in entry.players do
			if p.UserId == player.UserId then
				found = true
				break
			end
		end

		if found then
			-- Untrack all players in this entry
			for _, p in entry.players do
				self._playerMap[p.UserId] = nil
			end
			table.remove(queue, i)
			return entry
		end
	end

	self._playerMap[player.UserId] = nil
	return nil
end

-- Remove an entry by its ID and untrack all its players.
function Queue.removeEntry(self: Queue, queueKey: string, entryId: string): Types.QueueEntry?
	local queue = self._queues[queueKey]
	if not queue then
		return nil
	end

	for i, entry in queue do
		if entry.id == entryId then
			for _, player in entry.players do
				self._playerMap[player.UserId] = nil
			end
			table.remove(queue, i)
			return entry
		end
	end

	return nil
end

-- Remove a batch of entries by index (indices must be in ascending order).
-- Untrack all players in those entries.
function Queue.removeBatch(self: Queue, queueKey: string, indices: { number })
	local queue = self._queues[queueKey]
	if not queue then
		return
	end

	-- Remove back-to-front so indices stay valid
	for i = #indices, 1, -1 do
		local idx = indices[i]
		local entry = queue[idx]
		if entry then
			for _, player in entry.players do
				self._playerMap[player.UserId] = nil
			end
			table.remove(queue, idx)
		end
	end
end

-- Check if a player is currently queued.
function Queue.isQueued(self: Queue, userId: number): boolean
	return self._playerMap[userId] ~= nil
end

-- Get the queue key a player is in (or nil).
function Queue.getPlayerQueueKey(self: Queue, userId: number): string?
	return self._playerMap[userId]
end

-- Get the entry array for a queue key (or nil).
function Queue.getEntries(self: Queue, queueKey: string): { Types.QueueEntry }?
	return self._queues[queueKey]
end

-- Iterate all queue keys.
function Queue.getQueueKeys(self: Queue): { string }
	local keys: { string } = {}
	for key in self._queues do
		table.insert(keys, key)
	end
	return keys
end

-- Total number of player-slots across all queues.
function Queue.totalPlayerCount(self: Queue): number
	local count = 0
	for _ in self._playerMap do
		count += 1
	end
	return count
end

function Queue.destroy(self: Queue)
	table.clear(self._queues)
	table.clear(self._playerMap)
end

return Queue
