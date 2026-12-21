// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreMotion
import Foundation

/// The local Citra and Azahar profiles share one PTM archive across all titles.
enum ThreeDSPlayCoins {
    private static let meter = CMPedometer()
    private static let progressKey = "ThreeDSPlayCoinsProgress"
    private static var request: UUID?
    private static var pendingLaunch: (() -> Void)?

    private static var progress: [String: Any] {
        get { UserDefaults.standard.dictionary(forKey: progressKey) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: progressKey) }
    }

    static var enabled: Bool { progress["enabled"] as? Bool == true }

    static var detail: String {
        guard let wallet = try? Wallet.read() else { return R.string.localizable.playCoinsFileError() }
        let today = calendar.dateComponents([.year, .month, .day], from: Date())
        let balance = R.string.localizable.playCoinsBalance(String(wallet.balance), String(wallet.earned(on: today)))
        return balance + "\n" + (motionIssue ?? R.string.localizable.playCoinsDetail())
    }

    private static var motionIssue: String? {
        guard CMPedometer.isStepCountingAvailable() else { return R.string.localizable.playCoinsUnavailable() }
        return StepHistory.canQuery ? nil : R.string.localizable.walkerMotionDenied()
    }

    static func toggle(completion: @escaping (String?) -> Void) {
        guard pendingLaunch == nil else { completion(nil); return }
        if enabled {
            request = nil
            progress["enabled"] = false
            completion(nil)
            return
        }
        if let motionIssue {
            completion(motionIssue)
            return
        }
        // Opt in on this device only. Include today's steps, never days before opt-in.
        let today = calendar.startOfDay(for: Date())
        let through = progress["through"] as? Date ?? progress["day"] as? Date
        if (through ?? .distantPast) < today { progress = ["day": today] }
        progress["enabled"] = true
        settle { message in
            if !StepHistory.canQuery { progress["enabled"] = false }
            completion(message)
        }
    }

    /// Finish before either core can open the file. A slow sensor must never hold up boot.
    static func prepareForLaunch(_ launch: @escaping () -> Void) {
        guard pendingLaunch == nil else { return }
        request = nil
        guard enabled, CMPedometer.authorizationStatus() == .authorized, StepHistory.canQuery else {
            launch()
            return
        }
        pendingLaunch = launch
        func finish() {
            let action = pendingLaunch
            pendingLaunch = nil
            action?()
        }
        settle { _ in finish() }
        guard let id = request else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard request == id else { return }
            request = nil
            finish()
        }
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private static func settle(completion: @escaping (String?) -> Void) {
        let id = UUID()
        request = id
        let end = Date()
        let calendar = self.calendar
        let checkpoint = progress
        let firstDay = checkpoint["day"] as? Date ?? end
        let through = checkpoint["through"] as? Date ?? firstDay
        let oldest = StepHistory.oldestDate(relativeTo: end)
        func finish(_ message: String? = nil) {
            request = nil
            completion(message)
        }
        func query(_ start: Date, previous: Int = 0) {
            guard start < end, !PlayViewController.isGaming else { finish(); return }
            let day = calendar.startOfDay(for: start)
            StepHistory.queryDay(meter, from: start, to: end, calendar: calendar) { until, count, error in
                guard request == id else { return }
                guard !PlayViewController.isGaming, let count, error == nil, until > start else {
                    finish(motionIssue ?? error?.localizedDescription)
                    return
                }
                // Re-query the current day so late sensor updates and partial hundreds are retained.
                let blocks = Int(count / 100)
                do {
                    var wallet = try Wallet.read()
                    let date = calendar.dateComponents([.year, .month, .day], from: day)
                    if wallet.credit(blocks: blocks, previous: previous, on: date) {
                        try wallet.save()
                    }
                } catch {
                    finish(R.string.localizable.playCoinsFileError())
                    return
                }
                // Consume steps even at 300, so spending coins cannot redeem the same walk again.
                if until < end {
                    progress = ["enabled": true, "day": until, "through": until, "blocks": 0]
                    query(until)
                } else {
                    progress = ["enabled": true, "day": day, "through": until, "blocks": max(previous, blocks)]
                    finish()
                }
            }
        }
        guard through < end else { finish(); return }
        let midnight = calendar.startOfDay(for: through)
        if midnight == firstDay {
            query(max(oldest, firstDay), previous: checkpoint["blocks"] as? Int ?? 0)
        } else if through > max(midnight, oldest) {
            // A time zone change moved midnight. Exclude steps already processed in the old zone.
            let start = max(midnight, oldest)
            StepHistory.queryDay(meter, from: start, to: through, calendar: calendar) { until, count, error in
                guard request == id else { return }
                guard let count, error == nil, until == through else {
                    finish(motionIssue ?? error?.localizedDescription)
                    return
                }
                query(start, previous: Int(count / 100))
            }
        } else {
            query(max(through, oldest))
        }
    }

    private struct Wallet {
        private static let archive = URL(fileURLWithPath: R.Path.ThreeDS)
            .appendingPathComponent("nand/data/00000000000000000000000000000000/extdata/00048000/F000000B")
        private static let file = archive.appendingPathComponent("user/gamecoin.dat")
        // Both cores seed an unformatted archive with 42 coins on first boot.
        private var data = Data([0, 0x4F, 0, 0, 42, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xDE, 7, 12, 29])

        var balance: Int { Int(read16(4)) }
        private var lastDate: (Int, Int, Int) { (Int(read16(16)), Int(data[18]), Int(data[19])) }

        func earned(on date: DateComponents) -> Int {
            lastDate == (date.year ?? 0, date.month ?? 0, date.day ?? 0) ? Int(read16(6)) : 0
        }

        static func read() throws -> Wallet {
            let manager = FileManager.default
            guard manager.fileExists(atPath: file.path) else { return Wallet() }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: 21), bytes.count == 20,
                  bytes.prefix(4) == Wallet().data.prefix(4) else { throw CocoaError(.fileReadCorruptFile) }
            let wallet = Wallet(data: bytes)
            guard wallet.balance <= 300, wallet.read16(6) <= 10 else { throw CocoaError(.fileReadCorruptFile) }
            return wallet
        }

        private func read16(_ offset: Int) -> UInt16 {
            data.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
        }

        private func read32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }

        private mutating func write<T: FixedWidthInteger>(_ value: T, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(offset..<(offset + $0.count), with: $0) }
        }

        mutating func credit(blocks: Int, previous: Int, on date: DateComponents) -> Bool {
            guard let year = date.year, let month = date.month, let day = date.day else { return false }
            guard (year, month, day) >= lastDate,
                  let coinYear = UInt16(exactly: year) else { return false }
            let earned = earned(on: date)
            let credited = lastDate == (year, month, day) ? max(earned, Int(read32(12) / 100)) : 0
            let baseline = max(previous, credited)
            let award = min(blocks - baseline, 10 - earned, 300 - balance)
            guard award > 0 else { return false }
            write(UInt16(balance + award), at: 4)
            write(UInt16(earned + award), at: 6)
            write(UInt32(clamping: Int(read32(8)) + award * 100), at: 8)
            write(UInt32((baseline + award) * 100), at: 12)
            write(coinYear, at: 16)
            data[18] = UInt8(month)
            data[19] = UInt8(day)
            return true
        }

        func save() throws {
            let manager = FileManager.default
            if !manager.fileExists(atPath: Self.file.path) {
                // Mirror ArchiveFactory_ExtSaveData::Format without replacing other shared data.
                try manager.createDirectory(at: Self.archive.appendingPathComponent("boss"), withIntermediateDirectories: true)
                let metadata = Self.archive.appendingPathComponent("metadata")
                if !manager.fileExists(atPath: metadata.path) {
                    try Data(count: 16).write(to: metadata, options: .withoutOverwriting)
                }
                try manager.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try data.write(to: Self.file, options: .atomic)
        }
    }
}
