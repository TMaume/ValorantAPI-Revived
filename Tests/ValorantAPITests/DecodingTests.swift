import XCTest
@testable import ValorantAPI

final class DecodingTests: XCTestCase {
	func testDecodingCompUpdates() throws {
		let matches = try decode([CompetitiveUpdate].self, fromJSONNamed: "comp_updates")
		//dump(matches)
		XCTAssertEqual(matches.count, 20)
	}
	
	func testDecodingCompSummary() throws {
		let summary = try decode(CareerSummary.self, fromJSONNamed: "career_summary")
		dump(summary)
		//XCTAssertEqual(matches.count, 20)
	}
	
	func testDecodingMatch() throws {
		let details = try decode(MatchDetails.self, fromJSONNamed: "match")
		//dump(details)
		XCTAssertEqual(details.players.count, 10)
		
		_ = try decode(MatchDetails.self, fromJSONNamed: "custom_with_spectators")
	}
	
	func testDecodingDeathmatch() throws {
		let details = try decode(MatchDetails.self, fromJSONNamed: "deathmatch")
		//dump(details)
		XCTAssertEqual(details.players.count, 14)
	}
	
	func testDecodingContracts() throws {
		let details = try decode(ContractDetails.self, fromJSONNamed: "contracts")
		//dump(details)
		XCTAssertEqual(details.contracts.count, 40)
	}
	
	func testDecodingDailyTicket() throws {
		let ticket = try decode(DailyTicketProgress.self, fromJSONNamed: "daily_ticket")
		//dump(details)
		XCTAssertEqual(ticket.milestones.map(\.progress), [4, 3, 0, 0])
	}
	
	func testDecodingLivePregameInfo() throws {
		let pregameInfo = try decode(LivePregameInfo.self, fromJSONNamed: "pregame_match")
		//dump(pregameInfo)
		XCTAssertEqual(pregameInfo.team.players.count, 5)
	}
	
	func testDecodingLiveGameInfo() throws {
		let gameInfo = try decode(LiveGameInfo.self, fromJSONNamed: "live_match")
		//dump(gameInfo)
		XCTAssertEqual(gameInfo.players.count, 10)
	}
	
	func testDecodingParty() throws {
		let party = try decode(Party.self, fromJSONNamed: "party")
		//dump(party)
		XCTAssert(party.queueEntryTime < .now)
		XCTAssert(party.state == .inMatchmaking)
	}
	
	func testDecodingInventory() throws {
		let rawInventory = try decode(APIInventory.self, fromJSONNamed: "inventory")
		let inventory = Inventory(rawInventory)
		dump(inventory)
		let encoder = JSONEncoder()
		encoder.outputFormatting = .prettyPrinted
		let reencoded = String(bytes: try encoder.encode(inventory), encoding: .utf8)!
		print(reencoded)
		XCTAssertEqual(inventory.agents.count, 19)
	}
	
	func testDecodingLoadout() throws {
		let loadout = try decode(Loadout.self, fromJSONNamed: "loadout")
		dump(loadout)
		XCTAssertEqual(loadout.guns.count, 18)
	}
	
	func testDecodingStoreOffers() throws {
		let response = try decode(StoreOffersRequest.Response.self, fromJSONNamed: "store_offers")
		//dump(response)
		print("total VP:", response.offers.map(\.cost[.valorantPoints]!).reduce(0, +))
		XCTAssertEqual(response.offers.count, 597)
	}
	
	func testDecodingStorefront() throws {
		let storefront = try decode(Storefront.self, fromJSONNamed: "storefront")
		dump(storefront)
		XCTAssertEqual(storefront.dailySkinStore.offers.count, 4)
		XCTAssertEqual(storefront.accessoryStore.offers!.count, 4)
		XCTAssertNotNil(storefront.nightMarket)
	}
	
