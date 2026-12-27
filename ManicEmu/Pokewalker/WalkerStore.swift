// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Combine
import CoreMotion
import Darwin
import CryptoKit
#if os(iOS)
import UIKit
#endif

struct WalkerStatus: Codable, Equatable {
    struct Partner: Codable, Equatable {
        let speciesName, nickname, route: String
        let level: Int
        var routePixels: Data?
        var name: String { nickname.isEmpty || nickname.contains("?") ? speciesName : nickname }
        var needsRouteImage: Bool { route.isEmpty || route.contains("?") }
    }
    let registered: Bool
    var pokemon: Partner?
    let totalDays, partialWatt: Int?
    let todaySteps, totalSteps, watts, caught, dowsed, tid: Int
    let strollStartUnix: Double
    let history: [Int]
    let notice: String?
}

struct WalkerTrip: Codable, Identifiable, Equatable {
    var id = UUID()
    var partner: WalkerStatus.Partner
    var start: Date
    var end: Date?
    var steps = 0, earned = 0, spent = 0, caught = 0, items = 0
}

/// Both DS save slots must be checked. DSV appends a footer after the same raw chip.
struct WalkerSave: Codable, Equatable {
    let trainer: UInt32
    let counter: UInt32
    let checksum: UInt32

    func continues(_ previous: Self) -> Bool {
        self == previous || (trainer == previous.trainer && Int32(bitPattern: counter &- previous.counter) > 0)
    }

#if os(iOS)
    private static let crcTable: [UInt16] = (0..<256).map { byte in
        var value = UInt16(byte) << 8
        for _ in 0..<8 { value = (value << 1) ^ ((value & 0x8000) == 0 ? 0 : 0x1021) }
        return value
    }

    static func read(_ url: URL) -> Self? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 0x80000), data.count == 0x80000 else { return nil }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Self? in
            func number(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            func block(_ offset: Int, _ size: Int, _ slot: UInt32) -> (UInt32, UInt32)? {
                let footer = offset + size - 16
                let magic = number(footer + 8)
                let flags = number(footer + 12)
                guard number(footer + 4) == UInt32(size), magic == 0x20060623 || magic == 0x20070903,
                      flags & 0xffff == slot else { return nil }
                var crc = UInt16.max
                for index in offset..<footer {
                    crc = (crc << 8) ^ crcTable[Int(UInt8(truncatingIfNeeded: crc >> 8) ^ bytes[index])]
                }
                guard UInt32(crc) == flags >> 16 else { return nil }
                return (number(footer), UInt32(crc))
            }
            var latest: Self?
            for base in [0, 0x40000] {
                guard let general = block(base, 0xf628, 0),
                      let boxes = block(base + 0xf700, 0x12310, 1), general.0 == boxes.0 else { continue }
                if let latest, Int32(bitPattern: general.0 &- latest.counter) <= 0 { continue }
                latest = Self(trainer: number(base + 0x74), counter: general.0, checksum: general.1 | boxes.1 << 16)
            }
            return latest
        }
    }
#endif
}

struct WalkerRecord: Codable, Identifiable {
    enum Phase: String, Codable { case local, sending, remote, requesting, recovery, revoking }
    var id: UUID
    var game: String
    var code: UInt32
    var title: String
    var revision = 0
    var phase = Phase.local
    var watch = false
    var temporary = false
    var transfer: UUID?
    var save: WalkerSave?
    var archived: Bool?
    var checkpoint: UUID?
    var resetBackup: Bool?
    var temporaryUntil: Date?
    var missingMotion: Bool?
    var returnRequested: Bool?
    var retireRevision: Int?
    var snapshotsEnabled: Bool?
    var snapshotSequence: Int?
    var enhanced = false
    var haptics = true
    var palette = 0
    var goal = 8000
    var through: Date?
    var updated = Date()
    var lastUsed = Date()
    var status: WalkerStatus?
    var trip: WalkerTrip?
    var history = [WalkerTrip]()
}

