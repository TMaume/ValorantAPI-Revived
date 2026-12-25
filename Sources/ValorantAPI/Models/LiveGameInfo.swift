import Foundation
import ErgonomicCodable

public struct LiveGameInfo: Codable, BasicMatchInfo {
	public var id: Match.ID
	
	public var players: [PlayerInfo]
	
	public var state: State
	public var mapID: MapID
	public var modeID: GameMode.ID
	public var provisioningFlowID: ProvisioningFlow.ID
	public var matchmakingData: MatchmakingData?
	public var isReconnectable: Bool
	public var gamePodID: String?
	public var allMUCName: String?
	public var teamMUCName: String?
	
	public var queueID: QueueID? {
		matchmakingData?.queueID
	}
	
	public var isRanked: Bool {
		matchmakingData?.isRanked ?? false
	}
	
	public var isShootingRange: Bool {
		provisioningFlowID == .shootingRange || modeID == .practice || mapID.isShootingRange
	}
	
	private enum CodingKeys: String, CodingKey {
		case id = "MatchID"
		
		case players = "Players"
		
		case state = "State"
		case mapID = "MapID"
		case modeID = "ModeID"
		case provisioningFlowID = "ProvisioningFlow"
		case matchmakingData = "MatchmakingData"
		case isReconnectable = "IsReconnectable"
		case gamePodID = "GamePodID"
		case allMUCName = "AllMUCName"
		case teamMUCName = "TeamMUCName"
	}
	
	public struct State: SimpleRawWrapper {
		static let inProgress = Self("IN_PROGRESS")
		
		public var rawValue: String
		
		public init(_ rawValue: String) {
			self.rawValue = rawValue
		}
	}
	
	public struct MatchmakingData: Codable {
		@SpecialOptional(.emptyString)
		public var queueID: QueueID?
		public var isRanked: Bool
		
		private enum CodingKeys: String, CodingKey {
			case queueID = "QueueID"
			case isRanked = "IsRanked"
		}
	}
	
	public struct PlayerInfo: Codable, Identifiable {
		public var id: Player.ID
		
		public var teamID: Team.ID
		/// this is `nil` in the range
		public var agentID: Agent.ID?
		public var identity: Player.Identity
		
		public init(from decoder: Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			self.id = try container.decode(Player.ID.self, forKey: .id)
			self.teamID = try container.decode(Team.ID.self, forKey: .teamID)
			self.identity = try container.decode(Player.Identity.self, forKey: .identity)
			
			if let rawAgentID = try container.decodeIfPresent(String.self, forKey: .agentID), !rawAgentID.isEmpty {
				guard let parsed = Agent.ID(rawAgentID) else {
					throw DecodingError.dataCorruptedError(
						forKey: .agentID,
						in: container,
						debugDescription: "Invalid Agent.ID UUID string: \(rawAgentID)"
					)
				}
				self.agentID = parsed
			} else {
				self.agentID = nil
			}
		}
		
		private enum CodingKeys: String, CodingKey {
			case id = "Subject"
			
			case teamID = "TeamID"
			case agentID = "CharacterID"
			case identity = "PlayerIdentity"
		}
	}
}

extension LiveGameInfo {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = try container.decode(Match.ID.self, forKey: .id)
		players = try container.decodeIfPresent([PlayerInfo].self, forKey: .players) ?? []
		state = try container.decode(State.self, forKey: .state)
		mapID = try container.decode(MapID.self, forKey: .mapID)
		modeID = try container.decode(GameMode.ID.self, forKey: .modeID)
		provisioningFlowID = try container.decode(ProvisioningFlow.ID.self, forKey: .provisioningFlowID)
		matchmakingData = try container.decodeIfPresent(MatchmakingData.self, forKey: .matchmakingData)
		isReconnectable = try container.decodeIfPresent(Bool.self, forKey: .isReconnectable) ?? false
		gamePodID = try container.decodeIfPresent(String.self, forKey: .gamePodID)
		allMUCName = try container.decodeIfPresent(String.self, forKey: .allMUCName)
		teamMUCName = try container.decodeIfPresent(String.self, forKey: .teamMUCName)
	}
}
