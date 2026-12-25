import Foundation
import Combine
import HandyOperators
import Protoquest

/// provides access to a session, refreshing as needed
final actor SessionHandler {
	private struct CachedPASToken {
		let token: String
		let expiration: Date
		let accessToken: String
	}
	
	private(set) var session: APISession {
		didSet {
			sessionSubject.send(session)
		}
	}
	private nonisolated let sessionSubject = SessionSubject()
	var reauthBehavior: ValorantClient.ReauthBehavior = .noReauth
	
	private var inFlightRefreshTask: Task<Void, Error>?
	private var waitingForSession: [UUID: CheckedContinuation<Void, Error>] = [:]
	private var playerPreferencesAuth: (client: PlayerPreferencesClient, accessToken: AccessToken, entitlementsToken: String)?
	private var inFlightPlayerPreferencesAuth: [PlayerPreferencesClient: Task<(authorization: String, entitlementsToken: String), Error>] = [:]
	private var cachedChatPASToken: CachedPASToken?
	private var inFlightChatPASToken: Task<String, Error>?
	
	init(session: APISession) {
		self.session = session
	}
	
	nonisolated func onSessionUpdate(
		call handle: @escaping @MainActor (APISession) -> Void
	) -> AnyCancellable {
		sessionSubject.publisher.sink { session in
			Task { await handle(session) }
		}
	}
	
	enum PlayerPreferencesClient: Hashable {
		case webUnrestricted
		case riotClient
	}
	
	func getPlayerPreferencesAuth(
		client: PlayerPreferencesClient = .webUnrestricted,
		forceRefresh: Bool = false
	) async throws -> (authorization: String, entitlementsToken: String) {
		if !forceRefresh, let cached = playerPreferencesAuth, cached.client == client, !cached.accessToken.hasExpired {
			return (cached.accessToken.encoded, cached.entitlementsToken)
		}
		if let existing = inFlightPlayerPreferencesAuth[client] {
			let result = try await existing.value
			try Task.checkCancellation()
			return result
		}
		
		let task = Task<(authorization: String, entitlementsToken: String), Error> {
			try await self.fetchPlayerPreferencesAuth(client: client)
		}
		inFlightPlayerPreferencesAuth[client] = task
		let result = try await task.value
		try Task.checkCancellation()
		return result
	}
	
	private func fetchPlayerPreferencesAuth(
		client: PlayerPreferencesClient
	) async throws -> (authorization: String, entitlementsToken: String) {
		defer { inFlightPlayerPreferencesAuth[client] = nil }
		
		if let refreshTask = inFlightRefreshTask {
			_ = try? await refreshTask.value
			try Task.checkCancellation()
		}
		
		var authClient = await AuthClient()
		defer { authClient.invalidate() }
		authClient.setCookies(session.cookies.map(\.httpCookie))
		
		let token: AccessToken
		switch client {
		case .webUnrestricted:
			do {
				token = try await authClient.getAccessTokenFromCookies()
			} catch {
				if APISession.isTransientTransportError(error) {
					throw error
				}
				token = try await authClient.getRiotClientAccessTokenFromCookies()
			}
		case .riotClient:
			token = try await authClient.getRiotClientAccessTokenFromCookies()
		}
		
		authClient.accessToken = token
		let entitlements = try await authClient.getEntitlementsToken()
		let updatedCookies = authClient.cookies()
		if !updatedCookies.isEmpty {
			session.mergeCookies(updatedCookies.map(Cookie.init))
		}
		
		playerPreferencesAuth = (client, token, entitlements)
		return (token.encoded, entitlements)
	}
	
	func getAccessToken() async throws -> AccessToken {
		if session.accessToken.hasExpired {
			try await waitOrRefreshSession()
		}
		
		return session.accessToken
	}
	
	func getAuthCredentials() async throws -> (accessToken: AccessToken, entitlementsToken: String) {
		let token = try await getAccessToken()
		return (token, session.entitlementsToken)
	}
	
	func forceRefreshAccessToken(ifMatching failedToken: String) async throws -> AccessToken {
		if session.accessToken.token == failedToken || session.accessToken.hasExpired {
			try await waitOrRefreshSession()
		}
		return session.accessToken
	}
	
	func invalidateChatPASToken() {
		cachedChatPASToken = nil
	}
	
	func getChatPASToken(using cleanStack: Protolayer, forceRefresh: Bool = false) async throws -> String {
		if forceRefresh {
			cachedChatPASToken = nil
		}
		
		let currentToken = try await getAccessToken()
		if !forceRefresh,
		   let cached = cachedChatPASToken,
		   cached.accessToken == currentToken.token,
		   Date().addingTimeInterval(60) < cached.expiration {
			return cached.token
		}
		
		if let existing = inFlightChatPASToken {
			let result = try await existing.value
			try Task.checkCancellation()
			return result
		}
		
		let task = Task<String, Error> {
			try await self.fetchChatPASToken(using: cleanStack)
		}
		inFlightChatPASToken = task
		let result = try await task.value
		try Task.checkCancellation()
		return result
	}
	
	private func fetchChatPASToken(using cleanStack: Protolayer) async throws -> String {
		defer { inFlightChatPASToken = nil }
		
		let maxRateLimitRetries = 2
		var rateLimitAttempt = 0
		var didRefreshToken = false
		
		while true {
			try Task.checkCancellation()
			let accessToken = try await getAccessToken()
			var request = URLRequest(url: URL(string: "https://riot-geo.pas.si.riotgames.com/pas/v1/service/chat")!)
			request.httpMethod = "GET"
			request.setValue(accessToken.encoded, forHTTPHeaderField: "Authorization")
			
			let response = try await cleanStack.send(request)
			let code = response.httpMetadata?.statusCode ?? 0
			if !(200..<300).contains(code) {
				let apiError = APIError(statusCode: code, response: response)
				switch apiError {
				case .rateLimited(let retryAfter):
					if rateLimitAttempt < maxRateLimitRetries, (retryAfter ?? 0) <= 10 {
						rateLimitAttempt += 1
						let delay: TimeInterval
						if let retryAfter {
							delay = min(max(Double(retryAfter), 0.5), 10.0) + Double.random(in: 0.05...0.35)
						} else {
							delay = (rateLimitAttempt == 1 ? 1.5 : 3.5) + Double.random(in: 0.1...0.5)
						}
						try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
						continue
					}
					throw apiError
				case .unauthorized, .tokenFailure:
					if !didRefreshToken {
						didRefreshToken = true
						_ = try await forceRefreshAccessToken(ifMatching: accessToken.token)
						continue
					}
					throw apiError
				default:
					throw apiError
				}
			}
			
			guard let raw = try? response.decodeString(using: .utf8) else {
				throw APIError.unauthorized
			}
			let token = raw
				.trimmingCharacters(in: .whitespacesAndNewlines)
				.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
			guard !token.isEmpty else {
				throw APIError.unauthorized
			}
			
			let expiration = Self.jwtExpirationDate(for: token)
			cachedChatPASToken = CachedPASToken(
				token: token,
				expiration: expiration,
				accessToken: accessToken.token
			)
			return token
		}
	}
	
	private static func jwtExpirationDate(for jwt: String) -> Date {
		let segments = jwt.split(separator: ".")
		guard segments.count >= 2 else { return Date().addingTimeInterval(300) }
		var payload = String(segments[1])
			.replacingOccurrences(of: "-", with: "+")
			.replacingOccurrences(of: "_", with: "/")
		while payload.count % 4 != 0 {
			payload.append("=")
		}
		guard let data = Data(base64Encoded: payload),
		      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			return Date().addingTimeInterval(300)
		}
		if let exp = json["exp"] as? Double {
			return Date(timeIntervalSince1970: exp)
		}
		if let exp = json["exp"] as? Int {
			return Date(timeIntervalSince1970: TimeInterval(exp))
		}
		return Date().addingTimeInterval(300)
	}
	
	private func waitOrRefreshSession() async throws {
		try Task.checkCancellation()
		let waiterID = UUID()
		if inFlightRefreshTask == nil {
			print(waiterID, "resuming session")
			inFlightRefreshTask = Task<Void, Error> {
				try await self.performRefreshAccessToken()
			}
		} else {
			print(waiterID, "waiting for resumption…")
		}
		
		try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				if Task.isCancelled {
					continuation.resume(throwing: CancellationError())
					return
				}
				if inFlightRefreshTask == nil {
					continuation.resume()
					return
				}
				waitingForSession[waiterID] = continuation
			}
		} onCancel: {
			Task { await self.cancelWaiter(id: waiterID) }
		}
		print(waiterID, "session resumption complete!")
	}
	
	private func cancelWaiter(id: UUID) {
		if let continuation = waitingForSession.removeValue(forKey: id) {
			continuation.resume(throwing: CancellationError())
		}
	}
	
	private func drainWaiters(result: Result<Void, Error>) {
		let waiters = waitingForSession
		waitingForSession.removeAll()
		for continuation in waiters.values {
			continuation.resume(with: result)
		}
	}
	
	func markExpired() {
		session.hasExpired = true
	}
	
	func setReauthBehavior(_ behavior: ValorantClient.ReauthBehavior) async {
		self.reauthBehavior = behavior
	}
	
	private func multifactorHandler() -> MultifactorHandler? {
		switch reauthBehavior {
		case .noReauth:
			return nil
		case .failOnMFA:
			return { _ in
				throw APIError.sessionExpired(mfaRequired: true)
			}
		case .full(let multifactorHandler):
			return multifactorHandler
		}
	}
	
	private func performRefreshAccessToken() async throws {
		defer {
			inFlightRefreshTask = nil
		}
		
		// Serialize with any in-flight player-preferences cookie refresh before snapshotting cookies
		let pendingPrefs = Array(inFlightPlayerPreferencesAuth.values)
		for task in pendingPrefs {
			_ = try? await task.value
		}
		
		do {
			var refreshed = session
			try await refreshed.refreshAccessToken(multifactorHandler: multifactorHandler())
			
			session.accessToken = refreshed.accessToken
			session.entitlementsToken = refreshed.entitlementsToken
			session.mergeCookies(refreshed.cookies)
			session.hasExpired = false
			cachedChatPASToken = nil
			playerPreferencesAuth = nil
			
			drainWaiters(result: .success(()))
		} catch is CancellationError {
			let cancellation = CancellationError()
			drainWaiters(result: .failure(cancellation))
			throw cancellation
		} catch let error where APISession.isTransientTransportError(error) {
			drainWaiters(result: .failure(error))
			throw error
		} catch APIError.sessionExpired(let mfaRequired) {
			session.hasExpired = true
			let expired = APIError.sessionExpired(mfaRequired: mfaRequired)
			drainWaiters(result: .failure(expired))
			throw expired
		} catch {
			let failure = APIError.sessionResumptionFailure(error)
			drainWaiters(result: .failure(failure))
			throw failure
		}
	}
}

private final class SessionSubject: @unchecked Sendable {
	let publisher = PassthroughSubject<APISession, Never>()
	
	func send(_ session: APISession) {
		publisher.send(session)
	}
}