struct WalkerPackage: Codable {
    var record: WalkerRecord
    let image: Data
    let meta: Data
    let last: Data?
    static let limit = 8_000_000

    func validate() throws {
        // The device keeps two checksummed copies of each critical field.
        func valid(_ offset: Int, _ size: Int) -> Bool {
            image[offset..<(offset + size)].reduce(UInt8(1), &+) == image[offset + size]
        }
        guard image.count == 65536, image.starts(with: Data("nintendo".utf8)),
              valid(0xed, 104) || valid(0x1ed, 104), valid(0x156, 24) || valid(0x256, 24),
              meta.count < 4096, let text = String(data: meta, encoding: .utf8),
              text.hasPrefix("day="), text.contains("\nstroll="),
              last == nil || last?.count == 65560, (0..<(Int.max - 4)).contains(record.revision),
              [0x4B5049, 0x475049].contains(record.code & 0xffffff) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    static func read(_ file: URL) throws -> WalkerPackage {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else {
            throw CocoaError(.fileReadTooLarge)
        }
        let value = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: file))
        try value.validate()
        return value
    }
}

enum WalkerBackup: String, CaseIterable {
    case committed, handoff, reset
    var filename: String { rawValue + ".plist" }
}

struct WalkerArchive: Codable {
    let payload: Data
    let digest: Data

    static func seal(_ payload: Data) throws -> Data {
        guard payload.count <= WalkerPackage.limit else { throw CocoaError(.fileReadTooLarge) }
        let value = WalkerArchive(payload: payload, digest: Data(SHA256.hash(data: payload)))
        return try PropertyListEncoder().encode(value)
    }

    static func read(_ file: URL) throws -> WalkerArchive {
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size <= WalkerPackage.limit + 1024 else { throw CocoaError(.fileReadTooLarge) }
        let value = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard value.payload.count <= WalkerPackage.limit, value.digest == Data(SHA256.hash(data: value.payload)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return value
    }
}

final class WalkerUnit: ObservableObject, Identifiable {
    @Published var record: WalkerRecord
    @Published var problem: String?
    private(set) var handle: OpaquePointer?
    var id: UUID { record.id }
    var url: URL { WalkerStore.folder(id) }
    var local: Bool { record.phase == .local }
    var busy: Bool { MWBusy(handle) }
    var status: WalkerStatus? { record.status }
    let pedometer = CMPedometer()
    var querying = false
    @Published var handingOff = false
    var saveURL: URL?
    var afterSteps: (() -> Void)?
    let snapshots = WalkerSnapshots()

    init(_ record: WalkerRecord) {
        self.record = record
        if let partner = record.status?.pokemon, partner.needsRouteImage, partner.routePixels == nil {
            self.record.status?.pokemon?.routePixels = readRouteImage()
            let pixels = self.record.status?.pokemon?.routePixels
            self.record.trip?.partner.routePixels = pixels
        }
    }

    // ROM translations may use custom character tables. The cartridge also sends
    // the route label in the device's two-plane, 80 × 16 format.
    private func readRouteImage() -> Data? {
        guard let file = try? FileHandle(forReadingFrom: self.file("eeprom.bin")) else { return nil }
        defer { try? file.close() }
        do {
            try file.seek(toOffset: 0x907E)
            guard let pixels = try file.read(upToCount: 320), pixels.count == 320,
                  pixels.contains(where: { $0 != 0 }) else { return nil }
            return pixels
        } catch { return nil }
    }
    deinit { MWClose(handle) }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    @discardableResult func persist(scheduleSnapshot: Bool = true) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try JSONEncoder().encode(record).write(to: file("device.json"), options: .atomic)
            if scheduleSnapshot { snapshots.schedule(self) }
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func open(create: Bool = false) {
        guard local, handle == nil else { return }
        // Opening a missing or truncated file in the HLE would silently reset it.
        if create {
            guard persist() else { return }
        } else {
            do { try package().validate() }
            catch { problem = walkerText("WalkerOpenFailed"); return }
        }
        handle = MWOpen(file("eeprom.bin").path, record.code)
        guard handle != nil else { problem = walkerText("WalkerOpenFailed"); return }
        refresh()
    }

