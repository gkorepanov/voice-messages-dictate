import AVFoundation
import Testing
@testable import VoiceInk

struct DictationAudioTests {
    @Test func fractionalBlocksDoNotDriftOrAlias() throws {
        for rate in [44_100, 48_000] {
            var output = Data()
            let converter = try DictationPCM(rate: Double(rate), channels: 1, capacity: 511) {
                output.append($0)
            }
            // A 10 kHz tone sampled naively at 16 kHz would turn into a loud 6 kHz tone.
            let tone = (0..<rate).map { Float(sin(2 * Double.pi * 10_000 * Double($0) / Double(rate))) * 0.7 }
            try tone.withUnsafeBufferPointer { input in
                for i in stride(from: 0, to: rate, by: 511) {
                    try converter.append(input.baseAddress! + i, count: UInt32(min(511, rate - i)))
                }
            }
            try converter.finish()
            #expect(output.count == 32_000)
            let peak = output.withUnsafeBytes {
                $0.bindMemory(to: Int16.self).dropFirst(200).dropLast(200).map { abs(Int($0)) }.max()
            }
            #expect(try #require(peak) < 100)
        }
    }

    @Test func interruptedWriteRecoversWholeFramesWithoutAnUpdatedHeader() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let capture = try CaptureWAV(url)
        try capture.append(Data(repeating: 1, count: 32_001))
        try capture.file.close()
        try CaptureWAV.repair(url)
        let file = try AVAudioFile(forReading: url)
        #expect(file.length == 16_000)
        #expect(file.processingFormat.sampleRate == 16_000)
    }

    @Test func addingSpeechAfterStopKeepsOriginalSamplesAndRestartsCounter() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try CaptureWAV(url)
        try first.append(Data(repeating: 1, count: 32_000))
        try first.close()
        let next = try CaptureWAV(url, appendingAfter: 16_000)
        try next.append(Data(repeating: 2, count: 8_000))
        #expect(next.bytes == 8_000)
        try next.close()
        let audio = try AVAudioFile(forReading: url)
        #expect(audio.length == 20_000)
        let data = try Data(contentsOf: url).dropFirst(CaptureWAV.headerBytes)
        #expect(data == Data(repeating: 1, count: 32_000) + Data(repeating: 2, count: 8_000))
    }

    @Test func resumedAudioGetsAFullWindowAfterThePreviousPause() {
        let rate = DictationStream.rate
        let start = 260 * rate // 4:20
        var frames: [DictationStream.Frame] = [(start..<300 * rate, 0.05)]
        #expect(DictationStream.nextCut(frames, from: start) == nil)
        frames += [
            (300 * rate..<495 * rate, 0.05), (495 * rate..<510 * rate, 0.87),
            (510 * rate..<514 * rate, 0.2), (514 * rate..<520 * rate, 0.1),
            (520 * rate..<555 * rate, 0.95), (555 * rate..<561 * rate, 0.02)
        ]
        #expect(DictationStream.nextCut(frames, from: start) == 515 * rate)
    }

    @Test func isolatedClickDoesNotHideAWordImmediatelyAfterIt() throws {
        let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let click = try AVAudioFile(forReading: root.appendingPathComponent("VoiceInk/Resources/Sounds/softStart.wav"))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: click.processingFormat, frameCapacity: UInt32(click.length)))
        try click.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let step = Int(click.processingFormat.sampleRate) / DictationStream.rate
        var samples = stride(from: 0, to: Int(buffer.frameLength), by: step).map { channel[$0] }
        let reference = samples
        samples += Array(repeating: 0, count: 1600)
        #expect(DictationStream.startImpulseOnly(samples[...]))
        // A delayed reflection makes the same click span more than eight active bins.
        let echo = samples.map { $0 * 0.35 }
        samples = zip([Float](repeating: 0, count: 880) + samples, echo + [Float](repeating: 0, count: 880)).map(+)
        #expect(DictationStream.matchesStartSound(samples[...], click: reference))
        samples += (0..<2400).map { Float(sin(Double($0) * 0.1)) * 0.04 }
        #expect(!DictationStream.matchesStartSound(samples[...], click: reference))
        #expect(!DictationStream.startImpulseOnly(samples[...]))
    }

    @Test func resumedPromptPreservesFormattingAndSkipsSilence() throws {
        var progress = DictationProgress(model: "smart")
        for text in ["  First\n\n", "Next", "", ", yes", "indeed  "] {
            progress.parts.append(.init(end: progress.end + 1, sent: text.isEmpty ? 0 : 1, text: text))
        }
        let stored = try JSONEncoder().encode(progress)
        let decoded = try JSONDecoder().decode(DictationProgress.self, from: stored)
        #expect(decoded.text == "  First\n\nNext, yes indeed  ")
        #expect(decoded.end == 5 && decoded.sent == 4)
    }
}
