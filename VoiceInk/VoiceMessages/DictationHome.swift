import AVFoundation
import Charts
import SwiftData
import SwiftUI

struct DictationRetryButtons: View {
    @EnvironmentObject private var engine: VoiceInkEngine
    @ObservedObject private var account = VoiceMessagesAccount.shared
    let row: Transcription

    var body: some View {
        let progress = row.progress
        let sent = Double(progress?.sent ?? 0) / 16000
        let remaining = max(0, row.duration - Double(progress?.end ?? 0) / 16000)
        let duration = sent > 0 ? sent + remaining : row.duration
        VStack(alignment: .leading, spacing: 7) {
            if let progress, let mode = VoiceMessagesModel(rawValue: progress.model),
               progress.sent > 0, remaining > 0.1 {
                Button(dictateText("Continue ", "Продолжить ") + mode.rawValue.capitalized + cost(remaining, mode)) {
                    engine.dictations.retry(row, mode: mode, resume: true)
                }.buttonStyle(.borderedProminent)
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions(duration) }
                VStack(alignment: .leading) { actions(duration) }
            }
        }
        .controlSize(.small)
        .disabled(row.availableHistoryAudioURL == nil || row.transcriptionStatus == TranscriptionStatus.pending.rawValue)
    }

    @ViewBuilder private func actions(_ duration: Double) -> some View {
        Button(dictateText("Retry Fast", "Повторить Fast") + cost(duration, .fast)) {
            engine.dictations.retry(row, mode: .fast)
        }
        Button(dictateText("Improve with Smart", "Улучшить через Smart") + cost(duration, .smart)) {
            engine.dictations.retry(row, mode: .smart)
        }
    }

    private func cost(_ seconds: Double, _ mode: VoiceMessagesModel) -> String {
        let minutes = seconds * (mode == .smart ? account.balance?.smartMultiplier ?? 6 : 1) / 60
        let value = (ceil(minutes * 10) / 10).formatted(.number.precision(.fractionLength(0...1)))
        return " · ≈\(value)" + dictateText(" min", " мин")
    }
}

struct DictationHome: View {
    @EnvironmentObject private var shortcuts: RecordingShortcutManager
    @EnvironmentObject private var navigation: MainWindowNavigation
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var account = VoiceMessagesAccount.shared
    @ObservedObject private var devices = AudioDeviceManager.shared
    @Query private var recent: [Transcription]
    @Query private var latest: [Transcription]
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var accessibility = ControlPermission.isGranted

    init() {
        var query = FetchDescriptor<Transcription>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        query.fetchLimit = 1
        _latest = Query(query)
        let start = Calendar.current.date(byAdding: .day, value: -13, to: Calendar.current.startOfDay(for: .now))!
        _recent = Query(filter: #Predicate<Transcription> { $0.timestamp >= start })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 54, height: 54)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dictateText("Dictation shortcut", "Хоткей диктовки")).font(.title2.weight(.semibold))
                        Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    ShortcutRecorder(action: .primaryRecording) {
                        shortcuts.primaryRecordingShortcut = .custom
                        shortcuts.updateShortcutStatus()
                    }
                }
                if microphone != .authorized || !accessibility { permissions }
                card { controls }
                card { lastRecording }
                card { DictationChart(rows: recent) }
            }.frame(maxWidth: 820).padding(22).frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [Color.cyan.opacity(0.08), Color.blue.opacity(0.025), Color.blue.opacity(0.07)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .task { await account.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            microphone = AVCaptureDevice.authorizationStatus(for: .audio)
            accessibility = ControlPermission.isGranted
        }
    }

    private var hint: String {
        switch shortcuts.primaryRecordingShortcutMode {
        case .toggle: dictateText("Press to start, press again to finish.", "Нажмите для начала и ещё раз для остановки.")
        case .pushToTalk: dictateText("Hold while you speak.", "Удерживайте, пока говорите.")
        case .hybrid: dictateText("Hold to speak, or tap to start and stop.", "Удерживайте, пока говорите, или нажимайте для старта и остановки.")
        case .doubleTap: dictateText("Double-tap to dictate.", "Нажмите дважды для диктовки.")
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(17)
            .background(.white.opacity(scheme == .dark ? 0.07 : 0.88), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(scheme == .dark ? 0.08 : 0.9)))
            .shadow(color: .blue.opacity(0.04), radius: 6, y: 3)
    }