    func close() {
        MWClose(handle)
        handle = nil
    }

    func refresh(gameSaved: Bool = false) {
        guard let raw = MWStatus(handle) else { return }
        defer { free(raw) }
        guard var next = try? JSONDecoder().decode(WalkerStatus.self, from: Data(bytes: raw, count: strlen(raw))) else { return }
        let old = status
        if next.pokemon?.needsRouteImage == true {
            let previous = next.strollStartUnix == old?.strollStartUnix ? old?.pokemon?.routePixels : nil
            next.pokemon?.routePixels = previous ?? readRouteImage()
        }
        if let trip = record.trip, next.pokemon != nil, next.strollStartUnix > 0,
           abs(trip.start.timeIntervalSince1970 - next.strollStartUnix) > 1 {
            record.trip = nil
        }
        if let partner = next.pokemon, record.trip == nil {
            let start = next.strollStartUnix > 0 ? Date(timeIntervalSince1970: next.strollStartUnix) : Date()
            record.trip = WalkerTrip(partner: partner, start: start)
            record.through = start
        } else if var trip = record.trip, let old {
            if let partner = next.pokemon { trip.partner = partner }
            trip.steps += max(0, next.totalSteps - old.totalSteps)
            trip.earned += max(0, next.watts - old.watts)
            if !gameSaved && !busy && next.pokemon != nil { trip.spent += max(0, old.watts - next.watts) }
            trip.caught += max(0, next.caught - old.caught)
            trip.items += max(0, next.dowsed - old.dowsed)
            if next.pokemon == nil {
                trip.end = Date()
                record.history.insert(trip, at: 0)
                record.trip = nil
                record.through = nil
            } else { record.trip = trip }
        }
        record.status = next
        record.updated = Date()
        if let notice = next.notice, notice != old?.notice { problem = notice }
#if os(watchOS)
        WatchActivityPublisher.publish()
        if next.todaySteps != old?.todaySteps || next.watts != old?.watts || next.caught != old?.caught || next.dowsed != old?.dowsed {
            WalkerLink.shared.publish(self)
        }
#endif
        persist()
    }

    func package() throws -> WalkerPackage {
        let bytes = try Data(contentsOf: file("eeprom.bin"))
        guard bytes.count == 65536 else { throw CocoaError(.fileReadCorruptFile) }
        return WalkerPackage(record: record, image: bytes, meta: try Data(contentsOf: file("eeprom.bin.meta")),
                             last: FileManager.default.fileExists(atPath: file("eeprom.bin.lastwalk").path) ? try Data(contentsOf: file("eeprom.bin.lastwalk")) : nil)
    }

    @discardableResult func backup(_ kind: WalkerBackup) -> Bool {
        guard local, !busy, handle != nil else { return false }
        do {
            var snapshot = try package()
            try snapshot.validate()
#if os(iOS)
            let current = saveURL.flatMap(WalkerSave.read)
            guard record.save.map({ current?.continues($0) == true }) ?? true else {
                problem = walkerText("WalkerBackupMismatch")
                return false
            }
            snapshot.record.save = current
            record.save = current
#endif
            try PropertyListEncoder().encode(snapshot).write(to: file(kind.filename), options: .atomic)
#if os(iOS)
            if kind != .reset { snapshots.flush(self, package: snapshot) }
#endif
            return true
        } catch { problem = error.localizedDescription; return false }
    }

