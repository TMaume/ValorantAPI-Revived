import Foundation
import Protoquest

extension ValorantClient {
	public func getCareerSummary(userID: User.ID? = nil) async throws -> CareerSummary {
		try await send(CareerSummaryRequest(userID: userID ?? self.userID))
	}
	
	public func getAccountLevel() async throws -> Int {
		try await getAccountXP().progress.level
	}
	
	public func getAccountXP() async throws -> AccountXP {
		try await send(AccountXPRequest(playerID: userID))
	}
	
	public func setActRankBadgeHidden(_ hidden: Bool) async throws {
		let attempts: [(method: String, action: String, body: Data?)] = hidden
			? [
				("POST", "hideactrankbadge", Data("{}".utf8)),
				("PUT", "hideactrankbadge", Data(#"{"isActRankBadgeHidden":true}"#.utf8)),
				("POST", "hideactrank", Data("{}".utf8)),
			]
			: [
				("DELETE", "hideactrankbadge", nil),
				("POST", "unhideactrankbadge", Data("{}".utf8)),
				("POST", "showactrankbadge", Data("{}".utf8)),
				("PUT", "hideactrankbadge", Data(#"{"isActRankBadgeHidden":false}"#.utf8)),
			]
		
		var sawEndpointUnavailable = false
		for attempt in attempts {
			do {
				try await send(HideActRankBadgeRequest(
					playerID: userID,
					httpMethod: attempt.method,
					action: attempt.action,
					body: attempt.body
				))
				return
			} catch APIError.resourceNotFound {
				sawEndpointUnavailable = true
			} catch let APIError.badResponseCode(code, _, _) where code == 400 || code == 404 || code == 405 {
				sawEndpointUnavailable = true
			}
		}
		
		if sawEndpointUnavailable {
			throw ActRankBadgeError.endpointUnavailable
		}
	}
}

public enum ActRankBadgeError: Error, LocalizedError {
	case endpointUnavailable
	
	public var errorDescription: String? {
		switch self {
		case .endpointUnavailable:
			return "Riot's servers returned Resource Not Found for the Act Rank badge visibility endpoint. Change this setting in-game under Career → Act Rank."
		}
	}
}

private struct CareerSummaryRequest: GetJSONRequest, GameDataRequest {
	var userID: Player.ID
	
	var path: String {
		"/mmr/v1/players/\(userID)"
	}
	
	typealias Response = CareerSummary
}

private struct AccountXPRequest: GetJSONRequest, GameDataRequest {
	var playerID: Player.ID
	
	var path: String {
		"/account-xp/v1/players/\(playerID)"
	}
	
	typealias Response = AccountXP
}

private struct HideActRankBadgeRequest: StatusCodeRequest, GameDataRequest {
	var playerID: Player.ID
	var httpMethod: String
	var action: String
	var body: Data?
	
	var contentType: String? {
		body == nil ? nil : "application/json"
	}
	
	var path: String {
		"/mmr/v1/players/\(playerID)/\(action)"
	}
	
	func encode(to rawRequest: inout URLRequest) {
		rawRequest.httpBody = body
	}
}
