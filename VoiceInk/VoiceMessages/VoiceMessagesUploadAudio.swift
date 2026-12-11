import AVFoundation
import CoreML
import FluidAudio
import Foundation
import os

/// Prepares a recording for the Voice Messages API: shortens long pauses and encodes AAC, so it uploads
/// about 8× faster than the recorded WAV and uses fewer minutes. Silero VAD finds speech; a pause longer
/// than `maxPause` keeps `padding` after the speech before it and `padding` before the speech after it,
/// so word edges stay intact. Shorter pauses are untouched, and the recording saved in History is not changed.
enum VoiceMessagesUploadAudio {
    static let maxPause: TimeInterval = 2
    static let padding: TimeInterval = 0.5
    /// Lower than FluidAudio's 0.85: when in doubt, audio counts as speech. A missed cut costs
    /// seconds, a wrong cut costs words.
    static let threshold: Float = 0.5
    static let modelName = "silero-vad-unified-256ms-v6.2.1"
    /// AAC at 32 kbit/s: 0.25 MB per minute instead of 1.9 MB of WAV, encoded in ~40 ms per minute.
    static let bitRate = 32_000

    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "VoiceMessagesUploadAudio")
    private static let vad = Task {
        let url = Bundle.main.url(forResource: modelName, withExtension: "mlmodelc")!
        return VadManager(config: VadConfig(defaultThreshold: threshold), vadModel: try MLModel(contentsOf: url))
    }

    /// A 16 kHz mono AAC (m4a) copy of `audioURL` with long pauses shortened, or nil when VAD or
    /// encoding fails; the caller then uploads the original.
    static func prepared(_ audioURL: URL) async -> URL? {
        do {
            let samples = try AudioConverter().resampleAudioFile(audioURL)
            let speech = try await vad.value.segmentSpeech(samples, config: VadSegmentationConfig(speechPadding: 0))
            let rate = VadManager.sampleRate
            let kept = keptRanges(
                speech: speech.map { $0.startSample(sampleRate: rate)..<$0.endSample(sampleRate: rate) },
                total: samples.count
            )
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
            try writeAAC(samples, ranges: kept, to: url)
            logger.notice(
                "Prepared: \(Double(samples.count) / Double(rate), privacy: .public)s -> \(Double(kept.map(\.count).reduce(0, +)) / Double(rate), privacy: .public)s, \(samples.count * 2, privacy: .public) WAV bytes -> \((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, privacy: .public) AAC bytes"
            )
            return url
        } catch {
            logger.error("Preparing audio failed, uploading the original: \(error, privacy: .public)")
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

    /// Streams the kept ranges into an m4a file; the file is finalized when `file` goes out of scope.
    private static func writeAAC(_ samples: [Float], ranges: [Range<Int>], to url: URL) throws {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(VadManager.sampleRate), channels: 1, interleaved: false)!
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: bitRate,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let chunk = 1 << 16
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk))!
        for range in ranges {
            for start in stride(from: range.lowerBound, to: range.upperBound, by: chunk) {
                let part = samples[start..<min(start + chunk, range.upperBound)]
                part.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
                buffer.frameLength = AVAudioFrameCount(part.count)
                try file.write(from: buffer)
            }
        }
    }
}
