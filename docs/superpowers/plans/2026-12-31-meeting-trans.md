# Meeting Trans Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Theo dõi phụ đề Nhật/Anh → Việt, chuẩn bị câu trả lời Việt → Nhật/Anh bằng giọng nói hoặc bàn phím và nghe lại đúng đoạn sau cuộc họp.

**Architecture:** Một tiến trình native sở hữu phiên, hai giao diện dùng chung trạng thái. Âm thanh đi vào hai nhánh ghi và nhận dạng độc lập. Lưu câu cuối trước khi đợi Google, giữ bản tạm và câu gõ trong bộ nhớ.

**Tech Stack:** Swift, SwiftUI, AppKit, Core Audio process tap, AVFoundation, SQLite3, TinyASR/TinyLID qua CTinyASR, Google Cloud Translation Basic v2.

**Spec:** [Thiết kế đã duyệt ngày 31/12/2026](../specs/2026-12-31-meeting-trans-design.md)

## Global Constraints

- Mac Apple Silicon chạy macOS 15 trở lên. Dùng Scripts/build.sh và xcrun swiftc. Giữ tham số dòng lệnh hiện tại, bao gồm --meeting-store.
- Teams Web trên Brave là trình duyệt kiểm thử đầu tiên. Teams Desktop thu theo ứng dụng. Họp trực tiếp chỉ dùng micro.
- Một phiên hoạt động. MainActor cập nhật giao diện. Callback audio chỉ nhận timestamp và sao chép mẫu vào vùng đệm có giới hạn. Tách hàng đợi theo nguồn.
- Google mặc định tắt mỗi lần mở app. Chỉ gửi chữ khi bật dịch. Không đưa âm thanh, nội dung thật, API key hoặc bản nháp vào log và Git.
- Chỉ lưu câu nói cuối, bản dịch cuối, đích, nguồn, mốc phát và âm thanh. Câu gõ biến mất khi xóa hoặc kết thúc phiên.
- Phạm vi loại trừ dịch vụ nền, tự gửi vào Teams, phát giọng dịch vào cuộc gọi, tóm tắt AI và phân biệt danh tính người nói.

---

## Lộ trình và điều kiện chuyển mốc

| Mốc | Việc | Kết quả kiểm tra được |
|---|---|---|
| M1 · Nhận dạng và chọn đích | 01–03 | Ba ngôn ngữ chạy ngoại tuyến. Quy tắc đích và yêu cầu Google đúng trên dữ liệu mẫu |
| M2 · Phiên có thể phục hồi | 04–08 | Mở lại JSON cũ, ghi tách nguồn, dừng an toàn, nghe và xóa phiên thử |
| M3 · Dịch trực tiếp | 09–11 | Một dòng cập nhật theo lượt, dịch tạm và cuối đúng thứ tự, gõ câu riêng |
| M4 · Giao diện | 12–13 | Cửa sổ chính và hai kiểu nổi dùng chung phiên, chuyển đổi khi đang ghi |
| M5 · Nghiệm thu | 14 | Báo cáo độ trễ, độ chính xác, đồng bộ, quyền và thử nghiệm Teams thực tế |

Thứ tự mặc định là 01 → 14. Xác minh hai rủi ro sớm ở bước đầu bằng cách kiểm tra model và nguồn Teams. Nếu thiếu Teams Desktop, vẫn thực hiện được phần dùng mẫu và Brave. Ghi trạng thái chưa kiểm chứng cho đúng nền tảng bị thiếu.

## Bản đồ mã nguồn

Các đường dẫn S/ và K/ trong bảng dưới tương ứng Sources/ và Scripts/. Từng nhiệm vụ ghi đường dẫn đầy đủ. Dấu + chỉ tệp dự kiến tạo trong giai đoạn triển khai.

| Phần | Giữ và sửa | Tạo mới |
|---|---|---|
| Model và nhận dạng | K/prepare-tinyasr.sh, K/build.sh, K/speech-fixtures.sh, S/TinyASR.swift | S/LiveUtterance.swift |
| Điều phối và dịch | S/MeetingModel.swift, S/CloudTranslation.swift | S/LanguageRouting.swift, S/TranslationQueue.swift, S/ReplyDraft.swift |
| Lưu và phục hồi | S/MeetingStore.swift | S/MeetingDatabase.swift, S/AudioArchive.swift, S/MeetingPlayback.swift |
| Âm thanh | S/CaptureModel.swift, S/AppAudioTap.swift, S/AudioMetrics.swift | S/SessionClock.swift |
| Giao diện | S/MeetingTrans.swift | S/TranscriptView.swift, S/ReplyComposer.swift, S/FloatingPanel.swift |
| Kiểm thử | K/MVPChecks.swift, K/check-mvp.sh, README.md | Evidence/meeting-trans-acceptance.md |

## Cách thực hiện và kiểm tra

- [ ] Đọc [kết quả bản cũ](../../../Evidence/mvp.md) và [cách thử hai nguồn](../../../Evidence/capture.md). Tại thư mục dự án chạy từng lệnh sau trước khi thay đổi. Ghi lỗi có sẵn, phiên bản OS, phần cứng và nguồn khả dụng vào báo cáo nghiệm thu.

