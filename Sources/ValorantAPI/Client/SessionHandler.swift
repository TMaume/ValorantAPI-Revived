import Foundation
import Combine
import os
import HandyOperators
import Protoquest

/// provides access to a session, refreshing as needed
final actor SessionHandler {
	private static let logger = os.Logger(subsystem: "ValorantAPI", category: "SessionHandler")
	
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
	private var lastRefreshResult: Result<Void, Error>?
	private var sessionRefreshGeneration: UInt64 = 0
	private var waitingForSession: [UUID: CheckedContinuation<Void, Error>] = [:]
	private var playerPreferencesAuth: (client: PlayerPreferencesClient, accessToken: AccessToken, entitlementsToken: String)?
	private var inFlightPlayerPreferencesAuth: [PlayerPreferencesClient: (id: UUID, task: Task<(authorization: String, entitlementsToken: String), Error>)] = [:]
	private var cachedChatPASToken: CachedPASToken?
	private var inFlightChatPASToken: (id: UUID, accessToken: String, task: Task<String, Error>)?
	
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
		try Task.checkCancellation()
		if !forceRefresh, let cached = playerPreferencesAuth, cached.client == client, !cached.accessToken.hasExpired {
			return (cached.accessToken.encoded, cached.entitlementsToken)
		}
		if !forceRefresh, let existing = inFlightPlayerPreferencesAuth[client] {
			return try await Self.awaitSharedTask(existing.task)
		}
		
		let requestID = UUID()
		let task = Task<(authorization: String, entitlementsToken: String), Error> {
			try await self.fetchPlayerPreferencesAuth(client: client, requestID: requestID)
		}
		inFlightPlayerPreferencesAuth[client] = (requestID, task)
		return try await Self.awaitSharedTask(task)
	}
	
	private func fetchPlayerPreferencesAuth(
		client: PlayerPreferencesClient,
		requestID: UUID
	) async throws -> (authorization: String, entitlementsToken: String) {
		defer {
			if inFlightPlayerPreferencesAuth[client]?.id == requestID {
				inFlightPlayerPreferencesAuth[client] = nil
			}
		}
		
		if let refreshTask = inFlightRefreshTask {
			_ = try? await refreshTask.value
			try Task.checkCancellation()
		}
		
		let startGeneration = sessionRefreshGeneration
		var authClient = AuthClient()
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
		if sessionRefreshGeneration == startGeneration {
			if !updatedCookies.isEmpty {
				session.mergeCookies(updatedCookies.map(Cookie.init))
			}
			playerPreferencesAuth = (client, token, entitlements)
		}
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
		try Task.checkCancellation()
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
		
		if !forceRefresh, let existing = inFlightChatPASToken, existing.accessToken == currentToken.token {
			return try await Self.awaitSharedTask(existing.task)
		}
		
		let requestID = UUID()
		let task = Task<String, Error> {
			try await self.fetchChatPASToken(using: cleanStack, requestID: requestID)
		}
		inFlightChatPASToken = (requestID, currentToken.token, task)
		return try await Self.awaitSharedTask(task)
	}
	
	private func fetchChatPASToken(using cleanStack: Protolayer, requestID: UUID) async throws -> String {
		defer {
			if inFlightChatPASToken?.id == requestID {
				inFlightChatPASToken = nil
			}
		}
		
		for attempt in 0..<2 {
			try Task.checkCancellation()
			let accessToken = try await getAccessToken()
			var request = URLRequest(url: BaseURLs.pasChatURL)
			request.httpMethod = "GET"
			request.setValue(accessToken.encoded, forHTTPHeaderField: "Authorization")
			
			let response = try await NetworkRetryPolicy.sendWithRetries(isIdempotent: true) {
				try await cleanStack.send(request)
			}
			let code = response.httpMetadata?.statusCode ?? 0
			if !(200..<300).contains(code) {
				let apiError = APIError(statusCode: code, response: response)
				if attempt == 0 {
					switch apiError {
					case .unauthorized, .tokenFailure:
						_ = try await forceRefreshAccessToken(ifMatching: accessToken.token)
						continue
					default:
						break
					}
				}
				throw apiError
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
		
		throw APIError.unauthorized
	}
	
	private static func jwtExpirationDate(for jwt: String) -> Date {
		guard let json = JWTPayload.decode(from: jwt) else {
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
			lastRefreshResult = nil
			Self.logger.debug("Resuming session (waiter: \(waiterID.uuidString, privacy: .public))")
			inFlightRefreshTask = Task<Void, Error> {
				try await self.performRefreshAccessToken()
			}
		} else {
			Self.logger.debug("Waiting for in-flight session resumption (waiter: \(waiterID.uuidString, privacy: .public))")
		}
		
		try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				if Task.isCancelled {
					continuation.resume(throwing: CancellationError())
					return
				}
				if inFlightRefreshTask == nil {
					continuation.resume(with: lastRefreshResult ?? .success(()))
					return
				}
				waitingForSession[waiterID] = continuation
			}
		} onCancel: {
			Task { await self.cancelWaiter(id: waiterID) }
		}
		Self.logger.debug("Session resumption complete (waiter: \(waiterID.uuidString, privacy: .public))")
	}
	
	private func cancelWaiter(id: UUID) {
		if let continuation = waitingForSession.removeValue(forKey: id) {
			continuation.resume(throwing: CancellationError())
		}
	}
	
	private func drainWaiters(result: Result<Void, Error>) {
		lastRefreshResult = result
		let waiters = waitingForSession
		waitingForSession.removeAll()
		for continuation in waiters.values {
			continuation.resume(with: result)
		}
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
		
		do {
			var refreshed = session
			try await refreshed.refreshAccessToken(multifactorHandler: multifactorHandler())
			
			sessionRefreshGeneration &+= 1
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
	/// Awaits a shared background task while unblocking immediately if the caller is cancelled,
	/// without cancelling the shared task for other concurrent waiters.
	private static func awaitSharedTask<Value: Sendable>(_ task: Task<Value, Error>) async throws -> Value {
		try Task.checkCancellation()
		let waiter = SharedTaskWaiter<Value>()
		return try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { continuation in
				if Task.isCancelled {
					continuation.resume(throwing: CancellationError())
					return
				}
				waiter.register(continuation)
				Task {
					let result = await task.result
					waiter.resume(with: result)
				}
			}
		} onCancel: {
			waiter.resume(with: .failure(CancellationError()))
		}
	}
}

