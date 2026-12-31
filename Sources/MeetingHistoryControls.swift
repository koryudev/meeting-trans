import SwiftUI

/// Mount once for the selected meeting. The capture owner also blocks playback
/// synchronously before it starts opening audio inputs.
struct MeetingHistoryPlaybackControls: View {
    @ObservedObject var playback: MeetingPlayback
    let meeting: Meeting
    let isCaptureLocked: Bool
    let isSelectedMeetingActive: Bool
    @State private var scrubMS: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let catalog = playback.catalog, catalog.meetingID == meeting.id, catalog.hasAudio {
                HStack {
                    Button {
                        if playback.isPlaying { playback.stop() }
                        else { playback.playMeeting(meeting.id) }
                    } label: {
                        Label(playback.isPlaying ? ui("Stop playback", "Dừng phát") : ui("Play meeting", "Phát cả cuộc họp"),
                              systemImage: playback.isPlaying ? "stop.fill" : "play.fill")
                    }
                    Slider(value: Binding(
                        get: { scrubMS ?? Double(playback.positionMS) },
                        set: { value in
                            if scrubMS != nil { scrubMS = value }
                            else { seek(value) }
                        }
                    ), in: 0...Double(catalog.durationMS)) { Text(ui("Playback position", "Vị trí phát lại")) } onEditingChanged: { editing in
                        if editing { scrubMS = Double(playback.positionMS) }
                        else if let scrubMS {
                            self.scrubMS = nil
                            seek(scrubMS)
                        }
                    }
                    Text("\(historyPlaybackTimestamp(scrubMS.flatMap { Int64(exactly: $0.rounded()) } ?? playback.positionMS))"
                         + " / \(historyPlaybackTimestamp(catalog.durationMS))")
                        .font(.caption.monospacedDigit())
                }
                .disabled(isCaptureLocked)
            }
            if isCaptureLocked {
                status(ui("Playback is available after recording stops.", "Có thể nghe lại sau khi kết thúc ghi âm."))
            } else if let notice = playback.notice {
                status(notice)
            } else if let catalog = playback.catalog, catalog.meetingID == meeting.id, !catalog.hasAudio {
                status(catalog.hasArchiveMetadata
                       ? ui("Audio is missing or unreadable. You can still read the transcript.", "Tệp âm thanh bị thiếu hoặc không đọc được. Bạn vẫn có thể xem lời thoại.")
                       : ui("This meeting only has a transcript.", "Cuộc họp này chỉ có lời thoại đã lưu."))
            }
            if let catalog = playback.catalog, catalog.meetingID == meeting.id,
               catalog.hasArchiveMetadata, !catalog.gaps.isEmpty {
                DisclosureGroup(ui("Audio gaps (\(catalog.gaps.count))", "Khoảng thiếu âm thanh (\(catalog.gaps.count))")) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(catalog.gaps, id: \.self) { gap in
                                Text("\(gap.source.label) · \(historyPlaybackTimestamp(gap.interval.lowerBound))"
                                     + "–\(historyPlaybackTimestamp(gap.interval.upperBound))")
                                    .font(.caption.monospacedDigit())
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 100)
                }
                .font(.caption)
            }
        }
        .task(id: isSelectedMeetingActive ? nil : meeting.id) {
            scrubMS = nil
            if isSelectedMeetingActive { playback.clear() }
            else { await playback.prepare(meeting) }
        }
        .onDisappear { playback.invalidate(meetingID: meeting.id) }
    }

    private func seek(_ value: Double) {
        guard let ms = Int64(exactly: value.rounded()) else { return }
        playback.seek(to: ms, meetingID: meeting.id)
    }

    private func status(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

struct MeetingSentencePlaybackButton: View {
    @ObservedObject var playback: MeetingPlayback
    let meetingID: UUID
    let segment: Segment
    let isCaptureLocked: Bool

    var body: some View {
        let available = playback.canPlaySentence(segment, meetingID: meetingID)
        let active = playback.catalog?.meetingID == meetingID && playback.activeSegmentID == segment.id
        Button {
            playback.toggleSentence(segment, meetingID: meetingID)
        } label: {
            Label(active ? ui("Stop playing line", "Dừng phát câu") : ui("Play line from \(segment.source.label)", "Phát câu từ \(segment.source.label)"),
                  systemImage: active ? "stop.circle.fill" : "play.circle")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .disabled(isCaptureLocked || !available)
        .help(isCaptureLocked ? ui("Recording", "Đang ghi âm")
              : active ? ui("Stop playing line", "Dừng phát câu")
              : available ? ui("Play line from \(segment.source.label)", "Phát câu từ \(segment.source.label)") : ui("This line has no playable audio", "Câu này không có âm thanh đọc được"))
        if !isCaptureLocked, !available,
           let catalog = playback.catalog, catalog.meetingID == meetingID, catalog.hasAudio {
            Text(ui("Missing audio", "Thiếu âm thanh")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct MeetingHistoryDeleteButton: View {
    let meeting: Meeting
    let disabled: Bool
    let delete: (UUID) -> Void
    @State private var pending: Meeting?
    @State private var confirming = false

    var body: some View {
        Button {
            pending = meeting
            confirming = true
        } label: {
            Label(ui("Delete meeting", "Xóa cuộc họp"), systemImage: "trash")
        }
        .disabled(disabled)
        .confirmationDialog(ui("Delete “\(historyMeetingName(pending ?? meeting))”?", "Xóa “\(historyMeetingName(pending ?? meeting))”?"),
                            isPresented: $confirming, titleVisibility: .visible, presenting: pending) { confirmed in
            Button(ui("Delete meeting", "Xóa cuộc họp"), role: .destructive) { delete(confirmed.id) }
            Button(ui("Cancel", "Hủy"), role: .cancel) {}
        } message: { _ in
            Text(ui("This will delete the recording, transcript and translations.", "Âm thanh, lời thoại và bản dịch của cuộc họp này sẽ bị xóa."))
        }
    }
}

func historyMeetingName(_ meeting: Meeting) -> String {
    let date = meeting.startedAt.formatted(date: .abbreviated, time: .standard)
    guard let title = meeting.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
        return date
    }
    return "\(title) · \(date)"
}

func historyPlaybackTimestamp(_ milliseconds: Int64) -> String {
    let seconds = max(0, milliseconds) / 1_000
    let centiseconds = max(0, milliseconds) / 10 % 100
    return String(format: "%02lld:%02lld.%02lld", seconds / 60, seconds % 60, centiseconds)
}
