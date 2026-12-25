import Foundation
import Protoquest

extension ValorantClient {
	public func getPartyPlayer() async throws -> PartyPlayer? {
		do {
			return try await send(PlayerPartyRequest(playerID: userID))
		} catch APIError.badResponseCode(404, _, _), APIError.resourceNotFound {
			return nil
		}
	}
	
	public func getPartyID() async throws -> Party.ID? {
		try await getPartyPlayer()?.currentPartyID
	}
	
	public func getPartyInfo(for id: Party.ID) async throws -> Party {
		try await send(PartyInfoRequest(partyID: id))
	}
	
	public func getPartyInfo() async throws -> Party? {
		guard let id = try await getPartyID() else { return nil }
		return try await getPartyInfo(for: id)
	}
	
	public func setReady(to isReady: Bool, in party: Party.ID) async throws -> Party {
		try await send(SetReadyRequest(
			partyID: party, playerID: userID,
			isReady: isReady
		))
	}
	
	public func changeQueue(to queue: QueueID, in party: Party.ID) async throws -> Party {
		try await send(ChangeQueueRequest(
			partyID: party,
			queueID: queue
		))
	}
	
	public func joinMatchmaking(in party: Party.ID) async throws -> Party {
		try await send(JoinMatchmakingRequest(partyID: party))
	}
	
	public func leaveMatchmaking(in party: Party.ID) async throws -> Party {
		try await send(LeaveMatchmakingRequest(partyID: party))
	}
	
	public func setPartyAccessibility(in party: Party.ID, to accessibility: Party.Accessibility) async throws -> Party {
		try await send(SetAccessibilityRequest(partyID: party, accessibility: accessibility))
	}
	
	public func generatePartyCode(in party: Party.ID) async throws -> Party {
		try await send(GenerateCodeRequest(partyID: party))
	}
	
	public func disablePartyCode(in party: Party.ID) async throws -> Party {
		try await send(DisableCodeRequest(partyID: party))
	}
	
	public func joinPartyByCode(_ code: String) async throws -> PartyPlayer {
		try await send(JoinByCodeRequest(code: code))
	}
	
	public func setPreferredServers(in party: Party.ID, to gamePodIDs: [String]) async throws -> Party {
		try await send(PreferredServerRequest(partyID: party, gamePodIDs: gamePodIDs))
	}
	
	public func inviteToParty(name: String, tag: String, in party: Party.ID) async throws -> Party {
		try await send(InvitePlayerByDisplayNameRequest(partyID: party, name: name, tag: tag))
	}
	
	public func joinParty(_ partyID: Party.ID) async throws -> Party {
		switch try await send(JoinPartyRequest(partyID: partyID, playerID: userID)) {
		case .party(let party):
			return party
		case .player(let partyPlayer):
			return try await getPartyInfo(for: partyPlayer.currentPartyID)
		case .empty:
			return try await getPartyInfo(for: partyID)
		}
	}
	
	public func leaveParty(_ partyID: Party.ID) async throws {
		try await send(LeavePartyRequest(partyID: partyID, playerID: userID))
	}
	
	public func removePlayerFromParty(_ playerID: Player.ID) async throws {
		try await send(RemovePlayerRequest(playerID: playerID))
	}
	
	public func transferPartyOwner(to playerID: Player.ID, in party: Party.ID) async throws -> Party {
		try await send(TransferOwnerRequest(partyID: party, playerID: playerID))
	}
	
	public func declinePartyRequest(_ requestID: String, in party: Party.ID) async throws -> Party {
		try await send(DeclineRequestRequest(partyID: party, requestID: requestID))
	}
	
	public func declinePartyInvite(for partyID: Party.ID) async throws {
		try await send(DeclineInviteRequest(partyID: partyID))
	}
	
	public func startSoloExperience() async throws {
		try await send(StartSoloExperienceRequest(playerID: userID))
	}
	
	public func getCustomGameConfigs() async throws -> CustomGameConfigs {
		try await send(CustomGameConfigsRequest())
	}
	
	public func makeCustomGame(in party: Party.ID) async throws -> Party {
		try await send(MakeCustomGameRequest(partyID: party))
	}
	
	public func switchQueue(to queue: QueueID, in party: Party) async throws -> Party {
		if queue == .custom {
			return party.isCustomGame ? party : try await makeCustomGame(in: party.id)
		}
		if party.isCustomGame {
			return try await makeDefaultQueue(queue, in: party.id)
		}
		return try await changeQueue(to: queue, in: party.id)
	}
	
