// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import WatchConnectivity

/// Only portable fields enter Documents. Pairing, ownership and in-flight operations stay local.
struct WalkerSnapshot: Codable, Equatable {
    private let version: Int
    let id: UUID
    let game: String
    let code: UInt32
    private(set) var save: WalkerSave?
    let status: WalkerStatus
    let trip: WalkerTrip?
    let history: [WalkerTrip]
    let enhanced: Bool
    let haptics: Bool
    let palette: Int
    let goal: Int
    let image: Data
    let meta: Data
    let last: Data?

    init?(_ package: WalkerPackage) {
        let record = package.record
        guard let status = record.status, !status.registered || record.save != nil else { return nil }
        version = 1
        id = record.id
        game = record.game
        code = record.code
        save = record.save
        self.status = status
        trip = record.trip
        history = record.history
        enhanced = record.enhanced
        haptics = record.haptics
        palette = record.palette
        goal = record.goal
        image = package.image
        meta = package.meta
        last = package.last
    }

    func package() -> WalkerPackage {
        var record = WalkerRecord(id: id, game: game, code: code, title: "")
        record.save = save
        record.status = status
        record.trip = trip
        record.history = history
        record.enhanced = enhanced
        record.haptics = haptics
        record.palette = palette
        record.goal = goal
        // Step queries on a different device must not replay the original owner's interval.
        if trip != nil { record.through = Date() }
        return WalkerPackage(record: record, image: image, meta: meta, last: last)
    }

    func encoded() throws -> Data {
        try WalkerArchive.seal(PropertyListEncoder().encode(self))
    }

    /// The paired phone can save normally while the Watch still has the original counter.
    /// Only the current owner's data can follow that save forward. Imports always match exactly.
    func following(_ record: WalkerRecord) -> Self? {
        guard id == record.id, game == record.game, code == record.code else { return nil }
        if save == record.save { return self }
        guard let save, let next = record.save, next.continues(save) else { return nil }
        var copy = self
        copy.save = next
        return copy
    }

    static func decode(_ archive: WalkerArchive) throws -> Self {
        let value = try PropertyListDecoder().decode(Self.self, from: archive.payload)
        guard value.version == 1, !value.status.registered || value.save != nil,
              (0...5).contains(value.palette), (500...99_000).contains(value.goal),
              (value.trip != nil) == (value.status.pokemon != nil) else { throw CocoaError(.fileReadCorruptFile) }
        try value.package().validate()
        return value
    }
}

/// Owned by a single WalkerUnit. Ordinary UI changes coalesce, handoff boundaries flush immediately.
final class WalkerSnapshots {
    private var pending: DispatchWorkItem?
    private var previous: WalkerSnapshot?

    func reset() {
        pending?.cancel()
        pending = nil
        previous = nil
#if os(watchOS)
        inFlight = nil
        failures = 0
#endif
    }

