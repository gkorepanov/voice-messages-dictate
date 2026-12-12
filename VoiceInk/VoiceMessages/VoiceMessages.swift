import Foundation
import OSLog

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
    static let topUpURL = URL(string: "https://t.me/my_voice_messages_bot?start=dictate_topup")!
    static let sourceURL = URL(string: "https://github.com/gkorepanov/voice-messages-dictate")!
    static let upstreamURL = URL(string: "https://github.com/Beingpax/VoiceInk")!
    static let upstreamVersion = "2.30"

    static let simplifiedUI = true
    static let hiddenPages: Set<ViewType> = [.modes, .models, .transcribeAudio, .dictionary, .license]
    /// Seconds before a transcription request gives up; `smart` is slow on long dictations.
    static let transcriptionTimeout = 900
}

/// One VoiceInk provider and Keychain entry. The server's model ID travels with each job.
struct VoiceMessagesModel: Codable, Hashable, Identifiable {
    static let providerID = UUID(uuidString: "5F1E0000-0000-4000-8000-00000000FA57")!
    static let oldSmartID = UUID(uuidString: "5F1E0000-0000-4000-8000-0000000005A7")!
    static let selectionKey = "Custom:\(providerID.uuidString)"

    let id: String
    var displayName: String?
    var emoji: String?
    var description: String?
    var minutesMultiplier: Double?
    var maxFileSizeBytes: Int?
    var maxDurationSeconds: Double?
    var supportsContext: Bool?

    var usesContext: Bool { supportsContext ?? (id != "fast") }

    var name: String { displayName ?? id }
    var title: String { [emoji, name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }

    struct Catalog: Decodable {
        let data: [VoiceMessagesModel]
    }

    var customModel: CustomCloudModel {
        CustomCloudModel(
            id: Self.providerID, name: "voice-messages", displayName: "Voice Messages \(name)",
            description: description ?? "", apiEndpoint: "https://api.voicebot.avatarify.ai/v1/audio/transcriptions",
            modelName: id
        )
    }
}

/// The API runs in Russia (ru-api, Yandex Cloud) and outside it (gl-api, AWS Frankfurt), and some networks reach
/// only one of them. Requests go to the server that answered last and fall back to the other one; every balance
/// check asks both servers at once and keeps the one that answers first.
/// To pin one server or test another: `defaults write ai.avatarify.VoiceMessagesDictate VoiceMessagesAPIBaseURL https://…`
enum VoiceMessagesAPI {
    typealias Response = (data: Data, status: Int)

    private static let regions = ["https://ru-api.voicebot.avatarify.ai", "https://gl-api.voicebot.avatarify.ai"]
    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "VoiceMessagesAPI")

    private static var lastServer: String? {
        get { UserDefaults.standard.string(forKey: "VoiceMessagesAPIServer") }
        set { UserDefaults.standard.set(newValue, forKey: "VoiceMessagesAPIServer") }
    }

    /// The server that answered last comes first.
    static var servers: [URL] {
        let servers = UserDefaults.standard.string(forKey: "VoiceMessagesAPIBaseURL").map { [$0] }
            ?? regions.filter { $0 == lastServer } + regions.filter { $0 != lastServer }
        return servers.map { URL(string: $0)! }
    }

    // A timeout or HTTP error can follow a successful charge. Only retry connection setup.
    static func failover(_ send: (URL) async throws -> Response) async throws -> Response {
        var last = URLError(.cannotConnectToHost)
        for server in servers {
            try Task.checkCancellation()
            do {
                return use(server, try await send(server))
            } catch let error as URLError where [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code) {
                last = error
            }
        }
        throw last
    }

    /// Asks all servers at once and keeps the first answer below 500: the fastest server that works.
    static func race(_ send: @escaping @Sendable (URL) async throws -> Response) async throws -> Response {
        try await withThrowingTaskGroup(of: (URL, Response).self) { group in
            for server in servers {
                group.addTask { (server, try await send(server)) }
            }
            var last: Result<Response, Error> = .failure(URLError(.cannotConnectToHost))
            while let result = await group.nextResult() {
                if case .success(let (server, response)) = result, response.status < 500 {
                    group.cancelAll()
                    return use(server, response)
                }
                last = result.map { $0.1 }
            }
            return try last.get()
        }
    }

    private static func use(_ server: URL, _ response: Response) -> Response {
        if lastServer != server.absoluteString {
            logger.notice("Switching to \(server, privacy: .public)")
            lastServer = server.absoluteString
        }
        return response
    }
}

/// Voice Messages API answers that need a clear message instead of a raw HTTP error.
enum VoiceMessagesAPIError: LocalizedError {
    case invalidKey
    case accessDenied
    case outOfMinutes
    case busy, rateLimited, tooLarge, tooLong

    init?(statusCode: Int, data: Data) {
        switch statusCode {
        case 401: self = .invalidKey
        case 403: self = .accessDenied
        case 402: self = .outOfMinutes
        case 413: self = .tooLarge
        case 400, 429:
            struct Failure: Decodable {
                struct Detail: Decodable { let code: String }
                let error: Detail
            }
            let code = try? JSONDecoder().decode(Failure.self, from: data).error.code
            if statusCode == 429 { self = code == "rate_limit_exceeded" ? .rateLimited : .busy }
            else if code == "audio_too_long" { self = .tooLong }
            else { return nil }
        default: return nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidKey:
            String(localized: "Your Voice Messages key is not valid. Get a new key in @my_voice_messages_bot.")
        case .accessDenied:
            dictateText("Dictate access isn’t enabled for this account.", "Для этого аккаунта пока нет доступа к Dictate.")
        case .outOfMinutes:
            String(localized: "You're out of minutes. Top up in @my_voice_messages_bot.")
        case .busy:
            dictateText("Transcription is busy. Please try again shortly.", "Сервис распознавания занят. Попробуйте чуть позже.")
        case .rateLimited:
            dictateText("Too many requests at once. Try again shortly.", "Слишком много запросов одновременно. Попробуйте чуть позже.")
        case .tooLarge:
            dictateText("This audio exceeds the file size limit.", "Размер записи превышает допустимый.")
        case .tooLong:
            dictateText("This recording is too long for the selected model.", "Запись слишком длинная для выбранной модели.")
        }
    }
}

func dictateText(_ english: String, _ russian: String) -> String {
    Bundle.main.preferredLocalizations.first == "ru" ? russian : english
}
