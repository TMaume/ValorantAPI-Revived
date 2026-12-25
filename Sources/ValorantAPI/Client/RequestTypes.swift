import Foundation
import Protoquest
import HandyOperators

extension ValorantClient {
	static let requestEncoder = JSONEncoder() <- {
		$0.outputFormatting = [.withoutEscapingSlashes]
	}
	
	/// The decoder used to decode JSON data received from Riot's servers.
	/// Exposed for conveniently mocking preview data by decoding JSONs from the api
	public static let responseDecoder = JSONDecoder() <- {
		$0.dateDecodingStrategy = .iso8601OrTimestamp
		$0.userInfo[.isDecodingFromRiot] = true
	}
}

protocol ValorantRequest: Request {
	func baseURL(for location: Location) throws -> URL
}

extension ValorantRequest {
	func urlRequest(for location: Location) throws -> URLRequest {
		try .init(url: url(relativeTo: try baseURL(for: location))) <- configure(_:)
	}
}

extension JSONEncodingRequest where Self: ValorantRequest {
	var encoderOverride: JSONEncoder? { ValorantClient.requestEncoder }
}

extension JSONDecodingRequest where Self: ValorantRequest {
	var decoderOverride: JSONDecoder? { ValorantClient.responseDecoder }
}

protocol GameDataRequest: ValorantRequest {}

extension GameDataRequest {
	func baseURL(for location: Location) throws -> URL {
		try BaseURLs.gameAPI(location: location)
	}
}

enum BaseURLs {
	static let authAPI = URL(string: "https://auth.riotgames.com")!
	static let entitlementsAPI = URL(string: "https://entitlements.auth.riotgames.com/api")!
	static let accountAPI = URL(string: "https://api.account.riotgames.com")!
	static let pasAPI = URL(string: "https://riot-geo.pas.si.riotgames.com")!
	static let pasChatURL = URL(string: "https://riot-geo.pas.si.riotgames.com/pas/v1/service/chat")!
	static let playerPreferencesAPI = URL(string: "https://player-preferences-usw2.pp.sgp.pvp.net")!
	
	static func gameAPI(location: Location) throws -> URL {
		guard let url = URL(string: "https://pd.\(location.shard).a.pvp.net") else {
			throw InvalidBaseURLError(location: location)
		}
		return url
	}
	
	static func liveGameAPI(location: Location) throws -> URL {
		guard let url = URL(string: "https://glz-\(location.region)-1.\(location.shard).a.pvp.net") else {
			throw InvalidBaseURLError(location: location)
		}
		return url
	}
	
	static func sharedConfigAPI(location: Location) throws -> URL {
		guard let url = URL(string: "https://shared.\(location.shard).a.pvp.net/v1/config/\(location.region)") else {
			throw InvalidBaseURLError(location: location)
		}
		return url
	}
}

private struct InvalidBaseURLError: Error, LocalizedError, Sendable {
	var location: Location
	
	var errorDescription: String? {
		"Invalid Riot API endpoint for region '\(location.region)' and shard '\(location.shard)'."
	}
}

extension Decoder {
	var isDecodingFromRiot: Bool {
		(userInfo[.isDecodingFromRiot] as? Bool) ?? false
	}
}

private extension CodingUserInfoKey {
	static let isDecodingFromRiot = Self(rawValue: "isDecodingFromRiot")!
}

private extension JSONDecoder.DateDecodingStrategy {
	static let iso8601OrTimestamp = custom { decoder in
		let container = try decoder.singleValueContainer()
		return try nil
		// unix timestamp
		?? (try? Date(timeIntervalSince1970: container.decode(TimeInterval.self) / 1000))
		// ISO-8601 date string
		?? (try? container.decode(String.self)).flatMap { string in
			(try? isoFractional.parse(string)) ?? (try? isoStandard.parse(string))
		}
		// failed
		??? DecodingError.dataCorruptedError(
			in: container,
			debugDescription: "Could not decode timestamp nor ISO-8601 date from value."
		)
	}
	
	private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
	private static let isoStandard = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
}
