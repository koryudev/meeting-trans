import AppKit
import SwiftUI

@main
struct TranscriptScrollChecks {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let width: CGFloat = 650
        let height: CGFloat = 430
        let window = NSWindow(contentRect: CGRect(x: 180, y: 160, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let fixture = Fixture()
        let host = NSHostingView(rootView: Feed(fixture: fixture).frame(width: width, height: height))
        window.contentView = host
        window.orderFront(nil)
        Task { @MainActor in
            do {
                try await settle()
                guard let scroll = descendants(of: host).compactMap({ $0 as? NSScrollView }).first,
                      let document = scroll.documentView else {
                    throw Failure("Cannot find transcript scroll view")
                }

                try await verify("insertion before viewport", fixture: fixture, scroll: scroll) { _ in
                    fixture.rows.insert(Row(id: 60, height: 84), at: 3)
                }
                try await verify("expansion before viewport", fixture: fixture, scroll: scroll) { _ in
                    fixture.rows[4].height += 105
                }
                try await verify("insertion directly above the anchor", fixture: fixture, scroll: scroll) { index in
                    fixture.rows.insert(Row(id: 61, height: 44), at: index)
                }
                try await verify("expansion directly above the anchor", fixture: fixture, scroll: scroll) { index in
                    fixture.rows[index - 1].height += 145
                }
                try await verify("expansion of the partially visible anchor", fixture: fixture, scroll: scroll) { index in
                    fixture.rows[index].height += 62
                }
                try await verify("append while scrolled up", fixture: fixture, scroll: scroll) { _ in
                    fixture.rows.append(Row(id: 62, height: 120))
                }

                scrollTo(document.frame.height, in: scroll)
                try await settle()
                fixture.rows.append(Row(id: 63, height: 70))
                try await settle()
                let distance = document.frame.height - scroll.contentView.bounds.maxY
                guard abs(distance) <= 22 else { throw Failure("Live follow missed the newest row: \(distance) pt") }
                print("PASS live follow after append")
                fixture.autoScroll = false
                try await settle()
                let before = scroll.contentView.bounds.minY
                fixture.rows.append(Row(id: 64, height: 225))
                try await settle()
                guard abs(scroll.contentView.bounds.minY - before) <= 2 else {
                    throw Failure("Disabled follow moved the reader")
                }
                fixture.autoScroll = true
                try await settle()
                guard document.frame.height - scroll.contentView.bounds.maxY <= 22 else {
                    throw Failure("Re-enabling follow missed by \(document.frame.height - scroll.contentView.bounds.maxY)")
                }
                fixture.rows[fixture.rows.count - 1].height += 180
                try await settle()
                guard document.frame.height - scroll.contentView.bounds.maxY <= 22 else {
                    throw Failure("Growing translation missed by \(document.frame.height - scroll.contentView.bounds.maxY)")
                }
                print("PASS disabling, resuming and following a growing translation")
                let last = scroll.contentView.bounds.minY
                fixture.rows[fixture.rows.count - 1].height += 620
                try await settle()
                let moved = scroll.contentView.bounds.minY - last
                guard moved > 0, moved < height else { throw Failure("Skipped a screen of text: \(moved)") }
                try await Task.sleep(for: .seconds(2))
                guard document.frame.height - scroll.contentView.bounds.maxY <= 22 else {
                    throw Failure("Paging did not reach the last line")
                }
                print("PASS oversized translation advances with overlap")
                fixture.rows[fixture.rows.count - 1].height += 700
                try await settle()
                scrollTo(905, in: scroll)
                try await Task.sleep(for: .seconds(2.2))
                guard abs(scroll.contentView.bounds.minY - 905) < 2 else {
                    throw Failure("Automatic paging overrode manual reading")
                }
                print("PASS manual reading cancels delayed page advance")
                window.orderOut(nil)
                for style in [FloatingStyle.subtitle, .conversation] {
                    try await checkPanel(style)
                }
                exit(EXIT_SUCCESS)
            } catch {
                fputs("FAIL \(error)\n", stderr)
                exit(EXIT_FAILURE)
            }
        }
        app.run()
    }

    @MainActor
    private static func checkPanel(_ style: FloatingStyle) async throws {
        let id = UUID().uuidString
        let folder = URL(fileURLWithPath: "build", isDirectory: true).appendingPathComponent(id, isDirectory: true)
        let defaults = UserDefaults(suiteName: id)!
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        defaults.set(style.rawValue, forKey: "floating.style")
        let model = MeetingModel(store: MeetingStore(folder: folder), arguments: [])
        let first = Segment(source: .desktop, start: 1, end: 2, text: "Hello", language: .english,
                            translation: "Xin chào", translationState: .translated)
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .brave, segments: [first])
        try await model.begin(meeting)
        let controller = FloatingPanelController(defaults: defaults)
        controller.configure(model: model, capture: CaptureModel(arguments: []),
                             controls: FloatingSessionControls(stop: {}), reopenMain: {})
        guard let host = controller.panel?.contentView else { throw Failure("Missing panel") }
        host.layoutSubtreeIfNeeded()
        try await settle()
        // The taller conversation panel needs more text to actually overflow on macOS.
        let text = String(repeating: "Chúng ta sẽ gửi báo cáo vào thứ Sáu. ", count: 20)
        let second = Segment(source: .desktop, start: 3, end: 4, text: "Report", language: .english,
                             translation: text, translationState: .translated)
        model.ingest(TranscriptBatch(segments: [second], pendingStarts: [:]), meetingID: meeting.id)
        host.layoutSubtreeIfNeeded()
        try await settle()
        guard let scroll = descendants(of: host).compactMap({ $0 as? NSScrollView }).first,
              let doc = scroll.documentView, doc.frame.height > scroll.documentVisibleRect.height,
              scroll.documentVisibleRect.minY < scroll.documentVisibleRect.height else {
            throw Failure("Skipped opening lines in \(style)")
        }
        for _ in 0..<20 where doc.frame.height - scroll.documentVisibleRect.maxY > 22 {
            try await settle()
        }
        let gap = doc.frame.height - scroll.documentVisibleRect.maxY
        guard gap <= 22 else { throw Failure("Missed final lines in \(style) by \(gap)") }
        print("PASS \(style) panel reaches final lines of wrapped Vietnamese text")
        await model.flushPersistence()
    }