    /// Publish the complete generation in one filesystem operation. Nothing is acknowledged
    /// until both the staged image and the final path can be opened.
    func replace(with snapshot: WalkerPackage) throws {
        try snapshot.validate()
        guard snapshot.record.id == id, snapshot.record.game == record.game, snapshot.record.code == record.code,
              !busy, !querying, !handingOff else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        let stage = WalkerStore.root.appendingPathComponent(".stage-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        var keepPrevious = false
        defer { if !keepPrevious { try? fm.removeItem(at: stage) } }
        for kind in WalkerBackup.allCases where fm.fileExists(atPath: file(kind.filename).path) {
            try fm.copyItem(at: file(kind.filename), to: stage.appendingPathComponent(kind.filename))
        }
        var next = snapshot.record
        next.phase = .local
        next.returnRequested = nil
        let image = stage.appendingPathComponent("eeprom.bin")
        try snapshot.image.write(to: image)
        try snapshot.meta.write(to: image.appendingPathExtension("meta"))
        try snapshot.last?.write(to: image.appendingPathExtension("lastwalk"))
        guard let test = MWOpen(image.path, next.code) else { throw CocoaError(.fileReadCorruptFile) }
        MWClose(test)
        try JSONEncoder().encode(next).write(to: stage.appendingPathComponent("device.json"))
        let existing = fm.fileExists(atPath: url.path)
        let flags = existing ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL)
        guard renamex_np(stage.path, url.path, flags) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard let replacement = MWOpen(file("eeprom.bin").path, next.code) else {
            if existing {
                guard renamex_np(stage.path, url.path, UInt32(RENAME_SWAP)) == 0 else {
                    keepPrevious = true
                    try fm.moveItem(at: stage, to: WalkerStore.root.appendingPathComponent(".rollback-" + id.uuidString))
                    throw CocoaError(.fileWriteUnknown)
                }
            } else { try fm.removeItem(at: url) }
            throw CocoaError(.fileReadCorruptFile)
        }
        close()
        handle = replacement
        snapshots.reset()
        record = next
        refresh()
        WalkerStore.shared.bind(self)
    }

#if os(iOS)
    var recoveryBackup: WalkerBackup {
        // A damaged device.json can leave just the last confirmed local snapshot.
        FileManager.default.fileExists(atPath: file(WalkerBackup.handoff.filename).path) ? .handoff : .committed
    }

    var backupKind: WalkerBackup? {
        let kind: WalkerBackup
        if local {
            if record.resetBackup == true { kind = .reset }
            else if handle == nil { kind = .committed }
            else { return nil }
        } else {
            guard record.phase != .revoking else { return nil }
            kind = record.phase == .recovery ? recoveryBackup : .handoff
        }
        return FileManager.default.fileExists(atPath: file(kind.filename).path) ? kind : nil
    }

    private func checked(_ value: WalkerPackage, external: Bool) throws -> WalkerPackage {
        let current = saveURL.flatMap(WalkerSave.read)
        guard value.record.game == record.game, value.record.code == record.code,
              value.record.save == current, current != nil || (value.record.status?.registered == false && record.save == nil),
              external || (value.record.id == id && value.record.checkpoint == record.checkpoint) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return value
    }

    func recover(_ kind: WalkerBackup, retiredToken: String? = nil) {
        guard !busy, !handingOff, !querying else { problem = walkerText("WalkerBusy"); return }
        if record.phase == .revoking {
            guard kind == recoveryBackup, let retiredToken, retiredToken == record.transfer?.uuidString else { return }
        } else if kind != backupKind { return }
        do {
            let snapshot = try checked(WalkerPackage.read(file(kind.filename)), external: false)
            if !local && record.phase != .revoking {
                WalkerLink.shared.beginRecovery(self)
                return
            }
            try restore(snapshot)
        } catch { problem = walkerText("WalkerBackupMismatch") }
    }

