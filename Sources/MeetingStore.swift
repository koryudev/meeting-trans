import AVFoundation
import Darwin
import Foundation

enum MeetingLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case english = "en"
    case vietnamese = "vi"
    case japanese = "ja"
    case chinese = "zh"
    case korean = "ko"
    case arabic = "ar"
    case bengali = "bn"
    case burmese = "my"
    case cantonese = "yue"
    case czech = "cs"
    case dutch = "nl"
    case french = "fr"
    case german = "de"
    case gujarati = "gu"
    case hebrew = "he"
    case hindi = "hi"
    case indonesian = "id"
    case italian = "it"
    case kazakh = "kk"
    case khmer = "km"
    case malay = "ms"
    case marathi = "mr"
    case mongolian = "mn"
    case persian = "fa"
    case polish = "pl"
    case portuguese = "pt"
    case russian = "ru"
    case spanish = "es"
    case tamil = "ta"
    case telugu = "te"
    case thai = "th"
    case turkish = "tr"
    case ukrainian = "uk"
    case urdu = "ur"

    var id: String { rawValue }
    var metadata: SpeechCatalog.Language { SpeechCatalog.shared.languages.first { $0.code == rawValue }! }
    var label: String { ui(metadata.name, metadata.vi) }
    var modelFilename: String { metadata.file }
    static var replyTargets: [MeetingLanguage] { allCases.filter { $0 != .vietnamese } }
}

enum MeetingLanguageMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case automatic = "auto"
    case english = "en"
    case vietnamese = "vi"
    case japanese = "ja"
    case chinese = "zh"
    case korean = "ko"
    case arabic = "ar"
    case bengali = "bn"
    case burmese = "my"
    case cantonese = "yue"
    case czech = "cs"
    case dutch = "nl"
    case french = "fr"
    case german = "de"
    case gujarati = "gu"
    case hebrew = "he"
    case hindi = "hi"
    case indonesian = "id"
    case italian = "it"
    case kazakh = "kk"
    case khmer = "km"
    case malay = "ms"
    case marathi = "mr"
    case mongolian = "mn"
    case persian = "fa"
    case polish = "pl"
    case portuguese = "pt"
    case russian = "ru"
    case spanish = "es"
    case tamil = "ta"
    case telugu = "te"
    case thai = "th"
    case turkish = "tr"
    case ukrainian = "uk"
    case urdu = "ur"

    var id: String { rawValue }
    var fixedLanguage: MeetingLanguage? { MeetingLanguage(rawValue: rawValue) }
    var label: String { fixedLanguage?.label ?? ui("Auto · enabled languages", "Tự động · các tiếng đã bật") }
}

enum InputMode: String, CaseIterable, Codable, Identifiable {
    case application
    case system
    // Keep old session metadata and command-line integrations readable.
    case brave = "brave"
    case teamsDesktop
    case room = "room"

    var id: String { rawValue }
    static let selectable: [InputMode] = [.application, .system, .room]
    var needsAppAudio: Bool { self != .room }
    var requiresAppSelection: Bool { needsAppAudio && self != .system }
    var desktopLabel: String {
        switch self {
        case .system: ui("System", "Hệ thống")
        case .brave: ui("Browser", "Trình duyệt")
        case .teamsDesktop: "Teams"
        default: ui("App", "Ứng dụng")
        }
    }
    var label: String {
        switch self {
        case .application: ui("Application", "Ứng dụng")
        case .system: ui("System audio", "Toàn hệ thống")
        case .brave: "Teams Web"
        case .teamsDesktop: "Teams Desktop"
        case .room: ui("In person", "Họp trực tiếp")
        }
    }
}

enum TranslationState: String, Codable {
    case local, missingConfig, pending, failed, translated
}

enum MeetingState: String, Codable, Sendable {
    case recording, paused, completed, interrupted, deleting
}

struct Segment: Identifiable, Codable, Sendable {
    var id = UUID()
    let source: AudioSource
    let start: Double
    let end: Double
    let text: String
    var language: MeetingLanguage?
    var targetLanguage: MeetingLanguage?
    var languageConfidence: Float?
    var languageCorroborated = false
    var languageIsUncertain: Bool {
        !languageCorroborated && (languageConfidence ?? 1) < LiveUtterance.minimumLanguageConfidence
    }
    var translation: String?
    var translationState = TranslationState.local
    var translationError: String?
    var revision = 0
    var outputs: [MeetingLanguage]?
    var extraTargets: [MeetingLanguage] {
        outputs?.filter { $0 != language && $0 != targetLanguage } ?? []
    }
    mutating func selectOutputs(_ selected: [MeetingLanguage]) {
        outputs = selected
        targetLanguage = selected.first { $0 != language } ?? language
    }
}

extension Segment {
    private enum CodingKeys: String, CodingKey {
        case id, source, start, end, text, language, targetLanguage, languageConfidence, languageCorroborated
        case translation, translationState, translationError, revision, outputs
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        source = try values.decode(AudioSource.self, forKey: .source)
        start = try values.decode(Double.self, forKey: .start)
        end = try values.decode(Double.self, forKey: .end)
        text = try values.decode(String.self, forKey: .text)
        language = try values.decodeIfPresent(MeetingLanguage.self, forKey: .language)
        targetLanguage = try values.decodeIfPresent(MeetingLanguage.self, forKey: .targetLanguage)
        languageConfidence = try values.decodeIfPresent(Float.self, forKey: .languageConfidence)
        languageCorroborated = try values.decodeIfPresent(Bool.self, forKey: .languageCorroborated) ?? false
        translation = try values.decodeIfPresent(String.self, forKey: .translation)
        translationState = try values.decodeIfPresent(TranslationState.self, forKey: .translationState)
            ?? (translation == nil ? .local : .translated)
        translationError = try values.decodeIfPresent(String.self, forKey: .translationError)
        outputs = try values.decodeIfPresent([MeetingLanguage].self, forKey: .outputs)
        revision = try values.decodeIfPresent(Int.self, forKey: .revision) ?? 0
    }
}

