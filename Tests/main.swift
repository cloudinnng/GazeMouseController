import Foundation

let size = Vec(2560, 1440)
let mainDisplay = Display(id: "测试屏幕", bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), rotation: 0)
let single = DisplayLayout([mainDisplay])
func sample(_ target: Vec, _ nose: Vec = .zero) -> Sample {
    Sample(features: [target.y * 3 - 1, 2 - target.x * 4, target.x + target.y, target.x, target.y, target.x - target.y], nose: nose, span: 120)
}

var calibration = Calibration(layout: single)
var time = 0.0
for point in Calibration.points {
    let index = calibration.index
    for _ in 0..<50 {
        time += 0.05
        let done = calibration.add(sample(point), at: time)
        precondition(done == (calibration.index == 13))
        if calibration.index != index { break }
    }
    precondition(calibration.index == index + 1 && calibration.progress == 0)
}
guard case .complete(let result) = calibration.finishScreen() else { fatalError("校准失败") }
precondition(result.hits == 4 && result.error < 10)
let flat = HeadMap(HeadMap.targets.map { _ in sample(.zero) })
precondition(flat.predict(sample(.zero)) == Vec(0.5, 0.5))
print("通过：九点拟合、独立验证、无信号输入")

var partial = Calibration(layout: single)
for i in 0...20 { _ = partial.add(sample(.zero), at: Double(i) / 20) }
precondition(partial.index == 0 && partial.progress > 0)
let progress = partial.progress
_ = partial.add(nil, at: 1.1)
precondition(partial.progress == progress)
_ = partial.add(nil, at: 1.5)
precondition(partial.index == 0 && partial.progress == 0)
print("通过：短暂丢帧保留进度，识别中断后当前点重新采样")

var motion = Motion()
var moves = 0
var cursor = Vec(10, 20)
func frames(_ count: Int, _ target: Vec, nose: Vec = .zero, pressed: Bool = false) {
    for _ in 0..<count {
        time += 0.04
        if let next = motion.step(sample: sample(target, nose), target: PointerTarget(display: mainDisplay, local: target), time: time,
                                  cursor: cursor, pressed: pressed, layout: single) {
            precondition(!pressed)
            moves += 1
            cursor = next
        }
    }
}
let center = Vec(0.5, 0.5)
var fixed = Calibration(layout: single)
for i in 0..<500 {
    if fixed.add(sample(center), at: Double(i) / 20) { break }
}
precondition(fixed.index == 13)
guard case .insufficientRange = fixed.finishScreen() else { fatalError("错误接受固定头姿") }
print("通过：固定头姿无法区分方向")

func face(_ x: Double, _ y: Double = 0.5, width: Double = 0.14) -> CGRect {
    CGRect(x: x - width / 2, y: y - width, width: width, height: 2 * width)
}

var tracker = CenterFaceTracker()
let middle = face(0.52)
let side = face(0.86)
for i in 0...10 {
    precondition(tracker.select([side, face(0.5, 0.9), face(0.5, width: 0.03)], at: Double(i) * 0.05) == nil)
}
for i in 0...3 {
    precondition(tracker.select([side, middle, face(0.36)], at: 1 + Double(i) * 0.05) == nil)
}
precondition(tracker.select([side, middle, face(0.36)], at: 1.2) == 1)
precondition(tracker.select([middle, side], at: 1.24) == 0)
precondition(tracker.select([face(0.55), side], at: 1.28) == 0)
precondition(tracker.select([face(0.47), face(0.56)], at: 1.32) == 1)
precondition(tracker.select([face(0.53), face(0.56)], at: 1.36) == nil)
precondition(tracker.select([side], at: 1.4) == nil)
precondition(tracker.select([face(0.55, width: 0.09)], at: 1.44) == nil)
precondition(tracker.select([face(0.44)], at: 1.6) == nil)
precondition(tracker.select([middle], at: 1.7) == 0)
print("通过：忽略边缘和小脸、多人顺序变化、短暂遮挡、重叠和远近突变")

