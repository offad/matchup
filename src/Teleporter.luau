--!strict
--[[
	TeleportService utilities for reserved-server matchmaking.

	Stateless module — no constructor needed.
	Used by the matchmaker to reserve servers, and by the consumer
	to teleport players and read match data on the game server.
]]
local TeleportService = game:GetService("TeleportService")

local Packages = script.Parent.Parent

local Log = require(Packages.Log)
local Promise = require(Packages.Promise)

local logger = Log.new()

local MAX_RETRIES = 3
local RETRY_DELAY = 1

local Teleporter = {}

-- Reserve a new server. Retries up to MAX_RETRIES times with delay between attempts.
function Teleporter.reserveServer(placeId: number)
	return Promise.retryWithDelay(function()
		return Promise.new(function(resolve, reject)
			local ok, accessCode = pcall(TeleportService.ReserveServer, TeleportService, placeId)

			if ok then
				logger:AtDebug():Log(`Reserved server for place {placeId}`)
				resolve(accessCode)
			else
				logger:AtWarning():Log(`Reserve server attempt failed: {accessCode}`)
				reject(accessCode)
			end
		end)
	end, MAX_RETRIES, RETRY_DELAY):catch(function(err)
		logger:AtError():Log(`Failed to reserve server after {MAX_RETRIES} attempts: {err}`)
		return Promise.reject(err)
	end)
end

-- Teleport players to a reserved server. Retries up to MAX_RETRIES times with delay.
function Teleporter.teleport(placeId: number, accessCode: string, players: { Player }, teleportData: { [string]: any }?)
	return Promise.retryWithDelay(function()
		return Promise.new(function(resolve, reject)
			local options = Instance.new("TeleportOptions")
			options.ReservedServerAccessCode = accessCode

			if teleportData then
				options:SetTeleportData(teleportData)
			end

			local ok, err = pcall(TeleportService.TeleportAsync, TeleportService, placeId, players, options)

			if ok then
				logger:AtDebug():Log(`Teleported {#players} player(s) to place {placeId}`)
				resolve()
			else
				logger:AtWarning():Log(`Teleport attempt failed: {err}`)
				reject(err)
			end
		end)
	end, MAX_RETRIES, RETRY_DELAY):catch(function(err)
		logger:AtError():Log(`Teleport failed after {MAX_RETRIES} attempts: {err}`)
		return Promise.reject(err)
	end)
end

--[[
	Listen for TeleportInitFailed and automatically retry.
	Catches failures that happen *after* TeleportAsync returns
	(e.g. network hiccups, target server not ready).
	Returns the RBXScriptConnection so it can be added to a Trove.
]]
function Teleporter.listenForFailedTeleports(): RBXScriptConnection
	return TeleportService.TeleportInitFailed:Connect(
		function(
			player: Player,
			_teleportResult: Enum.TeleportResult,
			errorMessage: string,
			placeId: number,
			teleportOptions: TeleportOptions
		)
			logger:AtWarning():Log(`TeleportInitFailed for {player.Name}: {errorMessage}`)

			Promise.retryWithDelay(function()
				return Promise.new(function(resolve, reject)
					local ok, err =
						pcall(TeleportService.TeleportAsync, TeleportService, placeId, { player }, teleportOptions)

					if ok then
						logger:AtDebug():Log(`Retry teleport succeeded for {player.Name}`)
						resolve()
					else
						reject(err)
					end
				end)
			end, MAX_RETRIES, RETRY_DELAY):catch(function(err)
				logger:AtError():Log(`Retry teleport for {player.Name} failed after {MAX_RETRIES} attempts: {err}`)
			end)
		end
	)
end

-- Check if the current server is a reserved (match) server.
function Teleporter.isReservedServer(): boolean
	return game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0
end

-- Read teleport data sent to a player via TeleportOptions on the game server.
function Teleporter.getTeleportData(player: Player): { [string]: any }?
	local joinData = player:GetJoinData()
	return joinData.TeleportData
end

return Teleporter
