import Foundation
import HandyOperators
import Protoquest

extension AuthClient {
	public static let riotLoginURL = URL(
		string: "https://authenticate.riotgames.com/login?client_id=play-valorant-web-prod&nonce=1&redirect_uri=https%3A%2F%2Fauth.riotgames.com%2Fauthorize%3Fclient_id%3Dplay-valorant-web-prod%26nonce%3D1%26redirect_uri%3Dhttps%253A%252F%252Fplayvalorant.com%252F%26response_type%3Dtoken%2520id_token%26scope%3Daccount%2520openid&response_type=token%20id_token&scope=account%20openid&method=riot_identity"
	)!
	
	private static let riotAuthorizeURL = URL(
		string: "https://auth.riotgames.com/authorize?client_id=play-valorant-web-prod&nonce=1&redirect_uri=https%3A%2F%2Fplayvalorant.com%2F&response_type=token%20id_token&scope=account%20openid"
	)!
	
	private static let riotClientAuthorizeURL = URL(
		string: "https://auth.riotgames.com/authorize?client_id=riot-client&nonce=1&redirect_uri=http%3A%2F%2Flocalhost%2Fredirect&response_type=token%20id_token&scope=account%20openid%20link%20ban%20lol_region"
	)!
	
	static func invalidTokenURLError(_ url: URL) -> Error {
		AuthHandlingError.invalidTokenURL(url)
	}
	
	func getAccessTokenFromCookies(url: URL = Self.riotAuthorizeURL) async throws -> AccessToken {
		let delegate = NoRedirectDelegate()
		let session = URLSession(configuration: urlSession.configuration, delegate: delegate, delegateQueue: nil)
		defer { session.finishTasksAndInvalidate() }
		
		var request = URLRequest(url: url)
		request.httpMethod = "GET"
		request.setValue(Self.riotUserAgent, forHTTPHeaderField: "User-Agent")
		
		var rateLimitAttempt = 0
		var transientAttempt = 0
		
		while true {
			try Task.checkCancellation()
			let data: Data
			let response: URLResponse
			do {
				(data, response) = try await session.data(for: request)
			} catch {
				if NetworkRetryPolicy.isTransientURLError(error),
				   transientAttempt < NetworkRetryPolicy.maxTransientRetries {
					transientAttempt += 1
					let delay = NetworkRetryPolicy.transientDelay(attempt: transientAttempt)
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
					continue
				}
				throw error
			}
			
			guard let httpResponse = response as? HTTPURLResponse else {
				throw APIError.sessionExpired(mfaRequired: false)
			}
			
			let statusCode = httpResponse.statusCode
			if statusCode == 429 {
				let apiError = APIError(statusCode: 429, response: Protoresponse(body: data, metadata: httpResponse))
				if case .rateLimited(let retryAfter) = apiError,
				   rateLimitAttempt < NetworkRetryPolicy.maxRateLimitRetries,
				   (retryAfter ?? 0) <= 10 {
					rateLimitAttempt += 1
					let delay = NetworkRetryPolicy.rateLimitDelay(retryAfter: retryAfter, attempt: rateLimitAttempt)
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
					continue
				}
				throw apiError
			}
			
			if (500...599).contains(statusCode) {
				if transientAttempt < NetworkRetryPolicy.maxTransientRetries {
					transientAttempt += 1
					let delay = NetworkRetryPolicy.transientDelay(attempt: transientAttempt)
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
					continue
				}
				throw APIError(statusCode: statusCode, response: Protoresponse(body: data, metadata: httpResponse))
			}
			
			guard
				(300...399).contains(statusCode),
				let location = httpResponse.value(forHTTPHeaderField: "Location"),
				let redirectURL = URL(string: location),
				let token = redirectURL.extractAccessToken()
			else {
				throw APIError.sessionExpired(mfaRequired: false)
			}
			return token
		}
	}
	
	func getRiotClientAccessTokenFromCookies() async throws -> AccessToken {
		do {
			let cookiesResponse = try await send(CookiesRequest())
			if cookiesResponse.type == .response,
			   let token = cookiesResponse.response?.parameters.uri.extractAccessToken() {
				return token
			}
		} catch {
			if APISession.isTransientTransportError(error) {
				throw error
			}
		}
		return try await getAccessTokenFromCookies(url: Self.riotClientAuthorizeURL)
	}
	
