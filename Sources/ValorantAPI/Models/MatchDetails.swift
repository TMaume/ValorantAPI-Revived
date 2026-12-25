import Foundation
import HandyOperators
import ErgonomicCodable

public struct MatchDetails: Codable, Identifiable, Sendable {
	public var matchInfo: MatchInfo
	public var players: [Player]
	public var teams: [Team]
	public var roundResults: [RoundResult]
	public var kills: [Kill]
	
	public var id: Match.ID { matchInfo.id }
	
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		matchInfo = try container.decodeValue(forKey: .matchInfo)
		players = try container.decodeIfPresent([Player].self, forKey: .players) ?? []
		teams = try container.decodeIfPresent([Team].self, forKey: .teams) ?? []
		roundResults = (try container.decodeIfPresent([_RoundResult].self, forKey: .roundResults) ?? [])
			.map(\.result)
		kills = try container.decodeIfPresent([Kill].self, forKey: .kills) ?? []
	}
}

extension MatchDetails {
	/// Orders teams from 1st to last place across both 2-team and multi-team modes (e.g. Gauntlet, Deathmatch).
	public static func rankTeams(_ teams: [Team], players: [Player] = []) -> [Team] {
		let teamScores: [Team.ID: Int] = players.reduce(into: [:]) {
			$0[$1.teamID, default: 0] += $1.score
		}
		return teams.sorted { lhs, rhs in
			if let lhsRank = lhs.placement, let rhsRank = rhs.placement, lhsRank > 0, rhsRank > 0, lhsRank != rhsRank {
				return lhsRank < rhsRank
			}
			if lhs.won != rhs.won {
				return lhs.won && !rhs.won
			}
			if let lhsHP = lhs.health?.ending, let rhsHP = rhs.health?.ending, lhsHP != rhsHP {
				return lhsHP > rhsHP
			}
			if lhs.pointCount != rhs.pointCount {
				return lhs.pointCount > rhs.pointCount
			}
			if lhs.roundsPlayed != rhs.roundsPlayed {
				return lhs.roundsPlayed > rhs.roundsPlayed
			}
			if lhs.roundsWon != rhs.roundsWon {
				return lhs.roundsWon > rhs.roundsWon
			}
			let lhsScore = teamScores[lhs.id, default: 0]
			let rhsScore = teamScores[rhs.id, default: 0]
			if lhsScore != rhsScore {
				return lhsScore > rhsScore
			}
			if let lhsNum = lhs.teamNumber, let rhsNum = rhs.teamNumber, lhsNum != rhsNum {
				return lhsNum < rhsNum
			}
			return lhs.id.rawID < rhs.id.rawID
		}
	}
	
	/// Teams sorted from 1st place to last place.
	public func rankedTeams() -> [Team] {
		Self.rankTeams(teams, players: players)
	}
	
	/// 1-based placement of the given team (`1` = 1st place), if present in `teams`.
	public func placement(of teamID: Team.ID) -> Int? {
		if let explicit = teams.first(where: { $0.id == teamID })?.placement, explicit > 0 {
			return explicit
		}
		return rankedTeams().firstIndex { $0.id == teamID }.map { $0 + 1 }
	}
	
	/// - returns (hardcoded) information on round structure, if game mode is known to work in rounds
	public var roundStructure: RoundStructure? {
		switch matchInfo.modeID {
		case .standard:
			return .init(roundsPerHalf: 12, hasEqualOvertime: true)
		case .spikeRush:
			return .init(roundsPerHalf: 3)
		case .replication, .swiftplay:
			return .init(roundsPerHalf: 4)
		default:
			return nil
		}
	}
	
	public struct RoundStructure: Sendable {
		public var roundsPerHalf: Int
		public var hasEqualOvertime = false
		
		public func areRolesSwapped(inRound round: Int) -> Bool {
			if round < roundsPerHalf * 2 {
				return round >= roundsPerHalf
			} else if hasEqualOvertime {
				return round % 2 == 1
			} else {
				return true
			}
		}
	}
}

public protocol BasicMatchInfo {
	var id: Match.ID { get }
	var provisioningFlowID: ProvisioningFlow.ID { get }
	var queueID: QueueID? { get }
	var modeID: GameMode.ID { get }
	var mapID: MapID { get }
	var isRanked: Bool { get }
}

