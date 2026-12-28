//
//  OnlineCoverManager.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/5/8.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later


import Foundation
import ImageIO
import zlib
import IceCream
import SQLite
import Kingfisher

/// Platform ids match `PLATFORMS` in `Scripts/build_boxarts_db.py`. Do not renumber shipped ids.
fileprivate enum BoxartPlatform: Int, CaseIterable {
    case nintendo3DS = 1
    case nintendoDS = 2
    case gameBoyAdvance = 3
    case gameBoyColor = 4
    case gameBoy = 5
    case nes = 6
    case fds = 7
    case snes = 8
    case psp = 9
    case megaDrive = 10
    case megaCD = 11
    case thirtyTwoX = 12
    case gameGear = 13
    case masterSystem = 14
    case sg1000 = 15
    case saturn = 16
    case nintendo64 = 17
    case virtualBoy = 18
    case pokemonMini = 19
    case playStation = 20
    case dreamcast = 21
    case naomi = 22
    case atomiswave = 23
    case mame = 24
    case atari2600 = 25
    case atari5200 = 26
    case atari7800 = 27
    case jaguar = 28
    case lynx = 29
    case xbox360 = 30
    case doom = 31
    case dos = 32
    case xbox = 33
    case playStation2 = 34
    case gameCube = 35
    case wii = 36
    case pcEngine = 37
    case pcEngineCD = 38
    case superGrafx = 39
    case neoGeoPocket = 40
    case neoGeoPocketColor = 41
    case wonderSwanColor = 42
    case wonderSwan = 43
    case commodore64 = 44
    case amiga = 45
    case wiiU = 46
    
    var folder: String { record.folder }
    var repo: String { record.repo }
    
    init?(repo: String) {
        guard let match = Self.allCases.first(where: { $0.repo == repo }) else { return nil }
        self = match
    }
    
    init?(folder: String) {
        guard let match = Self.allCases.first(where: { $0.folder == folder }) else { return nil }
        self = match
    }
    
    static func resolve(gameType: GameType, isNaomi: Bool, isAtomiswave: Bool) -> BoxartPlatform? {
        switch gameType {
        case ._3ds: return .nintendo3DS
        case .ds: return .nintendoDS
        case .gba: return .gameBoyAdvance
        case .gbc: return .gameBoyColor
        case .gb, .chm: return .gameBoy
        case .nes: return .nes
        case .fds: return .fds
        case .snes: return .snes
        case .psp: return .psp
        case .md: return .megaDrive
        case .mcd: return .megaCD
        case ._32x: return .thirtyTwoX
        case .gg: return .gameGear
        case .ms: return .masterSystem
        case .sg1000: return .sg1000
        case .ss: return .saturn
        case .n64: return .nintendo64
        case .vb: return .virtualBoy
        case .pm: return .pokemonMini
        case .ps1: return .playStation
        case .dc: return .dreamcast
        case .arcade:
            if isNaomi { return .naomi }
            if isAtomiswave { return .atomiswave }
            return .mame
        case .a2600: return .atari2600
        case .a5200: return .atari5200
        case .a7800: return .atari7800
        case .jaguar: return .jaguar
        case .lynx: return .lynx
        case .xbox360: return .xbox360
        case .doom: return .doom
        case .dos, .win95, .win98: return .dos
        case .xbox: return .xbox
        case .ps2: return .playStation2
        case .ngc: return .gameCube
        case .wii: return .wii
        case .pce, .turbografx_16: return .pcEngine
        case .turbografx_cd: return .pcEngineCD
        case .supergrafx: return .superGrafx
        case .ngp: return .neoGeoPocket
        case .ngpc: return .neoGeoPocketColor
        case .wsc: return .wonderSwanColor
        case .ws: return .wonderSwan
        case .c64: return .commodore64
        case .amiga: return .amiga
        case .wiiu: return .wiiU
        default: return nil
        }
    }
    
    /// Some ROM sets use the same extension for both generations of a handheld.
    static func alternate(for gameType: GameType) -> BoxartPlatform? {
        switch gameType {
        case .ws: return .wonderSwanColor
        case .wsc: return .wonderSwan
        case .gb: return .gameBoyColor
        case .gbc: return .gameBoy
        case .ngp: return .neoGeoPocketColor
        case .ngpc: return .neoGeoPocket
        default: return nil
        }
    }

    private var record: (folder: String, repo: String) {
        switch self {
        case .nintendo3DS: return ("Nintendo - Nintendo 3DS", "Nintendo_-_Nintendo_3DS")
        case .nintendoDS: return ("Nintendo - Nintendo DS", "Nintendo_-_Nintendo_DS")
        case .gameBoyAdvance: return ("Nintendo - Game Boy Advance", "Nintendo_-_Game_Boy_Advance")
        case .gameBoyColor: return ("Nintendo - Game Boy Color", "Nintendo_-_Game_Boy_Color")
        case .gameBoy: return ("Nintendo - Game Boy", "Nintendo_-_Game_Boy")
        case .nes: return ("Nintendo - Nintendo Entertainment System", "Nintendo_-_Nintendo_Entertainment_System")
        case .fds: return ("Nintendo - Family Computer Disk System", "Nintendo_-_Family_Computer_Disk_System")
        case .snes: return ("Nintendo - Super Nintendo Entertainment System", "Nintendo_-_Super_Nintendo_Entertainment_System")
        case .psp: return ("Sony - PlayStation Portable", "Sony_-_PlayStation_Portable")
        case .megaDrive: return ("Sega - Mega Drive - Genesis", "Sega_-_Mega_Drive_-_Genesis")
        case .megaCD: return ("Sega - Mega-CD - Sega CD", "Sega_-_Mega-CD_-_Sega_CD")
        case .thirtyTwoX: return ("Sega - 32X", "Sega_-_32X")
        case .gameGear: return ("Sega - Game Gear", "Sega_-_Game_Gear")
        case .masterSystem: return ("Sega - Master System - Mark III", "Sega_-_Master_System_-_Mark_III")
        case .sg1000: return ("Sega - SG-1000", "Sega_-_SG-1000")
        case .saturn: return ("Sega - Saturn", "Sega_-_Saturn")
        case .nintendo64: return ("Nintendo - Nintendo 64", "Nintendo_-_Nintendo_64")
        case .virtualBoy: return ("Nintendo - Virtual Boy", "Nintendo_-_Virtual_Boy")
        case .pokemonMini: return ("Nintendo - Pokemon Mini", "Nintendo_-_Pokemon_Mini")
        case .playStation: return ("Sony - PlayStation", "Sony_-_PlayStation")
        case .dreamcast: return ("Sega - Dreamcast", "Sega_-_Dreamcast")
        case .naomi: return ("Sega - Naomi", "Sega_-_Naomi")
        case .atomiswave: return ("Atomiswave", "Atomiswave")
        case .mame: return ("MAME", "MAME")
        case .atari2600: return ("Atari - 2600", "Atari_-_2600")
        case .atari5200: return ("Atari - 5200", "Atari_-_5200")
        case .atari7800: return ("Atari - 7800", "Atari_-_7800")
        case .jaguar: return ("Atari - Jaguar", "Atari_-_Jaguar")
        case .lynx: return ("Atari - Lynx", "Atari_-_Lynx")
        case .xbox360: return ("Microsoft - Xbox 360", "Microsoft_-_Xbox_360")
        case .doom: return ("DOOM", "DOOM")
        case .dos: return ("DOS", "DOS")
        case .xbox: return ("Microsoft - Xbox", "Microsoft_-_Xbox")
        case .playStation2: return ("Sony - PlayStation 2", "Sony_-_PlayStation_2")
        case .gameCube: return ("Nintendo - GameCube", "Nintendo_-_GameCube")
        case .wii: return ("Nintendo - Wii", "Nintendo_-_Wii")
        case .pcEngine: return ("NEC - PC Engine - TurboGrafx 16", "NEC_-_PC_Engine_-_TurboGrafx_16")
        case .pcEngineCD: return ("NEC - PC Engine CD - TurboGrafx-CD", "NEC_-_PC_Engine_CD_-_TurboGrafx-CD")
        case .superGrafx: return ("NEC - PC Engine SuperGrafx", "NEC_-_PC_Engine_SuperGrafx")
        case .neoGeoPocket: return ("SNK - Neo Geo Pocket", "SNK_-_Neo_Geo_Pocket")
        case .neoGeoPocketColor: return ("SNK - Neo Geo Pocket Color", "SNK_-_Neo_Geo_Pocket_Color")
        case .wonderSwanColor: return ("Bandai - WonderSwan Color", "Bandai_-_WonderSwan_Color")
        case .wonderSwan: return ("Bandai - WonderSwan", "Bandai_-_WonderSwan")
        case .commodore64: return ("Commodore - 64", "Commodore_-_64")
        case .amiga: return ("Commodore - Amiga", "Commodore_-_Amiga")
        case .wiiU: return ("Nintendo - Wii U", "Nintendo_-_Wii_U")
        }
    }
}

