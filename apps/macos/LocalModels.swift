import CryptoKit
import SwiftUI

struct LocalModel: Identifiable, Hashable {
    let id: String
    let slug: String
    let revision: String
    let bytes: Int64
    let digest: String

    static let all = [
        LocalModel(id: "Whisper", slug: "whisper-base",
                   revision: "42fcd2077de47c36d779309e0e91b76ec620f56d", bytes: 84_962_880,
                   digest: "81c069428bc8a24551a8169cf31cf09bcfd9d4cf50389ae281323c9aa9648c81"),
        LocalModel(id: "Parakeet Ultra", slug: "parakeet-ultra",
                   revision: "a1539be1b849ea7463b88343e5277b373d0c4ea9", bytes: 740_363_168,
                   digest: "007a59761e9258779f189df396b50d12b83bb5b79e66df4b955c230d2f2a0a59"),
        LocalModel(id: "Cohere Transcribe 2 nano", slug: "cohere-transcribe-2.0-nano",
                   revision: "e964315c3683c5c767418452ccce0819f455ac11", bytes: 527_797_280,
                   digest: "2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89")
    ]

    var title: String { id.replacingOccurrences(of: " nano", with: " Nano") }
    var filename: String { "\(slug)-Q8_0.gguf" }
    var source: URL { URL(string: "https://huggingface.co/handy-computer/\(slug)-gguf")! }
    func file(in home: URL) -> URL { home.appendingPathComponent("Models/\(filename)") }
    static let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Muesli", isDirectory: true)

    func verify(_ url: URL) throws {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        guard try reader.seekToEnd() == bytes else { throw URLError(.cannotDecodeRawData) }
        try reader.seek(toOffset: 0)
        var hash = SHA256()
        while let block = try reader.read(upToCount: 1 << 20) {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest
        else { throw URLError(.cannotDecodeRawData) }
    }

    func install(at destination: URL, progress: Progress? = nil) async throws {
        let url = source.appendingPathComponent("resolve/\(revision)/\(filename)")
        let session = URLSession(configuration: .ephemeral, delegate: DownloadProgress(progress), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (temp, response) = try await session.download(from: url)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        try verify(temp)
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: destination)
        }
    }
}

private final class DownloadProgress: NSObject, URLSessionTaskDelegate {
    let progress: Progress?

    init(_ progress: Progress?) { self.progress = progress }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let progress else { return }
        progress.addChild(task.progress, withPendingUnitCount: progress.totalUnitCount)
    }
}

@MainActor
final class ModelDownloads: ObservableObject {
    @Published var installed: Set<LocalModel>
    @Published var downloading: LocalModel?
    @Published private(set) var removing: LocalModel?
    @Published var failure: String?
    private(set) var progress = Progress()
    private var task: Task<Void, Never>?
    private let home: URL

    init(home: URL = LocalModel.home) {
        self.home = home
        installed = Set(LocalModel.all.filter { FileManager.default.fileExists(atPath: $0.file(in: home).path) })
    }

    func download(_ model: LocalModel) {
        guard downloading == nil, !installed.contains(model), removing != model else { return }
        failure = nil
        progress = Progress(totalUnitCount: model.bytes)
        downloading = model
        task = Task {
            defer { downloading = nil; task = nil }
            do {
                try await model.install(at: model.file(in: home), progress: progress)
                installed.insert(model)
            } catch {
                if !Task.isCancelled {
                    failure = "Couldn’t download or verify \(model.title). Check your connection and free space, then retry."
                }
            }
        }
    }

    func uninstall(_ model: LocalModel) async {
        guard installed.contains(model), removing == nil, downloading != model else { return }
        failure = nil
        removing = model
        defer { removing = nil }
        let file = model.file(in: home)
        do {
            try await Task.detached {
                // A model uninstall must never recursively remove a directory.
                do {
                    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard info.isRegularFile == true || info.isSymbolicLink == true else {
                        throw CocoaError(.fileWriteInvalidFileName)
                    }
                    try FileManager.default.removeItem(at: file)
                } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {}
            }.value
            installed.remove(model)
        } catch {
            failure = "Couldn’t uninstall \(model.title). Check file permissions and try again."
        }
    }

    func cancel() { task?.cancel() }
}
