import AVFoundation
import FluidAudio

struct DictationProgress: Codable {
    struct Part: Codable {
        let end: Int
        let sent: Int
        let text: String
    }
    let model: String
    var parts: [Part] = []
    var end: Int { parts.last?.end ?? 0 }
    var sent: Int { parts.reduce(0) { $0 + $1.sent } }
    var text: String {
        parts.reduce(into: "") { joined, part in
            if let last = joined.last, let first = part.text.first,
               !last.isWhitespace, !first.isWhitespace, !first.isPunctuation { joined += " " }
            joined += part.text
        }
    }
}

extension Transcription {
    var progress: DictationProgress? {
        chunkState.flatMap { try? JSONDecoder().decode(DictationProgress.self, from: $0) }
    }
}

/// A microphone restart continues at the last committed sample in the same WAV.
struct DictationStream {
    static let rate = 16_000
    static let interval = 300 * rate
    typealias Frame = (range: Range<Int>, probability: Float)
    private var frames: [Frame] = []
    private var audio: [Float] = []
    private var state = VadStreamState.initial()
    private var progress: DictationProgress
    private let startFrame: Int
    private let mode: VoiceMessagesModel
    private let checkpoint: @MainActor (DictationProgress) throws -> Void
    private let manual: Bool
    private let accountKey: String
    private let ocr: Task<String?, Never>?

    init(mode: VoiceMessagesModel, resume: DictationProgress?, manual: Bool, accountKey: String,
         ocr: Task<String?, Never>? = nil,
         checkpoint: @escaping @MainActor (DictationProgress) throws -> Void) {
        self.mode = mode
        self.progress = resume ?? DictationProgress(model: mode.id)
        self.startFrame = resume?.end ?? 0
        self.manual = manual
        self.accountKey = accountKey
        self.ocr = ocr
        self.checkpoint = checkpoint
    }

