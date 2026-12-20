// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

struct FaceSnapshot: Codable, Equatable {
    static let kind = "ManicActivity"
    static let shared = UserDefaults(suiteName: "group.aoshuang.manicemu")
    var device: UUID?
    var name = ""
    var steps = 0
    var watts = 0
    var goal = 8000
    var updated = Date.distantPast
    var through: Date?
    var partialWatt: Int?
    var games = 0
    var recent = ""
    var minutes = 0
    var cards = 0

    static func read() -> Self {
        guard let data = shared?.data(forKey: kind), let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
}
