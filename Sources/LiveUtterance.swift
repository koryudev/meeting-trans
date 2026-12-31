import Foundation

struct LiveUtterance: Identifiable, Equatable, Sendable {
    static let minimumLanguageConfidence: Float = 0.65

    let id = UUID()
    var committed: [String] = []
    var open: [String] = []
    var tail: [String] = []
    var revision = 0
    var source: AudioSource = .desktop
    var start: Double = 0
    var end: Double = 0
    var language: MeetingLanguage?
    var languageIsUncertain = true

    var preview: String { (committed + open + tail).joined() }

    mutating func apply(_ event: ASREvent, language: MeetingLanguage) {
        let previous = preview
        switch event.type {
        case "commit":
            committed += Self.fragments(event.words ?? [], language: language, hasPrefix: !committed.isEmpty)
            open = []
            tail = []
        case "replace":
            committed = Self.fragments(event.words ?? [], language: language, hasPrefix: false)
            open = []
            tail = []
        case "partial":
            open = Self.fragments(event.open ?? [], language: language, hasPrefix: !committed.isEmpty)
            tail = Self.fragments(event.tail ?? [], language: language, hasPrefix: !committed.isEmpty || !open.isEmpty)
        default:
            return
        }
        if preview != previous { revision += 1 }
    }

    mutating func setLanguage(_ language: MeetingLanguage, uncertain: Bool) {
        if self.language != language {
            self.language = language
            committed = []
            open = []
            tail = []
            revision += 1
        } else if languageIsUncertain != uncertain {
            revision += 1
        }
        languageIsUncertain = uncertain
    }

    private static func fragments(_ words: [ASREvent.Word], language: MeetingLanguage, hasPrefix: Bool) -> [String] {
        var continuation = hasPrefix
        return words.compactMap { word in
            guard !word.text.isEmpty else { return nil }
            let space = continuation && word.join != true && language != .japanese
            continuation = true
            return space ? " " + word.text : word.text
        }
    }
}