for i in 0...10 {
    precondition(tracker.select([face(0.44), face(0.56)], at: 3 + Double(i) * 0.05) == nil)
}
precondition(tracker.select([middle], at: 4) == nil)
precondition(tracker.select([middle], at: 4.05) == nil)
precondition(tracker.select([], at: 4.1) == nil)
precondition(tracker.select([middle], at: 4.5) == nil)
precondition(tracker.select([middle], at: 4.6) == nil)
precondition(tracker.select([middle], at: 4.7) == 0)
print("通过：居中程度接近时不选人、路过不接管、稳定后重新锁定")

let right = Vec(0.8, 0.25)
let turn = Vec(25, -12)
// 突然转头要过滤首帧尖峰。连续转动要在途中跟上，停稳后不能持续输出。
for rate in [20.0, 25.0, 30.0] {
    for length in 1...32 {
        var test = Motion()
        var position = center * size
        var updates: [Int] = []
        for i in -5...(length + 10) {
            let fraction = max(0, min(1, Double(i) / Double(length)))
            let target = center + (right - center) * fraction
            if let goal = test.step(sample: sample(target, turn * fraction), target: PointerTarget(display: mainDisplay, local: target),
                                    time: 10 + Double(i) / rate, cursor: position, pressed: false, layout: single) {
                precondition(goal.x > position.x && goal.y < position.y)
                updates.append(i)
                position = goal
            }
            if i >= 2 && length <= 12 {
                precondition((position - target * size).length < 1, "帧率 \(rate)，共 \(length) 帧，第 \(i) 帧，误差 \((position - target * size).length)")
            }
        }
        precondition(updates.first! >= 2 && updates.first! <= max(2, Int(ceil(Double(length) * 0.13))), "帧率 \(rate)，共 \(length) 帧，更新 \(updates)")
        precondition(updates.last! <= length + 1 && (position - right * size).length < 22, "帧率 \(rate)，共 \(length) 帧，更新 \(updates)，误差 \((position - right * size).length)")
    }
}
print("通过：20、25、30 帧/秒下各 32 种转头速度，快速转动第二帧跟上，停稳后锁定")

let start = cursor
frames(10, center)
for i in 0..<300 {
    let noise = sin(Double(i) * 0.8)
    frames(1, center + Vec(noise * 0.23, 0), nose: Vec(2 * noise, -noise))
}
frames(1, right, nose: turn)
frames(1, center)
frames(10, center, nose: turn)
frames(10, center)
precondition(cursor == start && moves == 0)
for i in 1...6 {
    let fraction = Double(i) / 6
    frames(1, center + (right - center) * fraction, nose: turn * fraction)
    precondition(moves == i - 1, "第 \(i) 帧，移动 \(moves) 次，位置 \(cursor)")
}
precondition(cursor == right * size)
let afterTurn = moves
frames(40, right + Vec(0.02, 0), nose: turn + Vec(1, 0))
precondition(moves == afterTurn)
frames(6, center)
precondition(moves == afterTurn + 1 && cursor == size / 2)
print("通过：抗抖动、排除尖峰和坐姿平移、转动中连续跟随、停稳后不晃动")

// 在候选落点即将生效时手动接管，原来的动作不能在停手后补执行。
frames(1, right, nose: turn)
let adjusted = cursor + Vec(1, 0)
cursor = adjusted
frames(60, right, nose: turn)
precondition(cursor == adjusted && moves == afterTurn + 1)
frames(1, center)
motion.takeOver(at: time)
frames(60, center)
precondition(cursor == adjusted && moves == afterTurn + 1)
frames(15, right, nose: turn, pressed: true)
frames(20, right, nose: turn)
precondition(cursor == adjusted && moves == afterTurn + 1)
frames(10, center)
precondition(cursor == adjusted && moves == afterTurn + 1)
frames(10, right, nose: turn)
precondition(cursor == right * size && moves == afterTurn + 2)
print("通过：微调、手动打断和拖动后不回弹，目标就在附近时不移动，重新转头才定位")

frames(1, center)
time += 0.04
precondition(motion.step(sample: nil, target: nil, time: time, cursor: cursor,
                         pressed: false, layout: single) == nil)
