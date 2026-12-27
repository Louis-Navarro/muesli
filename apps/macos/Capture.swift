import AVFoundation
import ScreenCaptureKit

func hostTime() -> Double {
    CMClockGetTime(CMClockGetHostTimeClock()).seconds
}

func authorize(microphone: () async -> Bool, system: () async throws -> SCDisplay) async throws -> SCDisplay {
    guard await microphone() else { throw CaptureFailure.microphone }
    return try await system()
}

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "dev.ltnj.muesli.capture", autoreleaseFrequency: .workItem)
    private let session = AVCaptureSession()
    private var stream: SCStream?
    private var tracks: Tracks?
    private var failure: Error?
    private var active = false
    private let interrupted: () -> Void

    init(interrupted: @escaping () -> Void) {
        self.interrupted = interrupted
    }

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    func start(root: URL) async throws -> (URL, Double) {
        let display = try await authorize {
            await AVCaptureDevice.requestAccess(for: .audio)
        } system: {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let display = content.displays.first else { throw CaptureFailure.system }
                return display
            } catch { throw CaptureFailure.system }
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(Tracks.format.sampleRate)
        config.channelCount = 1
        let source = SCStream(filter: filter, configuration: config, delegate: self)
        try source.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await onQueue { [self] in
            if session.inputs.isEmpty {
                guard let device = AVCaptureDevice.default(for: .audio) else { throw CaptureFailure.microphone }
                let input = try AVCaptureDeviceInput(device: device)
                let output = AVCaptureAudioDataOutput()
                output.audioSettings = Tracks.format.settings
                output.setSampleBufferDelegate(self, queue: queue)
                guard session.canAddInput(input) else { throw CaptureFailure.microphone }
                session.addInput(input)
                guard session.canAddOutput(output) else { throw CaptureFailure.microphone }
                session.addOutput(output)
                for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(micFailed), name: name, object: session)
                }
            }
            stream = source
            session.startRunning()
            guard session.isRunning else { throw CaptureFailure.microphone }
        }
        try await source.startCapture()
        return try await onQueue { [self] in
            if let failure { throw failure }
            let files = try tracks ?? Tracks(root: root)
            tracks = files
            let now = hostTime()
            files.begin(at: now)
            active = true
            return (files.folder, now)
        }
    }

    func halt(final: Bool) async throws -> Double {
        let (source, end) = try await onQueue { [self] in
            let end = hostTime()
            active = false
            let source = stream
            stream = nil
            do { try tracks?.pause(at: end) } catch { failure = error }
            session.stopRunning()
            return (source, end)
        }
        var stopError: Error?
        do { try await source?.stopCapture() } catch { stopError = error }
        return try await onQueue { [self, stopError] in
            defer { if final || failure != nil || stopError != nil { tracks = nil } }
            if let failure { throw failure }
            if let stopError { throw stopError }
            if final { try tracks?.verify() }
            return end
        }
    }

    private func fail(_ error: Error) {
        guard stream != nil, failure == nil else { return }
        failure = error
        active = false
        interrupted()
    }

    @objc private func micFailed(_ notification: Notification) {
        queue.async { self.fail(CaptureFailure.microphone) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if self.stream === stream { self.fail(error) } }
    }

    private func write(_ sample: CMSampleBuffer, microphone: Bool, clock: CMClock?) {
        guard active else { return }
        guard let clock else { return fail(CaptureFailure.audio) }
        let time = CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock())
        do { try tracks?.append(sample, microphone: microphone, at: time.seconds, now: hostTime()) }
        catch { fail(error) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard self.stream === stream, type == .audio else { return }
        write(sample, microphone: false, clock: stream.synchronizationClock)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        write(sample, microphone: true, clock: session.synchronizationClock)
    }
}
