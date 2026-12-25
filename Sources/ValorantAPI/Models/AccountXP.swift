import Foundation

public struct AccountXP: Equatable, Codable {
	public var version: Int
	public var subject: User.ID
	public var progress: Progress
	public var history: [HistoryEntry]
	public var lastTimeGrantedFirstWin: Date?
	public var nextTimeFirstWinAvailable: Date?
	
	public init(
		version: Int = 1,
		subject: User.ID,
		progress: Progress,
		history: [HistoryEntry] = [],
		lastTimeGrantedFirstWin: Date? = nil,
		nextTimeFirstWinAvailable: Date? = nil
	) {
		self.version = version
		self.subject = subject
		self.progress = progress
		self.history = history
		self.lastTimeGrantedFirstWin = lastTimeGrantedFirstWin
		self.nextTimeFirstWinAvailable = nextTimeFirstWinAvailable
	}
	
	private enum CodingKeys: String, CodingKey {
		case version = "Version"
		case subject = "Subject"
		case progress = "Progress"
		case history = "History"
		case lastTimeGrantedFirstWin = "LastTimeGrantedFirstWin"
		case nextTimeFirstWinAvailable = "NextTimeFirstWinAvailable"
	}
	
	public struct Progress: Equatable, Codable {
		public var level: Int
		public var xp: Int
		
		public init(level: Int, xp: Int) {
			self.level = level
			self.xp = xp
		}
		
		private enum CodingKeys: String, CodingKey {
			case level = "Level"
			case xp = "XP"
		}
	}
	
	public struct HistoryEntry: Equatable, Codable, Identifiable {
		public var id: Match.ID
		public var matchStart: Date
		public var startProgress: Progress
		public var endProgress: Progress
		public var xpDelta: Int
		public var xpSources: [XPSource]
		public var xpMultipliers: [XPMultiplier]
		
		private enum CodingKeys: String, CodingKey {
			case id = "ID"
			case matchStart = "MatchStart"
			case startProgress = "StartProgress"
			case endProgress = "EndProgress"
			case xpDelta = "XPDelta"
			case xpSources = "XPSources"
			case xpMultipliers = "XPMultipliers"
		}
	}
	
	public struct XPSource: Equatable, Codable {
		public var id: String
		public var amount: Int
		
		private enum CodingKeys: String, CodingKey {
			case id = "ID"
			case amount = "Amount"
		}
	}
	
	public struct XPMultiplier: Equatable, Codable {
		public var id: String
		public var value: Double
		
		private enum CodingKeys: String, CodingKey {
			case id = "ID"
			case value = "Value"
		}
	}
}

extension AccountXP {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
		subject = try container.decode(User.ID.self, forKey: .subject)
		progress = try container.decode(Progress.self, forKey: .progress)
		history = try container.decodeIfPresent([HistoryEntry].self, forKey: .history) ?? []
		lastTimeGrantedFirstWin = try container.decodeIfPresent(Date.self, forKey: .lastTimeGrantedFirstWin)
		nextTimeFirstWinAvailable = try container.decodeIfPresent(Date.self, forKey: .nextTimeFirstWinAvailable)
	}
}

extension AccountXP.HistoryEntry {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = try container.decode(Match.ID.self, forKey: .id)
		matchStart = try container.decode(Date.self, forKey: .matchStart)
		startProgress = try container.decode(AccountXP.Progress.self, forKey: .startProgress)
		endProgress = try container.decode(AccountXP.Progress.self, forKey: .endProgress)
		xpDelta = try container.decodeIfPresent(Int.self, forKey: .xpDelta) ?? 0
		xpSources = try container.decodeIfPresent([AccountXP.XPSource].self, forKey: .xpSources) ?? []
		xpMultipliers = try container.decodeIfPresent([AccountXP.XPMultiplier].self, forKey: .xpMultipliers) ?? []
	}
}
