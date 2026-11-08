import Foundation

/// Read-only Cloudflare REST client. Only issues GET requests, so it cannot modify the account.
public actor CloudflareClient {
    private let token: String
    private let baseURL: URL
    private let session: URLSession
    private let maxRetries: Int
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        token: String,
        baseURL: URL = URL(string: "https://api.cloudflare.com/client/v4")!,
        session: URLSession = .shared,
        maxRetries: Int = 2,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.token = token
        self.baseURL = baseURL
        self.session = session
        self.maxRetries = maxRetries
        self.sleep = sleep
    }

    // MARK: Endpoints

    public func verifyToken(accountID: String) async throws -> TokenStatus {
        try await single("/accounts/\(try check(accountID))/tokens/verify")
    }

    public func accounts() async throws -> [AccountInfo] {
        try await single("/accounts")
    }

    public func account(id: String) async throws -> AccountInfo {
        try await single("/accounts/\(try check(id))")
    }

    public func zones(accountID: String) async throws -> [Zone] {
        try await paginated("/zones", query: [URLQueryItem(name: "account.id", value: try check(accountID))])
    }

    public func workers(accountID: String) async throws -> [WorkerScript] {
        try await single("/accounts/\(try check(accountID))/workers/scripts")
    }

    public func pagesProjects(accountID: String) async throws -> [PagesProject] {
        try await paginated("/accounts/\(try check(accountID))/pages/projects", query: [], perPage: 10)  // API max is 10
    }

    public func r2Buckets(accountID: String) async throws -> [R2Bucket] {
        let list: R2BucketList = try await single("/accounts/\(try check(accountID))/r2/buckets",
                                                  query: [URLQueryItem(name: "per_page", value: "1000")])
        return list.buckets
    }

    public func tunnels(accountID: String) async throws -> [Tunnel] {
        try await paginated("/accounts/\(try check(accountID))/cfd_tunnel",
                            query: [URLQueryItem(name: "is_deleted", value: "false")])
    }

    public func d1Databases(accountID: String) async throws -> [D1Database] {
        try await paginated("/accounts/\(try check(accountID))/d1/database", query: [])
    }

    public func kvNamespaces(accountID: String) async throws -> [KVNamespace] {
        try await paginated("/accounts/\(try check(accountID))/storage/kv/namespaces", query: [])
    }

    // MARK: Plumbing

    private func check(_ id: String) throws -> String {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw APIError.invalidArgument("account id must be alphanumeric")
        }
        return id
    }

    private func single<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let env: Envelope<T> = try await get(path, query: query)
        guard let result = env.result else { throw APIError.decoding(path: Self.redact(path)) }
        return result
    }

    private func paginated<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem], perPage: Int = 50) async throws -> [T] {
        var all: [T] = []
        for page in 1...50 {
            let items = query + [URLQueryItem(name: "page", value: String(page)),
                                 URLQueryItem(name: "per_page", value: String(perPage))]
            let env: Envelope<[T]> = try await get(path, query: items)
            let batch = env.result ?? []
            all += batch
            let totalPages = env.resultInfo?.totalPages
            if batch.isEmpty || (totalPages.map { page >= $0 } ?? (batch.count < perPage)) { break }
        }
        return all
    }

    private func get<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem]) async throws -> Envelope<T> {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.path += path
        components.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("cfsync", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let shown = Self.redact(path)

        var attempt = 0
        while true {
            let data: Data
            let http: HTTPURLResponse
            do {
                let (d, r) = try await session.data(for: request)
                guard let h = r as? HTTPURLResponse else { throw APIError.transport("non-HTTP response") }
                data = d; http = h
            } catch let error as APIError {
                throw error
            } catch let error as URLError {
                throw APIError.transport(error.localizedDescription)
            }

            switch http.statusCode {
            case 200..<300:
                do {
                    let decoder = JSONDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    let env = try decoder.decode(Envelope<T>.self, from: data)
                    guard env.success else {
                        throw APIError.api(path: shown, messages: env.errors?.map(\.message) ?? [])
                    }
                    return env
                } catch let error as APIError {
                    throw error
                } catch {
                    throw APIError.decoding(path: shown)
                }
            case 429:
                let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? Double(1 << attempt)
                guard attempt < maxRetries else { throw APIError.rateLimited(retryAfter: wait) }
                try await sleep(wait)
            case 500..<600:
                guard attempt < maxRetries else { throw APIError.server(status: http.statusCode) }
                try await sleep(Double(1 << attempt))
            case 401: throw APIError.unauthorized(messages: Self.messages(data))
            case 403: throw APIError.forbidden(path: shown, messages: Self.messages(data))
            case 404: throw APIError.notFound(path: shown)
            default: throw APIError.api(path: shown, messages: Self.messages(data))
            }
            attempt += 1
        }
    }

    private static func messages(_ data: Data) -> [String] {
        struct E: Decodable { let errors: [APIMessage]? }
        let decoded = try? JSONDecoder().decode(E.self, from: data)
        return decoded?.errors?.map(\.message) ?? []
    }

    /// Replaces the account id path segment so identifiers never reach logs or the database.
    static func redact(_ path: String) -> String {
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in parts.indices.dropFirst() where parts[i - 1] == "accounts" { parts[i] = "{id}" }
        return parts.joined(separator: "/")
    }
}