    private func restore(_ value: WalkerPackage) throws {
        var snapshot = value
        snapshot.record.id = id
        snapshot.record.revision = record.revision + 1
        snapshot.record.watch = false
        snapshot.record.temporary = false
        snapshot.record.temporaryUntil = nil
        snapshot.record.transfer = nil
        snapshot.record.snapshotsEnabled = nil
        snapshot.record.snapshotSequence = nil
        snapshot.record.retireRevision = record.temporary || record.retireRevision != nil ? snapshot.record.revision : nil
        snapshot.record.title = record.title
        snapshot.record.archived = record.archived
        snapshot.record.checkpoint = UUID()
        snapshot.record.resetBackup = nil
        snapshot.record.missingMotion = nil
        try replace(with: snapshot)
        problem = nil
        if record.retireRevision != nil { WalkerLink.shared.retry(self) }
        backup(.committed)
        WalkerLink.shared.changed()
    }

    func exportBackup() throws -> URL {
        guard local, !busy, !handingOff, !querying, backup(.committed) else { throw CocoaError(.fileWriteUnknown) }
        let data = try Data(contentsOf: file(WalkerBackup.committed.filename))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("Pokéwalker-" + id.uuidString + ".plist")
        try WalkerArchive.seal(data).write(to: target, options: .atomic)
        return target
    }

    var canRestoreCloud: Bool {
        local && !record.watch && !record.temporary && record.retireRevision == nil &&
            record.archived != true && FilesSyncPolicy.isDriveSyncAvailable
    }

    func importBackup(_ file: URL, cloudDigest: Data? = nil) {
        guard local, !busy, !handingOff, !querying, record.archived != true else { problem = walkerText("WalkerBusy"); return }
        do {
            let archive = try WalkerArchive.read(file)
            let value: WalkerPackage
            if cloudDigest == nil, let manual = try? PropertyListDecoder().decode(WalkerPackage.self, from: archive.payload) {
                value = manual
            } else {
                guard !record.watch, !record.temporary, record.retireRevision == nil else {
                    problem = walkerText("WalkerBusy")
                    return
                }
                if let cloudDigest, !canRestoreCloud || cloudDigest != archive.digest {
                    throw CocoaError(.fileReadCorruptFile)
                }
                value = try WalkerSnapshot.decode(archive).package()
                guard value.record.save == record.save else { throw CocoaError(.fileReadCorruptFile) }
            }
            try value.validate()
            let snapshot = try checked(value, external: true)
            guard snapshot.record.phase == .local else { throw CocoaError(.fileReadCorruptFile) }
            if handle != nil, !backup(.reset) { return }
            try restore(snapshot)
        } catch { problem = walkerText("WalkerBackupMismatch") }
    }

    func reset() {
        guard local, !busy, !handingOff, !querying, backup(.reset) else { return }
        if MWReset(handle) {
            record.trip = nil
            record.through = nil
            record.resetBackup = true
            refresh()
        }
    }
#endif
}

private let walkerEnglish = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))

func walkerText(_ key: String) -> String {
    let fallback = walkerEnglish?.localizedString(forKey: key, value: nil, table: nil) ?? key
    return Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
}

final class WalkerStore: ObservableObject {
    static let shared = WalkerStore()
    // The file sync engine only scans Documents. Keep the working set out of that tree.
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Pokewalker", isDirectory: true)
    static func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    @Published var units = [WalkerUnit]()
    private var active: WalkerUnit?

    private var timer: Timer?
    var busy: Bool { active?.busy ?? false }
    private var lastQuery = Date.distantPast
#if os(iOS)
    private var observers = Set<AnyCancellable>()
#endif

