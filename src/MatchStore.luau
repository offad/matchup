--!strict
--[[
	MemoryStoreHashMap wrapper for persisting match data across servers.

	The hub server writes match data keyed by the reserved server access code.
	The game server reads it back using game.PrivateServerId (which equals
	the access code on reserved servers), so no TeleportData is needed.
	Uses userIds instead of Player refs for cross-server serialization.
]]
local HttpService = game:GetService("HttpService")
local MemoryStoreService = game:GetService("MemoryStoreService")
local Players = game:GetService("Players")

local Packages = script.Parent.Parent

local Log = require(Packages.Log)
local Promise = require(Packages.Promise)

local Types = require(script.Parent.Types)

local logger = Log.new()

local DEFAULT_EXPIRATION = 1200

local MatchStore = {}
MatchStore.__index = MatchStore

type MatchStore = typeof(setmetatable(
	{} :: {
		_map: MemoryStoreHashMap,
		_expiration: number,
	},
	MatchStore
))

function MatchStore.new(expirationSeconds: number?)
	local self = setmetatable({} :: any, MatchStore)
	self._map = MemoryStoreService:GetHashMap("matchup:matches")
	self._expiration = expirationSeconds or DEFAULT_EXPIRATION
	return self
end

-- Convert MatchData (Player refs) to SerializedMatchData (userIds).
function MatchStore.serializeMatchData(matchData: Types.MatchData): Types.SerializedMatchData
	local teams: { { number } } = {}
	for i, team in matchData.teams do
		teams[i] = {}
		for _, player in team do
			table.insert(teams[i], player.UserId)
		end
	end

	return {
		id = matchData.id,
		mode = matchData.mode,
		subMode = matchData.subMode,
		region = matchData.region,
		createdAt = matchData.createdAt,
		reservedCode = matchData.reservedCode,
		teams = teams,
		gamePlaceId = matchData.gamePlaceId,
	}
end

-- Convert SerializedMatchData (userIds) back to MatchData (Player refs).
-- Only includes players present on this server.
function MatchStore.deserializeMatchData(serialized: Types.SerializedMatchData): Types.MatchData
	local teams: { { Player } } = {}
	for i, userIds in serialized.teams do
		teams[i] = {}
		for _, userId in userIds do
			local player = Players:GetPlayerByUserId(userId)
			if player then
				table.insert(teams[i], player)
			end
		end
	end

	return {
		id = serialized.id,
		mode = serialized.mode,
		subMode = serialized.subMode,
		region = serialized.region,
		createdAt = serialized.createdAt,
		reservedCode = serialized.reservedCode,
		teams = teams,
		gamePlaceId = serialized.gamePlaceId,
	}
end

--[[
	Write match data to MemoryStore, keyed by the reserved server access code.
	On the game server, game.PrivateServerId == accessCode, so no TeleportData needed.
]]
function MatchStore.writeMatch(self: MatchStore, accessCode: string, matchData: Types.MatchData)
	local serialized = MatchStore.serializeMatchData(matchData)
	local json = HttpService:JSONEncode(serialized)

	return Promise.new(function(resolve, reject)
		local ok, err = pcall(self._map.SetAsync, self._map, accessCode, json, self._expiration)

		if ok then
			logger:AtDebug():Log(`MatchStore: wrote match {matchData.id} (key={accessCode})`)
			resolve()
		else
			logger:AtError():Log(`MatchStore: failed to write match {matchData.id}: {err}`)
			reject(err)
		end
	end)
end

--[[
	Read match data from MemoryStore.
	On the game server, call with game.PrivateServerId to discover match data
	without needing any TeleportData.
]]
function MatchStore.readMatch(self: MatchStore, accessCode: string)
	return Promise.new(function(resolve, reject)
		local ok, result = pcall(self._map.GetAsync, self._map, accessCode)

		if ok then
			if result then
				local serialized: Types.SerializedMatchData = HttpService:JSONDecode(result)
				resolve(MatchStore.deserializeMatchData(serialized))
			else
				resolve(nil)
			end
		else
			logger:AtError():Log(`MatchStore: failed to read match (key={accessCode}): {result}`)
			reject(result)
		end
	end)
end

--[[
	Read match data and wait for all expected players to arrive.
	Resolves with fully hydrated MatchData once every player has joined.
	If the timeout is reached, resolves with whoever is present.

	On the game server:
		matchStore:waitForMatch(game.PrivateServerId, 30)
]]
function MatchStore.waitForMatch(self: MatchStore, accessCode: string, timeout: number?)
	local waitTimeout = timeout or 30

	return Promise.new(function(resolve, reject)
		local ok, json = pcall(self._map.GetAsync, self._map, accessCode)
		if not ok then
			reject(json)
			return
		end
		if not json then
			reject("No match data found for key " .. accessCode)
			return
		end
		resolve(HttpService:JSONDecode(json) :: Types.SerializedMatchData)
	end):andThen(function(serialized: Types.SerializedMatchData)
		-- Collect all expected userIds
		local expectedIds: { number } = {}
		for _, team in serialized.teams do
			for _, userId in team do
				table.insert(expectedIds, userId)
			end
		end

		local function allPresent(): boolean
			for _, userId in expectedIds do
				if not Players:GetPlayerByUserId(userId) then
					return false
				end
			end
			return true
		end

		-- If everyone is already here, resolve immediately
		if allPresent() then
			return MatchStore.deserializeMatchData(serialized)
		end

		-- Wait for remaining players
		return Promise.new(function(innerResolve, _, onCancel)
			local resolved = false
			local conn: RBXScriptConnection? = nil

			local function tryResolve()
				if resolved then
					return
				end
				if allPresent() then
					resolved = true
					if conn then
						(conn :: RBXScriptConnection):Disconnect()
					end
					innerResolve(MatchStore.deserializeMatchData(serialized))
				end
			end

			conn = Players.PlayerAdded:Connect(function()
				tryResolve()
			end)

			onCancel(function()
				if conn then
					(conn :: RBXScriptConnection):Disconnect()
				end
			end)

			-- Check again in case someone joined between our check and the connection
			tryResolve()
		end)
			:timeout(waitTimeout)
			:catch(function()
				-- On timeout, resolve with whoever is present
				logger
					:AtWarning()
					:Log(`waitForMatch timed out after {waitTimeout}s, resolving with {#expectedIds} expected players`)
				return MatchStore.deserializeMatchData(serialized)
			end)
	end)
end

-- Remove match data from MemoryStore.
function MatchStore.removeMatch(self: MatchStore, accessCode: string)
	return Promise.new(function(resolve)
		local ok, err = pcall(self._map.RemoveAsync, self._map, accessCode)

		if not ok then
			logger:AtWarning():Log(`MatchStore: failed to remove match (key={accessCode}): {err}`)
		end
		resolve()
	end)
end

function MatchStore.destroy(_self: MatchStore)
	-- Nothing to clean up; the HashMap persists in MemoryStore
end

return MatchStore
