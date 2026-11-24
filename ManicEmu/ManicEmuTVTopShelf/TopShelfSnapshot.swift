//
//  TopShelfSnapshot.swift
//  ManicEmuTVTopShelf
//
//  Created by Daiuno on 2026/11/24.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Files the tvOS app writes into the shared App Group. The Top Shelf extension only reads them.
struct TopShelfSnapshot: Codable, Equatable {
    struct Recent: Codable, Equatable {
        /// Realm primary key of the game.
        var id: String
        /// `local` or `transfer`.
        var library: String
        /// Saved host for a transfer game. Nil for the local library.
        var hostId: String?
        var title: String
        /// `latestPlayDate` as seconds since 1970, used to pick the newer play.
        var playedAt: TimeInterval
        /// Milliseconds, so a stored card can rebuild the wide subtitle without opening its Realm.
        var totalPlayDuration: Double
        /// Changes whenever the rendered card would change, including play time, shape, and cover.
        var imageToken: String
        var image1x: String
        var image2x: String
        /// The newest play is the wide card. The rest use the square library size.
        var wide: Bool
        /// Source artwork, so a later publish can redraw this game without opening its Realm.
        var coverFile: String
        /// What `setGameCover` would show: icon bytes, cover bytes, an online URL, or none.
        var coverIdentity: String

        init(id: String,
             library: String,
             hostId: String?,
             title: String,
             playedAt: TimeInterval,
             totalPlayDuration: Double,
             imageToken: String,
             image1x: String,
             image2x: String,
             wide: Bool,
             coverFile: String,
             coverIdentity: String) {
            self.id = id
            self.library = library
            self.hostId = hostId
            self.title = title
            self.playedAt = playedAt
            self.totalPlayDuration = totalPlayDuration
            self.imageToken = imageToken
            self.image1x = image1x
            self.image2x = image2x
            self.wide = wide
            self.coverFile = coverFile
            self.coverIdentity = coverIdentity
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            library = try container.decode(String.self, forKey: .library)
            hostId = try container.decodeIfPresent(String.self, forKey: .hostId)
            title = try container.decode(String.self, forKey: .title)
            playedAt = try container.decode(TimeInterval.self, forKey: .playedAt)
            totalPlayDuration = try container.decodeIfPresent(Double.self, forKey: .totalPlayDuration) ?? 0
            imageToken = try container.decode(String.self, forKey: .imageToken)
            image1x = try container.decode(String.self, forKey: .image1x)
            image2x = try container.decode(String.self, forKey: .image2x)
            // Older snapshots stored one wide card and had no cover file.
            wide = try container.decodeIfPresent(Bool.self, forKey: .wide) ?? true
            coverFile = try container.decodeIfPresent(String.self, forKey: .coverFile) ?? ""
            coverIdentity = try container.decodeIfPresent(String.self, forKey: .coverIdentity) ?? ""
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(library, forKey: .library)
            try container.encodeIfPresent(hostId, forKey: .hostId)
            try container.encode(title, forKey: .title)
            try container.encode(playedAt, forKey: .playedAt)
            try container.encode(totalPlayDuration, forKey: .totalPlayDuration)
            try container.encode(imageToken, forKey: .imageToken)
            try container.encode(image1x, forKey: .image1x)
            try container.encode(image2x, forKey: .image2x)
            try container.encode(wide, forKey: .wide)
            try container.encode(coverFile, forKey: .coverFile)
            try container.encode(coverIdentity, forKey: .coverIdentity)
        }

        private enum CodingKeys: String, CodingKey {
            case id, library, hostId, title, playedAt, totalPlayDuration, imageToken, image1x, image2x, wide, coverFile, coverIdentity
        }
    }

    struct LibraryCard: Codable, Equatable {
        /// `local` or `transfer`.
        var name: String
        var title: String
        var imageToken: String
        var image1x: String
        var image2x: String
    }

    static let localLibrary = "local"
    static let transferLibrary = "transfer"
    static let fileName = "snapshot.json"
    static let recentLimit = 3

    var historyTitle: String
    var libraryTitle: String
    var recents: [Recent]
    var libraries: [LibraryCard]

    init(historyTitle: String, libraryTitle: String, recents: [Recent], libraries: [LibraryCard]) {
        self.historyTitle = historyTitle
        self.libraryTitle = libraryTitle
        self.recents = recents
        self.libraries = libraries
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        historyTitle = try container.decode(String.self, forKey: .historyTitle)
        libraryTitle = try container.decode(String.self, forKey: .libraryTitle)
        libraries = try container.decodeIfPresent([LibraryCard].self, forKey: .libraries) ?? []
        if let recents = try container.decodeIfPresent([Recent].self, forKey: .recents) {
            self.recents = recents
        } else if let recent = try container.decodeIfPresent(Recent.self, forKey: .recent) {
            self.recents = [recent]
        } else {
            self.recents = []
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(historyTitle, forKey: .historyTitle)
        try container.encode(libraryTitle, forKey: .libraryTitle)
        try container.encode(recents, forKey: .recents)
        try container.encode(libraries, forKey: .libraries)
    }

    private enum CodingKeys: String, CodingKey {
        case historyTitle, libraryTitle, recent, recents, libraries
    }

    static func load() -> TopShelfSnapshot? {
        guard let url = fileURL(named: fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TopShelfSnapshot.self, from: data)
    }

    static func directoryURL() -> URL? {
        // tvOS only allows writes under Library/Caches in an app group. The root and Application Support are denied.
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.aoshuang.manicemu")?
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Caches", isDirectory: true)
    }

    static func fileURL(named name: String) -> URL? {
        directoryURL()?.appendingPathComponent(name)
    }
}

enum TopShelfLink {
    case play(id: String, library: String, hostId: String?)
    case library(name: String)

    private static let scheme = "manicemu"
    private static let linkHost = "topshelf"

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.linkHost
        switch self {
        case .play(let id, let library, let hostId):
            components.path = "/play"
            var items = [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "library", value: library)
            ]
            if let hostId {
                items.append(URLQueryItem(name: "host", value: hostId))
            }
            components.queryItems = items
        case .library(let name):
            components.path = "/library"
            components.queryItems = [URLQueryItem(name: "name", value: name)]
        }
        return components.url!
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme, url.host == Self.linkHost else { return nil }
        let path = url.path
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        if path == "/play" || path == "play" {
            guard let id = value("id"), !id.isEmpty,
                  let library = value("library"),
                  library == TopShelfSnapshot.localLibrary || library == TopShelfSnapshot.transferLibrary else { return nil }
            self = .play(id: id, library: library, hostId: value("host"))
        } else if path == "/library" || path == "library" {
            guard let name = value("name"),
                  name == TopShelfSnapshot.localLibrary || name == TopShelfSnapshot.transferLibrary else { return nil }
            self = .library(name: name)
        } else {
            return nil
        }
    }
}

extension String {
    /// Stable across launches, unlike `hashValue`, so tvOS can tell a new card from a cached one.
    var topShelfToken: String {
        var hash: UInt64 = 5381
        for byte in utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return String(hash, radix: 16)
    }
}
