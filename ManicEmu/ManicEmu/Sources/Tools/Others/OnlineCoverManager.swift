//
//  OnlineCoverManager.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/5/8.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later


import Foundation
import SwiftSoup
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
        }
    }
}

fileprivate enum OnlineCoverDownload {
    /// First entry is stored on the game and requested first. Move one to the front to switch hosts.
    static var providers: [OnlineCoverProvider] = [.jsDelivr, .libretro]
    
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
    }

    static func rank(query: String, entries: [Entry], automatic: Bool, original: Name? = nil,
                     gameType: GameType? = nil) -> Ranking {
        // Only strip unbracketed release metadata from the ROM, never the catalogue.
        let cleaned = query.replacingOccurrences(of: #"(?i)[ ._-]+v\d+(?:\.\d+)+(?=\s*[\[(]|$)"#,
                                                  with: "", options: .regularExpression)
        let full = Name(cleaned)
        let withoutSerial = cleaned.replacingOccurrences(
            of: #"(?i)^\s*(?:\d{4,5}\s*[-_]\s*|(?:SL[EU]S|SC[EU]S|SLPS|SLPM|ULUS|ULES)[-_ ]?\d{5}[ ._-]+)"#,
            with: "", options: .regularExpression)
        let short = withoutSerial == cleaned ? nil : Name(withoutSerial)
        let title = short ?? full
        guard !full.literal.isEmpty else { return Ranking() }

        var result = Ranking()
        var conflictingNumber = false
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
            if full.literal == file.literal {
                score = 100
            } else if !full.key.isEmpty, full.key == file.key, full.numbers == file.numbers {
                score = 98
            } else if short != nil, !title.key.isEmpty, title.key == file.key, title.numbers == file.numbers {
                score = 96
            } else if title.key.isEmpty || file.key.isEmpty {
                continue
            } else if file.key == editionKey, title.numbers == file.numbers {
                score = 95
            } else if title.numbers == file.numbers {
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
                    conflictingNumber = true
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
        if bestScore == 0 { result.ambiguous = conflictingNumber || multipleTitles }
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

class OnlineCoverManager {
    struct CoverMatch {
        var gameType: GameType
        var gameID: String
        var gameName: String
        var fileExtension: String
        var isNaomi: Bool = false
        var isAtomiswave: Bool = false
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
                Game.change { realm in
                    // A queued lookup must not replace a newer manual cover or a different platform.
                    guard let game = realm.object(ofType: Game.self, forPrimaryKey: match.gameID),
                          !game.isDeleted, game.gameCover == nil, game.onlineCoverUrl == nil,
                          game.effectiveGameType == match.gameType,
                          game.displayName == match.gameName || game.name == match.gameName else { return }
                    game.hasCoverMatch = true
                    if let onlineCoverUrl = urls.first {
                        game.onlineCoverUrl = onlineCoverUrl.absoluteString
                    } else if game.gameType == .psv {
                        game.gameCover = game.icon
                    }
                }
                semaphore.signal()
            }
            semaphore.wait() // 保证同步等待当前请求完成
        }
        
        static func searchCovers(coverMatch: CoverMatch, fetchOne: Bool = false, persistentedTranslation: Bool = true, isCallBackMain: Bool = false, completion: (([URL], Bool)->Void)? = nil) {
            switch coverMatch.gameType {
            case .flash:
                if storeCoverFromSWF(gameID: coverMatch.gameID) {
                    completion?([], false)
                    return
                }
                searchCoversFromMoby(coverMatch: coverMatch,
                                     persistentedTranslation: persistentedTranslation,
                                     isCallBackMain: isCallBackMain,
                                     completion: completion)
                return
            case .ns, .j2me, .symbian:
                searchCoversFromMoby(coverMatch: coverMatch,
                                     persistentedTranslation: persistentedTranslation,
                                     isCallBackMain: isCallBackMain,
                                     completion: completion)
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

            func finish(_ name: String, _ ranking: CoverNameMatch.Ranking) {
                var urls = [URL]()
                var mottoScore = coverMatch.gameType == .gba ? name.mottoQuestforAdventureMatchScore : nil
                let mottoURLs = MottoQuestforAdventure.boxarts + MottoQuestforAdventure.banners + MottoQuestforAdventure.gameplays
                for candidate in ranking.matches {
                    if let score = mottoScore, score >= candidate.score {
                        urls += mottoURLs
                        mottoScore = nil
                    }
                    if fetchOne, !urls.isEmpty { break }
                    if let url = OnlineCoverDownload.primaryURL(repo: platform.repo, folder: platform.folder, fileName: candidate.fileName) {
                        #if DEBUG
                        Log.debug("[OnlineCover] \(original) -> \(candidate.fileName) \(candidate.score)")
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
                AnotherCoverKit.lookup(gameType: coverMatch.gameType, name: name,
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

        /// Use an embedded SWF bitmap when Libretro/Moby have no Flash box art.
        static func storeCoverFromSWF(gameID: String) -> Bool {
            let realm = Database.realm
            guard let game = realm.object(ofType: Game.self, forPrimaryKey: gameID),
                  !game.isDeleted else { return false }
            if game.gameCover != nil { return true }
            guard FileManager.default.fileExists(atPath: game.romUrl.path),
                  let coverData = FLASHCover.extractJPEGData(from: game.romUrl) else { return false }
            do {
                try realm.write {
                    game.gameCover = CreamAsset.create(objectID: game.id, propName: "gameCover", data: coverData)
                }
                return true
            } catch {
                Log.debug("[FLASHCover] Failed to store SWF cover: \(error)")
                return false
            }
        }
        
        static func searchCoversFromMoby(coverMatch: CoverMatch, persistentedTranslation: Bool = true, isCallBackMain: Bool = false, completion: (([URL], Bool)->Void)? = nil) {
            OnlineCoverManager.translateGameName(coverMatch.gameName, gameType: coverMatch.gameType,
                                                 gameID: persistentedTranslation ? coverMatch.gameID : nil) { translatedName in
                MobyGamesKit.getGameInfoUrl(gameType: coverMatch.gameType, name: translatedName) { url in
                    func callback(urls: [URL], needMatchNextTime: Bool) {
                        if isCallBackMain {
                            DispatchQueue.main.async {
                                completion?(urls, needMatchNextTime)
                            }
                        } else {
                            completion?(urls, needMatchNextTime)
                        }
                    }
                    
                    if url == R.URLs.MobyGames {
                        callback(urls: [], needMatchNextTime: false)
                    } else {
                        //获取到结果
                        URLSession.shared.dataTask(with: url) { data, response, error in
                            if let data = data,
                                let html = String(data: data, encoding: .utf8),
                                let document = try? SwiftSoup.parse(html) {
                                let links = try? document.select("img.img-box").filter({ element in
                                    if element.hasAttr("src"), let alt = try? element.attr("alt"), alt == "box cover" {
                                        return true
                                    }
                                    return false
                                }).compactMap({
                                    if let src = try? $0.attr("src") {
                                        return URL(string: src.removingPercentEncoding)
                                    }
                                    return nil
                                })
                                if let links {
                                    callback(urls: links, needMatchNextTime: false)
                                } else {
                                    callback(urls: [], needMatchNextTime: false)
                                }
                                
                            } else {
                                callback(urls: [], needMatchNextTime: true)
                            }
                        }.resume()
                        
                    }
                }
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

        var payload = ["name": name]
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