    private init() {
        var root = Self.root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var flags = URLResourceValues()
#if os(iOS)
        flags.isExcludedFromBackup = false
#else
        flags.isExcludedFromBackup = true
#endif
        try? root.setResourceValues(flags)
        for url in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: url.lastPathComponent) else { continue }
            var saved = (try? Data(contentsOf: url.appendingPathComponent("device.json"))).flatMap {
                try? JSONDecoder().decode(WalkerRecord.self, from: $0)
            }
            if saved == nil {
                // Unknown ownership must never implicitly grant write access.
                let copies = WalkerBackup.allCases.compactMap { try? WalkerPackage.read(url.appendingPathComponent($0.filename)) }
                saved = copies.max { $0.record.revision < $1.record.revision }?.record
                saved?.phase = .recovery
            }
            guard var record = saved, record.id == id else { continue }
#if os(watchOS)
            if let floor = Self.revoked(id), record.revision <= floor {
                record.revision = floor
                record.watch = false
                record.phase = .remote
            }
#endif
            let unit = WalkerUnit(record)
#if os(iOS)
            if !record.title.contains("/") {
                unit.saveURL = URL(fileURLWithPath: R.Path.DSSavePath).appendingPathComponent(record.title + ".srm")
            }
#endif
            units.append(unit)
            if record.archived != true { unit.open() }
        }
#if os(iOS)
        let center = NotificationCenter.default
        center.publisher(for: R.NotificationName.iCloudEnableChange)
            .merge(with: center.publisher(for: R.NotificationName.MembershipChange))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                for unit in self?.units ?? [] {
                    unit.snapshots.reset()
                    if unit.local { unit.snapshots.schedule(unit) }
                    else { WalkerLink.shared.updateSnapshots(unit) }
                }
            }.store(in: &observers)
        center.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.flushSnapshots() }
            .store(in: &observers)
#endif
    }

    func flushSnapshots() {
        for unit in units where unit.local { unit.snapshots.flush(unit) }
    }

