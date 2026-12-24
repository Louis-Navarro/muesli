import AVFoundation

// ExtAudioFile decodes and resamples incrementally, including the final partial chunk.
private final class TrackReader {
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private let file: ExtAudioFileRef

    init(_ url: URL) throws {
        var handle: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &handle) == noErr, let handle else {
            throw TranscriptionError.Audio
        }
        file = handle
        var format = Self.format.streamDescription.pointee
        guard ExtAudioFileSetProperty(handle, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout.size(ofValue: format)), &format) == noErr
        else { throw TranscriptionError.Audio }
    }

    deinit { ExtAudioFileDispose(file) }

    func read() throws -> Data {
        var frames: UInt32 = 20 * 16_000
        var data = Data(count: Int(frames) * 4)
        try data.withUnsafeMutableBytes { raw in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            guard ExtAudioFileRead(file, &frames, &buffers) == noErr else { throw TranscriptionError.Audio }
        }
        data.count = Int(frames) * 4
        return data
    }
}

// Serialize jobs so a second meeting never loads a second model concurrently.
actor TranscriptionWorker {
    enum CleanupError: Error { case failed }

    func run(folder: URL, model: LocalModel, home: URL) throws {
        let cleaned: URL
        do { cleaned = try Echo.prepare(in: folder) } catch { throw CleanupError.failed }
        let file = home.appendingPathComponent("Models/\(model.filename)")
        do { try model.verify(file) } catch { throw TranscriptionError.Model }
        let mic = try TrackReader(cleaned)
        let system = try TrackReader(folder.appendingPathComponent("system.caf"))
        let engine = try LocalTranscriber(path: file.path)
        while try autoreleasepool(invoking: {
            let a = try mic.read(), b = try system.read()
            if a.isEmpty && b.isEmpty { return false }
            try engine.append(mic: a, system: b)
            return true
        }) {}
        let text = try engine.save(database: home.appendingPathComponent("meetings.sqlite").path,
                                   recording: folder.lastPathComponent, model: model.filename)
        try text.write(to: folder.appendingPathComponent("Transcript.txt"), atomically: true, encoding: .utf8)
    }
}
