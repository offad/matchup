--!strict
--[[
	MessagingService wrapper for cross-server notifications.

	Used to broadcast "match formed" events so other servers
	can teleport their local players to the reserved server.
]]
local HttpService = game:GetService("HttpService")
local MessagingService = game:GetService("MessagingService")

local Packages = script.Parent.Parent

local Log = require(Packages.Log)
local Promise = require(Packages.Promise)
local Signal = require(Packages.Signal)
local Trove = require(Packages.Trove)

local logger = Log.new()

local Networking = {}
Networking.__index = Networking

type Networking = typeof(setmetatable(
	{} :: {
		_trove: any,
		_serverId: string,
		_subscriptions: { [string]: any },
		OnMatchFormed: any,
	},
	Networking
))

function Networking.new(serverId: string)
	local self = setmetatable({} :: any, Networking)
	self._trove = Trove.new()
	self._serverId = serverId
	self._subscriptions = {}

	-- Fires when another server formed a match that includes players on this server.
	-- Payload: { matchId, entryIds, reservedCode, gamePlaceId }
	self.OnMatchFormed = self._trove:Construct(Signal)

	return self
end

-- Build a MessagingService topic name from a queue key.
local function buildTopic(queueKey: string): string
	return `matchup:{queueKey}`
end

--[[
	Subscribe to match notifications for a queue key.
	Ignores messages from our own server.
]]
function Networking.subscribe(self: Networking, queueKey: string)
	local topic = buildTopic(queueKey)

	if self._subscriptions[topic] then
		return Promise.resolve()
	end

	return Promise.new(function(resolve)
		local ok, connection = pcall(function()
			return MessagingService:SubscribeAsync(topic, function(message)
				local data = HttpService:JSONDecode(message.Data)

				-- Ignore our own messages
				if data.serverId == self._serverId then
					return
				end

				if data.type == "MatchFormed" then
					self.OnMatchFormed:Fire(data.payload)
				end
			end)
		end)

		if ok then
			self._subscriptions[topic] = connection
			self._trove:Add(connection)
		else
			logger:AtError():Log(`Failed to subscribe to {topic}: {connection}`)
		end
		resolve()
	end)
end

--[[
	Broadcast that a match was formed.
	Other servers will check if they have any of the matched players
	and teleport them to the reserved server.
]]
function Networking.publishMatchFormed(
	self: Networking,
	queueKey: string,
	payload: {
		matchId: string,
		entryIds: { string },
		reservedCode: string,
		gamePlaceId: number?,
	}
)
	local topic = buildTopic(queueKey)

	local message = HttpService:JSONEncode({
		type = "MatchFormed",
		serverId = self._serverId,
		payload = payload,
	})

	return Promise.new(function(resolve)
		local ok, err = pcall(function()
			MessagingService:PublishAsync(topic, message)
		end)

		if not ok then
			logger:AtWarning():Log(`Failed to publish to {topic}: {err}`)
		end
		resolve()
	end)
end

function Networking.destroy(self: Networking)
	self._trove:Destroy()
end

return Networking
