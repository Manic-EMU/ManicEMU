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
            if hash == other?.saveHash {
                library.update(id) { $0.agreedSaveHash = hash }
            }
            return
        }
        if remote.playingGameId == id { return }
        if library.pendingSaveGameId == id { return }
        // The phone changed this file. Sending ours back is what makes both sides ask forever.
        if game.agreedSaveHash == hash, let remoteHash = other?.saveHash, !remoteHash.isEmpty, remoteHash != hash {
            return
        }
        var record = game.record
        record.saveHash = hash
        let metadata = WatchSyncMeta.dictionary(game: record, kind: .save, fileName: url.lastPathComponent, hash: hash)
        guard activated else {
            WatchSyncLog.watch("send save \(game.record.title) skipped: session is not activated")
            return
        }
        WatchSyncLog.watch("send save \(game.record.title) bytes=\(WatchSyncLog.byteCount(of: url)) hash=\(WatchSyncLog.shortHash(hash))")
        WCSession.default.transferFile(url, metadata: metadata)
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
        let catalog = library.catalog()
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
        for game in library.games where !allowed.contains(game.id) {
            WatchSyncLog.watch("remove \(game.record.title) id=\(String(game.id.prefix(8)))")
            library.deleteGame(game.id)
        }
        for record in catalog.games {
            _ = library.ensureGame(from: record)
        }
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
                library.update(gameId) { $0.record.biosHash = hash }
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
        guard let id = library.pendingSaveGameId, let game = library.game(id) else { return }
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
            WatchSyncLog.watch("activated state=\(activationState.rawValue) companion=\(session.isCompanionAppInstalled) reachable=\(session.isReachable) error=\(error?.localizedDescription ?? "-")")
            if self.activated { self.publish() }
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
        guard userInfo[WatchSyncUserInfo.op] as? String == WatchSyncUserInfo.delete,
              let id = userInfo[WatchSyncUserInfo.gameId] as? String else { return }
        DispatchQueue.main.async {
            WatchSyncLog.watch("delete \(String(id.prefix(8)))")
            self.library.deleteGame(id)
            self.publish()
        }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let moved = moveInbox(file) else { return }
        DispatchQueue.main.async { self.receive(url: moved.0, metadata: moved.1) }
    }
}
