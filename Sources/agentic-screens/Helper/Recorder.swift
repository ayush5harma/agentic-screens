import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Records the virtual display into an H.264 .mp4 with ScreenCaptureKit and
/// AVAssetWriter, at a low frame rate. Frames come only when the screen
/// changes, so the movie has a variable frame rate; the last frame is
/// repeated at `finish` so the movie lasts until `down`.
///
/// Measured on macOS 27.3: removing ANY display (another session's `down`)
/// stops every running SCStream with -3805 ("application connection being
/// interrupted"), and the writer fed from it can fail (-16341) at the same
/// moment. So the stream is restarted when it stops, every frame is copied
/// into a buffer the encoder owns, and a failed writer is replaced by a new
/// segment file; `finish` joins the segments at their wall-clock offsets.
/// Each segment is fragmented every 2 s, so a failed writer, or a helper
/// killed mid-run, leaves files that still play up to their last fragment.
///
/// Every piece of mutable state lives on `queue` (the sample handler's
/// queue too); other threads read it through `stats`.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Stats {
        var running = false
        var paused = false
        var frames = 0
        var failure: String?
    }

    private struct Segment {
        let url: URL
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        var start: CMTime = .invalid
        var last: CMTime = .invalid
    }

    static let noScreenRecording = "no Screen Recording grant (System Settings > Privacy & Security > Screen & System Audio Recording)"
    private static let maxSegments = 20

    let displayID: CGDirectDisplayID
    let fps: Int
    let url: URL
    private let width: Int
    private let height: Int
    private let queue = DispatchQueue(label: "recorder")
    private let onQueueKey = DispatchSpecificKey<Bool>()

    /// `queue.sync`, or inline when already on `queue` (a delegate callback
    /// may arrive there), so it can never deadlock.
    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        DispatchQueue.getSpecific(key: onQueueKey) == true ? try body() : try queue.sync(execute: body)
    }

    // Confined to `queue`.
    private var stats = Stats()
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var display: SCDisplay?
    private var segment: Segment?
    private var finished: [Segment] = []
    private var lastBuffer: CVPixelBuffer?
    private var drops: [String: Int] = [:]

    init(displayID: CGDirectDisplayID, size: CGSize, fps: Int, url: URL) {
        self.displayID = displayID
        self.fps = fps
        self.url = url
        width = Int(size.width) & ~1
        height = Int(size.height) & ~1
        super.init()
        queue.setSpecific(key: onQueueKey, value: true)
    }

    var snapshot: Stats { sync { stats } }

    func start(completion: @escaping (String?) -> Void) {
        // Asked without prompting: ScreenCaptureKit itself would put a
        // permission dialog in front of the owner.
        guard CGPreflightScreenCaptureAccess() else {
            sync { stats.failure = Self.noScreenRecording }
            return completion(Self.noScreenRecording)
        }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw RecorderError.message("ScreenCaptureKit does not list display \(displayID)")
                }
                try sync {
                    self.display = display
                    filter = SCContentFilter(display: display, excludingWindows: [])
                    segment = try makeSegment(index: 1)
                    stats.running = true
                }
                try await startStream()
                completion(nil)
            } catch {
                let msg = Self.describe(error)
                sync {
                    stats.running = false
                    stats.failure = msg
                }
                completion(msg)
            }
        }
    }

    /// Starts a stream on the current filter and installs it, unless the
    /// recording was finished meanwhile.
    private func startStream() async throws {
        guard let f = sync({ stats.running ? filter : nil }) else { return }
        let s = SCStream(filter: f, configuration: configuration(), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        let keep = sync { () -> Bool in
            guard stats.running else { return false }
            stream = s
            return true
        }
        if !keep { try? await s.stopCapture() }
    }

    private func configuration() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = width
        c.height = height
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.showsCursor = true
        c.queueDepth = 5
        c.scalesToFit = true
        c.preservesAspectRatio = true
        c.backgroundColor = CGColor.black
        return c
    }

    private func makeSegment(index: Int) throws -> Segment {
        let u = url.deletingLastPathComponent().appendingPathComponent("recording.part\(index).mp4")
        try? FileManager.default.removeItem(at: u)
        let w = try AVAssetWriter(outputURL: u, fileType: .mp4)
        // Short fragments: a writer that fails (it does when a display comes
        // or goes) keeps everything up to its last fragment.
        w.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_500_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 10,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        i.expectsMediaDataInRealTime = true
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])
        guard w.canAdd(i) else { throw RecorderError.message("AVAssetWriter refused the video input") }
        w.add(i)
        guard w.startWriting() else { throw RecorderError.message("AVAssetWriter would not start: \(w.error.map(Self.describe) ?? "unknown")") }
        return Segment(url: u, writer: w, input: i, adaptor: a)
    }

    // MARK: SCStreamOutput and SCStreamDelegate (called on `queue`, or for
    // the delegate on SCK's own queue)

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let pixels = sample.imageBuffer, Self.isComplete(sample),
              stats.running, !stats.paused else { return }
        append(pixels, at: sample.presentationTimeStamp, copy: true)
    }

    /// A stopped stream is restarted while the recording runs.
    func stream(_ stopped: SCStream, didStopWithError error: any Error) {
        let why = Self.describe(error)
        log("capture stopped: \(why)")
        let current = sync { () -> Bool in
            guard stats.running, stream === stopped else { return false }
            stream = nil
            return true
        }
        guard current else { return }
        Task {
            for attempt in 1...10 {
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 300_000_000)
                guard sync({ stats.running && stream == nil }) else { return }
                do {
                    try await startStream()
                    log("capture restarted (attempt \(attempt))")
                    return
                } catch {
                    log("capture restart \(attempt) failed: \(Self.describe(error))")
                }
            }
            queue.async { if self.stats.running { self.stats.failure = "capture stopped: \(why)" } }
        }
    }

    /// On `queue`. With `copy`, the frame goes into a buffer from the
    /// writer's pool first; that pool exists only once the session has
    /// started, so the session starts before the copy.
    private func append(_ source: CVPixelBuffer, at time: CMTime, copy: Bool) {
        guard var seg = segment else { return }
        if seg.writer.status == .failed {
            log("segment \(seg.url.lastPathComponent) failed: \(seg.writer.error.map(Self.describe) ?? "no error"); starting a new one")
            if seg.start.isValid { finished.append(seg) } else { try? FileManager.default.removeItem(at: seg.url) }
            let index = finished.count + 1
            guard index <= Self.maxSegments, let next = try? makeSegment(index: index) else {
                stats.failure = "the movie writer kept failing"
                segment = nil
                return
            }
            seg = next
        }
        defer { segment = seg }
        guard seg.writer.status == .writing else { drops["writer \(seg.writer.status.rawValue)", default: 0] += 1; return }
        guard seg.input.isReadyForMoreMediaData else { drops["input busy", default: 0] += 1; return }
        guard !seg.last.isValid || time > seg.last else { drops["out of order", default: 0] += 1; return }
        if !seg.start.isValid {
            seg.writer.startSession(atSourceTime: time)
            seg.start = time
        }
        guard let frame = copy ? copyBuffer(source, pool: seg.adaptor.pixelBufferPool) : source else { drops["copy", default: 0] += 1; return }
        if seg.adaptor.append(frame, withPresentationTime: time) {
            stats.frames += 1
            lastBuffer = frame
            seg.last = time
        }
    }

    /// The frame in a buffer from the writer's own pool, so the encoder never
    /// holds a ScreenCaptureKit surface the stream may take back. On `queue`.
    private func copyBuffer(_ src: CVPixelBuffer, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        guard let pool, CVPixelBufferGetWidth(src) == width, CVPixelBufferGetHeight(src) == height,
              CVPixelBufferGetPixelFormatType(src) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let dst = out else { return nil }
        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        for plane in 0..<CVPixelBufferGetPlaneCount(src) {
            guard let s = CVPixelBufferGetBaseAddressOfPlane(src, plane), let d = CVPixelBufferGetBaseAddressOfPlane(dst, plane) else { return nil }
            let sRow = CVPixelBufferGetBytesPerRowOfPlane(src, plane), dRow = CVPixelBufferGetBytesPerRowOfPlane(dst, plane)
            let rows = CVPixelBufferGetHeightOfPlane(src, plane), n = min(sRow, dRow)
            for r in 0..<rows { memcpy(d + r * dRow, s + r * sRow, n) }
        }
        CVBufferPropagateAttachments(src, dst)
        return dst
    }

    /// A black frame (video-range Y 16, Cb/Cr 128). On `queue`.
    private func blackFrame() -> CVPixelBuffer? {
        guard let pool = segment?.adaptor.pixelBufferPool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let pb = out else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        for (plane, value) in [(0, UInt8(16)), (1, UInt8(128))] {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, plane) else { return nil }
            memset(base, Int32(value), CVPixelBufferGetBytesPerRowOfPlane(pb, plane) * CVPixelBufferGetHeightOfPlane(pb, plane))
        }
        return pb
    }

    private static func isComplete(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    // MARK: while the owner holds the window

    /// Privacy default: nothing is recorded while the owner holds the window.
    /// The movie shows black for the gap (the timeline says why).
    func pause() {
        queue.async {
            guard self.stats.running, !self.stats.paused else { return }
            if let black = self.blackFrame() {
                self.append(black, at: CMClockGetTime(CMClockGetHostTimeClock()), copy: false)
            }
            self.stats.paused = true
        }
    }

    func resume() {
        queue.async { self.stats.paused = false }
    }

    /// AGENTIC_SCREENS_RECORD_ATTACHED=1: record the agent window wherever it
    /// is (never the owner's display around it) instead of pausing.
    func follow(windowID: CGWindowID) {
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
                  let window = content.windows.first(where: { $0.windowID == windowID }) else { return }
            let f = SCContentFilter(desktopIndependentWindow: window)
            let s = sync { () -> SCStream? in
                filter = f
                return stream
            }
            try? await s?.updateContentFilter(f)
        }
    }

    func followDisplay() {
        Task {
            let (f, s) = sync { () -> (SCContentFilter?, SCStream?) in
                guard let display else { return (nil, nil) }
                filter = SCContentFilter(display: display, excludingWindows: [])
                return (filter, stream)
            }
            if let f { try? await s?.updateContentFilter(f) }
        }
    }

    // MARK: finishing

    /// Stop capturing, close the segments and join them into `url`. Calls
    /// back on the main queue with an error message, or nil when `url` holds
    /// a finished movie. Call once.
    func finish(completion: @escaping (String?) -> Void) {
        let done = { (msg: String?) in DispatchQueue.main.async { completion(msg) } }
        let (wasRunning, s) = sync { () -> (Bool, SCStream?) in
            let r = stats.running
            stats.running = false
            let s = stream
            stream = nil
            return (r, s)
        }
        guard wasRunning else { return done(snapshot.failure ?? "the recording never started") }
        Task {
            try? await s?.stopCapture()
            let segments: [Segment] = await withCheckedContinuation { cont in
                queue.async { self.closeSegments { cont.resume(returning: $0) } }
            }
            done(await join(segments))
        }
    }

    /// On `queue`: finish the current segment and hand every playable one
    /// on. The last picture is held until now, so the movie lasts as long as
    /// the session; if the current writer has already failed (a display came
    /// or went), its fragments are kept and the hold goes into a short tail
    /// segment of its own.
    private func closeSegments(_ done: @escaping ([Segment]) -> Void) {
        if !drops.isEmpty { log("frames dropped: \(drops)") }
        var segs = finished
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        guard var seg = segment else { return done(segs) }
        segment = nil
        if seg.start.isValid, seg.writer.status == .writing {
            if let last = lastBuffer, end > seg.last, seg.input.isReadyForMoreMediaData,
               seg.adaptor.append(last, withPresentationTime: end) {
                seg.last = end
            }
            seg.input.markAsFinished()
            seg.writer.endSession(atSourceTime: seg.last)
            let closed = seg
            seg.writer.finishWriting {
                if closed.writer.status != .completed {
                    self.log("segment \(closed.url.lastPathComponent) did not finish (\(closed.writer.error.map(Self.describe) ?? "no error")); keeping its fragments")
                }
                done(segs + [closed])
            }
            return
        }
        if seg.start.isValid {
            log("segment \(seg.url.lastPathComponent) had failed (\(seg.writer.error.map(Self.describe) ?? "no error")); keeping its fragments")
            segs.append(seg)
        } else {
            seg.writer.cancelWriting()
            try? FileManager.default.removeItem(at: seg.url)
        }
        guard let last = lastBuffer, let from = segs.last?.last, from.isValid, end > from,
              var tail = try? makeSegment(index: segs.count + 1) else { return done(segs) }
        tail.writer.startSession(atSourceTime: from)
        tail.start = from
        _ = tail.adaptor.append(last, withPresentationTime: from)
        _ = tail.adaptor.append(last, withPresentationTime: end)
        tail.last = end
        tail.input.markAsFinished()
        tail.writer.endSession(atSourceTime: end)
        let closedTail = tail
        tail.writer.finishWriting { done(segs + (closedTail.writer.status == .completed ? [closedTail] : [])) }
    }

    /// One segment is renamed into place; several are laid out at their
    /// wall-clock offsets (the gaps stay, so timeline offsets still match)
    /// and exported without re-encoding.
    private func join(_ segments: [Segment]) async -> String? {
        let playable = segments.filter { $0.start.isValid && FileManager.default.fileExists(atPath: $0.url.path) }
        guard let first = playable.first else { return snapshot.failure ?? "no frame was ever captured" }
        try? FileManager.default.removeItem(at: url)
        if playable.count == 1 {
            guard rename(first.url.path, url.path) == 0 else { return "could not rename \(first.url.lastPathComponent)" }
            return nil
        }
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return "could not build the composition"
        }
        var cursor = CMTime.zero
        for seg in playable {
            let asset = AVURLAsset(url: seg.url)
            guard let source = try? await asset.loadTracks(withMediaType: .video).first,
                  let range = try? await source.load(.timeRange), range.duration > .zero else { continue }
            let at = max(cursor, seg.start - first.start)
            do {
                try track.insertTimeRange(range, of: source, at: at)
                cursor = at + range.duration
            } catch {
                log("could not add \(seg.url.lastPathComponent): \(Self.describe(error))")
            }
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            return "could not export the joined movie"
        }
        do {
            if #available(macOS 15, *) {
                try await export.export(to: url, as: .mp4)
            } else {
                // Xcode 16.0's SDK has no `export(to:as:)` below macOS 15.
                export.outputURL = url
                export.outputFileType = .mp4
                await export.export()
                guard export.status == .completed else {
                    throw export.error ?? RecorderError.message("export ended with status \(export.status.rawValue)")
                }
            }
        } catch {
            return "joining \(playable.count) segments failed: \(Self.describe(error)); the segments stay in the session directory"
        }
        playable.forEach { try? FileManager.default.removeItem(at: $0.url) }
        log("joined \(playable.count) segments")
        return nil
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("\(ISO8601DateFormatter().string(from: Date())) recorder: \(message)\n".utf8))
    }

    static func describe(_ error: any Error) -> String {
        if case RecorderError.message(let m) = error { return m }
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.userDeclined.rawValue {
            return "Screen Recording is not allowed (System Settings > Privacy & Security > Screen & System Audio Recording)"
        }
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return "\(ns.localizedDescription) (\(ns.domain) \(ns.code); underlying \(under.domain) \(under.code))"
        }
        return "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
    }
}

enum RecorderError: Error {
    case message(String)
}
