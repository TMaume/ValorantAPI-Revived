import Foundation

public struct LivePlayerLoadout: Equatable {
	public struct EquippedGun: Equatable {
		public var weaponID: Weapon.ID
		public var skinLevelID: Weapon.Skin.Level.ID?
		public var chromaID: Weapon.Skin.Chroma.ID?
		public var buddyLevelID: Weapon.Buddy.Level.ID?
		
		public init(
			weaponID: Weapon.ID,
			skinLevelID: Weapon.Skin.Level.ID? = nil,
			chromaID: Weapon.Skin.Chroma.ID? = nil,
			buddyLevelID: Weapon.Buddy.Level.ID? = nil
		) {
			self.weaponID = weaponID
			self.skinLevelID = skinLevelID
			self.chromaID = chromaID
			self.buddyLevelID = buddyLevelID
		}
	}
	
	public var characterID: Agent.ID?
	public var subject: Player.ID?
	public var guns: [Weapon.ID: EquippedGun]
	public var sprays: [Spray.ID]
	
	public init(
		characterID: Agent.ID? = nil,
		subject: Player.ID? = nil,
		guns: [Weapon.ID: EquippedGun] = [:],
		sprays: [Spray.ID] = []
	) {
		self.characterID = characterID
		self.subject = subject
		self.guns = guns
		self.sprays = sprays
	}
}

struct LiveGameLoadoutsResponse: Decodable {
	var loadouts: [LivePlayerLoadout]
	
	private enum CodingKeys: String, CodingKey {
		case loadouts = "Loadouts"
	}
	
	init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		self.loadouts = try container.decodeIfPresent([LivePlayerLoadout].self, forKey: .loadouts) ?? []
	}
}

extension LivePlayerLoadout: Decodable {
	private enum CodingKeys: String, CodingKey {
		case characterID = "CharacterID"
		case loadout = "Loadout"
	}
	
	private struct RawLoadout: Decodable {
		var subject: Player.ID?
		var items: [String: RawItem]?
		var sprays: RawSprays?
		var expressions: RawExpressions?
		
		private enum CodingKeys: String, CodingKey {
			case subject = "Subject"
			case items = "Items"
			case sprays = "Sprays"
			case expressions = "Expressions"
		}
	}
	
	private struct RawItem: Decodable {
		var id: String?
		var sockets: [String: RawSocket]?
		
		private enum CodingKeys: String, CodingKey {
			case id = "ID"
			case sockets = "Sockets"
		}
	}
	
	private struct RawSocket: Decodable {
		var item: RawSocketItem?
		
		private enum CodingKeys: String, CodingKey {
			case item = "Item"
		}
	}
	
	private struct RawSocketItem: Decodable {
		var id: String?
		var typeID: String?
		
		private enum CodingKeys: String, CodingKey {
			case id = "ID"
			case typeID = "TypeID"
		}
	}
	
	private struct RawSprays: Decodable {
		var selections: [RawSpraySelection]?
		
		private enum CodingKeys: String, CodingKey {
			case selections = "SpraySelections"
		}
	}
	
	private struct RawSpraySelection: Decodable {
		var sprayID: String?
		
		private enum CodingKeys: String, CodingKey {
			case sprayID = "SprayID"
		}
	}
	
	private struct RawExpressions: Decodable {
		var selections: [RawExpressionSelection]?
		
		private enum CodingKeys: String, CodingKey {
			case selections = "AESSelections"
		}
	}
	
	private struct RawExpressionSelection: Decodable {
		var assetID: String?
		var typeID: String?
		
		private enum CodingKeys: String, CodingKey {
			case assetID = "AssetID"
			case typeID = "TypeID"
		}
	}
	
	private static func parseObjectID<Object>(_ raw: String?) -> ObjectID<Object, LowercaseUUID>? {
		guard let raw, let uuid = UUID(uuidString: raw) else { return nil }
		return ObjectID(rawID: LowercaseUUID(uuid))
	}

	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let rawCharacterID = try container.decodeIfPresent(String.self, forKey: .characterID)
		self.characterID = Self.parseObjectID(rawCharacterID)
		
		let rawLoadout: RawLoadout
		if let nested = try container.decodeIfPresent(RawLoadout.self, forKey: .loadout) {
			rawLoadout = nested
		} else {
			// Pregame loadouts return Subject/Expressions/Items directly at the top level of each entry.
			rawLoadout = try RawLoadout(from: decoder)
		}
		self.subject = rawLoadout.subject
		
		var parsedGuns: [Weapon.ID: EquippedGun] = [:]
		if let items = rawLoadout.items {
			parsedGuns.reserveCapacity(items.count)
			for (key, rawItem) in items {
				guard let weaponID: Weapon.ID = Self.parseObjectID(rawItem.id ?? key) else { continue }
				var skinLevelID: Weapon.Skin.Level.ID?
				var chromaID: Weapon.Skin.Chroma.ID?
				var buddyLevelID: Weapon.Buddy.Level.ID?
				
				if let sockets = rawItem.sockets {
					for socket in sockets.values {
						guard let socketItem = socket.item,
							  let itemID = socketItem.id,
							  let itemType: ItemType.ID = Self.parseObjectID(socketItem.typeID) else {
							continue
						}
						switch itemType {
						case .skinLevels:
							skinLevelID = Self.parseObjectID(itemID)
						case .skinChromas:
							chromaID = Self.parseObjectID(itemID)
						case .buddies:
							buddyLevelID = Self.parseObjectID(itemID)
						default:
							break
						}
					}
				}
				
				parsedGuns[weaponID] = EquippedGun(
					weaponID: weaponID,
					skinLevelID: skinLevelID,
					chromaID: chromaID,
					buddyLevelID: buddyLevelID
				)
			}
		}
		self.guns = parsedGuns
		
		var parsedSprays: [Spray.ID] = []
		if let selections = rawLoadout.sprays?.selections {
			parsedSprays.append(contentsOf: selections.compactMap { Self.parseObjectID($0.sprayID) })
		}
		if parsedSprays.isEmpty, let aes = rawLoadout.expressions?.selections {
			parsedSprays.append(contentsOf: aes.compactMap { selection in
				guard let itemType: ItemType.ID = Self.parseObjectID(selection.typeID),
					  itemType == .sprays else {
					return nil
				}
				return Self.parseObjectID(selection.assetID)
			})
		}
		self.sprays = parsedSprays
	}
}
