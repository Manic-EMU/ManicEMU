//
//  WatchSyncClient.swift
//  ManicEmu Watch App
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
import WatchConnectivity

/// Watch side of Play on Apple Watch. Applies the phone catalog and returns saves and screenshots.
final class WatchSyncClient: NSObject, WCSessionDelegate {
    static let shared = WatchSyncClient()

    private var activated = false
    private var didReceiveCatalog = false
    private var remote = WatchSyncCatalog.empty
    private let library = WatchLibrary.shared

    private let vmuRetries = VMUTransferRetries()
    private var displayTimeout: Timer?
    private var displaySession = ""
    private var displaySequence: Int64 = -1

    private var displayActive = false
    private var viewingMirror = false

    func setViewingMirror(_ visible: Bool) {
        viewingMirror = visible
        requestDisplay(query: true)
    }

    func setDisplayActive(_ active: Bool) {
        guard displayActive != active else { return }
        displayActive = active
        if !active {
            viewingMirror = false
            clearDisplay()
        }
        requestDisplay()
    }

    private func clearDisplay(ended: Bool = false) {
        displayTimeout?.invalidate()
        displayTimeout = nil
        // Reopen a visible mirror on reconnect. Remember a manual dismissal
        // or a blocked presentation for the rest of the same DC session.
        if ended || library.showMirror { displaySession = "" }
        library.showMirror = false
        library.mirrorTitle = nil
    }

