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
        load(candidates, index: 0, lastError: URLError(.badServerResponse), hop: 0)
    }
    
    override func stopLoading() {
        stateLock.lock()
        stopped = true
        activeTask?.cancel()
        activeTask = nil
        stateLock.unlock()
    }
    
    private func load(_ urls: [URL], index: Int, lastError: Error, hop: Int) {
        stateLock.lock()
        let cancelled = stopped
        stateLock.unlock()
        guard !cancelled else { return }
        guard index < urls.count else {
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
            self.load(urls, index: index + 1, lastError: failure, hop: hop)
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

/// Reads one platform's filenames. The connection is reused; the name list is not cached.
fileprivate enum BoxartIndex {
    private static let queue = DispatchQueue(label: "com.aoshuang.manicemu.boxart-index")
    private static var connection: Connection?
    private static var openedPath: String?
    private static var didLogFailure = false
    
    static func fileNames(platform: Int) -> [String] {
        queue.sync {
            do {
                let db = try open()
                var names = [String]()
                for row in try db.prepare("SELECT name FROM boxart WHERE platform = ?", platform) {
                    if let name = row[0] as? String, !name.isEmpty {
                        names.append(name)
                    }
                }
                return names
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
        connection = db
        openedPath = path
        return db
    }
}

/// 0...100. Words outside `()` and `[]` are the title; words inside are qualifiers
/// (region, publisher, revision) and only break ties. A short query such as "Super Mario"
/// still clears 70 against "Super Mario Bros. (World)". Extra title words lower the score,
/// and a different title falls faster than a longer edition of the same title.
enum CoverNameMatch {
    static let minimumScore = 70.0
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp"]
    
    struct Candidate {
        var fileName: String
        var score: Double
        /// Shared qualifier tokens such as `(World)`. Used only to order equal scores.
        var qualifierOverlap: Int = 0
    }
    
    private struct NameParts {
        var title: Set<String> = []
        var qualifiers: Set<String> = []
    }
    
    static func candidates(query: String, fileNames: [String]) -> [Candidate] {
        let first = ranked(query: query, fileNames: fileNames)
        if !first.isEmpty { return first }
        let separated = splittingCamelCase(query)
        guard separated != query else { return [] }
        return ranked(query: separated, fileNames: fileNames)
    }
    
    private static func ranked(query: String, fileNames: [String]) -> [Candidate] {
        let queryParts = parts(in: query)
        guard !queryParts.title.isEmpty || !queryParts.qualifiers.isEmpty else { return [] }
        var matches = [Candidate]()
        for fileName in fileNames {
            let fileParts = parts(in: fileName)
            let score = matchScore(query: queryParts, file: fileParts)
            guard score > minimumScore else { continue }
            #if DEBUG
            Log.debug("[CoverMatch] query: \(query) fileName: \(fileName) score:\(score)")
            #endif
            matches.append(Candidate(fileName: fileName, score: score, qualifierOverlap: queryParts.qualifiers.intersection(fileParts.qualifiers).count))
        }
        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.qualifierOverlap != rhs.qualifierOverlap { return lhs.qualifierOverlap > rhs.qualifierOverlap }
            if lhs.fileName.count != rhs.fileName.count { return lhs.fileName.count < rhs.fileName.count }
            return lhs.fileName < rhs.fileName
        }
        return matches
    }
    
    private static func splittingCamelCase(_ name: String) -> String {
        var result = ""
        let characters = Array(name)
        for index in characters.indices {
            let current = characters[index]
            if index > characters.startIndex {
                let previous = characters[characters.index(before: index)]
                let next = characters.index(after: index)
                let nextIsLowercase = next < characters.endIndex && characters[next].isLowercase
                let boundary = (previous.isLowercase && current.isUppercase)
                    || (previous.isLetter && current.isNumber)
                    || (previous.isNumber && current.isLetter)
                    || (previous.isUppercase && current.isUppercase && nextIsLowercase)
                if boundary {
                    result.append(" ")
                }
            }
            result.append(current)
        }
        return result
    }
    
    /// Title words sit outside parentheses and brackets. A version like `(2.33)` stays a qualifier,
    /// and only a real image suffix is removed so that version is not treated as an extension.
    private static func parts(in name: String) -> NameParts {
        var result = NameParts()
        var current = ""
        var depth = 0
        func flush() {
            guard !current.isEmpty else { return }
            if depth == 0 {
                result.title.insert(current)
            } else {
                result.qualifiers.insert(current)
            }
            current = ""
        }
        for character in strippingImageExtension(name).lowercased() {
            if character == "(" || character == "[" {
                flush()
                depth += 1
            } else if character == ")" || character == "]" {
                flush()
                depth = max(0, depth - 1)
            } else if character.isLetter || character.isNumber {
                current.append(character)
            } else {
                flush()
            }
        }
        flush()
        return result
    }
    
    private static func strippingImageExtension(_ name: String) -> String {
        let file = name as NSString
        guard imageExtensions.contains(file.pathExtension.lowercased()) else { return name }
        return file.deletingPathExtension
    }
    
    private static func matchScore(query: NameParts, file: NameParts) -> Double {
        let queryWords = query.title.union(query.qualifiers)
        let fileWords = file.title.union(file.qualifiers)
        guard !queryWords.intersection(fileWords).isEmpty else { return 0 }
        if query.title == file.title, !query.title.isEmpty {
            return 100
        }
        // Every query word is already in the box title. One extra word such as "Bros"
        // stays above 70; a compilation that adds a whole second game does not.
        if !query.title.isEmpty, query.title.isSubset(of: file.title) {
            let ratio = Double(query.title.count) / Double(file.title.count)
            return 100 * pow(ratio, 0.35)
        }
        // The box title is contained in a longer or dirtier query. Scene tags on the query
        // barely move the score; a one-word fragment of a long query stays under 70.
        if !file.title.isEmpty, file.title.isSubset(of: query.title) {
            let ratio = Double(file.title.count) / Double(query.title.count)
            return 100 * pow(ratio, 0.25)
        }
        guard !file.title.isEmpty else { return 0 }
        let covered = Double(file.title.intersection(query.title).count) / Double(file.title.count)
        return 100 * covered * covered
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
        
        init(game: Game) {
            self.gameType = game.effectiveGameType
            self.gameID = game.id
            self.gameName = game.translatedName ?? game.displayName
            self.fileExtension = game.fileExtension
            self.isNaomi = game.isNaomiGame
            self.isAtomiswave = game.isAtomiswaveGame
        }
        
        init(gameType: GameType, gameID: String, gameName: String, fileExtension: String) {
            self.gameType = gameType
            self.gameID = gameID
            self.gameName = gameName
            self.fileExtension = fileExtension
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
                let realm = Database.realm
                if let game = realm.object(ofType: Game.self, forPrimaryKey: self.coverMatch.gameID) {
                    try? realm.write {
                        game.hasCoverMatch = true
                        if let onlineCoverUrl = urls.first {
                            game.onlineCoverUrl = onlineCoverUrl.absoluteString
                        } else {
                            if game.gameType == .psv {
                                game.gameCover = game.icon
                            }
                        }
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
                translateGameName(coverMatch.gameName, gameID: persistentedTranslation ? coverMatch.gameID : nil) { gameName in
                    AnotherCoverKit.lookup(gameType: coverMatch.gameType, name: gameName) { lookup in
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
            let matchList = BoxartIndex.fileNames(platform: platform.rawValue)
            translateGameName(coverMatch.gameName, gameID: persistentedTranslation ? coverMatch.gameID : nil) { gameName in
                let ranked = CoverNameMatch.candidates(query: gameName, fileNames: matchList)
                // tieRank 0 stays ahead of an equal Libretro score so an exact Motto title uses its own box art.
                var hits: [(score: Double, tieRank: Int, urls: [URL])] = []
                for candidate in ranked {
                    #if DEBUG
                    Log.debug("[OnlineCover] \(gameName) -> \(candidate.fileName) \(candidate.score)")
                    #endif
                    if let url = OnlineCoverDownload.primaryURL(repo: platform.repo, folder: platform.folder, fileName: candidate.fileName) {
                        hits.append((candidate.score, 1, [url]))
                    }
                }
                if coverMatch.gameType == .gba, let mottoScore = gameName.mottoQuestforAdventureMatchScore {
                    let mottoURLs = MottoQuestforAdventure.boxarts + MottoQuestforAdventure.banners + MottoQuestforAdventure.gameplays
                    hits.append((mottoScore, 0, mottoURLs))
                }
                hits.sort { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return lhs.tieRank < rhs.tieRank
                }
                var onlineCoverUrls = hits.flatMap(\.urls)
                if fetchOne {
                    onlineCoverUrls = Array(onlineCoverUrls.prefix(1))
                }
                // No Libretro filename matched. Ask cover-match once before giving up.
                guard onlineCoverUrls.isEmpty else {
                    deliver(urls: onlineCoverUrls, retry: false, onMain: isCallBackMain, completion: completion)
                    return
                }
                AnotherCoverKit.lookup(gameType: coverMatch.gameType, name: gameName) { lookup in
                    let result = coverResult(from: lookup)
                    deliver(urls: result.urls, retry: result.retry, onMain: isCallBackMain, completion: completion)
                }
            }
        }
        
        private static func coverResult(from lookup: AnotherCoverKit.Lookup) -> (urls: [URL], retry: Bool) {
            switch lookup {
            case .matched(let url):
                return ([url], false)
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
            translateGameName(coverMatch.gameName,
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
        
        static func translateGameName(_ name: String, gameID: String? = nil, completion:((String)->Void)? = nil) {
            if name.isEnglishLanguage() {
                Log.debug("英文语言无需翻译!")
                completion?(name)
            } else {
                if let gameID {
                    let realm = Database.realm
                    if let game = realm.object(ofType: Game.self, forPrimaryKey: gameID), let translatedName = game.translatedName {
                        Log.debug("已经处理过翻译!直接返回")
                        completion?(translatedName)
                        return
                    }
                }
                
                
                var request = URLRequest(url: R.URLs.CoverTranslate)
                request.timeoutInterval = 10
                request.httpMethod = "POST"
                request.addValue(R.Cipher.CoverTranslate, forHTTPHeaderField: "X-Cover-Token")
                request.addValue("application/json", forHTTPHeaderField: "Content-Type")
                request.addValue("application/json", forHTTPHeaderField: "Accept")
                request.httpBody = ["name": name].jsonData()
                let task = URLSession.shared.dataTask(with: request) { data, response, error in
                    if let _ = error {
                        completion?(name)
                        return
                    }
                    if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
                        completion?(name)
                        return
                    }
                    if let response = try? data?.jsonObject() as? [String: Any],
                       let translatedName = response["name"] as? String,
                       !translatedName.isEmpty {
                        Log.debug("获取翻译结果:\(translatedName)")
                        completion?(translatedName)
                        if let gameID {
                            let realm = Database.realm
                            if let game = realm.object(ofType: Game.self, forPrimaryKey: gameID) {
                                var extras = (try? game.extras?.jsonObject() as? [String: Any]) ?? [String: Any]()
                                extras["translatedName"] = translatedName
                                if let extrasData = extras.jsonData() {
                                    try? realm.write {
                                        game.extras = extrasData
                                    }
                                }
                            }
                        }
                    } else {
                        Log.debug("解析封面翻译失败")
                        completion?(name)
                    }
                }
                task.resume()
            }
        }
    }
    
    static func translateGameName(_ name: String, gameID: String? = nil, completion: ((String) -> Void)? = nil) {
        MatchOperation.translateGameName(name, gameID: gameID, completion: completion)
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
        guard coverMatch.gameType != .unknown && coverMatch.gameType != .notSupport else { return }
        let operation = MatchOperation(coverMatch: coverMatch)
        queue.addOperation(operation)
    }
    
    
}
