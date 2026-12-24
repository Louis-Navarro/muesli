import AVFoundation

enum Echo {
    static let filename = "microphone-clean.caf"
    private static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                              channels: 1, interleaved: true)!

    static func prepare(in folder: URL) throws -> URL {
        let raw = folder.appendingPathComponent("microphone.caf")
        let reference = folder.appendingPathComponent("system.caf")
        let clean = folder.appendingPathComponent(filename)
        let files = FileManager.default
        for url in [raw, reference, clean] {
            guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path else {
                throw TranscriptionError.Audio
            }
        }
        func open(_ url: URL) throws -> AVAudioFile {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
            guard file.processingFormat == format, file.length > 0 else { throw TranscriptionError.Audio }
            return file
        }
        let mic = try open(raw)
        let system = try open(reference)
        guard mic.length == system.length else { throw TranscriptionError.Audio }
        if let cached = try? open(clean), cached.length == mic.length,
           let date = try clean.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           try [raw, reference].allSatisfy({
               try ($0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantFuture) <= date
           }) {
            return clean
        }

        // Publish only a closed, complete track. A failed job leaves both sources intact.
        let temporary = folder.appendingPathComponent(".\(UUID()).caf")
        defer { try? files.removeItem(at: temporary) }
        try autoreleasepool {
            let output = try AVAudioFile(forWriting: temporary, settings: format.settings,
                                         commonFormat: .pcmFormatInt16, interleaved: true)
            try process(mic: mic, system: system, output: output)
        }
        guard try open(temporary).length == mic.length else { throw TranscriptionError.Audio }
        if files.fileExists(atPath: clean.path) {
            _ = try files.replaceItemAt(clean, withItemAt: temporary)
        } else {
            try files.moveItem(at: temporary, to: clean)
        }
        return clean
    }

    private static func process(mic: AVAudioFile, system: AVAudioFile, output: AVAudioFile) throws {
        let canceller = EchoCanceller()
        // One second per call, with room for the delayed samples flushed on the last call.
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000),
              let samples = buffer.int16ChannelData?[0] else { throw TranscriptionError.Audio }
        func read(_ file: AVAudioFile, count: AVAudioFrameCount) throws -> Data {
            // AVAudioFile can return a partial read before EOF, even for uncompressed CAF.
            var data = Data(capacity: Int(count) * 2)
            var needed = count
            while needed > 0 {
                try file.read(into: buffer, frameCount: needed)
                guard buffer.frameLength > 0 else { throw TranscriptionError.Audio }
                data.append(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
                needed -= buffer.frameLength
            }
            return data
        }
        var remaining = mic.length
        while remaining > 0 {
            try Task.checkCancellation()
            try autoreleasepool {
                let count = AVAudioFrameCount(min(remaining, 48_000))
                remaining -= Int64(count)
                let data = try canceller.process(mic: read(mic, count: count), system: read(system, count: count),
                                                 last: remaining == 0)
                guard data.count <= Int(buffer.frameCapacity) * 2, data.count.isMultiple(of: 2)
                else { throw TranscriptionError.Audio }
                buffer.frameLength = AVAudioFrameCount(data.count / 2)
                data.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: data.count))
                try output.write(from: buffer)
            }
        }
    }
}
