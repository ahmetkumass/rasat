// The camera: any video device macOS offers (USB webcam, built-in, Continuity Camera, action
// cameras in webcam mode). Keeps the newest frame in memory and saves it as a JPEG on request.

import AVFoundation
import CoreImage

final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    /// Called on the main thread when a camera is plugged in or removed.
    var onDevicesChanged: (() -> Void)?

    private let configQueue = DispatchQueue(label: "camera.config")
    private let frameQueue = DispatchQueue(label: "camera.frames")
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var lastFrame: Date?
    private var currentDevice: AVCaptureDevice?
    private var lastReconnect = Date.distantPast
    private let ciContext = CIContext()

    var deviceName: String? { lock.lock(); defer { lock.unlock() }; return currentDevice?.localizedName }
    var deviceID: String? { lock.lock(); defer { lock.unlock() }; return currentDevice?.uniqueID }
    var frameAge: TimeInterval? { lock.lock(); defer { lock.unlock() }; return lastFrame.map { -$0.timeIntervalSinceNow } }
    var secondsSinceReconnect: TimeInterval { lock.lock(); defer { lock.unlock() }; return -lastReconnect.timeIntervalSinceNow }
    var frameSize: String {
        lock.lock(); defer { lock.unlock() }
        guard let pb = latest else { return "" }
        return "\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))"
    }
    /// A camera is open and frames are arriving.
    var isReady: Bool { deviceName != nil && (frameAge ?? 99) < 3 }

    static func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
    }

    /// The camera picked in the window if it is connected; otherwise an external camera, since
    /// that is the one pointed at the bench; otherwise whatever there is.
    static func preferred() -> AVCaptureDevice? {
        let all = devices()
        if let id = Settings.cameraID, let picked = all.first(where: { $0.uniqueID == id }) { return picked }
        return all.first { $0.deviceType == .external } ?? all.first
    }

    func start() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let dev = note.object as? AVCaptureDevice, dev.hasMediaType(.video) else { return }
            if self.deviceName == nil || dev.uniqueID == Settings.cameraID { self.reconnect() }
            self.onDevicesChanged?()
        }
        nc.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let gone = note.object as? AVCaptureDevice else { return }
            if gone.uniqueID == self.deviceID { self.reconnect() }
            self.onDevicesChanged?()
        }
        reconnect()
    }

    /// Largest landscape format up to 1920 wide. Left to itself the session can pick a portrait
    /// format on some cameras, with the picture small in the middle.
    private func landscapeFormat(_ d: AVCaptureDevice) -> AVCaptureDevice.Format? {
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
        return d.formats
            .filter { dims($0).width > dims($0).height && dims($0).width <= 1920 }
            .max { Int(dims($0).width) * Int(dims($0).height) < Int(dims($1).width) * Int(dims($1).height) }
    }

    /// Drop the current input and open the preferred camera. Also used when frames stop and when
    /// another camera is picked.
    func reconnect() {
        lock.lock(); lastReconnect = Date(); latest = nil; lastFrame = nil; lock.unlock()
        configQueue.async { [self] in
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            var device: AVCaptureDevice?
            if let dev = Camera.preferred(), let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) {
                session.addInput(input)
                device = dev
            }
            if session.outputs.isEmpty {
                let out = AVCaptureVideoDataOutput()
                out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                out.alwaysDiscardsLateVideoFrames = true
                out.setSampleBufferDelegate(self, queue: frameQueue)
                if session.canAddOutput(out) { session.addOutput(out) }
            }
            session.commitConfiguration()
            lock.lock(); currentDevice = device; lock.unlock()
            guard let dev = device else { return }
            if !session.isRunning { session.startRunning() }
            // Set after startRunning: on macOS the session picks its own format when it starts.
            if let fmt = landscapeFormat(dev), dev.activeFormat != fmt, (try? dev.lockForConfiguration()) != nil {
                dev.activeFormat = fmt
                dev.unlockForConfiguration()
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock(); latest = pb; lastFrame = Date(); lock.unlock()
    }

    /// Save the newest frame as a JPEG named by date and time. Nil when there is no fresh frame.
    func saveSnapshot(in dir: URL) -> URL? {
        lock.lock(); let pb = latest; let t = lastFrame; let dev = currentDevice; lock.unlock()
        guard dev != nil, let pb, let t, -t.timeIntervalSinceNow < 3 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = f.string(from: Date())
        var url = dir.appendingPathComponent(stamp + ".jpg")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(stamp + "_\(n).jpg"); n += 1
        }
        // Write to a .part file first, so the plugin never sees a half-written JPEG.
        let part = url.appendingPathExtension("part")
        do {
            try ciContext.writeJPEGRepresentation(of: CIImage(cvPixelBuffer: pb), to: part,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.85])
            try FileManager.default.moveItem(at: part, to: url)
            return url
        } catch {
            try? FileManager.default.removeItem(at: part)
            return nil
        }
    }
}
