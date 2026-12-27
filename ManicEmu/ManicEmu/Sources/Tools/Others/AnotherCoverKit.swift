//
//  AnotherCoverKit.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/30.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
import Kingfisher
#if canImport(Vision)
import Vision
#endif

/// Serializes fallback searches across automatic imports and manual searches.
final class AnotherCoverKit {
    enum Lookup {
        case matched([URL])
        case unavailable
        case retryLater
    }

    // Wire identifiers are independent of display language. Only send supported platforms.
    private static func platform(for gameType: GameType) -> String? {
        switch gameType {
        case .nes: return "nes"
        case .fds: return "fds"
        case .snes: return "snes"
        case ._3ds: return "3ds"
        case .gb: return "gb"
        case .gbc: return "gbc"
        case .gba: return "gba"
        case .ds: return "nds"
        case .psp: return "psp"
        case .md: return "md"
        case .mcd: return "mcd"
        case .sg1000: return "sg-1000"
        case .gg: return "gg"
        case .ms: return "ms"
        case .ss: return "ss"
        case .n64: return "n64"
        case .ps1: return "ps1"
        case .ps2: return "ps2"
        case .dc: return "dc"
        case .arcade: return "arcade"
        case .a2600: return "2600"
        case .a5200: return "5200"
        case .jaguar: return "jaguar"
        case .lynx: return "lynx"
        case .xbox: return "xbox"
        case .xbox360: return "xbox360"
        case .ngc: return "ngc"
        case .wii: return "wii"
        case .wiiu: return "wiiu"
        case .psv: return "psv"
        default: return nil
        }
    }

    private struct Search: Hashable {
        let platform: String
        let title: String
    }

    private static let shared = AnotherCoverKit()
    private let queue = DispatchQueue(label: "com.aoshuang.manicemu.cover-match")
    private let cooldownKey = "coverMatchRetryAfter"
    private var callbacks = [Search: [(Lookup) -> Void]]()
    private var pending = [Search]()
    private var cache = [Search: (result: Lookup, expires: Date)]()
    private var busy = false
    private var nextStart = DispatchTime.now()

    static func lookup(gameType: GameType, name: String, original: String, automatic: Bool,
                       completion: @escaping (Lookup) -> Void) {
        guard let platform = platform(for: gameType) else {
            #if DEBUG
            Log.debug("[AnotherCover] unsupported \(gameType.localizedShortName)")
            #endif
            completion(.unavailable)
            return
        }
        let title = name.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: #"(?i)\s*(\[(?:!|[abho]\d*|t[+-][^\]]+)\]|\((?:u|e|j|usa|europe|japan|world|rev [a-z0-9]+|disc \d+)\))"#,
                                  with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        guard !title.isEmpty, title.utf16.count <= 200 else {
            completion(.unavailable)
            return
        }
        let key = Search(platform: platform, title: title)
        shared.queue.async {
            shared.enqueue(key) { result in
                guard automatic, case .matched(let urls) = result, let first = urls.first else {
                    completion(result)
                    return
                }
                verify(first, title: title, original: original, completion: completion)
            }
        }
    }

    private func enqueue(_ key: Search, completion: @escaping (Lookup) -> Void) {
        if let hit = cache[key], hit.expires > Date() {
            #if DEBUG
            Log.debug("[AnotherCover] \(key.platform) cached")
            #endif
            completion(hit.result)
            return
        }
        callbacks[key, default: []].append(completion)
        guard callbacks[key]?.count == 1 else { return }
        pending.append(key)
        startNext()
    }

    private func startNext() {
        guard !busy, !pending.isEmpty else { return }
        busy = true
        let key = pending.removeFirst()
        let deadline = UserDefaults.standard.double(forKey: cooldownKey)
        let wait = min(60, max(0, deadline - Date().timeIntervalSince1970))
        queue.asyncAfter(deadline: max(nextStart, .now() + wait)) {
            self.request(key)
        }
    }

    private func request(_ key: Search) {
        guard var components = URLComponents(url: R.URLs.CoverMatch, resolvingAgainstBaseURL: false) else {
            finish(key, .retryLater, ttl: 30)
            return
        }
        components.queryItems = [
            URLQueryItem(name: "name", value: key.title),
            URLQueryItem(name: "platform", value: key.platform),
            URLQueryItem(name: "v", value: "2")
        ]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else {
            finish(key, .unavailable, ttl: 600)
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.addValue(R.Cipher.CoverTranslate, forHTTPHeaderField: "X-Cover-Token")
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        // Keep below the existing ten searches per five seconds, including cache hits at the edge.
        nextStart = .now() + .milliseconds(550)
        URLSession.shared.dataTask(with: request) { data, response, error in
            self.queue.async {
                self.handle(key, data: data, response: error == nil ? response as? HTTPURLResponse : nil)
            }
        }.resume()
    }

    private func handle(_ key: Search, data: Data?, response: HTTPURLResponse?) {
        let status = response?.statusCode ?? -1
        #if DEBUG
        Log.debug("[AnotherCover] \(key.platform) status \(status)")
        #endif
        switch status {
        case 200:
            guard let data, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                finish(key, .retryLater, ttl: 30)
                return
            }
            // Also understand a single token during gradual deployment or rollback.
            let tokens = body["candidates"] as? [String] ?? (body["token"] as? String).map { [$0] } ?? []
            let urls = tokens.prefix(5).filter(Self.isBoxartToken).map { R.URLs.CoverBoxart.appendingPathComponent($0) }
            #if DEBUG
            Log.debug("[AnotherCover] candidates=\(urls.count)")
            #endif
            finish(key, urls.isEmpty ? .retryLater : .matched(urls), ttl: urls.isEmpty ? 30 : 3600)
        case 400, 404:
            finish(key, .unavailable, ttl: 600)
        case 429:
            let seconds = Int(response?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5
            let delay = TimeInterval(min(60, max(5, seconds))) + 0.25
            UserDefaults.standard.set(Date().timeIntervalSince1970 + delay, forKey: cooldownKey)
            finish(key, .retryLater, ttl: delay)
        default:
            finish(key, .retryLater, ttl: 30)
        }
    }

    private func finish(_ key: Search, _ result: Lookup, ttl: TimeInterval) {
        if cache.count >= 512 {
            let now = Date()
            cache = cache.filter { $0.value.expires > now }
            if cache.count >= 512, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) {
                cache[oldest.key] = nil
            }
        }
        cache[key] = (result, Date().addingTimeInterval(ttl))
        let waiting = callbacks.removeValue(forKey: key) ?? []
        busy = false
        startNext()
        for callback in waiting { callback(result) }
    }

