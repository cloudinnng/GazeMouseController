import SwiftUI
import AVFoundation

private final class CalibrationWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
    }

    var persistentID: String {
        guard let id = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return "display-\(displayID)"
        }
        return CFUUIDCreateString(nil, id) as String
    }
}

extension DisplayLayout {
    static func current() -> DisplayLayout {
        DisplayLayout(NSScreen.screens.compactMap { screen in
            let id = screen.displayID
            guard CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return nil }
            return Display(id: screen.persistentID, bounds: CGDisplayBounds(id), rotation: CGDisplayRotation(id))
        })
    }
}

final class Controller: ObservableObject {
    @Published var devices = Camera.devices()
    @Published private(set) var desktop = DisplayLayout.current()
    @Published private(set) var selectedID: String?
    @Published var deviceID = ""
    @Published var camera: Camera?
    @Published var message = "正在准备摄像头"
    @Published var showVideo = false
    @Published var denied = false
    @Published var ready = false
    @Published var running = false
    @Published var use720p = false
    @Published var performance = ""
    @Published private(set) var profile: CalibrationProfile?
    var report: String { profile?.report ?? "" }
    @Published var status = "等待校准"
    @Published var calibration: Calibration?

    private var overlay: NSWindow?
    private(set) var layout = DisplayLayout([])
    private var calibrationStart = 0.0
    private let profiles = CalibrationStore()
    private var profileKey: CalibrationKey? {
        guard !deviceID.isEmpty, !layout.displays.isEmpty else { return nil }
        return CalibrationKey(camera: deviceID, displays: layout.displays, use720p: use720p)
    }

    private var names: [String: String] = [:]

    func name(of display: Display) -> String {
        names[display.id] ?? "显示器"
    }

    func screen(for display: Display) -> NSScreen? {
        NSScreen.screens.first { CGDisplayBounds($0.displayID) == display.bounds && $0.persistentID == display.id }
    }