    private var permissions: some View {
        HStack {
            if microphone != .authorized {
                Button(dictateText("Allow microphone access", "Разрешить доступ к микрофону")) {
                    if microphone == .notDetermined {
                        Task { _ = await AVCaptureDevice.requestAccess(for: .audio); microphone = AVCaptureDevice.authorizationStatus(for: .audio) }
                    } else {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }
            }
            if !accessibility {
                Button(dictateText("Allow shortcuts and paste", "Разрешить хоткей и вставку"), action: ControlPermission.requestAccess)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 10) {
            Picker("Model", selection: $account.model) {
                ForEach(VoiceMessagesModel.allCases) { mode in Text(mode.rawValue.capitalized).tag(mode) }
            }.labelsHidden().fixedSize()
            let active = devices.getCurrentDevice()
            Menu {
                Button(dictateText("System default", "Системный")) { devices.selectInputMode(.systemDefault) }
                Divider()
                ForEach(devices.availableDevices, id: \.uid) { device in
                    Button(device.name) { devices.selectDeviceAndSwitchToCustomMode(id: device.id) }
                }
            } label: {
                Label(devices.availableDevices.first { $0.id == active }?.name ?? dictateText("Microphone", "Микрофон"), systemImage: "mic")
                    .lineLimit(1)
            }.frame(maxWidth: 280)
            Spacer()
            Button("Top Up") { VoiceMessagesAccount.openBot(VoiceMessages.topUpURL) }.buttonStyle(.link)
        }
        if let balance = account.balance {
            let factor = account.model == .smart ? (balance.smartMultiplier ?? 6) : 1
            HStack {
                Text(dictateText("Dictation left · ", "Осталось для диктовки · ") + VoiceMessagesAccount.Balance.minutes(balance.totalMinutes / factor))
                if factor != 1 { Text("Smart ×\(factor.formatted())").foregroundStyle(.secondary) }
                Spacer()
                Button { Task { await account.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Refresh")
            }
        } else {
            Button(dictateText("Connect Telegram", "Подключить Telegram")) { navigation.navigate(to: .voiceMessages) }
                .buttonStyle(VoiceMessagesButtonStyle(large: false))
        }
    }

    @ViewBuilder private var lastRecording: some View {
        HStack {
            Text(dictateText("Last dictation", "Последняя диктовка")).font(.headline)
            if let row = latest.first { Text(row.timestamp, style: .time).foregroundStyle(.secondary) }
            Spacer()
            Button("History") { navigation.navigate(to: .history) }.buttonStyle(.link)
        }
        if let row = latest.first {
            let success = row.transcriptionStatus == TranscriptionStatus.completed.rawValue
            let placeholder = row.transcriptionStatus == TranscriptionStatus.failed.rawValue
                ? dictateText("Open the recording to try again.", "Откройте запись для повтора.") : row.historyRowLines.original
            Text(row.text.isEmpty ? placeholder : row.text)
                .lineLimit(4).lineSpacing(3).textSelection(.enabled)
            HStack {
                if success {
                    Button("Copy") {
                        if ClipboardManager.copyToClipboard(row.text) {
                            NotificationManager.shared.showNotification(title: String(localized: "Copied to clipboard"), type: .copied)
                        }
                    }
                }
                Spacer()
                Button(dictateText("Open recording", "Открыть запись")) { HistoryNavigator.open(row.id) }.buttonStyle(.link)
            }
        } else {
            Text(dictateText("Your first dictation will appear here.", "Здесь появится ваша первая диктовка.")).foregroundStyle(.secondary)
        }
    }
}

private struct DictationChart: View {
    let rows: [Transcription]

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let days = (-13...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let grouped = Dictionary(grouping: rows.filter { $0.transcriptionStatus != TranscriptionStatus.silence.rawValue }) { calendar.startOfDay(for: $0.timestamp) }
        let minutes = days.map { (grouped[$0] ?? []).reduce(0) { $0 + $1.duration } / 60 }
        let total = minutes.reduce(0, +).formatted(.number.precision(.fractionLength(0...1)))
        HStack {
            Text(dictateText("You dictated \(total) min", "Вы надиктовали \(total) мин")).font(.title2.weight(.semibold))
            Spacer()
            Text(dictateText("Last 14 days", "За 14 дней")).foregroundStyle(.secondary)
        }
        Chart(days.indices, id: \.self) { i in
            BarMark(x: .value("Day", days[i], unit: .day), y: .value("Minutes", minutes[i]))
                .cornerRadius(5)
                .foregroundStyle(LinearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom))
                .accessibilityLabel(days[i].formatted(date: .abbreviated, time: .omitted))
                .accessibilityValue(String(format: "%.1f", minutes[i]) + dictateText(" min", " мин"))
        }
        .chartXAxis(.hidden)
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
        .frame(height: 76)
        HStack {
            Text(days[0], format: .dateTime.day().month())
            Spacer()
            Text("Today")
        }.font(.caption).foregroundStyle(.secondary)
    }
}
