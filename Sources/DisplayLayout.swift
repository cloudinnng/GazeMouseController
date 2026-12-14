import Foundation
import CoreGraphics

// 与鼠标事件使用同一套全局逻辑坐标。主屏左上角为零，左侧和上方允许负值。
struct Display: Encodable, Equatable {
    let id: String
    let bounds: CGRect
    let rotation: Double

    var origin: Vec { Vec(bounds.minX, bounds.minY) }
    var size: Vec { Vec(bounds.width, bounds.height) }
    var shortSide: Double { min(bounds.width, bounds.height) }

    func contains(_ point: Vec) -> Bool {
        bounds.contains(CGPoint(x: point.x, y: point.y))
    }

    func clamp(_ point: Vec) -> Vec {
        point.clamp(origin, origin + size - Vec(repeating: 1))
    }
}

struct DisplayLayout: Equatable {
    let displays: [Display]

    init(_ screens: [Display]) {
        // 主屏先校准，其余按位置排序。系统枚举顺序变化不应导致模型错配。
        let ordered = screens.filter { $0.bounds.width >= 1 && $0.bounds.height >= 1 }.sorted {
            ($0.bounds.origin == .zero ? 0 : 1, $0.bounds.minX, $0.bounds.minY, $0.id)
                < ($1.bounds.origin == .zero ? 0 : 1, $1.bounds.minX, $1.bounds.minY, $1.id)
        }
        var unique: [Display] = []
        for screen in ordered where !unique.contains(where: { $0.bounds == screen.bounds }) {
            unique.append(screen)
        }
        displays = unique
    }

    var bounds: CGRect { displays.reduce(.null) { $0.union($1.bounds) } }

    func contains(_ point: Vec) -> Bool {
        displays.contains { $0.contains(point) }
    }

    // 同一姿态在每块屏幕上独立预测。优先选屏内落点，屏外按超出边界的比例比较。
    // 两个模型都预测在屏内时，选更靠近屏幕中心的那个。
    func predict(_ sample: Sample, maps: [HeadMap]) -> PointerTarget? {
        guard maps.count == displays.count else { return nil }
        var best: PointerTarget?
        var bestDistance = Double.infinity
        var bestCenter = Double.infinity
        for (display, map) in zip(displays, maps) {
            let local = map.predict(sample)
            guard local.x.isFinite, local.y.isFinite else { continue }
            let distance = (local - local.clamp(.zero, Vec(repeating: 1))).length
            let center = (local - Vec(repeating: 0.5)).length
            if distance < bestDistance || (distance == bestDistance && center < bestCenter) {
                best = PointerTarget(display: display, local: local)
                bestDistance = distance
                bestCenter = center
            }
        }
        return best
    }
}

struct PointerTarget {
    let display: Display
    let point: Vec

    init(display: Display, local: Vec) {
        self.display = display
        point = display.clamp(display.origin + local * display.size)
    }
}
