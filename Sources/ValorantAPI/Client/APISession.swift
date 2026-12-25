import Foundation
import HandyOperators

public struct APISession: Codable, Sendable {
	public let credentials: Credentials
	var accessToken: AccessToken
	var entitlementsToken: String
	var cookies: [Cookie]
	public let location: Location
	public let userID: User.ID
	/// Set to true when the session realizes it has expired unrecoverably (requiring a credentials change or MFA input).
	public internal(set) var hasExpired = false
	
#if DEBUG
	/// A mocked session with bogus data, for testing.
	public static let mocked = Self(
		credentials: .init(),
		accessToken: .init(type: "", token: "", idToken: "", expiration: .distantFuture),
		entitlementsToken: "",
		cookies: [],
		location: .europe,
		userID: .init()
	)
#endif
}

struct Cookie: Hashable, @unchecked Sendable {
	var httpCookie: HTTPCookie
	var name: String { httpCookie.name }
}

extension Cookie: Codable {
	init(from decoder: Decoder) throws {
		let container = try decoder.singleValueContainer()
		
		// backwards compatibility with existing cookies, for now
		if let old = try? container.decode(OldCookie.self) {
			guard let cookie = old.httpCookie else {
				throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid legacy cookie data")
			}
			self.httpCookie = cookie
			return
		}
		
		let raw = try container.decode(Data.self)
		
		guard let decoded = try NSKeyedUnarchiver.unarchivedObject(ofClasses: [HTTPCookie.self], from: raw) as? HTTPCookie else {
			throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid cookie data")
		}
		self.httpCookie = decoded
	}
	
	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		let raw = try NSKeyedArchiver.archivedData(
			withRootObject: httpCookie,
			requiringSecureCoding: false
		)
		try container.encode(raw)
	}
	
	private struct OldCookie: Codable, Hashable {
		var name: String
		var value: String
		var domain: String
		var path: String
		
		init(_ httpCookie: HTTPCookie) {
			name = httpCookie.name
			value = httpCookie.value
			domain = httpCookie.domain
			path = httpCookie.path
		}
		
		var httpCookie: HTTPCookie? {
			.init(properties: [
				.name: name,
				.value: value,
				.domain: domain,
				.path: path,
			])
		}
	}
}

struct AccessToken: Codable, Hashable, Sendable {
	var type: String
	var token: String
	var idToken: String
	var expiration: Date
	
	var encoded: String {
		"\(type) \(token)"
	}
	
	var hasExpired: Bool {
		expiration < .now
	}
}

extension APISession {
	public init(
		credentials: Credentials,
		withCookiesFrom other: APISession? = nil,
		urlSessionOverride: URLSession? = nil,
		multifactorHandler: @escaping MultifactorHandler
	) async throws {
		self.credentials = credentials
		
		var client = AuthClient(urlSessionOverride: urlSessionOverride)
		defer { client.invalidate() }
		if let other {
			client.setCookies(other.cookies.map(\.httpCookie))
		}
		
		let accessToken = try await client.getAccessToken(
			loginBehavior: .allow(credentials, multifactorHandler)
		)
		self.accessToken = accessToken
		client.accessToken = accessToken
		
		// parallelization!
		let constClient = client // can't capture vars in concurrent code, even if we don't mutate them during it
		async let entitlement = constClient.getEntitlementsToken()
		async let userID = constClient.getUserID()
		async let location = constClient.getLocation(using: accessToken)
		self.entitlementsToken = try await entitlement
		self.userID = try await userID
		self.location = try await location
		
		self.cookies = client.cookies().map(Cookie.init)
	}
	
	public init(
		redirectURL: URL,
		cookies: [HTTPCookie],
		credentials: Credentials = .init(),
		urlSessionOverride: URLSession? = nil
	) async throws {
		guard let accessToken = redirectURL.extractAccessToken() else {
			throw AuthClient.invalidTokenURLError(redirectURL)
		}
		self.credentials = credentials
		self.accessToken = accessToken
		
		var client = AuthClient(urlSessionOverride: urlSessionOverride)
		defer { client.invalidate() }
		client.setCookies(cookies)
		client.accessToken = accessToken
		
		let constClient = client
		async let entitlement = constClient.getEntitlementsToken()
		async let userID = constClient.getUserID()
		async let location = constClient.getLocation(using: accessToken)
		self.entitlementsToken = try await entitlement
		self.userID = try await userID
		self.location = try await location
		
		self.cookies = client.cookies().map(Cookie.init)
	}
	
	static func isTransientTransportError(_ error: Error) -> Bool {
		if error is CancellationError || error is URLError {
			return true
		}
		if case APIError.rateLimited = error {
			return true
		}
		if case let APIError.badResponseCode(code, _, _) = error, (500...599).contains(code) {
			return true
		}
		return false
	}
	
	mutating func mergeCookies(_ incoming: [Cookie]) {
		guard !incoming.isEmpty else { return }
		struct CookieKey: Hashable {
			let name: String
			let domain: String
			let path: String
			init(_ cookie: HTTPCookie) {
				name = cookie.name
				domain = cookie.domain
				path = cookie.path
			}
		}
		var merged = cookies
		var indexByKey: [CookieKey: Int] = Dictionary(minimumCapacity: merged.count)
		for (index, existing) in merged.enumerated() {
			indexByKey[CookieKey(existing.httpCookie)] = index
		}
		for cookie in incoming {
			let key = CookieKey(cookie.httpCookie)
			if let index = indexByKey[key] {
				merged[index] = cookie
			} else {
				indexByKey[key] = merged.count
				merged.append(cookie)
			}
		}
		cookies = merged
	}
	
	mutating func refreshAccessToken(multifactorHandler: MultifactorHandler?) async throws {
		var client = AuthClient()
		defer { client.invalidate() }
		client.setCookies(cookies.map(\.httpCookie))
		
		do {
			accessToken = try await client.getAccessTokenFromCookies()
		} catch {
			if Self.isTransientTransportError(error) {
				throw error
			}
			do {
				accessToken = try await client.getRiotClientAccessTokenFromCookies()
			} catch let fallbackError {
				if Self.isTransientTransportError(fallbackError) {
					throw fallbackError
				}
				guard !credentials.username.isEmpty, !credentials.password.isEmpty, let multifactorHandler else {
					throw APIError.sessionExpired(mfaRequired: false)
				}
				accessToken = try await client.getAccessToken(
					loginBehavior: .allow(credentials, multifactorHandler)
				)
			}
		}
		
		client.accessToken = accessToken
		entitlementsToken = try await client.getEntitlementsToken()
		mergeCookies(client.cookies().map(Cookie.init))
	}
}