frames(20, center)
time += 5
frames(20, Vec(0.3, 0.7), nose: -turn)
precondition(moves == afterTurn + 2)
frames(8, Vec(1.1, -0.2), nose: turn)
precondition(cursor == Vec(2559, 0))
cursor = Vec(-350, 18)
frames(50, center)
frames(15, right, nose: turn)
precondition(cursor == Vec(-350, 18))
print("通过：识别中断和断流后不补跳、屏幕边界、手动跨屏")

motion = Motion()
cursor = center * size
frames(1, right, nose: turn)
frames(4, center)
let beforeTurn = moves
let smallTurn = center + Vec(0.04, 0)
frames(1, smallTurn, nose: Vec(4, 0))
precondition(moves == beforeTurn && cursor == center * size)
frames(1, smallTurn, nose: Vec(4, 0))
precondition(moves == beforeTurn + 1)
motion.takeOver(at: time)
frames(4, center)
precondition(moves == beforeTurn + 1)
frames(2, right, nose: turn)
precondition(moves == beforeTurn + 2 && cursor == right * size)
print("通过：首帧异常不反跳，小幅动作确认，停手后能快速响应下一次转头")

motion = Motion()
cursor = size / 2
frames(5, center)
let beforeSlow = moves
for i in 1...50 {
    let offset = Double(i)
    frames(1, center + Vec(0, offset * 0.008), nose: Vec(0, offset * 0.55))
    if i >= 9 { precondition(abs(cursor.y - 1440 * (0.5 + offset * 0.008)) < 45) }
}
precondition(moves > beforeSlow + 10)
let stopped = cursor
for i in 0..<300 {
    let noise = sin(Double(i) * 0.8)
    frames(1, Vec(0.5, 0.9) + Vec(noise * 0.015, -noise * 0.02), nose: Vec(noise, 27.5 - noise))
    precondition(cursor == stopped)
}
print("通过：缓慢低头能持续跟随，停下后连续 300 帧噪声不移动")

// 模拟水平转头时识别结果上下交替偏移，检查是否放大到指针上。
motion = Motion()
cursor = size / 2
frames(5, center)
var verticalTravel = 0.0
for i in 1...10 {
    let old = cursor
    let wobble = i.isMultiple(of: 2) ? 12.0 : -12.0
    frames(1, center + Vec(Double(i) * 70, wobble) / size, nose: Vec(Double(i) * 2.5, 0))
    if i >= 2 { precondition(cursor.x == 1280 + Double(i) * 70) }
    verticalTravel += abs(cursor.y - old.y)
}
precondition(verticalTravel < 50)
cursor += Vec(-3, 2)
let manual = cursor
frames(20, right, nose: turn)
precondition(cursor == manual)
print("通过：水平转头时减弱上下摆动，跟随中手动微调不回弹")

// 画面噪声较大时保持静止，随后快速转头仍要及时响应。
motion = Motion()
cursor = size / 2
frames(5, center)
let idle = moves
for i in 0..<300 {
    let noise = Vec(sin(Double(i) * 1.89), cos(Double(i) * 1.53)) * 2.5
    frames(1, center + noise * 20 / size, nose: noise)
}
precondition(moves == idle)
frames(2, right, nose: turn)
precondition(cursor == right * size)
print("通过：持续双轴噪声不触发，随后明显转头仍能跟上")

func key(camera: String = "测试相机", screen: String = "测试屏幕", hd: Bool = true) -> CalibrationKey {
    let display = Display(id: screen, bounds: mainDisplay.bounds, rotation: 0)
    return CalibrationKey(camera: camera, displays: [display], use720p: hd)
}

