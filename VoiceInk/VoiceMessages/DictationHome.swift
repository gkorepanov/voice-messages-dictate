import AVFoundation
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
            if let progress, let mode = account.models.first(where: { $0.id == progress.model }),
               progress.sent > 0, remaining > 0.1 {
                Button(dictateText("Continue ", "Продолжить ") + mode.name + cost(remaining, mode)) {
                    engine.dictations.retry(row, mode: mode, resume: true)
                }.buttonStyle(.borderedProminent)
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions(duration) }
                VStack(alignment: .leading) { actions(duration) }
            }
        }
        .controlSize(.small)
        .disabled(engine.recordingState != .idle || row.availableHistoryAudioURL == nil || row.transcriptionStatus == TranscriptionStatus.pending.rawValue)
    }

    @ViewBuilder private func actions(_ duration: Double) -> some View {
        ForEach(account.models) { mode in
            Button(dictateText("Try with ", "Попробовать с ") + mode.name + cost(duration, mode)) {
                engine.dictations.retry(row, mode: mode)
            }
            .buttonStyle(DictationButton())
        }
        if account.models.isEmpty {
            Button(dictateText("Load models", "Загрузить модели")) { Task { await account.refreshModels() } }
        }
    }

    private func cost(_ seconds: Double, _ mode: VoiceMessagesModel) -> String {
        guard let factor = account.multiplier(for: mode) else { return "" }
        let minutes = seconds * factor / 60
        let value = (ceil(minutes * 10) / 10).formatted(.number.precision(.fractionLength(0...1)))
        return " · ≈\(value)" + dictateText(" min", " мин")
    }
}

struct DictationInputOptions: View {
    @ObservedObject var devices: AudioDeviceManager
    static var systemLabel: String { dictateText("System Default", "Системный микрофон") }

    var body: some View {
        let active = devices.getCurrentDevice()
        let current = devices.availableDevices.first { $0.id == active }?.name
        let system = devices.inputMode == .systemDefault
        Button {
            devices.selectInputMode(.systemDefault)
        } label: {
            let name = Self.systemLabel + (system ? current.map { " · " + $0 } ?? "" : "")
            if system { Label(name, systemImage: "checkmark") } else { Text(name) }
        }
        Divider()
        ForEach(devices.availableDevices, id: \.uid) { device in
            Button {
                devices.selectDeviceAndSwitchToCustomMode(id: device.id)
            } label: {
                if !system && device.id == active {
                    Label(device.name, systemImage: "checkmark")
                } else {
                    Text(device.name)
                }
            }
        }
    }
}

