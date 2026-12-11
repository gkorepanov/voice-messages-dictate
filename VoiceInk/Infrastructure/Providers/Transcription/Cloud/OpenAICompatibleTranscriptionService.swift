import Foundation

class OpenAICompatibleTranscriptionService {
    func transcribe(
        audioURL: URL, model: CustomCloudModel, context: TranscriptionRequestContext, timeout: TimeInterval,
        prepared: Bool = false, accountKey: String? = nil, surroundingContext: String? = nil
    ) async throws -> String {
        let isVoiceMessages = VoiceMessagesModel.allCases.contains { $0.modelID == model.id }
        let apiKey = model.apiKey
        if isVoiceMessages && (apiKey.isEmpty || (accountKey != nil && accountKey != apiKey)) {
            throw VoiceMessagesAPIError.invalidKey
        }
        let preparedURL = isVoiceMessages && !prepared ? try await VoiceMessagesUploadAudio.prepared(audioURL) : nil
        defer { preparedURL.map { try? FileManager.default.removeItem(at: $0) } }
        let boundary = "Boundary-\(UUID().uuidString)"
        let body = try buildRequestBody(
            audioURL: preparedURL ?? audioURL, modelName: model.modelName, boundary: boundary, context: context,
            isVoiceMessages: isVoiceMessages, surroundingContext: surroundingContext)

        func upload(to url: URL) async throws -> VoiceMessagesAPI.Response {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = timeout
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            // Ephemeral session per request: the shared session persists Alt-Svc and upgrades
            // new connections to HTTP/3, but QUIC bulk uploads blackhole behind VPNs that drop
            // full-size UDP datagrams (e.g. GlobalProtect), timing out large audio uploads.
            let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.upload(for: request, from: body)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw CloudTranscriptionError.networkError(URLError(.badServerResponse))
            }
            return (data, httpResponse.statusCode)
        }

        let (data, status): VoiceMessagesAPI.Response
        if isVoiceMessages {
            defer { Task { @MainActor in await VoiceMessagesAccount.shared.refresh() } }
            (data, status) = try await VoiceMessagesAPI.failover {
                try await upload(to: $0.appendingPathComponent("v1/audio/transcriptions"))
            }
            if let error = VoiceMessagesAPIError(statusCode: status) { throw error }
        } else {
            guard let url = URL(string: model.apiEndpoint) else {
                throw NSError(
                    domain: "CustomWhisperTranscriptionService", code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid API endpoint URL"])
            }
            (data, status) = try await upload(to: url)
        }

        guard (200...299).contains(status) else {
            let errorMessage = String(data: data, encoding: .utf8) ?? "No error message"
            throw CloudTranscriptionError.apiRequestFailed(statusCode: status, message: errorMessage)
        }

        do {
            return try JSONDecoder().decode(TranscriptionResponse.self, from: data).text
        } catch {
            throw CloudTranscriptionError.noTranscriptionReturned
        }
    }

    private func buildRequestBody(
        audioURL: URL, modelName: String, boundary: String, context: TranscriptionRequestContext,
        isVoiceMessages: Bool, surroundingContext: String?
    ) throws -> Data {
        guard let audioData = try? Data(contentsOf: audioURL) else {
            throw CloudTranscriptionError.audioFileNotFound
        }

        let selectedLanguage = context.language ?? "auto"
        let crlf = "\r\n"
        var body = Data()

        func append(_ string: String) { body.append(string.data(using: .utf8)!) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\(crlf)")
            append("Content-Disposition: form-data; name=\"\(name)\"\(crlf)\(crlf)")
            body.append(value.data(using: .utf8)!)
            append(crlf)
        }

        append("--\(boundary)\(crlf)")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(audioURL.lastPathComponent)\"\(crlf)")
        append("Content-Type: \(audioURL.pathExtension == "m4a" ? "audio/mp4" : "audio/wav")\(crlf)\(crlf)")
        body.append(audioData)
        append(crlf)

        field("model", modelName)
        field("response_format", "json")
        field("temperature", "0")

        if isVoiceMessages {
            if let prompt = context.prompt, !prompt.isEmpty { field("prompt", prompt) }
            if let surroundingContext, !surroundingContext.isEmpty,
               UserDefaults.standard.bool(forKey: ScreenCaptureService.dictateOCRKey) {
                field("surrounding_context", surroundingContext)
            }
        }
        if selectedLanguage != "auto" && !selectedLanguage.isEmpty {
            field("language", selectedLanguage)
        }

        append("--\(boundary)--\(crlf)")
        return body
    }

    private struct TranscriptionResponse: Decodable {
        let text: String
        let language: String?
        let duration: Double?
    }
}