	func testResilientDecodingAndEdgeCases() throws {
		let decoder = ValorantClient.responseDecoder
		let uuid = "3fa8598d-066e-5bdb-998c-74c015c5dba5"
		let uuid2 = "a6e7cba8-a4ef-4aae-b775-4eb61e43a0d1"
		
		// Party with unknown Accessibility, null Members & QueueEntryTime
		let partyJSON = Data("""
		{
			"ID": "\(uuid)",
			"Members": null,
			"State": "DEFAULT",
			"Accessibility": "FRIENDS_ONLY",
			"QueueEntryTime": null,
			"MatchmakingData": { "QueueID": "unrated" }
		}
		""".utf8)
		let party = try decoder.decode(Party.self, from: partyJSON)
		XCTAssertEqual(party.accessibility, .init("FRIENDS_ONLY"))
		XCTAssertTrue(party.members.isEmpty)
		
		// Loadout.Gun with null and empty CharmID
		let nullCharmGun = Data("""
		{
			"ID": "\(uuid)",
			"SkinID": "\(uuid)",
			"SkinLevelID": "\(uuid)",
			"CharmID": null
		}
		""".utf8)
		XCTAssertNil(try decoder.decode(Loadout.Gun.self, from: nullCharmGun).buddy)
		
		let emptyCharmGun = Data("""
		{
			"ID": "\(uuid)",
			"SkinID": "\(uuid)",
			"SkinLevelID": "\(uuid)",
			"CharmID": ""
		}
		""".utf8)
		XCTAssertNil(try decoder.decode(Loadout.Gun.self, from: emptyCharmGun).buddy)
		
		// APIInventory with duplicate ItemTypeID blocks & buddy missing InstanceID
		let invJSON = Data("""
		{
			"EntitlementsByTypes": [
				{
					"ItemTypeID": "\(ItemType.ID.agents)",
					"Entitlements": [{ "ItemID": "\(Agent.ID.sova)" }]
				},
				{
					"ItemTypeID": "\(ItemType.ID.agents)",
					"Entitlements": [{ "ItemID": "\(Agent.ID.reyna)" }]
				},
				{
					"ItemTypeID": "\(ItemType.ID.buddies)",
					"Entitlements": [{ "ItemID": "\(uuid)" }]
				}
			]
		}
		""".utf8)
		let inventory = Inventory(try decoder.decode(APIInventory.self, from: invJSON))
		XCTAssertTrue(inventory.purchasedAgents.contains(.sova))
		XCTAssertTrue(inventory.purchasedAgents.contains(.reyna))
		XCTAssertTrue(inventory.buddies.isEmpty)
		
		// Leaderboard with null Players
		let lbJSON = Data("""
		{
			"SeasonID": "\(uuid)",
			"Players": null
		}
		""".utf8)
		let leaderboard = try decoder.decode(Leaderboard.self, from: lbJSON)
		XCTAssertTrue(leaderboard.players.isEmpty)
		XCTAssertEqual(leaderboard.totalPlayers, 0)
		
		// AccountXP with null History and null multipliers/sources
		let xpJSON = Data("""
		{
			"Subject": "\(uuid)",
			"Progress": { "Level": 10, "XP": 500 },
			"History": [
				{
					"ID": "\(uuid2)",
					"MatchStart": "2024-01-01T00:00:00Z",
					"StartProgress": { "Level": 10, "XP": 0 },
					"EndProgress": { "Level": 10, "XP": 500 },
					"XPSources": null,
					"XPMultipliers": null
				}
			]
		}
		""".utf8)
		let xp = try decoder.decode(AccountXP.self, from: xpJSON)
		XCTAssertEqual(xp.history.count, 1)
		XCTAssertTrue(xp.history[0].xpSources.isEmpty)
		XCTAssertTrue(xp.history[0].xpMultipliers.isEmpty)
		
		// Favorites with null FavoritedContent
		let favJSON = Data("""
		{
			"Subject": "\(uuid)",
			"FavoritedContent": null
		}
		""".utf8)
		let favorites = try decoder.decode(Favorites.self, from: favJSON)
		XCTAssertTrue(favorites.itemIDs.isEmpty)
		
		// StoreWallet with null Balances + memberwise init still preserved
		let wallet = try decoder.decode(StoreWallet.self, from: Data(#"{ "Balances": null }"#.utf8))
		XCTAssertEqual(wallet[.valorantPoints], 0)
		let manualWallet = StoreWallet(balances: [.valorantPoints: 1000])
		XCTAssertEqual(manualWallet[.valorantPoints], 1000)
		
		// CompetitiveUpdate.isContiguous with equal & out-of-order timestamps (no Debug assert crash)
		let t = Date(timeIntervalSince1970: 1_700_000_000)
		let prev = CompetitiveUpdate(
			id: .init(),
			mapID: nil,
			startTime: t,
			tierBeforeUpdate: 10,
			tierAfterUpdate: 10,
			tierProgressBeforeUpdate: 20,
			tierProgressAfterUpdate: 40
		)
		let sameTime = CompetitiveUpdate(
			id: .init(),
			mapID: nil,
			startTime: t,
			tierBeforeUpdate: 10,
			tierAfterUpdate: 10,
			tierProgressBeforeUpdate: 40,
			tierProgressAfterUpdate: 60
		)
		let earlier = CompetitiveUpdate(
			id: .init(),
			mapID: nil,
			startTime: t.addingTimeInterval(-10),
			tierBeforeUpdate: 10,
			tierAfterUpdate: 10,
			tierProgressBeforeUpdate: 40,
			tierProgressAfterUpdate: 60
		)
		XCTAssertTrue(sameTime.isContiguous(from: prev))
		XCTAssertFalse(earlier.isContiguous(from: prev))
	}
	
	private func decode<Value>(
		_ value: Value.Type = Value.self,
		fromJSONNamed filename: String
	) throws -> Value where Value: Decodable {
		let url = Bundle.module.url(forResource: "examples/\(filename)", withExtension: "json")!
		let json = try Data(contentsOf: url)
		return try ValorantClient.responseDecoder.decode(Value.self, from: json)
	}
}