func profile(error: Double) -> CalibrationProfile {
    CalibrationProfile(maps: result.maps, error: error, hits: 2)
}

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--read" {
    let store = CalibrationStore(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
    let loaded = store.load(key())!
    let input = sample(Vec(0.4, 0.7))
    precondition(loaded.error == 52 && loaded.hits == 2)
    precondition(loaded.maps[0].predict(input) == result.maps[0].predict(input))
} else {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = CalibrationStore(directory: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = try store.file(for: key())
    // 相同设备配置的头控校准应继续使用同一文件。
    precondition(file.lastPathComponent == "3e53a826c8d75a9aa54e09fe4cb75cddb07fd34084930e3311a57e446ef0219d.json")
    try store.save(profile(error: 80), for: key())
    precondition(store.load(key(hd: false)) == nil)
    precondition(store.load(key(camera: "其他相机")) == nil)
    precondition(store.load(key(screen: "其他屏幕")) == nil)
    try store.save(profile(error: 52), for: key())
    do {
        try store.save(profile(error: .nan), for: key())
        preconditionFailure("异常校准不应写入")
    } catch CalibrationStore.StoreError.invalidProfile {}
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--read", folder.path]
    child.standardOutput = FileHandle.nullDevice
    try child.run()
    child.waitUntilExit()
    precondition(child.terminationStatus == 0)
    try store.save(profile(error: 38), for: key(hd: false))
    try Data("{}".utf8).write(to: file)
    precondition(store.load(key()) == nil && store.load(key(hd: false))?.error == 38)
    print("通过：头控校准路径、独立进程载入、预测一致、成功替换、异常保留、配置隔离")
}

// 复现主屏左侧、顶边向下错开 253 点的副屏，另加上方竖屏和右下方屏幕。
let left = Display(id: "左屏", bounds: CGRect(x: -1280, y: 253, width: 1280, height: 720), rotation: 0)
let above = Display(id: "上屏", bounds: CGRect(x: 240, y: -1920, width: 1080, height: 1920), rotation: 90)
let lower = Display(id: "下屏", bounds: CGRect(x: 1800, y: 1440, width: 1920, height: 1080), rotation: 0)
let dual = DisplayLayout([left, mainDisplay])
let desktop = DisplayLayout([lower, above, left, mainDisplay])
precondition(dual.displays == [mainDisplay, left])
precondition(dual.bounds == CGRect(x: -1280, y: 0, width: 3840, height: 1440))
precondition(DisplayLayout([mainDisplay, left, left]) == dual)
precondition(DisplayLayout([left, mainDisplay, above, lower]) == desktop)
precondition(!dual.contains(Vec(-1, 252)) && !dual.contains(Vec(-20, 973)))
precondition(dual.contains(Vec(-1280, 253)) && dual.contains(Vec(-0.5, 972.5)))
precondition(!DisplayLayout([]).contains(.zero))
precondition(PointerTarget(display: left, local: Vec(2, -1)).point == Vec(-1, 253))
precondition(PointerTarget(display: above, local: Vec(-1, 2)).point == Vec(240, -1))
print("通过：错位双屏、负坐标、镜像去重、竖屏、空白区和边缘")

func simulateCalibration(_ layout: DisplayLayout, identical: Bool = false) -> Calibration.Outcome {
    var state = Calibration(layout: layout)
    var t = 0.0
    for (i, screen) in layout.displays.enumerated() {
        precondition(state.screenIndex == i && state.display == screen && state.index == 0)
        for point in Calibration.points {
            let pose = identical ? point : (screen.origin + point * screen.size) / size
            let index = state.index
            for _ in 0..<50 {
                t += 0.04
                _ = state.add(sample(pose), at: t)
                if state.index != index { break }
            }
            precondition(state.index == index + 1)
        }
        let result = state.finishScreen()
        if case .nextScreen = result { continue }
        return result
    }
    fatalError("最后一屏未完成")
}

guard case .complete(let pair) = simulateCalibration(dual),
      case .complete(let group) = simulateCalibration(desktop),
      case .ambiguousScreens = simulateCalibration(dual, identical: true)
else { fatalError("多屏校准结果不符") }
precondition(pair.maps.count == 2 && pair.hits == 8 && group.maps.count == 4 && group.hits == 16)
precondition(dual.predict(sample(center), maps: group.maps) == nil)
for screen in desktop.displays {
    for local in Calibration.points {
        let expected = screen.origin + local * screen.size
        let prediction = desktop.predict(sample(expected / size), maps: group.maps)!
        precondition(prediction.display == screen && (prediction.point - expected).length < 30)
    }
}
print("通过：逐屏自动校准、跨屏验证、朝向重叠拒绝保存")

var tracking = Motion()
var position = size / 2
var jumpCount = 0
func observe(_ screen: Display, _ nose: Vec, count: Int = 6, pressed: Bool = false) {
    let expected = screen.origin + screen.size / 2
    let reading = sample(expected / size, nose)
    for _ in 0..<count {
        time += 0.04
        let target = desktop.predict(reading, maps: group.maps)
        if let goal = tracking.step(sample: reading, target: target, time: time, cursor: position,
                                    pressed: pressed, layout: desktop) {
            precondition(!pressed && screen.contains(goal) && (goal - expected).length < 1)
            position = goal
            jumpCount += 1
        }
    }
}
observe(mainDisplay, .zero)
observe(left, -turn)
observe(above, Vec(0, -30))
observe(lower, Vec(20, 40))
observe(mainDisplay, .zero)
precondition(jumpCount == 4 && position == size / 2)
observe(left, -turn, count: 1)
position = Vec(-120, 452)
observe(left, -turn)
observe(mainDisplay, .zero, pressed: true)
observe(mainDisplay, .zero)
precondition(jumpCount == 4 && position == Vec(-120, 452))
observe(above, Vec(0, -30))
precondition(jumpCount == 5)
print("通过：跨屏往返仅定位一次、手动跨屏接管、拖动后不回弹")

// 紧邻的两帧分别落在接缝两侧时，即使位置很近也不能直接确认。
var edge = Motion()
for i in 0..<10 {
    let first = i < 3
    let target = first ? PointerTarget(display: mainDisplay, local: center)
        : (i.isMultiple(of: 2) ? PointerTarget(display: left, local: Vec(1, 0.5))
                              : PointerTarget(display: mainDisplay, local: Vec(0, 613 / 1440)))
    let goal = edge.step(sample: sample(center, first ? .zero : turn), target: target, time: Double(i) * 0.04,
                         cursor: size / 2, pressed: false, layout: dual)
    precondition(goal == nil)
}
for i in 10..<30 {
    let onLeft = i < 12 || i.isMultiple(of: 2)
    let target = onLeft ? PointerTarget(display: left, local: Vec(0.85, 0.5))
                        : PointerTarget(display: mainDisplay, local: Vec(0.1, 0.5))
    let goal = edge.step(sample: sample(center, onLeft ? turn : .zero), target: target, time: Double(i) * 0.04,
                         cursor: i < 12 ? size / 2 : Vec(-192, 613), pressed: false, layout: dual)
    if i == 11 { precondition(goal == Vec(-192, 613)) }
    else { precondition(goal == nil) }
}
print("通过：接缝两侧交替预测不会误跳，跨屏跟随后不反跳")

do {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = CalibrationStore(directory: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    func layoutKey(_ layout: DisplayLayout) -> CalibrationKey {
        CalibrationKey(camera: "测试相机", displays: layout.displays, use720p: true)
    }
    try store.save(pair, for: layoutKey(dual))
    let shifted = Display(id: left.id, bounds: left.bounds.offsetBy(dx: 0, dy: 10), rotation: 0)
    let rotated = Display(id: left.id, bounds: left.bounds, rotation: 180)
    for layout in [single, desktop, DisplayLayout([mainDisplay, shifted]), DisplayLayout([mainDisplay, rotated])] {
        precondition(store.load(layoutKey(layout)) == nil)
    }
    do {
        try store.save(group, for: layoutKey(dual))
        preconditionFailure("不应保存屏幕数不匹配的校准")
    } catch CalibrationStore.StoreError.invalidProfile {}
    let saved = store.load(layoutKey(DisplayLayout([mainDisplay, left])))!
    precondition(saved.hits == 8 && saved.report.contains("8/8"))
    precondition(dual.predict(sample(Vec(-0.25, 613 / 1440)), maps: saved.maps)?.display == left)
}
print("通过：屏幕增减、偏移、旋转隔离，恢复原排列后载入对应校准")
