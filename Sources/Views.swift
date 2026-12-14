import SwiftUI
import AVFoundation

private let accent = Color(red: 0.03, green: 0.54, blue: 0.48)

struct TargetView: View {
    @ObservedObject var controller: Controller
    var body: some View {
        GeometryReader { area in
            if let state = controller.calibration {
                let p = Calibration.points[state.index]
                ZStack {
                    Color(white: 0.16)
                    VStack(spacing: 8) {
                        // 低分辨率屏幕上，顶部中央的圆点要避开提示文字。
                        if area.size.height < 960 && p.y < 0.2 && p.x == 0.5 {
                            Spacer().frame(height: area.size.height * 0.1 + 8)
                        }
                        let stage = state.index < 9 ? "校准    \(state.index + 1) / 9" : "验证    \(state.index - 8) / 4"
                        let screen = controller.name(of: state.display)
                        Text("\(screen)    ·    屏幕 \(state.screenIndex + 1) / \(state.layout.displays.count)    ·    " + stage)
                            .font(.headline.monospacedDigit())
                        Text(controller.ready ? "脸转向圆点并稳住，等待圆环填满" : controller.message)
                        Spacer()
                        Button("取消校准") { controller.cancelCalibration() }
                            .buttonStyle(.borderedProminent).controlSize(.large).tint(accent)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.trailing, area.size.width * 0.18)
                    }.foregroundStyle(.white).padding(24)
                    ZStack {
                        Circle().stroke(.white.opacity(0.24), lineWidth: 4)
                        Circle().trim(from: 0, to: state.progress)
                            .stroke(Color.cyan, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Circle().fill(.white).frame(width: 14, height: 14)
                        Circle().fill(.black).frame(width: 5, height: 5)
                    }.frame(width: 46, height: 46)
                        .position(x: p.x * area.size.width, y: p.y * area.size.height)
                }
            }
        }.ignoresSafeArea()
    }
}

private final class VideoSurface: NSView {
    let preview = AVCaptureVideoPreviewLayer()
    let guide = CAShapeLayer()
    override func layout() {
        super.layout()
        preview.frame = bounds
        // 使用预览层的实际裁切比例，对齐相机画面中的中央区域。
        let rect = preview.layerRectConverted(fromMetadataOutputRect: CenterFaceTracker.region)
        guide.frame = preview.bounds
        guide.path = CGPath(ellipseIn: rect, transform: nil)
    }
}

private struct Preview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> VideoSurface {
        let view = VideoSurface()
        view.wantsLayer = true
        view.preview.videoGravity = .resizeAspectFill
        view.layer?.addSublayer(view.preview)
        view.guide.fillColor = nil
        view.guide.strokeColor = NSColor.white.withAlphaComponent(0.8).cgColor
        view.guide.lineDashPattern = [4, 3]
        view.preview.addSublayer(view.guide)
        return view
    }
    func updateNSView(_ view: VideoSurface, context: Context) {
        guard view.preview.session !== session else { return }
        view.preview.session = session
        if let c = view.preview.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
    }
}

private struct LayoutPreview: View {
    @ObservedObject var c: Controller

    var body: some View {
        let desktop = c.desktop
        let bounds = desktop.bounds
        let scale = min(192 / bounds.width, 64 / bounds.height)
        HStack(spacing: 18) {
            ZStack {
                ForEach(desktop.displays.indices, id: \.self) { i in
                    let screen = desktop.displays[i]
                    let active = c.layout.displays.contains(screen)
                    let width = max(1, screen.bounds.width * scale - 2)
                    let height = max(1, screen.bounds.height * scale - 2)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(active ? accent : Color.secondary.opacity(0.4))
                        .frame(width: width, height: height)
                        .overlay {
                            Text("\(i + 1)").font(.headline).foregroundStyle(.white)
                                .minimumScaleFactor(0.4).lineLimit(1)
                        }
                        .overlay(alignment: .top) {
                            if i == 0 {
                                Capsule().fill(.white).frame(width: width * 0.6, height: 2).padding(.top, 3)
                            }
                        }
                        .offset(x: (screen.bounds.midX - bounds.midX) * scale,
                                y: (screen.bounds.midY - bounds.midY) * scale)
                }
            }.frame(width: 208, height: 76)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("系统排列").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(desktop.displays.indices, id: \.self) { i in
                            let screen = desktop.displays[i]
                            HStack {
                                Text("\(i + 1)").bold().foregroundStyle(c.layout.displays.contains(screen) ? accent : .secondary)
                                Text(c.name(of: screen)).lineLimit(1)
                                Text(verbatim: "\(Int(screen.bounds.width)) × \(Int(screen.bounds.height))")
                                Spacer()
                                Text(verbatim: i == 0 ? "主屏" : "原点 (\(Int(screen.bounds.minX)), \(Int(screen.bounds.minY)))")
                                    .foregroundStyle(.secondary)
                            }.font(.callout.monospacedDigit())
                        }
                    }
                }.frame(height: 48)
            }
        }.help("按系统设置等比显示。主屏左上角为原点，向右、向下为正。绿色表示头控范围。")
    }
}

