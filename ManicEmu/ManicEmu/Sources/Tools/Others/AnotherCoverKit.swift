//
//  AnotherCoverKit.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/30.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation

/// Looks up one cover through cover-match.
/// The returned URL is the image itself and needs no request header.
enum AnotherCoverKit {
    enum Lookup {
        case matched(URL)
        /// The name or platform has no cover. Do not ask again next launch.
        case unavailable
        /// Network, rate limit, or an unreadable response. Try again next launch.
        case retryLater
    }
    
    private static let maxNameLength = 200
    
    static func lookup(gameType: GameType, name: String, completion: @escaping (Lookup) -> Void) {
        let query = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
        let platform = gameType.localizedShortName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !platform.isEmpty,
              var components = URLComponents(url: R.URLs.CoverMatch, resolvingAgainstBaseURL: false) else {
            completion(.unavailable)
            return
        }
        components.queryItems = [
            URLQueryItem(name: "name", value: query),
            URLQueryItem(name: "platform", value: platform)
        ]
        guard let url = components.url else {
            completion(.retryLater)
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.addValue(R.Cipher.CoverTranslate, forHTTPHeaderField: "X-Cover-Token")
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, response, error in
            if error != nil {
                completion(.retryLater)
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            #if DEBUG
            Log.debug("[AnotherCover] \(platform) status \(status)")
            #endif
            switch status {
            case 200:
                guard let data,
                      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let token = payload["token"] as? String,
                      isBoxartToken(token) else {
                    completion(.retryLater)
                    return
                }
                completion(.matched(R.URLs.CoverBoxart.appendingPathComponent(token)))
            case 400, 404:
                completion(.unavailable)
            default:
                completion(.retryLater)
            }
        }.resume()
    }
    
    /// Tokens are base64url without padding. Anything else is not an image address.
    private static func isBoxartToken(_ token: String) -> Bool {
        guard (16...512).contains(token.count) else { return false }
        return token.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "_" || character == "-")
        }
    }
}