struct DictationHome: View {
    @EnvironmentObject private var shortcuts: RecordingShortcutManager
    @EnvironmentObject private var navigation: MainWindowNavigation
    @State private var shortcut = ShortcutStore.shortcut(for: .primaryRecording)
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
        DictationPage {
            header
            if microphone != .authorized || !accessibility {
                permissions.buttonStyle(DictationButton())
            }
            DictationCard { controls }
            if !account.apiKey.isEmpty {
                DictationCard {
                    Text(dictateText("Model", "Модель")).fontWeight(.semibold)
                    VoiceMessagesModelPicker()
                }
            }
            DictationCard { lastRecording }
            DictationCard { DictationChart(rows: recent) }
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { _ in
            shortcut = ShortcutStore.shortcut(for: .primaryRecording)
        }
        .task { await account.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            microphone = AVCaptureDevice.authorizationStatus(for: .audio)
            accessibility = ControlPermission.isGranted
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(instruction.title).font(.system(size: 19, weight: .semibold))
                Text(instruction.hint).font(.system(size: 13)).foregroundStyle(DictationPalette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            ShortcutRecorder(action: .primaryRecording, prominent: true) {
                shortcuts.primaryRecordingShortcut = .custom
                shortcuts.updateShortcutStatus()
            }
        }
        .padding(.horizontal, 4)
    }

    private var instruction: (title: String, hint: String) {
        guard shortcuts.primaryRecordingShortcut == .custom, let key = shortcut?.displayString else {
            return (dictateText("Set a dictation shortcut", "Назначьте хоткей диктовки"),
                    dictateText("Click the key to choose a shortcut.", "Нажмите на клавишу справа, чтобы выбрать сочетание."))
        }
        let ru = key.replacingOccurrences(of: "Right ", with: "правый ").replacingOccurrences(of: "Left ", with: "левый ")
        let hold = dictateText("Hold \(key) to speak", "Удерживайте \(ru) и говорите")
        switch shortcuts.primaryRecordingShortcutMode {
        case .toggle:
            return (dictateText("Press \(key) to dictate", "Нажмите \(ru) и говорите"),
                    dictateText("Press again to stop.", "Нажмите ещё раз для остановки."))
        case .pushToTalk:
            return (hold, dictateText("Release to stop.", "Отпустите для остановки."))
        case .hybrid:
            return (hold, dictateText("Or tap once to start and again to stop.", "Или нажмите один раз для начала и ещё раз для остановки"))
        case .doubleTap:
            return (dictateText("Double-tap \(key) to dictate", "Нажмите \(ru) дважды и говорите"),
                    dictateText("Tap once to stop.", "Нажмите один раз для остановки."))
        }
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
        HStack(spacing: 12) {
            let active = devices.getCurrentDevice()
            Menu {
                DictationInputOptions(devices: devices)
            } label: {
                selection(devices.inputMode == .systemDefault
                          ? DictationInputOptions.systemLabel
                          : devices.availableDevices.first { $0.id == active }?.name ?? dictateText("Microphone", "Микрофон"))
            }
            Spacer(minLength: 0)
            Button { VoiceMessagesAccount.openBot(VoiceMessages.topUpURL) } label: {
                HStack(spacing: 4) {
                    Text(dictateText("Top Up", "Пополнить"))
                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                }
            }.buttonStyle(DictationButton(filled: false)).fixedSize()
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(DictationButton())

        if let balance = account.balance {
            if let factor = account.multiplier(for: account.model), factor > 0 {
                let amount = VoiceMessagesAccount.Balance.minutes(balance.totalMinutes / factor)
                HStack(spacing: 12) {
                    Text(dictateText("About \(amount) of dictation left", "Осталось около \(amount) диктовки"))
                    if factor != 1 {
                        Text(account.model.name + dictateText(" · ×\(factor.formatted()) usage", " · расход ×\(factor.formatted())"))
                            .font(.system(size: 13)).foregroundStyle(DictationPalette.secondary)
                    }
                }
            } else {
                Text(balance.summary)
            }
        } else if account.apiKey.isEmpty || account.keyStatus == .invalid {
            Button(dictateText("Connect Telegram", "Подключить Telegram")) { navigation.navigate(to: .voiceMessages) }
                .buttonStyle(DictationButton())
        } else {
            VoiceMessagesKeyStatus()
        }
    }

    private func selection(_ name: String) -> some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                Text(name).fixedSize()
                Text(name.replacingOccurrences(of: "Микрофон ", with: "").replacingOccurrences(of: " Microphone", with: ""))
                    .lineLimit(1).truncationMode(.tail)
            }.help(name)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
        }
    }

    @ViewBuilder private var lastRecording: some View {
        HStack(spacing: 12) {
            Text(dictateText("Last dictation", "Последняя диктовка")).fontWeight(.semibold)
            if let row = latest.first {
                Text(row.timestamp, style: .time).font(.system(size: 13)).foregroundStyle(DictationPalette.secondary)
            }
            Spacer()
            Button { navigation.navigate(to: .history) } label: {
                HStack(spacing: 5) {
                    Text(dictateText("History", "История"))
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                }
            }.buttonStyle(DictationButton(filled: false))
        }
        if let row = latest.first {
            let success = row.transcriptionStatus == TranscriptionStatus.completed.rawValue
            let placeholder = row.transcriptionStatus == TranscriptionStatus.failed.rawValue
                ? dictateText("Open the recording to try again.", "Откройте запись для повтора.") : row.historyRowLines.original
            Text(row.text.isEmpty ? placeholder : row.text.trimmingCharacters(in: .newlines))
                .lineLimit(4).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                if success {
                    Button(dictateText("Copy", "Скопировать")) {
                        if ClipboardManager.copyToClipboard(row.text) {
                            NotificationManager.shared.showNotification(title: String(localized: "Copied to clipboard"), type: .copied)
                        }
                    }.buttonStyle(DictationButton())
                }
                Spacer()
                Button(dictateText("Open recording", "Открыть запись")) { HistoryNavigator.open(row.id) }
                    .buttonStyle(DictationButton(filled: false))
            }
        } else {
            Text(dictateText("Your first dictation will appear here.", "Здесь появится ваша первая диктовка."))
                .foregroundStyle(DictationPalette.secondary)
        }
    }
}

private struct DictationChart: View {
    let rows: [Transcription]

    private func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes == 0 { return "\(Int(seconds))" + dictateText(" sec", " с") }
        let hours = minutes / 60
        let prefix = hours > 0 ? "\(hours)" + dictateText(" hr ", " ч ") : ""
        return prefix + "\(minutes % 60)" + dictateText(" min", " мин")
    }

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let days = (-13...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let grouped = Dictionary(grouping: rows.filter { $0.transcriptionStatus != TranscriptionStatus.silence.rawValue }) { calendar.startOfDay(for: $0.timestamp) }
        let totals = days.map { (grouped[$0] ?? []).reduce(0) { $0 + $1.duration } }
        let total = duration(totals.reduce(0, +))
        let peak = max(1, totals.max() ?? 0)
        HStack {
            Text(dictateText("You dictated \(total)", "Вы надиктовали \(total)")).font(.system(size: 19, weight: .semibold))
            Spacer()
            Text(dictateText("Last 14 days", "За 14 дней")).foregroundStyle(DictationPalette.blue).fontWeight(.medium)
        }
        HStack(alignment: .bottom, spacing: 8) {
            ForEach(days.indices, id: \.self) { i in
                let label = days[i].formatted(.dateTime.day().month(.wide)) + " · " + duration(totals[i])
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(LinearGradient(colors: [Color(red: 0.45, green: 0.79, blue: 1), Color(red: 0.12, green: 0.61, blue: 0.91)],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(height: max(4, 56 * totals[i] / peak))
                        .opacity(totals[i] > 0 ? 1 : 0)
                }
                .contentShape(Rectangle()).help(label)
                .accessibilityElement(children: .ignore).accessibilityLabel(label)
            }
        }.frame(height: 56)
        HStack {
            Text(days[0], format: .dateTime.day().month(.wide))
            Spacer()
            Text(dictateText("Today", "Сегодня"))
        }.font(.system(size: 12)).foregroundStyle(DictationPalette.secondary)
    }
}
