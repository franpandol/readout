import Foundation

public enum ConfigError: Error, CustomStringConvertible, Sendable {
    case insecurePermissions(path: String, mode: String)
    case missingToken(path: String)
    case unreadable(path: String)

    public var description: String {
        switch self {
        case .insecurePermissions(let p, let m):
            return "\(p) has permissions \(m); it holds a secret and must be private. Run: chmod 600 \(p)"
        case .missingToken(let p):
            return "CLOUDFLARE_API_TOKEN not set (checked environment and \(p))."
        case .unreadable(let p):
            return "Cannot read \(p)."
        }
    }
}

public enum EnvFile {
    /// Minimal dotenv parser: `KEY=VALUE`, optional `export`, `#` comments, single/double quotes.
    public static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, let l = value.last, f == l, f == "\"" || f == "'" {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty { result[key] = value }
        }
        return result
    }
}

/// Runtime configuration. The token is deliberately excluded from every textual representation.
public struct Config: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let token: String
    public let accountID: String?

    public init(token: String, accountID: String?) {
        self.token = token
        self.accountID = accountID
    }

    public var description: String { "Config(token: <redacted>, accountID: \(accountID == nil ? "nil" : "<set>"))" }
    public var debugDescription: String { description }

    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/cfsync/.env").path
    }

    /// Environment variables win over the file. The file must not be group/world accessible.
    public static func load(
        path: String = defaultPath,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> Config {
        var values: [String: String] = [:]
        if FileManager.default.fileExists(atPath: path) {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            guard mode & 0o077 == 0 else {
                throw ConfigError.insecurePermissions(path: path, mode: String(mode & 0o777, radix: 8))
            }
            guard let data = FileManager.default.contents(atPath: path),
                  let text = String(data: data, encoding: .utf8) else { throw ConfigError.unreadable(path: path) }
            values = EnvFile.parse(text)
        }
        func pick(_ key: String) -> String? {
            let v = environment[key] ?? values[key]
            return (v?.isEmpty == false) ? v : nil
        }
        guard let token = pick("CLOUDFLARE_API_TOKEN") else { throw ConfigError.missingToken(path: path) }
        return Config(token: token, accountID: pick("CLOUDFLARE_ACCOUNT_ID"))
    }
}
