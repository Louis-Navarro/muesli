import AVFoundation

@main
struct TranscriptionTests {
    static func main() async throws {
        let fm = FileManager.default
        let target = URL(fileURLWithPath: "target", isDirectory: true)
        let home = target.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let folder = home.appendingPathComponent("Recordings/\(UUID())")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Models"), withIntermediateDirectories: true)
        let fixture = try AVAudioFile(forReading: target.appendingPathComponent("fixture.caf"))
        let speech = AVAudioPCMBuffer(pcmFormat: fixture.processingFormat, frameCapacity: UInt32(fixture.length))!
        try fixture.read(into: speech)
        let silence = AVAudioPCMBuffer(pcmFormat: fixture.processingFormat, frameCapacity: 20 * 48_000)!
        silence.frameLength = silence.frameCapacity
        silence.floatChannelData![0].initialize(repeating: 0, count: Int(silence.frameLength))
        for name in ["microphone", "system"] {
            try autoreleasepool {
                let file = try AVAudioFile(forWriting: folder.appendingPathComponent("\(name).caf"),
                                           settings: fixture.fileFormat.settings)
                try file.write(from: name == "microphone" ? speech : silence)
                try file.write(from: name == "microphone" ? silence : speech)
            }
        }
        let worker = TranscriptionWorker()
        let models = LocalModel.all.filter { CommandLine.arguments.count == 1 || CommandLine.arguments.contains($0.slug) }
        precondition(!models.isEmpty)
        for model in models {
            let file = home.appendingPathComponent("Models/\(model.filename)")
            let cache = target.appendingPathComponent(model.filename)
            if !fm.fileExists(atPath: cache.path) { try await model.install(at: cache) }
            try Data("bad".utf8).write(to: file)
            do {
                try await worker.run(folder: folder, model: model, home: home)
                fatalError("accepted corrupt model")
            } catch TranscriptionError.Model {}
            try fm.removeItem(at: file)
            try fm.createSymbolicLink(at: file, withDestinationURL: cache)
            let start = Date()
            try await worker.run(folder: folder, model: model, home: home)
            let output = folder.appendingPathComponent("Transcript.txt")
            let text = try String(contentsOf: output, encoding: .utf8)
            precondition(text.contains("You:") && text.contains("[00:00:2") && text.contains("Others:"))
            precondition(text.localizedCaseInsensitiveContains("meeting"))
            print("\(model.title): two tracks and timestamps passed in \(Date().timeIntervalSince(start))s")
            try fm.removeItem(at: output)
        }
    }
}
