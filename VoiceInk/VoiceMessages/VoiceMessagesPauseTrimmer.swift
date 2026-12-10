import CoreML
import FluidAudio
import Foundation
import os

/// Shortens long pauses before a recording goes to the Voice Messages API, so it uploads faster
/// and uses fewer minutes. Silero VAD finds speech; a pause longer than `maxPause` keeps `padding`
/// after the speech before it and `padding` before the speech after it, so word edges stay intact.
/// Shorter pauses are untouched, and the recording saved in History is not changed.
enum VoiceMessagesPauseTrimmer {
    static let maxPause: TimeInterval = 2
    static let padding: TimeInterval = 0.5
    /// Lower than FluidAudio's 0.85: when in doubt, audio counts as speech. A missed cut costs
    /// seconds, a wrong cut costs words.
    static let threshold: Float = 0.5
    static let modelName = "silero-vad-unified-256ms-v6.2.1"

    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "VoiceMessagesPauseTrimmer")
    private static let vad = Task {
        let url = Bundle.main.url(forResource: modelName, withExtension: "mlmodelc")!
        return VadManager(config: VadConfig(defaultThreshold: threshold), vadModel: try MLModel(contentsOf: url))
    }

    /// A 16 kHz mono WAV copy of `audioURL` with long pauses shortened, or nil when there is nothing
    /// to cut or VAD fails; the caller then uploads the original.
    static func trimmed(_ audioURL: URL) async -> URL? {
        do {
            let samples = try AudioConverter().resampleAudioFile(audioURL)
            let speech = try await vad.value.segmentSpeech(samples, config: VadSegmentationConfig(speechPadding: 0))
            let rate = VadManager.sampleRate
            let output = keptRanges(
                speech: speech.map { $0.startSample(sampleRate: rate)..<$0.endSample(sampleRate: rate) },
                total: samples.count
            ).flatMap { samples[$0] }
            guard output.count < samples.count else { return nil }

            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
            try AudioProcessor().saveSamplesAsWav(samples: output, to: url)
            logger.notice(
                "Pauses shortened: \(Double(samples.count) / Double(rate), privacy: .public)s -> \(Double(output.count) / Double(rate), privacy: .public)s"
            )
            return url
        } catch {
            logger.error("Pause trimming failed, uploading the original: \(error, privacy: .public)")
            return nil
        }
    }

    /// Sample ranges to keep. Every pause longer than `maxPause`, leading and trailing silence
    /// included, shrinks to `padding` next to the speech around it.
    static func keptRanges(speech: [Range<Int>], total: Int, sampleRate: Int = VadManager.sampleRate) -> [Range<Int>] {
        guard let first = speech.first, let last = speech.last else { return [0..<total] }
        let maxPause = Int(Self.maxPause * Double(sampleRate))
        let pad = Int(padding * Double(sampleRate))

        var kept: [Range<Int>] = []
        var start = first.lowerBound > maxPause ? first.lowerBound - pad : 0
        for (previous, next) in zip(speech, speech.dropFirst()) where next.lowerBound - previous.upperBound > maxPause {
            kept.append(start..<previous.upperBound + pad)
            start = next.lowerBound - pad
        }
        kept.append(start..<(total - last.upperBound > maxPause ? last.upperBound + pad : total))
        return kept
    }
}
