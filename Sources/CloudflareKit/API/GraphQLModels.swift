import Foundation

enum GraphQLVariable: Encodable, Sendable {
    case string(String)
    case strings([String])
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .string(let s): try c.encode(s); case .strings(let a): try c.encode(a) }
    }
}

struct GraphQLRequest: Encodable { let query: String; let variables: [String: GraphQLVariable] }

struct GraphQLResponse<T: Decodable & Sendable>: Decodable, Sendable {
    let data: T?
    let errors: [APIMessage]?
}

enum GQLDate {
    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
    static func time(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}

// MARK: Public usage models

public struct TrafficPoint: Sendable, Equatable {
    public let zoneTag: String
    /// `yyyy-MM-dd` for daily points, ISO-8601 timestamp for hourly points.
    public let bucket: String
    public let requests: Int64
    public let bytes: Int64
    /// Responses with a 5xx edge status.
    public let errors: Int64
}

public struct WorkerUsage: Sendable, Equatable {
    public let date: String?
    public let script: String
    public let requests: Int64
    public let errors: Int64
    public let cpuTimeUs: Int64
}

public struct R2StorageUsage: Sendable, Equatable {
    public let bucket: String
    public let payloadBytes: Int64
    public let metadataBytes: Int64
    public let objectCount: Int64
}

public struct R2OperationUsage: Sendable, Equatable {
    public let action: String
    public let requests: Int64
}

/// Workers AI usage for one model over a time window.
public struct AIUsage: Sendable, Equatable {
    public let model: String
    public let neurons: Double
    public let requests: Int64
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let inferenceMs: Int64
    public init(model: String, neurons: Double, requests: Int64,
                inputTokens: Int64 = 0, outputTokens: Int64 = 0, inferenceMs: Int64 = 0) {
        self.model = model; self.neurons = neurons; self.requests = requests
        self.inputTokens = inputTokens; self.outputTokens = outputTokens; self.inferenceMs = inferenceMs
    }
    /// Mean inference time per request, nil when there were no requests.
    public var avgInferenceMs: Double? { requests > 0 ? Double(inferenceMs) / Double(requests) : nil }
}

/// A Workers AI total grouped by one dimension (request source, tag or error code).
public struct AIBreakdown: Sendable, Equatable {
    public let key: String
    public let neurons: Double
    public let requests: Int64
    public init(key: String, neurons: Double, requests: Int64) { self.key = key; self.neurons = neurons; self.requests = requests }
}

public struct AIHourly: Sendable, Equatable {
    /// ISO-8601 start of the hour (UTC).
    public let hour: String
    public let neurons: Double
    public init(hour: String, neurons: Double) { self.hour = hour; self.neurons = neurons }
}

public struct AIDaily: Sendable, Equatable {
    /// `yyyy-MM-dd` (UTC).
    public let date: String
    public let neurons: Double
    public init(date: String, neurons: Double) { self.date = date; self.neurons = neurons }
}

/// Everything fetched for Workers AI in one request.
public struct AIStats: Sendable, Equatable {
    public let models: [AIUsage]
    public let sources: [AIBreakdown]
    public let tags: [AIBreakdown]
    public let errors: [AIBreakdown]
    public let hourly: [AIHourly]
    public let daily: [AIDaily]
    public static let empty = AIStats(models: [], sources: [], tags: [], errors: [], hourly: [], daily: [])
    public init(models: [AIUsage], sources: [AIBreakdown], tags: [AIBreakdown], errors: [AIBreakdown], hourly: [AIHourly], daily: [AIDaily]) {
        self.models = models; self.sources = sources; self.tags = tags; self.errors = errors; self.hourly = hourly; self.daily = daily
    }
}

public struct Subscription: Codable, Sendable, Equatable {
    public struct RatePlan: Codable, Sendable, Equatable { public let publicName: String? }
    public let id: String
    public let ratePlan: RatePlan?
    public let price: Double?
    public let currency: String?
    public let frequency: String?
    public let state: String?
    public let currentPeriodStart: String?
    public let currentPeriodEnd: String?
}

public struct Invoice: Codable, Sendable, Equatable {
    public let id: String
    public let type: String?
    public let occurredAt: String
    public let amountToPay: Double
    public let currency: String?
    public let status: String?
}
