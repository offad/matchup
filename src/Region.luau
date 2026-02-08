--!strict
local Packages = script.Parent.Parent

local Log = require(Packages.Log)
local Promise = require(Packages.Promise)
local Shards = require(Packages.Shards)

local logger = Log.new()

local Region = {}
Region.__index = Region

type Region = {
	_cache: { [number]: number },
}

function Region.new()
	local self = setmetatable({} :: any, Region)
	self._cache = {}
	return self
end

-- Resolve the geographic shard for a player.
-- Caches the result so subsequent calls are instant.
-- Falls back to -1 ("Other") on failure.
function Region.getRegion(self: Region, player: Player)
	local cached = self._cache[player.UserId]
	if cached then
		return Promise.resolve(cached)
	end

	return Promise.new(function(resolve)
		local ok, shardId = pcall(Shards.getShardForPlayer, player)
		if ok then
			self._cache[player.UserId] = shardId
			resolve(shardId)
		else
			logger:AtWarning():Log(`Region lookup failed for {player.Name}, defaulting to -1`)
			self._cache[player.UserId] = -1
			resolve(-1)
		end
	end)
end

function Region.clearCache(self: Region, userId: number)
	self._cache[userId] = nil
end

function Region.destroy(self: Region)
	table.clear(self._cache)
end

return Region