#if os(iOS)
    func archive(_ key: String, keeping selected: WalkerUnit? = nil) {
        for unit in units where unit.record.game == key && unit !== selected && unit.record.archived != true {
            guard !unit.busy else { continue }
            unit.record.archived = true
            unit.persist()
            if unit.local {
                if unit.record.temporary { WalkerLink.shared.unlink(unit) }
                unit.close()
            } else if unit.record.phase == .remote || unit.record.phase == .requesting {
                WalkerLink.shared.request(unit, temporary: false)
            }
        }
    }

    func saveChanged(_ game: Game) {
        guard units.contains(where: { $0.record.game == game.id }) else { return }
        _ = device(game)
    }

    static func code(_ game: Game) -> UInt32? {
        guard game.gameType == .ds, let file = try? FileHandle(forReadingFrom: game.romUrl) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 16), header.count == 16 else { return nil }
        let code = header.suffix(4).reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return [0x4B5049, 0x475049].contains(code & 0xffffff) ? code : nil
    }

    func device(_ game: Game) -> WalkerUnit? {
        guard let code = Self.code(game) else { return nil }
        let key = game.id
        if let active, active.record.game == key, active.record.code == code { return active }
        let save = WalkerSave.read(game.gameSaveUrl)
        let matches = units.filter { $0.record.game == key && $0.record.code == code }
        let candidates = matches.filter { unit in
            if let prior = unit.record.save {
                return save?.continues(prior) == true
            }
            // Migrate devices created before save tracking without crossing trainer identities.
            guard let status = unit.status, status.registered else { return true }
            return save.map { Int($0.trainer & 0xffff) == status.tid } ?? false
        }
        let existing = candidates.first { $0.record.save != nil && $0.record.save == save }
            ?? candidates.first { $0.record.save != nil && $0.record.archived != true }
            ?? candidates.filter { $0.record.save != nil }.max { $0.record.lastUsed < $1.record.lastUsed }
            ?? candidates.first { $0.record.archived != true }
        archive(key, keeping: existing)
        let unit = existing ?? WalkerUnit(WalkerRecord(id: UUID(), game: key, code: code, title: game.name))
        unit.saveURL = game.gameSaveUrl
        unit.record.archived = false
        unit.record.title = game.name
        let previousSave = unit.record.save
        unit.record.save = save
        WalkerSnapshots.advanceWatchSave(unit, from: previousSave)
        if !unit.local, unit.record.checkpoint == nil, let save,
           !FileManager.default.fileExists(atPath: unit.file(WalkerBackup.handoff.filename).path),
           var legacy = try? WalkerPackage.read(unit.file("backup.plist")),
           legacy.record.id == unit.id, legacy.record.revision + 1 == unit.record.revision,
           legacy.record.status?.registered == false || legacy.record.status?.tid == Int(save.trainer & 0xffff) {
            // Only the immediate predecessor of a live handoff is an eligible legacy backup.
            legacy.record.save = save
            try? PropertyListEncoder().encode(legacy).write(to: unit.file(WalkerBackup.handoff.filename), options: .atomic)
        }
        unit.open(create: existing == nil)
        if existing == nil {
            units.append(unit)
            if !matches.isEmpty { unit.problem = walkerText("WalkerSaveChanged") }
        }
        unit.persist()
        if unit.local && unit.handle != nil && unit.record.resetBackup != true &&
            !FileManager.default.fileExists(atPath: unit.file(WalkerBackup.committed.filename).path) {
            unit.backup(.committed)
        }
        return unit
    }

    func start(_ game: Game) {
        if active != nil { stop() }
        guard let unit = device(game) else { return }
        active = unit
        if unit.record.temporary {
            unit.record.temporaryUntil = Date().addingTimeInterval(180)
            unit.persist()
        }
        bind(unit)
        lastQuery = Date()
        ManicInstallWalker(MWExchange)
        settle(unit)
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.poll() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        poll()
        MWBind(nil)
        ManicInstallWalker(nil)
        let previous = active
        active = nil
        if let previous, !previous.busy,
           let current = previous.saveURL.flatMap(WalkerSave.read), current != previous.record.save,
           previous.record.save.map({ current.continues($0) }) ?? true {
            let prior = previous.record.save
            previous.record.save = current
            previous.persist()
            if previous.local { previous.snapshots.flush(previous) }
            else { WalkerSnapshots.advanceWatchSave(previous, from: prior) }
        }
        if let previous, previous.record.temporary { finishVisit(previous) }
    }

    func finishVisit(_ unit: WalkerUnit) {
        guard unit.record.temporary else { return }
        unit.record.returnRequested = true
        unit.persist()
        if unit.local && !unit.busy && !unit.handingOff { WalkerLink.shared.send(unit, temporary: false) }
    }

    func scheduleReturn(_ unit: WalkerUnit) {
        guard unit.record.temporary, unit.local, let deadline = unit.record.temporaryUntil else { return }
        let revision = unit.record.revision
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, min(180, deadline.timeIntervalSinceNow))) { [weak self, weak unit] in
            guard let self, let unit, unit.local, unit.record.revision == revision,
                  unit.record.temporary, unit.record.temporaryUntil == deadline else { return }
            if !unit.busy { self.finishVisit(unit) }
        }
    }

    private func poll() {
        guard let unit = active else { return }
        let event = MWEvent(unit.handle)
        switch event {
        case 8:
            unit.record.checkpoint = UUID()
            unit.record.resetBackup = nil
            unit.refresh(gameSaved: true)
            if unit.problem == R.string.localizable.walkerPairingMismatch() { unit.problem = nil }
            lastQuery = Date()
            guard unit.backup(.committed), unit.persist() else { return }
            if unit.record.temporary { finishVisit(unit) }
            else { settle(unit) }
        case 5, MWEventStrollRefused:
            unit.refresh()
            // A walker already carrying a Pokémon can also be refused. Keep its pairing intact.
            if event == MWEventStrollRefused, let status = unit.status, status.pokemon == nil {
                let message = R.string.localizable.walkerPairingMismatch()
                unit.problem = message
                UIView.makeToast(message: message, identifier: "WalkerPairingMismatch", duration: 7)
            }
            if unit.record.temporary { finishVisit(unit) }
        case 9:
            if unit.record.phase == .remote {
                WalkerLink.shared.request(unit, temporary: true)
                if let problem = unit.problem { UIView.makeToast(message: problem, identifier: "WalkerWait") }
            }
        default:
            if unit.local, unit.record.temporary, !unit.busy, !unit.handingOff,
               unit.record.returnRequested != true, let deadline = unit.record.temporaryUntil, deadline <= Date() {
                finishVisit(unit)
            } else if unit.local, unit.record.trip != nil, !unit.busy, Date().timeIntervalSince(lastQuery) > 45 {
                lastQuery = Date()
                settle(unit)
            }
        }
    }
