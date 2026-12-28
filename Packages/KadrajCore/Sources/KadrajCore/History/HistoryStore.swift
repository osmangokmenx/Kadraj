import Foundation
import SQLite3

public enum CaptureKind: String, Codable, CaseIterable, Sendable { case screenshot, scrolling, recording, gif }

public struct HistoryEntry: Identifiable, Equatable, Sendable, Hashable {
    public var id: UUID
    public var kind: CaptureKind
    public var date: Date
    /// Name inside the history folder.
    public var fileName: String
    /// Name offered when the item is saved or dragged.
    public var displayName: String
    public var width: Int
    public var height: Int
    public var scale: Double
    public var byteCount: Int64
    public var appName: String?
    public var windowTitle: String?
    public var recognizedText: String?
    public var duration: Double?

    public init(
        id: UUID = UUID(), kind: CaptureKind, date: Date = Date(), fileName: String, displayName: String, width: Int, height: Int, scale: Double = 1,
        byteCount: Int64 = 0, appName: String? = nil, windowTitle: String? = nil, recognizedText: String? = nil, duration: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.date = date
        self.fileName = fileName
        self.displayName = displayName
        self.width = width
        self.height = height
        self.scale = scale
        self.byteCount = byteCount
        self.appName = appName
        self.windowTitle = windowTitle
        self.recognizedText = recognizedText
        self.duration = duration
    }
}

public struct RetentionPolicy: Codable, Equatable, Sendable {
    /// 0 keeps items forever.
    public var days: Int
    /// 0 means no limit.
    public var megabytes: Int
    public init(days: Int = 30, megabytes: Int = 2048) {
        self.days = days
        self.megabytes = megabytes
    }
}

