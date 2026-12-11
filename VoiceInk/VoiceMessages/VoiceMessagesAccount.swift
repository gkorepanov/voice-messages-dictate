import AppKit
import Carbon.HIToolbox
import Foundation
import OSLog

/// The user's Voice Messages key, the chosen model and the minutes balance.
@MainActor
final class VoiceMessagesAccount: ObservableObject {
    static let shared = VoiceMessagesAccount()

    enum KeyStatus: Equatable {
        case missing, checking, valid, invalid, unreachable
    }

    struct Balance: Decodable, Equatable {
        let plan: String?
        let dailyLimitMinutes: Double?
        let dailyLeftMinutes: Double?
        let packMinutes: Double
        let smartMultiplier: Double?
    }

    /// The starter "Dictation" mode: the only mode this app shows, it carries the chosen model.
    static let dictationModeID = StarterModeCatalog.templates.first { $0.kind == .clean }!.id

    @Published private(set) var apiKey: String
    @Published private(set) var keyStatus: KeyStatus
    @Published private(set) var balance: Balance? = nil
    @Published var model: VoiceMessagesModel {
        didSet { applyModel() }
    }

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "VoiceMessages")

    private init() {
        let key = APIKeyManager.shared.getCustomModelAPIKey(forModelId: VoiceMessagesModel.fast.modelID) ?? ""
        apiKey = key
        keyStatus = key.isEmpty ? .missing : .checking
        model =
            VoiceMessagesModel(
                selectionKey: ModeManager.shared.getConfiguration(with: Self.dictationModeID)?
                    .selectedTranscriptionModelName) ?? .fast
    }

    /// Installs the two Voice Messages models, the dictation mode that uses them, and the default shortcut.
    /// Runs on every launch, before the model list loads, so a changed API URL reaches saved models.
    func bootstrap() {
        let models = CustomCloudModelManager.shared
        models.customModels.removeAll { model in VoiceMessagesModel.allCases.contains { $0.modelID == model.id } }
        models.customModels.append(contentsOf: VoiceMessagesModel.allCases.map(\.customModel))
        models.saveCustomModels()

        if ModeManager.shared.getConfiguration(with: Self.dictationModeID) == nil {
            StarterModeFactory.install(
                kinds: [.clean],
                provider: .openAI,
                modelName: nil,
                transcriptionModelName: model.selectionKey,
                isRealtimeTranscriptionEnabled: false
            )
        }
        applyModel()

        if ShortcutStore.rawShortcut(for: .primaryRecording) == nil, !ShortcutStore.isShortcutCleared(for: .primaryRecording) {
            ShortcutStore.setShortcut(
                .modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: [.option]), for: .primaryRecording)
        }
    }

    func setKey(_ key: String) async {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != apiKey else { return await refresh() }
        for model in VoiceMessagesModel.allCases {
            if key.isEmpty {
                APIKeyManager.shared.deleteCustomModelAPIKey(forModelId: model.modelID)
            } else {
                APIKeyManager.shared.saveCustomModelAPIKey(key, forModelId: model.modelID)
            }
        }
        apiKey = key
        balance = nil
        keyStatus = key.isEmpty ? .missing : .checking
        await refresh()
    }

    /// Checks the key and loads the balance; also picks the fastest API server.
    func refresh() async {
        let key = apiKey
        guard !key.isEmpty else {
            keyStatus = .missing
            return
        }
        do {
            let (data, status) = try await VoiceMessagesAPI.race { server in
                var request = URLRequest(url: server.appendingPathComponent("v1/balance"), timeoutInterval: 15)
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
                defer { session.finishTasksAndInvalidate() }
                let (data, response) = try await session.data(for: request)
                return (data, (response as! HTTPURLResponse).statusCode)
            }
            guard key == apiKey else { return }
            switch status {
            case 200:
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                balance = try decoder.decode(Balance.self, from: data)
                keyStatus = .valid
            case 401:
                balance = nil
                keyStatus = .invalid
            case let status:
                logger.error("Balance request failed: status=\(status, privacy: .public)")
                keyStatus = .unreachable
            }
        } catch {
            guard key == apiKey else { return }
            logger.error("Balance request failed: \(error.localizedDescription, privacy: .public)")
            keyStatus = .unreachable
        }
    }

    static func openBot(_ url: URL = VoiceMessages.botURL) {
        NSWorkspace.shared.open(url)
    }

    private func applyModel() {
        let modes = ModeManager.shared
        guard var config = modes.getConfiguration(with: Self.dictationModeID) else { return }
        config.selectedTranscriptionModelName = model.selectionKey
        config.isRealtimeTranscriptionEnabled = false
        config.isAIEnhancementEnabled = false
        config.isEnabled = true
        config.isDefault = true
        modes.updateConfiguration(config)
        modes.setActiveConfiguration(config)
    }
}

extension VoiceMessagesAccount.Balance {
    var planName: String? {
        switch plan {
        case "pro": String(localized: "Pro subscription")
        case "standard": String(localized: "Subscription")
        default: nil
        }
    }

    var totalMinutes: Double { (dailyLeftMinutes ?? 0) + packMinutes }

    static func minutes(_ value: Double) -> String {
        String(format: String(localized: "%@ min"), value.formatted(.number.precision(.fractionLength(0)).rounded(rule: .down)))
    }

    /// "110 of 120 min left today · 20 min in your pack"
    var summary: String {
        var parts: [String] = []
        if let left = dailyLeftMinutes, let limit = dailyLimitMinutes {
            parts.append(
                String(
                    format: String(localized: "%@ of %@ left today"), Self.minutes(left),
                    Self.minutes(limit)))
        }
        parts.append(String(format: String(localized: "%@ in your pack"), Self.minutes(packMinutes)))
        return parts.joined(separator: " · ")
    }
}
