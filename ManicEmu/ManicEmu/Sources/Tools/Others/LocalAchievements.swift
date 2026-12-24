// SPDX-License-Identifier: AGPL-3.0-or-later
import RealmSwift
import CryptoKit
import ZIPFoundation

/// Device-local lifetime record. Removing a cartridge or signing out of RA keeps it intact.
final class LocalAchievementRecord: Object {
    @Persisted(primaryKey: true) var id: String
    @Persisted(indexed: true) var setID: String
    @Persisted var achievementID: Int
    @Persisted var softcoreDate: Date?
    @Persisted var hardcoreDate: Date?
    @Persisted var points: Int
}

final class LocalAchievements {
    static let shared = LocalAchievements()
    private init() {
        if !failedUnlocks.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.retryUnlocks() }
        }
    }

    // MARK: - Cartridge registry

    private static let baseURL = URL(string: "https://games.manicemu.site/achievements/")!

    private struct Configuration {
        let platform: GameType
        let consoleID: UInt32
        let setID: String
        let sizes: Set<Int>
        let md5: Set<String>
        let version: Int
        let manifest: URL

        func asset(_ name: String) throws -> URL {
            guard !name.isEmpty, name.count <= 128, !name.hasPrefix("."),
                  name.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }) else {
                throw ResourceError.invalid
            }
            return manifest.deletingLastPathComponent().appendingPathComponent(name)
        }
    }

    // MARK: - Signed game index

    private static let platforms: [String: (GameType, UInt32)] = [
        "gba": (.gba, 5), "gb": (.gb, 4), "gbc": (.gbc, 6),
        "nes": (.nes, 7), "snes": (.snes, 3), "md": (.md, 1)
    ]

    private struct GameIndex: Codable {
        struct Entry: Codable {
            let platform, setID: String
            let manifestVersion: Int
            let manifestFolders: [String]?
            let sizes: [Int]
            let md5: [String]
        }

        let schemaVersion, version: Int
        let games: [Entry]
        var signature: String?

        // The publisher signs compact, sorted JSON containing only ASCII identifiers and integers.
        func verified(allowLegacyPaths: Bool = false) throws -> [Configuration] {
            guard schemaVersion == 1, version > 0, (1...4096).contains(games.count),
                  let signature, let bytes = Data(base64Encoded: signature),
                  let key = Data(base64Encoded: "nmOm+W62/WudAvl7ey2w/aOInentRMveqNYTnzI19HE=") else {
                throw ResourceError.invalid
            }
            var payload = self
            payload.signature = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let signer = try Curve25519.Signing.PublicKey(rawRepresentation: key)
            guard try signer.isValidSignature(bytes, for: encoder.encode(payload)) else { throw ResourceError.invalid }

            var ids = Set<String>()
            var hashes = Set<String>()
            return try games.map { game -> Configuration in
                guard let (platform, consoleID) = platforms[game.platform],
                      game.setID.range(of: #"^[a-zA-Z0-9_-]{1,80}\z"#, options: .regularExpression) != nil,
                      ids.insert(game.setID).inserted,
                      game.sizes.allSatisfy({ $0 > 0 }), !game.md5.isEmpty else { throw ResourceError.invalid }
                for hash in game.md5 {
                    guard hash.utf8.count == 32, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                          hashes.insert(hash).inserted else { throw ResourceError.invalid }
                }
                let directory: URL
                if let folders = game.manifestFolders {
                    guard allowLegacyPaths, game.manifestVersion == 0, !folders.isEmpty,
                          folders.allSatisfy({ $0.range(of: #"^[a-zA-Z0-9 _-]{1,128}\z"#, options: .regularExpression) != nil })
                    else { throw ResourceError.invalid }
                    directory = folders.reduce(baseURL.deletingLastPathComponent()) { $0.appendingPathComponent($1) }
                } else {
                    guard game.manifestVersion > 0 else { throw ResourceError.invalid }
                    directory = baseURL.appendingPathComponent(game.setID)
                }
                return Configuration(platform: platform, consoleID: consoleID, setID: game.setID,
                                     sizes: Set(game.sizes), md5: Set(game.md5), version: game.manifestVersion,
                                     manifest: directory.appendingPathComponent("manifest.json"))
            }
        }
    }

    private static func bundledData(_ name: String) throws -> Data {
        let path = "LocalAchievements/\(name)"
        let file = URL(fileURLWithPath: R.Path.Resource).appendingPathComponent(path)
        #if !os(tvOS)
        // Same-build installs may still have an older unpacked System.bundle.
        if !FileManager.default.fileExists(atPath: file.path),
           let url = Bundle.main.url(forResource: "System", withExtension: "core") {
            let archive = try Archive(url: url, accessMode: .read)
            guard let entry = archive[path], entry.uncompressedSize <= 2_097_152 else { throw ResourceError.invalid }
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return data
        }
        #endif
        return try Data(contentsOf: file)
    }

    private static func bundledIndex(_ name: String) -> (version: Int, games: [Configuration]) {
        do {
            let data = try bundledData(name)
            let index = try JSONDecoder().decode(GameIndex.self, from: data)
            return (index.version, try index.verified(allowLegacyPaths: name == "legacy.json"))
        } catch {
            Log.error("[LocalAchievements] Cannot load \(name): \(error)")
            return (0, [])
        }
    }

    private struct CachedIndex: Codable {
        let index: GameIndex
        let etag: String?
        let checked: Date
    }

    // Loaded after ResourcesKit has installed System.core. A broken resource must not block recovery.
    private static let bundled = bundledIndex("index.json")
    private static let legacy = bundledIndex("legacy.json").games
    private static var games = bundled.games

    // Game settings can query support outside the main thread.
    private static let registryLock = NSLock()
    private static var registered = lookup(games)
    private static var byHash: [String: Configuration] {
        get {
            registryLock.lock()
            defer { registryLock.unlock() }
            return registered
        }
        set {
            registryLock.lock()
            registered = newValue
            registryLock.unlock()
        }
    }

    private static func lookup(_ games: [Configuration]) -> [String: Configuration] {
        // A current entry takes precedence over an overlapping legacy size hint.
        var result = Dictionary(uniqueKeysWithValues: legacy.flatMap { game in game.md5.map { ($0, game) } })
        for game in games {
            for hash in game.md5 { result[hash] = game }
        }
        return result
    }

    private var cachedIndex: CachedIndex?
    private var deferredGames: [Configuration]?
    private static let checkInterval: TimeInterval = 2 * 60 * 60
    private var checking = false
    private var monitoring = false
    private var lastAttempt: Date?

    private func monitorIndex() {
        guard !monitoring else { return }
        monitoring = true
        Log.debug("[LocalAchievements] Bundled index v\(Self.bundled.version), \(Self.byHash.count) ROMs")
        if let data = try? Data(contentsOf: Self.cacheURL("index")) {
            do {
                let cache = try JSONDecoder().decode(CachedIndex.self, from: data)
                guard cache.index.version >= Self.bundled.version else { throw ResourceError.invalid }
                let games = try cache.index.verified()
                try Self.validateUpgrade(games)
                cachedIndex = cache
                Self.games = games
                Self.byHash = Self.lookup(games)
                Log.debug("[LocalAchievements] Cached index v\(cache.index.version)")
            } catch {
                Log.debug("[LocalAchievements] Invalid cached index, using bundled games")
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in self.refreshIndex() }
        NotificationCenter.default.addObserver(forName: R.NotificationName.StopPlayGame,
                                               object: nil, queue: .main) { _ in self.applyDeferredIndex() }
        refreshIndex()
    }

    // Published hashes cannot change ownership or lose access to existing progress.
    private static func validateUpgrade(_ games: [Configuration]) throws {
        let next = lookup(games)
        for (hash, current) in byHash {
            guard let candidate = next[hash], candidate.setID == current.setID,
                  candidate.platform == current.platform, candidate.version >= current.version else {
                throw ResourceError.invalid
            }
        }
    }

    private func refreshIndex() {
        guard !checking else { return }
        if let checked = cachedIndex?.checked, (0..<Self.checkInterval).contains(Date().timeIntervalSince(checked)) {
            return
        }
        if let lastAttempt, (0..<300).contains(Date().timeIntervalSince(lastAttempt)) { return }
        lastAttempt = Date()
        checking = true
        let cache = cachedIndex
        Task { @MainActor in
            defer { checking = false }
            do {
                let url = Self.baseURL.appendingPathComponent("index.json")
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
                request.setValue(cache?.etag, forHTTPHeaderField: "If-None-Match")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, http.url == url else { throw ResourceError.invalid }
                let updated: CachedIndex
                var changes: [Configuration]?
                if http.statusCode == 304, let cache, cache.etag != nil {
                    updated = CachedIndex(index: cache.index, etag: cache.etag, checked: Date())
                } else {
                    guard http.statusCode == 200, data.count <= 2_097_152 else { throw ResourceError.invalid }
                    let (index, games) = try await Task.detached {
                        let index = try JSONDecoder().decode(GameIndex.self, from: data)
                        return (index, try index.verified())
                    }.value
                    guard index.version >= (cache?.index.version ?? Self.bundled.version),
                          index.version != cache?.index.version || index.signature == cache?.index.signature else {
                        throw ResourceError.invalid
                    }
                    try Self.validateUpgrade(games)
                    if index.version != cache?.index.version { changes = games }
                    updated = CachedIndex(index: index, etag: http.value(forHTTPHeaderField: "ETag"), checked: Date())
                }
                try Self.writeCache(updated, to: Self.cacheURL("index"))
                cachedIndex = updated
                Log.debug("[LocalAchievements] Index HTTP \(http.statusCode) v\(updated.index.version), \(updated.index.games.count) sets")
                if let changes {
                    deferredGames = changes
                    applyDeferredIndex()
                }
            } catch {
                Log.debug("[LocalAchievements] Keeping current index: \(error)")
            }
        }
    }

    private func applyDeferredIndex() {
        guard let next = deferredGames, !PlayViewController.isGaming else { return }
        deferredGames = nil
        let previous = Self.byHash
        Self.games = next
        Self.byHash = Self.lookup(next)
        let changed = next.filter { game in
            game.md5.contains { previous[$0]?.version != game.version || previous[$0]?.sizes != game.sizes }
        }
        Self.scan(changed, updating: true)
    }

    private static let worker = DispatchQueue(label: "com.aoshuang.manicemu.local-achievements", qos: .userInitiated)
    private static func key(_ id: String) -> String { "LocalAchievements.rom." + id }

    /// Cells only query the local index. Launch and list entry verify the current file.
    private func digest(_ game: Game) -> String? {
        guard let value = UserDefaults.standard.string(forKey: Self.key(game.id)),
              Self.byHash[value]?.platform == game.gameType, game.isLibretroType else { return nil }
        return value
    }

    func supports(_ game: Game) -> Bool { digest(game) != nil }

    private static func index(_ game: Game, candidates: [Configuration]? = nil, updating: Bool = false,
                              completion: (() -> Void)? = nil) {
        let platform = game.gameType
        guard candidates != nil || games.contains(where: { $0.platform == platform })
                || legacy.contains(where: { $0.platform == platform }) else { completion?(); return }
        let id = game.id, url = game.romUrl
        worker.async {
            if let candidates {
                let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                let hash = UserDefaults.standard.string(forKey: key(id))
                guard candidates.contains(where: { entry in
                    if let hash { return entry.md5.contains(hash) }
                    // Unknown variant sizes get a one-time scan when a new set arrives.
                    return (updating && entry.md5.count > entry.sizes.count) || size.map(entry.sizes.contains) == true
                }) else { return }
            }
            let hash = BitBopKit.fileDigest(at: url)?.map { String(format: "%02x", $0) }.joined()
            DispatchQueue.main.async {
                guard !game.isInvalidated, !game.isDeleted else { return }
                if let hash, byHash[hash]?.platform == platform {
                    UserDefaults.standard.set(hash, forKey: key(id))
                } else if UserDefaults.standard.object(forKey: key(id)) != nil {
                    UserDefaults.standard.removeObject(forKey: key(id))
                }
                if let completion { completion() }
                else if shared.supports(game), !game.safeMode, game.enableAchievements { shared.prepare(game) {} }
            }
        }
    }

    static func indexImportedGame(_ game: Game) {
        // Resolve after the importing Realm commits. The registry is owned by the main thread.
        guard platforms.values.contains(where: { $0.0 == game.gameType }) else { return }
        let reference = ThreadSafeReference(to: game)
        DispatchQueue.main.async {
            if let game = Database.realm.resolve(reference), !game.isDeleted { index(game) }
        }
    }

    static func indexLibrary() {
        shared.monitorIndex()
        scan(games + legacy)
    }

    private static func scan(_ entries: [Configuration], updating: Bool = false) {
        for (platform, candidates) in Dictionary(grouping: entries, by: { $0.platform }) {
            for game in Database.realm.objects(Game.self).where({ !$0.isDeleted && $0.gameType == platform }) {
                index(game, candidates: candidates, updating: updating)
            }
        }
    }

    // MARK: - Resource bundles

    private struct Manifest: Codable {
        let schemaVersion, version: Int
        let platform, engine: String
        let sets: [Collection]
        struct Collection: Codable {
            let id, title, mastery: String
            let variants: [Variant]
        }
        struct Variant: Codable {
            let md5: [String]
            let catalog, rules: String
        }

        func match(_ hash: String) throws -> (Collection, Variant) {
            let matches = sets.flatMap { set in
                set.variants.filter { $0.md5.contains(hash) }.map { (set, $0) }
            }
            guard schemaVersion == 1, version > 0, engine == "rcheevos", matches.count == 1,
                  let match = matches.first, !match.0.id.isEmpty, !match.0.id.contains(":"),
                  !match.0.title.isEmpty else { throw ResourceError.invalid }
            return match
        }
    }

    private struct Award: Codable {
        let id, points: Int
        let title, description, category: String
    }

    private struct Rules: Codable {
        let `guard`: String?
        let achievements: [Rule]
        struct Rule: Codable {
            let id: Int
            let badge, condition: String
        }
    }

    private struct Resources: Codable {
        let manifest: Manifest
        let catalog: [Award]
        let rules: Rules
    }

    private enum ResourceError: Error { case invalid }

    private struct Pack {
        let version: Int
        let set: Manifest.Collection
        let catalog: [Award]
        let badges: [Int: String]
        let conditions: [NSNumber: String]
        let mastery: String
        let consoleID: UInt32

        init(_ data: Resources, config: Configuration, hash: String) throws {
            let (set, _) = try data.manifest.match(hash)
            let rules = data.rules.achievements
            let ids = Set(data.catalog.map(\.id))
            guard set.id == config.setID, data.manifest.platform == config.platform.rawValue.components(separatedBy: ".").last,
                  !ids.isEmpty, ids.count <= 512, ids.count == data.catalog.count,
                  rules.count == ids.count, Set(rules.map(\.id)) == ids,
                  data.catalog.allSatisfy({ (1...Int(UInt32.max)).contains($0.id) &&
                      (0...100_000).contains($0.points) && !$0.title.isEmpty }) else { throw ResourceError.invalid }
            var conditions = [NSNumber: String]()
            var badges = [Int: String]()
            for rule in rules {
                let condition = [data.rules.guard, rule.condition].compactMap { $0 }.joined(separator: "_")
                guard !rule.condition.isEmpty, condition.utf8.count <= 16384,
                      !condition.utf8.contains(0) else { throw ResourceError.invalid }
                conditions[NSNumber(value: rule.id)] = condition
                badges[rule.id] = try config.asset(rule.badge).absoluteString
            }
            guard LibretroCore.validateLocalRules(conditions, consoleID: config.consoleID) else { throw ResourceError.invalid }
            self.version = data.manifest.version
            self.set = set
            self.catalog = data.catalog
            self.badges = badges
            self.conditions = conditions
            self.mastery = try config.asset(set.mastery).absoluteString
            self.consoleID = config.consoleID
        }
    }

    private var packs = [String: Pack]()
    private var pending = [String: [() -> Void]]()
    private var updates = [String: (previous: Pack, resources: Resources)]()

    /// Resolve candidates before any RA login, metadata request or core configuration.
    func resolve(_ game: Game, forPlay: Bool = false, completion: @escaping () -> Void) {
        applyDeferredIndex()
        if monitoring { refreshIndex() }
        Self.index(game) {
            guard self.supports(game), !forPlay || (!game.safeMode && game.enableAchievements),
                  self.pack(for: game) == nil else { completion(); return }
            UIView.makeLoading()
            self.prepare(game) {
                UIView.hideLoading()
                guard !game.isInvalidated, !game.isDeleted else { return }
                completion()
            }
        }
    }

    private func prepare(_ game: Game, completion: @escaping () -> Void) {
        guard let hash = digest(game), let config = Self.byHash[hash] else {
            completion()
            return
        }
        if let pack = packs[hash], pack.version >= config.version || pending[hash] != nil {
            completion()
            return
        }
        if pending[hash] != nil { pending[hash]?.append(completion); return }
        pending[hash] = [completion]
        Task { @MainActor in
            defer {
                self.pending[hash] = nil
                if let current = Self.byHash[hash], current.version > config.version,
                   !game.isInvalidated, !game.isDeleted {
                    self.prepare(game) {}
                }
            }
            let cache = Self.cacheURL(hash)
            let cached = await Task.detached {
                try? Pack(JSONDecoder().decode(Resources.self, from: Data(contentsOf: cache)), config: config, hash: hash)
            }.value
            if let cached {
                self.finish(hash, pack: cached)
                if config.version > 0, cached.version >= config.version { return }
            }
            let updated = await Task.detached { () -> (Pack, Resources)? in
                do {
                    let manifest: Manifest = try await Self.fetch(config.manifest)
                    let (set, variant) = try manifest.match(hash)
                    guard set.id == config.setID, manifest.version >= config.version else { throw ResourceError.invalid }
                    if let cached {
                        guard manifest.version > cached.version, set.id == cached.set.id else { return nil }
                    }
                    async let catalog: [Award] = Self.fetch(config.asset(variant.catalog))
                    async let rules: Rules = Self.fetch(config.asset(variant.rules))
                    let data = try await Resources(manifest: manifest, catalog: catalog, rules: rules)
                    let pack = try Pack(data, config: config, hash: hash)
                    if cached == nil { Self.save(data, to: cache) }
                    return (pack, data)
                } catch {
                    Log.debug("[LocalAchievements] Resource update failed: \(error)")
                    return nil
                }
            }.value
            if let (pack, data) = updated {
                // Keep the last working file until the candidate can read real core memory.
                if let cached { self.updates[hash] = (cached, data) }
                self.finish(hash, pack: pack)
            } else if cached == nil { self.finish(hash, pack: nil) }
        }
    }

    private static func writeCache(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    private static func save(_ resources: Resources, to url: URL) {
        do {
            try writeCache(resources, to: url)
        } catch {
            Log.error("[LocalAchievements] Cannot cache resources: \(error)")
        }
    }

    private func finish(_ hash: String, pack: Pack?) {
        packs[hash] = pack
        let callbacks = pending[hash] ?? []
        pending[hash] = []
        callbacks.forEach { $0() }
    }

    private static func cacheURL(_ hash: String) -> URL {
        #if os(tvOS)
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return directory.appendingPathComponent("LocalAchievements/\(hash).json")
    }

    private static func fetch<T: Decodable>(_ url: URL) async throws -> T {
        let request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 6)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host == url.host, http.url?.scheme == "https", data.count <= 2_097_152 else {
            throw ResourceError.invalid
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Presentation and persistence

    /// Only the presentation layer uses Cheevos objects, never the network client.
    final class Badge: CheevosAchievement {
        fileprivate var hardcoreDate: Date?
        fileprivate var softcoreDate: Date?

        func selectMode(hardcore: Bool) {
            unlockTime = hardcore ? hardcoreDate : softcoreDate
            unlocked = unlockTime != nil
        }
    }

    enum Event {
        case achievement(CheevosAchievement)
        case summary(CheevosSummary)
        case completion
        case tracker(CheevosLeaderboardTracker)
        case leaderboard(CheevosLeaderboard)
        case message(String)
        case resetProgress
        case refreshProgress(id: Int, value: Int, target: Int)

        /// Only the existing RetroAchievements notification crosses an untyped boundary.
        init?(notification: Notification) {
            switch notification.object {
            case let item as CheevosAchievement: self = .achievement(item)
            case let summary as CheevosSummary: self = .summary(summary)
            case is CheevosCompletion: self = .completion
            case let tracker as CheevosLeaderboardTracker: self = .tracker(tracker)
            case let board as CheevosLeaderboard: self = .leaderboard(board)
            case let message as String: self = .message(message)
            default: return nil
            }
        }
    }

    private final class Session {
        let hash: String
        let pack: Pack
        var hardcore: Bool
        var measured = [Int: (Int, Int)]()
        var unlocked: Set<Int>
        var lastPopup: TimeInterval = 0

        let present: (Event) -> Void

        init(hash: String, pack: Pack, hardcore: Bool, unlocked: Set<Int>, present: @escaping (Event) -> Void) {
            self.present = present
            self.hash = hash
            self.pack = pack
            self.hardcore = hardcore
            self.unlocked = unlocked
        }
    }

    private var session: Session?

    private func pack(for game: Game) -> Pack? {
        guard let hash = digest(game) else { return nil }
        if let session, session.hash == hash { return session.pack }
        return packs[hash]
    }

    var gamerscore: Int {
        Database.realm.objects(LocalAchievementRecord.self).where { $0.hardcoreDate != nil }.sum(ofProperty: "points")
    }

    private func records(for pack: Pack) -> [Int: LocalAchievementRecord] {
        let setID = pack.set.id
        let records = Database.realm.objects(LocalAchievementRecord.self).where { $0.setID == setID }
        return Dictionary(uniqueKeysWithValues: records.map { ($0.achievementID, $0) })
    }

    func count(for game: Game) -> String {
        guard let pack = pack(for: game) else { return "" }
        let records = records(for: pack)
        let hard = game.enableHarcore
        let earned = pack.catalog.filter { hard ? records[$0.id]?.hardcoreDate != nil : records[$0.id]?.softcoreDate != nil }
        return "\(earned.count)/\(pack.catalog.count)"
    }

    private func badge(_ award: Award, pack: Pack, record: LocalAchievementRecord?) -> Badge {
        let item = Badge()
        item._id = award.id
        item.title = award.title
        item._description = award.description
        item.points = record?.hardcoreDate == nil ? award.points : (record?.points ?? award.points)
        item.badgeName = pack.badges[award.id]
        item.unlockedBadgeUrl = pack.badges[award.id]
        item.activeBadgeUrl = item.unlockedBadgeUrl
        item.hardcoreUnlocked = record?.hardcoreDate != nil
        item.softcoreUnlocked = record?.softcoreDate != nil
        item.hardcoreDate = record?.hardcoreDate
        item.softcoreDate = record?.softcoreDate
        item.selectMode(hardcore: session?.hardcore ?? false)
        // The shared badge UI combines both flags for a win condition.
        item.isProgression = award.category == "progression" || award.category == "win_condition"
        item.isMissable = award.category == "missable" || award.category == "win_condition"
        if let session, session.pack.set.id == pack.set.id, let (value, target) = session.measured[award.id] {
            item.measuredProgress = "\(value)/\(target)"
            item.measuredPercent = CGFloat(value) * 100 / CGFloat(target)
        }
        return item
    }

    func gameInfo(for game: Game) -> CheevosGame? {
        guard let pack = pack(for: game) else { return nil }
        let info = CheevosGame()
        info.title = pack.set.title
        info.badgeUrl = pack.mastery
        let subset = CheevosSubset()
        subset.isCore = true
        subset.title = pack.set.title
        subset.numAchievements = pack.catalog.count
        info.subsets = [subset]
        let records = records(for: pack)
        info.achievements = pack.catalog.map { badge($0, pack: pack, record: records[$0.id]) }
        return info
    }

    private struct Unlock: Codable {
        let setID: String
        let id, points: Int
        let hardcore: Bool
        let date: Date

        var key: String { "\(setID):\(id)" }
    }

    // Only failed writes need a recovery copy. Realm remains the source of truth.
    private static let retryKey = "LocalAchievements.failedUnlocks"
    private var failedUnlocks: [Unlock] = {
        guard let data = UserDefaults.standard.data(forKey: LocalAchievements.retryKey) else { return [] }
        return (try? JSONDecoder().decode([Unlock].self, from: data)) ?? []
    }()
    private var retryScheduled = false

    private func saveFailures() {
        if failedUnlocks.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.retryKey)
        } else if let data = try? JSONEncoder().encode(failedUnlocks) {
            UserDefaults.standard.set(data, forKey: Self.retryKey)
        }
    }

    private func retryUnlocks() {
        guard !failedUnlocks.isEmpty else { return }
        failedUnlocks = failedUnlocks.filter { !persist($0) }
        saveFailures()
    }

    private func unlock(_ award: Award, in session: Session) {
        let unlock = Unlock(setID: session.pack.set.id, id: award.id, points: award.points,
                            hardcore: session.hardcore, date: Date())
        guard !failedUnlocks.contains(where: { $0.key == unlock.key && ($0.hardcore || !unlock.hardcore) }),
              !persist(unlock) else { return }
        failedUnlocks.append(unlock)
        saveFailures()
        guard !retryScheduled else { return }
        retryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak session] in
            guard let self else { return }
            self.retryScheduled = false
            self.retryUnlocks()
            if let session, self.session === session, !self.failedUnlocks.isEmpty {
                session.present(.message(R.string.localizable.localAchievementWriteFailed()))
            }
        }
    }

    private func persist(_ unlock: Unlock) -> Bool {
        let realm = Database.realm
        guard !realm.isInWriteTransaction, realm.configuration.inMemoryIdentifier == nil else { return false }
        do {
            let record = try realm.write { () -> LocalAchievementRecord in
                let record = realm.object(ofType: LocalAchievementRecord.self, forPrimaryKey: unlock.key) ?? LocalAchievementRecord()
                if record.realm == nil {
                    record.id = unlock.key
                    record.setID = unlock.setID
                    record.achievementID = unlock.id
                    realm.add(record)
                }
                if record.softcoreDate == nil || unlock.date < (record.softcoreDate ?? .distantFuture) {
                    record.softcoreDate = unlock.date
                }
                if unlock.hardcore && record.hardcoreDate == nil {
                    record.hardcoreDate = unlock.date
                    record.points = unlock.points
                }
                return record
            }
            if let session, session.pack.set.id == unlock.setID, !session.hardcore || unlock.hardcore,
               let award = session.pack.catalog.first(where: { $0.id == unlock.id }),
               session.unlocked.insert(unlock.id).inserted {
                session.measured[unlock.id] = nil
                Log.debug("[LocalAchievements] Unlocked \(record.id), hardcore=\(unlock.hardcore), score=\(gamerscore)")
                session.present(.achievement(badge(award, pack: session.pack, record: record)))
                if session.unlocked.count == session.pack.catalog.count { session.present(.completion) }
            }
            return true
        } catch {
            Log.error("[LocalAchievements] Cannot persist unlock: \(error)")
            return false
        }
    }

    // MARK: - Runtime events

    func startSession(for game: Game, hardcore: Bool, present: @escaping (Event) -> Void) {
        endSession()
        retryUnlocks()
        guard let hash = digest(game), let pack = packs[hash] else {
            present(.message(R.string.localizable.localAchievementsUnavailable()))
            return
        }
        start(hash: hash, pack: pack, hardcore: hardcore, present: present)
    }

    private func start(hash: String, pack: Pack, hardcore: Bool, present: @escaping (Event) -> Void) {
        let records = records(for: pack)
        let unlocked = Set(pack.catalog.compactMap { award -> Int? in
            let record = records[award.id]
            return (hardcore ? record?.hardcoreDate : record?.softcoreDate) != nil ? award.id : nil
        })
        let session = Session(hash: hash, pack: pack, hardcore: hardcore, unlocked: unlocked, present: present)
        self.session = session
        let rules = pack.conditions.filter { !unlocked.contains($0.key.intValue) }
        let started = LibretroCore.sharedInstance().startLocalRules(rules, consoleID: pack.consoleID) {
            [weak self, weak session] event, id, value, target in
            guard let self, let session, self.session === session else { return }
            switch event {
            case .ready:
                if let update = self.updates[hash], update.resources.manifest.version == pack.version {
                    self.updates[hash] = nil
                    Task.detached { Self.save(update.resources, to: Self.cacheURL(hash)) }
                }
                let info = CheevosSummary()
                info.title = pack.set.title + " (" + (session.hardcore ? R.string.localizable.hardcore() : R.string.localizable.softcore()) + ")"
                info.badgeUrl = pack.mastery
                info.coreAchievementsNum = pack.catalog.count
                info.unlockedAchievementsNum = session.unlocked.count
                Log.debug("[LocalAchievements] Ready \(pack.set.id) v\(pack.version), \(session.unlocked.count)/\(pack.catalog.count), hardcore=\(session.hardcore)")
                present(.summary(info))
            case .unavailable:
                self.recover(session, memoryUnavailable: true)
            case .resetProgress:
                session.measured.removeAll()
                session.lastPopup = 0
                present(.resetProgress)
            case .baseline, .progress:
                guard !session.unlocked.contains(id), target > 0 else { return }
                let previous = session.measured[id]?.0 ?? 0
                session.measured[id] = (value, target)
                guard event == .progress else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard value > previous, now - session.lastPopup >= 0.5 else {
                    present(.refreshProgress(id: id, value: value, target: target))
                    return
                }
                guard let award = pack.catalog.first(where: { $0.id == id }) else { return }
                session.lastPopup = now
                let item = self.badge(award, pack: pack, record: records[id])
                item.isProgressAchievement = true
                item.show = true
                present(.achievement(item))
            case .unlock:
                guard !session.unlocked.contains(id), let award = pack.catalog.first(where: { $0.id == id }) else { return }
                self.unlock(award, in: session)
            @unknown default: break
            }
        }
        if !started { recover(session, memoryUnavailable: false) }
    }

    private func recover(_ session: Session, memoryUnavailable: Bool) {
        let hash = session.hash
        guard let update = updates[hash], update.resources.manifest.version == session.pack.version else {
            if !memoryUnavailable { self.session = nil }
            session.present(.message(memoryUnavailable ? R.string.localizable.localAchievementsMemoryUnavailable()
                                                       : R.string.localizable.localAchievementsUnavailable()))
            return
        }
        updates[hash] = nil
        packs[hash] = update.previous
        // Leave the native callback before replacing its runtime.
        DispatchQueue.main.async { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            self.endSession()
            self.start(hash: hash, pack: update.previous, hardcore: session.hardcore, present: session.present)
        }
    }

    func disableHardcore() {
        guard let session else { return }
        session.hardcore = false
        let records = records(for: session.pack)
        session.unlocked = Set(session.pack.catalog.compactMap { records[$0.id]?.softcoreDate == nil ? nil : $0.id })
    }

    func endSession() {
        guard session != nil else { return }
        LibretroCore.sharedInstance().stopLocalRules()
        session = nil
    }
}

extension GameOption {
    func presentation(for game: Game?) -> (icon: ASIcon, title: String) {
        if self == .genHomeMenu, game?.gameType == .dc {
            return (icon, R.string.localizable.vmuCreateShortcut())
        }
        if self == .retroAchievements, let game, LocalAchievements.shared.supports(game) {
            return (.symbolImage(R.image.logo_iconSymbols()), R.string.localizable.localAchievements())
        }
        return (icon, title)
    }
}