fileprivate struct OnlineCoverFile {
    var repo: String
    var folder: String
    var fileName: String
}

fileprivate enum OnlineCoverProvider {
    case jsDelivr
    case libretro
    case githubRaw
    case indexedRevision
    
    func url(for file: OnlineCoverFile) -> URL? {
        switch self {
        case .jsDelivr:
            let root = "https://cdn.jsdelivr.net/gh/libretro-thumbnails/\(file.repo)@master/Named_Boxarts"
            return URL(string: root).map { OnlineCoverDownload.appendingRelativePath(file.fileName, to: $0) }
        case .libretro:
            guard let root = URL(string: "https://thumbnails.libretro.com") else { return nil }
            let directory = root
                .appendingPathComponent(file.folder)
                .appendingPathComponent("Named_Boxarts")
            return OnlineCoverDownload.appendingRelativePath(file.fileName, to: directory)
        case .githubRaw, .indexedRevision:
            let revision: String
            if self == .indexedRevision {
                guard let indexed = BoxartIndex.revision(repo: file.repo) else { return nil }
                revision = indexed
            } else {
                revision = "master"
            }
            let root = "https://raw.githubusercontent.com/libretro-thumbnails/\(file.repo)/\(revision)/Named_Boxarts"
            return URL(string: root).map { OnlineCoverDownload.appendingRelativePath(file.fileName, to: $0) }
        }
    }
}

fileprivate enum OnlineCoverDownload {
    /// First entry is stored on the game and requested first. Move one to the front to switch hosts.
    static var providers: [OnlineCoverProvider] = [.jsDelivr, .libretro, .githubRaw, .indexedRevision]
    
    static func primaryURL(repo: String, folder: String, fileName: String) -> URL? {
        let file = OnlineCoverFile(repo: repo, folder: folder, fileName: fileName)
        return providers.first?.url(for: file)
    }
    
    static func candidateURLs(for file: OnlineCoverFile) -> [URL] {
        providers.compactMap { $0.url(for: file) }
    }
    
    static func coverFile(from url: URL) -> OnlineCoverFile? {
        guard let host = url.host?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let namedIndex = parts.firstIndex(of: "Named_Boxarts"),
              namedIndex > 0,
              namedIndex + 1 < parts.count else { return nil }
        let fileName = parts[(namedIndex + 1)...].joined(separator: "/")
        guard !fileName.isEmpty else { return nil }
        let parent = parts[namedIndex - 1]
        switch host {
        case "cdn.jsdelivr.net":
            guard parts.first == "gh", parts.dropFirst().first == "libretro-thumbnails" else { return nil }
            guard let at = parent.lastIndex(of: "@") else { return nil }
            let repo = String(parent[..<at])
            guard let platform = BoxartPlatform(repo: repo) else { return nil }
            return OnlineCoverFile(repo: platform.repo, folder: platform.folder, fileName: fileName)
        case "thumbnails.libretro.com":
            guard let platform = BoxartPlatform(folder: parent) else { return nil }
            return OnlineCoverFile(repo: platform.repo, folder: platform.folder, fileName: fileName)
        case "raw.githubusercontent.com":
            guard namedIndex == 3, parts[0] == "libretro-thumbnails",
                  let platform = BoxartPlatform(repo: parts[1]),
                  parts[2] == "master" || parts[2] == BoxartIndex.revision(repo: platform.repo) else { return nil }
            return OnlineCoverFile(repo: platform.repo, folder: platform.folder, fileName: fileName)
        default:
            return nil
        }
    }
    
    static func appendingRelativePath(_ relative: String, to url: URL) -> URL {
        relative.split(separator: "/", omittingEmptySubsequences: false).reduce(url) { partial, component in
            partial.appendingPathComponent(String(component))
        }
    }
}

