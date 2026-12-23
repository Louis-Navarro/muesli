import AVFoundation

enum CaptureFailure: LocalizedError {
    case microphone, system, audio, missing(String)

    var errorDescription: String? {
        switch self {
        case .microphone:
            return "Check your input device and allow Muesli in System Settings → Privacy & Security → Microphone."
        case .system:
            return "Allow Muesli in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Muesli."
        case .audio:
            return "Audio was interrupted or its format changed. Check your devices and available disk space."
        case .missing(let source):
            return "No samples received from \(source). Check permissions and audio devices."
        }
    }
}

// Both capture outputs share a serial queue. Some devices deliver native PCM
// even when the requested format is mono 48 kHz.
private final class PCMInput {
    private var converter: AVAudioConverter?

    func decode(_ sample: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        guard let description = sample.formatDescription,
              var stream = description.audioStreamBasicDescription,
              stream.mFormatID == kAudioFormatLinearPCM,
              (8_000...192_000).contains(stream.mSampleRate),
              (1...8).contains(stream.mChannelsPerFrame),
              (1...Int(stream.mSampleRate)).contains(sample.numSamples),
              let format = AVAudioFormat(streamDescription: &stream),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples))
        else { throw CaptureFailure.audio }
        pcm.frameLength = pcm.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                           into: pcm.mutableAudioBufferList) == noErr
        else { throw CaptureFailure.audio }
        if format == Tracks.format { return pcm }
        if converter?.inputFormat != format {
            converter = AVAudioConverter(from: format, to: Tracks.format)
            converter?.primeMethod = .none
        }
        let capacity = ceil(Double(sample.numSamples) * Tracks.format.sampleRate / format.sampleRate)
        guard let converter,
              let output = AVAudioPCMBuffer(pcmFormat: Tracks.format, frameCapacity: AVAudioFrameCount(capacity))
        else { throw CaptureFailure.audio }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            if sent { flag.pointee = .noDataNow; return nil }
            sent = true
            flag.pointee = .haveData
            return pcm
        }
        if let error { throw error }
        guard status != .error else { throw CaptureFailure.audio }
        return output
    }

    func reset() { converter?.reset() }
}

final class Tracks {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let folder: URL
    private let mic: AVAudioFile
    private let system: AVAudioFile
    private let micInput = PCMInput()
    private let systemInput = PCMInput()
    private let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
    private var start: Double?
    private var base: Int64 = 0
    private var receivedMic = false
    private var receivedSystem = false

    init(root: URL) throws {
        folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let settings = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.format.sampleRate,
                                     channels: 1, interleaved: true)!.settings
        mic = try AVAudioFile(forWriting: folder.appendingPathComponent("microphone.caf"), settings: settings)
        system = try AVAudioFile(forWriting: folder.appendingPathComponent("system.caf"), settings: settings)
        silence.floatChannelData![0].initialize(repeating: 0, count: Int(silence.frameCapacity))
    }

    func begin(at time: Double) {
        start = time
    }

    private func pad(_ file: AVAudioFile, to frame: Int64) throws {
        while file.framePosition < frame {
            silence.frameLength = AVAudioFrameCount(min(frame - file.framePosition, Int64(silence.frameCapacity)))
            try file.write(from: silence)
        }
    }

    func append(_ sample: CMSampleBuffer, microphone: Bool, at time: Double, now: Double) throws {
        guard let start else { return }
        guard time.isFinite, time <= now + 1 else { throw CaptureFailure.audio }
        guard time >= start - 1 else { return }
        let file = microphone ? mic : system
        let pcm = try (microphone ? micInput : systemInput).decode(sample)
        // Anchor every packet to host time, trimming overlaps and filling late starts or gaps.
        let frame = base + Int64(((time - start) * Self.format.sampleRate).rounded())
        let skip = max(0, file.framePosition - frame)
        guard skip < pcm.frameLength else { return }
        if skip > 0 {
            let samples = pcm.floatChannelData![0]
            pcm.frameLength -= AVAudioFrameCount(skip)
            memmove(samples, samples + Int(skip), Int(pcm.frameLength) * MemoryLayout<Float>.size)
        }
        try pad(file, to: frame)
        try file.write(from: pcm)
        if microphone { receivedMic = true } else { receivedSystem = true }
    }

    func pause(at time: Double) throws {
        guard let start else { return }
        self.start = nil
        micInput.reset()
        systemInput.reset()
        base += Int64(((time - start) * Self.format.sampleRate).rounded())
        base = max(base, mic.framePosition, system.framePosition)
        try pad(mic, to: base)
        try pad(system, to: base)
    }

    func verify() throws {
        guard receivedMic else { throw CaptureFailure.missing("the microphone") }
        guard receivedSystem else { throw CaptureFailure.missing("system audio") }
    }
}
