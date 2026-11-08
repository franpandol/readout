import Foundation
@testable import CloudflareKit

struct StubResponse: Sendable {
    var status: Int = 200
    var headers: [String: String] = [:]
    var body: Data = Data()
    static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> StubResponse {
        StubResponse(status: status, headers: headers, body: Data(text.utf8))
    }
}

final class StubRegistry: @unchecked Sendable {
    static let shared = StubRegistry()
    typealias Handler = @Sendable (URLRequest) throws -> StubResponse
    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]
    func set(_ handler: @escaping Handler, host: String) { lock.lock(); handlers[host] = handler; lock.unlock() }
    func handler(host: String) -> Handler? { lock.lock(); defer { lock.unlock() }; return handlers[host] }
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let host = request.url?.host, let handler = StubRegistry.shared.handler(host: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return
        }
        var req = request
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
            req.httpBody = data
        }
        do {
            let r = try handler(req)
            let http = HTTPURLResponse(url: request.url!, statusCode: r.status, httpVersion: "HTTP/1.1", headerFields: r.headers)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: r.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

/// Thread-safe recorder for requests/sleeps seen by a stubbed client.
final class Recorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.lock(); items.append(item); lock.unlock() }
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
}

func makeStubbedClient(
    maxRetries: Int = 2,
    sleeps: Recorder<TimeInterval> = Recorder(),
    handler: @escaping StubRegistry.Handler
) -> CloudflareClient {
    let host = "stub-\(UUID().uuidString.lowercased()).test"
    StubRegistry.shared.set(handler, host: host)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return CloudflareClient(
        token: "test-token-123",
        baseURL: URL(string: "https://\(host)/client/v4")!,
        session: URLSession(configuration: config),
        maxRetries: maxRetries,
        sleep: { sleeps.add($0) }
    )
}
