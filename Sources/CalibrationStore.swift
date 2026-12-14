import Foundation
import CryptoKit

struct CalibrationKey: Encodable {
    let camera: String
    let displays: [Display]
    let use720p: Bool
}

struct CalibrationProfile: Codable {
    let maps: [HeadMap]
    let error: Double
    let hits: Int

    var report: String {
        String(format: "中位误差 %.0f pt    ·    100 × 32 pt 命中 %d/%d", error, hits, maps.count * HeadMap.checks.count)
    }

    func isValid(for key: CalibrationKey) -> Bool {
        !maps.isEmpty && maps.count == key.displays.count && maps.allSatisfy(\.isValid)
            && error.isFinite && error >= 0 && (0...(maps.count * HeadMap.checks.count)).contains(hits)
    }
}

struct CalibrationStore {
    enum StoreError: Error { case invalidProfile }
    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory
        .appending(path: "GazeMouseController/Calibrations", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    // 每种设备组合独立保存，不把设备序列号直接写进文件名。
    func file(for key: CalibrationKey) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = SHA256.hash(data: try encoder.encode(key))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined() + ".json")
    }

    func load(_ key: CalibrationKey) -> CalibrationProfile? {
        guard let data = try? Data(contentsOf: file(for: key)),
              let profile = try? JSONDecoder().decode(CalibrationProfile.self, from: data),
              profile.isValid(for: key) else { return nil }
        return profile
    }

    func save(_ profile: CalibrationProfile, for key: CalibrationKey) throws {
        guard profile.isValid(for: key) else { throw StoreError.invalidProfile }
        let data = try JSONEncoder().encode(profile)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // 完整写入再替换，异常退出时仍可读取上一份校准。
        try data.write(to: file(for: key), options: .atomic)
    }
}
