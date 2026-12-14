import Foundation

// 除相机原始坐标外，统一使用左上角为原点、向右向下为正的坐标。
typealias Vec = SIMD2<Double>

extension Vec {
    var length: Double { hypot(x, y) }
    func clamp(_ low: Vec, _ high: Vec) -> Vec {
        Vec(Swift.min(Swift.max(x, low.x), high.x), Swift.min(Swift.max(y, low.y), high.y))
    }
}

func median(_ values: [Double]) -> Double {
    let v = values.sorted()
    return (v[(v.count - 1) / 2] + v[v.count / 2]) / 2
}

struct Sample {
    // 鼻梁相对三个面部参照点的水平和垂直偏移。
    static let featureCount = 6
    let features: [Double]
    let nose: Vec
    let span: Double

    static func center(_ frames: [Sample]) -> Sample {
        let features = frames[0].features.indices.map { i in median(frames.map { $0.features[i] }) }
        return Sample(features: features, nose: Vec(median(frames.map { $0.nose.x }),
                                             median(frames.map { $0.nose.y })),
                      span: median(frames.map(\.span)))
    }
}

struct HeadMap: Codable {
    static let targets = [Vec(0.5, 0.5), Vec(0.08, 0.1), Vec(0.5, 0.1), Vec(0.92, 0.1),
                          Vec(0.92, 0.5), Vec(0.92, 0.9), Vec(0.5, 0.9), Vec(0.08, 0.9), Vec(0.08, 0.5)]
    static let checks = [Vec(0.28, 0.30), Vec(0.72, 0.70), Vec(0.72, 0.30), Vec(0.28, 0.70)]

    private let bias: Vec
    private let weights: [Vec]

    // 岭回归。先求解只有九行的对偶方程，再把系数合并为每个特征的二维权重。
    init(_ samples: [Sample]) {
        let n = Self.targets.count
        precondition(samples.count == n)
        let columns = samples[0].features.indices
        let avg = columns.map { i in samples.reduce(0.0) { $0 + $1.features[i] } / Double(n) }
        let x = samples.map { zip($0.features, avg).map(-) }
        var matrix = x.map { row in x.map { other in zip(row, other).reduce(0.0) { $0 + $1.0 * $1.1 } } }
        var b = Self.targets.map { $0 - Vec(repeating: 0.5) }
        for i in 0..<n { matrix[i][i] += 0.12 }
        for i in 0..<n {
            let pivot = matrix[i][i]
            for k in i..<n { matrix[i][k] /= pivot }
            b[i] /= pivot
            for j in 0..<n where j != i {
                let factor = matrix[j][i]
                for k in i..<n { matrix[j][k] -= factor * matrix[i][k] }
                b[j] -= b[i] * factor
            }
        }
        let fitted = columns.map { i in (0..<n).reduce(Vec.zero) { $0 + x[$1][i] * b[$1] } }
        weights = fitted
        // 将均值折入常数项，保存模型时不需要保留逐帧样本。
        bias = columns.reduce(Vec(repeating: 0.5)) { $0 - avg[$1] * fitted[$1] }
    }

    func predict(_ sample: Sample) -> Vec {
        weights.indices.reduce(bias) { $0 + sample.features[$1] * weights[$1] }
    }

    var isValid: Bool {
        weights.count == Sample.featureCount
            && bias.x.isFinite && bias.y.isFinite
            && weights.allSatisfy { $0.x.isFinite && $0.y.isFinite }
    }
}

struct Calibration {
    static let points = HeadMap.targets + HeadMap.checks
    let layout: DisplayLayout
    private var maps: [HeadMap] = []
    private var validations: [[Sample]] = []
    private var samples: [Sample] = []
    var screenIndex: Int { maps.count }
    var display: Display { layout.displays[screenIndex] }

    init(layout: DisplayLayout) {
        self.layout = layout
    }

    private var frames: [Sample] = []
    private var start: Double?
    private var last: Double?
    private(set) var progress = 0.0
    var index: Int { samples.count }

    mutating func add(_ sample: Sample?, at time: Double) -> Bool {
        if time - (last ?? time) > 0.25 { restartPoint() }
        guard let sample else { return false }
        last = time
        if start == nil { start = time }
        // 先留时间给头部转向，再采集稳定帧。头部明显移动时重采当前点。
        let elapsed = time - start!
        guard elapsed >= 0.65 else { return false }
        if let first = frames.first, (first.nose - sample.nose).length > 0.10 * first.span {
            restartPoint()
            return false
        }
        frames.append(sample)
        progress = min(1, (elapsed - 0.65) / 0.70, Double(frames.count) / 6)
        if progress >= 1 {
            samples.append(.center(frames))
            restartPoint()
        }
        return index == Self.points.count
    }

