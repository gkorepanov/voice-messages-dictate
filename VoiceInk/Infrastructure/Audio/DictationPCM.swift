import AVFoundation

/// One converter per continuous hardware stream. Feed all blocks in order and drain on route change.
final class DictationPCM {
    private let converter: AVAudioConverter
    private let input: AVAudioPCMBuffer
    private let output: AVAudioPCMBuffer
    private let channels: Int
    private let emit: (Data) throws -> Void

    init(rate: Double, channels: Int, capacity: UInt32, emit: @escaping (Data) throws -> Void) throws {
        self.channels = channels
        self.emit = emit
        let source = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        guard let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: capacity),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096)
        else { throw CocoaError(.fileReadUnsupportedScheme) }
        self.converter = converter
        self.input = input
        self.output = output
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
    }

    func append(_ samples: UnsafePointer<Float>, count: UInt32) throws {
        // AVAudioConverter requests only as many frames as it can consume per call.
        var offset = 0
        try convert { [self] requested, status in
            let length = min(Int(requested), Int(count) - offset)
            guard length > 0 else { status.pointee = .noDataNow; return nil }
            let mono = input.floatChannelData![0]
            if channels == 1 {
                mono.update(from: samples + offset, count: length)
            } else {
                for frame in 0..<length {
                    let start = (offset + frame) * channels
                    var sum: Float = 0
                    for channel in 0..<channels { sum += samples[start + channel] }
                    mono[frame] = sum / Float(channels)
                }
            }
            offset += length
            input.frameLength = UInt32(length)
            status.pointee = .haveData
            return input
        }
    }

    func finish() throws {
        try convert { _, status in status.pointee = .endOfStream; return nil }
    }

    private func convert(_ provide: @escaping AVAudioConverterInputBlock) throws {
        while true {
            var error: NSError?
            output.frameLength = 0
            let status = converter.convert(to: output, error: &error, withInputFrom: provide)
            if let error { throw error }
            if status == .error { throw CocoaError(.fileReadCorruptFile) }
            if output.frameLength > 0 {
                try emit(Data(bytes: output.int16ChannelData![0], count: Int(output.frameLength) * 2))
            }
            if status != .haveData { return }
        }
    }
}

/// Fixed PCM header makes a recording recoverable from the file length after an interrupted close.
final class CaptureWAV {
    let file: FileHandle
    private let previousBytes: Int
    /// The meter and watchdog count only samples from this microphone start.
    private(set) var bytes = 0
    static let headerBytes = 44

    init(_ url: URL, appendingAfter frames: Int = 0) throws {
        previousBytes = frames * 2
        if frames == 0 { try Self.header(0).write(to: url, options: .withoutOverwriting) }
        file = try FileHandle(forWritingTo: url)
        guard try file.seekToEnd() == UInt64(Self.headerBytes + previousBytes) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    func append(_ data: Data) throws {
        guard previousBytes + bytes + data.count <= Int(UInt32.max) - 36 else { throw CocoaError(.fileWriteOutOfSpace) }
        try file.write(contentsOf: data)
        bytes += data.count
    }

    func close() throws {
        try Self.seal(file)
        try file.close()
    }

    static func repair(_ url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try seal(handle)
    }

    private static func seal(_ handle: FileHandle) throws {
        let end = try handle.seekToEnd()
        guard end >= headerBytes else { throw CocoaError(.fileReadCorruptFile) }
        let count = (Int(end) - headerBytes) & ~1
        if end % 2 == 1 { try handle.truncate(atOffset: end - 1) }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header(count))
        try handle.synchronize()
    }

    private static func header(_ count: Int) -> Data {
        // RIFF/WAVE PCM, 16 kHz, mono, signed little-endian 16 bit.
        let words: [UInt32] = [0x46464952, UInt32(count + 36), 0x45564157, 0x20746d66,
                               16, 0x00010001, 16000, 32000, 0x00100002, 0x61746164, UInt32(count)]
        return words.withUnsafeBytes { Data($0) }
    }
}

enum RecordingReserve {
    static let folder = AppDirectories.data.appendingPathComponent("Recovery", isDirectory: true)
    private static let url = folder.appendingPathComponent(".reserve")
    private static let size: Int64 = 100 * 1024 * 1024
    private static let queue = DispatchQueue(label: "dictate.reserve", qos: .utility)

    static func prepare() {
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let info = try? url.resourceValues(forKeys: [.fileAllocatedSizeKey]) {
                if (info.fileAllocatedSize ?? 0) >= size { return }
                try? FileManager.default.removeItem(at: url)
            }
            guard let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
                  free > size + 1_048_576 else { return }
            let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            var store = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE,
                                 fst_offset: 0, fst_length: size, fst_bytesalloc: 0)
            if fcntl(fd, F_PREALLOCATE, &store) != 0 || ftruncate(fd, size) != 0 {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    static func checkSpace() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let free, free < 1_048_576 || (free < size && !FileManager.default.fileExists(atPath: url.path)) {
            throw CocoaError(.fileWriteOutOfSpace)
        }
    }

    static func release() {
        queue.sync { try? FileManager.default.removeItem(at: url) }
    }
}
