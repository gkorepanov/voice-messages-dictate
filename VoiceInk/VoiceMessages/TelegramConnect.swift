import SwiftUI

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum TelegramConnect {
    private struct Pairing: Decodable {
        let start_url: URL
        let code: String
        let poll_secret: String
        let interval: Int
        let expires_in: Int
    }
    private struct Reply: Decodable {
        let status: String
        let api_key: String?
    }
    enum Failure: Error { case denied, expired, unavailable }

    // Fail over only while creating the pairing. Its secret belongs to one origin.
    private static func begin(_ session: URLSession, origins: [URL]) async throws -> (URL, Pairing) {
        for origin in origins {
            try Task.checkCancellation()
            let url = origin.appendingPathComponent("v1/dictate/connect")
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpMethod = "POST"
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 429 { throw Failure.unavailable }
                guard http.statusCode == 200, let pair = try? JSONDecoder().decode(Pairing.self, from: data) else { continue }
                return (url, pair)
            } catch is URLError { try Task.checkCancellation() }
        }
        throw Failure.unavailable
    }

    static func connect(origins: [URL] = VoiceMessagesAPI.servers, show: @MainActor (String, URL) -> Void) async throws -> String {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (url, pair) = try await begin(session, origins: origins)
        let decoder = JSONDecoder()
        guard pair.start_url.scheme == "https", pair.start_url.host == "t.me",
              pair.start_url.user == nil, pair.start_url.password == nil,
              pair.code.count == 6, pair.code.allSatisfy({ $0.isASCII && $0.isNumber }),
              pair.interval > 0, pair.expires_in > 0 else { throw Failure.unavailable }
        let deadline = ContinuousClock.now.advanced(by: .seconds(pair.expires_in))
        try Task.checkCancellation()
        await show(pair.code, pair.start_url)
        var request = URLRequest(url: url.appendingPathComponent("poll"))
        request.httpMethod = "POST"
        request.setValue("Bearer " + pair.poll_secret, forHTTPHeaderField: "Authorization")
        var delay = pair.interval
        while ContinuousClock.now < deadline {
            try await Task.sleep(until: min(deadline, ContinuousClock.now.advanced(by: .seconds(delay))), clock: .continuous)
            guard ContinuousClock.now < deadline else { break }
            delay = pair.interval
            request.timeoutInterval = min(15, max(0.1, Double(ContinuousClock.now.duration(to: deadline).components.seconds)))
            do {
                let (data, response) = try await session.data(for: request)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, ContinuousClock.now < deadline else { break }
                switch http.statusCode {
                case 429:
                    delay = max(pair.interval, Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0)
                    continue
                case 410, 401: throw Failure.expired
                case 200: break
                default: throw Failure.unavailable
                }
                let reply = try decoder.decode(Reply.self, from: data)
                switch reply.status {
                case "pending": continue
                case "denied": throw Failure.denied
                case "approved":
                    guard let key = reply.api_key, key.hasPrefix("vm_") else { throw Failure.unavailable }
                    return key
                default: throw Failure.unavailable
                }
            } catch is URLError { try Task.checkCancellation() }
        }
        throw Failure.expired
    }
}

struct TelegramConnectView: View {
    @ObservedObject private var account = VoiceMessagesAccount.shared
    @State private var flow: Task<Void, Never>?
    @State private var code: String?
    @State private var message: String?
    @State private var manual = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if flow != nil {
                HStack {
                    if let code {
                        Text(code).font(.title2.monospacedDigit().weight(.semibold)).tracking(3)
                        Text(dictateText("Match this code and confirm in Telegram.", "Сверьте код и подтвердите вход в Telegram."))
                    } else { ProgressView().controlSize(.small) }
                    Button("Cancel", action: cancel)
                }
            } else if account.keyStatus != .valid && account.keyStatus != .checking {
                Button(action: start) {
                    Label(dictateText("Connect Telegram", "Подключить Telegram"), systemImage: "paperplane.fill")
                }.buttonStyle(VoiceMessagesButtonStyle())
                if let message { Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            if flow == nil {
                if account.keyStatus != .missing || manual { VoiceMessagesKeyStatus() }
                Button { manual.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: manual ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                        Text(account.keyStatus == .valid ? dictateText("Change key", "Изменить ключ") :
                            dictateText("Enter a key manually", "Ввести ключ вручную"))
                    }
                }.buttonStyle(DictationButton(filled: false))
                if manual {
                    VoiceMessagesKeyField()
                    Button("Get Key in Telegram") { VoiceMessagesAccount.openBot(VoiceMessages.getKeyURL) }
                        .buttonStyle(DictationButton())
                }
            }
        }
        .onDisappear(perform: cancel)
    }

    private func cancel() {
        flow?.cancel()
        flow = nil
        code = nil
    }

    private func start() {
        manual = false
        message = nil
        flow = Task { @MainActor in
            defer { if !Task.isCancelled { flow = nil; code = nil } }
            do {
                let key = try await TelegramConnect.connect { value, url in
                    guard !Task.isCancelled else { return }
                    code = value
                    NSWorkspace.shared.open(url)
                }
                try Task.checkCancellation()
                await account.setKey(key)
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case TelegramConnect.Failure.denied: message = dictateText("Sign-in declined.", "Вход отклонён.")
                case TelegramConnect.Failure.expired: message = dictateText("Code expired. Connect again.", "Срок кода истёк. Подключитесь ещё раз.")
                default:
                    message = dictateText("Telegram sign-in unavailable. Enter your key below.", "Подключение пока недоступно. Введите ключ вручную.")
                    manual = true
                }
            }
        }
    }
}
