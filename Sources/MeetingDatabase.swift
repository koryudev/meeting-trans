import Foundation
import SQLite3

enum MeetingStorageError: LocalizedError {
    case sqlite(String)
    case unsupportedSchema(Int64)
    case invalidData(String)
    case unavailableMeeting(UUID)
    case unsafePath(URL)

    var errorDescription: String? {
        switch self {
        case .sqlite(let message): return message
        case .unsupportedSchema(let version): return ui("Unsupported history version (\(version)).", "Phiên bản lịch sử không được hỗ trợ (\(version)).")
        case .invalidData(let field): return ui("Invalid history data (\(field)).", "Dữ liệu lịch sử không hợp lệ (\(field)).")
        case .unavailableMeeting(let id): return ui("Meeting \(id) is no longer available.", "Phiên \(id) không còn khả dụng.")
        case .unsafePath(let url): return ui("Invalid storage path · \(url.path)", "Đường dẫn lưu trữ không hợp lệ (\(url.path)).")
        }
    }
}

struct MeetingSQLRow {
    fileprivate let statement: OpaquePointer

    func string(_ index: Int32) -> String? {
        guard let value = sqlite3_column_text(statement, index) else { return nil }
        let bytes = UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, index)))
        return String(decoding: bytes, as: UTF8.self)
    }

    func int(_ index: Int32) -> Int64 { sqlite3_column_int64(statement, index) }
    func optionalInt(_ index: Int32) -> Int64? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : int(index)
    }
    func optionalDouble(_ index: Int32) -> Double? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : sqlite3_column_double(statement, index)
    }
    func uuid(_ index: Int32) throws -> UUID {
        guard let id = string(index).flatMap(UUID.init(uuidString:)) else {
            throw MeetingStorageError.invalidData("UUID")
        }
        return id
    }
    func value<T: RawRepresentable>(_ index: Int32, as type: T.Type) throws -> T
    where T.RawValue == String {
        guard let value = string(index).flatMap(T.init(rawValue:)) else {
            throw MeetingStorageError.invalidData(String(describing: type))
        }
        return value
    }
}

enum MeetingSQLValue {
    case text(String)
    case integer(Int64)
    case real(Double)
    case null

    init(_ text: String?) { self = text.map(Self.text) ?? .null }
    init(_ integer: Int64?) { self = integer.map(Self.integer) ?? .null }
}

/// Its owning store confines this connection and every statement to the storage queue.
final class MeetingDatabase {
    private let connection: OpaquePointer

    convenience init(url: URL) throws {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &handle,
                                     SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? ui("Cannot open SQLite.", "Không mở được SQLite.")
            sqlite3_close(handle)
            throw MeetingStorageError.sqlite(message)
        }
        self.init(connection: handle)
        sqlite3_busy_timeout(connection, 5_000)
        try execute("PRAGMA foreign_keys = ON")
        let version = try query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version <= 4 else { throw MeetingStorageError.unsupportedSchema(version) }
        guard try query("PRAGMA journal_mode = WAL", map: { $0.string(0) }).first == "wal" else {
            throw MeetingStorageError.sqlite(ui("Cannot enable SQLite WAL.", "Không bật được SQLite WAL."))
        }
        if version < 4 {
            try transaction {
                // Recheck under the write lock in case another process migrated it.
                let current = try query("PRAGMA user_version") { $0.int(0) }.first ?? 0
                guard current <= 4 else { throw MeetingStorageError.unsupportedSchema(current) }
                if current == 0 { try script(Self.schema) }
                if current < 2 {
                    try execute("ALTER TABLE segments ADD COLUMN language_confidence REAL")
                }
                if current < 3 {
                    try execute("ALTER TABLE segments ADD COLUMN language_corroborated INTEGER NOT NULL DEFAULT 0")
                }
                if current < 4 {
                    try execute("ALTER TABLE segments ADD COLUMN display_languages TEXT")
                    try execute("PRAGMA user_version = 4")
                }
            }
        }
    }

    private init(connection: OpaquePointer) { self.connection = connection }

    deinit { sqlite3_close(connection) }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            _ = try? execute("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    func execute(_ sql: String, _ values: [MeetingSQLValue] = []) throws -> Int {
        _ = try query(sql, values) { _ in () }
        return Int(sqlite3_changes(connection))
    }

    func query<T>(_ sql: String, _ values: [MeetingSQLValue] = [],
                  map: (MeetingSQLRow) throws -> T) throws -> [T] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &prepared, nil) == SQLITE_OK,
              let statement = prepared else { throw databaseError() }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == values.count else {
            throw MeetingStorageError.invalidData("SQLite parameters")
        }
        var index: Int32 = 1
        for value in values {
            let result: Int32
            switch value {
            case .integer(let number): result = sqlite3_bind_int64(statement, index, number)
            case .real(let number): result = sqlite3_bind_double(statement, index, number)
            case .null: result = sqlite3_bind_null(statement, index)
            case .text(let string):
                let bytes = string.utf8CString
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                result = bytes.withUnsafeBufferPointer {
                    sqlite3_bind_text64(statement, index, $0.baseAddress, UInt64($0.count - 1),
                                        transient, UInt8(SQLITE_UTF8))
                }
            }
            guard result == SQLITE_OK else { throw databaseError() }
            index += 1
        }
        var rows = [T]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW: rows.append(try map(MeetingSQLRow(statement: statement)))
            default: throw databaseError()
            }
        }
    }

    private func script(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError() }
    }

    private func databaseError() -> MeetingStorageError {
        .sqlite(String(cString: sqlite3_errmsg(connection)))
    }

    private static let schema = """
        CREATE TABLE IF NOT EXISTS meetings (
          id TEXT PRIMARY KEY NOT NULL, started_at INTEGER NOT NULL, ended_at INTEGER,
          duration_ms INTEGER NOT NULL CHECK(duration_ms >= 0), mode TEXT NOT NULL, app_bundle TEXT,
          language_mode TEXT NOT NULL, state TEXT NOT NULL, title TEXT
        );
        CREATE TABLE IF NOT EXISTS segments (
          id TEXT PRIMARY KEY NOT NULL, meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          source TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
          source_lang TEXT, target_lang TEXT, text TEXT NOT NULL, translation TEXT,
          translation_state TEXT NOT NULL, revision INTEGER NOT NULL DEFAULT 0, error_code TEXT,
          CHECK(start_ms >= 0 AND end_ms >= start_ms AND revision >= 0)
        );
        CREATE INDEX IF NOT EXISTS segment_time ON segments(meeting_id,start_ms,source);
        CREATE TABLE IF NOT EXISTS audio_chunks (
          meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          source TEXT NOT NULL, sequence INTEGER NOT NULL CHECK(sequence >= 0),
          start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL, relative_path TEXT NOT NULL,
          state TEXT NOT NULL CHECK(state IN ('writing','ready','missing')),
          PRIMARY KEY(meeting_id,source,sequence),
          CHECK(start_ms >= 0 AND end_ms >= start_ms)
        );
        CREATE INDEX IF NOT EXISTS audio_chunk_time ON audio_chunks(meeting_id,start_ms,source);
        CREATE TABLE IF NOT EXISTS gaps (
          meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          source TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL, reason TEXT NOT NULL,
          PRIMARY KEY(meeting_id,source,start_ms,end_ms,reason),
          CHECK(start_ms >= 0 AND end_ms > start_ms)
        );
        CREATE TABLE IF NOT EXISTS legacy_imports (
          id TEXT PRIMARY KEY NOT NULL, filename TEXT, state TEXT NOT NULL CHECK(state IN ('imported','deleted'))
        );
        """
}