/// Rewrites known cover hosts for every Kingfisher download, then tries the next host after a failure.
fileprivate final class OnlineCoverURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handledKey = "OnlineCoverURLProtocolHandled"
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()
    
    private static let maxReferenceHops = 4
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp"]
    
    private let stateLock = NSLock()
    private var activeTask: URLSessionTask?
    private var stopped = false
    
    override class func canInit(with request: URLRequest) -> Bool {
        guard URLProtocol.property(forKey: handledKey, in: request) == nil else { return false }
        guard let url = request.url else { return false }
        return OnlineCoverDownload.coverFile(from: url) != nil
    }
    
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }
    
    override func startLoading() {
        guard let url = request.url, let file = OnlineCoverDownload.coverFile(from: url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let candidates = OnlineCoverDownload.candidateURLs(for: file)
        guard !candidates.isEmpty else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        load(candidates, index: 0, lastError: URLError(.badServerResponse), hop: 0, missingFile: file)
    }
    
    override func stopLoading() {
        stateLock.lock()
        stopped = true
        activeTask?.cancel()
        activeTask = nil
        stateLock.unlock()
    }
    
    private func load(_ urls: [URL], index: Int, lastError: Error, hop: Int,
                      missingFile: OnlineCoverFile? = nil, sawNotFound: Bool = false) {
        stateLock.lock()
        let cancelled = stopped
        stateLock.unlock()
        guard !cancelled else { return }
        guard index < urls.count else {
            // A renamed file can return 403 on a CDN and 404 on the origin.
            // Require at least one 404 before trying a compatible filename once.
            if sawNotFound, let missingFile, let replacement = BoxartIndex.replacement(for: missingFile) {
                load(OnlineCoverDownload.candidateURLs(for: replacement), index: 0, lastError: lastError, hop: 0)
                return
            }
            #if DEBUG
            Log.debug("[OnlineCover] all hosts failed: \(lastError)")
            #endif
            finishFailure(lastError)
            return
        }
        let url = urls[index]
        var next = request
        next.url = url
        let task = Self.session.dataTask(with: next) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                if (error as? URLError)?.code == .cancelled {
                    #if DEBUG
                    Log.debug("[OnlineCover] cancelled: \(url.absoluteString)")
                    #endif
                    return
                }
                #if DEBUG
                Log.debug("[OnlineCover] failed: \(url.absoluteString) \(error.localizedDescription)")
                #endif
                self.load(urls, index: index + 1, lastError: error, hop: hop)
                return
            }
            if let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let data, !data.isEmpty {
                if Self.isImageData(data) {
                    #if DEBUG
                    Log.debug("[OnlineCover] success: \(url.absoluteString) status \(http.statusCode), \(data.count) bytes")
                    #endif
                    self.finishSuccess(response: http, data: data)
                    return
                }
                // Git stores duplicate covers as a symlink or a tiny text file naming the real image.
                if hop < Self.maxReferenceHops,
                   let reference = Self.imageReference(in: data),
                   let resolved = Self.url(for: reference, relativeTo: url),
                   let file = OnlineCoverDownload.coverFile(from: resolved) {
                    let rewritten = OnlineCoverDownload.candidateURLs(for: file)
                    guard rewritten.indices.contains(index) else {
                        self.load(urls, index: index + 1, lastError: URLError(.cannotDecodeContentData), hop: hop)
                        return
                    }
                    #if DEBUG
                    Log.debug("[OnlineCover] reference: \(url.lastPathComponent) -> \(resolved.lastPathComponent)")
                    #endif
                    self.load(rewritten, index: index, lastError: URLError(.cannotDecodeContentData), hop: hop + 1)
                    return
                }
                #if DEBUG
                Log.debug("[OnlineCover] not an image: \(url.absoluteString) \(data.count) bytes")
                #endif
                self.load(urls, index: index + 1, lastError: URLError(.cannotDecodeContentData), hop: hop)
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            #if DEBUG
            Log.debug("[OnlineCover] failed: \(url.absoluteString) status \(status)")
            #endif
            let failure = URLError(status == 404 ? .fileDoesNotExist : .badServerResponse)
            self.load(urls, index: index + 1, lastError: failure, hop: hop,
                      missingFile: status == 404 || status == 403 ? missingFile : nil,
                      sawNotFound: sawNotFound || status == 404)
        }
        stateLock.lock()
        if stopped {
            stateLock.unlock()
            task.cancel()
            return
        }
        self.activeTask = task
        stateLock.unlock()
        task.resume()
    }
    
    private func finishSuccess(response: URLResponse, data: Data) {
        stateLock.lock()
        let alreadyStopped = stopped
        stopped = true
        activeTask = nil
        stateLock.unlock()
        guard !alreadyStopped else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    
    private func finishFailure(_ error: Error) {
        stateLock.lock()
        let alreadyStopped = stopped
        stopped = true
        activeTask = nil
        stateLock.unlock()
        guard !alreadyStopped else { return }
        client?.urlProtocol(self, didFailWithError: error)
    }
    
    private static func isImageData(_ data: Data) -> Bool {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
        if data.starts(with: Data("GIF8".utf8)) { return true }
        if data.count >= 12,
           data.prefix(4) == Data("RIFF".utf8),
           data.subdata(in: 8..<12) == Data("WEBP".utf8) {
            return true
        }
        return false
    }
    
    /// Symlink targets and the tiny text blobs are one relative image filename.
    private static func imageReference(in data: Data) -> String? {
        guard data.count <= 512, let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !trimmed.isEmpty,
              trimmed.count <= 512,
              !trimmed.contains(where: \.isNewline),
              !trimmed.contains("\0"),
              !trimmed.contains("://") else { return nil }
        let ext = (trimmed as NSString).pathExtension.lowercased()
        guard imageExtensions.contains(ext) else { return nil }
        return trimmed
    }
    
    /// Resolve a same-repo filename without leaving `Named_Boxarts`.
    private static func url(for reference: String, relativeTo fileURL: URL) -> URL? {
        let originalParts = fileURL.pathComponents
        guard let namedIndex = originalParts.firstIndex(of: "Named_Boxarts") else { return nil }
        var url = fileURL.deletingLastPathComponent()
        for raw in reference.split(separator: "/", omittingEmptySubsequences: false) {
            let component = String(raw)
            if component.isEmpty || component == "." { continue }
            if component == ".." {
                url.deleteLastPathComponent()
                continue
            }
            url.appendPathComponent(component)
        }
        let resolvedParts = url.pathComponents
        guard resolvedParts.count > namedIndex + 1,
              Array(resolvedParts.prefix(namedIndex + 1)) == Array(originalParts.prefix(namedIndex + 1)),
              resolvedParts != originalParts else { return nil }
        return url
    }
}

/// Reuse parsed titles during batch imports. NSCache can evict them under memory pressure.
fileprivate enum BoxartIndex {
    private static let queue = DispatchQueue(label: "com.aoshuang.manicemu.boxart-index")
    private static var connection: Connection?
    private static var openedPath: String?
    private static var didLogFailure = false
    private static var revisions = [String: String]()

    /// A title can disappear from master after its filename ships in the app.
    static func revision(repo: String) -> String? {
        queue.sync {
            guard (try? open()) != nil else { return nil }
            return revisions[repo]
        }
    }
    
    private final class Catalogue {
        let entries: [CoverNameMatch.Entry]
        init(_ entries: [CoverNameMatch.Entry]) { self.entries = entries }
    }

    private static let cache: NSCache<NSNumber, Catalogue> = {
        let cache = NSCache<NSNumber, Catalogue>()
        cache.totalCostLimit = 20000
        return cache
    }()

    static func replacement(for file: OnlineCoverFile) -> OnlineCoverFile? {
        guard let platform = BoxartPlatform(repo: file.repo) else { return nil }
        let original = CoverNameMatch.Entry(file.fileName).name
        guard !original.literal.isEmpty, !original.region.isEmpty else { return nil }
        let alternatives = entries(platform: platform.rawValue).filter {
            $0.fileName != file.fileName && $0.name.literal == original.literal &&
            !$0.name.region.isDisjoint(with: original.region) &&
            $0.name.tags == original.tags && $0.name.special == original.special
        }
        guard let best = alternatives.min(by: { $0.fileName.count < $1.fileName.count }) else { return nil }
        return OnlineCoverFile(repo: file.repo, folder: file.folder, fileName: best.fileName)
    }

    static func entries(platform: Int) -> [CoverNameMatch.Entry] {
        queue.sync {
            do {
                let db = try open()
                let key = NSNumber(value: platform)
                if let cached = cache.object(forKey: key) { return cached.entries }
                var entries = [CoverNameMatch.Entry]()
                for row in try db.prepare("SELECT name FROM boxart WHERE platform = ?", platform) {
                    if let name = row[0] as? String, CoverNameMatch.Entry.isImage(name) {
                        entries.append(CoverNameMatch.Entry(name))
                    }
                }
                cache.setObject(Catalogue(entries), forKey: key, cost: entries.count)
                return entries
            } catch {
                if !didLogFailure {
                    didLogFailure = true
                    Log.debug("[OnlineCover] boxart index unavailable: \(error)")
                }
                return []
            }
        }
    }
    
    private static func open() throws -> Connection {
        let path = R.Path.BoxArtsDB
        if let connection, openedPath == path {
            return connection
        }
        let db = try Connection(path, readonly: true)
        cache.removeAllObjects()
        revisions.removeAll()
        // Older resource bundles only have the filename table.
        if let rows = try? db.prepare("SELECT platform, revision FROM boxart_revision") {
            for row in rows {
                guard let id = row[0] as? Int64, let platform = BoxartPlatform(rawValue: Int(id)),
                      let revision = row[1] as? String, revision.utf8.count == 40,
                      revision.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { continue }
                revisions[platform.repo] = revision
            }
        }
        connection = db
        openedPath = path
        return db
    }
}

/// Title identity takes precedence over the release (region, disc, revision).
enum CoverNameMatch {
    struct Candidate {
        let fileName: String
        let score: Double
        let releaseRank: Int
    }