// @SpecialOptional from ErgonomicCodable is a value wrapper lacking Sendable
public struct MatchInfo: Codable, Identifiable, BasicMatchInfo, @unchecked Sendable {
	public var id: Match.ID
	public var mapID: MapID
	public var gameVersion: String
	public var gameLengthMillis: Int
	public var gameStart: Date
	public var provisioningFlowID: ProvisioningFlow.ID
	public var isCompleted: Bool
	@SpecialOptional(.emptyString)
	public var queueID: QueueID?
	public var modeID: GameMode.ID
	public var isRanked: Bool
	public var seasonID: Season.ID
	public var gamePodID: String?
	
	public var gameLength: TimeInterval {
		TimeInterval(gameLengthMillis) / 1000
	}
	
	private enum CodingKeys: String, CodingKey {
		case id = "matchId"
		case mapID = "mapId"
		case gameVersion
		case gameLengthMillis
		case gameStart = "gameStartMillis"
		case provisioningFlowID
		case isCompleted
		case queueID
		case modeID = "gameMode"
		case isRanked
		case seasonID = "seasonId"
		case gamePodID = "gamePodId"
	}
}

// @SpecialOptional from ErgonomicCodable is a value wrapper lacking Sendable
public struct Team: Identifiable, Codable, @unchecked Sendable {
	public typealias ID = ObjectID<Self, String>
	
	public var id: ID
	public var teamNumber: Int?
	public var won: Bool
	public var placement: Int?
	public var roundsPlayed, roundsWon: Int
	public var pointCount: Int
	public var health: Health?
	@SpecialOptional(.emptyString)
	public var mvp: Player.ID?
	
	public struct Health: Codable, Hashable, Sendable {
		public var starting: Int
		public var ending: Int
		
		private enum CodingKeys: String, CodingKey {
			case starting = "tempSH"
			case ending = "tempEH"
		}
	}
	
	private enum CodingKeys: String, CodingKey {
		case id = "teamId"
		case teamNumber
		case won
		case placement = "tempR"
		case roundsPlayed
		case roundsWon
		case pointCount = "numPoints"
		case health = "tempHI"
		case mvp
	}
}

public extension Team.ID {
	static let blue = Self("Blue")!
	static let red = Self("Red")!
	static let neutral = Self("Neutral")!
}

public struct RoundResult: Codable, Sendable {
	public var number: Int
	
	public var outcome: Outcome
	public var outcomeCode: String
	public var ceremony: String
	public var winningTeam: Team.ID
	public var winningTeamRole: String? = nil
	public var firstBloodPlayer: Player.ID? = nil
	
	public var playerEconomies: [PlayerEconomy]?
	public var playerScores: [PlayerScore]?
	public var playerStats: [PlayerStats]
	
	public var plantSite: String?
	public var plant: BombAction?
	public var defusal: BombAction?
	
	public struct BombAction: Codable, Sendable {
		public var roundTimeMillis: Int
		public var position: Position
		public var playerLocations: [PlayerLocation]
		public var actor: Player.ID
	}
	
	// @SpecialOptional from ErgonomicCodable is a value wrapper lacking Sendable
	public struct PlayerEconomy: Codable, @unchecked Sendable {
		public var subject: Player.ID?
		public var spent, remaining: Int
		public var loadoutValue: Int
		@SpecialOptional(.emptyString)
		public var weapon: Weapon.ID?
		@SpecialOptional(.emptyString)
		public var armor: Armor.ID?
		// no info on sidearms unfortunately
	}
	
	public struct PlayerScore: Codable, Sendable {
		public var subject: Player.ID
		public var score: Int
	}
	
	public struct PlayerStats: Codable, Sendable {
		public var subject: Player.ID
		
		public var kills: [Kill]
		public var damageDealt: [Damage]
		public var combatScore: Int
		public var economy: PlayerEconomy
		
		public var wasAFK: Bool
		public var wasPenalized: Bool
		public var stayedInSpawn: Bool
		
		private enum CodingKeys: String, CodingKey {
			case subject
			
			case kills
			case damageDealt = "damage"
			case combatScore = "score"
			case economy
			// there's also a key here 'abilities' whose nested values always seem to be null, at least in the games i checked lol
			
			case wasAFK = "wasAfk"
			case wasPenalized
			case stayedInSpawn
		}
		
		public struct Damage: Codable, Sendable {
			public var receiver: Player.ID
			public var damage: Int
			public var headshots: Int
			public var bodyshots: Int
			public var legshots: Int
		}
	}
	