private final class SharedTaskWaiter<Value: Sendable>: @unchecked Sendable {
	private let lock = NSLock()
	private var continuation: CheckedContinuation<Value, Error>?
	private var pendingResult: Result<Value, Error>?
	private var isResumed = false
	
	func register(_ continuation: CheckedContinuation<Value, Error>) {
		let immediateResult: Result<Value, Error>?
		lock.lock()
		if isResumed {
			immediateResult = nil
		} else if let pending = pendingResult {
			pendingResult = nil
			isResumed = true
			immediateResult = pending
		} else {
			self.continuation = continuation
			immediateResult = nil
		}
		lock.unlock()
		
		if let immediateResult {
			continuation.resume(with: immediateResult)
		}
	}
	
	func resume(with result: Result<Value, Error>) {
		let target: CheckedContinuation<Value, Error>?
		lock.lock()
		if isResumed {
			target = nil
		} else if let continuation {
			self.continuation = nil
			isResumed = true
			target = continuation
		} else if pendingResult == nil {
			pendingResult = result
			target = nil
		} else {
			target = nil
		}
		lock.unlock()
		
		target?.resume(with: result)
	}
}

private final class SessionSubject: @unchecked Sendable {
	let publisher = PassthroughSubject<APISession, Never>()
	
	func send(_ session: APISession) {
		publisher.send(session)
	}
}
