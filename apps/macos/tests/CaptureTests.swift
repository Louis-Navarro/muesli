import AVFoundation

@main
struct CaptureTests {
    static func packet(_ value: Float, rate: Int32 = 48_000) throws -> CMSampleBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
        pcm.frameLength = 480
        pcm.floatChannelData![0].initialize(repeating: value, count: 480)
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate),
                                        presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = 4
        let result = CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false,
                                          makeDataReadyCallback: nil, refcon: nil,
                                          formatDescription: format.formatDescription,
                                          sampleCount: 480, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                          sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        precondition(result == noErr)
        try sample!.setDataBuffer(fromAudioBufferList: pcm.audioBufferList)
        return sample!
    }

    static func peakMemory() -> Int {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        return usage.ru_maxrss
    }

    static func main() async throws {
        do {
            _ = try await authorize(microphone: { false }, system: { fatalError("requested system audio") })
            fatalError("allowed denied microphone")
        } catch CaptureFailure.microphone {}
        do {
            _ = try await authorize(microphone: { true }, system: { throw CaptureFailure.system })
            fatalError("allowed denied system audio")
        } catch CaptureFailure.system {}

        let root = URL(fileURLWithPath: "target/capture-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let mic = try packet(0.5)
        let system = try packet(-0.5)
        let count = CommandLine.arguments.contains("--long") ? 720_000 : 100
        let folder = try autoreleasepool {
            let tracks = try Tracks(root: root)
            tracks.begin(at: 1)
            try tracks.append(mic, microphone: true, at: 1, now: 1)
            do {
                try tracks.verify()
                fatalError("allowed missing track")
            } catch CaptureFailure.missing {}
            try tracks.append(system, microphone: false, at: 1.005, now: 1.015)
            try tracks.pause(at: 1.02)
            try tracks.append(mic, microphone: true, at: 4, now: 4)
            tracks.begin(at: 10)
            var baseline = 0
            for i in 0..<count {
                if i == 50 { baseline = peakMemory() }
                try autoreleasepool {
                    let t = 10 + Double(i) / 100
                    try tracks.append(mic, microphone: true, at: t, now: t)
                    try tracks.append(system, microphone: false, at: t, now: t)
                }
            }
            try tracks.pause(at: 10 + Double(count) / 100)
            try tracks.verify()
            let peak = peakMemory()
            print("Two tracks: \(count / 100)s; peak RSS \(peak) bytes; growth after warmup \(peak - baseline) bytes")
            precondition(peak - baseline < 32 * 1024 * 1024)
            return tracks.folder
        }
        let next = try autoreleasepool {
            let tracks = try Tracks(root: root)
            tracks.begin(at: 0)
            try tracks.append(packet(0.25, rate: 24_000), microphone: true, at: 0, now: 0.02)
            try tracks.pause(at: 0.02)
            return tracks.folder
        }
        precondition(folder != next)
        let converted = try AVAudioFile(forReading: next.appendingPathComponent("microphone.caf"))
        let convertedPCM = AVAudioPCMBuffer(pcmFormat: Tracks.format, frameCapacity: 960)!
        try converted.read(into: convertedPCM)
        precondition(convertedPCM.frameLength == 960 && abs(convertedPCM.floatChannelData![0][800] - 0.25) < 0.001)
        for name in ["microphone", "system"] {
            let file = try AVAudioFile(forReading: folder.appendingPathComponent("\(name).caf"))
            precondition(file.length == 960 + count * 480)
            let buffer = AVAudioPCMBuffer(pcmFormat: Tracks.format, frameCapacity: 1440)!
            try file.read(into: buffer)
            let samples = buffer.floatChannelData![0]
            let offset = name == "system" ? 240 : 0
            let value: Float = name == "system" ? -0.5 : 0.5
            for i in 0..<1440 {
                let expected: Float = (offset..<(offset + 480)).contains(i) || i >= 960 ? value : 0
                precondition(abs(samples[i] - expected) < 0.001)
            }
        }
    }
}