    private mutating func restartPoint() {
        start = nil
        frames.removeAll(keepingCapacity: true)
        progress = 0
    }

    enum Outcome {
        case nextScreen
        case insufficientRange
        case ambiguousScreens
        case complete(CalibrationProfile)
    }

    mutating func finishScreen() -> Outcome {
        precondition(index == Self.points.count)
        let map = HeadMap(Array(samples.prefix(HeadMap.targets.count)))
        // 检查左右列、上下行是否能分开，避免把不变的姿态当作有效方向。
        let fit = samples.prefix(HeadMap.targets.count).map(map.predict)
        func separation(_ axis: Int) -> Double {
            let high = fit.indices.filter { HeadMap.targets[$0][axis] > 0.5 }
            let low = fit.indices.filter { HeadMap.targets[$0][axis] < 0.5 }
            return median(high.map { fit[$0][axis] }) - median(low.map { fit[$0][axis] })
        }
        guard separation(0) > 0.25 && separation(1) > 0.25 else { return .insufficientRange }
        maps.append(map)
        validations.append(Array(samples.dropFirst(HeadMap.targets.count)))
        if screenIndex < layout.displays.count {
            samples.removeAll()
            last = nil
            return .nextScreen
        }

        // 等全部模型就绪后，用实际跨屏选择逻辑验证。选错屏也计入全局误差。
        var errors: [Double] = []
        var hits = 0
        for (screen, checks) in zip(layout.displays, validations) {
            var correctScreen = 0
            for (sample, expected) in zip(checks, HeadMap.checks) {
                guard let target = layout.predict(sample, maps: maps) else { return .ambiguousScreens }
                let delta = target.point - (screen.origin + expected * screen.size)
                errors.append(delta.length)
                if target.display == screen {
                    correctScreen += 1
                    if abs(delta.x) <= 50 && abs(delta.y) <= 16 { hits += 1 }
                }
            }
            guard correctScreen > checks.count / 2 else { return .ambiguousScreens }
        }
        return .complete(CalibrationProfile(maps: maps, error: median(errors), hits: hits))
    }
}

struct Motion {
    static let manualHold = 0.08
    static let trackingGap = 0.28
    private(set) var status = "等待头部"
    private var expected: Vec?
    private var manualUntil = 0.0
    private var lastTime: Double?

    private struct Pose {
        let nose: Vec
        let point: Vec
        let display: Display

        func near(_ other: Pose, span: Double) -> Bool {
            display == other.display && (nose - other.nose).length <= span * 0.025
                && (point - other.point).length <= display.shortSide * 0.07
        }

        func midpoint(_ other: Pose) -> Pose {
            Pose(nose: (nose + other.nose) / 2, point: (point + other.point) / 2, display: display)
        }
    }

    private var reference: Pose?
    private var previous: Pose?
    private var earlier: Pose?
    private var noise = 0.0
    private var direction = Vec.zero
    private var followUntil = 0.0

    private mutating func resetTracking() {
        reference = nil
        previous = nil
        earlier = nil
        followUntil = 0
        noise = 0
        direction = .zero
    }

    // 两步同向且步长没有突然放大时，当前帧就能确认运动，无需等到转头结束。
    private func advances(_ first: Vec, _ second: Vec) -> Bool {
        let a = first.length, b = second.length
        return a <= 3 * b && b <= 3 * a && first.x * second.x + first.y * second.y > 0.5 * a * b
    }

    // 以双眼间距和屏幕短边为单位。仅在延续已确认的方向时降低门槛。
    private func limits(forward: Bool, advancing: Bool) -> (nose: Double, point: Double) {
        if !forward { return (max(0.027, noise * 1.25), 0.04) }
        return advancing ? (0.006, 0.009) : (0.014, 0.022)
    }

