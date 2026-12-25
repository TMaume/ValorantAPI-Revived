import Foundation
import ErgonomicCodable

public struct LivePregameInfo: Codable, Identifiable, BasicMatchInfo {
	public var id: Match.ID
	
	public var team: TeamInfo
	public var observers: [PlayerInfo]
	public var coaches: [PlayerInfo]
	
	public var enemyTeamSize: Int
	public var enemyTeamLockCount: Int
	public var state: State
	public var mapID: MapID
	public var modeID: GameMode.ID
	@SpecialOptional(.emptyString)
	public var queueID: QueueID?
	public var provisioningFlowID: ProvisioningFlow.ID
	public var isRanked: Bool
	public var nanosecondsRemainingInPhase: Int
	public var gamePodID: String?
	public var mucName: String?
	
	public var timeRemainingInPhase: TimeInterval {
		TimeInterval(nanosecondsRemainingInPhase) / 1e9
	}
	
	public var isShootingRange: Bool {
		provisioningFlowID == .shootingRange || modeID == .practice || mapID.isShootingRange
	}
	
	private enum CodingKeys: String, CodingKey {
		case id = "ID"
		case team = "AllyTeam"
		case observers = "ObserverSubjects"
		case coaches = "MatchCoaches"
		case enemyTeamSize = "EnemyTeamSize"
		case enemyTeamLockCount = "EnemyTeamLockCount"
		case state = "PregameState"
		case mapID = "MapID"
		case modeID = "Mode"
		case queueID = "QueueID"
		case provisioningFlowID = "ProvisioningFlowID"
		case isRanked = "IsRanked"
		case nanosecondsRemainingInPhase = "PhaseTimeRemainingNS"
		case gamePodID = "GamePodID"
		case mucName = "MUCName"
	}
	
	public struct State: SimpleRawWrapper {
		public static let agentSelectActive = Self("character_select_active")
		public static let agentSelectFinished = Self("character_select_finished")
		public static let provisioned = Self("provisioned")
		
		public var rawValue: String
		
		public init(_ rawValue: String) {
			self.rawValue = rawValue
		}
	}
	
	public struct TeamInfo: Codable, Identifiable {
		public var id: Team.ID
		
		public var players: [PlayerInfo]
		
		private enum CodingKeys: String, CodingKey {
			case id = "TeamID"
			case players = "Players"
		}
	}
	
	public struct PlayerInfo: Codable, Identifiable {
		public var id: Player.ID
		
		@SpecialOptional(.emptyString)
		public var agentID: Agent.ID?
		@SpecialOptional(.emptyString)
		public var agentSelectionState: AgentSelectionState?
		public var playerState: PlayerState
		public var identity: Player.Identity
		
		public var isLockedIn: Bool {
			agentSelectionState == .locked
		}
		
		private enum CodingKeys: String, CodingKey {
			case id = "Subject"
			case agentID = "CharacterID"
			case agentSelectionState = "CharacterSelectionState"
			case playerState = "PregamePlayerState"
			case identity = "PlayerIdentity"
		}
		
		public struct AgentSelectionState: SimpleRawWrapper {
			public static let selected = Self("selected")
			public static let locked = Self("locked")
			
			public var rawValue: String
			
			public init(_ rawValue: String) {
				self.rawValue = rawValue
			}
		}
		
		public struct PlayerState: SimpleRawWrapper {
			public static let joined = Self("joined")
			
			public var rawValue: String
			
			public init(_ rawValue: String) {
				self.rawValue = rawValue
			}
		}
	}
}

extension LivePregameInfo {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = try container.decode(Match.ID.self, forKey: .id)
		team = try container.decode(TeamInfo.self, forKey: .team)
		observers = try container.decodeIfPresent([PlayerInfo].self, forKey: .observers) ?? []
		coaches = try container.decodeIfPresent([PlayerInfo].self, forKey: .coaches) ?? []
		enemyTeamSize = try container.decodeIfPresent(Int.self, forKey: .enemyTeamSize) ?? 0
		enemyTeamLockCount = try container.decodeIfPresent(Int.self, forKey: .enemyTeamLockCount) ?? 0
		state = try container.decode(State.self, forKey: .state)
		mapID = try container.decode(MapID.self, forKey: .mapID)
		modeID = try container.decode(GameMode.ID.self, forKey: .modeID)
		_queueID = try container.decodeIfPresent(
			SpecialOptional<EmptyStringOptionalStrategy, QueueID>.self,
			forKey: .queueID
		) ?? .init(.emptyString, wrappedValue: nil)
		provisioningFlowID = try container.decode(ProvisioningFlow.ID.self, forKey: .provisioningFlowID)
		isRanked = try container.decodeIfPresent(Bool.self, forKey: .isRanked) ?? false
		nanosecondsRemainingInPhase = try container.decodeIfPresent(Int.self, forKey: .nanosecondsRemainingInPhase) ?? 0
		gamePodID = try container.decodeIfPresent(String.self, forKey: .gamePodID)
		mucName = try container.decodeIfPresent(String.self, forKey: .mucName)
	}
}

extension LivePregameInfo.TeamInfo {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = try container.decode(Team.ID.self, forKey: .id)
		players = try container.decodeIfPresent([LivePregameInfo.PlayerInfo].self, forKey: .players) ?? []
	}
}