    private static let regions = [
        "u": "usa", "us": "usa", "usa": "usa",
        "e": "europe", "eu": "europe", "eur": "europe", "europe": "europe",
        "j": "japan", "jp": "japan", "jpn": "japan", "japan": "japan",
        "w": "world", "world": "world", "k": "korea", "kor": "korea", "korea": "korea",
        "f": "france", "france": "france", "g": "germany", "germany": "germany",
        "spain": "spain", "italy": "italy", "australia": "australia", "china": "china"
    ]
    private static let roman = ["i": "1", "ii": "2", "iii": "3", "iv": "4", "v": "5",
                                "vi": "6", "vii": "7", "viii": "8", "ix": "9", "x": "10",
                                "xi": "11", "xii": "12", "xiii": "13", "xiv": "14",
                                "xv": "15", "xvi": "16"]
    private static let variants: Set<String> = ["demo", "beta", "proto", "prototype", "preview", "sampler",
                                                "hack", "pirate", "kiosk", "debug", "taikenban"]

    struct Name {
        let literal: String
        let words: [String]
        let key: String
        let numbers: [String]
        let series: String
        let tags: Set<String>
        let region: Set<String>
        let special: Set<String>

        init(_ name: String) {
            let folded = name.folding(options: [.widthInsensitive, .diacriticInsensitive], locale: nil)
            var title = ""
            var tag = ""
            var depth = 0
            var tags = Set<String>()
            var region = Set<String>()
            var special = Set<String>()
            for c in folded {
                if "([{【".contains(c) {
                    if depth == 0 { title.append(" ") }
                    depth += 1
                } else if depth > 0, ")]}】".contains(c) {
                    depth -= 1
                    if depth == 0 {
                        for part in tag.lowercased().split(separator: ",") {
                            let text = part.trimmingCharacters(in: .whitespaces)
                            if let market = regions[text] {
                                region.insert(market)
                            } else {
                                let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
                                special.formUnion(tokens.filter { variants.contains($0) })
                                // Keep "Disc 2" distinct from "Rev 2".
                                let value = tokens.joined()
                                if !value.isEmpty { tags.insert(value) }
                            }
                        }
                        tag = ""
                    }
                } else if depth > 0 {
                    tag.append(c)
                } else {
                    title.append(c)
                }
            }

            let tokens = CoverNameMatch.tokens(title)
            literal = tokens.joined()
            var words = [String]()
            for token in tokens {
                if tokens.count > 1, token == "the" || token == "version" { continue }
                words.append(words.isEmpty ? token : (roman[token] ?? token))
            }
            self.words = words
            key = words.joined()
            numbers = words.filter { $0.first?.isNumber == true }
            series = words.filter { $0.first?.isNumber != true }.joined()
            self.tags = tags
            self.region = region
            self.special = special
        }

        func releaseRank(for query: Name) -> Int {
            var rank = 0
            if !query.region.isEmpty {
                if region == query.region { rank += 12 }
                else if !region.isDisjoint(with: query.region) { rank += 10 }
                else if region.contains("world") { rank += 4 }
            }
            for tag in tags where query.tags.contains(tag) {
                rank += tag.hasPrefix("disc") || tag.hasPrefix("rev") ? 6 : 1
            }
            rank -= special.symmetricDifference(query.special).count * 16
            return rank
        }
    }

    /// Split CamelCase, acronym boundaries and attached numbers before case folding.
    private static func tokens(_ title: String) -> [String] {
        let chars = Array(title)
        var words = [String]()
        var word = ""
        func flush() {
            if !word.isEmpty {
                words.append(word.lowercased())
                word = ""
            }
        }
        for (i, c) in chars.enumerated() {
            guard c.isLetter || c.isNumber else {
                flush()
                if c == "+" { words.append("plus") }
                continue
            }
            if let last = word.last,
               last.isNumber != c.isNumber || (c.isUppercase && (last.isLowercase ||
                (i + 1 < chars.count && chars[i + 1].isLowercase))) {
                flush()
            }
            word.append(c)
        }
        flush()
        return words
    }

    struct Entry {
        let fileName: String
        let name: Name

        static func isImage(_ fileName: String) -> Bool {
            ["png", "jpg", "jpeg", "gif", "webp", "bmp"].contains((fileName as NSString).pathExtension.lowercased())
        }

        init(_ fileName: String) {
            self.fileName = fileName
            let base = (fileName as NSString).lastPathComponent as NSString
            name = Name(Self.isImage(fileName) ? base.deletingPathExtension : base as String)
        }
    }

    static func candidates(query: String, fileNames: [String]) -> [Candidate] {
        rank(query: query, entries: fileNames.map(Entry.init), automatic: true).matches
    }

    struct Ranking {
        var matches: [Candidate] = []
        var ambiguous = false

        func allowsAlternate(for original: String) -> Bool {
            guard !ambiguous else { return false }
            guard let best = matches.first else { return true }
            // A partial title from a different market is weak evidence, e.g. NHL Blades of Steel (USA).
            guard best.score < 90 else { return false }
            let regions = Name(original).region
            let markets = Entry(best.fileName).name.region
            return !regions.isEmpty && !markets.isEmpty && !markets.contains("world") && regions.isDisjoint(with: markets)
        }
    }

