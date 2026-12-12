import AppKit
import Carbon.HIToolbox
import Foundation
import OSLog

/// The user's Voice Messages key, the chosen model and the minutes balance.
@MainActor
final class VoiceMessagesAccount: ObservableObject {
    static let shared = VoiceMessagesAccount()

    enum KeyStatus: Equatable {
        case missing, checking, valid, invalid, denied, unreachable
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
    @Published private(set) var models: [VoiceMessagesModel]
    @Published var model: VoiceMessagesModel {
        didSet {
            UserDefaults.standard.set(model.id, forKey: Self.selection)
            installProvider()
        }
    }

    private static let selection = "DictateModelID"
    private static let catalog = "DictateModels"
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "VoiceMessages")

    private init() {
        let key = APIKeyManager.shared.getCustomModelAPIKey(forModelId: VoiceMessagesModel.providerID) ?? ""
        apiKey = key
        keyStatus = key.isEmpty ? .missing : .checking
        let defaults = UserDefaults.standard
        let cached = key.isEmpty ? [] : defaults.data(forKey: Self.catalog).flatMap {
            try? JSONDecoder().decode([VoiceMessagesModel].self, from: $0)
        } ?? []
        models = cached
        let old = ModeManager.shared.getConfiguration(with: Self.dictationModeID)?.selectedTranscriptionModelName
        let id = defaults.string(forKey: Self.selection) ?? (old == "Custom:\(VoiceMessagesModel.oldSmartID.uuidString)" ? "smart" : "fast")
        model = cached.first { $0.id == id } ?? VoiceMessagesModel(id: id)
    }

    private func installProvider() {
        let manager = CustomCloudModelManager.shared
        manager.customModels.removeAll { $0.id == VoiceMessagesModel.providerID || $0.id == VoiceMessagesModel.oldSmartID }
        manager.customModels.append(model.customModel)
        manager.saveCustomModels()
    }

    func bootstrap() {
        UserDefaults.standard.set(model.id, forKey: Self.selection)
        installProvider()
        Task { await refreshModels() }

        if ModeManager.shared.getConfiguration(with: Self.dictationModeID) == nil {
            StarterModeFactory.install(
                kinds: [.clean],
                provider: .openAI,
                modelName: nil,
                transcriptionModelName: VoiceMessagesModel.selectionKey,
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
        let keys = APIKeyManager.shared
        keys.deleteCustomModelAPIKey(forModelId: VoiceMessagesModel.oldSmartID)
        if key.isEmpty {
            keys.deleteCustomModelAPIKey(forModelId: VoiceMessagesModel.providerID)
        } else {
            keys.saveCustomModelAPIKey(key, forModelId: VoiceMessagesModel.providerID)
        }
        models = []
        UserDefaults.standard.removeObject(forKey: Self.catalog)
        model = VoiceMessagesModel(id: model.id)
        apiKey = key
        balance = nil
        keyStatus = key.isEmpty ? .missing : .checking
        await refresh()
    }

    func refresh() async {
        async let catalog: Void = refreshModels()
        await refreshBalance()
        await catalog
    }

    private func fetch(_ path: String, key: String) async throws -> VoiceMessagesAPI.Response {
        try await VoiceMessagesAPI.race { server in
            var request = URLRequest(url: server.appendingPathComponent(path), timeoutInterval: 15)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue(dictateText("en", "ru"), forHTTPHeaderField: "Accept-Language")
            let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            return (data, (response as! HTTPURLResponse).statusCode)
        }
    }

    func refreshModels() async {
        let key = apiKey
        guard !key.isEmpty else { return }
        do {
            let (data, status) = try await fetch("v1/models", key: key)
            guard key == apiKey, status == 200 else { return }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let catalog = try decoder.decode(VoiceMessagesModel.Catalog.self, from: data).data
            guard let first = catalog.first else { return }
            if catalog != models {
                models = catalog
                UserDefaults.standard.set(try JSONEncoder().encode(catalog), forKey: Self.catalog)
            }
            let selected = catalog.first { $0.id == model.id } ?? first
            if selected != model { model = selected }
        } catch {
            if !Task.isCancelled { logger.error("Could not load the Voice Messages model catalog") }
        }
    }

    func multiplier(for mode: VoiceMessagesModel) -> Double? {
        mode.minutesMultiplier ?? (mode.id == "smart" ? balance?.smartMultiplier : mode.id == "fast" ? 1 : nil)
    }

    func refreshBalance() async {
        let key = apiKey
        guard !key.isEmpty else {
            keyStatus = .missing
            return
        }
        do {
            let (data, status) = try await fetch("v1/balance", key: key)
            guard key == apiKey else { return }
            switch status {
            case 200:
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                balance = try decoder.decode(Balance.self, from: data)
                keyStatus = .valid
            case 401, 403:
                balance = nil
                keyStatus = status == 403 ? .denied : .invalid
            case let status:
                logger.error("Balance request failed: status=\(status, privacy: .public)")
                keyStatus = .unreachable
            }
        } catch {
            guard !Task.isCancelled, key == apiKey else { return }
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
        config.selectedTranscriptionModelName = VoiceMessagesModel.selectionKey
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
