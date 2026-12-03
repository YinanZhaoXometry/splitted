import Foundation

/// 把一个版本的 JSON 对象改成下一个版本。
public typealias SchemaMigration = @Sendable (inout [String: Any]) throws -> Void

/// 存成 JSON 文件、带 `schemaVersion` 的文档。
public protocol VersionedDocument: Codable, Sendable {
    static var currentSchemaVersion: Int { get }
    /// 键是起始版本：`migrations[n]` 把第 n 版改成第 n + 1 版，`schemaVersion` 由迁移器更新。
    static var migrations: [Int: SchemaMigration] { get }
    /// 文件不存在或无法读取时使用的内容。
    static var defaultValue: Self { get }
}

extension VersionedDocument {
    public static var migrations: [Int: SchemaMigration] { [:] }
}

public enum DocumentError: Error, Equatable {
    case notAnObject
    case missingSchemaVersion
    /// 版本号小于 1，或者比当前版本还新（被更新版本的 Splitted 写过）。
    case unsupportedSchemaVersion(Int)
    case missingMigration(from: Int)
}

public enum DocumentCodec {
    public static func decode<Document: VersionedDocument>(_ type: Document.Type, from data: Data) throws -> Document {
        let migrated = try migrate(data, to: Document.currentSchemaVersion, using: Document.migrations)
        return try JSONDecoder().decode(Document.self, from: migrated)
    }

    public static func encode<Document: VersionedDocument>(_ document: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    /// 依次执行迁移，直到 `schemaVersion` 等于 `currentVersion`。已经是当前版本的数据原样返回。
    public static func migrate(
        _ data: Data,
        to currentVersion: Int,
        using migrations: [Int: SchemaMigration]
    ) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DocumentError.notAnObject
        }
        guard let version = object["schemaVersion"] as? Int else {
            throw DocumentError.missingSchemaVersion
        }
        guard (1...currentVersion).contains(version) else {
            throw DocumentError.unsupportedSchemaVersion(version)
        }
        guard version < currentVersion else { return data }
        for from in version..<currentVersion {
            guard let step = migrations[from] else { throw DocumentError.missingMigration(from: from) }
            try step(&object)
            object["schemaVersion"] = from + 1
        }
        return try JSONSerialization.data(withJSONObject: object)
    }
}

/// 一个 JSON 文件及其备份 `<文件名>.bak`。
///
/// 保存：先把当前能正常读取的文件复制为 `.bak`，再写临时文件并原子替换。
/// 读取：主文件不存在就用默认值；主文件读不了就用 `.bak`；也读不了就用默认值，并在结果里说明原因。
public struct JSONFileStore<Document: VersionedDocument>: Sendable {
    public enum Source: Equatable, Sendable {
        case primary
        case backup
        case defaultValue
    }

    public struct LoadResult: Sendable {
        public var document: Document
        public var source: Source
        /// 主文件或备份读取失败的原因，用于写诊断日志。主文件不存在不算失败。
        public var problems: [String]
    }

    public let url: URL

    public var backupURL: URL { url.appendingPathExtension("bak") }

    public init(url: URL) {
        self.url = url
    }

    public func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return LoadResult(document: Document.defaultValue, source: .defaultValue, problems: [])
        }
        var problems: [String] = []
        for (candidate, source) in [(url, Source.primary), (backupURL, Source.backup)] {
            do {
                let document = try DocumentCodec.decode(Document.self, from: Data(contentsOf: candidate))
                return LoadResult(document: document, source: source, problems: problems)
            } catch {
                problems.append("\(candidate.lastPathComponent): \(error)")
            }
        }
        return LoadResult(document: Document.defaultValue, source: .defaultValue, problems: problems)
    }

    public func save(_ document: Document) throws {
        let data = try DocumentCodec.encode(document)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // 主文件已损坏时不覆盖备份，否则会把唯一能用的旧版本也弄丢。
        if let current = try? Data(contentsOf: url),
           (try? DocumentCodec.decode(Document.self, from: current)) != nil {
            try current.write(to: backupURL, options: .atomic)
        }
        try data.write(to: url, options: .atomic)
    }
}

extension LayoutsFile: VersionedDocument {
    public static let defaultValue = LayoutsFile(displays: [])
}