    private var statsStart = 0.0
    private var statsCount = 0
    private var statsCost = 0.0
    private var motion = Motion()
    private var autoStartPending = false
    private var lastFrame = 0.0
    private var lastGood = 0.0
    private var watchdog: Timer?
    private var pointerMonitors: [Any] = []
    private var lastMoveCount: UInt32 = 0
    private var moveCount: UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: .mouseMoved)
    }

    init() {
        deviceID = devices.first(where: { $0.transportType == 0x75736220 })?.uniqueID ?? ""
        let prefs = UserDefaults.standard
        if let id = prefs.string(forKey: "camera"), devices.contains(where: { $0.uniqueID == id }) {
            deviceID = id
        }
        selectedID = prefs.string(forKey: "targetDisplay")
        use720p = prefs.bool(forKey: "use720p")
        reset()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshDisplays),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.camera != nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - self.lastFrame > 3 {
                // 暂时断流不清除校准，也不改变用户的启动或暂停选择。
                self.ready = false
                self.statsStart = 0
                self.performance = ""
                self.message = "等待视频恢复，请检查摄像头连接"
                if self.running { self.status = "等待视频恢复" }
            }
        }
    }

    func saveSettings() {
        let prefs = UserDefaults.standard
        prefs.set(deviceID, forKey: "camera")
        prefs.set(selectedID, forKey: "targetDisplay")
        prefs.set(use720p, forKey: "use720p")
    }

    func selectDisplay(_ id: String?) {
        selectedID = id
        reset()
    }

    @objc private func refreshDisplays() {
        let updated = DisplayLayout.current()
        guard updated != desktop else { return }
        desktop = updated
        reset()
        status = profile == nil ? "布局已变更，请校准" : "布局已变更，已载入校准"
    }

    func reset() {
        cancelCalibration()
        names.removeAll()
        for display in desktop.displays { names[display.id] = screen(for: display)?.localizedName }
        if let selected = desktop.displays.first(where: { $0.id == selectedID }) {
            layout = DisplayLayout([selected])
        } else {
            selectedID = nil
            layout = desktop
        }
        profile = profileKey.flatMap(profiles.load)
        pause(profile == nil ? "等待校准" : "已载入校准")
    }

    func closeCamera() {
        reset()
        camera?.stop()
        camera = nil
        ready = false
        lastGood = 0
        statsStart = 0
        performance = ""
        showVideo = false
        message = "摄像头已关闭"
    }

    func openCamera(autoStart: Bool = false) {
        closeCamera()
        devices = Camera.devices()
        guard !devices.isEmpty else { message = "未发现摄像头，请连接后重试"; return }
        if !devices.contains(where: { $0.uniqueID == deviceID }) {
            deviceID = ""
            message = "未找到指定摄像头，请手动选择相机"
            return
        }
        // 只在应用启动时等待首次人脸锁定。暂停或重置配置会取消等待。
        autoStartPending = autoStart && profile != nil
        denied = false
        message = "请允许访问摄像头"
        AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self else { return }
                guard allowed else {
                    self.autoStartPending = false
                    self.denied = true
                    self.message = "请在系统设置中允许摄像头访问"
                    return
                }
                guard let device = self.devices.first(where: { $0.uniqueID == self.deviceID }) else { return }
                let camera = Camera()
                self.camera = camera
                self.message = "正在连接摄像头"
                self.lastFrame = ProcessInfo.processInfo.systemUptime + 4
                camera.receive = { [weak self] reading, cost in
                    self?.receive(reading, cost: cost)
                }
                camera.start(device, use720p: self.use720p)
            }
        }
    }

    func beginCalibration() {
        guard ready, calibration == nil, profileKey != nil else { return }
        pause("正在校准")
        showTargets(Calibration(layout: layout))
    }

    private func showTargets(_ state: Calibration) {
        guard let screen = screen(for: state.display) else {
            cancelCalibration()
            refreshDisplays()
            return
        }
        overlay?.orderOut(nil)
        calibration = state
        // 自动采样换屏时，留出寻找新圆点和转头的时间。
        let delay = state.screenIndex > 0 ? 2.0 : 0
        calibrationStart = ProcessInfo.processInfo.systemUptime + delay
        // 窗口使用 AppKit 坐标，指针定位使用左上角为原点的全局坐标。
        let panel = CalibrationWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.setFrame(screen.frame, display: true)
        panel.contentView = NSHostingView(rootView: TargetView(controller: self))
        overlay = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func finish(_ completed: Calibration) {
        var state = completed
        switch state.finishScreen() {
        case .nextScreen:
            showTargets(state)
        case .insufficientRange:
            cancelCalibration()
            status = "头部方向变化不足，请尝试左右转头、抬头和低头"
        case .ambiguousScreens:
            cancelCalibration()
            status = "无法区分屏幕，请朝各屏圆点转头并重新校准"
        case .complete(let result):
            cancelCalibration()
            guard let key = profileKey, state.layout == layout else { return }
            do {
                try profiles.save(result, for: key)
                saveSettings()
                profile = result
                status = "校准已保存"
            } catch {
                status = "校准保存失败，请检查本机存储空间"
            }
        }
    }

    func cancelCalibration() {
        overlay?.orderOut(nil)
        overlay = nil
        calibration = nil
        status = profile == nil ? "等待校准" : "已暂停"
    }

    func pause(_ reason: String = "已暂停") {
        autoStartPending = false
        running = false
        pointerMonitors.forEach { NSEvent.removeMonitor($0) }
        pointerMonitors.removeAll()
        status = reason
    }

    private func takeOver() {
        guard running else { return }
        motion.takeOver(at: ProcessInfo.processInfo.systemUptime)
        if status != motion.status { status = motion.status }
    }

    private func observePointer() {
        lastMoveCount = moveCount
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp,
            .scrollWheel, .magnify, .rotate, .swipe
        ]
        let handle: (NSEvent) -> Void = { [weak self] event in
            if event.type == .mouseMoved && event.deltaX == 0 && event.deltaY == 0 { return }
            self?.takeOver()
        }
        // 分别处理其他应用和本窗口中的移动，原样传递事件。
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle) {
            pointerMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            handle(event)
            return event
        }) {
            pointerMonitors.append(local)
        }
    }

    func toggle() {
        if running { pause() } else { startTracking() }
    }

    private func startTracking() {
        guard !running, calibration == nil, profile != nil, ready else { return }
        autoStartPending = false
        motion = Motion()
        running = true
        observePointer()
        status = "等待头部"
    }

    private func receive(_ frame: Reading, cost: Double) {
        guard ProcessInfo.processInfo.systemUptime - frame.time < 0.12 else { return }
        if statsStart == 0 {
            statsStart = frame.time
            statsCost = 0
            statsCount = 0
        } else {
            statsCount += 1
            statsCost += cost
            let elapsed = frame.time - statsStart
            if elapsed >= 1 {
                performance = String(format: "处理 %.1f 帧/秒  ·  每帧分析 %.1f 毫秒",
                                     Double(statsCount) / elapsed, statsCost * 1000 / Double(statsCount))
                statsStart = 0
            }
        }
        lastFrame = frame.time
        if frame.sample != nil { lastGood = frame.time }
        let available = lastGood > 0 && frame.time - lastGood < Motion.trackingGap
        if available != ready { ready = available }
        if message != frame.message { message = frame.message }
        if var state = calibration {
            guard frame.time >= calibrationStart else { return }
            if state.add(frame.sample, at: frame.time) { finish(state) }
            else { calibration = state }
            return
        }
        if autoStartPending && ready { startTracking() }
        guard running, let profile, let location = CGEvent(source: nil)?.location else { return }
        let initialCount = moveCount
        if initialCount != lastMoveCount {
            lastMoveCount = initialCount
            takeOver()
            return
        }
        // 直接交给定位逻辑核对相邻帧，避免先做滑动中值再等一次确认。
        let input = frame.sample
        let target = input.flatMap { layout.predict($0, maps: profile.maps) }
        let destination = motion.step(sample: input, target: target, time: frame.time,
                                      cursor: Vec(location.x, location.y),
                                      pressed: NSEvent.pressedMouseButtons != 0, layout: layout)
        if status != motion.status { status = motion.status }
        guard let destination else { return }
        let point = CGPoint(x: destination.x, y: destination.y)
        // 计算期间可能已有硬件输入，主线程尚未收到通知。写入前再核对一次。
        let count = moveCount
        guard count == lastMoveCount, NSEvent.pressedMouseButtons == 0 else {
            lastMoveCount = count
            takeOver()
            return
        }
        guard CGWarpMouseCursorPosition(point) == .success else {
            pause("系统未能移动指针")
            return
        }
        // 定位后立即交还鼠标和触控板。
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