struct Meeting: Identifiable, Codable, Sendable {
    var id = UUID()
    let startedAt: Date
    let language: MeetingLanguageMode
    let mode: InputMode
    var endedAt: Date?
    var segments: [Segment] = []
    var durationMS: Int64?
    var appBundle: String?
    var state: MeetingState?
    var title: String?

    func language(of segment: Segment) -> MeetingLanguage? {
        segment.language ?? language.fixedLanguage
    }

    func translationTarget(of segment: Segment) -> MeetingLanguage? {
        if let target = segment.targetLanguage { return target }
        guard let language = language(of: segment) else { return nil }
        return replyTarget(for: language, override: nil, context: nil)
    }
}

enum AudioChunkState: String, Sendable {
    case writing, ready, missing
}

struct AudioChunkRecord: Equatable, Sendable {
    let meetingID: UUID
    let source: AudioSource
    let sequence: Int64
    let startMS: Int64
    var endMS: Int64
    var state: AudioChunkState

    var relativePath: String { "\(meetingID.uuidString)/\(source.rawValue)/\(filename(temporary: false))" }

    func filename(temporary: Bool) -> String { temporary ? "\(sequence).tmp.m4a" : "\(sequence).m4a" }
}

struct AudioGapRecord: Equatable, Sendable {
    let meetingID: UUID
    let source: AudioSource
    let startMS: Int64
    let endMS: Int64
    let reason: String
}

final class MeetingStore: Sendable {
    let folder: URL
    let legacyFolder: URL
    var audioFolder: URL { folder.appendingPathComponent("Audio", isDirectory: true) }
    var databaseURL: URL { folder.appendingPathComponent("history.sqlite") }

    // Serialize changes, recovery and file operations across store instances in this process.
    private static let queue = DispatchQueue(label: "MeetingTrans.storage", qos: .utility)
    private let startup = Startup()

    private final class Startup: @unchecked Sendable {
        // Accessed exclusively on MeetingStore.queue.
        var database: MeetingDatabase?
        var issues: [String] = []
        var deletionIssues: [UUID: String] = [:]

        var recoveryIssues: [String] {
            issues + deletionIssues.values.sorted()
        }
    }

    convenience init(folder: URL) {
        self.init(folder: folder, legacyFolder: folder)
    }

    init(folder: URL, legacyFolder: URL) {
        self.folder = folder.standardizedFileURL.resolvingSymlinksInPath()
        self.legacyFolder = legacyFolder.standardizedFileURL
    }

    static func local() -> Self {
        let data = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = data.appendingPathComponent("Meeting Trans", isDirectory: true)
        return Self(folder: root, legacyFolder: root.appendingPathComponent("Meetings", isDirectory: true))
    }

    var recoveryIssues: [String] { Self.queue.sync { startup.recoveryIssues } }

    private func database() throws -> MeetingDatabase {
        if let db = startup.database { return db }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let db = try MeetingDatabase(url: databaseURL)
        startup.issues.removeAll()
        startup.deletionIssues.removeAll()
        try recover(db)
        startup.database = db
        return db
    }

    private func access<T>(_ body: (MeetingDatabase) throws -> T) throws -> T {
        try Self.queue.sync { try body(database()) }
    }

