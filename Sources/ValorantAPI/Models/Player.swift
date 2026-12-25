import Foundation

public struct Player: Codable, Identifiable, Sendable {
	public var id: User.ID
	public var gameName: String
	public var tagLine: String
	public var platformInfo: PlatformInfo
	public var playerCardID: PlayerCard.ID
	public var playerTitleID: PlayerTitle.ID
	
	/// Is `.neutral` for spectators in custom games.
	public var teamID: Team.ID
	public var teamNumber: Int?
	public var partyID: Party.ID
	/// Is `nil` for spectators in custom games.
	public var agentID: Agent.ID?
	public var competitiveTier: Int
	
	/// Is `nil` for spectators in custom games.
	public var stats: Stats?
	public var damageDealtByRound: [DamageDealt]?
	
	/// May be `nil` for older matches before this was introduced.
	public var accountLevel: Int?
	public var sessionPlaytimeMinutes: Int?
	public var behaviorFactors: BehaviorFactors?
	
	public var name: String {
		"\(gameName) #\(tagLine)"
	}
	
	public var identity: Identity {
		.init(
			id: id,
			cardID: playerCardID,
			titleID: playerTitleID,
			accountLevel: accountLevel ?? 0,
			isIncognito: false
		)
	}
	
	public var score: Int {
		stats?.score ?? 0
	}
	
	private enum CodingKeys: String, CodingKey {
		case id = "subject"
		case gameName
		case tagLine
		case platformInfo
		case teamID = "teamId"
		case teamNumber
		case partyID = "partyId"
		case agentID = "characterId"
		case stats
		case damageDealtByRound = "roundDamage"
		case competitiveTier
		case playerCardID = "playerCard"
		case playerTitleID = "playerTitle"
		case accountLevel
		case sessionPlaytimeMinutes
		case behaviorFactors
	}
	
	public struct Stats: Codable, Sendable {
		public var score: Int
		public var roundsPlayed: Int
		public var kills, deaths, assists: Int
		public var playtimeMillis: Int
		public var abilityCasts: AbilityCasts?
		
		public struct DraftedAbilityCast: Codable, Equatable, Hashable, Sendable {
			public struct DraftedAbilityInfo: Codable, Equatable, Hashable, Sendable {
				public var id: String
				public var variant: String?
				public var level: Int?

				private enum CodingKeys: String, CodingKey {
					case id = "tempDAI"
					case variant = "tempAV"
					case level = "tempAL"
				}

				public init(id: String, variant: String? = nil, level: Int? = nil) {
					self.id = id
					self.variant = variant
					self.level = level
				}
			}

			public var ability: DraftedAbilityInfo
			public var casts: Int

			/// Returns the drafted ability UUID string when valid (filters empty / `"None"`).
			public var resolvedID: String? {
				let trimmed = ability.id.trimmingCharacters(in: .whitespacesAndNewlines)
				guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare("None") != .orderedSame else {
					return nil
				}
				return trimmed
			}

			private enum CodingKeys: String, CodingKey {
				case ability = "tempDAI"
				case casts = "tempUC"
			}

			public init(ability: DraftedAbilityInfo, casts: Int) {
				self.ability = ability
				self.casts = casts
			}
		}

		public struct AbilityCasts: Codable, Sendable {
			public var first, second, signature, ultimate: Int
			public var draftedGrenade: [DraftedAbilityCast]?
			public var draftedAbility1: [DraftedAbilityCast]?
			public var draftedAbility2: [DraftedAbilityCast]?
			public var draftedUltimate: [DraftedAbilityCast]?

			public var hasDraftedAbilities: Bool {
				!(draftedGrenade?.isEmpty ?? true)
				|| !(draftedAbility1?.isEmpty ?? true)
				|| !(draftedAbility2?.isEmpty ?? true)
				|| !(draftedUltimate?.isEmpty ?? true)
			}

			public var totalDraftedCasts: Int {
				var total = 0
				if let casts = draftedGrenade { for item in casts { total += item.casts } }
				if let casts = draftedAbility1 { for item in casts { total += item.casts } }
				if let casts = draftedAbility2 { for item in casts { total += item.casts } }
				if let casts = draftedUltimate { for item in casts { total += item.casts } }
				return total
			}

			public var totalStandardCasts: Int {
				first + second + signature + ultimate
			}

			public var totalCasts: Int {
				hasDraftedAbilities ? totalDraftedCasts : totalStandardCasts
			}

			private enum CodingKeys: String, CodingKey {
				// this naming makes no sense lmao
				case first = "grenadeCasts"
				case second = "ability1Casts"
				case signature = "ability2Casts"
				case ultimate = "ultimateCasts"
				case draftedGrenade = "tempDGC"
				case draftedAbility1 = "tempDA1C"
				case draftedAbility2 = "tempDA2C"
				case draftedUltimate = "tempDUC"
			}
		}
	}
	
	public struct DamageDealt: Codable, Sendable {
		public var round: Int
		public var receiver: Player.ID
		public var damage: Int
	}
	
	public struct BehaviorFactors: Codable, Sendable {
		public var afkRounds: Double
		public var collisions: Double?
		public var commsRatingRecovery: Double?
		public var damageParticipationOutgoing: Double?
		public var friendlyFireIncoming: Double?
		public var friendlyFireOutgoing: Double?
		public var mouseMovement: Double?
		public var selfDamage: Double?
		public var stayedInSpawnRounds: Double?
	}
	
	public struct Identity: Codable, Identifiable, Equatable, Sendable {
		public var id: Player.ID
		public var cardID: PlayerCard.ID
		public var titleID: PlayerTitle.ID
		public var accountLevel: Int
		public var isIncognito: Bool
		
		public init(
			id: Player.ID,
			cardID: PlayerCard.ID,
			titleID: PlayerTitle.ID,
			accountLevel: Int,
			isIncognito: Bool
		) {
			self.id = id
			self.cardID = cardID
			self.titleID = titleID
			self.accountLevel = accountLevel
			self.isIncognito = isIncognito
		}
		
		private enum CodingKeys: String, CodingKey {
			case id = "Subject"
			case cardID = "PlayerCardID"
			case titleID = "PlayerTitleID"
			case accountLevel = "AccountLevel"
			case isIncognito = "Incognito"
		}
	}
}
