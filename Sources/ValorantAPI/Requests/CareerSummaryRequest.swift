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
		let routes = Self.actRankBadgeRoutes(hidden: hidden)
		
		var failureDetails: [String] = []
		for route in routes {
			for rawBody in route.bodies {
				do {
					try await send(HideActRankBadgeRequest(
						playerID: userID,
						httpMethod: route.method,
						action: route.action,
						body: rawBody.map { Data($0.utf8) }
					))
					return
				} catch APIError.resourceNotFound {
					let detail = "\(route.method) /\(route.action): 404 RESOURCE_NOT_FOUND"
					if !failureDetails.contains(detail) {
						failureDetails.append(detail)
					}
					break
				} catch let APIError.badResponseCode(code, _, riotError) where code == 404 || code == 405 {
					let suffix = riotError.map { " \($0.errorCode)" } ?? ""
					let detail = "\(route.method) /\(route.action): \(code)\(suffix)"
					if !failureDetails.contains(detail) {
						failureDetails.append(detail)
					}
					break
				} catch let APIError.badResponseCode(code, _, riotError) where code == 400 {
					let suffix = riotError.map { " \($0.errorCode) (\($0.message))" } ?? ""
					let detail = "\(route.method) /\(route.action): 400\(suffix)"
					if !failureDetails.contains(detail) {
						failureDetails.append(detail)
					}
					continue
				}
			}
		}
		
		if !failureDetails.isEmpty {
			throw ActRankBadgeError.endpointUnavailable(details: failureDetails.joined(separator: "; "))
		}
	}
	
	private static func actRankBadgeRoutes(hidden: Bool) -> [ActRankBadgeRoute] {
		let flag = hidden ? "true" : "false"
		let fullFlagBodies: [String?] = [
			"{\"IsActRankBadgeHidden\":\(flag)}",
			"{\"isActRankBadgeHidden\":\(flag)}",
			"{\"hide\":\(flag)}",
		]
		let conciseFlagBodies: [String?] = [
			"{\"IsActRankBadgeHidden\":\(flag)}",
			"{\"isActRankBadgeHidden\":\(flag)}",
		]
		
		if hidden {
			return [
				ActRankBadgeRoute(method: "POST", action: "hideactrankbadge", bodies: [nil] + fullFlagBodies + ["{}"]),
				ActRankBadgeRoute(method: "PUT", action: "hideactrankbadge", bodies: conciseFlagBodies),
				ActRankBadgeRoute(method: "PATCH", action: "hideactrankbadge", bodies: conciseFlagBodies),
				ActRankBadgeRoute(method: "POST", action: "hideactrank", bodies: [nil, "{}"]),
			]
		} else {
			return [
				ActRankBadgeRoute(method: "DELETE", action: "hideactrankbadge", bodies: [nil]),
				ActRankBadgeRoute(method: "POST", action: "unhideactrankbadge", bodies: [nil, "{}"]),
				ActRankBadgeRoute(method: "POST", action: "showactrankbadge", bodies: [nil, "{}"]),
				ActRankBadgeRoute(method: "POST", action: "hideactrankbadge", bodies: fullFlagBodies),
				ActRankBadgeRoute(method: "PUT", action: "hideactrankbadge", bodies: conciseFlagBodies),
				ActRankBadgeRoute(method: "PATCH", action: "hideactrankbadge", bodies: conciseFlagBodies),
			]
		}
	}
}

private struct ActRankBadgeRoute {
	var method: String
	var action: String
	var bodies: [String?]
}

public enum ActRankBadgeError: Error, LocalizedError, Sendable {
	case endpointUnavailable(details: String?)
	
	public var errorDescription: String? {
		switch self {
		case .endpointUnavailable(let details):
			if let details, !details.isEmpty {
				return "Unable to update Act Rank badge visibility (\(details)). Change this setting in-game under Career → Act Rank."
			}
			return "Riot's servers rejected the Act Rank badge visibility endpoint. Change this setting in-game under Career → Act Rank."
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