	public func makeDefaultQueue(_ queueID: QueueID = .unrated, in party: Party.ID) async throws -> Party {
		var firstMakeDefaultError: Error?
		var lastReturnedState: String?
		
		func shouldRethrowImmediately(_ error: Error) -> Bool {
			if error is CancellationError { return true }
			if error is URLError { return true }
			if let apiError = error as? APIError {
				if apiError.recommendsReauthentication { return true }
				switch apiError {
				case .rateLimited, .scheduledDowntime:
					return true
				default:
					return false
				}
			}
			return false
		}
		
		func tryResolve(_ attempt: () async throws -> Party?) async throws -> Party? {
			try Task.checkCancellation()
			do {
				let decoded = try await attempt()
				let resolved: Party
				if let decoded {
					resolved = decoded
				} else {
					resolved = try await self.getPartyInfo(for: party)
				}
				lastReturnedState = resolved.state.rawValue
				return resolved.isCustomGame ? nil : resolved
			} catch {
				if shouldRethrowImmediately(error) {
					throw error
				}
				firstMakeDefaultError = firstMakeDefaultError ?? error
				return nil
			}
		}
		
		for strategy in await MakeDefaultStrategyCache.shared.orderedStrategies() {
			let resolved = try await tryResolve {
				switch strategy {
				case .queryUpperJSON:
					return try await self.send(MakeDefaultQueueRequest(partyID: party, queueID: queueID))
				case .queryUpperEmpty:
					return try await self.send(EmptyPostPartyRequest(
						path: "/parties/v1/parties/\(party)/makedefault",
						queryParams: [("queueID", queueID.rawValue)]
					))
				case .bareJSON:
					return try await self.send(BareMakeDefaultRequest(partyID: party))
				case .bodyJSON:
					return try await self.send(MakeDefaultQueueBodyRequest(partyID: party, queueID: queueID))
				case .queryLowerEmpty:
					return try await self.send(EmptyPostPartyRequest(
						path: "/parties/v1/parties/\(party)/makedefault",
						queryParams: [("queueId", queueID.rawValue)]
					))
				case .pathSegment:
					return try await self.send(EmptyPostPartyRequest(
						path: "/parties/v1/parties/\(party)/makedefault/\(encodePathSegment(queueID.rawValue))"
					))
				}
			}
			if let resolved {
				await MakeDefaultStrategyCache.shared.recordSuccess(strategy)
				if resolved.matchmakingData.queueID != queueID {
					return try await self.changeQueue(to: queueID, in: resolved.id)
				}
				return resolved
			}
		}
		
		// Solo safety-net reset: Riot immediately assigns a fresh DEFAULT party when leaving solo.
		let current = try await getPartyInfo(for: party)
		if current.members.count <= 1 {
			try await removePlayerFromParty(userID)
			try await Task.sleep(nanoseconds: 250_000_000)
			if let fresh = try await getPartyInfo(), !fresh.isCustomGame {
				if fresh.matchmakingData.queueID != queueID {
					return try await changeQueue(to: queueID, in: fresh.id)
				}
				return fresh
			}
		}
		
		if let firstMakeDefaultError {
			throw firstMakeDefaultError
		}
		throw NSError(
			domain: "ValorantAPI",
			code: 400,
			userInfo: [
				NSLocalizedDescriptionKey: "Unable to exit Custom Game (party state remained \(lastReturnedState ?? "CUSTOM_GAME_SETUP"))."
			]
		)
	}
	
	public func setCustomGameSettings(_ settings: Party.CustomGameData.Settings, in party: Party.ID) async throws -> Party {
		var normalized = settings
		normalized.map = CustomGameConfigs.canonicalMapPath(for: normalized.map)
		normalized.mode = CustomGameConfigs.canonicalModePath(for: normalized.mode)
		return try await send(SetCustomGameSettingsRequest(partyID: party, settings: normalized))
	}
	
	public func changeCustomGameTeam(player: Player.ID, to team: CustomGameTeam, in party: Party.ID) async throws -> Party {
		try await send(ChangeCustomGameTeamRequest(partyID: party, team: team, playerToPutOnTeam: player))
	}
	
	public func balanceCustomGameTeams(in party: Party.ID) async throws -> Party {
		do {
			if let updated = try await send(EmptyPostPartyRequest(path: "/parties/v1/parties/\(party)/balance")) {
				return updated
			}
			return try await getPartyInfo(for: party)
		} catch APIError.resourceNotFound, APIError.badResponseCode(404, _, _) {
			return try await send(BalanceCustomGameTeamsRequest(partyID: party))
		}
	}
	
	public func startCustomGame(in party: Party.ID) async throws -> Party {
		try await send(StartCustomGameRequest(partyID: party))
	}
	
