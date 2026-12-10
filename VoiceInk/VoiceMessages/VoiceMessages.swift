import Foundation

/// Voice Messages Dictate: branding, the Voice Messages API, and which VoiceInk UI stays hidden.
///
/// The fork hides VoiceInk features instead of deleting them. To bring a feature back, remove its page
/// from `hiddenPages` or set `simplifiedUI` to false.
enum VoiceMessages {
    static let appName = "Voice Messages Dictate"
    static let appID = "ai.avatarify.VoiceMessagesDictate"

    static let botURL = URL(string: "https://t.me/my_voice_messages_bot")!
    /// Opens the bot's API screen with the user's key.
    static let getKeyURL = URL(string: "https://t.me/my_voice_messages_bot?start=api")!
    static let sourceURL = URL(string: "https://github.com/gkorepanov/voice-messages-dictate")!
    static let upstreamURL = URL(string: "https://github.com/Beingpax/VoiceInk")!
    static let upstreamVersion = "2.30"

    /// GeoDNS: Russia goes to Yandex Cloud, everyone else to AWS Frankfurt. To pin a region
    /// (https://ru-api… or https://gl-api…) or test another server:
    /// `defaults write ai.avatarify.VoiceMessagesDictate VoiceMessagesAPIBaseURL https://gl-api.voicebot.avatarify.ai`
    static var apiBaseURL: URL {
        URL(string: UserDefaults.standard.string(forKey: "VoiceMessagesAPIBaseURL") ?? "https://api.voicebot.avatarify.ai")!
    }

    static var transcriptionsURL: URL { apiBaseURL.appendingPathComponent("v1/audio/transcriptions") }
    static var balanceURL: URL { apiBaseURL.appendingPathComponent("v1/balance") }

    static func isAPI(_ url: URL) -> Bool { url.host == apiBaseURL.host }

    static let simplifiedUI = true
    static let hiddenPages: Set<ViewType> = [.modes, .models, .transcribeAudio, .dictionary, .license]
    /// Seconds before a transcription request gives up; `smart` is slow on long dictations.
    static let transcriptionTimeout = 300
}

enum VoiceMessagesModel: String, CaseIterable, Identifiable {
    case fast
    case smart

    var id: String { rawValue }

    /// Fixed ids of the two custom transcription models this app installs.
    var modelID: UUID {
        switch self {
        case .fast: UUID(uuidString: "5F1E0000-0000-4000-8000-00000000FA57")!
        case .smart: UUID(uuidString: "5F1E0000-0000-4000-8000-0000000005A7")!
        }
    }

    var selectionKey: String { "Custom:\(modelID.uuidString)" }

    var title: String {
        switch self {
        case .fast: String(localized: "⚡ fast")
        case .smart: String(localized: "🧠 smart")
        }
    }

    var summary: String {
        switch self {
        case .fast:
            String(localized: "Super fast: an hour of audio in about 35 seconds. Great Russian and 90+ languages, the same model as in Voice Messages bot. Uses minutes 1 to 1.")
        case .smart:
            String(localized: "Ultra-accurate model, close to 100% quality, for very complex technical dictation and AI agents. Uses minutes 6 times faster.")
        }
    }

    init?(selectionKey: String?) {
        guard let model = Self.allCases.first(where: { $0.selectionKey == selectionKey }) else { return nil }
        self = model
    }

    var customModel: CustomCloudModel {
        CustomCloudModel(
            id: modelID,
            name: "voice-messages-\(rawValue)",
            displayName: "Voice Messages \(rawValue)",
            description: summary,
            apiEndpoint: VoiceMessages.transcriptionsURL.absoluteString,
            modelName: rawValue
        )
    }
}

/// Voice Messages API answers that need a clear message instead of a raw HTTP error.
enum VoiceMessagesAPIError: LocalizedError {
    case invalidKey
    case outOfMinutes
    case busy

    init?(statusCode: Int, endpoint: URL) {
        guard VoiceMessages.isAPI(endpoint) else { return nil }
        switch statusCode {
        case 401: self = .invalidKey
        case 402: self = .outOfMinutes
        case 429: self = .busy
        default: return nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidKey:
            String(localized: "Your Voice Messages key is not valid. Get a new key in @my_voice_messages_bot.")
        case .outOfMinutes:
            String(localized: "You're out of minutes. Top up in @my_voice_messages_bot.")
        case .busy:
            String(localized: "The previous dictation is still being transcribed. Try again in a moment.")
        }
    }
}
