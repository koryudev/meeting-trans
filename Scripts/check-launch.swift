#!/usr/bin/env swift
import AppKit
import Foundation

// Launch the packaged app, including the main window and its hidden panel.
// No recording or cloud operation is requested.
let files = FileManager.default
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let bundle = root.appendingPathComponent(ProcessInfo.processInfo.environment["MEETING_APP_PATH"] ?? "build/Meeting Trans.app")
let temporary = root.appendingPathComponent("build").appendingPathComponent("meeting-launch-\(UUID())")
try files.createDirectory(at: temporary, withIntermediateDirectories: false,
                          attributes: [.posixPermissions: 0o700])
let process = Process()
process.executableURL = bundle.appendingPathComponent("Contents/MacOS/MeetingTrans")
process.arguments = ["--meeting-store", temporary.path, "--meeting-mode", "room"]
try process.run()
RunLoop.current.run(until: Date().addingTimeInterval(9))
let initialized = process.isRunning && files.fileExists(atPath: temporary.appendingPathComponent("history.sqlite").path)
if process.isRunning {
    for attempt in 0..<150 where process.isRunning {
        if attempt.isMultiple(of: 30), let app = NSRunningApplication(processIdentifier: process.processIdentifier),
           app.isFinishedLaunching { _ = app.terminate() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
}
guard !process.isRunning else {
    print("FAIL app did not quit")
    exit(1)
}
try files.removeItem(at: temporary)
guard initialized, process.terminationStatus == 0 else {
    print("FAIL app launch, temporary storage or clean exit")
    exit(1)
}
print("PASS packaged application launched with a fresh history and quit cleanly")
