--!strict

-- A single entry in the matchmaking queue.
-- Solo players have 1 item in `players`, groups/parties have N.
export type QueueEntry = {
	id: string,
	players: { Player },
	mode: string,
	subMode: string,
	elo: number,
	region: number,
	enqueuedAt: number,
}

-- Emitted when a match is formed. Contains the final team assignments.
export type MatchData = {
	id: string,
	mode: string,
	subMode: string,
	teams: { { Player } },
	region: number,
	createdAt: number,
}

-- Constructor config for Matchup.new().
export type MatchupConfig = {
	pollInterval: number?, -- seconds between match attempts (default: 2)
	defaultElo: number?, -- ELO assigned when none is provided (default: 1000)
}

return nil