/// Local capture history: files on disk, an SQLite index next to them.
public actor HistoryStore {
    private final class Connection: @unchecked Sendable {
        let handle: OpaquePointer
        init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { sqlite3_close_v2(handle) }
    }

    public nonisolated let folder: URL
    private let connection: Connection
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let columns = "id, kind, date, file, name, width, height, scale, bytes, app, title, text, duration"

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder.appending(path: "Thumbnails"), withIntermediateDirectories: true)
        let path = folder.appending(path: "index.sqlite").path
        do {
            connection = try Self.open(path)
        } catch {
            // A damaged index must not block captures. Keep it aside and start a new one.
            let backup = folder.appending(path: "index-damaged-\(Int(Date().timeIntervalSince1970)).sqlite")
            try? FileManager.default.moveItem(atPath: path, toPath: backup.path)
            for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
            connection = try Self.open(path)
        }
    }

    private static func open(_ path: String) throws -> Connection {
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &pointer, flags, nil) == SQLITE_OK, let pointer else {
            sqlite3_close_v2(pointer)
            throw KadrajError.databaseFailed("open")
        }
        let connection = Connection(pointer)
        sqlite3_busy_timeout(pointer, 2000)
        let schema = """
        PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-512;
        CREATE TABLE IF NOT EXISTS items(
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, date REAL NOT NULL, file TEXT NOT NULL, name TEXT NOT NULL,
            width INTEGER, height INTEGER, scale REAL, bytes INTEGER, app TEXT, title TEXT, text TEXT, duration REAL, search TEXT NOT NULL DEFAULT '');
        CREATE INDEX IF NOT EXISTS items_date ON items(date DESC);
        PRAGMA user_version=1;
        """
        guard sqlite3_exec(pointer, schema, nil, nil, nil) == SQLITE_OK else { throw KadrajError.databaseFailed(String(cString: sqlite3_errmsg(pointer))) }
        return connection
    }

    // MARK: SQL helpers

    private enum Value { case text(String), int(Int64), real(Double), null }

    @discardableResult
    private func run<T>(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) -> T?) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection.handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .int(let number): sqlite3_bind_int64(statement, index, number)
            case .real(let number): sqlite3_bind_double(statement, index, number)
            case .null: sqlite3_bind_null(statement, index)
            }
        }
        var output: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: if let value = row(statement) { output.append(value) }
            case SQLITE_DONE: return output
            case SQLITE_FULL: throw KadrajError.diskFull
            default: throw failure()
            }
        }
    }

    private func execute(_ sql: String, _ values: [Value] = []) throws { try run(sql, values) { _ in Optional<Int>.none } }
    private func failure() -> KadrajError { .databaseFailed(String(cString: sqlite3_errmsg(connection.handle))) }

    private static func entry(_ s: OpaquePointer) -> HistoryEntry? {
        func text(_ column: Int32) -> String? { sqlite3_column_text(s, column).map { String(cString: $0) } }
        guard let id = text(0).flatMap(UUID.init(uuidString:)), let kind = text(1).flatMap(CaptureKind.init(rawValue:)) else { return nil }
        return HistoryEntry(
            id: id, kind: kind, date: Date(timeIntervalSince1970: sqlite3_column_double(s, 2)), fileName: text(3) ?? "", displayName: text(4) ?? "",
            width: Int(sqlite3_column_int64(s, 5)), height: Int(sqlite3_column_int64(s, 6)), scale: sqlite3_column_double(s, 7),
            byteCount: sqlite3_column_int64(s, 8), appName: text(9), windowTitle: text(10), recognizedText: text(11),
            duration: sqlite3_column_type(s, 12) == SQLITE_NULL ? nil : sqlite3_column_double(s, 12)
        )
    }

    /// Case- and accent-insensitive form that also treats the Turkish ı/İ as i.
    public static func searchForm(_ text: String) -> String {
        text.replacingOccurrences(of: "ı", with: "i").replacingOccurrences(of: "İ", with: "i")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }

    // MARK: Files

    public nonisolated func fileURL(_ entry: HistoryEntry) -> URL { folder.appending(path: entry.fileName) }
    public nonisolated func thumbnailURL(_ id: UUID) -> URL { folder.appending(path: "Thumbnails/\(id.uuidString).jpg") }
    /// Holds the edits of a video and, when recordings are kept editable, its separate layers.
    public nonisolated func editingFolder(_ id: UUID) -> URL { folder.appending(path: "Editing/\(id.uuidString)") }
    public nonisolated func packageURL(_ id: UUID) -> URL { editingFolder(id).appending(path: "recording.\(RecordingPackage.fileExtension)") }
    public nonisolated func hasPackage(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: packageURL(id).appending(path: RecordingPackage.documentName).path) }

    // MARK: Writing

    /// Moves or copies `source` into the history folder and indexes it.
    @discardableResult
    public func add(_ entry: HistoryEntry, from source: URL, thumbnail: Data?, moving: Bool = false) throws -> HistoryEntry {
        var entry = entry
        entry.fileName = "\(entry.id.uuidString).\(source.pathExtension)"
        let target = fileURL(entry)
        do {
            if source.standardizedFileURL != target.standardizedFileURL {
                if moving { try FileManager.default.moveItem(at: source, to: target) } else { try FileManager.default.copyItem(at: source, to: target) }
            }
            entry.byteCount = Int64((try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if let thumbnail { try thumbnail.write(to: thumbnailURL(entry.id), options: .atomic) }
            try save(entry)
        } catch {
            throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error
        }
        return entry
    }

    /// Takes over the separate layers of a recording that is already in the history.
    public func adoptPackage(_ source: URL, for id: UUID) throws {
        guard try entry(id) != nil else { return }
        try FileManager.default.createDirectory(at: editingFolder(id), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: packageURL(id))
        try FileManager.default.moveItem(at: source, to: packageURL(id))
        try refreshSize(id)
    }

    /// Counts everything that belongs to an entry, so the size limit covers layers and edits too.
    public func refreshSize(_ id: UUID) throws {
        guard var entry = try entry(id) else { return }
        let size = DiskSpace.size(of: fileURL(entry)) + DiskSpace.size(of: editingFolder(id))
        guard size != entry.byteCount else { return }
        entry.byteCount = size
        try save(entry)
    }

    private func save(_ e: HistoryEntry) throws {
        let search = Self.searchForm([e.displayName, e.appName, e.windowTitle, e.recognizedText].compactMap { $0 }.joined(separator: "\n"))
        func optional(_ text: String?) -> Value { text.map(Value.text) ?? .null }
        try execute("INSERT OR REPLACE INTO items(\(Self.columns), search) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", [
            .text(e.id.uuidString), .text(e.kind.rawValue), .real(e.date.timeIntervalSince1970), .text(e.fileName), .text(e.displayName),
            .int(Int64(e.width)), .int(Int64(e.height)), .real(e.scale), .int(e.byteCount), optional(e.appName), optional(e.windowTitle),
            optional(e.recognizedText), e.duration.map(Value.real) ?? .null, .text(search)
        ])
    }

    public func setRecognizedText(_ text: String, for id: UUID) throws {
        guard var entry = try entry(id) else { return }
        entry.recognizedText = text
        try save(entry)
    }

    // MARK: Reading

    public func entry(_ id: UUID) throws -> HistoryEntry? {
        try run("SELECT \(Self.columns) FROM items WHERE id=?", [.text(id.uuidString)], row: Self.entry).first
    }

    public func entries(matching query: String = "", kinds: Set<CaptureKind> = [], limit: Int = 200, offset: Int = 0) throws -> [HistoryEntry] {
        var clauses: [String] = [], values: [Value] = []
        for word in Self.searchForm(query).split(whereSeparator: \.isWhitespace) {
            clauses.append("instr(search, ?) > 0")
            values.append(.text(String(word)))
        }
        if !kinds.isEmpty {
            clauses.append("kind IN (\(kinds.map { _ in "?" }.joined(separator: ",")))")
            values += kinds.map { .text($0.rawValue) }
        }
        let filter = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        return try run("SELECT \(Self.columns) FROM items \(filter) ORDER BY date DESC LIMIT ? OFFSET ?", values + [.int(Int64(limit)), .int(Int64(offset))], row: Self.entry)
    }

    /// Pictures that still need text recognition, newest first.
    public func unindexed(limit: Int = 20) throws -> [HistoryEntry] {
        try run("SELECT \(Self.columns) FROM items WHERE text IS NULL AND kind IN ('screenshot','scrolling') ORDER BY date DESC LIMIT ?", [.int(Int64(limit))], row: Self.entry)
    }

    public func usage() throws -> (count: Int, bytes: Int64) {
        try run("SELECT COUNT(*), COALESCE(SUM(bytes),0) FROM items") { (Int(sqlite3_column_int64($0, 0)), sqlite3_column_int64($0, 1)) }.first ?? (0, 0)
    }

    // MARK: Deleting

    public func delete(_ ids: [UUID]) throws {
        for id in ids {
            guard let entry = try entry(id) else { continue }
            try execute("DELETE FROM items WHERE id=?", [.text(id.uuidString)])
            try? FileManager.default.removeItem(at: fileURL(entry))
            try? FileManager.default.removeItem(at: thumbnailURL(id))
            try? FileManager.default.removeItem(at: editingFolder(id))
        }
    }

    public func deleteAll() throws {
        while true {
            let batch = try entries(limit: 500).map(\.id)
            guard !batch.isEmpty else { break }
            try delete(batch)
        }
        try execute("VACUUM")
    }

    /// Applies the age limit first, then removes the oldest items until the size fits. The newest item always stays, and so
    /// does everything in `keeping`, for example a video that is open in the editor.
    @discardableResult
    public func prune(_ policy: RetentionPolicy, keeping: Set<UUID> = [], now: Date = Date()) throws -> [UUID] {
        var removed: [UUID] = []
        if policy.days > 0 {
            let cutoff = now.addingTimeInterval(-Double(policy.days) * 86_400).timeIntervalSince1970
            removed = try run("SELECT id FROM items WHERE date < ?", [.real(cutoff)]) { UUID(uuidString: String(cString: sqlite3_column_text($0, 0))) }.filter { !keeping.contains($0) }
            try delete(removed)
        }
        if policy.megabytes > 0 {
            var total = try usage().bytes
            let limit = Int64(policy.megabytes) * 1_048_576
            if total > limit {
                let oldest = try run("SELECT id, bytes FROM items ORDER BY date ASC") { row -> (UUID, Int64)? in
                    guard let id = UUID(uuidString: String(cString: sqlite3_column_text(row, 0))) else { return nil }
                    return (id, sqlite3_column_int64(row, 1))
                }
                var excess: [UUID] = []
                for (id, bytes) in oldest.dropLast() where total > limit && !keeping.contains(id) {
                    excess.append(id)
                    total -= bytes
                }
                try delete(excess)
                removed += excess
            }
        }
        return removed
    }
}
