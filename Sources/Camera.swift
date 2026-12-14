import AVFoundation
import Vision

struct Reading {
    let sample: Sample?
    let message: String
    let time = ProcessInfo.processInfo.systemUptime

    init(_ message: String, _ sample: Sample? = nil) {
        self.message = message
        self.sample = sample
    }
}

final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static func devices() -> [AVCaptureDevice] {
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera],
                                                       mediaType: .video, position: .unspecified).devices
        func rank(_ device: AVCaptureDevice) -> Int {
            if device.localizedName.localizedCaseInsensitiveContains("C930e") { return 0 }
            return device.transportType == 0x75736220 ? 1 : 2 // USB
        }
        return devices.sorted { rank($0) < rank($1) }
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "camera.frames", qos: .userInitiated)
    private let request = VNDetectFaceLandmarksRequest()
    private var tracker = CenterFaceTracker()
    var receive: ((Reading, Double) -> Void)?

    func start(_ device: AVCaptureDevice, use720p: Bool) {
        queue.async {
            do {
                let input = try AVCaptureDeviceInput(device: device)
                let output = AVCaptureVideoDataOutput()
                guard self.session.canAddInput(input) else { return self.deliver(Reading("无法连接摄像头")) }
                self.session.addInput(input)
                let preset: AVCaptureSession.Preset = use720p ? .hd1280x720 : .hd1920x1080
                if self.session.canSetSessionPreset(preset) {
                    self.session.sessionPreset = preset
                } else {
                    self.session.sessionPreset = .high
                }
                guard self.session.canAddOutput(output) else { return self.deliver(Reading("无法读取视频")) }
                self.session.addOutput(output)
                output.alwaysDiscardsLateVideoFrames = true
                var settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                if use720p && device.formats.contains(where: {
                    $0.formatDescription.dimensions.width == 1280 && $0.formatDescription.dimensions.height == 720
                }) {
                    settings[kCVPixelBufferWidthKey as String] = 1280
                    settings[kCVPixelBufferHeightKey as String] = 720
                }
                output.videoSettings = settings
                output.setSampleBufferDelegate(self, queue: self.queue)
                if let c = output.connection(with: .video), c.isVideoMirroringSupported {
                    c.automaticallyAdjustsVideoMirroring = false
                    c.isVideoMirrored = false
                }
                self.request.revision = VNDetectFaceLandmarksRequestRevision3
                self.request.constellation = .constellation76Points
                self.session.startRunning()
                guard self.session.isRunning else { return self.deliver(Reading("摄像头启动失败，请检查是否被占用")) }
                // macOS 启动采集时可能覆盖初始格式，运行后再一起提交格式和帧时长。
                self.session.beginConfiguration()
                defer { self.session.commitConfiguration() }
                // 选择设备实际报告的 30 帧时长，避免把 29.97 等近似值硬写成 1/30。
                if let format = device.formats.first(where: { format in
                    let description = format.formatDescription
                    return description.dimensions.width == (use720p ? 1280 : 1920)
                        && description.dimensions.height == (use720p ? 720 : 1080)
                        && CMFormatDescriptionGetMediaSubType(description) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                        && format.videoSupportedFrameRateRanges.contains { abs($0.maxFrameRate - 30) < 0.1 }
                }), let rate = format.videoSupportedFrameRateRanges.first(where: { abs($0.maxFrameRate - 30) < 0.1 }),
                   (try? device.lockForConfiguration()) != nil {
                    defer { device.unlockForConfiguration() }
                    device.activeFormat = format
                    device.activeVideoMinFrameDuration = rate.minFrameDuration
                    device.activeVideoMaxFrameDuration = rate.minFrameDuration
                }
            } catch {
                self.deliver(Reading(error.localizedDescription))
            }
        }
    }

    func stop() {
        receive = nil
        queue.async { self.session.stopRunning() }
    }

    private func deliver(_ reading: Reading, cost: Double = 0) {
        DispatchQueue.main.async { [weak self] in self?.receive?(reading, cost) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        let start = ProcessInfo.processInfo.systemUptime
        let reading = analyze(image)
        deliver(reading, cost: reading.time - start)
    }

    private func analyze(_ image: CVPixelBuffer) -> Reading {
        do {
            try VNImageRequestHandler(cvPixelBuffer: image, orientation: .up).perform([request])
            let faces = request.results ?? []
            let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
            // 缺少关键部位的检测结果不参与锁定，以免背景误检占住中央位置。
            var candidates: [(box: CGRect, reading: Reading)] = []
            var failure: Reading?
            for face in faces {
                guard let landmarks = face.landmarks else { continue }
                let reading = measure(landmarks, width: width, height: height)
                if reading.sample != nil { candidates.append((face.boundingBox, reading)) }
                else { failure = reading }
            }
            guard let index = tracker.select(candidates.map(\.box), at: ProcessInfo.processInfo.systemUptime) else {
                if faces.count == 1, let failure { return failure }
                let hint = faces.count > 1 ? "等待确认中央人脸" : "请将脸对准画面中央"
                return Reading("\(hint) · \(width) × \(height)")
            }
            return candidates[index].reading
        } catch {
            return Reading("人脸检测失败，请重新打开摄像头")
        }
    }

    private func measure(_ face: VNFaceLandmarks2D, width: Int, height: Int) -> Reading {
        func points(_ region: VNFaceLandmarkRegion2D?) -> [Vec] {
            region?.pointsInImage(imageSize: CGSize(width: width, height: height)).map { Vec($0.x, $0.y) } ?? []
        }
        let left = points(face.leftEye), right = points(face.rightEye)
        let nose = points(face.nose)
        guard left.count >= 4, right.count >= 4, !nose.isEmpty else { return Reading("请露出双眼和鼻子") }
        let a = left.reduce(.zero, +) / Double(left.count)
        let b = right.reduce(.zero, +) / Double(right.count)
        let span = (a - b).length
        guard span >= 36 else { return Reading("请靠近摄像头一些") }
        let u = (a.x > b.x ? a - b : b - a) / span
        let v = Vec(-u.y, u.x)
        func dot(_ p: Vec, _ q: Vec) -> Double { p.x * q.x + p.y * q.y }
        let head = -(nose.reduce(.zero, +) / Double(nose.count))
        // 用鼻梁相对眼角和下颌轮廓的偏移估计朝向，消除平移、尺度和侧倾的影响。
        let jaw = points(face.faceContour)
        let bridge = points(face.noseCrest)
        guard jaw.count >= 8, let tip = bridge.min(by: { dot($0, v) < dot($1, v) }) else {
            return Reading("请保持面部轮廓完整")
        }
        let center = (a + b) / 2
        let sides = (jaw.first! + jaw.last!) / 2
        let chin = jaw.reduce(.zero, +) / Double(jaw.count)
        var pose: [Double] = []
        for reference in [center, sides, chin] {
            let relative = (tip - reference) / span
            pose += [dot(relative, u) * 5, dot(relative, v) * 8]
        }
        return Reading("已锁定中央人脸 · \(width) × \(height)", Sample(features: pose, nose: head, span: span))
    }
}