    private func accessAsync<T: Sendable>(_ body: @escaping @Sendable (MeetingDatabase) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Self.queue.async { [self] in continuation.resume(with: Result { try body(database()) }) }
        }
    }

    func load() throws -> (meetings: [Meeting], invalidCount: Int) {
        try access(load(from:))
    }

    func loadAsync() async throws -> (meetings: [Meeting], invalidCount: Int, recoveryIssues: [String]) {
        try await accessAsync { [self] db in
            let history = try load(from: db)
            return (history.meetings, history.invalidCount, startup.recoveryIssues)
        }
    }

    private func load(from db: MeetingDatabase) throws -> (meetings: [Meeting], invalidCount: Int) {
        let invalid = try importLegacy(db)
        return try db.transaction {
            let rows = try db.query("""
                SELECT id, started_at, ended_at, duration_ms, mode, app_bundle, language_mode, state, title
                FROM meetings WHERE state != 'deleting' ORDER BY started_at DESC, id
                """, map: readMeeting)
            let segments = try db.query("""
                SELECT meeting_id, segments.id, source, start_ms, end_ms, text, source_lang, target_lang,
                       translation, translation_state, error_code, revision, language_confidence, language_corroborated, display_languages
                FROM segments JOIN meetings ON meetings.id = segments.meeting_id
                WHERE meetings.state != 'deleting' ORDER BY meeting_id, start_ms, source, segments.id
                """) {
                (try $0.uuid(0), try readSegment($0))
            }
            let byMeeting = Dictionary(grouping: segments, by: \.0)
            return (rows.map { row in
                var meeting = row
                meeting.segments = byMeeting[row.id, default: []].map(\.1)
                return meeting
            }, invalid)
        }
    }

    /// Save a complete snapshot. Live callers use saveSegments between snapshots.
    func save(_ meeting: Meeting) throws {
        try access { try save(meeting, to: $0) }
    }

    func saveAsync(_ meeting: Meeting) async throws {
        try await accessAsync { [self] in try save(meeting, to: $0) }
    }

    func saveSessionStateAsync(_ meeting: Meeting) async throws {
        try await accessAsync { [self] db in
            try db.transaction {
                try requireMeeting(meeting.id, in: db)
                try writeMeeting(meeting, to: db)
            }
        }
    }

    private func save(_ meeting: Meeting, to db: MeetingDatabase) throws {
        try db.transaction {
            try writeMeeting(meeting, to: db)
            let old = try db.query("SELECT id FROM segments WHERE meeting_id = ?",
                                   [.text(meeting.id.uuidString)]) { try $0.uuid(0) }
            let removed = Set(old).subtracting(meeting.segments.map(\.id))
            for id in removed {
                try db.execute("DELETE FROM segments WHERE id = ?", [.text(id.uuidString)])
            }
            for segment in meeting.segments { try writeSegment(segment, for: meeting.id, to: db) }
        }
    }

    func saveSegments(_ segments: [Segment], meetingID: UUID) throws {
        guard !segments.isEmpty else { return }
        try access { try saveSegments(segments, meetingID: meetingID, to: $0) }
    }

    func saveSegmentsAsync(_ segments: [Segment], meetingID: UUID, requireApplied: Bool = false) async throws {
        guard !segments.isEmpty else { return }
        try await accessAsync { [self] in
            try saveSegments(segments, meetingID: meetingID, to: $0, requireApplied: requireApplied)
        }
    }

    func replaceSegmentsAsync(_ segments: [Segment], removing removed: Set<UUID>, meetingID: UUID) async throws {
        try await accessAsync { [self] db in
            try db.transaction {
                try requireMeeting(meetingID, in: db)
                for id in removed {
                    try db.execute("DELETE FROM segments WHERE id = ? AND meeting_id = ?",
                                   [.text(id.uuidString), .text(meetingID.uuidString)])
                }
                for segment in segments { try writeSegment(segment, for: meetingID, to: db, requireApplied: true) }
            }
        }
    }

    private func saveSegments(_ segments: [Segment], meetingID: UUID, to db: MeetingDatabase,
                              requireApplied: Bool = false) throws {
        try db.transaction {
            try requireMeeting(meetingID, in: db)
            for segment in segments {
                try writeSegment(segment, for: meetingID, to: db, requireApplied: requireApplied)
            }
        }
    }

    private func writeMeeting(_ meeting: Meeting, to db: MeetingDatabase) throws {
        let start = try milliseconds(meeting.startedAt.timeIntervalSince1970)
        let end = try meeting.endedAt.map { try milliseconds($0.timeIntervalSince1970) }
        let lastSegment = try meeting.segments.map { try milliseconds($0.end) }.max() ?? 0
        let elapsed = try meeting.endedAt.map { try milliseconds(max(0, $0.timeIntervalSince(meeting.startedAt))) }
        let duration = meeting.durationMS ?? max(lastSegment, elapsed ?? 0)
        let state = meeting.state ?? (meeting.endedAt == nil ? .recording : .completed)
        let changed = try db.execute("""
            INSERT INTO meetings(id,started_at,ended_at,duration_ms,mode,app_bundle,language_mode,state,title)
            SELECT ?,?,?,?,?,?,?,?,? WHERE NOT EXISTS (
              SELECT 1 FROM legacy_imports WHERE id = ? AND state = 'deleted'
            )
            ON CONFLICT(id) DO UPDATE SET ended_at = excluded.ended_at, duration_ms = excluded.duration_ms,
              mode = excluded.mode, app_bundle = excluded.app_bundle, language_mode = excluded.language_mode,
              state = excluded.state, title = excluded.title WHERE meetings.state != 'deleting'
            """, [.text(meeting.id.uuidString), .integer(start), .init(end), .integer(duration),
                  .text(meeting.mode.rawValue), .init(meeting.appBundle), .text(meeting.language.rawValue),
                  .text(state.rawValue), .init(meeting.title), .text(meeting.id.uuidString)])
        guard changed == 1 else { throw MeetingStorageError.unavailableMeeting(meeting.id) }
    }

    private func writeSegment(_ segment: Segment, for id: UUID, to db: MeetingDatabase,
                              requireApplied: Bool = false) throws {
        try validate(segment)
        let changed = try db.execute("""
            INSERT INTO segments(id,meeting_id,source,start_ms,end_ms,source_lang,target_lang,text,translation,
                                 translation_state,revision,error_code,language_confidence,language_corroborated,display_languages) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET source = excluded.source, start_ms = excluded.start_ms,
              end_ms = excluded.end_ms, source_lang = excluded.source_lang, target_lang = excluded.target_lang,
              text = excluded.text, translation = excluded.translation, translation_state = excluded.translation_state,
              revision = excluded.revision, error_code = excluded.error_code,
              language_confidence = excluded.language_confidence, language_corroborated = excluded.language_corroborated, display_languages = excluded.display_languages
            WHERE segments.meeting_id = excluded.meeting_id AND segments.revision <= excluded.revision
            """, [.text(segment.id.uuidString), .text(id.uuidString), .text(segment.source.rawValue),
                  .integer(try milliseconds(segment.start)), .integer(try milliseconds(segment.end)),
                  .init(segment.language?.rawValue), .init(segment.targetLanguage?.rawValue), .text(segment.text),
                  .init(segment.translation), .text(segment.translationState.rawValue), .integer(Int64(segment.revision)),
                  .init(segment.translationError), segment.languageConfidence.map { .real(Double($0)) } ?? .null,
                  .integer(segment.languageCorroborated ? 1 : 0), .init(segment.outputs?.map(\.rawValue).joined(separator: ","))])
        if changed == 0 {
            let owner = try db.query("SELECT meeting_id FROM segments WHERE id = ?",
                                     [.text(segment.id.uuidString)]) { try $0.uuid(0) }.first
            guard owner == id else { throw MeetingStorageError.invalidData("segment meeting ID") }
            if requireApplied { throw MeetingStorageError.invalidData("stale segment revision") }
        }
    }

    private func readMeeting(_ row: MeetingSQLRow) throws -> Meeting {
        Meeting(id: try row.uuid(0), startedAt: Date(timeIntervalSince1970: seconds(row.int(1))),
                language: try row.value(6, as: MeetingLanguageMode.self), mode: try row.value(4, as: InputMode.self),
                endedAt: row.optionalInt(2).map { Date(timeIntervalSince1970: seconds($0)) },
                durationMS: row.int(3), appBundle: row.string(5), state: try row.value(7, as: MeetingState.self),
                title: row.string(8))
    }

    private func readSegment(_ row: MeetingSQLRow) throws -> Segment {
        guard let text = row.string(5) else { throw MeetingStorageError.invalidData("segment text") }
        return Segment(id: try row.uuid(1), source: try row.value(2, as: AudioSource.self),
                       start: seconds(row.int(3)), end: seconds(row.int(4)), text: text,
                       language: row.string(6).flatMap(MeetingLanguage.init(rawValue:)),
                       targetLanguage: row.string(7).flatMap(MeetingLanguage.init(rawValue:)),
                       languageConfidence: row.optionalDouble(12).map(Float.init), languageCorroborated: row.int(13) == 1,
                       translation: row.string(8), translationState: try row.value(9, as: TranslationState.self),
                       translationError: row.string(10), revision: Int(row.int(11)),
                       outputs: row.string(14)?.split(separator: ",").compactMap { MeetingLanguage(rawValue: String($0)) })
    }

    private func requireMeeting(_ id: UUID, in db: MeetingDatabase) throws {
        let rows = try db.query("SELECT 1 FROM meetings WHERE id = ? AND state != 'deleting'",
                                [.text(id.uuidString)]) { $0.int(0) }
        guard !rows.isEmpty else { throw MeetingStorageError.unavailableMeeting(id) }
    }
}

