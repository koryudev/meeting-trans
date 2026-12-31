struct ReplyDraft {
    var text = "" {
        didSet {
            revision += 1
            result = nil
            resultTarget = nil
            error = nil
            needsTarget = false
        }
    }

    private(set) var revision = 0
    var result: String?
    var resultTarget: MeetingLanguage?
    var error: String?
    var needsTarget = false

    mutating func clear() { text = "" }
}
