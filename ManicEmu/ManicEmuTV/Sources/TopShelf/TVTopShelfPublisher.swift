//
//  TVTopShelfPublisher.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/24.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import TVServices
import RealmSwift

/// Renders Top Shelf images and writes them to the App Group. The extension never creates these files.
final class TVTopShelfPublisher {
    static let shared = TVTopShelfPublisher()

    private struct ShelfPlay {
        var id: String
        var library: String
        var hostId: String?
        var title: String
        var playedAt: Date
        var totalPlayDuration: Double
        var coverIdentity: String
        var wide: Bool
    }

    /// Text and file names for one ranked play. `wide` is already chosen.
    private struct DescribedPlay {
        var play: ShelfPlay
        var subtitle: String
        var caption: String
        var imageToken: String
        var image1x: String
        var image2x: String
        var coverFile: String
    }

    private var generation = 0
    private var launchFinished = false
    private var didWriteImage = false
    /// Keeps each cover request alive until its callback, including a synchronous one.
    private var coverViews: [String: UIImageView] = [:]
    private var coverChangeObserver: NSObjectProtocol?
    private var libraryMergeObserver: NSObjectProtocol?

    private init() {
        coverChangeObserver = NotificationCenter.default.addObserver(forName: R.NotificationName.GameCoverChange,
                                                                      object: nil,
                                                                      queue: .main) { [weak self] _ in
            self?.publish()
        }
        libraryMergeObserver = NotificationCenter.default.addObserver(forName: ManicTransferProtocol.libraryDidMerge,
                                                                       object: nil,
                                                                       queue: .main) { [weak self] _ in
            self?.publish()
        }
    }

    func markLaunchFinished() {
        launchFinished = true
    }

    /// Reads only the active library, keeps the other library's previous cards, and skips the write when nothing changed.
    func publish() {
        guard launchFinished else { return }
        DispatchQueue.main.async { [weak self] in
            self?.publishOnMain()
        }
    }

