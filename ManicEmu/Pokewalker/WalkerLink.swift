// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Combine
import WatchConnectivity
import CryptoKit

/// The sender gives up write access on disk before scheduling a transfer.
/// Control messages may arrive twice or before the corresponding file.
final class WalkerLink {
    static let shared = WalkerLink()
    private let key = "manicWalker1"
    private var session: WCSession? {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return nil }
        return .default
    }
    private var store: WalkerStore { .shared }
    private var retries = [UUID: DispatchWorkItem]()
    private var attempts = [UUID: Int]()

    func send(_ unit: WalkerUnit, temporary: Bool) {
        guard !unit.handingOff else { return }
        guard let session, unit.local, !unit.busy, unit.handle != nil, unit.record.archived != true else {
            unit.problem = walkerText("WalkerWait")
            return
        }
#if os(iOS)
        guard session.isPaired, session.isWatchAppInstalled else {
            unit.problem = walkerText("WalkerInstall")
            return
        }
#endif
        unit.handingOff = true
        let revision = unit.record.revision
        store.settle(unit) { [weak self, weak unit] in
            guard let self, let unit else { return }
            unit.handingOff = false
            guard unit.local, unit.record.revision == revision, unit.record.archived != true else { return }
            guard MWDetachIfIdle(unit.handle) else {
                unit.problem = walkerText("WalkerBusy")
                return
            }
            unit.refresh()
            let old = unit.record
            // A denied query leaves a gap. Never query it on the other device.
            if unit.record.trip != nil { unit.record.through = Date() }
            guard unit.backup(.handoff) else {
                unit.record = old
                self.store.bind(unit)
                return
            }
            unit.problem = nil
            unit.record.phase = .sending
            unit.record.revision += 1
            unit.record.transfer = UUID()
            unit.record.temporary = temporary
            unit.record.temporaryUntil = nil
            unit.record.returnRequested = nil
            unit.record.retireRevision = nil
            unit.record.snapshotSequence = nil
#if os(iOS)
            unit.record.watch = true
            unit.record.snapshotsEnabled = FilesSyncPolicy.isDriveSyncAvailable
#else
            unit.record.watch = temporary
            unit.record.snapshotsEnabled = nil
#endif
            unit.close()
            self.store.bind(unit)
            do {
                let data = try PropertyListEncoder().encode(unit.package())
                guard data.count <= WalkerPackage.limit else { throw CocoaError(.fileReadTooLarge) }
                try data.write(to: unit.file("outgoing.plist"), options: .atomic)
                guard unit.persist() else { throw CocoaError(.fileWriteUnknown) }
                unit.snapshots.reset()
                self.cancelRetry(unit.id)
                self.enqueue(unit)
                self.changed()
            } catch {
                unit.record = old
                unit.open()
                self.store.bind(unit)
                unit.problem = error.localizedDescription
            }
        }
    }

    private func cancelRetry(_ id: UUID) {
        retries.removeValue(forKey: id)?.cancel()
        attempts[id] = nil
    }

    private func schedule(_ unit: WalkerUnit) {
        guard retries[unit.id] == nil else { return }
        let attempt = attempts[unit.id, default: 0]
        guard attempt < 4 else { unit.problem = walkerText("WalkerWait"); return }
        let revision = unit.record.revision
        let work = DispatchWorkItem { [weak self, weak unit] in
            guard let self, let unit else { return }
            self.retries[unit.id] = nil
            guard unit.record.revision == revision else { return }
            self.attempts[unit.id] = attempt + 1
            self.resume(unit)
        }
        retries[unit.id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(8 << attempt), execute: work)
    }

    private func enqueue(_ unit: WalkerUnit) {
        guard let session, let token = unit.record.transfer?.uuidString else { return }
        schedule(unit)
        if session.outstandingFileTransfers.contains(where: { $0.file.metadata?[key] as? String == token }) { return }
        let url = unit.file("outgoing.plist")
        do {
            let package = try WalkerPackage.read(url)
            guard package.record.transfer == unit.record.transfer, package.record.id == unit.id,
                  package.record.revision == unit.record.revision else { throw CocoaError(.fileReadCorruptFile) }
            let data = try Data(contentsOf: url)
            session.transferFile(url, metadata: [key: token, "device": unit.id.uuidString,
                "revision": unit.record.revision, "digest": Data(SHA256.hash(data: data))])
        } catch { unit.problem = walkerText("WalkerOpenFailed") }
    }

    func finished(_ transfer: WCSessionFileTransfer, error: Error?) -> Bool {
#if os(watchOS)
        if WalkerSnapshots.finished(transfer, error: error) { return true }
#endif
        guard let token = transfer.file.metadata?[key] as? String else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self, let unit = self.store.units.first(where: {
                $0.record.phase == .sending && $0.record.transfer?.uuidString == token
            }) else { return }
            if let error { unit.problem = error.localizedDescription }
            self.schedule(unit)
        }
        return true
    }

    func request(_ unit: WalkerUnit, temporary: Bool) {
        guard unit.record.phase == .remote || unit.record.phase == .requesting else { return }
        let old = unit.record
        unit.problem = nil
        unit.record.temporary = temporary
        unit.record.phase = .requesting
        guard unit.persist() else { unit.record = old; return }
        retry(unit)
        if session?.isReachable != true { unit.problem = walkerText("WalkerWait") }
    }

    private func cancelTransfers(_ id: UUID, through revision: Int, token: UUID?) {
        guard let session else { return }
        for transfer in session.outstandingFileTransfers {
            guard let meta = transfer.file.metadata, let value = meta[key] as? String else { continue }
            if value == token?.uuidString || (meta["device"] as? String == id.uuidString && (meta["revision"] as? Int ?? Int.max) <= revision) {
                transfer.cancel()
            }
        }
        for transfer in session.outstandingUserInfoTransfers {
            let info = transfer.userInfo
            if info[key] != nil, info["device"] as? String == id.uuidString, (info["revision"] as? Int ?? Int.max) < revision {
                transfer.cancel()
            }
        }
        cancelRetry(id)
    }

