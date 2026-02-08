--!strict

-- A single entry in the matchmaking queue.
export type QueueEntry = {
	id: string,
	players: { Player },
	serverId: string,
	mode: string,
	subMode: string,
	elo: number,
	region: number,
	enqueuedAt: number,
	faction: string?, -- faction name for faction-based modes
}

-- Emitted when a match is formed.
export type MatchData = {
	id: string,
	mode: string,
	subMode: string,
	teams: { { Player } },
	region: number,
	createdAt: number,
	reservedCode: string?, -- present when cross-server reserves a game server
	gamePlaceId: number?, -- place the match is hosted on
}

-- Constructor config for Matchup.new().
export type MatchupConfig = {
	pollInterval: number?, -- seconds between match attempts (default: 2)
	defaultElo: number?, -- ELO assigned when none is provided (default: 1000)
	crossServer: boolean?, -- enable cross-server matching (default: true)
	queueExpiration: number?, -- seconds before MemoryStore entries expire (default: 1200)
	gamePlaceId: number?, -- place to reserve servers in (default: game.PlaceId)
	minBenchSize: number?, -- min bench per faction before match forms (default: 0)
	benchDecayRate: number?, -- seconds per 1 bench slot reduction (default: 30)
	matchExpiration: number?, -- MemoryStore TTL for match data (default: 1200)
}

-- Serialized match data for MemoryStore persistence (userIds instead of Player refs).
export type SerializedMatchData = {
	id: string,
	mode: string,
	subMode: string,
	region: number,
	createdAt: number,
	reservedCode: string?,
	teams: { { number } }, -- userIds per team/faction
	gamePlaceId: number?,
}

return nil