	// This actually handles the timer expired case, unlike the outcome code.
	public struct Outcome: SimpleRawWrapper {
		public static let eliminated = Self("Eliminated")
		public static let timerExpired = Self("Round timer expired")
		public static let bombDetonated = Self("Bomb detonated")
		public static let bombDefused = Self("Bomb defused")
		public static let surrendered = Self("Surrendered")
		
		public var rawValue: String
		
		public init(_ rawValue: String) {
			self.rawValue = rawValue
		}
	}
}

public struct PlayerLocation: Codable, Sendable {
	public var subject: Player.ID
	/// in radians
	public var angle: Double
	public var position: Position
	
	private enum CodingKeys: String, CodingKey {
		case subject
		case angle = "viewRadians"
		case position = "location"
	}
}

public struct Position: Codable, Hashable, Sendable {
	public var x, y: Double
}

// @SpecialOptional from ErgonomicCodable is a value wrapper lacking Sendable
public struct Kill: Codable, @unchecked Sendable {
	public var round: Int?
	public var roundTimeMillis: Int
	public var gameTimeMillis: Int
	
	@SpecialOptional(.emptyString)
	public var killer: Player.ID?
	public var victim: Player.ID
	public var assistants: [Player.ID]
	
	public var victimPosition: Position
	public var playerLocations: [PlayerLocation]
	public var finishingDamage: Damage
	
	private enum CodingKeys: String, CodingKey {
		case round
		case roundTimeMillis = "roundTime"
		case gameTimeMillis = "gameTime"
		
		case killer
		case victim
		case assistants
		
		case victimPosition = "victimLocation"
		case playerLocations
		case finishingDamage
	}
	
	public struct Damage: Codable, Sendable {
		public var type: DamageType
		/// weapon id or ability name/"id", not sure about fall damage
		public var source: String
		public var wasInSecondaryFireMode: Bool
		
		private static let abilityAliases: [String: String] = [
			// riot changed this at some point…
			"GrenadeAbility": "Grenade",
			"Primary": "Grenade",
		]
		
		/// if this damage was dealt using an ability, this takes care of remapping riot's ever-changing aliases to the ability slot names
		public var remappedAbilitySlot: String {
			Self.abilityAliases[source] ?? source
		}
		
		private enum CodingKeys: String, CodingKey {
			case type = "damageType"
			case source = "damageItem"
			case wasInSecondaryFireMode = "isSecondaryFireMode"
		}
		
		public struct DamageType: SimpleRawWrapper {
			public static let bomb = Self("Bomb")
			public static let weapon = Self("Weapon")
			public static let melee = Self("Melee")
			public static let ability = Self("Ability")
			public static let fall = Self("Fall")
			// golden gun?
			
			public var rawValue: String
			
			public init(_ rawValue: String) {
				self.rawValue = rawValue
			}
		}
	}
}

// Codable sure is a pain sometimes

private struct _RoundResult: Decodable {
	var result: RoundResult
	
	init(from decoder: Decoder) throws {
		let container = try decoder.singleValueContainer()
		if decoder.isDecodingFromRiot {
			result = try container.decode(APIRoundResult.self)
				.makeModel()
		} else {
			result = try container.decode(RoundResult.self)
		}
	}
}

private struct APIRoundResult: Decodable {
	var number: Int
	
	var outcome: RoundResult.Outcome
	var outcomeCode: String?
	var ceremony: String?
	var winningTeam: Team.ID?
	var winningTeamRole: String?
	var firstBloodPlayer: String?
	
	var playerEconomies: [RoundResult.PlayerEconomy]?
	var playerScores: [RoundResult.PlayerScore]?
	var playerStats: [RoundResult.PlayerStats]?
	
	var plantSite: String?
	var plantTimeMillis: Int?
	var plantLocation: Position?
	var plantPlayerLocations: [PlayerLocation]?
	var planter: Player.ID?
	
	var defuseTimeMillis: Int?
	var defuseLocation: Position?
	var defusePlayerLocations: [PlayerLocation]?
	var defuser: Player.ID?
	