	func getAccessToken(
		loginBehavior: LoginBehavior
	) async throws -> AccessToken {
		let cookiesResponse = try await send(CookiesRequest())
		let response: AuthResponse
		switch cookiesResponse.type {
		case .auth:
			guard case .allow(let credentials, _) = loginBehavior else {
				throw APIError.sessionExpired(mfaRequired: false)
			}
			
			if let error = cookiesResponse.error {
				print("error establishing session; discarding cookies:", error)
				clearCookies()
				_ = try await send(CookiesRequest())
			}
			response = try await send(CredentialsAuthRequest(
				username: credentials.username,
				password: credentials.password
			))
		default:
			response = cookiesResponse
		}
		
		return try await handleAuthResponse(response, loginBehavior: loginBehavior)
	}
	
	func getUserID() async throws -> User.ID {
		do {
			return try await send(UserInfoRequest()).sub
		} catch {
			if let sub = accessToken?.jwtPayload?["sub"] as? String, let id = User.ID(sub) {
				return id
			}
			throw error
		}
	}
	
	func getLocation(using token: AccessToken) async throws -> Location {
		do {
			let pasInfo = try await send(PASRequest(idToken: token.idToken))
			let region = pasInfo.affinities.live
			return try Location.location(forRegion: region)
				??? AuthHandlingError.unknownRegion(region)
		} catch {
			if let pp = token.jwtPayload?["pp"] as? [String: Any],
			   let c = pp["c"] as? String,
			   let location = Location.location(forRegion: c) {
				return location
			}
			throw error
		}
	}
	
	private func handleAuthResponse(
		_ response: AuthResponse,
		loginBehavior: LoginBehavior
	) async throws -> AccessToken {
		switch response.type {
		case .auth:
			throw AuthenticationError(message: response.error ?? "<no message given>")
		case .error:
			throw AuthHandlingError.unexpectedError(response.error)
		case .multifactor:
			guard case .allow(_, let multifactorHandler) = loginBehavior else {
				throw APIError.sessionExpired(mfaRequired: false)
			}
			// error is "multifactor_attempt_failed" if incorrect code given
			guard let info = response.multifactor
			else { throw AuthHandlingError.missingResponseBody }
			let code = try await multifactorHandler(info)
			let newResponse = try await send(MultifactorAuthRequest(
				code: code, rememberDevice: true
			))
			return try await handleAuthResponse(newResponse, loginBehavior: loginBehavior)
		case .response:
			assert(response.error == nil)
			guard let body = response.response
			else { throw AuthHandlingError.missingResponseBody }
			return try body.extractAccessToken()
		}
	}
	
	/// specifies how to behave in case there is no valid session and a login is required
	enum LoginBehavior {
		case disallow // only allow resumption
		case allow(Credentials, MultifactorHandler)
	}
}

private enum AuthHandlingError: Error, LocalizedError {
	case missingResponseBody
	case invalidTokenURL(URL)
	case unexpectedError(String?)
	case missingRedirectURL(response: String)
	case unknownRegion(String)
	case sessionEstablishmentFailed(AuthResponse)
	
	var errorDescription: String? {
		switch self {
		case .missingResponseBody:
			return "[Auth] Missing Response Body"
		case .invalidTokenURL(let url):
			return "[Auth] Invalid Token URL (don't share this publicly!): \(url)"
		case .unexpectedError(let error):
			return "[Auth] Unexpected Error: \(error ?? "<no message>")"
		case .missingRedirectURL(let response):
			return "[Auth] Missing Redirect URL: \(response)"
		case .unknownRegion(let region):
			return "[Auth] Unknown Region: \(region)"
		case .sessionEstablishmentFailed(let response):
			return "[Auth] Could not establish session: \(response)"
		}
	}
}

public struct AuthenticationError: LocalizedError, Sendable {
	static var messageOverrides = [
		"auth_failure": "Invalid username or password."
	]
	
	public var message: String
	
	public var errorDescription: String? {
		Self.messageOverrides[message] ?? message
	}
}

private struct CookiesRequest: JSONJSONRequest, Encodable, AuthRequest {
	typealias Response = AuthResponse
	
	var path: String { "api/v1/authorization" }
	
	let clientID = "riot-client"
	let responseType = "token id_token"
	let redirectURI = "http://localhost/redirect"
	let nonce = "1"
	let scope = "account openid link ban lol_region"
}

private protocol AuthMessage: JSONJSONRequest, Encodable, AuthRequest
where Response == AuthResponse {
	var type: AuthMessageType { get }
}

extension AuthMessage {
	var httpMethod: String { "PUT" }
	var path: String { "api/v1/authorization" }
}