    private func requestDisplay(query: Bool = false) {
        guard activated, WCSession.default.isReachable else { return }
        var message: [String: Any] = ["vmuRequest": displayActive,
                                      "vmuFrames": displayActive && viewingMirror ? displaySession : ""]
        if query { message["vmuQuery"] = true }
        WCSession.default.sendMessage(message, replyHandler: nil)
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { DispatchQueue.main.async { WalkerLink.shared.retry() } }
        DispatchQueue.main.async { self.requestDisplay() }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if WalkerLink.shared.message(message) { return }
        if message["vmuQuery"] as? Bool == true {
            DispatchQueue.main.async { [weak self] in self?.requestDisplay(query: true) }
            return
        }
        guard let id = message["vmuSession"] as? String, let title = message["title"] as? String,
              let sequence = (message["sequence"] as? NSNumber)?.int64Value else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, sequence > self.displaySequence else { return }
            self.displaySequence = sequence
            if title.isEmpty {
                self.clearDisplay(ended: true)
                return
            }
            guard self.displayActive else { return }
            self.displayTimeout?.invalidate()
            if self.displaySession != id || self.library.mirrorTitle == nil {
                VMUDisplay.shared.frame = Data(count: 192)
                self.library.mirrorTitle = title
                // Keep the live card available without interrupting a local game or opening it on exit.
                self.library.showMirror = self.displaySession != id && self.library.playingGameId.isEmpty
                self.displaySession = id
            }
            if let streaming = message["streaming"] as? Bool, streaming != self.viewingMirror {
                self.requestDisplay(query: true)
            }
            if self.viewingMirror, let data = message["lcd"] as? Data, data.count == 192 {
                VMUDisplay.shared.frame = data
            }
            // A crashed or suspended phone cannot send its final close packet.
            self.displayTimeout = Timer.scheduledTimer(withTimeInterval: 9, repeats: false) { [weak self] _ in
                self?.clearDisplay()
            }
        }
    }

    func activate() {
        guard WCSession.isSupported() else {
            WatchSyncLog.watch("activate skipped: WatchConnectivity is not supported")
            return
        }
        let session = WCSession.default
        // Read session properties only after activation. Touching them here logs
        // "WCSession has not been activated" and "Application context data is nil".
        WatchSyncLog.watch("activate library=\(library.debugSnapshot())")
        session.delegate = self
        session.activate()
    }

    func setPlaying(_ id: String) {
        library.playingGameId = id
        publish()
    }

    func clearPlaying() {
        library.playingGameId = ""
        applyVMUFiles()
        publish()
        uploadChangedSaves()
        if library.pendingSaveGameId != nil {
            // The game screen presents the confirmation after it closes.
        }
    }

    func uploadSave(for id: String) {
        guard let game = library.game(id) else { return }
        let url = library.saveURL(for: game)
        let hash = library.hash(of: url)
        guard !hash.isEmpty else { return }
        let other = remote.games.first { $0.id == id }
        if hash == other?.saveHash || hash == other?.rejectedSaveHash {
            if hash == other?.saveHash, game.agreedSaveHash != hash {
                library.update(id) { $0.agreedSaveHash = hash }
            }
            return
        }
        if game.record.system == "vmu" {
            guard activated, let other, !other.playing, game.agreedSaveHash != hash,
                  remote.pendingVMUs?[id] != hash else { return }
            if WCSession.default.outstandingFileTransfers.contains(where: {
                $0.file.metadata?[WatchSyncMeta.gameId] as? String == id &&
                $0.file.metadata?[WatchSyncMeta.sha256] as? String == hash
            }) { return }
        }
        if remote.playingGameId == id { return }
        if library.pendingSaveGameId == id { return }
        // The phone changed this file. Sending ours back is what makes both sides ask forever.
        if game.agreedSaveHash == hash, let remoteHash = other?.saveHash, !remoteHash.isEmpty, remoteHash != hash {
            return
        }
        var record = game.record
        record.saveHash = hash
        var metadata = WatchSyncMeta.dictionary(game: record, kind: .save, fileName: url.lastPathComponent, hash: hash)
        if game.record.system == "vmu" { metadata["vmuBase"] = game.agreedSaveHash ?? "" }
        guard activated else {
            WatchSyncLog.watch("send save \(game.record.title) skipped: session is not activated")
            return
        }
        WatchSyncLog.watch("send save \(game.record.title) bytes=\(WatchSyncLog.byteCount(of: url)) hash=\(WatchSyncLog.shortHash(hash))")
        if game.record.system == "vmu" {
            let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("vmu-" + UUID().uuidString)
            do {
                let data = try Data(contentsOf: url)
                guard WatchSyncHash.sha256(of: data) == hash else { return }
                try data.write(to: snapshot, options: .atomic)
                WCSession.default.transferFile(snapshot, metadata: metadata)
            } catch { library.showToast(error.localizedDescription) }
        } else {
            WCSession.default.transferFile(url, metadata: metadata)
        }
    }

    func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?) {
#if !targetEnvironment(simulator)
        if WalkerLink.shared.finished(transfer, error: error) { return }
#endif
        guard let meta = transfer.file.metadata, meta[WatchSyncMeta.system] as? String == "vmu",
              let id = meta[WatchSyncMeta.gameId] as? String,
              let hash = meta[WatchSyncMeta.sha256] as? String else { return }
        if transfer.file.fileURL.lastPathComponent.hasPrefix("vmu-") {
            try? FileManager.default.removeItem(at: transfer.file.fileURL)
        }
        DispatchQueue.main.async { [weak self] in
            self?.vmuRetries.schedule(id: id, kind: "save", hash: hash, acknowledged: { [weak self] in
                guard let self, self.library.game(id) != nil else { return true }
                let phone = self.remote.games.first { $0.id == id }
                return phone?.saveHash == hash || phone?.rejectedSaveHash == hash || self.remote.pendingVMUs?[id] == hash
            }, retry: { [weak self] in
                guard let self, self.library.playingGameId != id else { return }
                self.uploadSave(for: id)
            })
        }
    }

    func uploadScreenshot(_ data: Data, gameId: String) {
        guard activated, let game = library.game(gameId) else {
            WatchSyncLog.watch("send screenshot skipped activated=\(activated) game=\(String(gameId.prefix(8)))")
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(gameId)-shot.jpg")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
        let metadata = WatchSyncMeta.dictionary(game: game.record, kind: .screenshot, fileName: "shot.jpg", hash: WatchSyncHash.sha256(of: data))
        WatchSyncLog.watch("send screenshot \(game.record.title) bytes=\(data.count)")
        WCSession.default.transferFile(url, metadata: metadata)
    }

    private func publish() {
        guard activated, WCSession.default.activationState == .activated else {
            WatchSyncLog.watch("publish skipped activated=\(activated) state=\(WCSession.default.activationState.rawValue)")
            return
        }
        var catalog = library.catalog()
        catalog.removedVMUs = remote.removedVMUs?.filter { library.game($0) == nil }
        do {
            try WCSession.default.updateApplicationContext([
                WatchSyncContext.watchCatalog: WatchSyncCodec.encode(catalog)
            ])
            WatchSyncLog.watch("publish \(catalog.debugSummary)")
        } catch {
            WatchSyncLog.watch("publish failed \(error.localizedDescription)")
        }
    }

    private func uploadChangedSaves() {
        for game in library.games where game.id != library.playingGameId {
            uploadSave(for: game.id)
        }
    }

    private func applyCatalog(_ catalog: WatchSyncCatalog) {
        remote = catalog
        didReceiveCatalog = true
        library.setAccent(catalog.accentHex)
        let allowed = Set(catalog.games.map(\.id))
        for id in catalog.removedVMUs ?? [] { retireVMU(id) }
        if catalog.removeVMUBIOS == true {
            let bios = library.firmwareDirectory.appendingPathComponent(VMUImage.firmwareName)
            if FileManager.default.fileExists(atPath: bios.path) {
                do { try FileManager.default.removeItem(at: bios) }
                catch { WatchSyncLog.watch("VMU BIOS removal failed: \(error)") }
            }
        }
        for game in library.games where game.record.system != "vmu" && !allowed.contains(game.id) {
            WatchSyncLog.watch("remove \(game.record.title) id=\(String(game.id.prefix(8)))")
            library.deleteGame(game.id)
        }
        for record in catalog.games where !isRetired(record.id) {
            _ = library.ensureGame(from: record)
        }
        applyVMUFiles()
        WatchSyncLog.watch("apply accent=\(catalog.accentHex) \(library.debugSnapshot())")
        uploadChangedSaves()
        publish()
    }

    private func moveInbox(_ file: WCSessionFile) -> (URL, [String: Any])? {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: file.fileURL, to: destination)
            return (destination, file.metadata ?? [:])
        } catch {
            WatchSyncLog.watch("inbox move failed \(error.localizedDescription)")
            return nil
        }
    }

    private func receive(url: URL, metadata: [String: Any]) {
        guard let kind = metadata[WatchSyncMeta.kind] as? String,
              let gameId = metadata[WatchSyncMeta.gameId] as? String,
              let system = metadata[WatchSyncMeta.system] as? String else {
            WatchSyncLog.watch("receive missing metadata bytes=\(WatchSyncLog.byteCount(of: url)) keys=\(metadata.keys.sorted())")
            try? FileManager.default.removeItem(at: url)
            return
        }
        let record = WatchSyncGame(id: gameId,
                                   title: metadata[WatchSyncMeta.title] as? String ?? "",
                                   system: system,
                                   dominantHex: metadata[WatchSyncMeta.dominantHex] as? String ?? "",
                                   romExtension: metadata[WatchSyncMeta.romExtension] as? String ?? "",
                                   saveExtension: metadata[WatchSyncMeta.saveExtension] as? String ?? WatchSyncSystems.saveExtension(for: system))
        if system == "vmu" {
            stageVMU(url, record: record, kind: kind, metadata: metadata)
            return
        }
        if didReceiveCatalog && !remote.games.contains(where: { $0.id == gameId }) {
            WatchSyncLog.watch("drop \(kind) \(record.title) not in the phone catalog")
            try? FileManager.default.removeItem(at: url)
            return
        }
        let game = library.ensureGame(from: record)
        let hash = metadata[WatchSyncMeta.sha256] as? String ?? ""
        switch kind {
        case WatchSyncKind.rom.rawValue:
            let stored = library.storeFile(url, to: library.romURL(for: game))
            if stored {
                library.update(gameId) { $0.record.romHash = hash }
            }
            WatchSyncLog.watch("store rom \(record.title) ok=\(stored) bytes=\(WatchSyncLog.byteCount(of: library.romURL(for: game))) ext=\(record.romExtension)")
        case WatchSyncKind.cover.rawValue:
            let stored = library.storeFile(url, to: library.coverURL(for: gameId))
            if stored {
                library.update(gameId) {
                    $0.record.coverHash = hash
                    if !record.dominantHex.isEmpty { $0.record.dominantHex = record.dominantHex }
                }
            }
            WatchSyncLog.watch("store cover \(record.title) ok=\(stored) color=\(record.dominantHex)")
        case WatchSyncKind.bios.rawValue:
            if let name = metadata[WatchSyncMeta.fileName] as? String {
                let destination = library.firmwareDirectory.appendingPathComponent(name)
                let stored = library.storeFile(url, to: destination)
                if stored { library.update(gameId) { $0.record.biosHash = hash } }
                WatchSyncLog.watch("store bios \(name) ok=\(stored) bytes=\(WatchSyncLog.byteCount(of: destination))")
            }
        case WatchSyncKind.save.rawValue:
            receiveSave(url, gameId: gameId, hash: hash)
        default:
            WatchSyncLog.watch("receive unknown kind \(kind)")
            try? FileManager.default.removeItem(at: url)
        }
        WatchSyncLog.watch("library \(library.debugSnapshot())")
        publish()
    }

    private func isRetired(_ id: String) -> Bool {
        id.hasPrefix("card-") && UserDefaults.standard.bool(forKey: "retired." + id)
    }

    private func retireVMU(_ id: String) {
        guard id.hasPrefix("card-"), UUID(uuidString: String(id.dropFirst(5))) != nil else { return }
        UserDefaults.standard.set(true, forKey: "retired." + id)
        if library.game(id) != nil { library.deleteGame(id) }
        try? FileManager.default.removeItem(at: inbox(for: id))
    }

    private func inbox(for id: String) -> URL {
        library.root.appendingPathComponent("VMU Inbox", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    // File transfers and application contexts have independent delivery schedules.
    private func stageVMU(_ url: URL, record: WatchSyncGame, kind: String, metadata: [String: Any]) {
        defer { try? FileManager.default.removeItem(at: url) }
        let id = record.id
        guard id.hasPrefix("card-"), UUID(uuidString: String(id.dropFirst(5))) != nil,
              !isRetired(id), record.saveExtension == "bin",
              let hash = metadata[WatchSyncMeta.sha256] as? String, !hash.isEmpty,
              library.hash(of: url) == hash else { return }
        switch kind {
        case "save":
            guard let bytes = try? Data(contentsOf: url), (try? VMUImage(bytes)) != nil else { return }
        case "bios":
            guard metadata[WatchSyncMeta.fileName] as? String == VMUImage.firmwareName,
                  VMUImage.validFirmware(url) else { return }
        default: return
        }
        do {
            let folder = inbox(for: id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(contentsOf: url).write(to: folder.appendingPathComponent(kind + "-" + hash), options: .atomic)
            applyVMUFiles()
            publish()
        } catch { library.showToast(error.localizedDescription) }
    }

    private func applyVMUFiles() {
        let fm = FileManager.default
        for record in remote.games where record.system == "vmu" && !isRetired(record.id) {
            guard let game = library.game(record.id) else { continue }
            let folder = inbox(for: game.id)
            guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for file in files {
                let name = file.lastPathComponent
                do {
                    if name == "bios-" + record.biosHash, remote.removeVMUBIOS != true {
                        guard library.hash(of: file) == record.biosHash, VMUImage.validFirmware(file) else { continue }
                        let bios = library.firmwareDirectory.appendingPathComponent(VMUImage.firmwareName)
                        try Data(contentsOf: file).write(to: bios, options: .atomic)
                        for card in library.games where card.record.system == "vmu" {
                            library.update(card.id) { $0.record.biosHash = record.biosHash }
                        }
                    } else if name == "save-" + record.saveHash {
                        guard library.playingGameId != game.id, !record.playing else { continue }
                        guard try receiveCard(file, game: game, record: record) else { continue }
                    } else {
                        // Expire superseded transfer snapshots, never the installed card.
                        guard let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                              date.timeIntervalSinceNow < -7 * 86400 else { continue }
                    }
                    try fm.removeItem(at: file)
                } catch { library.showToast(error.localizedDescription) }
            }
        }
    }

    private func receiveCard(_ url: URL, game: WatchStoredGame, record: WatchSyncGame) throws -> Bool {
        let data = try Data(contentsOf: url)
        guard WatchSyncHash.sha256(of: data) == record.saveHash, (try? VMUImage(data)) != nil else { return true }
        let destination = library.saveURL(for: game)
        let current = library.hash(of: destination)
        // An unreadable file is not an empty slot.
        if current.isEmpty && FileManager.default.fileExists(atPath: destination.path) { throw VMUImage.Failure.changed }
        guard current.isEmpty || current == record.saveHash || current == game.agreedSaveHash ||
                current == record.rejectedSaveHash else {
            uploadSave(for: game.id)
            return false
        }
        if current != record.saveHash { try data.write(to: destination, options: .atomic) }
        library.update(game.id) {
            $0.record.saveHash = record.saveHash
            $0.agreedSaveHash = record.saveHash
            $0.record.rejectedSaveHash = ""
        }
        return true
    }

    private func receiveSave(_ url: URL, gameId: String, hash: String) {
        guard let game = library.game(gameId) else {
            WatchSyncLog.watch("save \(String(gameId.prefix(8))) dropped: game is not in the library")
            try? FileManager.default.removeItem(at: url)
            return
        }
        let actual = library.hash(of: url)
        guard !hash.isEmpty, actual == hash else {
            WatchSyncLog.watch("save \(game.record.title) dropped: content hash \(WatchSyncLog.shortHash(actual)) does not match \(WatchSyncLog.shortHash(hash))")
            try? FileManager.default.removeItem(at: url)
            return
        }
        if hash == game.record.rejectedSaveHash {
            WatchSyncLog.watch("save \(game.record.title) dropped: this hash was rejected")
            try? FileManager.default.removeItem(at: url)
            return
        }
        let current = library.hash(of: library.saveURL(for: game))
        if current == hash {
            library.update(gameId) { $0.agreedSaveHash = hash }
            WatchSyncLog.watch("save \(game.record.title) unchanged")
            try? FileManager.default.removeItem(at: url)
            return
        }
        if current.isEmpty {
            let stored = library.storeFile(url, to: library.saveURL(for: game))
            if stored {
                library.update(gameId) {
                    $0.record.saveHash = hash
                    $0.record.rejectedSaveHash = ""
                    $0.agreedSaveHash = hash
                }
            }
            WatchSyncLog.watch("save \(game.record.title) write empty slot ok=\(stored)")
            return
        }
        let stored = library.storeFile(url, to: library.pendingSaveURL(for: gameId))
        library.pendingSaveGameId = gameId
        WatchSyncLog.watch("save \(game.record.title) pending ok=\(stored) playing=\(library.playingGameId == gameId || remote.playingGameId == gameId)")
    }

    func acceptPendingSave() {
        guard let id = library.pendingSaveGameId, let game = library.game(id) else { return }
        let pending = library.pendingSaveURL(for: id)
        if library.storeFile(pending, to: library.saveURL(for: game)) {
            let hash = library.hash(of: library.saveURL(for: game))
            library.update(id) {
                $0.record.saveHash = hash
                $0.record.rejectedSaveHash = ""
                $0.agreedSaveHash = hash
            }
        }
        library.pendingSaveGameId = nil
        publish()
    }

    func rejectPendingSave() {
        guard let id = library.pendingSaveGameId, library.game(id) != nil else { return }
        let pending = library.pendingSaveURL(for: id)
        let hash = library.hash(of: pending)
        library.update(id) { $0.record.rejectedSaveHash = hash }
        try? FileManager.default.removeItem(at: pending)
        library.pendingSaveGameId = nil
        publish()
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async {
            self.activated = activationState == .activated
            if self.activated { WalkerStore.shared.wake() }
            WatchSyncLog.watch("activated state=\(activationState.rawValue) companion=\(session.isCompanionAppInstalled) reachable=\(session.isReachable) error=\(error?.localizedDescription ?? "-")")
            if self.activated {
                self.publish()
                self.requestDisplay()
                if let raw = session.receivedApplicationContext[WatchSyncContext.iosCatalog] as? String,
                   let catalog = WatchSyncCodec.decode(raw) { self.applyCatalog(catalog) }
            }
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let raw = applicationContext[WatchSyncContext.iosCatalog] as? String,
              let catalog = WatchSyncCodec.decode(raw) else {
            WatchSyncLog.watch("context ignored keys=\(applicationContext.keys.sorted())")
            return
        }
        WatchSyncLog.watch("context \(catalog.debugSummary)")
        DispatchQueue.main.async { self.applyCatalog(catalog) }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if WalkerLink.shared.message(userInfo) { return }
        guard userInfo[WatchSyncUserInfo.op] as? String == WatchSyncUserInfo.delete,
              let id = userInfo[WatchSyncUserInfo.gameId] as? String else { return }
        DispatchQueue.main.async {
            WatchSyncLog.watch("delete \(String(id.prefix(8)))")
            if id.hasPrefix("card-") { self.retireVMU(id) }
            else { self.library.deleteGame(id) }
            self.publish()
        }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        if WalkerLink.shared.receive(file) { return }
        guard let moved = moveInbox(file) else { return }
        DispatchQueue.main.async { self.receive(url: moved.0, metadata: moved.1) }
    }
}