#if os(iOS)
    func updateSnapshots(_ unit: WalkerUnit) {
        guard let session, unit.record.phase == .remote, unit.record.watch, unit.record.archived != true,
              let token = unit.record.transfer else { return }
        let enabled = FilesSyncPolicy.isDriveSyncAvailable
        guard unit.record.snapshotsEnabled != enabled else { return }
        // Keep preference changes on one ordered channel, including on/off/on while offline.
        session.transferUserInfo([key: "snapshots", "device": unit.id.uuidString,
                                  "revision": unit.record.revision, "token": token.uuidString, "enabled": enabled])
        unit.record.snapshotsEnabled = enabled
        unit.persist(scheduleSnapshot: false)
    }

    func beginRecovery(_ unit: WalkerUnit) {
        guard !unit.local, unit.record.phase != .revoking else { return }
        let old = unit.record
        unit.record.phase = .revoking
        // The Watch may have already dispatched a return at revision + 1.
        unit.record.revision += 2
        unit.record.transfer = UUID()
        guard unit.persist() else { unit.record = old; return }
        cancelTransfers(unit.id, through: unit.record.revision, token: old.transfer)
        unit.problem = nil
        resume(unit)
    }

    func unlink(_ unit: WalkerUnit) {
        guard unit.local, unit.record.temporary, !unit.handingOff || unit.record.archived == true else { return }
        let old = unit.record
        unit.record.revision += 1
        unit.record.watch = false
        unit.record.temporary = false
        unit.record.returnRequested = nil
        unit.record.temporaryUntil = nil
        unit.record.transfer = nil
        unit.record.retireRevision = unit.record.revision
        guard unit.persist() else { unit.record = old; return }
        retry(unit)
    }
#else
    private func retire(_ id: UUID, revision: Int, token: String) {
        let unit = store.units.first { $0.id == id }
        let previous = WalkerStore.revoked(id) ?? -1
        guard revision >= previous, revision >= (unit?.record.revision ?? -1) else { return }
        do {
            // Persist even for a never-seen UUID. A late initial file must stay retired.
            try String(revision).write(to: WalkerStore.revocationURL(id), atomically: true, encoding: .utf8)
            cancelTransfers(id, through: revision, token: unit?.record.transfer)
            if let unit {
                unit.close()
                unit.record.revision = revision
                unit.record.watch = false
                unit.record.temporary = false
                unit.record.transfer = nil
                unit.record.phase = .remote
                guard unit.persist() else { return }
                try? FileManager.default.removeItem(at: unit.file("outgoing.plist"))
            }
            changed()
            control("retired", id, revision, token)
        } catch { unit?.problem = error.localizedDescription }
    }

    func publish(_ unit: WalkerUnit) {
        guard unit.local, let session, session.isReachable, let status = unit.status,
              let data = try? JSONEncoder().encode(status) else { return }
        session.sendMessage([key: "summary", "device": unit.id.uuidString, "revision": unit.record.revision,
                             "updated": unit.record.updated, "status": data], replyHandler: nil)
    }
