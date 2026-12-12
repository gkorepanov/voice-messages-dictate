import AVFoundation
import AppKit
import SwiftUI

/// Finish setup only after a live dictation actually reaches the practice field.
struct VoiceMessagesOnboardingView: View {
    @Binding var hasCompletedOnboardingV2: Bool
    @ObservedObject private var account = VoiceMessagesAccount.shared
    @EnvironmentObject private var recordingShortcutManager: RecordingShortcutManager
    @AppStorage("VoiceMessagesOnboardingStep") private var step = 0
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var controlStatus = ControlPermission.status
    @State private var tryText = ""
    @State private var expectedText: String?
    @State private var verified = false
    @FocusState private var practicing: Bool
    private var permissionsGranted: Bool { micStatus == .authorized && controlStatus == .granted }

    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 24)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 88, height: 88)
            VStack(spacing: 6) {
                Text(verbatim: VoiceMessages.appName).font(.largeTitle.weight(.bold))
                Text("Speak, and the text appears in any app.")
                    .font(.title3)
                    .foregroundStyle(AppTheme.Text.secondary)
            }

            VStack(alignment: .leading, spacing: 14) {
                Text(String(format: String(localized: "Step %lld of %lld"), Int64(step + 1), Int64(3)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.Accent.primary)
                switch step {
                case 0: keyStep
                case 1: permissionsStep
                default: shortcutStep
                }
            }
            .padding(22)
            .frame(maxWidth: 560, alignment: .leading)
            .appGroupedCard()

            Spacer(minLength: 24)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if !account.apiKey.isEmpty { await account.refresh() }
            if account.keyStatus != .valid { step = 0 }
            else if step == 2 && !permissionsGranted { step = 1 }
        }
        .onReceive(poll) { _ in
            micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            controlStatus = ControlPermission.status
        }
        .onChange(of: account.apiKey) { _, _ in
            expectedText = nil
            verified = false
            tryText = ""
        }
    }

    // MARK: - Steps

    private var keyStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect your Voice Messages account").font(.title2.weight(.semibold))
            Text(dictateText("Confirm in Telegram to use the minutes on your bot balance.", "Подтвердите вход в Telegram. Для диктовки используются минуты из бота."))
                .foregroundStyle(AppTheme.Text.secondary)
            TelegramConnectView()
            if account.keyStatus == .unreachable {
                Button(dictateText("Try again", "Проверить ещё раз")) { Task { await account.refresh() } }
            }
            footer(canContinue: account.keyStatus == .valid) { step = 1 }
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Allow two permissions").font(.title2.weight(.semibold))
            permissionRow(
                title: String(localized: "Microphone"),
                detail: String(localized: "To hear your voice."),
                isGranted: micStatus == .authorized
            ) {
                if micStatus == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .audio) { _ in }
                } else {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
            }
            permissionRow(
                title: ControlPermission.settingsName,
                detail: String(localized: "To listen for your shortcut and paste the text."),
                isGranted: controlStatus == .granted,
                action: ControlPermission.requestAccess
            )
            footer(canContinue: permissionsGranted) { step = 2 }
        }
    }

    private var shortcutStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Try it").font(.title2.weight(.semibold))
            Text("Press the shortcut once to start and again to stop, or hold it while you speak. The text is pasted where your cursor is.")
                .foregroundStyle(AppTheme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("Shortcut")
                Spacer()
                SettingsMenuPicker(
                    selection: $recordingShortcutManager.primaryRecordingShortcutMode,
                    options: RecordingShortcutManager.Mode.allCases
                ) { $0.displayName }
                ShortcutRecorder(action: .primaryRecording) {
                    recordingShortcutManager.primaryRecordingShortcut = .custom
                    recordingShortcutManager.updateShortcutStatus()
                }
            }
            TextEditor(text: $tryText)
                .focused($practicing)
                .font(.body)
                .frame(height: 90)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(AppTheme.Surface.textBackground, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.Border.control))
                .onAppear { practicing = true }
                .onReceive(NotificationCenter.default.publisher(for: .transcriptionCompleted)) { note in
                    guard note.userInfo?["dictation"] as? Bool == true,
                          let row = note.object as? Transcription, practicing else { return }
                    expectedText = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .onChange(of: tryText) { _, value in
                    guard let expectedText, !expectedText.isEmpty, value.contains(expectedText) else { return }
                    verified = true
                }
            if verified {
                Label(dictateText("Dictation works", "Диктовка работает"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.Status.positive)
            } else if let balance = account.balance, balance.totalMinutes <= 0 {
                Button(dictateText("Top up in Telegram ↗", "Пополнить в Telegram ↗")) {
                    VoiceMessagesAccount.openBot(VoiceMessages.topUpURL)
                }
            } else {
                Text(dictateText("Dictate a short phrase into this field to finish setup.",
                                 "Продиктуйте короткую фразу в это поле, чтобы завершить настройку."))
                    .foregroundStyle(AppTheme.Text.secondary)
            }
            HStack {
                Button("Back") { step = 1 }.glassSecondaryButton(.large)
                Spacer()
                Button("Start Dictating") {
                    step = 0
                    hasCompletedOnboardingV2 = true
                }
                .buttonStyle(VoiceMessagesButtonStyle())
                .disabled(!verified || !permissionsGranted || account.keyStatus != .valid)
            }
        }
    }

    // MARK: - Pieces

    private func permissionRow(title: String, detail: String, isGranted: Bool, action: @escaping () -> Void)
        -> some View
    {
        HStack(spacing: 12) {
            Image(systemName: isGranted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2)
                .foregroundStyle(isGranted ? AppTheme.Status.positive : AppTheme.Text.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(AppTheme.Text.secondary)
            }
            Spacer()
            if !isGranted {
                Button("Allow", action: action)
            }
        }
    }

    private func footer(canContinue: Bool, next: @escaping () -> Void) -> some View {
        HStack {
            if step > 0 {
                Button("Back") { step -= 1 }.glassSecondaryButton(.large)
            }
            Spacer()
            Button("Continue", action: next)
                .buttonStyle(VoiceMessagesButtonStyle())
                .disabled(!canContinue)
        }
        .padding(.top, 4)
    }
}