~~~bash
uname -m
sw_vers
xcrun swiftc --version
say -v '?' | rg 'vi_VN|ja_JP|en_US'
ls -d /Applications/*Teams*.app
./Scripts/build.sh
./Scripts/check-mvp.sh
~~~

- [ ] Xác nhận build ký ad hoc thành công và ba chế độ engine, cloud, reopen chạy trong kho tạm. Khi thiếu giọng đọc vi_VN, dùng mẫu WAV tiếng Việt được phép, PCM mono 48 kHz có cùng câu ở 01. Khi thiếu nguồn thực, đánh dấu riêng ca kiểm thử thiết bị.
- [ ] Mỗi đoạn Swift bên dưới là phần cần thêm tại vị trí nêu trong nhiệm vụ. Đặt phép thử trong MVPChecks.main trước switch cho kiểm tra thuần, trong engineCheck hoặc cloudCheck cho ca chuyên biệt. Dùng check(_:_:), không dùng assert vì swiftc chạy -O. Đánh giá biểu thức throws/async trước khi truyền Bool vào check.
- [ ] Với ca thay đổi lưu trữ, tạo thư mục con UUID bên trong kho thử, tránh ảnh hưởng phép thử reopen vốn đòi đúng một phiên. Không dùng thư mục lịch sử cá nhân. Khi kiểm tra giao diện, mở bản build bằng các lệnh sau trong cùng terminal.

~~~bash
trial_store="$(mktemp -d "$PWD/build/acceptance.XXXXXX")"
open -n "build/Meeting Trans.app" --args --meeting-store "$trial_store"
~~~

**Điểm lưu công việc.** Workspace lúc lập kế hoạch chưa có Git. Mỗi nhiệm vụ kết thúc bằng ghi nhận kết quả và danh sách tệp. Chỉ dùng lệnh commit khi đang ở Git repository của dự án. Chỉ stage đúng tệp nhiệm vụ, bỏ qua build/, .superpowers/, dữ liệu cá nhân và cấu hình. Không cần remote để chạy kế hoạch.

### 01 · Model tiếng Việt và TinyLID

**Tệp** — `Scripts/prepare-tinyasr.sh`, `Scripts/build.sh`, `Scripts/speech-fixtures.sh`, `Scripts/check-mvp.sh`, `Sources/MeetingStore.swift`, `Sources/TinyASR.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — Mã ja/en và TinyAutomaticRecognizer.transcribe(_:origin:after:) hiện có
- **Đầu ra** — MeetingLanguage.vietnamese, MeetingLanguage.modelFilename: String, ba model dùng chung một lần tải

- [ ] Trong engineCheck, thêm ca tiếng Việt vào vòng lặp hiện có. Đổi expected sang switch riêng cho từng ngôn ngữ.

~~~swift
try check(MeetingLanguage(rawValue: "vi") == .vietnamese, "Decode Vietnamese")
// Trong vòng lặp theo nguồn, sau khi tạo text
if language == .vietnamese {
    try check(text.contains("báo cáo"), "Vietnamese reference words")
}
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do enum thiếu vietnamese hoặc thiếu tài nguyên.
- [ ] Đọc danh sách file của revision model_revision đã ghim trước khi dùng tên vi.tzf bên dưới. Nếu tên khác, dùng đúng tên ở cả ba script và modelFilename. Kiểm tra tải thành công, tinylid_detect trả vi với mẫu Việt trước khi bật tự động.

~~~bash
fetch_model vi.tzf & vi_pid=$!
wait "$vi_pid"
# Trong speech-fixtures.sh, trước vòng chuyển định dạng
voice_vi="$(say -v '?' | awk '/vi_VN/ {print $1; exit}')"
test -n "$voice_vi"
say -v "$voice_vi" -r 155 -o build/tones/vi.aiff 'Tôi sẽ gửi báo cáo vào sáng thứ sáu.'
~~~

- [ ] Thêm vi vào nhãn, rawValue, modelFilename và bảng tra model của TinyAutomaticRecognizer. Truyền ja,en,vi vào tinylid_detect. Nếu mã lạ, trả lỗi thay vì chọn tiếng Anh. Giữ khóa tiếng gốc JA/EN.
- [x] Tạo vi.wav bằng giọng vi_VN với câu “Tôi sẽ gửi báo cáo vào sáng thứ sáu”. Cả build.sh và check-mvp.sh kiểm tra model. Riêng check-mvp.sh kiểm tra các mẫu WAV và gọi speech-fixtures.sh khi thiếu. Chạy automaticCheck với ba mẫu liên tiếp trên cùng nguồn.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi engine nhận đúng cả ba mã, ja/en cũ vẫn đạt và app tải lại model khi offline.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Scripts/prepare-tinyasr.sh Scripts/build.sh Scripts/speech-fixtures.sh Scripts/check-mvp.sh Sources/MeetingStore.swift Sources/TinyASR.swift Scripts/MVPChecks.swift
git commit -m "feat: enable Vietnamese transcription and language detection" -- Scripts/prepare-tinyasr.sh Scripts/build.sh Scripts/speech-fixtures.sh Scripts/check-mvp.sh Sources/MeetingStore.swift Sources/TinyASR.swift Scripts/MVPChecks.swift
~~~

### 02 · Chọn ngôn ngữ đích theo mốc âm thanh

**Tệp** — `+Sources/LanguageRouting.swift`, `Sources/MeetingStore.swift`, `Sources/MeetingModel.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — MeetingLanguage, Segment.start/end: Double tính bằng giây và AudioSource
- **Đầu ra** — replyTarget(for:override:context:) -> MeetingLanguage? và Segment.targetLanguage: MeetingLanguage?

- [ ] Kiểm tra đích mặc định, khóa thủ công và khi câu Việt đứng đầu.

~~~swift
try check(replyTarget(for: .vietnamese, override: nil, context: nil) == nil, "Ask first")
try check(replyTarget(for: .english, override: .japanese, context: nil) == .vietnamese, "EN to VI")
try check(replyTarget(for: .vietnamese, override: .japanese, context: .english) == .japanese, "Lock")
try check(replyTarget(for: .vietnamese, override: nil, context: .english) == .english, "Auto")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do chưa có replyTarget.
- [ ] Thêm hàm thuần dưới đây. UI chỉ cho ghi đè bằng Nhật hoặc Anh. Thêm targetLanguage tùy chọn để giải mã được JSON cũ.

~~~swift
func replyTarget(for source: MeetingLanguage, override: MeetingLanguage?,
                 context: MeetingLanguage?) -> MeetingLanguage? {
    if source != .vietnamese { return .vietnamese }
    return override ?? context
}
~~~

- [ ] Trong MeetingModel, với online lọc source == .desktop, cùng phòng lọc .microphone. Lấy câu JA/EN đáng tin có end lớn nhất ≤ start của câu Việt. Giữ câu Việt ở trạng thái chờ nếu lượt trước đang xử lý. Chỉ chờ nhận dạng, không chờ bản dịch.
- [ ] Khi chưa có ngữ cảnh, hai nút Nhật/Anh gán đích cho những câu chờ và mặc định tạm. Đích thủ công có hiệu lực với lượt đang mở và lượt mới. Khi về tự động, dùng ngữ cảnh ngầm mới nhất. Thử JA → VI → EN → VI, nói chồng, kết quả đảo thứ tự và phiên mới.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi mọi ca định tuyến đúng và câu đã chốt giữ đích khi chọn lại.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/LanguageRouting.swift Sources/MeetingStore.swift Sources/MeetingModel.swift Scripts/MVPChecks.swift
git commit -m "feat: route replies using meeting context" -- Sources/LanguageRouting.swift Sources/MeetingStore.swift Sources/MeetingModel.swift Scripts/MVPChecks.swift
~~~

### 03 · Google Translation hai chiều

**Tệp** — `Sources/CloudTranslation.swift`, `Sources/MeetingModel.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — Đích từ 02 và CloudTranslator.Send hiện có
- **Đầu ra** — CloudTranslator.translate(_:from:to:using:) async throws -> String với to: MeetingLanguage = .vietnamese

- [ ] Trong cloudCheck dùng transport giả, giải mã request trước khi trả JSON. Thử bốn cặp JA/EN ↔ VI với đúng source và target.

~~~swift
let probe = CloudTranslator { request in
    let payload = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    guard payload["source"] as? String == "vi", payload["target"] as? String == "ja"
    else { throw TranslationProblem.invalidResponse }
    let data = Data(#"{"data":{"translations":[{"translatedText":"はい"}]}}"#.utf8)
    return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
}
let answer = try await probe.translate("Vâng", from: .vietnamese, to: .japanese,
                                       using: TranslationConfiguration(apiKey: "test"))
try check(answer == "はい", "VI to JA")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do tham số to còn thiếu.
- [ ] Thay target cố định của Payload bằng let target: String. Giữ header cấu hình, từ chối redirect và timeout hiện có.

~~~swift
request.httpBody = try JSONEncoder().encode(
    Payload(q: [text], source: language.rawValue, target: target.rawValue)
)
~~~

- [ ] Dùng targetLanguage đã lưu ở cả lần gửi đầu và thử lại. Giữ nguyên văn khi thiếu đích, cấu hình, lỗi mạng hoặc HTTP. Phân biệt 429 với 403, lưu Retry-After cho bước 10.
- [ ] Kiểm tra cấu hình tắt không gọi transport. Dùng khóa giả cho toàn bộ test tự động. Chuyển matcher cũ chỉ yêu cầu vi sang kiểm tra theo từng cặp.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi 4 cặp đúng, ca lỗi cũ vẫn đạt và dữ liệu gửi chỉ gồm q, source, target, format.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/CloudTranslation.swift Sources/MeetingModel.swift Scripts/MVPChecks.swift
git commit -m "feat: translate both directions through Google" -- Sources/CloudTranslation.swift Sources/MeetingModel.swift Scripts/MVPChecks.swift
~~~

### 04 · SQLite và nhập lịch sử JSON

**Tệp** — `+Sources/MeetingDatabase.swift`, `Sources/MeetingStore.swift`, `Sources/MeetingModel.swift`, `Scripts/build.sh`, `Scripts/check-mvp.sh`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — MeetingStore(folder:), load(), save(_:), Meeting, Segment của bản cũ và targetLanguage từ 02
- **Đầu ra** — Giữ giao diện MeetingStore, thêm init(folder:) mở history.sqlite trong kho thử, lưu thời gian theo ms

- [ ] Trong cloudCheck, dùng kho con riêng. Ghi một phiên JSON không có ngôn ngữ ở cấp câu, nhập hai lần, kiểm tra ID, mốc và đích.

~~~swift
let folder = store.folder.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var legacy = Meeting(startedAt: Date(), language: .english, mode: .brave)
legacy.segments = [Segment(source: .desktop, start: 1.25, end: 2.5, text: "Hi")]
try JSONEncoder().encode(legacy).write(to: folder.appendingPathComponent("old.json"))
for _ in 0..<2 {
    let rows = try MeetingStore(folder: folder).load().meetings
    try check(rows.count == 1 && rows.first?.segments.first?.targetLanguage == .vietnamese, "Import once")
}
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu suy ra đích và chưa tạo SQLite.
- [ ] Dùng import SQLite3, liên kết -lsqlite3 cho cả hai lệnh swiftc. Tạo schema theo §7 thiết kế với user_version=1, khóa ngoại ON, WAL, khóa chính id, chỉ mục (meeting_id,start_ms,source). Đặt Audio/ và history.sqlite cùng cấp Meetings/ ở kho thật, trong folder ở kho thử. Tách đường dẫn gốc và thư mục JSON cũ bằng tham số riêng tại MeetingStore.local().

~~~sql
CREATE TABLE IF NOT EXISTS segments (
  id TEXT PRIMARY KEY, meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  source TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
  source_lang TEXT, target_lang TEXT, text TEXT NOT NULL, translation TEXT,
  translation_state TEXT NOT NULL, revision INTEGER NOT NULL DEFAULT 0, error_code TEXT,
  CHECK(start_ms >= 0 AND end_ms >= start_ms)
);
CREATE INDEX IF NOT EXISTS segment_time ON segments(meeting_id,start_ms,source);
~~~

- [ ] Một hàng đợi ghi tuần tự ngoài MainActor. Bind tham số bằng sqlite3_bind_*, finalize statement, rollback khi lỗi. Upsert ID thay đổi theo revision, tránh ghi lại toàn bộ lịch sử cho từng câu. Dùng cùng giao dịch cho dữ liệu và dấu nhập legacy_imports gồm ID, tên tệp gốc, trạng thái.
- [ ] Chuyển pending về local khi mở lại sau gián đoạn, giữ lỗi đếm tệp hỏng. Đọc ngôn ngữ câu hoặc fallback chế độ phiên. Kiểm thử JSON thiếu trường, tệp hỏng, retry, ngắt trước COMMIT và chạy lại. Giữ JSON gốc cho đến khi người dùng xóa phiên.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi reopen đọc đúng 1 phiên mẫu, nhập lặp không trùng, PRAGMA integrity_check trả ok.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/MeetingDatabase.swift Sources/MeetingStore.swift Sources/MeetingModel.swift Scripts/build.sh Scripts/check-mvp.sh Scripts/MVPChecks.swift
git commit -m "feat: persist meetings and migrate legacy JSON" -- Sources/MeetingDatabase.swift Sources/MeetingStore.swift Sources/MeetingModel.swift Scripts/build.sh Scripts/check-mvp.sh Scripts/MVPChecks.swift
~~~

### 05 · Đồng hồ phiên và vòng đời ghi

**Tệp** — `+Sources/SessionClock.swift`, `Sources/MeetingModel.swift`, `Sources/AudioMetrics.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — PCMChunk.pts, ProcessInfo.systemUptime và MeetingModel.start(capture:)
- **Đầu ra** — SessionClock(origin: Double), milliseconds(at: Double) -> Int64, pause(at: Double), resume(at: Double)

- [ ] Kiểm tra đồng hồ không trôi khi tạm dừng.

~~~swift
var clock = SessionClock(origin: 100)
clock.pause(at: 102)
try check(clock.milliseconds(at: 107) == 2000, "Pause freezes time")
clock.resume(at: 112)
try check(clock.milliseconds(at: 112.25) == 2250, "Resume offset")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu SessionClock.
- [ ] Dùng cùng gốc monotonic cho desktop và microphone. Khởi tạo pausedAt: Double? và excluded: Double = 0. Khi resume cộng khoảng dừng vào excluded đúng một lần.

~~~swift
func milliseconds(at time: Double) -> Int64 {
    let elapsed = (pausedAt ?? time) - origin - excluded
    return Int64((max(0, elapsed) * 1000).rounded())
}
~~~

- [ ] Thêm phase idle, preparing, recording, paused, saving. Chặn start kép, chốt lượt khi pause, reset mốc resampler khi resume, loại mẫu của phiên trước bằng UUID. Cho phép dừng từ paused.
- [ ] Chuẩn bị kho trước capture. Nếu lỗi mở capture hoặc lưu, dừng nguồn đã mở, dọn phiên trống, quay về idle. Khi máy ngủ gọi pause. Đợi người dùng tiếp tục sau khi thức.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi tạm dừng 10 giây không tạo âm câm, start/stop lặp không nhân đôi phiên.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/SessionClock.swift Sources/MeetingModel.swift Sources/AudioMetrics.swift Scripts/MVPChecks.swift
git commit -m "feat: synchronize session time and pause state" -- Sources/SessionClock.swift Sources/MeetingModel.swift Sources/AudioMetrics.swift Scripts/MVPChecks.swift
~~~

### 06 · Nguồn Teams Web, Desktop và phòng

**Tệp** — `Sources/CaptureModel.swift`, `Sources/AppAudioTap.swift`, `Sources/AudioMetrics.swift`, `Sources/MeetingModel.swift`, `Sources/MeetingStore.swift`, `Sources/MeetingTrans.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — AppChoice, InputMode.brave/room, CaptureModel.startAudioOnly và SessionClock
- **Đầu ra** — InputMode.teamsDesktop, InputMode.needsAppAudio: Bool, chọn PID ứng dụng trước khi bắt đầu

- [ ] Kiểm tra phân loại nguồn và giải mã mode cũ.

~~~swift
try check(InputMode(rawValue: "brave") == .brave, "Legacy web")
try check(InputMode.teamsDesktop.needsAppAudio && InputMode.brave.needsAppAudio, "Online")
try check(!InputMode.room.needsAppAudio, "Mic only")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do mode Teams Desktop chưa tồn tại.
- [ ] Bổ sung teamsDesktop và nhãn cho switch. Gỡ điều kiện chỉ Brave trong sourceChoices và guard start. Với Web hiển thị trình duyệt, tên phiên bản và phạm vi thu cả ứng dụng. Với Teams ưu tiên bundle tìm thấy trên máy. Phòng bỏ qua quyền thu âm ứng dụng.

~~~swift
extension InputMode {
    var needsAppAudio: Bool { self != .room }
}
~~~

- [ ] Tái sử dụng AppAudioTap.audioProcesses(of:) và PID con. Đối chiếu PID phát âm thực. Khi PID mất, xác minh lại bundle và ứng dụng đã chọn, mở tap mới. Nếu có nhiều ứng viên yêu cầu chọn lại. Không tự chuyển sang thu cả hệ thống.
- [ ] Dùng monitor theo dõi lỗi tap và đổi thiết bị. Giữ micro khi mất app, ghi gaps theo nguồn. Hiện hai meter hoặc một meter trước khi ghi, xả bộ đệm thử. Test nguồn im lặng khác với mất PID.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi mode cũ mở được, nguồn thử độc lập theo Evidence/capture.md, từ chối quyền có đường quay lại.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/CaptureModel.swift Sources/AppAudioTap.swift Sources/AudioMetrics.swift Sources/MeetingModel.swift Sources/MeetingStore.swift Sources/MeetingTrans.swift Scripts/MVPChecks.swift
git commit -m "feat: capture the chosen meeting application and microphone" -- Sources/CaptureModel.swift Sources/AppAudioTap.swift Sources/AudioMetrics.swift Sources/MeetingModel.swift Sources/MeetingStore.swift Sources/MeetingTrans.swift Scripts/MVPChecks.swift
~~~

### 07 · Ghi M4A và phục hồi

**Tệp** — `+Sources/AudioArchive.swift`, `Sources/MeetingDatabase.swift`, `Sources/MeetingModel.swift`, `Sources/AudioMetrics.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — PCMChunk, SessionClock.milliseconds(at:), kho SQLite
- **Đầu ra** — AudioArchive.append(_ chunk: PCMChunk) throws, finish() throws, static func chunkIndex(ms: Int64) -> Int64

- [ ] Kiểm tra ranh giới và tạo hai nguồn tổng hợp 31 giây trong kho thử.

~~~swift
try check(AudioArchive.chunkIndex(ms: 29_999) == 0, "First file")
try check(AudioArchive.chunkIndex(ms: 30_000) == 1, "Rotate")
let samples = (0..<48_000).map { Float(sin(2 * Double.pi * 431 * Double($0) / 48_000)) }
try check(samples.count == 48_000, "One second input")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu bộ ghi và chỉ mục chunk.
- [ ] Sao chép mẫu một lần. Mỗi nguồn có luồng ghi tuần tự, chuyển về mono AAC 64 kbps bằng AVFoundation. Tách buffer tại biên 30 giây, chốt sớm khi pause hay đổi format. Số sequence tăng theo tệp thực kể cả hai tệp cùng khoảng 30 giây.

~~~swift
extension AudioArchive {
    static func chunkIndex(ms: Int64) -> Int64 { ms / 30_000 }
    static var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ]
    }
}
~~~

- [ ] Tạo audio_chunks theo §7 với trạng thái writing trước khi ghi vào sequence.tmp.m4a. Đóng encoder, đổi tên cùng thư mục, cập nhật ready. Khi khởi động đối soát writing với cả hai tên tệp, kiểm tra thời lượng đọc được, chuyển đoạn thiếu thành gap. Đánh dấu phiên chưa đóng bị gián đoạn.
- [ ] Mô phỏng ngắt sau đổi tên và trước commit. Thử hết dung lượng bằng bộ ghi giả ném lỗi. Ưu tiên ghi hơn ASR, giới hạn buffer, ghi gap khi rớt mẫu. Dừng an toàn khi lỗi ghi kéo dài. Xả hai hàng đợi trước endedAt.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi mỗi nguồn có hai tệp đọc được, phục hồi lặp không trùng, thiếu dung lượng giữ tệp đã chốt.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/AudioArchive.swift Sources/MeetingDatabase.swift Sources/MeetingModel.swift Sources/AudioMetrics.swift Scripts/MVPChecks.swift
git commit -m "feat: archive separate audio tracks and recover interrupted sessions" -- Sources/AudioArchive.swift Sources/MeetingDatabase.swift Sources/MeetingModel.swift Sources/AudioMetrics.swift Scripts/MVPChecks.swift
~~~

### 08 · Nghe lại và xóa phiên

**Tệp** — `+Sources/MeetingPlayback.swift`, `Sources/MeetingStore.swift`, `Sources/MeetingDatabase.swift`, `Sources/MeetingTrans.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — audio_chunks và segments theo §7, archive từ 07
- **Đầu ra** — playbackSlice(sentence: Range<Int64>, chunk: Range<Int64>) -> Range<Int64>?, MeetingStore.delete(_ id: UUID) throws

- [ ] Kiểm tra câu qua biên tệp với offset tính từ đầu mỗi tệp.

~~~swift
let sentence: Range<Int64> = 29_800..<30_300
try check(playbackSlice(sentence: sentence, chunk: 0..<30_000) == 29_800..<30_000, "First part")
try check(playbackSlice(sentence: sentence, chunk: 30_000..<60_000) == 0..<300, "Second part")
try check(playbackSlice(sentence: sentence, chunk: 60_000..<90_000) == nil, "Disjoint")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu playbackSlice.
- [ ] Lọc theo phiên, nguồn và giao thời gian. Tính offset bằng hàm dưới. AVAudioPlayerNode.scheduleSegment dùng sample rate đã giải mã. Nghe cả cuộc họp trên hai node chung đồng hồ, giữ khoảng trống khi có gap.

~~~swift
func playbackSlice(sentence: Range<Int64>, chunk: Range<Int64>) -> Range<Int64>? {
    guard sentence.overlaps(chunk) else { return nil }
    let overlap = sentence.clamped(to: chunk)
    return (overlap.lowerBound - chunk.lowerBound)..<(overlap.upperBound - chunk.lowerBound)
}
~~~

- [ ] Nút phát từng câu hủy đoạn trước. Khi đang thu, khóa phát. Thiếu file hoặc chỉ có JSON thì hiển thị lý do và giữ lời. Thêm thanh tua chung, nhãn nguồn và mốc.
- [ ] Xóa sau xác nhận tên phiên. Đánh dấu deleting trước khi hủy phát và dịch. Kiểm tra đường dẫn thuộc kho đúng phiên, xóa M4A và JSON đã nhập, cascade dữ liệu và giữ dấu xóa. Mở lại giữa từng bước để kiểm tra retry.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi phát đúng nguồn qua biên, xóa lại an toàn và không tái nhập JSON.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/MeetingPlayback.swift Sources/MeetingStore.swift Sources/MeetingDatabase.swift Sources/MeetingTrans.swift Scripts/MVPChecks.swift
git commit -m "feat: replay timestamped speech and delete meetings safely" -- Sources/MeetingPlayback.swift Sources/MeetingStore.swift Sources/MeetingDatabase.swift Sources/MeetingTrans.swift Scripts/MVPChecks.swift
~~~

### 09 · Phụ đề streaming theo lượt

**Tệp** — `+Sources/LiveUtterance.swift`, `Sources/TinyASR.swift`, `Sources/MeetingModel.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — TinySourceSession.push(_:), finish(), ASREvent và bộ nhận diện từ 01
- **Đầu ra** — LiveUtterance có id: UUID, committed/open/tail: [String], revision: Int, preview: String; TranscriptRunner.drain() giữ segments, issue và thêm previews: [LiveUtterance]

- [ ] Kiểm tra thay đuôi tạm cùng ID, không lặp từ đã chốt. Các chuỗi thử đã gồm khoảng trắng.

~~~swift
var line = LiveUtterance()
let key = line.id
line.committed = ["Can "]
line.open = ["we "]
line.tail = ["go"]
line.tail = ["test"]
try check(line.id == key && line.preview == "Can we test", "Replace tail")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu LiveUtterance.
- [ ] Thêm mảng open và tail tùy chọn vào ASREvent. Dùng quy tắc join theo ngôn ngữ có sẵn trước khi ghép. Thay phần tạm trên partial, nối từ commit, xóa phần tạm cũ. Chốt một lần ở cuối lượt hoặc finish. Thử chuỗi commit, partial, partial, commit, finish.

~~~swift
struct LiveUtterance {
    let id = UUID()
    var committed: [String] = []
    var open: [String] = []
    var tail: [String] = []
    var revision = 0
    var preview: String { (committed + open + tail).joined() }
}
~~~

- [ ] Đổi automaticSources để chạy TinyLID sau khoảng 0,8 giây có tiếng. Lưu đệm đầu, phát lại qua model được chọn, tiếp tục push từng khối. Giữ riêng resampler mỗi nguồn. Khi dự đoán đổi, reset phiên ASR, tăng revision và thay preview cùng ID. Tách gần 15 giây tại biên đã chốt.
- [ ] Chạy fixture câu ngắn, dài, khoảng lặng và hai nguồn nói chồng. Khi nhận diện yếu, cho chọn nguồn ngôn ngữ và xử lý lại từ archive. Giới hạn khóa tiếng gốc vào âm thanh ứng dụng, mic vẫn tự động. Khi quá tải bỏ preview cũ và chép bù từ audio_chunks.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi có preview trước finish trên câu dài, không lặp chữ, một câu cuối cho từng lượt, thời gian tăng theo nguồn.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/LiveUtterance.swift Sources/TinyASR.swift Sources/MeetingModel.swift Scripts/MVPChecks.swift
git commit -m "feat: stream provisional speech before finalizing turns" -- Sources/LiveUtterance.swift Sources/TinyASR.swift Sources/MeetingModel.swift Scripts/MVPChecks.swift
~~~

### 10 · Điều phối dịch tạm và cuối

**Tệp** — `+Sources/TranslationQueue.swift`, `Sources/MeetingModel.swift`, `Sources/CloudTranslation.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — LiveUtterance, replyTarget và translate(_:from:to:using:)
- **Đầu ra** — TranslationKey: Equatable, accepts(_ result: TranslationKey, current: TranslationKey?) -> Bool

- [ ] Mô phỏng trả bản tạm sau câu cuối, đổi đích và xóa phiên.

~~~swift
let temp = TranslationKey(meeting: UUID(), segment: UUID(), revision: 1,
                          source: .english, target: .vietnamese, isFinal: false)
var final = temp
final.isFinal = true
try check(!accepts(temp, current: final), "Reject late preview")
try check(!accepts(final, current: nil), "Reject deleted session")
try check(accepts(final, current: final), "Accept final")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu khóa phân biệt bản tạm và cuối.
- [ ] Thay queued theo UUID bằng khóa dưới đây. Tăng revision khi đổi nội dung hoặc đích. Xóa khóa khi tắt Google, xóa phiên hoặc hủy. Khi bật lại dùng revision mới. Chỉ cập nhật đúng câu nếu kết quả còn hợp lệ.

~~~swift
struct TranslationKey: Equatable {
    let meeting: UUID
    let segment: UUID
    let revision: Int
    let source: MeetingLanguage
    let target: MeetingLanguage
    var isFinal: Bool
}
func accepts(_ result: TranslationKey, current: TranslationKey?) -> Bool {
    current == result
}
~~~

- [ ] Hẹn 400 ms sau thay đổi, tối đa một lần mỗi 1,2 giây theo nguồn. Giữ bản tạm mới nhất. Câu cuối ghi SQLite trước, ưu tiên trong hàng đợi, dùng lại kết quả cùng văn bản và cặp tiếng. Kiểm thử bằng đồng hồ giả ở mốc 399, 400, 1599 và 1600 ms.
- [ ] Với lỗi mạng, 429, 5xx thử thêm tối đa hai lần sau 1 và 2 giây, tôn trọng Retry-After. Lỗi cấu hình chờ sửa. Dừng ghi không đợi mạng. Khi mở lại, chỉ retry theo yêu cầu và giữ đích đã lưu. Tách phép thử 503 liên tục với 503 rồi thành công.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi phản hồi muộn bị bỏ, không lưu preview, thử lại đúng số lần và không gửi khi tắt.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/TranslationQueue.swift Sources/MeetingModel.swift Sources/CloudTranslation.swift Scripts/MVPChecks.swift
git commit -m "feat: coordinate provisional and final translations" -- Sources/TranslationQueue.swift Sources/MeetingModel.swift Sources/CloudTranslation.swift Scripts/MVPChecks.swift
~~~

### 11 · Soạn câu trả lời bằng bàn phím

**Tệp** — `+Sources/ReplyDraft.swift`, `+Sources/ReplyComposer.swift`, `Sources/MeetingModel.swift`, `Sources/MeetingTrans.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — CloudTranslator từ 03 và ngữ cảnh từ 02
- **Đầu ra** — ReplyDraft có text: String, revision: Int, result: String?, clear(), thuộc một MeetingModel cho mỗi phiên

- [ ] Kiểm tra sửa hoặc xóa nháp làm mất hiệu lực kết quả cũ.

~~~swift
var draft = ReplyDraft()
draft.text = "Tôi đồng ý"
let revision = draft.revision
draft.result = "I agree"
draft.text = "Tôi cần thêm thời gian"
try check(draft.revision != revision && draft.result == nil, "Invalidate result")
draft.clear()
try check(draft.text.isEmpty, "Empty after stop")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu trạng thái nháp.
- [ ] Thêm @Published var draft = ReplyDraft() và tác vụ riêng. Khi bấm Dịch, chốt đích theo ngữ cảnh hiện tại hoặc hỏi Nhật/Anh. Kiểm tra cloudEnabled, cấu hình, text đã trim. Chỉ nhận phản hồi nếu ID phiên, ID yêu cầu và revision còn đúng.

~~~swift
struct ReplyDraft {
    var text = "" {
        didSet {
            revision += 1
            result = nil
        }
    }
    private(set) var revision = 0
    var result: String?
    mutating func clear() { text = "" }
}
~~~

- [ ] Giữ thanh dưới theo docs/mockups/meeting-layout.html và ô soạn thu gọn trong docs/mockups/floating-window.html theo §3. Thiết kế ReplyComposer bằng NSTextView bọc NSViewRepresentable. Kiểm tra hasMarkedText() trước bắt phím. Enter dịch, Shift+Enter xuống dòng, Esc thu gọn và trả focus. Gắn nhãn đích vào kết quả, Sao chép qua NSPasteboard.general.
- [ ] Giữ draft khi đổi panel và pause. Khi lỗi giữ chữ để thử lại. Xóa hoặc kết thúc gọi clear và hủy tác vụ. Đếm request giả lúc gõ, khi Enter và sau tắt Google. Kiểm tra không phát sinh dòng segments hay log nội dung.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi gõ Telex đúng, 0 request khi gõ, 1 khi dịch, chuyển giao diện vẫn còn nháp và kết thúc xóa sạch.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/ReplyDraft.swift Sources/ReplyComposer.swift Sources/MeetingModel.swift Sources/MeetingTrans.swift Scripts/MVPChecks.swift
git commit -m "feat: compose private typed replies" -- Sources/ReplyDraft.swift Sources/ReplyComposer.swift Sources/MeetingModel.swift Sources/MeetingTrans.swift Scripts/MVPChecks.swift
~~~

### 12 · Cửa sổ chính và lịch sử

**Tệp** — `+Sources/TranscriptView.swift`, `Sources/MeetingTrans.swift`, `Sources/MeetingModel.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — MeetingModel.showing, activeMeeting, draft, previews, trạng thái ghi và playback từ 08
- **Đầu ra** — transcriptOrder(_ lhs: Segment, _ rhs: Segment) -> Bool, TranscriptView(model: MeetingModel)

- [ ] Tạo hai đoạn cùng mốc và xác nhận thứ tự ổn định.

~~~swift
let mic = Segment(source: .microphone, start: 1, end: 2, text: "Việt")
let app = Segment(source: .desktop, start: 1, end: 2, text: "English")
try check([mic, app].sorted(by: transcriptOrder).first?.id == app.id, "Stable order")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu quy tắc thứ tự.
- [ ] Theo §3 thiết kế và mockup gốc meeting-layout.html, bố cục A, dùng sidebar lịch sử, header nguồn, meter, thời lượng, trạng thái Google và điều khiển. Hiện đèn ghi sau khi kho, capture và recorder sẵn sàng. Hiện lỗi có hành động thử lại và nhắc tắt micro trong Teams khi nói nháp.

~~~swift
func transcriptOrder(_ lhs: Segment, _ rhs: Segment) -> Bool {
    if lhs.start != rhs.start { return lhs.start < rhs.start }
    if lhs.source != rhs.source { return lhs.source == .desktop }
    return lhs.id.uuidString < rhs.id.uuidString
}
~~~

- [ ] Render dòng theo ID ổn định, chữ gốc trên, dịch lớn dưới, nhãn nguồn, cặp tiếng, mốc, trạng thái tạm và nút sửa khi thiếu tin cậy. Dùng ScrollViewReader giữ vị trí lúc cuộn lên, hiện Trở về trực tiếp.
- [ ] Thử mở lịch sử trong khi ghi rồi quay lại. Panel luôn dùng activeMeeting. Kiểm tra điều khiển phát, xóa và mở kho cũ. Kiểm tra giao diện khi Google tắt, mất nguồn, thiếu quyền, câu dài và font Nhật.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi đọc đúng hai dòng, cuộn không giật, lịch sử không thay thế luồng trực tiếp.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/TranscriptView.swift Sources/MeetingTrans.swift Sources/MeetingModel.swift Scripts/MVPChecks.swift
git commit -m "feat: present stacked live translations and meeting history" -- Sources/TranscriptView.swift Sources/MeetingTrans.swift Sources/MeetingModel.swift Scripts/MVPChecks.swift
~~~

### 13 · Hai cửa sổ nổi dùng chung phiên

**Tệp** — `+Sources/FloatingPanel.swift`, `Sources/MeetingTrans.swift`, `Sources/TranscriptView.swift`, `Sources/ReplyComposer.swift`. **Kiểm thử** — `Scripts/MVPChecks.swift`.

- **Đầu vào** — MeetingModel.activeMeeting, ReplyDraft, TranscriptView và MonitorAppDelegate.prepareToQuit
- **Đầu ra** — FloatingStyle: String, CaseIterable với subtitle, conversation và preferredWidth: CGFloat, một NSPanel dùng lại

- [ ] Kiểm tra hai kiểu cửa sổ, sau đó thử focus thủ công với Teams.

~~~swift
try check(FloatingStyle.allCases.count == 2, "Two panel modes")
try check(FloatingStyle.subtitle.preferredWidth == 640, "Subtitle")
try check(FloatingStyle.conversation.preferredWidth == 394, "Conversation")
~~~

- [ ] Chạy `./Scripts/check-mvp.sh` và xác nhận lỗi dự kiến do thiếu FloatingStyle.
- [ ] Bám theo #float trong docs/mockups/floating-window.html và §3 của thiết kế. Dùng NSHostingView trong NSPanel có styleMask .nonactivatingPanel, .resizable, .titled, level .floating, collectionBehavior [.canJoinAllSpaces,.fullScreenAuxiliary], hidesOnDeactivate = false. Chỉ cho panel nhận phím khi mở soạn. Dùng một đối tượng điều phối giữ panel.

~~~swift
enum FloatingStyle: String, CaseIterable {
    case subtitle, conversation
    var preferredWidth: CGFloat { self == .subtitle ? 640 : 394 }
}
~~~

- [ ] Thanh hiển thị câu mới nhất ưu tiên Teams khi chồng lời, khung hiện ba lượt và cuộn. Cho chuyển kiểu, kéo, chỉnh cỡ chữ, độ trong suốt, ẩn gốc, đổi đích, soạn, pause, stop và mở chính. Lưu frame từng kiểu rồi kẹp trong visibleFrame khi rút màn hình.
- [ ] Thay hành vi thoát ở applicationShouldTerminateAfterLastWindowClosed trong lúc ghi. Đóng chính mở panel, đóng panel cuối khi đang ghi mở lại chính. Khi thoát cho hủy hoặc đợi dừng, reply đúng một lần. Thử chuyển 20 lần với cùng ID, đổi Spaces, màn hình ngoài và Teams toàn màn hình.
- [ ] Chạy `./Scripts/build.sh` rồi `./Scripts/check-mvp.sh`. Kiểm tra thêm các thao tác thủ công đã nêu. Đạt khi đổi kiểu giữ vị trí từng dạng, cùng phiên và câu nháp, chỉ ô soạn lấy focus, luôn còn cách dừng.
- [ ] Ghi kết quả kiểm tra. Nếu có Git, lưu riêng thay đổi của nhiệm vụ.

~~~bash
git add -- Sources/FloatingPanel.swift Sources/MeetingTrans.swift Sources/TranscriptView.swift Sources/ReplyComposer.swift Scripts/MVPChecks.swift
git commit -m "feat: switch between floating subtitles and conversation" -- Sources/FloatingPanel.swift Sources/MeetingTrans.swift Sources/TranscriptView.swift Sources/ReplyComposer.swift Scripts/MVPChecks.swift
~~~

### 14 · Nghiệm thu trên máy thật và bàn giao

**Tệp** — cập nhật `README.md`, tạo `Evidence/meeting-trans-acceptance.md`. Dùng [bố cục A](../../mockups/meeting-layout.html) và [hai kiểu nổi](../../mockups/floating-window.html) đối chiếu thao tác, dùng spec làm chuẩn chức năng.

**Đầu vào** — bản build M4 và kho tạm riêng. **Đầu ra** — báo cáo theo từng ca, kèm bản build, môi trường, số mẫu, kết quả đo, lỗi còn lại và trạng thái Đạt / Chưa đạt / Chưa chạy.

- [ ] Chạy lại toàn bộ lệnh kiểm tra dưới đây trên chính bản build bàn giao. Nếu bất kỳ lệnh nào trả mã khác 0, lưu log đã loại thông tin cá nhân và xử lý ở nhiệm vụ liên quan trước khi đo.

~~~bash
./Scripts/build.sh
./Scripts/check-mvp.sh
codesign --verify --strict "build/Meeting Trans.app"
~~~

- [ ] Trước khi chạy các ca thật, lập bảng có cột ID, máy/OS, nguồn, bộ mẫu, số lượt, số đạt, p50, p95, sai lệch lớn nhất, tình trạng, đường dẫn bằng chứng. Mỗi dòng sau là một ca riêng.

| ID | Thao tác | Điều kiện đạt |
|---|---|---|
| R1 | Đọc tối thiểu 20 câu rõ mỗi tiếng JA, EN, VI gồm tên, số và thuật ngữ. Chạy lại với tiếng ồn và nói chồng thành nhóm riêng | ≥19/20 mỗi tiếng trên mẫu rõ, tính không xác định là sai. Ghi lỗi ký tự JA, lỗi từ EN/VI và đối chiếu nghĩa dịch |
| R2 | JA → VI → EN → VI, VI trước, đổi khóa, hai nguồn trùng thời gian, chỉnh ngôn ngữ rồi thử lại | 100% đúng đích khi đầu vào đã biết. Bản cuối không bị ghi đè |
| R3 | Đồng hồ monotonic ghi thời điểm tiếng đầu, chữ đầu, dịch đầu, tiếng cuối, dịch cuối bằng ID ẩn danh. Dùng Google thật đã cấu hình trên văn bản mẫu | Báo p50/p95 cho chữ đầu và dịch đầu từ tiếng đầu, dịch cuối từ tiếng cuối. Mục tiêu p50 bản dịch đầu ≤2 giây với mạng ổn định. Báo riêng lượt thiếu kết quả |
| R4 | Teams Web Brave và Teams Desktop trong hai cuộc gọi thử với đầu xa được phép. Tắt mic Teams, nói nháp, bật lại trả lời, đổi tai nghe, mở lại Teams | Đầu xa chỉ nghe câu trả lời. Meeting Trans vẫn thu nháp khi mic Teams tắt. Khi đổi PID có cảnh báo và nối lại đúng nguồn |
| R5 | Phòng họp dùng mic, nói xen kẽ ba tiếng. Gõ Telex khi phụ đề chạy, Esc, đổi kiểu nổi và quay lại | Trả đúng đích, chỉ gõ không tạo yêu cầu. Bản nháp giữ qua chuyển kiểu và bị xóa lúc dừng |
| R6 | Ghi 60 phút, phát mốc tham chiếu ở đầu và cuối, tạm dừng, đổi nguồn, thử câu qua biên 30 giây | Sai lệch phát lại dưới 250 ms ở cả hai đầu. Xác minh từng nguồn và phát chung. Ghi dung lượng, CPU, RAM, số mẫu mất |
| R7 | Giả lập 429, 503, mất mạng, khóa sai, tắt Google giữa yêu cầu và mở lại | Giữ lời gốc, thử lại đúng đích, không gửi mới khi tắt, không để khóa hoặc lời thật trong log |
| R8 | Kho thử có JSON cũ, tệp hỏng và phiên dang dở. Ngắt app thử khi đang ghi, khi đang xóa và mô phỏng đầy đĩa | Nhập hai lần giữ số phiên, tệp đã chốt đọc được, phiên bị xóa không trở lại, khoảng không phục hồi có cảnh báo |
| R9 | Chuyển 20 lần giữa thanh, khung và chính. Thử đóng từng cửa sổ, đổi màn hình, Spaces, Teams toàn màn hình, thoát và hủy thoát | Một ID phiên liên tục, không mất quyền gõ trong Teams ngoài lúc soạn, dừng và lưu đúng một lần |

- [ ] Tính phân vị bằng hạng gần nhất trên các mẫu hợp lệ. Kiểm tra hàm bằng dãy cố định trước khi dùng cho báo cáo.

~~~swift
import Foundation
func percentile(_ samples: [Double], p: Double) -> Double? {
    guard !samples.isEmpty, p > 0, p <= 1 else { return nil }
    return samples.sorted()[Int(ceil(Double(samples.count) * p)) - 1]
}
precondition(percentile([0.5, 1, 1.5, 2, 3], p: 0.5) == 1.5)
precondition(percentile([], p: 0.95) == nil)
~~~

- [ ] Khi thiếu API key, thiết bị hoặc người tham gia thử, ghi **Chưa chạy** đúng ca. Phân biệt kết quả giả lập và số đo thật. Khi R1 hoặc R2 dưới ngưỡng, sửa bước 01/02/09 và chạy lại cả ba ngôn ngữ. Khi R3 chậm, tách thời gian nhận diện, chờ gửi và mạng trước khi đổi tham số. Khi R6 lệch, kiểm tra clock, resampling và độ trễ mã hóa ở 05/07/08.
- [ ] So sánh ảnh native với bố cục A, thanh phụ đề và khung hội thoại của hai mockup gốc. Cập nhật README với cách chọn nguồn, cấp quyền, bật dịch, tắt mic Teams khi nói nháp, gõ câu, chuyển kiểu nổi, nghe lại và xóa. Ghi đường dẫn kho mới, cách nhập JSON, những môi trường đã xác minh và giới hạn thực tế.
- [ ] Lưu báo cáo và README. Nếu dự án đã dùng Git, ghi điểm lưu cuối bằng các lệnh sau.

~~~bash
git add -- README.md Evidence/meeting-trans-acceptance.md
git commit -m "docs: record meeting translation acceptance results" -- README.md Evidence/meeting-trans-acceptance.md
~~~

## Đối chiếu với thiết kế đã duyệt

| Mục thiết kế | Nhiệm vụ | Bằng chứng |
|---|---|---|
| §1–2 phạm vi và một tiến trình | 01, 05, 06, 13 | Build và R4, R9 |
| §3 trải nghiệm và lịch sử | 06, 08, 11–13 | R4–R6, R9 |
| §4 chọn đích | 02, 03, 09, 11 | R1, R2, R5 |
| §5–6 luồng Hybrid | 01, 03, 05, 09, 10 | R1–R3, R7 |
| §7–8 dữ liệu, phục hồi và riêng tư | 04–08, 10, 11, 13 | R4–R9 |
| §9–10 đo và hiệu chỉnh | 14 | Báo cáo từng ca R1–R9 |

Kế hoạch kết thúc khi có bản build kiểm được, dữ liệu cũ mở lại an toàn và bảng kết quả từng ca. Chỉ đánh dấu sẵn sàng cho cuộc họp thật khi các ca tương ứng với môi trường sử dụng đã đạt.