#endif

    private func control(_ op: String, _ unit: WalkerUnit) {
        control(op, unit.id, unit.record.revision, unit.record.transfer?.uuidString ?? "", unit.record.temporary)
    }

    private func control(_ op: String, _ id: UUID, _ revision: Int, _ token: String, _ temporary: Bool = false) {
        guard let session else { return }
        let info: [String: Any] = [key: op, "device": id.uuidString, "revision": revision,
                                   "token": token, "temporary": temporary]
        if session.isReachable { session.sendMessage(info, replyHandler: nil) }
        if !session.outstandingUserInfoTransfers.contains(where: { ($0.userInfo as NSDictionary).isEqual(to: info) }) {
            session.transferUserInfo(info)
        }
    }

    func retry(_ unit: WalkerUnit? = nil) {
        if let unit {
            cancelRetry(unit.id)
            if unit.record.phase == .recovery {
                control("retry", unit)
                schedule(unit)
                return
            }
#if os(watchOS)
            if unit.record.phase == .remote && unit.record.watch {
                control("return", unit)
                unit.problem = walkerText("WalkerWait")
                return
            }
#endif
            resume(unit)
        } else {
            for device in store.units {
                if retries[device.id] == nil { attempts[device.id] = nil }
                resume(device)
            }
        }
    }

    private func resume(_ unit: WalkerUnit) {
        switch unit.record.phase {
        case .sending: enqueue(unit)
        case .requesting: control("request", unit); schedule(unit)
        case .recovery: control("resend", unit); schedule(unit)
        case .revoking: control("revoke", unit); schedule(unit)
        case .local:
#if os(iOS)
            if let revision = unit.record.retireRevision {
                control("revoke", unit.id, revision, "")
                schedule(unit)
            }
            if unit.record.temporary && unit.record.returnRequested == true && !unit.busy {
                send(unit, temporary: false)
            }
#endif
        case .remote:
#if os(iOS)
            if unit.record.archived == true { request(unit, temporary: false) }
            else { updateSnapshots(unit) }
#endif
        }
    }

    func message(_ info: [String: Any]) -> Bool {
        guard let op = info[key] as? String, let device = info["device"] as? String,
              let id = UUID(uuidString: device), let revision = info["revision"] as? Int,
              revision >= 0, revision < Int.max - 2 else { return false }
        let token = info["token"] as? String ?? ""
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
#if os(watchOS)
            if op == "revoke" { self.retire(id, revision: revision, token: token); return }
#endif
            guard let unit = self.store.units.first(where: { $0.id == id }), unit.record.revision == revision else { return }
#if os(watchOS)
            if op == "snapshots" {
                guard unit.local, unit.record.transfer?.uuidString == token,
                      let enabled = info["enabled"] as? Bool else { return }
                unit.record.snapshotsEnabled = enabled
                unit.snapshots.reset()
                unit.persist()
                return
            }
#endif
#if os(iOS)
            if op == "retired" {
                if unit.record.phase == .revoking, token == unit.record.transfer?.uuidString {
                    self.cancelRetry(id)
                    unit.recover(unit.recoveryBackup, retiredToken: token)
                } else if unit.record.retireRevision == revision {
                    self.cancelRetry(id)
                    unit.record.retireRevision = nil
                    unit.persist()
                }
                return
            }
            if op == "return", unit.local, unit.record.temporary {
                self.store.finishVisit(unit)
                return
            }
            if op == "summary", unit.record.phase == .remote, let data = info["status"] as? Data,
               let stamp = info["updated"] as? Date, stamp > unit.record.updated,
               let status = try? JSONDecoder().decode(WalkerStatus.self, from: data) {
                unit.record.updated = stamp
                unit.record.status = status
                unit.persist()
                return
            }
#endif
            if op == "retry", unit.record.phase == .sending, token == unit.record.transfer?.uuidString {
                self.retry(unit)
            } else if op == "resend", unit.record.phase == .sending, token == unit.record.transfer?.uuidString {
                self.schedule(unit)
            } else if op == "ack", unit.record.phase == .sending, token == unit.record.transfer?.uuidString {
                unit.record.phase = .remote
                unit.problem = nil
                guard unit.persist() else { unit.record.phase = .sending; self.schedule(unit); return }
                self.cancelRetry(id)
                try? FileManager.default.removeItem(at: unit.file("outgoing.plist"))
                self.changed()
                self.resume(unit)
            } else if op == "request", unit.local {
#if os(watchOS)
                self.send(unit, temporary: info["temporary"] as? Bool == true)
#endif
            }
        }
        return true
    }

    func receive(_ file: WCSessionFile) -> Bool {
#if os(iOS)
        if WalkerSnapshots.receive(file) { return true }
#endif
        guard let meta = file.metadata, let token = meta[key] as? String else { return false }
        // WCSession deletes the temporary URL as soon as this callback returns.
        do {
            guard let size = try file.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= WalkerPackage.limit else { throw CocoaError(.fileReadTooLarge) }
            let data = try Data(contentsOf: file.fileURL)
            guard Data(SHA256.hash(data: data)) == meta["digest"] as? Data else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let value = try PropertyListDecoder().decode(WalkerPackage.self, from: data)
            guard value.record.transfer?.uuidString == token, value.record.phase == .sending,
                  (meta["device"] as? String ?? value.record.id.uuidString) == value.record.id.uuidString,
                  (meta["revision"] as? Int ?? value.record.revision) == value.record.revision else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try value.validate()
            DispatchQueue.main.async { [weak self] in self?.accept(value) }
        } catch {
            if let device = meta["device"] as? String, let id = UUID(uuidString: device), let rev = meta["revision"] as? Int {
                DispatchQueue.main.async { [weak self] in self?.control("resend", id, rev, token) }
            }
        }
        return true
    }

    private func accept(_ snapshot: WalkerPackage) {
        let incoming = snapshot.record
        let existing = store.units.first { $0.id == incoming.id }
#if os(iOS)
        guard existing != nil else { return }
#else
        guard incoming.revision > (WalkerStore.revoked(incoming.id) ?? -1) else { return }
#endif
        let unit = existing ?? WalkerUnit(incoming)
        if existing != nil {
            if unit.record.revision == incoming.revision, unit.record.transfer == incoming.transfer, unit.local,
               unit.handle != nil || unit.record.archived == true {
                control("ack", unit)
                return
            }
            guard unit.record.game == incoming.game, unit.record.code == incoming.code,
                  !unit.local, unit.record.phase != .revoking,
                  incoming.revision > unit.record.revision ||
                    (unit.record.phase == .recovery && incoming.revision == unit.record.revision && unit.record.transfer == incoming.transfer) else { return }
        }
        cancelRetry(unit.id)
        var value = snapshot
        value.record.retireRevision = nil
#if os(iOS)
        value.record.snapshotsEnabled = nil
        value.record.snapshotSequence = nil
        if unit.record.archived == true || (unit.record.phase == .requesting && !unit.record.temporary) {
            // The Watch may have sent a temporary return before the permanent request arrived.
            if incoming.temporary { value.record.retireRevision = incoming.revision }
            value.record.watch = false
            value.record.temporary = false
        }
        value.record.archived = unit.record.archived
        value.record.title = unit.record.title
        value.record.save = unit.record.save ?? incoming.save
        value.record.temporaryUntil = value.record.temporary ? Date().addingTimeInterval(180) : nil
        let returnImmediately = unit.record.returnRequested == true
#endif
        if existing == nil { store.units.append(unit) }
        do {
            try unit.replace(with: value)
            unit.problem = value.record.missingMotion == true ? walkerText("WalkerMotionGap") : nil
            unit.record.missingMotion = nil
            unit.persist()
            control("ack", unit)
#if os(iOS)
            if unit.record.retireRevision != nil { retry(unit) }
            if unit.record.archived == true {
                unit.close()
            } else {
                unit.backup(.committed)
                if returnImmediately { store.finishVisit(unit) }
                else { store.scheduleReturn(unit) }
            }
#endif
            store.settle(unit)
        } catch {
            unit.record = value.record
            unit.record.phase = .recovery
            unit.record.transfer = incoming.transfer
            unit.record.revision = incoming.revision
            unit.problem = error.localizedDescription
            unit.close()
            unit.persist()
            control("resend", unit)
            schedule(unit)
        }
        changed()
    }

    func changed() {
        store.objectWillChange.send()
#if os(watchOS)
        WatchLibrary.shared.objectWillChange.send()
        WatchActivityPublisher.publish()
#endif
    }
}