    // 各轴独立平滑。只对连续同向的分量加速，减少垂直于运动方向的摆动。
    private func smooth(_ point: Vec, from cursor: Vec, lastStep: Vec, step: Vec,
                        side: Double, gap: Double) -> Vec {
        var result = cursor
        for axis in 0...1 {
            let travel = lastStep[axis] * step[axis] > 0 ? min(abs(step[axis]), abs(lastStep[axis])) : 0
            let speed = travel / side / max(gap, 0.001)
            let gain = min(1, 0.2 + speed * 1.95)
            result[axis] += (point[axis] - cursor[axis]) * gain
        }
        return result
    }

    mutating func takeOver(at time: Double) {
        resetTracking()
        manualUntil = max(manualUntil, time + Self.manualHold)
        expected = nil
        status = "手动操作优先"
    }

    mutating func step(sample: Sample?, target: PointerTarget?, time: Double, cursor: Vec,
                       pressed: Bool, layout: DisplayLayout) -> Vec? {
        // 即使系统还没送达移动事件，也优先保留手动微调。
        let moved = expected.map { ($0 - cursor).length >= 0.5 } ?? false
        if pressed || moved { takeOver(at: time) }
        expected = cursor
        if time < manualUntil || !layout.contains(cursor) {
            resetTracking()
            status = "手动操作优先"
            return nil
        }
        guard let sample, sample.span > 0, let target, layout.displays.contains(target.display),
              target.point.x.isFinite, target.point.y.isFinite else {
            resetTracking()
            status = "等待头部"
            return nil
        }
        let gap = time - (lastTime ?? time)
        lastTime = time
        if gap > Self.trackingGap { resetTracking() }
        let pose = Pose(nose: sample.nose, point: target.point, display: target.display)
        let span = sample.span
        let side = target.display.shortSide
        defer {
            earlier = previous
            previous = pose
        }
        status = "等待转头"
        guard let previous else { return nil }
        guard let origin = reference, let earlier else {
            // 启动、接管或丢失后重新建立基准，避免指针跳回旧位置。
            if pose.near(previous, span: span) { reference = pose.midpoint(previous) }
            return nil
        }

        let following = time < followUntil && origin.display == pose.display
        if following { status = "跟随中" }

        let step = pose.point - previous.point
        let lastStep = previous.point - earlier.point
        let noseStep = pose.nose - previous.nose
        let lastNoseStep = previous.nose - earlier.nose
        let advancing = advances(lastNoseStep, noseStep) && advances(lastStep, step)

        // 匀速转动的相邻步长相近，来回抖动时差值更大。限制单帧异常的影响。
        let variation = (noseStep - lastNoseStep).length / span
        noise += (min(variation, 0.05) - noise) * (1 - exp(-gap / 0.2))
        let noseDelta = pose.nose - origin.nose
        let shift = pose.point - origin.point
        let forward = following && direction.x * shift.x + direction.y * shift.y > 0.75 * direction.length * shift.length
        let threshold = limits(forward: forward, advancing: advancing)
        let noseLimit = span * threshold.nose
        let pointLimit = side * threshold.point
        guard noseDelta.length >= noseLimit, shift.length >= pointLimit else {
            // 停下时吸收末帧噪声，静止后缓慢吸收坐姿漂移。
            if origin.display == pose.display {
                let drift = 1 - exp(-gap / (following && !forward ? 0.08 : 1.5))
                reference = Pose(nose: origin.nose + noseDelta * drift,
                                 point: origin.point + shift * drift, display: pose.display)
            }
            return nil
        }

        // 跨屏也要有两帧落在同一屏。排除单帧跳变和坐姿平移。
        guard previous.display == pose.display else { return nil }
        let middle = pose.midpoint(previous)
        if !advancing {
            guard pose.near(previous, span: span),
                  (middle.nose - origin.nose).length >= noseLimit,
                  (middle.point - origin.point).length >= pointLimit,
                  advances(previous.nose - origin.nose, noseDelta),
                  advances(previous.point - origin.point, shift) else { return nil }
        }

        let accepted = advancing ? pose : middle
        reference = accepted
        // 手动微调后，目标已经很近时只更新基准，不把指针拉回。
        if !following && (accepted.point - cursor).length < pointLimit { return nil }
        followUntil = time + 0.12
        direction = accepted.point - origin.point
        status = "跟随中"

        let result = following && advancing
            ? smooth(accepted.point, from: cursor, lastStep: lastStep, step: step, side: side, gap: gap)
            : accepted.point
        let goal = pose.display.clamp(result.rounded(.toNearestOrAwayFromZero))
        guard goal != cursor else { return nil }
        expected = goal
        return goal
    }
}
