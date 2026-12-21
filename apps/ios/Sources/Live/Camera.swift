import AVFoundation
import VideoToolbox

/// Where live video comes from: the camera, or a moving test picture in the simulator and in tests.
protocol FrameSource: AnyObject {
    /// Delivers upright pictures in the shape 3:4, ten a second, until `stop`.
    func start(_ receive: @escaping (CVPixelBuffer) -> Void)
    func stop()
    func flip()
}

final class Camera: NSObject, FrameSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "live-camera")
    private var session: AVCaptureSession?
    private var receive: ((CVPixelBuffer) -> Void)?
    private var position = AVCaptureDevice.Position.front
    private var next = CMTime.zero
    private let step = CMTime(value: 1, timescale: CMTimeScale(VideoEncoder.fps))

    func start(_ receive: @escaping (CVPixelBuffer) -> Void) { queue.async { self.receive = receive; self.configure() } }
    func stop() { queue.async { self.receive = nil; self.session?.stopRunning(); self.session = nil } }
    func flip() { queue.async { self.position = self.position == .front ? .back : .front; if self.receive != nil { self.configure() } } }

    private func configure() {
        session?.stopRunning()
        session = nil
        next = .zero
        let s = AVCaptureSession(), out = AVCaptureVideoDataOutput()
        s.automaticallyConfiguresApplicationAudioSession = false // the sound is ours
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device), s.canAddInput(input), s.canAddOutput(out) else { return }
        s.beginConfiguration()
        if s.canSetSessionPreset(.vga640x480) { s.sessionPreset = .vga640x480 }
        s.addInput(input)
        s.addOutput(out)
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        out.setSampleBufferDelegate(self, queue: queue)
        if let c = out.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        s.commitConfiguration()
        s.startRunning()
        session = s
    }
    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        let t = b.presentationTimeStamp
        guard t >= next, let image = b.imageBuffer else { return }
        next = max(next + step, t)
        receive?(image)
    }
}

/// A ball that circles over slowly moving stripes.
final class TestPicture: FrameSource {
    private var timer: DispatchSourceTimer?
    private var n = 0
    func flip() {}
    func stop() { timer?.cancel(); timer = nil }
    func start(_ receive: @escaping (CVPixelBuffer) -> Void) {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        t.schedule(deadline: .now(), repeating: 1 / Double(VideoEncoder.fps))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            Self.draw(self.n).map(receive)
            self.n += 1
        }
        t.resume()
        timer = t
    }
    static func draw(_ n: Int) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        let w = VideoEncoder.width, h = VideoEncoder.height
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &out)
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(out), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(out),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        #if targetEnvironment(simulator)
        if UserDefaults.standard.string(forKey: "gallery") == "festival" {
            DemoPeers.poster(in: c)
            return out
        }
        #endif
        for i in -1...8 {
            c.setFillColor(i % 2 == 0 ? CGColor(red: 0.06, green: 0.42, blue: 0.45, alpha: 1) : CGColor(red: 0.12, green: 0.5, blue: 0.52, alpha: 1))
            c.fill(CGRect(x: 0, y: CGFloat(i * 40 + n % 80) - 40, width: CGFloat(w), height: 40))
        }
        let a = Double(n) * 0.12, p = CGPoint(x: 120 + 70 * cos(a), y: 160 + 100 * sin(a))
        c.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.3, alpha: 1))
        c.fillEllipse(in: CGRect(x: p.x - 34, y: p.y - 34, width: 68, height: 68))
        return out
    }
}

extension CGImage {
    static func from(_ b: CVPixelBuffer) -> CGImage? {
        var i: CGImage?
        VTCreateCGImageFromCVPixelBuffer(b, options: nil, imageOut: &i)
        return i
    }
}