private struct CredentialsAuthRequest: AuthMessage {
	let type = AuthMessageType.auth
	let username, password: String
	var remember = true
}

private struct MultifactorAuthRequest: AuthMessage {
	var encoderOverride: JSONEncoder? { .init() } // no snake case conversion for this for some reason lol
	
	let type = AuthMessageType.multifactor
	let code: String
	let rememberDevice: Bool
}

private struct AuthResponse: Decodable {
	var type: AuthMessageType
	
	var error: String?
	var response: AccessTokenInfo?
	var multifactor: MultifactorInfo?
	
	struct AccessTokenInfo: Decodable {
		var mode: String // fragment
		var parameters: Parameters
		
		func extractAccessToken() throws -> AccessToken {
			assert(mode == "fragment")
			guard let token = parameters.uri.extractAccessToken() else {
				throw AuthHandlingError.invalidTokenURL(parameters.uri)
			}
			return token
		}
		
		struct Parameters: Decodable {
			var uri: URL
		}
	}
}

public struct Credentials: Hashable, Codable, Sendable {
	public var username: String
	public var password: String
	
	public init(username: String = "", password: String = "") {
		self.username = username
		self.password = password
	}
}

public typealias MultifactorHandler = (MultifactorInfo) async throws -> String
public struct MultifactorInfo: Decodable, Hashable, Sendable {
	public var version: String
	public var codeLength: Int
	/// the method the server has chosen (currently always expected to be email)
	public var method: String
	/// other methods that are available (no way to select them currently)
	public var methods: [String]
	/// the email the code was sent to; mostly blanked-out
	public var email: String
	
	public static func mocked(codeLength: Int, email: String) -> Self {
		.init(
			version: "v2",
			codeLength: codeLength,
			method: "email",
			methods: ["email"],
			email: email
		)
	}
	
	private enum CodingKeys: String, CodingKey {
		case version = "mfaVersion"
		case codeLength = "multiFactorCodeLength"
		case method, methods
		case email
	}
}

private struct UserInfoRequest: GetJSONRequest, AuthRequest {
	var path: String { "userinfo" }
	
	struct Response: Decodable {
		var sub: User.ID
	}
}

private struct PASRequest: JSONJSONRequest, Encodable, AuthRequest {
	var baseURLOverride: URL? {
		.init(string: "https://riot-geo.pas.si.riotgames.com")!
	}
	
	var httpMethod: String { "PUT" }
	var path: String { "pas/v1/product/valorant" }
	
	var idToken: String
	
	struct Response: Decodable {
		var token: String
		var affinities: Affinities
		
		struct Affinities: Decodable {
			var live: String
		}
	}
}

extension APISession {
	public static let riotLoginURL = AuthClient.riotLoginURL
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
	func urlSession(
		_ session: URLSession,
		task: URLSessionTask,
		willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest,
		completionHandler: @escaping (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}

extension URL {
	func collectQueryItems() -> [String: String] {
		guard let fragment = URLComponents(url: self, resolvingAgainstBaseURL: false)?.fragment else {
			return [:]
		}
		var result: [String: String] = [:]
		for pair in fragment.split(separator: "&") {
			let parts = pair.split(separator: "=", maxSplits: 1)
			if parts.count == 2 {
				result[String(parts[0])] = String(parts[1])
			}
		}
		return result
	}
	
	func extractAccessToken() -> AccessToken? {
		let values = collectQueryItems()
		guard
			let type = values["token_type"],
			let token = values["access_token"],
			let duration = values["expires_in"].flatMap(Int.init)
		else { return nil }
		let idToken = values["id_token"] ?? token
		return .init(
			type: type,
			token: token,
			idToken: idToken,
			expiration: .init(timeIntervalSinceNow: .init(duration) - 30) // 30s tolerance to make sure we don't try to use an expired token
		)
	}
}

extension AccessToken {
	var jwtPayload: [String: Any]? {
		let parts = token.split(separator: ".")
		guard parts.count >= 2 else { return nil }
		var base64 = String(parts[1])
			.replacingOccurrences(of: "-", with: "+")
			.replacingOccurrences(of: "_", with: "/")
		while base64.count % 4 != 0 {
			base64.append("=")
		}
		guard let data = Data(base64Encoded: base64),
		      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			return nil
		}
		return json
	}
}

private enum AuthMessageType: String, Hashable, Codable {
	case auth
	case response
	case error
	case multifactor
}
