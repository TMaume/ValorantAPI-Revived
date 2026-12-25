import Foundation
import HandyOperators
import Protoquest
import Combine

public struct ValorantClient {
	private static let encodedPlatformInfo: String = {
		if let data = try? requestEncoder.encode(PlatformInfo.supportedExample) {
			return data.base64EncodedString()
		}
		return Data(#"{"platformType":"PC","platformOS":"Windows","platformOSVersion":"10.0.19042.1.256.64bit","platformChipset":"Unknown"}"#.utf8)
			.base64EncodedString()
	}()
	
	private static let sharedClientSession = URLSession(configuration: .ephemeral <- {
		$0.httpAdditionalHeaders = ["User-Agent": ""]
		$0.timeoutIntervalForRequest = 20
		$0.timeoutIntervalForResource = 60
	})
	
	private static let sharedCleanSession = URLSession(configuration: .ephemeral <- {
		$0.timeoutIntervalForRequest = 20
		$0.timeoutIntervalForResource = 60
	})
	
	#if DEBUG
	/// A mocked client that's not actually signed in, for testing.
	public static let mocked = ValorantClient(session: .mocked)
	#endif
	
	/// The region/location this client makes requests in. Sessions are valid for all locations.
	public var location: Location
	/// The client version is required for many requests. A good third-party source of it would be https://valorant-api.com/v1/version
	public var clientVersion: String?
	
	/// The ID of the user owning this client's session.
	public let userID: User.ID
	
	private let clientStack: Protolayer
	private let cleanStack: Protolayer
	private let sessionHandler: SessionHandler
	private let logger = Logger()
	
	public init(
		session: APISession,
		urlSessionOverride: URLSession? = nil
	) {
		self.userID = session.userID
		self.location = session.location
		
		self.sessionHandler = .init(session: session)
		let logger = self.logger
		
		self.clientStack = Protolayer
			.urlSession(urlSessionOverride ?? Self.sharedClientSession)
#if DEBUG
			.printExchanges()
#endif
			.readExchange { request, result in
				await logger.log(request: request, result: result)
			}
		
		self.cleanStack = Protolayer
			.urlSession(Self.sharedCleanSession)
#if DEBUG
			.printExchanges()
#endif
			.readExchange { request, result in
				await logger.log(request: request, result: result)
			}
	}
	
	public func setReauthBehavior(_ behavior: ReauthBehavior) async {
		await sessionHandler.setReauthBehavior(behavior)
	}
	
	/// Calls the given callback whenever the session is updated, e.g. when it has expired and is resumed or restarted.
	public func onSessionUpdate(call handle: @escaping @MainActor (APISession) -> Void) -> AnyCancellable {
		sessionHandler.onSessionUpdate(call: handle)
	}
	
	private func resolveClientVersion() async -> String {
		if let clientVersion, !clientVersion.isEmpty {
			return clientVersion
		}
		return await ClientVersionResolver.shared.resolve()
	}
	
	func send<R: ValorantRequest>(_ request: R) async throws -> R.Response {
		let resolvedVersion = await resolveClientVersion()
		
		let baseRequest = try request.urlRequest(for: location) <- {
			$0.headers.clientVersion = resolvedVersion
			$0.headers.clientPlatform = Self.encodedPlatformInfo
		}
		
		let isIdempotent = NetworkRetryPolicy.isIdempotent(baseRequest)
		var rateLimitAttempt = 0
		var transientAttempt = 0
		var didRefreshToken = false
		
		while true {
			try Task.checkCancellation()
			let creds = try await sessionHandler.getAuthCredentials()
			let urlRequest = baseRequest <- {
				$0.headers.authorization = creds.accessToken.encoded
				$0.headers.entitlementsToken = creds.entitlementsToken
			}
			
			let response: Protoresponse
			do {
				response = try await clientStack.send(urlRequest)
			} catch {
				if isIdempotent,
				   NetworkRetryPolicy.isTransientURLError(error),
				   transientAttempt < NetworkRetryPolicy.maxTransientRetries {
					transientAttempt += 1
					let delay = NetworkRetryPolicy.transientDelay(attempt: transientAttempt)
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
					continue
				}
				throw error
			}
			
			let code = response.httpMetadata?.statusCode ?? 0
			if (200..<300).contains(code) {
				return try request.decodeResponse(from: response)
			}
			
			let apiError = APIError(statusCode: code, response: response)
			switch apiError {
			case .rateLimited(let retryAfter):
				if rateLimitAttempt < NetworkRetryPolicy.maxRateLimitRetries, (retryAfter ?? 0) <= 10 {
					rateLimitAttempt += 1
					let delay = NetworkRetryPolicy.rateLimitDelay(retryAfter: retryAfter, attempt: rateLimitAttempt)
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
					continue
				}
				throw apiError
			case .badResponseCode(let statusCode, _, _) where (500...599).contains(statusCode):
				if isIdempotent, transientAttempt < NetworkRetryPolicy.maxTransientRetries {
					transientAttempt += 1
					let delay = NetworkRetryPolicy.transientDelay(attempt: transientAttempt)
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
					continue
				}
				throw apiError
			case .unauthorized, .tokenFailure:
				if !didRefreshToken {
					didRefreshToken = true
					_ = try await sessionHandler.forceRefreshAccessToken(ifMatching: creds.accessToken.token)
					continue
				}
				throw apiError
			default:
				throw apiError
			}
		}
	}
	
	func sendWithPlayerPreferencesAuth<R: ValorantRequest>(_ request: R) async throws -> R.Response {
		do {
			return try await send(request)
		} catch APIError.unauthorized {
			return try await retryWithPlayerPreferencesAuth(request)
		} catch let APIError.badResponseCode(code, response, riotError) {
			guard code == 401 || code == 403 else {
				throw APIError.badResponseCode(code, response, riotError)
			}
			return try await retryWithPlayerPreferencesAuth(request)
		}
	}
	
	private func retryWithPlayerPreferencesAuth<R: ValorantRequest>(_ request: R) async throws -> R.Response {
		let resolvedVersion = await resolveClientVersion()
		
		func makeRequest(auth: (authorization: String, entitlementsToken: String), includeEntitlements: Bool) throws -> URLRequest {
			try request.urlRequest(for: location) <- {
				$0.headers.authorization = auth.authorization
				$0.headers.entitlementsToken = includeEntitlements ? auth.entitlementsToken : nil
				$0.headers.clientVersion = resolvedVersion
				$0.headers.clientPlatform = Self.encodedPlatformInfo
				$0.setValue("application/json", forHTTPHeaderField: "Accept")
			}
		}
		
		func sendCleanRequestWithRetries(_ urlRequest: URLRequest) async throws -> Protoresponse {
			let isIdempotent = NetworkRetryPolicy.isIdempotent(urlRequest)
			var rateLimitAttempt = 0
			var transientAttempt = 0
			while true {
				try Task.checkCancellation()
				let response: Protoresponse
				do {
					response = try await cleanStack.send(urlRequest)
				} catch {
					if isIdempotent,
					   NetworkRetryPolicy.isTransientURLError(error),
					   transientAttempt < NetworkRetryPolicy.maxTransientRetries {
						transientAttempt += 1
						let delay = NetworkRetryPolicy.transientDelay(attempt: transientAttempt)
						try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
						continue
					}
					throw error
				}
				
				let code = response.httpMetadata?.statusCode ?? 0
				if code == 429 {
					let apiError = APIError(statusCode: 429, response: response)
					if case .rateLimited(let retryAfter) = apiError,
					   rateLimitAttempt < NetworkRetryPolicy.maxRateLimitRetries,
					   (retryAfter ?? 0) <= 10 {
						rateLimitAttempt += 1
						let delay = NetworkRetryPolicy.rateLimitDelay(retryAfter: retryAfter, attempt: rateLimitAttempt)
						try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
						continue
					}
					return response
				}
				if (500...599).contains(code),
				   isIdempotent,
				   transientAttempt < NetworkRetryPolicy.maxTransientRetries {
					transientAttempt += 1
					let delay = NetworkRetryPolicy.transientDelay(attempt: transientAttempt)
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
					continue
				}
				return response
			}
		}
		
		func sendVariants(with auth: (authorization: String, entitlementsToken: String)) async throws -> Protoresponse {
			let first = try await sendCleanRequestWithRetries(try makeRequest(auth: auth, includeEntitlements: true))
			guard first.httpMetadata?.statusCode == 403 else {
				return first
			}
			return try await sendCleanRequestWithRetries(try makeRequest(auth: auth, includeEntitlements: false))
		}
		
		let webAuth: (authorization: String, entitlementsToken: String)
		do {
			webAuth = try await sessionHandler.getPlayerPreferencesAuth(client: .webUnrestricted, forceRefresh: false)
		} catch {
			if APISession.isTransientTransportError(error) {
				throw error
			}
			throw PlayerSettingsError.reauthRequired
		}
		
		var response = try await sendVariants(with: webAuth)
		if response.httpMetadata?.statusCode == 403,
		   let riotClientAuth = try? await sessionHandler.getPlayerPreferencesAuth(client: .riotClient, forceRefresh: true) {
			response = try await sendVariants(with: riotClientAuth)
		}
		
		let code = response.httpMetadata?.statusCode ?? 0
		guard (200..<300).contains(code) else {
			if code == 403 {
				throw PlayerSettingsError.reauthRequired
			}
			throw APIError(statusCode: code, response: response)
		}
		
		return try request.decodeResponse(from: response)
	}
	
	/// Returns the current session.
	public func getSession() async -> APISession {
		await sessionHandler.session
	}
	
	/// Returns a valid RSO access token string, refreshing the session if needed.
	public func getAccessToken() async throws -> String {
		try await sessionHandler.getAccessToken().token
	}
	
	/// Returns the current entitlements JWT token.
	public func getEntitlementsToken() async -> String {
		await sessionHandler.session.entitlementsToken
	}
	
	/// Fetches the Riot Player Assertion Service (PAS) JWT used to authenticate XMPP chat connections.
	public func getChatPASToken(forceRefresh: Bool = false) async throws -> String {
		try await sessionHandler.getChatPASToken(using: cleanStack, forceRefresh: forceRefresh)
	}
	
	/// Invalidates any cached XMPP PAS JWT token so the next connection fetches a fresh one.
	public func invalidateChatPASToken() async {
		await sessionHandler.invalidateChatPASToken()
	}
	
	/// Returns a log containing the last few exchanges with the server.
	public func getLog() async -> ClientLog {
		await logger.log
	}
	
	/// Creates a different version of this client for making requests in ``location``.
	///
	/// This is a cheap operation; the heavyweight objects are reference types and shared with the new instance.
	/// If ``location`` is `nil`, this just returns `self`.
	public func `in`(_ location: Location?) -> Self {
		if let location {
			return self <- { $0.location = location }
		} else {
			return self
		}
	}
	
	/// what to do when a session has expired
	public enum ReauthBehavior {
		/// don't try anything, just fail
		case noReauth
		/// try to reauthenticate automatically with the stored credentials, failing & sending a non-user-initiated MFA code if that's required
		case failOnMFA
		/// try to reauthenticate automatically with the stored credentials, handling an MFA request as specified
		case full(MultifactorHandler)
	}
}

private final actor Logger {
	var log = ClientLog()
	
	func log(request: URLRequest, result: Protoresult) {
		log.logExchange(request: request, result: result)
	}
}

private final actor ClientVersionResolver {
	static let shared = ClientVersionResolver()
	private static let fallbackVersion = "release-13.10-shipping-18-5893614"
	
	private var cachedVersion: String?
	private var inFlightTask: Task<String, Never>?
	
	func resolve() async -> String {
		if let cachedVersion {
			return cachedVersion
		}
		if let inFlightTask {
			return await inFlightTask.value
		}
		let task = Task<String, Never> {
			await self.fetchVersion()
		}
		inFlightTask = task
		return await task.value
	}
	
	private func fetchVersion() async -> String {
		defer { inFlightTask = nil }
		guard let url = URL(string: "https://valorant-api.com/v1/version") else {
			return Self.fallbackVersion
		}
		do {
			let request = URLRequest(url: url, timeoutInterval: 15)
			let (data, _) = try await URLSession.shared.data(for: request)
			let decoded = try JSONDecoder().decode(VersionResponse.self, from: data)
			cachedVersion = decoded.data.riotClientVersion
			return decoded.data.riotClientVersion
		} catch {
			return Self.fallbackVersion
		}
	}
	
	private struct VersionResponse: Decodable {
		let data: VersionData
		struct VersionData: Decodable {
			let riotClientVersion: String
		}
	}
}

enum NetworkRetryPolicy {
	static let maxRateLimitRetries = 2
	static let maxTransientRetries = 2
	
	static func isIdempotent(_ request: URLRequest) -> Bool {
		let method = (request.httpMethod ?? "GET").uppercased()
		return method == "GET" || method == "HEAD" || method == "OPTIONS"
	}
	
	static func isTransientURLError(_ error: Error) -> Bool {
		guard let urlError = error as? URLError else { return false }
		switch urlError.code {
		case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
			return true
		default:
			return false
		}
	}
	
	static func rateLimitDelay(retryAfter: Int?, attempt: Int) -> TimeInterval {
		if let retryAfter {
			return min(max(Double(retryAfter), 0.5), 10.0) + Double.random(in: 0.05...0.35)
		}
		return (attempt == 1 ? 1.5 : 3.5) + Double.random(in: 0.1...0.5)
	}
	
	static func transientDelay(attempt: Int) -> TimeInterval {
		(attempt == 1 ? 0.5 : 1.5) + Double.random(in: 0.05...0.35)
	}
}