	/// Launches Practice Range safely, converting the party into custom-game state first to satisfy Riot's `NOT_A_CUSTOM_GAME` guard on `startsoloexperience`.
	public func startPracticeRange(in partyID: Party.ID, preferredGamePod: String? = nil) async throws {
		let customParty = try await makeCustomGame(in: partyID)
		do {
			try await startSoloExperience()
		} catch {
			if error is CancellationError || (error as? APIError)?.recommendsReauthentication == true {
				throw error
			}
			let bestPod = (preferredGamePod?.isEmpty == false ? preferredGamePod : nil)
				?? customParty.members.first(where: { $0.id == userID })?.pings.min(by: { $0.ping < $1.ping })?.serverID
				?? customParty.customGameData?.settings.gamePod
				?? ""
			let rawRangeMap = (try? await getCustomGameConfigs().enabledMaps.first {
				$0.localizedCaseInsensitiveContains("Range") || $0.localizedCaseInsensitiveContains("Poveglia")
			}) ?? "/Game/Maps/PovegliaV2/RangeV2"
			let rangeMap = CustomGameConfigs.canonicalMapPath(for: rawRangeMap)
			let settings = Party.CustomGameData.Settings(
				map: rangeMap,
				mode: "/Game/GameModes/ShootingRange/ShootingRangeGameMode.ShootingRangeGameMode_C",
				useBots: false,
				gamePod: bestPod,
				gameRules: .init(allowCheats: true)
			)
			_ = try await setCustomGameSettings(settings, in: partyID)
			_ = try await startCustomGame(in: partyID)
		}
	}
}

private enum MakeDefaultStrategy: CaseIterable, Sendable {
	case queryUpperJSON
	case queryUpperEmpty
	case bareJSON
	case bodyJSON
	case queryLowerEmpty
	case pathSegment
}

private actor MakeDefaultStrategyCache {
	static let shared = MakeDefaultStrategyCache()
	private var preferred: MakeDefaultStrategy?
	
	func orderedStrategies() -> [MakeDefaultStrategy] {
		guard let preferred else { return MakeDefaultStrategy.allCases }
		return [preferred] + MakeDefaultStrategy.allCases.filter { $0 != preferred }
	}
	
	func recordSuccess(_ strategy: MakeDefaultStrategy) {
		preferred = strategy
	}
}

private let pathSegmentAllowed: CharacterSet = {
	var set = CharacterSet.urlPathAllowed
	set.remove(charactersIn: "/?#")
	return set
}()

private func encodePathSegment(_ value: String) -> String {
	value.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? value
}

private struct PlayerPartyRequest: GetJSONRequest, LiveGameRequest {
	var playerID: Player.ID
	
	var path: String {
		"/parties/v1/players/\(playerID)"
	}
	
	typealias Response = PartyPlayer
}

private struct PartyInfoRequest: GetJSONRequest, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)"
	}
	
	typealias Response = Party
}

private struct SetReadyRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var playerID: Player.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/members/\(playerID)/setReady"
	}
	
	var isReady: Bool
	
	private enum CodingKeys: String, CodingKey {
		case isReady = "ready"
	}
	
	typealias Response = Party
}

private struct ChangeQueueRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/queue"
	}
	
	var queueID: QueueID
	
	private enum CodingKeys: String, CodingKey {
		case queueID = "queueID"
	}
	
	typealias Response = Party
}

private struct JoinMatchmakingRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/matchmaking/join"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct LeaveMatchmakingRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/matchmaking/leave"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct SetAccessibilityRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var accessibility: Party.Accessibility
	
	var path: String {
		"/parties/v1/parties/\(partyID)/accessibility"
	}
	
	private enum CodingKeys: String, CodingKey {
		case accessibility
	}
	
	typealias Response = Party
}

private struct GenerateCodeRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/invitecode"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct DisableCodeRequest: GetJSONRequest, LiveGameRequest {
	var httpMethod: String { "DELETE" }
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/invitecode"
	}
	
	typealias Response = Party
}

private struct JoinByCodeRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var code: String
	
	var path: String {
		"/parties/v1/players/joinbycode/\(encodePathSegment(code))"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = PartyPlayer
}

private struct PreferredServerRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var gamePodIDs: [String]
	
	var path: String {
		"/parties/v1/parties/\(partyID)/preferredgamepods"
	}
	
	private enum CodingKeys: String, CodingKey {
		case gamePodIDs = "GamePodIDS"
	}
	
	typealias Response = Party
}

private struct InvitePlayerByDisplayNameRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var name: String
	var tag: String
	
	var path: String {
		"/parties/v1/parties/\(partyID)/invites/name/\(encodePathSegment(name))/tag/\(encodePathSegment(tag))"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct JoinPartyRequest: JSONEncodingRequest, Encodable, LiveGameRequest {
	enum Response {
		case party(Party)
		case player(PartyPlayer)
		case empty
	}
	
	var partyID: Party.ID
	var playerID: Player.ID
	
	var path: String {
		"/parties/v1/players/\(playerID)/joinparty/\(partyID)"
	}
	
	private enum CodingKeys: CodingKey {}
	
	func decodeResponse(from raw: Protoresponse) throws -> Response {
		let data = raw.body
		if data.isEmpty {
			return .empty
		}
		if let party = try? ValorantClient.responseDecoder.decode(Party.self, from: data) {
			return .party(party)
		}
		if let player = try? ValorantClient.responseDecoder.decode(PartyPlayer.self, from: data) {
			return .player(player)
		}
		return .empty
	}
}

private struct LeavePartyRequest: JSONEncodingRequest, Encodable, StatusCodeRequest, LiveGameRequest {
	var partyID: Party.ID
	var playerID: Player.ID
	
	var path: String {
		"/parties/v1/players/\(playerID)/leaveparty/\(partyID)"
	}
	
	private enum CodingKeys: CodingKey {}
}

private struct RemovePlayerRequest: StatusCodeRequest, LiveGameRequest {
	var httpMethod: String { "DELETE" }
	var playerID: Player.ID
	
	var path: String {
		"/parties/v1/players/\(playerID)"
	}
	
	func encode(to rawRequest: inout URLRequest) {}
}

private struct TransferOwnerRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var playerID: Player.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/members/\(playerID)/owner"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct DeclineRequestRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var requestID: String
	
	var path: String {
		"/parties/v1/parties/\(partyID)/request/\(encodePathSegment(requestID))/decline"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct DeclineInviteRequest: JSONEncodingRequest, Encodable, StatusCodeRequest, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/invites/decline"
	}
	
	private enum CodingKeys: CodingKey {}
}

private struct StartSoloExperienceRequest: JSONEncodingRequest, Encodable, StatusCodeRequest, LiveGameRequest {
	var playerID: Player.ID
	var gameType = "ShootingRange"
	var module = ""
	
	var path: String {
		"/parties/v1/players/\(playerID)/startsoloexperience"
	}
	
	private enum CodingKeys: String, CodingKey {
		case gameType
		case module
	}
}

private struct CustomGameConfigsRequest: GetJSONRequest, LiveGameRequest {
	var path: String {
		"/parties/v1/parties/customgameconfigs"
	}
	
	typealias Response = CustomGameConfigs
}

private struct MakeCustomGameRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/makecustomgame"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct MakeDefaultQueueRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var queueID: QueueID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/makedefault"
	}
	
	var urlParams: [URLParameter] {
		("queueID", queueID.rawValue)
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct BareMakeDefaultRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/makedefault"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct EmptyPostPartyRequest: LiveGameRequest {
	var path: String
	var queryParams: [URLParameter] = []
	
	var httpMethod: String { "POST" }
	var urlParams: [URLParameter] { queryParams }
	
	func encode(to rawRequest: inout URLRequest) throws {}
	
	typealias Response = Party?
	
	func decodeResponse(from raw: Protoresponse) throws -> Party? {
		guard !raw.body.isEmpty else { return nil }
		return try? ValorantClient.responseDecoder.decode(Party.self, from: raw.body)
	}
}

private struct MakeDefaultQueueBodyRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var queueID: QueueID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/makedefault"
	}
	
	private enum CodingKeys: String, CodingKey {
		case queueID = "queueID"
	}
	
	typealias Response = Party
}

private struct SetCustomGameSettingsRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var settings: Party.CustomGameData.Settings
	
	var path: String {
		"/parties/v1/parties/\(partyID)/customgamesettings"
	}
	
	func encode(to encoder: Encoder) throws {
		try settings.encode(to: encoder)
	}
	
	typealias Response = Party
}

private struct ChangeCustomGameTeamRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	var team: CustomGameTeam
	var playerToPutOnTeam: Player.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/customgamemembership/\(team.rawValue)"
	}
	
	private enum CodingKeys: String, CodingKey {
		case playerToPutOnTeam
	}
	
	typealias Response = Party
}

private struct BalanceCustomGameTeamsRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/balanceteams"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}

private struct StartCustomGameRequest: JSONJSONRequest, Encodable, LiveGameRequest {
	var partyID: Party.ID
	
	var path: String {
		"/parties/v1/parties/\(partyID)/startcustomgame"
	}
	
	private enum CodingKeys: CodingKey {}
	
	typealias Response = Party
}