    /// A language patch, revision or disc capacity can contain digits unrelated to the sequel.
    /// Only consume a recognized suffix, keeping any bracketed release tags for region ranking.
    static func releaseTitle(_ query: String) -> String {
        let suffix = #"""
        (?ix)(?:[._\s-]+(?:
            (?:jp|jpn|ja|en|eng|kr|ko)2(?:cn|zh|chs|cht|tw)
            | ch[st] | v\d+(?:\.\d+)+
            | dvd[59](?:[._\s-]+(?-i:[A-Z]{2,6}))?
        ))+(?=\s*(?:[\[({【]|$))
        """#
        return query.replacingOccurrences(of: suffix, with: "", options: .regularExpression)
    }

    static func rank(query: String, entries: [Entry], automatic: Bool, original: Name? = nil,
                     gameType: GameType? = nil) -> Ranking {
        let cleaned = releaseTitle(query)
        // Arcade revisions such as "Arm Champs II v2.6" may be part of the indexed title.
        let originalLiteral = cleaned == query ? nil : Name(query).literal
        let full = Name(cleaned)
        let withoutSerial = cleaned.replacingOccurrences(
            of: #"(?i)^\s*(?:\d{4,5}\s*[-_]\s*|(?:SL[EU]S|SC[EU]S|SLPS|SLPM|ULUS|ULES)[-_ ]?\d{5}[ ._-]+)"#,
            with: "", options: .regularExpression)
        let short = withoutSerial == cleaned ? nil : Name(withoutSerial)
        let title = short ?? full
        guard !full.literal.isEmpty else { return Ranking() }

        // ROM sets sometimes label the unnumbered original "1". Require an exact
        // numbered sequel in this catalogue, and prefer an explicit "1" if present.
        let sequelKey = title.series + "2"
        let firstInSeries = title.numbers == ["1"] && title.words.last == "1" && !title.series.isEmpty &&
            entries.contains {
                $0.name.key == sequelKey && $0.name.numbers == ["2"] && $0.name.special.isEmpty
            }
        var result = Ranking()
        var conflictingTitle = false
        var seriesTitle: String?
        var multipleTitles = false
        var hasRetailMatch = false
        let editionKey: String?
        switch gameType {
        case .gba: editionKey = title.key + "advanceedition"
        case .wii: editionKey = title.key + "wiiedition"
        case .wiiu: editionKey = title.key + "wiiuedition"
        default: editionKey = nil
        }
        var bestScore = 0.0
        var bestKey = ""
        for entry in entries {
            let file = entry.name
            // A bare series name can occur on several covers, even when OCR misses a subtitle.
            if automatic, title.words.count == 1, let word = title.words.first,
               file.words.count > 1, file.words.contains(word) {
                if let seriesTitle, seriesTitle != file.key { multipleTitles = true }
                seriesTitle = file.key
            }
            let score: Double
            if originalLiteral == file.literal {
                score = 100
            } else if full.literal == file.literal {
                score = originalLiteral == nil ? 100 : 99
            } else if !full.key.isEmpty, full.key == file.key, full.numbers == file.numbers {
                score = 98
            } else if short != nil, !title.key.isEmpty, title.key == file.key, title.numbers == file.numbers {
                score = 96
            } else if title.key.isEmpty || file.key.isEmpty {
                continue
            } else if file.key == editionKey, title.numbers == file.numbers {
                score = 95
            } else if firstInSeries, file.key == title.series, file.numbers.isEmpty, file.special == title.special {
                score = 95
            } else if title.numbers == file.numbers {
                // A numbered series at the end of a longer title can identify a spin-off.
                if automatic, !title.numbers.isEmpty, file.words.count > title.words.count,
                   file.words.suffix(title.words.count).elementsEqual(title.words) {
                    conflictingTitle = true
                    continue
                }
                if title.key.utf8.count >= 6, title.words.count >= 2, !file.words.contains("plus"),
                   file.words.starts(with: title.words) || file.words.suffix(title.words.count).elementsEqual(title.words) {
                    score = 84
                } else if isTypo(title, file) {
                    score = 89
                } else if !automatic, title.words.allSatisfy(file.words.contains) {
                    score = 75
                } else {
                    continue
                }
            } else {
                // A remote first result cannot disambiguate a missing series number either.
                if !title.series.isEmpty, title.series == file.series {
                    conflictingTitle = true
                }
                if automatic || !title.words.allSatisfy(file.words.contains) { continue }
                score = 72
            }
            // Multiple releases of the same game are fine. Two distinct titles
            // matching the same abbreviation or typo need a manual choice.
            if score > bestScore {
                result.ambiguous = false
                bestKey = file.key
                bestScore = score
            } else if score == bestScore, bestKey != file.key, score < 96 {
                result.ambiguous = true
            }
            if file.special.isEmpty { hasRetailMatch = true }
            let rank = file.releaseRank(for: original ?? full) + (file.words == title.words ? 1 : 0)
            result.matches.append(Candidate(fileName: entry.fileName, score: score, releaseRank: rank))
        }
        if bestScore == 0 { result.ambiguous = conflictingTitle || multipleTitles }
        if automatic, multipleTitles, !hasRetailMatch, (original ?? full).special.isEmpty {
            result.ambiguous = true
        }
        if automatic, result.ambiguous {
            result.matches.removeAll()
            return result
        }
        result.matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.releaseRank != rhs.releaseRank { return lhs.releaseRank > rhs.releaseRank }
            if lhs.fileName.count != rhs.fileName.count { return lhs.fileName.count < rhs.fileName.count }
            return lhs.fileName < rhs.fileName
        }
        return result
    }

    /// A different console needs an exact title. Keep subtitles, revisions and edition tags distinct.
    static func alternateMatches(query: String, original: String, entries: [Entry], requireRegion: Bool) -> [Candidate] {
        let title = Name(query)
        let source = original == query ? title : Name(original)
        guard !title.series.isEmpty, title.numbers == source.numbers else { return [] }
        let metadata: Set<String> = ["en", "ja", "fr", "de", "es", "it", "sgbenhanced", "gbcompatible"]
        let exact = entries.filter { entry in
            let file = entry.name
            guard file.literal == title.literal, file.words == title.words,
                  file.special == source.special,
                  file.tags.symmetricDifference(source.tags).isSubset(of: metadata) else { return false }
            return source.region.isEmpty || !file.region.isDisjoint(with: source.region) ||
                (!requireRegion && file.region.contains("world"))
        }
        guard !exact.isEmpty else { return [] }
        return rank(query: query, entries: exact, automatic: true, original: source).matches
    }

    /// One insertion, deletion, substitution or adjacent transposition in one long word.
    private static func isTypo(_ query: Name, _ file: Name) -> Bool {
        guard query.words.count == file.words.count, query.key.utf8.count >= 6,
              abs(query.key.utf8.count - file.key.utf8.count) <= 1 else { return false }
        var edited = false
        for (a, b) in zip(query.words, file.words) where a != b {
            guard !edited, min(a.count, b.count) >= 5 else { return false }
            let (short, long) = a.count <= b.count ? (Array(a), Array(b)) : (Array(b), Array(a))
            let i = zip(short, long).prefix(while: { $0 == $1 }).count
            if long.count == short.count + 1 {
                guard short[i...].elementsEqual(long[(i + 1)...]) else { return false }
            } else {
                guard short.count == long.count, i < short.count else { return false }
                if !short[(i + 1)...].elementsEqual(long[(i + 1)...]) {
                    guard i + 1 < short.count, short[i] == long[i + 1], short[i + 1] == long[i],
                          short[(i + 2)...].elementsEqual(long[(i + 2)...]) else { return false }
                }
            }
            edited = true
        }
        return edited
    }
}

extension GameType {
    /// Use a stable English hint even when the UI uses a regional console name.
    var coverTranslationPlatform: String {
        switch self {
        case .nes: return "NES"
        case .snes: return "SNES"
        case .md: return "Sega Mega Drive"
        case .mcd: return "Sega CD"
        case ._32x: return "Sega 32X"
        case .unknown, .notSupport: return ""
        default: return localizedName
        }
    }
}

/// Fetch archive metadata per title. The full index stays on the cover-match Worker.
private enum ArchiveCover {
    private static let session = URLSession(configuration: .ephemeral)
    private static let maxBytes = 2 * 1024 * 1024

    private struct Member: Decodable {
        let start: Int64
        let length: Int64
        let size: Int64
        let method: Int64
        let checksum: Int64

        var isValid: Bool {
            length > 0 && length <= maxBytes && size > 0 && size <= maxBytes &&
                start >= 0 && start <= 1_935_367_322 - length &&
                (method == 8 || (method == 0 && size == length)) && UInt32(exactly: checksum) != nil
        }

        var range: String { "\(start)-\(start + length - 1)" }

        func unpack(_ bytes: Data) throws -> Data {
            guard bytes.count == length else { throw URLError(.badServerResponse) }
            var result = bytes
            if method == 8 {
                // ZIP members use raw DEFLATE, without a zlib wrapper.
                var stream = z_stream()
                guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
                else { throw URLError(.cannotDecodeContentData) }
                defer { inflateEnd(&stream) }
                result = Data(count: Int(size))
                let status = bytes.withUnsafeBytes { input in
                    result.withUnsafeMutableBytes { output in
                        stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                        stream.avail_in = uInt(input.count)
                        stream.next_out = output.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(output.count)
                        return inflate(&stream, Z_FINISH)
                    }
                }
                guard status == Z_STREAM_END, stream.total_out == size, stream.total_in == length
                else { throw URLError(.cannotDecodeContentData) }
            }
            let crc = result.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
            guard result.count == size, crc == checksum else { throw URLError(.cannotDecodeContentData) }
            return result
        }
    }

    private struct Artwork {
        let url: URL
        let member: Member?

        // The N-Gage Tech Wars scan is 5.8 MiB. Keep the existing limits for other sources.
        var byteLimit: Int {
            url.host == "images.launchbox-app.com" ? 6 * 1024 * 1024 : maxBytes
        }

        func fetch() async throws -> Data {
            var request = URLRequest(url: url, timeoutInterval: 10)
            if let member {
                request.setValue("bytes=" + member.range, forHTTPHeaderField: "Range")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            }
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if let member {
                // Never accept a full archive or offsets from a different release.
                guard http.statusCode == 206, http.expectedContentLength == member.length,
                      http.value(forHTTPHeaderField: "Content-Range") == "bytes \(member.range)/1935367322"
                else { throw URLError(.badServerResponse) }
            } else {
                guard http.statusCode == 200, http.mimeType?.hasPrefix("image/") == true,
                      http.expectedContentLength <= byteLimit else { throw URLError(.badServerResponse) }
            }
            let limit = member.map { Int($0.length) } ?? byteLimit
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            return try member?.unpack(data) ?? data
        }
    }

    private struct Entry {
        let id: String
        let images: [Artwork]

        func cachedImage() async throws -> URL {
            let fm = FileManager.default
            let directory = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("ArchiveCovers", isDirectory: true)
            let file = directory.appendingPathComponent(id + ".image")
            if let data = try? Data(contentsOf: file, options: .mappedIfSafe),
               data.count <= (images.first?.byteLimit ?? maxBytes), OnlineCoverManager.isValidArtwork(data) { return file }
            for image in images {
                do {
                    let data = try await image.fetch()
                    guard OnlineCoverManager.isValidArtwork(data) else { continue }
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                    try data.write(to: file, options: .atomic)
                    #if DEBUG
                    Log.debug("[ArchiveCover] fetched \(id) \(data.count) bytes from \(image.url.host ?? "")")
                    #endif
                    return file
                } catch {
                    #if DEBUG
                    Log.debug("[ArchiveCover] \(id) image unavailable: \(error)")
                    #endif
                    if (error as? URLError)?.code == .notConnectedToInternet { throw error }
                }
            }
            throw URLError(.resourceUnavailable)
        }
    }

    private static func key(_ title: String) -> String {
        let folded = title.lowercased().replacingOccurrences(of: "+", with: "plus")
            .decomposedStringWithCompatibilityMapping
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) &&
            !CharacterSet.nonBaseCharacters.contains($0) }.map(Character.init))
    }

    static func cleanTitle(_ name: String) -> String {
        // Keep subtitles and edition numbers. Only remove recognized dump and handset tags.
        name.replacingOccurrences(
            of: #"(?i)\s*[\[(](?:!+|\d{2,4}\s*[x×]\s*\d{2,4}|(?:nokia|samsung|sony ericsson|motorola)\s+[^\])]+|(?:[\w-]+\.)+(?:net|com|org)|usa|europe|japan|world|en|zh)[\])]"#,
            with: "", options: .regularExpression).trimmed
    }

    // The Worker returns identifiers and ZIP metadata only. Keep all image hosts fixed here.
    private struct ArchiveResponse: Decodable {
        struct Match: Decodable {
            let id: UUID
            let members: [Member]?
            let filename: String?
        }
        let matches: [Match]
    }

    /// Merge concurrent automatic and manual lookups and stay below ten requests per five seconds.
    private actor LookupQueue {
        static let shared = LookupQueue()
        private var active = [URL: Task<[Entry], Error>]()
        private var cache = [URL: (expires: Date, entries: [Entry])]()
        private var nextStart = Date.distantPast

        func lookup(_ url: URL, platform: String) async throws -> [Entry] {
            if let hit = cache[url], hit.expires > Date() { return hit.entries }
            if let pending = active[url] { return try await pending.value }
            let task = Task { try await self.fetch(url, platform: platform) }
            active[url] = task
            defer { active[url] = nil }
            let entries = try await task.value
            if cache.count >= 512, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) {
                cache[oldest.key] = nil
            }
            cache[url] = (Date().addingTimeInterval(entries.isEmpty ? 3600 : 86400), entries)
            return entries
        }

        private func fetch(_ url: URL, platform: String) async throws -> [Entry] {
            while nextStart > Date() {
                let wait = min(60, max(0, nextStart.timeIntervalSinceNow))
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
            nextStart = Date().addingTimeInterval(0.55)
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.addValue(R.Cipher.CoverTranslate, forHTTPHeaderField: "X-Cover-Token")
            request.addValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            #if DEBUG
            Log.debug("[ArchiveCover] v3 \(platform) status=\(http.statusCode)")
            #endif
            if http.statusCode == 429 {
                let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5
                nextStart = Date().addingTimeInterval(min(60, max(5, delay)) + 0.25)
            }
            // Only an explicit empty result is a miss. Retry if an older Worker rejects v3.
            guard http.statusCode == 200, data.count <= 16 * 1024 else { throw URLError(.badServerResponse) }
            let responseBody = try JSONDecoder().decode(ArchiveResponse.self, from: data)
            guard responseBody.matches.count <= 6 else { throw URLError(.badServerResponse) }
            return try responseBody.matches.map { match in
                let id = match.id.uuidString.lowercased()
                if platform == "flash" {
                    let path = "\(id.prefix(2))/\(id.dropFirst(2).prefix(2))/\(id).png?type=jpg"
                    let images = try ["Logos", "Screenshots"].map { folder -> Artwork in
                        guard let url = URL(string: "https://infinity.unstable.life/images/\(folder)/\(path)") else {
                            throw URLError(.badURL)
                        }
                        return Artwork(url: url, member: nil)
                    }
                    return Entry(id: id, images: images)
                }
                if platform == "symbian" || platform == "ngage" {
                    // Never accept a URL or an arbitrary path from the metadata endpoint.
                    guard let file = match.filename,
                          [id + ".jpg", id + ".png", "r2_" + id + ".jpg", "r2_" + id + ".png"].contains(file),
                          let url = URL(string: "https://images.launchbox-app.com/" + file) else {
                        throw URLError(.badServerResponse)
                    }
                    return Entry(id: id, images: [Artwork(url: url, member: nil)])
                }
                guard let url = URL(string: "https://bluemaxima.org/kahvibreak/Kahvibreak%201.6.zip"),
                      let members = match.members, (1...2).contains(members.count),
                      members.allSatisfy(\.isValid) else { throw URLError(.badServerResponse) }
                return Entry(id: id, images: members.map { Artwork(url: url, member: $0) })
            }
        }
    }

    private static func entries(_ name: String, platform: String, uid: String? = nil) async throws -> [Entry] {
        let cleaned = cleanTitle(name)
        let exact = key(name)
        let stripped = key(cleaned)
        var tokens = [exact]
        if stripped != exact { tokens.append(stripped) }
        if cleaned.isEnglishLanguage(), cleaned.contains(" "), !cleaned.lowercased().hasPrefix("the ") {
            tokens.append("the" + stripped)
        }
        // Send all title variants in priority order in one authenticated request.
        tokens = tokens.filter { !$0.isEmpty && $0.unicodeScalars.count <= 200 }
        // Native Symbian apps need only their launch UID, not their potentially localized caption.
        if uid != nil || platform == "symbian" || platform == "ngage" {
            tokens = platform == "symbian" && uid != nil ? [] : Array(tokens.prefix(1))
        }
        guard !tokens.isEmpty || uid != nil else { return [] }
        var components = URLComponents(url: R.URLs.CoverMatch, resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "platform", value: platform),
            URLQueryItem(name: "v", value: "3")
        ] + tokens.map { URLQueryItem(name: "name", value: $0) }
        if let uid { items.append(URLQueryItem(name: "uid", value: uid)) }
        components?.queryItems = items
        guard let url = components?.url else { throw URLError(.badURL) }
        return try await LookupQueue.shared.lookup(url, platform: platform)
    }

    static func search(_ match: OnlineCoverManager.CoverMatch, automatic: Bool, persist: Bool,
                       completion: @escaping ([URL], Bool) -> Void) {
        Task {
            do {
                let original = match.gameName
                let platform: String
                var uid: String?
                switch match.gameType {
                case .flash: platform = "flash"
                case .j2me: platform = "j2me"
                case .symbian:
                    platform = match.fileExtension.lowercased() == "nge" ? "ngage" : "symbian"
                    if automatic {
                        // Only the EKA2L1 application UID identifies a launchable game.
                        let value = match.gameID.lowercased()
                        guard value.count == 10, value.hasPrefix("0x"),
                              let number = UInt32(value.dropFirst(2), radix: 16), number != 0 else {
                            completion([], false)
                            return
                        }
                        uid = String(value.dropFirst(2))
                    }
                default:
                    completion([], false)
                    return
                }
                var hits = try await entries(original, platform: platform, uid: uid)
                if match.gameType != .symbian, hits.isEmpty, !original.isEnglishLanguage() {
                    let translated = await withCheckedContinuation { continuation in
                        OnlineCoverManager.translateGameName(original, gameType: match.gameType,
                                                             gameID: persist ? match.gameID : nil) {
                            continuation.resume(returning: $0)
                        }
                    }
                    if translated != original,
                       CoverNameMatch.Name(original).numbers == CoverNameMatch.Name(translated).numbers {
                        hits = try await entries(translated, platform: platform)
                    }
                }
                #if DEBUG
                Log.debug("[ArchiveCover] \(original) candidates=\(hits.count)")
                #endif
                guard !automatic || hits.count == 1 else {
                    completion([], false)
                    return
                }
                var urls = [URL]()
                for hit in hits {
                    if let url = try? await hit.cachedImage() { urls.append(url) }
                }
                completion(urls, !hits.isEmpty && urls.isEmpty)
            } catch {
                Log.error("[ArchiveCover] lookup unavailable: \(error)")
                completion([], true)
            }
        }
    }
}

class OnlineCoverManager {
    static func isValidArtwork(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              (8...4096).contains(w), (8...4096).contains(h), w * h <= 8_000_000 else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    struct CoverMatch {
        var gameType: GameType
        var gameID: String
        var gameName: String
        var fileExtension: String
        var isNaomi: Bool = false
        var isAtomiswave: Bool = false
        var installedIcon: Data?
        let isHomeMenu: Bool
        
        init(game: Game) {
            self.gameType = game.effectiveGameType
            self.gameID = game.id
            self.gameName = game.displayName
            self.fileExtension = game.fileExtension
            self.isNaomi = game.isNaomiGame
            self.isAtomiswave = game.isAtomiswaveGame
            self.isHomeMenu = game.isVMUHome || game.isNDSHomeMenuGame || game.is3DSHomeMenuGame ||
                game.isDOSHomeMenuGame || game.isSymbianHomeMenu
        }
        
        init(gameType: GameType, gameID: String, gameName: String, fileExtension: String) {
            self.gameType = gameType
            self.gameID = gameID
            self.gameName = gameName
            self.fileExtension = fileExtension
            self.isHomeMenu = [Game.vmuHomeID, Game.DsHomeMenuPrimaryKey, Game.DsiHomeMenuPrimaryKey,
                               Game.DOSHomeMenuPrimaryKey, Game.SymbianHomePrimary].contains(gameID)
        }
    }
    
    class MatchOperation: Operation, @unchecked Sendable {
        private let coverMatch: CoverMatch
        
        init(coverMatch: CoverMatch) {
            self.coverMatch = coverMatch
        }
        
        override func main() {
            guard !isCancelled else { return }
            let semaphore = DispatchSemaphore(value: 0)
            
            MatchOperation.searchCovers(coverMatch: coverMatch, fetchOne: true) { [weak self] urls, needMatchNextTime in
                guard let self = self else {
                    semaphore.signal()
                    return
                }
                guard !needMatchNextTime else {
                    semaphore.signal()
                    return
                }
                let match = self.coverMatch
                // Cache URLs are temporary. Store the verified artwork with the game for offline use.
                let localImage: Data?
                if let file = urls.first, file.isFileURL {
                    guard match.gameType == .flash || match.gameType == .j2me || match.gameType == .symbian,
                          let data = try? Data(contentsOf: file) else {
                        semaphore.signal()
                        return
                    }
                    localImage = data
                } else {
                    localImage = nil
                }
                Game.change { realm in
                    // A queued lookup must not replace a newer manual cover or a different platform.
                    guard let game = realm.object(ofType: Game.self, forPrimaryKey: match.gameID),
                          !game.isDeleted, game.onlineCoverUrl == nil,
                          game.effectiveGameType == match.gameType,
                          game.displayName == match.gameName || game.name == match.gameName else { return }
                    if let icon = match.installedIcon {
                        guard game.gameCover?.storedData() == icon else { return }
                    } else if game.gameCover != nil {
                        return
                    }
                    game.hasCoverMatch = true
                    if let localImage {
                        let old = game.gameCover
                        guard let asset = CreamAsset.create(objectID: game.id, propName: "gameCover", data: localImage) else { return }
                        game.gameCover = asset
                        // Both assets have the same file path. Only retire the old Realm object.
                        if let old { realm.delete(old) }
                    } else if let onlineCoverUrl = urls.first {
                        game.onlineCoverUrl = onlineCoverUrl.absoluteString
                    } else if game.gameType == .psv {
                        game.gameCover = game.icon
                    }
                }
                semaphore.signal()
            }
            semaphore.wait()
        }
        
        static func searchCovers(coverMatch: CoverMatch, fetchOne: Bool = false, persistentedTranslation: Bool = true, isCallBackMain: Bool = false, completion: (([URL], Bool)->Void)? = nil) {
            switch coverMatch.gameType {
            case .flash, .j2me, .symbian:
                if fetchOne && coverMatch.gameType != .symbian {
                    let hasCover = Database.realm.object(ofType: Game.self, forPrimaryKey: coverMatch.gameID)?.gameCover != nil
                    if hasCover || (coverMatch.gameType == .flash && storeCoverFromSWF(gameID: coverMatch.gameID)) {
                        #if DEBUG
                        Log.debug("[ArchiveCover] embedded \(coverMatch.gameName)")
                        #endif
                        deliver(urls: [], retry: false, onMain: isCallBackMain, completion: completion)
                        return
                    }
                }
                ArchiveCover.search(coverMatch, automatic: fetchOne, persist: persistentedTranslation) { urls, retry in
                    deliver(urls: urls, retry: retry, onMain: isCallBackMain, completion: completion)
                }
                return
            case .ns:
                deliver(urls: [], retry: false, onMain: isCallBackMain, completion: completion)
                return
            case .psv:
                OnlineCoverManager.translateGameName(coverMatch.gameName, gameType: coverMatch.gameType,
                                                     gameID: persistentedTranslation ? coverMatch.gameID : nil) { gameName in
                    AnotherCoverKit.lookup(gameType: coverMatch.gameType, name: gameName,
                                           original: coverMatch.gameName, automatic: fetchOne) { lookup in
                        let result = coverResult(from: lookup)
                        deliver(urls: result.urls, retry: result.retry, onMain: isCallBackMain, completion: completion)
                    }
                }
                return
            default:
                break
            }
            guard let platform = BoxartPlatform.resolve(gameType: coverMatch.gameType,
                                                        isNaomi: coverMatch.isNaomi,
                                                        isAtomiswave: coverMatch.isAtomiswave) else {
                completion?([], false)
                return
            }
            let entries = BoxartIndex.entries(platform: platform.rawValue)
            let original = coverMatch.gameName
            let local = CoverNameMatch.rank(query: original, entries: entries, automatic: fetchOne,
                                            gameType: coverMatch.gameType)

            func selectCatalogue(_ name: String, _ ranking: CoverNameMatch.Ranking) -> (BoxartPlatform, [CoverNameMatch.Candidate]) {
                let primary = (platform, ranking.matches)
                guard let alternate = BoxartPlatform.alternate(for: coverMatch.gameType),
                      !entries.isEmpty, !local.ambiguous, ranking.allowsAlternate(for: original) else { return primary }
                let other = BoxartIndex.entries(platform: alternate.rawValue)
                for query in name == original ? [original] : [original, name] {
                    let matches = CoverNameMatch.alternateMatches(query: query, original: original, entries: other,
                                                                  requireRegion: !ranking.matches.isEmpty)
                    if !matches.isEmpty { return (alternate, matches) }
                }
                return primary
            }

            func finish(_ name: String, _ ranking: CoverNameMatch.Ranking) {
                let (catalogue, candidates) = selectCatalogue(name, ranking)
                var urls = [URL]()
                var mottoScore = coverMatch.gameType == .gba ? name.mottoQuestforAdventureMatchScore : nil
                let mottoURLs = MottoQuestforAdventure.boxarts + MottoQuestforAdventure.banners + MottoQuestforAdventure.gameplays
                for candidate in candidates {
                    if let score = mottoScore, score >= candidate.score {
                        urls += mottoURLs
                        mottoScore = nil
                    }
                    if fetchOne, !urls.isEmpty { break }
                    if let url = OnlineCoverDownload.primaryURL(repo: catalogue.repo, folder: catalogue.folder, fileName: candidate.fileName) {
                        #if DEBUG
                        Log.debug("[OnlineCover] \(original) -> \(candidate.fileName) \(candidate.score) [\(platform.repo) -> \(catalogue.repo)]")
                        #endif
                        urls.append(url)
                    }
                }
                if mottoScore != nil, !fetchOne || urls.isEmpty { urls += mottoURLs }
                #if DEBUG
                if fetchOne, ranking.ambiguous, urls.isEmpty {
                    Log.debug("[OnlineCover] ambiguous title or conflicting number: \(original)")
                }
                #endif
                if !urls.isEmpty || (fetchOne && ranking.ambiguous) {
                    deliver(urls: fetchOne ? Array(urls.prefix(1)) : urls, retry: false, onMain: isCallBackMain, completion: completion)
                    return
                }
                AnotherCoverKit.lookup(gameType: coverMatch.gameType, name: CoverNameMatch.releaseTitle(name),
                                       original: original, automatic: fetchOne) { lookup in
                    let result = coverResult(from: lookup)
                    deliver(urls: result.urls, retry: result.retry, onMain: isCallBackMain, completion: completion)
                }
            }

            // Localized releases can have their own art. Translate only when the original
            // title has no confident match, and keep its release tags through translation.
            if original.isEnglishLanguage() || (local.matches.first?.score ?? 0) >= 96 {
                finish(original, local)
                return
            }
            OnlineCoverManager.translateGameName(original, gameType: coverMatch.gameType,
                                                 gameID: persistentedTranslation ? coverMatch.gameID : nil) { translated in
                guard translated != original else {
                    finish(original, local)
                    return
                }
                let ranking = CoverNameMatch.rank(query: translated, entries: entries, automatic: fetchOne,
                                                  original: CoverNameMatch.Name(original), gameType: coverMatch.gameType)
                if (local.matches.first?.score ?? 0) > (ranking.matches.first?.score ?? 0) {
                    finish(original, local)
                } else {
                    finish(translated, ranking)
                }
            }
        }
        
        private static func coverResult(from lookup: AnotherCoverKit.Lookup) -> (urls: [URL], retry: Bool) {
            switch lookup {
            case .matched(let urls):
                return (urls, false)
            case .unavailable:
                return ([], false)
            case .retryLater:
                return ([], true)
            }
        }
        
        private static func deliver(urls: [URL], retry: Bool, onMain: Bool, completion: (([URL], Bool) -> Void)?) {
            guard let completion else { return }
            if onMain {
                DispatchQueue.main.async {
                    completion(urls, retry)
                }
            } else {
                completion(urls, retry)
            }
        }

        /// Prefer a bitmap from the SWF before looking up a remote image.
        static func storeCoverFromSWF(gameID: String) -> Bool {
            let realm = Database.realm
            guard let game = realm.object(ofType: Game.self, forPrimaryKey: gameID),
                  !game.isDeleted else { return false }
            if game.gameCover != nil { return true }
            guard FileManager.default.fileExists(atPath: game.romUrl.path),
                  let coverData = FLASHCover.extractJPEGData(from: game.romUrl) else { return false }
            do {
                try realm.write {
                    guard !game.isInvalidated, !game.isDeleted, game.effectiveGameType == .flash,
                          game.gameCover == nil, game.onlineCoverUrl == nil else { return }
                    game.gameCover = CreamAsset.create(objectID: game.id, propName: "gameCover", data: coverData)
                }
                return true
            } catch {
                Log.debug("[FLASHCover] Failed to store SWF cover: \(error)")
                return false
            }
        }
        
    }

    static func translateGameName(_ name: String, gameType: GameType, gameID: String? = nil,
                                  completion: @escaping (String) -> Void) {
        guard !name.isEnglishLanguage() else {
            completion(name)
            return
        }
        let platform = gameType.coverTranslationPlatform
        func matchesRequest(_ game: Game) -> Bool {
            !game.isDeleted && game.displayName == name && game.effectiveGameType == gameType
        }

        if let gameID, let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameID),
           matchesRequest(game), let cached = game.coverTranslationV2 {
            completion(cached)
            return
        }

        let query = gameType == .flash || gameType == .j2me ? ArchiveCover.cleanTitle(name) : name
        guard !query.isEmpty, !query.isEnglishLanguage() else {
            completion(query)
            return
        }
        var payload = ["name": query]
        if !platform.isEmpty { payload["platform"] = platform }
        var request = URLRequest(url: R.URLs.CoverTranslate)
        request.timeoutInterval = 10
        request.httpMethod = "POST"
        request.addValue(R.Cipher.CoverTranslate, forHTTPHeaderField: "X-Cover-Token")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = payload.jsonData()
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode
            #if DEBUG
            Log.debug("[CoverTranslate] v2 platform=\(platform) status=\(status ?? -1)")
            #endif
            guard error == nil, status == 200,
                  let response = try? data?.jsonObject() as? [String: Any],
                  let translated = response["name"] as? String, !translated.trimmed.isEmpty else {
                completion(name)
                return
            }
            // Check the current title and merge extras inside the same write as the cache update.
            if let gameID {
                Game.change { realm in
                    guard let game = realm.object(ofType: Game.self, forPrimaryKey: gameID),
                          matchesRequest(game) else { return }
                    let item = ["source": name, "platform": platform, "name": translated]
                    if let data = Game.updateExtra(extras: game.extras ?? Data("{}".utf8),
                                                   key: "coverTranslationV2", value: item) {
                        game.extras = data
                    }
                }
            }
            completion(translated)
        }.resume()
    }

    /// Install the cover-host rewrite before any Kingfisher download. iOS and tvOS share this entry.
    static func installCoverProxy() {
        let downloader = KingfisherManager.shared.downloader
        let configuration = downloader.sessionConfiguration
        var classes = configuration.protocolClasses ?? []
        let coverProtocol = ObjectIdentifier(OnlineCoverURLProtocol.self)
        classes.removeAll { ObjectIdentifier($0) == coverProtocol }
        classes.insert(OnlineCoverURLProtocol.self, at: 0)
        configuration.protocolClasses = classes
        // Assigning the same object still runs didSet, which rebuilds the session.
        downloader.sessionConfiguration = configuration
    }
    
    static let shared = OnlineCoverManager()
    private let queue: OperationQueue
    
    init() {
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }
    
    func addCoverMatch(_ coverMatch: CoverMatch) {
        // The library draws its own icons for system menus, including VMU Management.
        guard !coverMatch.isHomeMenu else {
            #if DEBUG
            Log.debug("[OnlineCover] skipped system menu: \(coverMatch.gameType.localizedShortName)")
            #endif
            return
        }
        guard coverMatch.gameType != .unknown && coverMatch.gameType != .notSupport else { return }
        let operation = MatchOperation(coverMatch: coverMatch)
        queue.addOperation(operation)
    }
    
    
}