    mutating func live(_ file: FileHandle, updates: AsyncStream<Int>) async throws {
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(CaptureWAV.headerBytes + 2 * startFrame))
        var consumed = 0
        for await count in updates {
            while count > consumed {
                try Task.checkCancellation()
                let n = min(count - consumed, 32768)
                guard let data = try file.read(upToCount: n * 2), data.count == n * 2 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                audio += data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
                consumed += n
                try await analyze()
            }
        }
        try await finish()
    }

    mutating func replay(_ url: URL) async throws {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate == Double(Self.rate) else { throw CocoaError(.fileReadCorruptFile) }
        file.framePosition = Int64(progress.end)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32768)!
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            audio.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            try await analyze()
        }
        try await finish()
    }

    private mutating func finish() async throws {
        try Task.checkCancellation()
        try await analyze(final: true)
        if !audio.isEmpty { try await submit(through: progress.end + audio.count) }
    }

    private mutating func analyze(final: Bool = false) async throws {
        let detected = frames.last?.range.upperBound ?? progress.end
        var position = detected
        let total = progress.end + audio.count
        while position < total && (final || total - position >= 4096) {
            try Task.checkCancellation()
            let end = min(position + 4096, total)
            let frame = Array(audio[(position - progress.end)..<(end - progress.end)])
            let result = try await VoiceMessagesUploadAudio.vad.value.processStreamingChunk(frame, state: state)
            state = result.state
            frames.append((position..<end, result.probability))
            if let cut = Self.nextCut(frames, from: progress.end) {
                try await submit(through: cut)
            }
            position = end
        }
    }

    static func nextCut(_ frames: [Frame], from startFrame: Int) -> Int? {
        // Measure from the last actual cut, including after a restart.
        let boundary = startFrame + interval
        guard let last = frames.last, last.range.upperBound >= boundary else { return nil }
        let window = (boundary - rate * 60)..<boundary
        var best = window.lowerBound..<window.lowerBound
        var start: Int?
        var minimum: Float = .infinity
        var fallback = boundary
        for frame in frames where frame.range.overlaps(window) {
            let span = frame.range.clamped(to: window)
            if frame.probability <= minimum {
                minimum = frame.probability
                fallback = span.lowerBound + span.count / 2
            }
            if frame.probability < VoiceMessagesUploadAudio.threshold {
                let pause = (start ?? span.lowerBound)..<span.upperBound
                start = pause.lowerBound
                if pause.count >= best.count { best = pause }
            } else {
                start = nil
            }
        }
        return best.isEmpty ? fallback : best.lowerBound + best.count / 2
    }

    // Reference for our own 48 kHz UI sound, in the microphone stream's sample rate.
    private static let softClick: [Float] = {
        guard let url = Bundle.main.url(forResource: "softStart", withExtension: "wav"),
              let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let channel = buffer.floatChannelData?[0] else { return [] }
        return stride(from: 0, to: Int(buffer.frameLength), by: Int(file.processingFormat.sampleRate) / rate).map { channel[$0] }
    }()

    // A real speaker can add a second transient and room noise to the click. Match
    // its waveform near the strongest attack, with a veto for separate speech.
    static func matchesStartSound(_ samples: ArraySlice<Float>, click: [Float]) -> Bool {
        guard !click.isEmpty, samples.count >= click.count,
              let peak = samples.indices.max(by: { abs(samples[$0]) < abs(samples[$1]) }),
              peak - samples.startIndex < rate / 3 else { return false }
        let energy = samples.reduce(Float.zero) { $0 + $1 * $1 }
        let threshold = 0.70 * sqrt(click.reduce(Float.zero) { $0 + $1 * $1 } * energy)
        let first = max(samples.startIndex, peak - rate / 50)
        let last = min(peak, samples.endIndex - click.count)
        guard first <= last else { return false }
        for start in first...last {
            var dot: Float = 0
            for i in click.indices { dot += samples[start + i] * click[i] }
            guard abs(dot) > threshold else { continue }
            let limit = abs(samples[peak]) / 8
            let before = samples[..<max(samples.startIndex, start - rate * 60 / 1000)]
            let after = samples[(start + click.count)...]
            guard !before.contains(where: { abs($0) > limit }), !after.contains(where: { abs($0) > limit }) else { continue }
            let residual = before.reduce(Float.zero) { $0 + $1 * $1 } + after.reduce(Float.zero) { $0 + $1 * $1 }
            if residual < 0.035 * energy { return true }
        }
        return false
    }

    // Silero can flag the sound of the start key alone. Only veto an isolated attack
    // within the first second. Never trim samples from an accepted utterance.
    static func startImpulseOnly(_ samples: ArraySlice<Float>) -> Bool {
        let block = rate / 100
        let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
        let floor = peak / 25
        var active = 0
        for start in stride(from: samples.startIndex, to: samples.endIndex, by: block) {
            if samples[start..<min(start + block, samples.endIndex)].contains(where: { abs($0) > floor }) {
                active += 1
                if active >= 8 { return matchesStartSound(samples, click: softClick) }
            }
        }
        return true
    }

    private mutating func submit(through end: Int) async throws {
        let span = progress.end..<end
        let speech = frames.compactMap { frame -> Range<Int>? in
            guard frame.probability >= VoiceMessagesUploadAudio.threshold, frame.range.overlaps(span) else { return nil }
            let r = frame.range.clamped(to: span)
            return (r.lowerBound - span.lowerBound)..<(r.upperBound - span.lowerBound)
        }
        var keep = VoiceMessagesUploadAudio.keptRanges(speech: speech, total: span.count)
        if !manual, span.lowerBound == startFrame, let last = speech.last, last.upperBound <= Self.rate,
           Self.startImpulseOnly(audio.prefix(min(Self.rate, span.count))) {
            keep = []
        }
        // Explicit retry lets a person override a false negative on a quiet voice.
        if manual && keep.isEmpty && audio.prefix(span.count).contains(where: { abs($0) > 0.0001 }) {
            keep = [0..<span.count]
        }
        var text = ""
        if !keep.isEmpty {
            let url = try VoiceMessagesUploadAudio.encode(audio, ranges: keep)
            defer { try? FileManager.default.removeItem(at: url) }
            if let limit = mode.maxFileSizeBytes, try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 > limit {
                throw VoiceMessagesAPIError.tooLarge
            }
            if let limit = mode.maxDurationSeconds, Double(keep.reduce(0) { $0 + $1.count }) > limit * Double(Self.rate) {
                throw VoiceMessagesAPIError.tooLong
            }
            let windowText = mode.usesContext ? await ocr?.value : nil
            try Task.checkCancellation()
            text = try await OpenAICompatibleTranscriptionService().transcribe(
                audioURL: url, model: mode.customModel,
                context: .init(language: nil, prompt: mode.usesContext ? progress.text : nil),
                timeout: TimeInterval(VoiceMessages.transcriptionTimeout), prepared: true, accountKey: accountKey,
                surroundingContext: windowText)
            guard !text.allSatisfy(\.isWhitespace) else { throw CloudTranscriptionError.noTranscriptionReturned }
        }
        try Task.checkCancellation()
        progress.parts.append(.init(end: end, sent: keep.reduce(0) { $0 + $1.count }, text: text))
        try await checkpoint(progress)
        audio.removeFirst(span.count)
        frames.removeAll { $0.range.upperBound <= end }
    }
}
