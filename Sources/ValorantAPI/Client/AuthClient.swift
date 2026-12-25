import Foundation
import Protoquest
import HandyOperators

struct AuthClient {
	let baseURL = BaseURLs.authAPI
	let urlSession: URLSession
	private let ownsSession: Bool
	var accessToken: AccessToken?
	
	init(urlSessionOverride: URLSession? = nil) async {
		if let urlSessionOverride {
			self.urlSession = urlSessionOverride
			self.ownsSession = false
		} else {
			let config = URLSessionConfiguration.ephemeral
			config.timeoutIntervalForRequest = 20
			config.timeoutIntervalForResource = 60
			self.urlSession = URLSession(configuration: config)
			self.ownsSession = true
		}
	}
	
	func invalidate() {
		if ownsSession {
			urlSession.finishTasksAndInvalidate()
		}
	}
	
	func cookies() -> [HTTPCookie] {
		urlSession.configuration.httpCookieStorage?.cookies ?? []
	}
	
	func setCookies(_ cookies: [HTTPCookie]) {
		guard let storage = urlSession.configuration.httpCookieStorage else { return }
		cookies.forEach(storage.setCookie(_:))
	}
	
	func clearCookies() {
		urlSession.configuration.httpCookieStorage?.removeCookies(since: .distantPast)
	}
	
	func addHeaders(to rawRequest: inout URLRequest) async {
		rawRequest.headers.authorization = accessToken?.encoded
	}
	
	func send<R: AuthRequest>(_ request: R) async throws -> R.Response {
		let urlRequest = try URLRequest(url: request.url(relativeTo: BaseURLs.authAPI)) <- {
			try request.configure(&$0)
			$0.headers.authorization = accessToken?.encoded
			$0.setValue(Self.riotUserAgent, forHTTPHeaderField: "User-Agent")
		}
		
		let isIdempotent = NetworkRetryPolicy.isIdempotent(urlRequest)
		var rateLimitAttempt = 0
		var transientAttempt = 0
		
		while true {
			try Task.checkCancellation()
			let response: Protoresponse
			do {
				response = try await Protolayer.urlSession(urlSession)
					.send(urlRequest)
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
			
			let statusCode = response.httpMetadata?.statusCode ?? 0
			if statusCode == 429 {
				let apiError = APIError(statusCode: 429, response: response)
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
				if isIdempotent, transientAttempt < NetworkRetryPolicy.maxTransientRetries {
					transientAttempt += 1
					let delay = NetworkRetryPolicy.transientDelay(attempt: transientAttempt)
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
					continue
				}
				throw APIError(statusCode: statusCode, response: response)
			}
			
			return try request.decodeResponse(from: response)
		}
	}
	
	static let riotUserAgent = "RiotClient/43.0.1.4195386.4190634 rso-auth (Windows; 10;;Professional, x64)"
}

protocol AuthRequest: Request {}

extension JSONEncodingRequest where Self: AuthRequest {
	var encoderOverride: JSONEncoder? { makeRequestEncoder() }
}

extension JSONDecodingRequest where Self: AuthRequest {
	var decoderOverride: JSONDecoder? { makeResponseDecoder() }
	
	func decodeResponse(from raw: Protoresponse) throws -> Response {
		let statusCode = raw.httpMetadata?.statusCode ?? 0
		if statusCode == 429 || (500...599).contains(statusCode) {
			throw APIError(statusCode: statusCode, response: raw)
		}
		do {
			return try raw.decodeJSON(using: makeResponseDecoder())
		} catch {
			if statusCode == 403 {
				throw AuthDecodingError.accessDenied
			} else {
				throw error
			}
		}
	}
}

private func makeRequestEncoder() -> JSONEncoder {
	JSONEncoder() <- {
		$0.keyEncodingStrategy = .convertToSnakeCase
	}
}

private func makeResponseDecoder() -> JSONDecoder {
	JSONDecoder() <- {
		$0.keyDecodingStrategy = .convertFromSnakeCase
	}
}

private enum AuthDecodingError: Error, LocalizedError {
	case accessDenied
	
	var errorDescription: String? {
		"The authentication servers could not be reached! Are you using a VPN or cellular data?"
	}
}
