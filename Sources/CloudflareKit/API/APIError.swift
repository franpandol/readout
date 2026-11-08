import Foundation

public enum APIError: Error, CustomStringConvertible, Sendable {
    case invalidArgument(String)
    case unauthorized(messages: [String])
    case forbidden(path: String, messages: [String])
    case notFound(path: String)
    case rateLimited(retryAfter: TimeInterval)
    case server(status: Int)
    case api(path: String, messages: [String])
    case decoding(path: String)
    case transport(String)
    case ambiguousAccount(count: Int)

    public var description: String {
        switch self {
        case .invalidArgument(let m): return "Invalid argument: \(m)"
        case .unauthorized(let m): return "Token rejected (invalid, expired or revoked)\(Self.suffix(m))"
        case .forbidden(let p, let m):
            return "Missing permission for \(p): add the matching Read permission to the API token\(Self.suffix(m))"
        case .notFound(let p): return "Not found: \(p)"
        case .rateLimited(let s): return "Rate limited by Cloudflare; retry after \(Int(s))s"
        case .server(let s): return "Cloudflare server error (HTTP \(s))"
        case .api(let p, let m): return "API error for \(p)\(Self.suffix(m))"
        case .decoding(let p): return "Unexpected response format from \(p)"
        case .transport(let m): return "Network error: \(m)"
        case .ambiguousAccount(let n):
            return "Token can access \(n) accounts; set CLOUDFLARE_ACCOUNT_ID in the .env file."
        }
    }

    private static func suffix(_ messages: [String]) -> String {
        messages.isEmpty ? "" : " (\(messages.joined(separator: "; ")))"
    }
}
