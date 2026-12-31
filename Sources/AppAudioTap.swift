import AudioToolbox
import CoreAudio
import Darwin
import Foundation

struct AppAudioProcess: Equatable {
    let object: AudioObjectID
    let pid: pid_t
    let isRunningOutput: Bool
}

final class AppAudioTapInput {
    private let metrics: AudioMetrics
    // Read and written only on the IO callback queue.
    private var accepted = false

    init(metrics: AudioMetrics) {
        self.metrics = metrics
    }

    func start(startDevice: () throws -> Void, validate: () throws -> Void) rethrows {
        try startDevice()
        try validate()
        metrics.queue.sync { accepted = true }
    }

    func receive(_ data: UnsafePointer<AudioBufferList>, time: AudioTimeStamp, format: AudioStreamBasicDescription) {
        guard accepted else { return }
        metrics.desktopTap(data, time: time, format: format)
    }
}

final class AppAudioTap {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private(set) var processIDs: [AudioObjectID: pid_t] = [:]

    func start(processes: [AppAudioProcess], metrics: AudioMetrics) throws {
        try start(processes: processes, metrics: metrics, validate: {})
    }

    enum Scope {
        case application([AppAudioProcess])
        case system

        func makeDescription() throws -> CATapDescription {
            switch self {
            case .application(let processes):
                guard !processes.isEmpty else {
                    throw CaptureIssue(ui("Play audio in the selected app and try again.", "Hãy phát âm thanh trong ứng dụng đã chọn rồi thử lại."))
                }
                return CATapDescription(stereoMixdownOfProcesses: processes.map(\.object))
            case .system:
                return CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            }
        }
    }

    func start(processes: [AppAudioProcess], metrics: AudioMetrics, validate: () throws -> Void) throws {
        try start(scope: .application(processes), metrics: metrics, validate: validate)
    }

    func start(scope: Scope, metrics: AudioMetrics, validate: () throws -> Void) throws {
        do {
            let description = try scope.makeDescription()
            description.name = "Meeting Trans audio"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap), ui("create the audio tap", "tạo audio tap"))
            var property = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                      mScope: kAudioObjectPropertyScopeGlobal,
                                                      mElement: kAudioObjectPropertyElementMain)
            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tap, &property, 0, nil, &size, &format), ui("read the tap format", "đọc định dạng audio tap"))
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceNameKey: "Meeting Trans private tap",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
                ]
            ]
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), ui("open the temporary capture device", "mở thiết bị thu tạm"))
            let inputFormat = format
            let input = AppAudioTapInput(metrics: metrics)
            try check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, metrics.queue) { _, data, time, _, _ in
                input.receive(data, time: time.pointee, format: inputFormat)
            }, ui("attach the tap input", "gắn đầu vào audio tap"))
            try input.start(startDevice: { try check(AudioDeviceStart(device, callback), ui("start the audio tap", "bắt đầu audio tap")) },
                            validate: validate)
            if case .application(let processes) = scope {
                processIDs = Dictionary(uniqueKeysWithValues: processes.map { ($0.object, $0.pid) })
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
            self.callback = nil
        }
        if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
            device = kAudioObjectUnknown
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = kAudioObjectUnknown
        }
        processIDs = [:]
    }

    deinit { stop() }

    static func audioProcesses(of root: pid_t?) throws -> [AppAudioProcess] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        try check(AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size), ui("list audio processes", "liệt kê tiến trình audio"))
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard !objects.isEmpty else { return [] }
        try objects.withUnsafeMutableBytes { data in
            guard let base = data.baseAddress else { return }
            try check(AudioObjectGetPropertyData(system, &address, 0, nil, &size, base), ui("read the audio process", "đọc tiến trình audio"))
        }
        return objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride).compactMap { object in
            guard let pid = property(object, kAudioProcessPropertyPID, zero: pid_t(0)),
                  root.map({ belongs(pid, to: $0) }) ?? true else { return nil }
            let running = property(object, kAudioProcessPropertyIsRunningOutput, zero: UInt32(0))
            return AppAudioProcess(object: object, pid: pid, isRunningOutput: running == 1)
        }
    }

    var isAlive: Bool {
        Self.property(device, kAudioDevicePropertyDeviceIsAlive, zero: UInt32(0)) == 1
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        let device = property(AudioObjectID(kAudioObjectSystemObject), selector, zero: AudioObjectID(0))
        return device == kAudioObjectUnknown ? nil : device
    }

    private static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, zero: T) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = zero
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? value : nil
    }

    private static func belongs(_ pid: pid_t, to root: pid_t) -> Bool {
        var current = pid
        while current > 1 {
            if current == root { return true }
            var info = proc_bsdshortinfo()
            let bytes = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(current, PROC_PIDT_SHORTBSDINFO, 0, &info, bytes) == bytes,
                  info.pbsi_ppid != UInt32(current) else { return false }
            current = pid_t(info.pbsi_ppid)
        }
        return false
    }
}

private func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else {
        if status == kAudioDevicePermissionsError {
            throw CaptureIssue(ui("Allow Meeting Trans in Screen & System Audio Recording, then reopen the app if prompted.", "Không có quyền thu tiếng ứng dụng. Mở Cài đặt quyền → Screen & System Audio Recording, cho phép Meeting Trans rồi mở lại app nếu macOS yêu cầu."))
        }
        throw CaptureIssue(ui("Cannot \(operation) (Core Audio \(status)). Check Screen & System Audio Recording permissions or play a sound and try again.", "Không thể \(operation) (Core Audio \(status)). Kiểm tra quyền Screen & System Audio Recording hoặc phát âm thử rồi thử lại."))
    }
}