private func seconds(_ milliseconds: Int64) -> Double { Double(milliseconds) / 1_000 }

private func milliseconds(_ seconds: Double) throws -> Int64 {
    guard let value = Int64(exactly: (seconds * 1_000).rounded()) else {
        throw MeetingStorageError.invalidData("timestamp")
    }
    return value
}

private func validate(_ segment: Segment) throws {
    guard segment.start >= 0, segment.end >= segment.start, segment.revision >= 0,
          segment.languageConfidence?.isFinite != false else {
        throw MeetingStorageError.invalidData("segment")
    }
    _ = try milliseconds(segment.start)
    _ = try milliseconds(segment.end)
}

extension MeetingStore {
    private struct LegacyDirectory {
        let descriptor: Int32
        let url: URL

        func entries() throws -> [String] {
            // Open a separate enumeration cursor without resolving the configured path again.
            let cursor = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard cursor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard let stream = fdopendir(cursor) else {
                let error = errno
                _ = Darwin.close(cursor)
                throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
            }
            defer { closedir(stream) }
            var names: [String] = []
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    return names
                }
                let capacity = Int(entry.pointee.d_namlen) + 1
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: capacity) {
                        String(validatingCString: $0)
                    }
                }
                guard let name else { throw MeetingStorageError.unsafePath(url) }
                if name != "." && name != ".." { names.append(name) }
            }
        }

        func jsonFiles() throws -> [String] {
            try entries().filter { name in
                guard !name.hasPrefix("."), url.appendingPathComponent(name).pathExtension == "json" else {
                    return false
                }
                var metadata = stat()
                // Leave uninspectable entries to the caller's per-file error handling.
                return fstatat(descriptor, name, &metadata, AT_SYMLINK_NOFOLLOW) != 0
                    || metadata.st_flags & UInt32(UF_HIDDEN) == 0
            }.sorted()
        }
    }

    private func openLegacyRoot() throws -> LegacyDirectory? {
        // O_NOFOLLOW applies to the legacy directory itself. Ancestor aliases such
        // as macOS /var still resolve normally.
        guard let descriptor = try openDirectory(legacyFolder.path, at: AT_FDCWD, reporting: legacyFolder) else {
            return nil
        }
        return LegacyDirectory(descriptor: descriptor, url: legacyFolder)
    }

    private func readLegacyFile(_ name: String, at directory: LegacyDirectory) throws -> (meeting: Meeting, identity: stat) {
        let file = directory.url.appendingPathComponent(name)
        var entry = stat()
        guard fstatat(directory.descriptor, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard entry.st_mode & S_IFMT == S_IFREG else { throw MeetingStorageError.unsafePath(file) }
        let descriptor = openat(directory.descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var identity = stat()
        guard fstat(descriptor, &identity) == 0, identity.st_mode & S_IFMT == S_IFREG,
              identity.st_dev == entry.st_dev, identity.st_ino == entry.st_ino else {
            throw MeetingStorageError.unsafePath(file)
        }
        let data = try handle.readToEnd() ?? Data()
        return (try JSONDecoder().decode(Meeting.self, from: data), identity)
    }

    private func importLegacy(_ db: MeetingDatabase) throws -> Int {
        guard let root = try openLegacyRoot() else { return 0 }
        defer { _ = Darwin.close(root.descriptor) }
        var invalidCount = 0
        for name in try root.jsonFiles() {
            let meeting: Meeting
            do {
                var legacy = try readLegacyFile(name, at: root).meeting
                _ = try milliseconds(legacy.startedAt.timeIntervalSince1970)
                if let end = legacy.endedAt { _ = try milliseconds(end.timeIntervalSince1970) }
                guard legacy.durationMS.map({ $0 >= 0 }) ?? true,
                      Set(legacy.segments.map(\.id)).count == legacy.segments.count else {
                    throw MeetingStorageError.invalidData("legacy meeting")
                }
                for index in legacy.segments.indices {
                    var segment = legacy.segments[index]
                    try validate(segment)
                    segment.language = segment.language ?? legacy.language.fixedLanguage
                    if segment.targetLanguage == nil, segment.language == .english || segment.language == .japanese {
                        segment.targetLanguage = .vietnamese
                    }
                    if segment.translationState == .pending { segment.translationState = .local }
                    legacy.segments[index] = segment
                }
                legacy.state = legacy.endedAt == nil ? .interrupted : .completed
                meeting = legacy
            } catch {
                invalidCount += 1
                continue
            }

            let id = MeetingSQLValue.text(meeting.id.uuidString)
            try db.transaction {
                let imported = try db.query("SELECT 1 FROM legacy_imports WHERE id = ?", [id]) { $0.int(0) }
                guard imported.isEmpty else { return }
                let existing = try db.query("SELECT 1 FROM meetings WHERE id = ?", [id]) { $0.int(0) }
                if existing.isEmpty {
                    // A malformed export can reuse a segment ID from a different meeting.
                    for segment in meeting.segments {
                        let owner = try db.query("SELECT meeting_id FROM segments WHERE id = ?",
                                                 [.text(segment.id.uuidString)]) { try $0.uuid(0) }.first
                        if owner != nil {
                            invalidCount += 1
                            return
                        }
                    }
                    try writeMeeting(meeting, to: db)
                    for segment in meeting.segments { try writeSegment(segment, for: meeting.id, to: db) }
                }
                try db.execute("INSERT INTO legacy_imports(id,filename,state) VALUES (?,?,'imported')",
                               [id, .text(name)])
            }
        }
        return invalidCount
    }
}

extension MeetingStore {
    func audioURL(for chunk: AudioChunkRecord, temporary: Bool = false) throws -> URL {
        guard chunk.sequence >= 0 else { throw MeetingStorageError.invalidData("audio sequence") }
        let meeting = audioFolder.appendingPathComponent(chunk.meetingID.uuidString, isDirectory: true)
        let track = meeting.appendingPathComponent(chunk.source.rawValue, isDirectory: true)
        let file = track.appendingPathComponent(chunk.filename(temporary: temporary))
        for url in [audioFolder, meeting, track] { try rejectSymlink(url) }
        _ = try regularFile(file.path, at: AT_FDCWD, reporting: file)
        return file
    }

    func saveAudioChunk(_ chunk: AudioChunkRecord) throws {
        try access { [self] db in
            try db.transaction {
                try requireMeeting(chunk.meetingID, in: db)
                _ = try audioURL(for: chunk)
                try writeChunk(chunk, to: db)
            }
        }
    }

    /// Inspect the persisted writing row and commit its surviving prefix and
    /// missing interval together. A retry leaves an already settled row alone.
    func reconcileFailedAudioChunk(_ chunk: AudioChunkRecord) throws {
        try access { [self] db in
            let pending = try chunks(in: db, where: """
                meeting_id = ? AND source = ? AND sequence = ?
                AND audio_chunks.state = 'writing' AND meetings.state != 'deleting'
                """, args: [.text(chunk.meetingID.uuidString), .text(chunk.source.rawValue),
                            .integer(chunk.sequence)])
            guard let record = pending.first else { return }
            let temporary = try audioURL(for: record, temporary: true)
            try reconcileAudioChunk(record, gapReason: "writerFailure", in: db)
            try? unlinkRegularFile(temporary.path, at: AT_FDCWD, reporting: temporary)
        }
    }

    func audioChunks(meetingID: UUID, source: AudioSource? = nil,
                     overlapping interval: Range<Int64>? = nil) throws -> [AudioChunkRecord] {
        guard interval?.isEmpty != true else { return [] }
        return try access { [self] db in
            var filter = "meeting_id = ? AND meetings.state != 'deleting'"
            var args: [MeetingSQLValue] = [.text(meetingID.uuidString)]
            if let source {
                filter += " AND source = ?"
                args.append(.text(source.rawValue))
            }
            if let interval {
                filter += " AND start_ms < ? AND end_ms > ? AND start_ms < end_ms"
                args += [.integer(interval.upperBound), .integer(interval.lowerBound)]
            }
            return try chunks(in: db, where: filter, args: args)
        }
    }

    func saveGapAsync(_ gap: AudioGapRecord) async throws {
        try await accessAsync { [self] db in try saveGap(gap, to: db) }
    }

    func saveGap(_ gap: AudioGapRecord) throws {
        try access { try saveGap(gap, to: $0) }
    }

    private func saveGap(_ gap: AudioGapRecord, to db: MeetingDatabase) throws {
        try db.transaction {
            try requireMeeting(gap.meetingID, in: db)
            try writeGap(gap, to: db)
        }
    }

    func gaps(meetingID: UUID, source: AudioSource? = nil) throws -> [AudioGapRecord] {
        try access { db in
            var filter = "meeting_id = ? AND state != 'deleting'"
            var arguments: [MeetingSQLValue] = [.text(meetingID.uuidString)]
            if let source {
                filter += " AND source = ?"
                arguments.append(.text(source.rawValue))
            }
            return try db.query("""
                SELECT meeting_id, source, start_ms, end_ms, reason
                FROM gaps JOIN meetings ON meetings.id = gaps.meeting_id
                WHERE \(filter) ORDER BY start_ms, source, end_ms, reason
                """, arguments) { row in
                guard let reason = row.string(4) else { throw MeetingStorageError.invalidData("gap reason") }
                return AudioGapRecord(meetingID: try row.uuid(0), source: try row.value(1, as: AudioSource.self),
                                      startMS: row.int(2), endMS: row.int(3), reason: reason)
            }
        }
    }

    private func chunks(in db: MeetingDatabase, where filter: String,
                        args: [MeetingSQLValue] = []) throws -> [AudioChunkRecord] {
        try db.query("""
            SELECT meeting_id, source, sequence, start_ms, end_ms, audio_chunks.state, relative_path
            FROM audio_chunks JOIN meetings ON meetings.id = audio_chunks.meeting_id
            WHERE \(filter) ORDER BY start_ms, source, sequence
            """, args) { row in
            let chunk = AudioChunkRecord(meetingID: try row.uuid(0), source: try row.value(1, as: AudioSource.self),
                                         sequence: row.int(2), startMS: row.int(3), endMS: row.int(4),
                                         state: try row.value(5, as: AudioChunkState.self))
            guard chunk.relativePath == row.string(6) else { throw MeetingStorageError.invalidData("audio path") }
            return chunk
        }
    }

    private func writeChunk(_ chunk: AudioChunkRecord, to db: MeetingDatabase) throws {
        let changed = try db.execute("""
            INSERT INTO audio_chunks(meeting_id,source,sequence,start_ms,end_ms,relative_path,state)
              VALUES (?,?,?,?,?,?,?)
            ON CONFLICT(meeting_id,source,sequence) DO UPDATE SET end_ms = excluded.end_ms, state = excluded.state
            WHERE audio_chunks.start_ms = excluded.start_ms
              AND (audio_chunks.state = 'writing' OR excluded.state != 'writing')
            """, [.text(chunk.meetingID.uuidString), .text(chunk.source.rawValue), .integer(chunk.sequence),
                  .integer(chunk.startMS), .integer(chunk.endMS), .text(chunk.relativePath), .text(chunk.state.rawValue)])
        guard changed == 1 else { throw MeetingStorageError.invalidData("audio chunk transition") }
    }

    private func writeGap(_ gap: AudioGapRecord, to db: MeetingDatabase) throws {
        try db.execute("""
            INSERT INTO gaps(meeting_id,source,start_ms,end_ms,reason) VALUES (?,?,?,?,?)
            ON CONFLICT(meeting_id,source,start_ms,end_ms,reason) DO NOTHING
            """, [.text(gap.meetingID.uuidString), .text(gap.source.rawValue),
                  .integer(gap.startMS), .integer(gap.endMS), .text(gap.reason)])
    }
}

extension MeetingStore {
    func markDeleting(_ id: UUID) throws {
        try access { [self] db in try markDeleting(id, in: db) }
    }

    func delete(_ id: UUID) throws {
        try access { try delete(id, from: $0) }
    }

    func deleteAsync(_ id: UUID) async throws {
        try await accessAsync { [self] db in try delete(id, from: db) }
    }

    private func delete(_ id: UUID, from db: MeetingDatabase) throws {
        try markDeleting(id, in: db)
        try attemptDeletion(id, in: db)
    }

    func markDeletingAsync(_ id: UUID) async throws {
        try await accessAsync { [self] db in try markDeleting(id, in: db) }
    }

    private func attemptDeletion(_ id: UUID, in db: MeetingDatabase) throws {
        do {
            try finishDeleting(id, in: db)
            startup.deletionIssues.removeValue(forKey: id)
        } catch {
            startup.deletionIssues[id] = ui("Could not delete session \(id). \(error.localizedDescription)", "Chưa xóa xong phiên \(id). \(error.localizedDescription)")
            throw error
        }
    }

    private func markDeleting(_ id: UUID, in db: MeetingDatabase) throws {
        let key = MeetingSQLValue.text(id.uuidString)
        try db.transaction {
            try db.execute("UPDATE meetings SET state = 'deleting' WHERE id = ?", [key])
            try db.execute("""
                INSERT INTO legacy_imports(id,state) VALUES (?,'deleted')
                ON CONFLICT(id) DO UPDATE SET state = 'deleted'
                """, [key])
        }
    }

    private func finishDeleting(_ id: UUID, in db: MeetingDatabase) throws {
        let key = MeetingSQLValue.text(id.uuidString)
        let root = try openLegacyRoot()
        defer { if let root { _ = Darwin.close(root.descriptor) } }
        let ownedChunks = try chunks(in: db, where: "meeting_id = ?", args: [key])
        try deleteAudio(for: id, chunks: ownedChunks)
        if let root {
            let marker = try db.query("SELECT filename FROM legacy_imports WHERE id = ?", [key]) { $0.string(0) }
            try deleteLegacy(for: id, original: marker.first ?? nil, at: root)
        }
        try db.execute("DELETE FROM meetings WHERE id = ? AND state = 'deleting'", [key])
    }

    private func deleteLegacy(for id: UUID, original: String?, at root: LegacyDirectory) throws {
        let staging = ".meeting-trans-delete-\(id.uuidString)"
        try recoverStagedLegacy(staging, at: root, meetingID: id)
        var unresolved: [String] = []
        for name in try root.jsonFiles() {
            let recorded = name == original
            let inspected: (meeting: Meeting, identity: stat)
            do { inspected = try readLegacyFile(name, at: root) }
            catch let error as POSIXError where error.code == .ENOENT { continue }
            catch {
                if recorded { unresolved.append(name) }
                continue
            }
            if inspected.meeting.id != id {
                if recorded { unresolved.append(name) }
                continue
            }
            try stageLegacyDeletion(name, inspected: inspected.identity, at: root, staging: staging, meetingID: id)
        }
        if !unresolved.isEmpty {
            throw MeetingStorageError.invalidData("không xác minh được JSON cũ: \(unresolved.joined(separator: ", "))")
        }
    }

    private func deleteAudio(for id: UUID, chunks: [AudioChunkRecord]) throws {
        guard let root = try openDirectory(folder.path, at: AT_FDCWD, reporting: folder) else { return }
        defer { _ = Darwin.close(root) }
        guard let audio = try openDirectory(audioFolder.lastPathComponent, at: root,
                                            reporting: audioFolder) else { return }
        defer { _ = Darwin.close(audio) }
        let meeting = audioFolder.appendingPathComponent(id.uuidString, isDirectory: true)
        guard let session = try openDirectory(id.uuidString, at: audio, reporting: meeting) else { return }
        defer { _ = Darwin.close(session) }
        // Only DB-owned paths are eligible. Anchor lookups to the opened directories
        // so replacing a parent with a symlink cannot redirect the removals.
        for (source, trackChunks) in Dictionary(grouping: chunks, by: \.source) {
            let track = meeting.appendingPathComponent(source.rawValue, isDirectory: true)
            guard let directory = try openDirectory(source.rawValue, at: session, reporting: track) else { continue }
            defer { _ = Darwin.close(directory) }
            for chunk in trackChunks {
                for temporary in [false, true] {
                    let name = chunk.filename(temporary: temporary)
                    try unlinkRegularFile(name, at: directory, reporting: track.appendingPathComponent(name))
                }
            }
            // AT_REMOVEDIR never removes untracked children. Empty folders are optional.
            _ = unlinkat(session, source.rawValue, AT_REMOVEDIR)
        }
        _ = unlinkat(audio, id.uuidString, AT_REMOVEDIR)
    }

    private func openDirectory(_ name: String, at parent: Int32, reporting url: URL) throws -> Int32? {
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor >= 0 { return descriptor }
        let error = errno
        if error == ENOENT { return nil }
        if error == ELOOP || error == ENOTDIR { throw MeetingStorageError.unsafePath(url) }
        throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }

    private func stageLegacyDeletion(_ name: String, inspected: stat, at root: LegacyDirectory,
                                     staging: String, meetingID: UUID) throws {
        if mkdirat(root.descriptor, staging, 0o700) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let url = root.url.appendingPathComponent(staging, isDirectory: true)
        guard let descriptor = try openDirectory(staging, at: root.descriptor, reporting: url) else {
            throw POSIXError(.ENOENT)
        }
        defer { _ = Darwin.close(descriptor) }
        let directory = LegacyDirectory(descriptor: descriptor, url: url)
        // Claim the input name atomically, then verify the claimed file again. If
        // another writer swapped the directory entry, preserve and restore its file.
        if renameatx_np(root.descriptor, name, descriptor, name, UInt32(RENAME_EXCL)) != 0 {
            if errno == ENOENT {
                try removeStagingDirectory(staging, at: root, opened: directory)
                return
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try finishStagedLegacy(name, in: directory, restoreTo: root, meetingID: meetingID, inspected: inspected)
        try removeStagingDirectory(staging, at: root, opened: directory)
    }

    private func recoverStagedLegacy(_ staging: String, at root: LegacyDirectory, meetingID: UUID) throws {
        let url = root.url.appendingPathComponent(staging, isDirectory: true)
        guard let descriptor = try openDirectory(staging, at: root.descriptor, reporting: url) else { return }
        defer { _ = Darwin.close(descriptor) }
        let directory = LegacyDirectory(descriptor: descriptor, url: url)
        for name in try directory.entries() {
            try finishStagedLegacy(name, in: directory, restoreTo: root, meetingID: meetingID)
        }
        try removeStagingDirectory(staging, at: root, opened: directory)
    }

    private func finishStagedLegacy(_ name: String, in directory: LegacyDirectory, restoreTo root: LegacyDirectory,
                                    meetingID: UUID, inspected: stat? = nil) throws {
        let staged = directory.url.appendingPathComponent(name)
        let contents = try? readLegacyFile(name, at: directory)
        if staged.pathExtension == "json", let contents, contents.meeting.id == meetingID,
           inspected.map({ $0.st_dev == contents.identity.st_dev && $0.st_ino == contents.identity.st_ino }) ?? true {
            try unlinkLegacy(name, at: directory, verifiedAs: contents.identity)
            return
        }
        guard renameatx_np(directory.descriptor, name, root.descriptor, name, UInt32(RENAME_EXCL)) == 0 else {
            throw MeetingStorageError.unsafePath(staged)
        }
        throw MeetingStorageError.unsafePath(root.url.appendingPathComponent(name))
    }

    private func removeStagingDirectory(_ name: String, at root: LegacyDirectory, opened staging: LegacyDirectory) throws {
        var current = stat()
        if fstatat(root.descriptor, name, &current, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var identity = stat()
        guard fstat(staging.descriptor, &identity) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard current.st_dev == identity.st_dev, current.st_ino == identity.st_ino else {
            throw MeetingStorageError.unsafePath(staging.url)
        }
        if unlinkat(root.descriptor, name, AT_REMOVEDIR) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func unlinkLegacy(_ name: String, at directory: LegacyDirectory, verifiedAs identity: stat) throws {
        var current = stat()
        if fstatat(directory.descriptor, name, &current, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard current.st_mode & S_IFMT == S_IFREG,
              current.st_dev == identity.st_dev, current.st_ino == identity.st_ino,
              current.st_size == identity.st_size,
              current.st_mtimespec.tv_sec == identity.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == identity.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == identity.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == identity.st_ctimespec.tv_nsec else {
            throw MeetingStorageError.unsafePath(directory.url.appendingPathComponent(name))
        }
        if unlinkat(directory.descriptor, name, 0) != 0 {
            if errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    private func recover(_ db: MeetingDatabase) throws {
        let deleting = try db.query("SELECT id FROM meetings WHERE state = 'deleting'") { try $0.uuid(0) }
        for id in deleting {
            try? attemptDeletion(id, in: db)
        }
        let unfinished = try chunks(in: db, where: "audio_chunks.state = 'writing' AND meetings.state != 'deleting'")
        for chunk in unfinished {
            do { try reconcileAudioChunk(chunk, gapReason: "interruptedAudio", in: db) }
            catch {
                startup.issues.append(ui("Could not recover \(chunk.relativePath). \(error.localizedDescription)", "Chưa khôi phục được tệp \(chunk.relativePath). \(error.localizedDescription)"))
            }
        }
        try db.transaction {
            try db.execute("UPDATE segments SET translation_state = 'local' WHERE translation_state = 'pending'")
            try db.execute("""
                UPDATE meetings SET state = 'interrupted', duration_ms = MAX(duration_ms,
                  COALESCE((SELECT MAX(end_ms) FROM segments WHERE meeting_id = meetings.id), 0),
                  COALESCE((SELECT MAX(end_ms) FROM audio_chunks WHERE meeting_id = meetings.id), 0),
                  COALESCE((SELECT MAX(end_ms) FROM gaps WHERE meeting_id = meetings.id), 0))
                WHERE state IN ('recording', 'paused', 'interrupted')
                """)
        }
    }

    private func reconcileAudioChunk(_ record: AudioChunkRecord, gapReason: String,
                                     in db: MeetingDatabase) throws {
        var chunk = record
        let final = try audioURL(for: chunk)
        let temporary = try audioURL(for: chunk, temporary: true)
        var duration = readableDuration(final)
        if duration == nil, let recovered = readableDuration(temporary) {
            try unlinkRegularFile(final.path, at: AT_FDCWD, reporting: final)
            try FileManager.default.moveItem(at: temporary, to: final)
            duration = recovered
        }
        if let duration {
            try unlinkRegularFile(temporary.path, at: AT_FDCWD, reporting: temporary)
            let (end, overflow) = chunk.startMS.addingReportingOverflow(duration)
            guard !overflow else { throw MeetingStorageError.invalidData("recovered audio end") }
            // The encoder can pad its last packet. The persisted end, when known,
            // bounds playback on the shared timeline.
            chunk.endMS = record.endMS > record.startMS ? min(end, record.endMS) : end
            chunk.state = .ready
        } else {
            chunk.state = .missing
        }
        try db.transaction {
            try writeChunk(chunk, to: db)
            if record.endMS > chunk.startMS {
                let missingStart = chunk.state == .ready ? chunk.endMS : chunk.startMS
                if missingStart < record.endMS {
                    try writeGap(AudioGapRecord(meetingID: chunk.meetingID, source: chunk.source,
                                                startMS: missingStart, endMS: record.endMS,
                                                reason: gapReason), to: db)
                }
            }
        }
    }

    private func readableDuration(_ url: URL) -> Int64? {
        guard let file = try? AVAudioFile(forReading: url),
              file.length > 0, file.fileFormat.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192) else { return nil }
        var frames: Int64 = 0
        while frames < file.length {
            let count = AVAudioFrameCount(min(Int64(buffer.frameCapacity), file.length - frames))
            do { try file.read(into: buffer, frameCount: count) }
            catch { break }
            guard buffer.frameLength > 0 else { break }
            frames += Int64(buffer.frameLength)
        }
        guard let duration = try? milliseconds(Double(frames) / file.fileFormat.sampleRate),
              duration > 0 else { return nil }
        return duration
    }

    private func rejectSymlink(_ url: URL) throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw MeetingStorageError.unsafePath(url)
        }
    }

    private func regularFile(_ name: String, at directory: Int32, reporting url: URL) throws -> Bool {
        var metadata = stat()
        if fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) != 0 {
            let error = errno
            if error == ENOENT { return false }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        guard metadata.st_mode & S_IFMT == S_IFREG else { throw MeetingStorageError.unsafePath(url) }
        return true
    }

    private func unlinkRegularFile(_ name: String, at directory: Int32, reporting url: URL) throws {
        guard try regularFile(name, at: directory, reporting: url) else { return }
        if unlinkat(directory, name, 0) != 0 {
            let error = errno
            if error != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        }
    }
}