    // The upstream has no title field. Reuse the image in Kingfisher and keep uncertain
    // results available for manual selection instead of attaching the first hit blindly.
    private static func verify(_ url: URL, title: String, original: String, completion: @escaping (Lookup) -> Void) {
        #if canImport(Vision)
        KingfisherManager.shared.retrieveImage(with: url) { result in
            guard case .success(let value) = result, let image = value.image.cgImage else {
                completion(.retryLater)
                return
            }
            DispatchQueue.global(qos: .utility).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                let hasKanji = original.range(of: #"[ぁ-ヿ一-鿿]"#, options: .regularExpression) != nil
                let hasHangul = original.range(of: #"[가-힣]"#, options: .regularExpression) != nil
                let primary = hasKanji ? "ja-JP" : (hasHangul ? "ko-KR" : "en-US")
                do {
                    let languages = try request.supportedRecognitionLanguages()
                    request.recognitionLanguages = primary != "en-US" && languages.contains(primary) ? [primary, "en-US"] : ["en-US"]
                    try VNImageRequestHandler(cgImage: image).perform([request])
                    let observations = (request.results ?? []).filter {
                        $0.boundingBox.height >= 0.035 && $0.boundingBox.width > $0.boundingBox.height * 0.5
                    }
                    let lines = observations.compactMap { observation -> String? in
                        guard let text = observation.topCandidates(1).first, text.confidence >= 0.4 else { return nil }
                        return text.string
                    }
                    let matches: Bool
                    if hasKanji || hasHangul {
                        // Stylized edition labels are less legible than the main title.
                        let labels = observations.flatMap { $0.topCandidates(3).map(\.string) }
                        matches = matchesLocalizedArtwork(original: original, lines: lines, labels: labels)
                            || matchesArtwork(title: title, lines: lines)
                    } else {
                        matches = matchesArtwork(title: title, lines: lines)
                    }
                    #if DEBUG
                    Log.debug("[AnotherCover] artwork verified=\(matches) language=\(primary) lines=\(lines.count)")
                    #endif
                    completion(matches ? .matched([url]) : .unavailable)
                } catch {
                    completion(.unavailable)
                }
            }
        }
        #else
        completion(.unavailable)
        #endif
    }

    private static func matchesLocalizedArtwork(original: String, lines: [String], labels: [String]) -> Bool {
        // Japanese releases can share the original Chinese title across scripts.
        let simplified = StringTransform("Hant-Hans")
        let text = lines.joined(separator: " ").applyingTransform(simplified, reverse: false) ?? ""
        let title = original.applyingTransform(simplified, reverse: false) ?? original
        let editions = [("女孩版", "ガール"), ("男孩版", "ボーイ")]
        for (suffix, marker) in editions where title.hasSuffix(suffix) {
            let titleKey = CoverNameMatch.Name(String(title.dropLast(suffix.count))).key
            // Kana voicing marks can disappear in stylized subtitles.
            func unvoiced(_ label: String) -> String {
                label.decomposedStringWithCanonicalMapping.components(separatedBy: .nonBaseCharacters).joined()
            }
            let markerKey = unvoiced(marker)
            let platformKey = unvoiced("ゲームボーイ")
            let edition = labels.contains { line in
                let key = unvoiced(line)
                return key.contains(suffix) || (key.contains(markerKey) && !key.contains(platformKey))
            }
            guard edition, titleKey.count >= 3 else { return false }
            return labels.contains { line in
                CoverNameMatch.Name(line.applyingTransform(simplified, reverse: false) ?? line).key == titleKey
            }
        }
        return matchesArtwork(title: title, lines: [text])
    }

    private static func matchesArtwork(title: String, lines: [String]) -> Bool {
        let query = CoverNameMatch.Name(title)
        guard !query.key.isEmpty else { return false }
        // Keep isolated Roman numerals with adjacent title lines. Do not match a
        // series name against a differently numbered installment.
        let words = CoverNameMatch.Name(lines.joined(separator: " ")).words
        for start in words.indices {
            var key = ""
            for end in start..<words.count {
                key += words[end]
                if !query.key.hasPrefix(key) { break }
                if key == query.key {
                    if end + 1 < words.count {
                        let next = words[end + 1]
                        if next.first?.isNumber == true || ["dx", "plus", "remastered"].contains(next) { break }
                    }
                    return true
                }
            }
        }
        return false
    }

    /// Tokens are base64url without padding. Anything else is not an image address.
    private static func isBoxartToken(_ token: String) -> Bool {
        guard (16...512).contains(token.count) else { return false }
        return token.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "_" || character == "-")
        }
    }
}