    private func publishOnMain() {
        generation += 1
        let token = generation
        didWriteImage = false
        coverViews.removeAll()
        guard ensureDirectory() else { return }
        let libraries = libraryCards()
        let plays = rankedPlays()
        // A saved cover is only for the library that is not open. The active library loads artwork again.
        let pending = plays.enumerated().filter { _, play in
            let described = describe(play)
            if reusable(described) != nil { return false }
            return canLoadFromActiveRealm(play)
        }
        guard !pending.isEmpty else {
            finish(plays, covers: [:], libraries: libraries, token: token)
            return
        }
        var loaded: [Int: UIImage] = [:]
        var remaining = pending.count
        for (index, play) in pending {
            let key = "\(token)-\(index)"
            guard let game = Database.realm.object(ofType: Game.self, forPrimaryKey: play.id) else {
                remaining -= 1
                if remaining == 0 {
                    finish(plays, covers: loaded, libraries: libraries, token: token)
                }
                continue
            }
            let view = UIImageView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            coverViews[key] = view
            view.setGameCover(game: game) { [weak self] image in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.coverViews[key] = nil
                    guard token == self.generation else { return }
                    loaded[index] = image
                    remaining -= 1
                    if remaining == 0 {
                        self.finish(plays, covers: loaded, libraries: libraries, token: token)
                    }
                }
            }
        }
    }

    /// Newest plays, capped by the snapshot limit. The active Realm replaces that library's stored cards, including after a purge.
    /// The other library is taken from the snapshot, so its Realm stays closed.
    private func rankedPlays() -> [ShelfPlay] {
        let stored = TopShelfSnapshot.load()?.recents ?? []
        var byKey: [String: ShelfPlay] = [:]
        func add(_ play: ShelfPlay) {
            let key = "\(play.library)|\(play.hostId ?? "")|\(play.id)"
            if let existing = byKey[key], existing.playedAt >= play.playedAt { return }
            byKey[key] = play
        }
        if let mode = TVStorage.shared.currentMode {
            let identity = libraryIdentity(mode)
            // A forgotten host is no longer a library, even if its Realm folder is still the open one.
            if remembers(library: identity.library, hostId: identity.hostId) {
                // Parentheses are required. A trailing closure inside `guard let` is not passed to `where`.
                let played = Database.realm.objects(Game.self)
                    .where({ !$0.isDeleted && $0.latestPlayDate != nil })
                    .sorted(byKeyPath: "latestPlayDate", ascending: false)
                for game in played.prefix(TopShelfSnapshot.recentLimit) {
                    guard let date = game.latestPlayDate else { continue }
                    add(ShelfPlay(id: game.id,
                                  library: identity.library,
                                  hostId: identity.hostId,
                                  title: game.displayName,
                                  playedAt: date,
                                  totalPlayDuration: game.totalPlayDuration,
                                  coverIdentity: coverIdentity(for: game),
                                  wide: false))
                }
            }
            for recent in stored where (recent.library != identity.library || recent.hostId != identity.hostId) && remembers(library: recent.library, hostId: recent.hostId) {
                add(storedPlay(recent))
            }
        } else {
            for recent in stored where remembers(library: recent.library, hostId: recent.hostId) {
                add(storedPlay(recent))
            }
        }
        return byKey.values.sorted { lhs, rhs in
            if lhs.playedAt != rhs.playedAt { return lhs.playedAt > rhs.playedAt }
            return lhs.id < rhs.id
        }.prefix(TopShelfSnapshot.recentLimit).enumerated().map { index, play in
            var ranked = play
            ranked.wide = index == 0
            return ranked
        }
    }

    private func storedPlay(_ recent: TopShelfSnapshot.Recent) -> ShelfPlay {
        ShelfPlay(id: recent.id,
                  library: recent.library,
                  hostId: recent.hostId,
                  title: recent.title,
                  playedAt: Date(timeIntervalSince1970: recent.playedAt),
                  totalPlayDuration: recent.totalPlayDuration,
                  coverIdentity: recent.coverIdentity,
                  wide: false)
    }

    /// Transfer cards survive only while that host is still paired.
    private func remembers(library: String, hostId: String?) -> Bool {
        guard library == TopShelfSnapshot.transferLibrary else { return true }
        guard let hostId else { return false }
        return TVTransferClient.shared.pairedHosts.contains { $0.hostId == hostId }
    }

    /// Matches the artwork `setGameCover` will draw, so a new cover changes the card identity.
    private func coverIdentity(for game: Game) -> String {
        if R.Style.GameCoverForceSquare, let data = game.icon?.storedData(), !data.isEmpty {
            return "icon:\(fingerprint(data))"
        }
        if let data = game.gameCover?.storedData(), !data.isEmpty {
            return "cover:\(fingerprint(data))"
        }
        if let url = game.onlineCoverUrl, !url.isEmpty {
            return "url:\(url)"
        }
        return "none"
    }

    private func fingerprint(_ data: Data) -> String {
        var hash: UInt64 = 5381
        for byte in data {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        hash = hash &+ UInt64(data.count)
        return String(hash, radix: 16)
    }

    private func describe(_ play: ShelfPlay) -> DescribedPlay {
        let ago = play.playedAt.timeAgo() ?? R.string.localizable.timeAgoMinuteFormat(1)
        let duration = Date.timeDuration(milliseconds: Int(play.totalPlayDuration))
        let full = R.string.localizable.readyGameInfoSubTitle(ago, duration)
        let subtitle = full.replacingOccurrences(of: " · ", with: "\n")
        let caption = full.components(separatedBy: " · ").first ?? full
        let drawn = play.wide ? subtitle : caption
        let imageToken = "\(play.id)|\(play.library)|\(play.playedAt.timeIntervalSince1970)|\(play.title)|\(play.wide)|\(drawn)|\(play.coverIdentity)|circle"
        let stem = "history-\(play.library)-\(play.hostId ?? "")-\(play.id)".topShelfToken
        let revision = imageToken.topShelfToken
        return DescribedPlay(play: play,
                             subtitle: subtitle,
                             caption: caption,
                             imageToken: imageToken,
                             image1x: "\(stem)-\(revision)-1x.png",
                             image2x: "\(stem)-\(revision)-2x.png",
                             coverFile: "\(stem)-cover.png")
    }

    private func canLoadFromActiveRealm(_ play: ShelfPlay) -> Bool {
        guard let mode = TVStorage.shared.currentMode else { return false }
        let identity = libraryIdentity(mode)
        return play.library == identity.library && play.hostId == identity.hostId
    }

    private func reusable(_ described: DescribedPlay) -> TopShelfSnapshot.Recent? {
        guard let existing = TopShelfSnapshot.load()?.recents.first(where: {
            $0.id == described.play.id &&
            $0.library == described.play.library &&
            $0.hostId == described.play.hostId &&
            $0.wide == described.play.wide &&
            $0.imageToken == described.imageToken
        }), filesExist(existing.image1x, existing.image2x) else { return nil }
        return existing
    }

    /// Keeps a previously drawn card when this publish cannot load artwork, and only if the shape still matches.
    private func previousPixels(_ described: DescribedPlay) -> TopShelfSnapshot.Recent? {
        guard let existing = TopShelfSnapshot.load()?.recents.first(where: {
            $0.id == described.play.id &&
            $0.library == described.play.library &&
            $0.hostId == described.play.hostId &&
            $0.wide == described.play.wide
        }), filesExist(existing.image1x, existing.image2x) else { return nil }
        return existing
    }

    private func finish(_ plays: [ShelfPlay],
                        covers: [Int: UIImage],
                        libraries: [TopShelfSnapshot.LibraryCard],
                        token: Int) {
        guard token == generation else { return }
        var recents: [TopShelfSnapshot.Recent] = []
        for (index, play) in plays.enumerated() {
            let described = describe(play)
            if let existing = reusable(described) {
                recents.append(existing)
                continue
            }
            if let cover = covers[index] ?? coverImage(named: described.coverFile) {
                let artwork = cover.cgImage == nil
                    ? UIImage.placeHolder(preferenceSize: CGSize(width: 360, height: 360))
                    : cover
                saveCover(artwork, named: described.coverFile)
                recents.append(render(described, cover: artwork))
                continue
            }
            if let previous = previousPixels(described) {
                recents.append(previous)
            }
        }
        write(recents: recents, libraries: libraries, token: token)
    }

    private func render(_ described: DescribedPlay, cover: UIImage) -> TopShelfSnapshot.Recent {
        let images: TVTopShelfCardRenderer.ImagePair
        if described.play.wide {
            images = TVTopShelfCardRenderer.historyCard(size: imageSize(for: .hdtv),
                                                        title: described.play.title,
                                                        subtitle: described.subtitle,
                                                        cover: cover,
                                                        library: described.play.library)
        } else {
            images = TVTopShelfCardRenderer.recentSquareCard(size: imageSize(for: .square),
                                                             caption: described.caption,
                                                             cover: cover,
                                                             library: described.play.library)
        }
        write(images.image1x, named: described.image1x)
        write(images.image2x, named: described.image2x)
        return TopShelfSnapshot.Recent(id: described.play.id,
                                       library: described.play.library,
                                       hostId: described.play.hostId,
                                       title: described.play.title,
                                       playedAt: described.play.playedAt.timeIntervalSince1970,
                                       totalPlayDuration: described.play.totalPlayDuration,
                                       imageToken: described.imageToken,
                                       image1x: described.image1x,
                                       image2x: described.image2x,
                                       wide: described.play.wide,
                                       coverFile: described.coverFile,
                                       coverIdentity: described.play.coverIdentity)
    }

    private func coverImage(named name: String) -> UIImage? {
        guard !name.isEmpty,
              let url = TopShelfSnapshot.fileURL(named: name),
              let data = try? Data(contentsOf: url),
              let image = UIImage(data: data),
              image.cgImage != nil else { return nil }
        return image
    }

    private func saveCover(_ image: UIImage, named name: String) {
        guard !name.isEmpty, let data = image.pngData() else { return }
        guard let url = TopShelfSnapshot.fileURL(named: name) else { return }
        do {
            try write(data, to: url)
        } catch {
            Log.error("Top Shelf cover failed: \(url.path) \(error.localizedDescription)")
        }
    }

    private func libraryCards() -> [TopShelfSnapshot.LibraryCard] {
        [
            libraryCard(name: TopShelfSnapshot.transferLibrary,
                        title: R.string.localizable.tvModeTransferTitle(),
                        detail: R.string.localizable.tvModeTransferDetail(),
                        symbol: "iphone.case",
                        fallback: "iphone",
                        accent: R.Color.Indigo.forceStyle(.light)),
            libraryCard(name: TopShelfSnapshot.localLibrary,
                        title: R.string.localizable.tvModeLocalTitle(),
                        detail: R.string.localizable.tvModeLocalDetail(),
                        symbol: "externaldrive.fill",
                        fallback: "externaldrive.fill",
                        accent: R.Color.Green.forceStyle(.light))
        ]
    }

    private func libraryCard(name: String,
                             title: String,
                             detail: String,
                             symbol: String,
                             fallback: String,
                             accent: UIColor) -> TopShelfSnapshot.LibraryCard {
        let token = "\(title)\n\(detail)"
        let names = (image1x: "library-\(name)-1x.png", image2x: "library-\(name)-2x.png")
        if let existing = TopShelfSnapshot.load()?.libraries.first(where: { $0.name == name && $0.imageToken == token }),
           filesExist(existing.image1x, existing.image2x) {
            return existing
        }
        let images = TVTopShelfCardRenderer.libraryCard(size: imageSize(for: .square),
                                                        title: title,
                                                        detail: detail,
                                                        symbolName: symbol,
                                                        fallbackSymbol: fallback,
                                                        accent: accent)
        write(images.image1x, named: names.image1x)
        write(images.image2x, named: names.image2x)
        return TopShelfSnapshot.LibraryCard(name: name,
                                            title: title,
                                            imageToken: token,
                                            image1x: names.image1x,
                                            image2x: names.image2x)
    }

    private func write(recents: [TopShelfSnapshot.Recent], libraries: [TopShelfSnapshot.LibraryCard], token: Int) {
        guard token == generation else { return }
        let snapshot = TopShelfSnapshot(historyTitle: R.string.localizable.topShelfHistoryTitle(),
                                        libraryTitle: R.string.localizable.topShelfLibraryTitle(),
                                        recents: recents,
                                        libraries: libraries)
        let changed = snapshot != TopShelfSnapshot.load() || didWriteImage
        didWriteImage = false
        guard changed,
              let url = TopShelfSnapshot.fileURL(named: TopShelfSnapshot.fileName),
              let data = try? JSONEncoder().encode(snapshot) else { return }
        do {
            try write(data, to: url)
            removeUnreferencedFiles(keeping: snapshot)
            TVTopShelfContentProvider.topShelfContentDidChange()
        } catch {
            Log.error("Top Shelf snapshot failed: \(error.localizedDescription)")
        }
    }

    /// Drops card and cover files the new snapshot no longer names, including deleted games.
    private func removeUnreferencedFiles(keeping snapshot: TopShelfSnapshot) {
        guard let directory = TopShelfSnapshot.directoryURL(),
              let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        var keep: Set<String> = [TopShelfSnapshot.fileName]
        for recent in snapshot.recents {
            keep.insert(recent.image1x)
            keep.insert(recent.image2x)
            if !recent.coverFile.isEmpty { keep.insert(recent.coverFile) }
        }
        for card in snapshot.libraries {
            keep.insert(card.image1x)
            keep.insert(card.image2x)
        }
        for url in urls where !keep.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func ensureDirectory() -> Bool {
        guard let directory = TopShelfSnapshot.directoryURL() else {
            Log.error("Top Shelf app group is unavailable")
            return false
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return true
        } catch {
            Log.error("Top Shelf directory failed: \(directory.path) \(error.localizedDescription)")
            return false
        }
    }

    private func write(_ image: UIImage, named name: String) {
        guard let url = TopShelfSnapshot.fileURL(named: name), let data = image.pngData() else { return }
        do {
            try write(data, to: url)
            didWriteImage = true
        } catch {
            Log.error("Top Shelf image failed: \(url.path) \(error.localizedDescription)")
        }
    }

    /// `Data.write(options: .atomic)` reports a new file's name as a missing folder. Write beside it, then move.
    private func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: temporary)
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private func filesExist(_ names: String...) -> Bool {
        names.allSatisfy { name in
            guard let url = TopShelfSnapshot.fileURL(named: name) else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    private func imageSize(for shape: TVTopShelfSectionedItem.ImageShape) -> CGSize {
        let size = TVTopShelfSectionedContent.imageSize(for: shape)
        if size.width > 0, size.height > 0 { return size }
        switch shape {
        case .square: return CGSize(width: 608, height: 608)
        case .hdtv: return CGSize(width: 908, height: 512)
        default: return CGSize(width: 404, height: 608)
        }
    }

    private func libraryIdentity(_ mode: TVStorageMode) -> (library: String, hostId: String?) {
        switch mode {
        case .local:
            return (TopShelfSnapshot.localLibrary, nil)
        case .transfer(let hostId):
            return (TopShelfSnapshot.transferLibrary, hostId)
        }
    }
}
