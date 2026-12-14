import Foundation
import CoreGraphics

// 使用画面宽高归一化的人脸框。只保留位置和尺寸，不记录人脸图像或身份。
struct CenterFaceTracker {
    static let region = CGRect(x: 0.30, y: 0.20, width: 0.40, height: 0.60)
    private var tracked: CGRect?
    private var lastSeen = 0.0
    private var pending: (box: CGRect, since: Double, count: Int)?
    private var lastFrame: Double?

    private func centrality(_ box: CGRect) -> Double {
        let region = Self.region
        return hypot((box.midX - region.midX) / (region.width / 2),
                     (box.midY - region.midY) / (region.height / 2))
    }

    // 按上一帧脸框的宽高衡量偏移，同时排除远近明显不同的人。
    private func matches(_ box: CGRect, _ previous: CGRect) -> Bool {
        let offset = hypot((box.midX - previous.midX) / previous.width,
                           (box.midY - previous.midY) / previous.height)
        return offset < 0.40 && (0.75...1.33).contains(box.width / previous.width)
            && (0.75...1.33).contains(box.height / previous.height)
    }

    mutating func select(_ boxes: [CGRect], at time: Double) -> Int? {
        let gap = time - (lastFrame ?? time)
        lastFrame = time
        if gap > Motion.trackingGap { pending = nil }
        if time - lastSeen > 0.8 { tracked = nil }

        if let previous = tracked {
            // 已锁定时留少量转头余量。短暂遮挡或多人重叠时等待原目标。
            let nearby = boxes.indices.filter {
                centrality(boxes[$0]) <= 1.15 && matches(boxes[$0], previous)
            }
            guard nearby.count == 1, let index = nearby.first else { return nil }
            tracked = boxes[index]
            lastSeen = time
            return index
        }

        let candidates = boxes.indices.filter {
            let box = boxes[$0]
            return box.width >= 0.06 && box.height >= 0.08 && centrality(box) <= 1
        }.sorted { centrality(boxes[$0]) < centrality(boxes[$1]) }
        guard let index = candidates.first,
              candidates.count == 1 || centrality(boxes[candidates[1]]) - centrality(boxes[index]) > 0.15 else {
            pending = nil
            return nil
        }

        // 初次选择和丢失后重选都需要持续出现在中央，忽略短暂路过的目标。
        let box = boxes[index]
        guard var candidate = pending, matches(box, candidate.box) else {
            pending = (box, time, 1)
            return nil
        }
        candidate.count += 1
        pending = candidate
        guard candidate.count >= 3, time - candidate.since >= 0.18 else { return nil }
        pending = nil
        tracked = box
        lastSeen = time
        return index
    }
}