struct Controls: View {
    @ObservedObject var c: Controller

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 36, height: 36).accessibilityHidden(true)
                Text("头控鼠标").font(.title.bold())
                Spacer()
                Circle().fill(c.running ? Color.green : Color.secondary).frame(width: 8, height: 8)
                Text(c.status).font(.headline)
            }
            HStack(spacing: 18) {
                ZStack {
                    Color.black.opacity(0.84)
                    if c.showVideo, let camera = c.camera {
                        Preview(session: camera.session)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: c.ready ? "face.dashed" : "video").font(.system(size: 32))
                            Text(c.camera == nil ? "摄像头未开启" : "预览已隐藏").font(.callout)
                        }.foregroundStyle(.white.opacity(0.8))
                    }
                }.frame(width: 208, height: 148).clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 10) {
                    Picker("相机", selection: Binding(get: { c.deviceID }, set: { c.deviceID = $0; c.openCamera() })) {
                        if c.deviceID.isEmpty { Text("请选择摄像头").tag("") }
                        ForEach(c.devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                    Picker("屏幕", selection: Binding(get: { c.selectedID }, set: c.selectDisplay)) {
                        Text("全部显示器（\(c.desktop.displays.count) 块）").tag(String?.none)
                        ForEach(c.desktop.displays.indices, id: \.self) { i in
                            let s = c.desktop.displays[i]
                            let name = c.name(of: s)
                            Text(verbatim: "\(i + 1) · \(name)  ·  \(Int(s.bounds.width)) × \(Int(s.bounds.height))").tag(Optional(s.id))
                        }
                    }
                    HStack {
                        Text(c.message).foregroundStyle(c.ready ? accent : .secondary).lineLimit(2)
                        Spacer()
                        Picker("分辨率", selection: Binding(get: { c.use720p }, set: {
                            c.use720p = $0
                            if c.camera != nil { c.openCamera() } else { c.reset() }
                        })) {
                            Text("1080p").tag(false)
                            Text("720p").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(c.running)
                            .help("切换后自动载入该分辨率的校准")
                    }
                    Text(c.performance.isEmpty ? "等待视频统计" : c.performance).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    HStack {
                        if c.denied {
                            Button("系统设置") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                            }
                        } else {
                            Button(c.showVideo ? "隐藏预览" : "显示预览") { c.showVideo.toggle() }.disabled(c.camera == nil)
                        }
                        Button(c.camera == nil ? "打开摄像头" : "关闭摄像头") {
                            if c.camera == nil { c.openCamera() } else { c.closeCamera() }
                        }
                    }
                }
            }
            if c.desktop.displays.count > 1 { LayoutPreview(c: c) }
            Divider()
            Text("转头时指针跟随，停稳后保持位置。使用鼠标或触控板可随时接管。")
                .foregroundStyle(.secondary)
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(c.report.isEmpty ? "共 \(c.layout.displays.count) 块屏幕，每屏 9 点校准、4 点验证" : "定位验证结果").font(.headline)
                    Text(c.report.isEmpty ? "脸依次转向圆点并稳住，等待自动采样" : c.report)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(c.report.isEmpty ? "开始校准" : "重新校准") { c.beginCalibration() }
                    .disabled(!c.ready || c.running || c.layout.displays.isEmpty).controlSize(.large)
                Button(c.running ? "暂停" : "启动头控") { c.toggle() }
                    .disabled(!c.running && (!c.ready || c.report.isEmpty))
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }.padding(14).background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            Text("视频仅在本机处理。校准按摄像头、屏幕布局和分辨率分别保存，重启后自动载入。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width: 680).tint(accent)
            .disabled(c.calibration != nil)
    }
}
