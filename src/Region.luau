--!strict
local Packages = script.Parent.Parent

local Log = require(Packages.Log)
local Promise = require(Packages.Promise)
local Shards = require(Packages.Shards)

local logger = Log.new()

local Region = {}
Region.__index = Region

type Region = typeof(setmetatable(
	{} :: {
		_cache: { [number]: number },
	},
	Region
))

function Region.new()
	local self = setmetatable({} :: any, Region)
	self._cache = {}
	return self
end

--[[
	Resolve the geographic region (shard ID) for a player.
	Results are cached for future calls.
	If the lookup fails, resolves to -1 (unknown region).
]]
function Region.getRegion(self: Region, player: Player)
	local cached = self._cache[player.UserId]
	if cached then
		return Promise.resolve(cached)
	end

	-- Not in cache, do the lookup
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