	func makeModel() -> RoundResult {
		.init(
			number: number,
			outcome: outcome,
			outcomeCode: outcomeCode ?? "",
			ceremony: ceremony ?? "",
			winningTeam: (winningTeam?.rawID.isEmpty == false ? winningTeam : nil) ?? .neutral,
			winningTeamRole: winningTeamRole.flatMap { role in
				let trimmed = role.trimmingCharacters(in: .whitespacesAndNewlines)
				return (!trimmed.isEmpty && trimmed.caseInsensitiveCompare("None") != .orderedSame) ? trimmed : nil
			},
			firstBloodPlayer: firstBloodPlayer.flatMap {
				Player.ID($0.trimmingCharacters(in: .whitespacesAndNewlines))
			},
			playerEconomies: playerEconomies,
			playerScores: playerScores,
			playerStats: playerStats ?? [],
			plantSite: (plantSite?.isEmpty == false) ? plantSite : nil,
			plant: planter.map {
				.init(
					roundTimeMillis: plantTimeMillis ?? 0,
					position: plantLocation ?? .init(x: 0, y: 0),
					playerLocations: plantPlayerLocations ?? [],
					actor: $0
				)
			},
			defusal: defuser.map {
				.init(
					roundTimeMillis: defuseTimeMillis ?? 0,
					position: defuseLocation ?? .init(x: 0, y: 0),
					playerLocations: defusePlayerLocations ?? [],
					actor: $0
				)
			}
		)
	}
	
	private enum CodingKeys: String, CodingKey {
		case number = "roundNum"
		
		case outcome = "roundResult"
		case outcomeCode = "roundResultCode"
		case ceremony = "roundCeremony"
		case winningTeam
		case winningTeamRole
		case firstBloodPlayer
		
		case playerEconomies
		case playerScores
		case playerStats
		
		case plantSite
		case plantTimeMillis = "plantRoundTime"
		case plantLocation
		case plantPlayerLocations
		case planter = "bombPlanter"
		
		case defuseTimeMillis = "defuseRoundTime"
		case defuseLocation
		case defusePlayerLocations
		case defuser = "bombDefuser"
	}
}

extension RoundResult.PlayerEconomy {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		subject = try container.decodeIfPresent(Player.ID.self, forKey: .subject)
		spent = try container.decodeIfPresent(Int.self, forKey: .spent) ?? 0
		remaining = try container.decodeIfPresent(Int.self, forKey: .remaining) ?? 0
		loadoutValue = try container.decodeIfPresent(Int.self, forKey: .loadoutValue) ?? 0
		_weapon = try container.decodeIfPresent(
			SpecialOptional<EmptyStringOptionalStrategy, Weapon.ID>.self,
			forKey: .weapon
		) ?? .init(.emptyString, wrappedValue: nil)
		_armor = try container.decodeIfPresent(
			SpecialOptional<EmptyStringOptionalStrategy, Armor.ID>.self,
			forKey: .armor
		) ?? .init(.emptyString, wrappedValue: nil)
	}
}

extension RoundResult.PlayerStats {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		subject = try container.decode(Player.ID.self, forKey: .subject)
		kills = try container.decodeIfPresent([Kill].self, forKey: .kills) ?? []
		damageDealt = try container.decodeIfPresent([Damage].self, forKey: .damageDealt) ?? []
		combatScore = try container.decodeIfPresent(Int.self, forKey: .combatScore) ?? 0
		economy = try container.decode(RoundResult.PlayerEconomy.self, forKey: .economy)
		wasAFK = try container.decodeIfPresent(Bool.self, forKey: .wasAFK) ?? false
		wasPenalized = try container.decodeIfPresent(Bool.self, forKey: .wasPenalized) ?? false
		stayedInSpawn = try container.decodeIfPresent(Bool.self, forKey: .stayedInSpawn) ?? false
	}
}

extension Kill {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		round = try container.decodeIfPresent(Int.self, forKey: .round)
		roundTimeMillis = try container.decode(Int.self, forKey: .roundTimeMillis)
		gameTimeMillis = try container.decode(Int.self, forKey: .gameTimeMillis)
		_killer = try container.decodeIfPresent(
			SpecialOptional<EmptyStringOptionalStrategy, Player.ID>.self,
			forKey: .killer
		) ?? .init(.emptyString, wrappedValue: nil)
		victim = try container.decode(Player.ID.self, forKey: .victim)
		assistants = try container.decodeIfPresent([Player.ID].self, forKey: .assistants) ?? []
		victimPosition = try container.decode(Position.self, forKey: .victimPosition)
		playerLocations = try container.decodeIfPresent([PlayerLocation].self, forKey: .playerLocations) ?? []
		finishingDamage = try container.decode(Damage.self, forKey: .finishingDamage)
	}
}