    func schedule(_ unit: WalkerUnit) {
        guard pending == nil, unit.local, unit.handle != nil, unit.record.archived != true else { return }
#if os(watchOS)
        guard unit.record.snapshotsEnabled == true else { return }
        let delay: Double = failures > 0 ? Double(15 << min(4, failures - 1)) : (previous == nil ? 1 : 30)
#else
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
        let delay: Double = 1
#endif
        let work = DispatchWorkItem { [weak self, weak unit] in
            guard let self, let unit else { return }
            self.pending = nil
            self.flush(unit)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func flush(_ unit: WalkerUnit, package: WalkerPackage? = nil) {
        pending?.cancel()
        pending = nil
        guard unit.local, unit.handle != nil, !unit.busy, !unit.handingOff,
              unit.record.archived != true, unit.record.resetBackup != true else { return }
#if os(watchOS)
        guard unit.record.snapshotsEnabled == true else { return }
#else
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
#endif
        do {
            let source = try package ?? unit.package()
            guard let value = WalkerSnapshot(source), value != previous, !unit.busy else { return }
            try source.validate()
#if os(iOS)
            if package == nil, unit.saveURL.flatMap(WalkerSave.read) != value.save { return }
            try Self.publish(value)
            previous = value
#else
            try transfer(value, from: unit)
#endif
        } catch { unit.problem = error.localizedDescription }
    }

#if os(iOS)
    private static let folder = URL(fileURLWithPath: R.Path.Document, isDirectory: true)
        .appendingPathComponent("Pokewalker", isDirectory: true)

    /// The phone can back up a Watch without accepting ownership or touching the local EEPROM.
    static func receive(_ file: WCSessionFile) -> Bool {
        guard let meta = file.metadata, let id = meta[key] as? String else { return false }
        guard let revision = meta["revision"] as? Int, let token = meta["token"] as? String,
              let sequence = meta["sequence"] as? Int, sequence > 0,
              let value = try? WalkerSnapshot.decode(WalkerArchive.read(file.fileURL)),
              value.id.uuidString == id else { return true }
        DispatchQueue.main.async {
            guard FilesSyncPolicy.isDriveSyncAvailable,
                  let unit = WalkerStore.shared.units.first(where: { $0.id == value.id }),
                  unit.record.watch, unit.record.archived != true, unit.record.snapshotsEnabled == true,
                  unit.record.phase == .remote || unit.record.phase == .sending || unit.record.phase == .requesting,
                  unit.record.revision == revision, unit.record.transfer?.uuidString == token,
                  sequence > (unit.record.snapshotSequence ?? 0),
                  let current = value.following(unit.record) else { return }
            do {
                try publish(current)
                unit.record.snapshotSequence = sequence
                unit.persist(scheduleSnapshot: false)
            } catch { unit.problem = error.localizedDescription }
        }
        return true
    }

    static func advanceWatchSave(_ unit: WalkerUnit, from previous: WalkerSave?) {
        guard FilesSyncPolicy.isDriveSyncAvailable, unit.record.watch, !unit.local,
              unit.record.archived != true, let previous, let next = unit.record.save,
              previous != next, next.continues(previous) else { return }
        let url = folder.appendingPathComponent(unit.id.uuidString + ".plist")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let existing = try WalkerSnapshot.decode(WalkerArchive.read(url))
            guard existing.save == previous, let current = existing.following(unit.record) else { return }
            try publish(current)
        } catch { unit.problem = error.localizedDescription }
    }

    /// A new installation gets its own UUID. An empty device must not overwrite another source.
    private static func publish(_ value: WalkerSnapshot) throws {
        guard FilesSyncPolicy.isDriveSyncAvailable else { return }
        let target = folder.appendingPathComponent(value.id.uuidString + ".plist")
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            let existing = try WalkerSnapshot.decode(WalkerArchive.read(target))
            guard existing.id == value.id, existing.game == value.game, existing.code == value.code,
                  existing.save.map({ value.save?.continues($0) == true }) ?? true else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if existing == value || (existing.status.registered && !value.status.registered) { return }
        } else if !value.status.registered && value.history.isEmpty && !value.enhanced &&
                    value.haptics && value.palette == 0 && value.goal == 8000 {
            return
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try value.encoded().write(to: target, options: .atomic)
        SyncManager.upload(localFilePath: target.path)
    }

    struct Choice {
        let url: URL
        let digest: Data
        let date: Date
        let name: String
    }

    /// Inventory is read on demand. Recheck both the bytes and the live DS save on confirmation.
    static func choices(for unit: WalkerUnit, completion: @escaping ([Choice]) -> Void) {
        let game = unit.record.game
        let code = unit.record.code
        let ownID = unit.handle == nil ? nil : unit.id
        let saveURL = unit.saveURL
        DispatchQueue.global(qos: .userInitiated).async {
            let save = saveURL.flatMap(WalkerSave.read)
            let files = (try? FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            let choices = files.compactMap { file -> Choice? in
                guard file.pathExtension == "plist",
                      let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), id != ownID,
                      let archive = try? WalkerArchive.read(file),
                      let value = try? WalkerSnapshot.decode(archive),
                      value.id == id, value.game == game, value.code == code, value.save == save else { return nil }
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return Choice(url: file, digest: archive.digest, date: date,
                              name: value.status.pokemon?.name ?? String(id.uuidString.prefix(6)))
            }.sorted { $0.date > $1.date }
            DispatchQueue.main.async { completion(choices) }
        }
    }
#else
    private var inFlight: WalkerSnapshot?
    private var failures = 0

    private func transfer(_ value: WalkerSnapshot, from unit: WalkerUnit) throws {
        guard WCSession.default.activationState == .activated, let token = unit.record.transfer,
              (unit.record.snapshotSequence ?? 0) < Int.max,
              !WCSession.default.outstandingFileTransfers.contains(where: {
                  $0.file.metadata?[Self.key] as? String == unit.id.uuidString &&
                  $0.file.metadata?["token"] as? String == token.uuidString
              }) else { return }
        let url = WalkerStore.root.appendingPathComponent(".snapshot-" + UUID().uuidString + ".plist")
        try value.encoded().write(to: url, options: .atomic)
        unit.record.snapshotSequence = (unit.record.snapshotSequence ?? 0) + 1
        guard unit.persist(scheduleSnapshot: false) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        inFlight = value
        WCSession.default.transferFile(url, metadata: [Self.key: unit.id.uuidString,
            "revision": unit.record.revision, "token": token.uuidString, "sequence": unit.record.snapshotSequence ?? 0])
    }

    static func finished(_ transfer: WCSessionFileTransfer, error: Error?) -> Bool {
        guard let meta = transfer.file.metadata, let id = meta[key] as? String else { return false }
        let url = transfer.file.fileURL
        let delivered = error == nil ? try? WalkerSnapshot.decode(WalkerArchive.read(url)) : nil
        if url.deletingLastPathComponent().standardizedFileURL == WalkerStore.root.standardizedFileURL,
           url.lastPathComponent.hasPrefix(".snapshot-") { try? FileManager.default.removeItem(at: url) }
        DispatchQueue.main.async {
            guard let unit = WalkerStore.shared.units.first(where: { $0.id.uuidString == id }), unit.local,
                  unit.record.snapshotsEnabled == true, unit.record.transfer?.uuidString == meta["token"] as? String,
                  unit.record.revision == meta["revision"] as? Int,
                  unit.record.snapshotSequence == meta["sequence"] as? Int else { return }
            let snapshots = unit.snapshots
            let sent = snapshots.inFlight ?? delivered
            snapshots.inFlight = nil
            if error == nil {
                snapshots.previous = sent
                snapshots.failures = 0
                // Changes made during an outstanding transfer may be the last event before suspension.
                if sent != nil { snapshots.flush(unit) }
            } else {
                snapshots.failures += 1
                if snapshots.failures <= 3 { snapshots.schedule(unit) }
            }
        }
        return true
    }
#endif

    static let key = "manicWalkerSnapshot1"
}
