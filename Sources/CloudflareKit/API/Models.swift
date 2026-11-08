import Foundation

public struct APIMessage: Codable, Sendable, Equatable {
    public let code: Int?
    public let message: String
}

public struct ResultInfo: Codable, Sendable, Equatable {
    public let page: Int?
    public let perPage: Int?
    public let totalPages: Int?
    public let count: Int?
    public let totalCount: Int?
}

struct Envelope<T: Decodable & Sendable>: Decodable, Sendable {
    let success: Bool
    let errors: [APIMessage]?
    let result: T?
    let resultInfo: ResultInfo?
}

public struct TokenStatus: Codable, Sendable, Equatable {
    public let id: String
    public let status: String
    public var isActive: Bool { status == "active" }
}

public struct AccountInfo: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let type: String?
}

public struct Zone: Codable, Sendable, Equatable {
    public struct Plan: Codable, Sendable, Equatable { public let name: String }
    public let id: String
    public let name: String
    public let status: String
    public let paused: Bool?
    public let plan: Plan?
}

public struct WorkerScript: Codable, Sendable, Equatable {
    public let id: String
    public let modifiedOn: String?
    public let createdOn: String?
}

public struct PagesStage: Codable, Sendable, Equatable {
    public let name: String?
    public let status: String?
}

public struct PagesDeployment: Codable, Sendable, Equatable {
    public let id: String
    public let environment: String?
    public let url: String?
    public let createdOn: String?
    public let latestStage: PagesStage?
}

public struct PagesProject: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let subdomain: String?
    public let productionBranch: String?
    public let latestDeployment: PagesDeployment?
}

public struct R2Bucket: Codable, Sendable, Equatable {
    public let name: String
    public let creationDate: String?
}

struct R2BucketList: Decodable, Sendable { let buckets: [R2Bucket] }

public struct Tunnel: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    /// healthy, degraded, down or inactive.
    public let status: String
    public let createdAt: String?
}

public struct D1Database: Codable, Sendable, Equatable {
    public let uuid: String
    public let name: String
    public let createdAt: String?
    public let fileSize: Int64?
    public let numTables: Int?
}

public struct KVNamespace: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
}
