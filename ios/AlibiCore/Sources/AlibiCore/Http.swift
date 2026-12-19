import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Why a network call failed, so the UI can say something useful.
public enum NetworkError: Error, Sendable {
    case offline, timeout, rateLimited, server, badResponse
}

public enum HttpResult: Sendable {
    case ok(Data)
    case failed(NetworkError)
}

public enum Http {
    /// Identifies the app to the OpenStreetMap services (Nominatim, Photon, OSRM), as their
    /// usage policies require.
    public static var userAgent = "Alibi-iOS/0.1 (+https://github.com/dani-uiu/alibi)"

    static let timeout: TimeInterval = 8

    /// Lets tests (and previews) answer requests without the network.
    public static var stub: (@Sendable (URL) -> HttpResult)?

    public static func get(_ url: URL, acceptLanguage: String? = nil) async -> HttpResult {
        if let stub { return stub(url) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let acceptLanguage { request.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200: return .ok(data)
            case 429, 509: return .failed(.rateLimited)
            case 500...: return .failed(.server)
            default: return .failed(.badResponse)
            }
        } catch let error as URLError {
            switch error.code {
            case .timedOut: return .failed(.timeout)
            case .cancelled: return .failed(.offline)
            default: return .failed(.offline)
            }
        } catch {
            return .failed(.badResponse)
        }
    }
}