#endif

    func bind(_ unit: WalkerUnit) {
        guard active === unit else { return }
        MWBind(unit.local && unit.record.archived != true ? unit.handle : nil)
    }

    static func revocationURL(_ id: UUID) -> URL {
        root.appendingPathComponent("revoked-" + id.uuidString)
    }

    static func revoked(_ id: UUID) -> Int? {
        let url = revocationURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (try? String(contentsOf: url, encoding: .utf8)).flatMap(Int.init) ?? Int.max
    }

    func wake() {
        WalkerLink.shared.retry()
        for unit in units where unit.local && unit.record.archived != true {
            unit.snapshots.schedule(unit)
#if os(iOS)
            if unit.record.temporary {
                if unit.record.temporaryUntil == nil { unit.record.temporaryUntil = Date().addingTimeInterval(180) }
                scheduleReturn(unit)
            }
#endif
            if unit.record.trip != nil { settle(unit) }
        }
    }

    func settle(_ unit: WalkerUnit, completion: (() -> Void)? = nil) {
        guard unit.local, unit.handle != nil, unit.record.archived != true, unit.record.trip != nil,
              let from = unit.record.through, !unit.busy else { completion?(); return }
        if unit.querying {
            if let completion {
                unit.afterSteps = { [weak self, weak unit] in
                    guard let self, let unit else { return }
                    self.settle(unit, completion: completion)
                }
            }
            return
        }
        guard StepHistory.canQuery else {
            unit.problem = walkerText("WalkerMotionDenied")
            if completion != nil { unit.record.missingMotion = true }
            completion?()
            return
        }
        let end = Date()
        guard end.timeIntervalSince(from) > 0.5 else { completion?(); return }
        let oldest = StepHistory.oldestDate(relativeTo: end)
        if from < oldest {
            unit.problem = walkerText("WalkerMissingSteps")
            if completion != nil { unit.record.missingMotion = true }
        }
        unit.querying = true
        let revision = unit.record.revision
        let tripID = unit.record.trip?.id
        func finish() {
            unit.querying = false
            let next = unit.afterSteps
            unit.afterSteps = nil
            completion?()
            next?()
        }
        func query(_ start: Date) {
            let calendar = Calendar.current
            let midnight = calendar.startOfDay(for: start)
            StepHistory.queryDay(unit.pedometer, from: start, to: end, calendar: calendar) { until, count, error in
                guard unit.local, unit.record.archived != true, revision == unit.record.revision, !unit.busy, unit.record.trip?.id == tripID,
                      let count else {
                    if let error { unit.problem = error.localizedDescription }
                    if completion != nil { unit.record.missingMotion = true }
                    finish()
                    return
                }
                let ago = calendar.dateComponents([.day], from: midnight, to: calendar.startOfDay(for: Date())).day ?? 0
                guard MWSteps(unit.handle, count, Int32(max(0, ago))) else {
                    if completion != nil { unit.record.missingMotion = true }
                    finish()
                    return
                }
                unit.record.through = until
                unit.refresh()
                if until < end { query(until) } else { finish() }
            }
        }
        query(max(oldest, from))
    }
}
