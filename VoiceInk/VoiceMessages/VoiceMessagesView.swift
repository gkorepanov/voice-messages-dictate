import AppKit
import SwiftUI

/// The Voice Messages sidebar page: key, model and balance.
struct VoiceMessagesView: View {
    @ObservedObject private var account = VoiceMessagesAccount.shared

    @State private var refreshing = false
    @State private var updated: Date?

    var body: some View {
        DictationPage {
            Text("Voice Messages").font(.system(size: 21, weight: .semibold))
            DictationCard {
                Text("Telegram").font(.headline)
                TelegramConnectView()
            }
            DictationCard {
                Text("Balance").font(.headline)
                VoiceMessagesBalanceRows()
                HStack(spacing: 10) {
                    Button { VoiceMessagesAccount.openBot(VoiceMessages.topUpURL) } label: {
                        HStack(spacing: 5) {
                            Text("Top Up in Telegram")
                            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                        }
                    }
                    if !account.apiKey.isEmpty {
                        Button {
                            Task {
                                refreshing = true
                                await account.refresh()
                                updated = account.keyStatus == .valid ? .now : nil
                                refreshing = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if refreshing { ProgressView().controlSize(.small) }
                                else { Image(systemName: "arrow.clockwise") }
                                Text("Refresh")
                            }
                        }.disabled(refreshing)
                        if let updated, !refreshing, account.keyStatus == .valid {
                            Text(updated, format: .dateTime.hour().minute().second())
                                .font(.callout).foregroundStyle(DictationPalette.secondary)
                        }
                    }
                }.buttonStyle(DictationButton())
            }
            DictationCard {
                Text("Model").font(.headline)
                VoiceMessagesModelPicker()
            }
        }
        .task { await account.refresh() }
    }
}

/// Key input with paste, save and live status.
struct VoiceMessagesKeyField: View {
    @ObservedObject private var account = VoiceMessagesAccount.shared
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 8) {
            SecureField("vm_…", text: $draft)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(DictationPalette.canvas, in: RoundedRectangle(cornerRadius: 9))
                .font(.body.monospaced())
                .onSubmit(save)
            Button("Paste") {
                draft = NSPasteboard.general.string(forType: .string) ?? ""
                save()
            }
            Button("Save", action: save)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines) == account.apiKey)
        }
        .buttonStyle(DictationButton())
        .padding(.vertical, 4)
        .onAppear { draft = account.apiKey }
        .onChange(of: account.apiKey) { _, key in draft = key }
    }

    private func save() {
        Task { await VoiceMessagesAccount.shared.setKey(draft) }
    }
}

struct VoiceMessagesKeyStatus: View {
    @ObservedObject private var account = VoiceMessagesAccount.shared

    var body: some View {
        HStack(spacing: 6) {
            switch account.keyStatus {
            case .checking:
                ProgressView().controlSize(.small)
                Text("Checking key…")
            case .valid:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(AppTheme.Status.positive)
                Text("Connected")
            case .invalid:
                Image(systemName: "xmark.circle.fill").foregroundStyle(AppTheme.Status.error)
                Text("This key doesn't work. Get a fresh one in the bot.")
            case .unreachable:
                Image(systemName: "wifi.exclamationmark").foregroundStyle(AppTheme.Status.warningStrong)
                Text("Can't reach Voice Messages right now. The key is saved.")
            case .missing:
                Image(systemName: "key.fill").foregroundStyle(AppTheme.Text.secondary)
                Text("Paste the key from @my_voice_messages_bot.")
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(DictationPalette.secondary)
    }
}

struct VoiceMessagesModelPicker: View {
    @ObservedObject private var account = VoiceMessagesAccount.shared

    var body: some View {
        ForEach(VoiceMessagesModel.allCases) { model in
            Button {
                account.model = model
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: account.model == model ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(account.model == model ? AppTheme.Accent.primary : AppTheme.Text.secondary)
                        .font(.body)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.rawValue.capitalized).font(.system(size: 14, weight: .semibold))
                        Text(model.summary)
                            .font(.system(size: 13))
                            .foregroundStyle(DictationPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
    }
}

struct VoiceMessagesBalanceRows: View {
    @ObservedObject private var account = VoiceMessagesAccount.shared

    var body: some View {
        if let balance = account.balance {
            if let plan = balance.planName, let left = balance.dailyLeftMinutes, let limit = balance.dailyLimitMinutes {
                LabeledContent(plan) {
                    Text(
                        String(
                            format: String(localized: "%@ of %@ left today"),
                            VoiceMessagesAccount.Balance.minutes(left), VoiceMessagesAccount.Balance.minutes(limit))
                    )
                }
            }
            LabeledContent("Minute pack") {
                Text(VoiceMessagesAccount.Balance.minutes(balance.packMinutes))
            }
        } else {
            LabeledContent("Minutes") {
                Text(account.keyStatus == .checking ? "…" : "—").foregroundStyle(AppTheme.Text.secondary)
            }
        }
    }
}

/// GPL notice: where the app comes from and where its source lives.
struct VoiceMessagesCredits: View {
    var body: some View {
        HStack(spacing: 4) {
            Text(
                String(
                    format: String(localized: "Based on VoiceInk %@ by Prakash Joshi Pax · GPL v3"),
                    VoiceMessages.upstreamVersion))
            Link("Source code", destination: VoiceMessages.sourceURL)
        }
        .font(.footnote)
        .foregroundStyle(AppTheme.Text.secondary)
        .padding(.horizontal, 4)
    }
}

/// Top of the dashboard: who you are connected as and how many minutes are left.
struct VoiceMessagesDashboardCard: View {
    @ObservedObject private var account = VoiceMessagesAccount.shared
    @EnvironmentObject private var navigation: MainWindowNavigation

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Voice Messages").font(.headline)
                    Text(account.model.title)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(AppTheme.Accent.fill, in: Capsule())
                }
                Group {
                    if let balance = account.balance {
                        Text(balance.summary)
                    } else {
                        VoiceMessagesKeyStatus()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(AppTheme.Text.secondary)
            }
            Spacer(minLength: 8)
            if account.apiKey.isEmpty || account.keyStatus == .invalid {
                Button("Add Key") { navigation.navigate(to: .voiceMessages) }
                    .buttonStyle(VoiceMessagesButtonStyle(large: false))
            } else {
                Button("Top Up") { VoiceMessagesAccount.openBot(VoiceMessages.topUpURL) }
                    .buttonStyle(VoiceMessagesButtonStyle(large: false))
            }
        }
        .padding(16)
        .appGroupedCard()
        .task { await account.refresh() }
    }
}

/// Brand mark at the top of the sidebar, in place of VoiceInk's search field.
struct VoiceMessagesSidebarHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text("Voice Messages").font(.headline)
                Text("Dictate").font(.subheadline).foregroundStyle(AppTheme.Text.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The blue Voice Messages button. Drawn by hand: on macOS 26 the system prominent styles fade
/// to white on white whenever the window is inactive, e.g. while Telegram is in front.
struct VoiceMessagesButtonStyle: ButtonStyle {
    var large = true

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font((large ? Font.body : .callout).weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 18 : 12)
            .frame(height: large ? 34 : 26)
            .background(Capsule().fill(AppTheme.Dashboard.blue))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.4)
            .brightness(configuration.isPressed ? -0.08 : 0)
    }
}