    @MainActor
    private static func verify(_ label: String, fixture: Fixture, scroll: NSScrollView,
                               change: (Int) -> Void) async throws {
        scrollTo(905, in: scroll)
        try await settle()
        guard let anchor = fixture.frames.filter({ _, frame in frame.minY <= 1 && frame.maxY > 8 })
            .min(by: { $0.value.minY < $1.value.minY }),
              let index = fixture.rows.firstIndex(where: { $0.id == anchor.key }), index > 0 else {
            throw Failure("No row straddled the top of the viewport")
        }
        change(index)
        try await settle()
        guard let after = fixture.frames[anchor.key], abs(after.minY - anchor.value.minY) <= 1 else {
            throw Failure("\(label) moved row \(anchor.key) from \(anchor.value.minY) to \(fixture.frames[anchor.key]?.minY ?? .infinity) pt")
        }
        print("PASS \(label) preserves row \(anchor.key) at \(after.minY) pt")
    }

    @MainActor
    private static func scrollTo(_ offset: CGFloat, in scroll: NSScrollView) {
        scroll.contentView.scroll(to: CGPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private static func settle() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }
}

@MainActor
private final class Fixture: ObservableObject {
    @Published var autoScroll = true
    @Published var rows = (0..<42).map { Row(id: $0, height: 61) }
    var frames: [Int: CGRect] = [:]
}

private struct Row: Identifiable {
    let id: Int
    var height: CGFloat
}

private struct Feed: View {
    @ObservedObject var fixture: Fixture

    var body: some View {
        TranscriptScroll(isLive: true, autoScroll: fixture.autoScroll) {
            ForEach(fixture.rows) { row in
                Text("Turn \(row.id)")
                    .frame(maxWidth: .infinity)
                    .frame(height: row.height)
                    .onGeometryChange(for: CGRect.self) { geometry in
                        geometry.frame(in: .scrollView)
                    } action: { frame in
                        fixture.frames[row.id] = frame
                    }
                    .onDisappear { fixture.frames.removeValue(forKey: row.id) }
            }
        }
    }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
