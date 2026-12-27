//
//  TVHostServer.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import CryptoKit
import Network
import GCDWebServer
import KeychainAccess
import RealmSwift
import Device
import Kingfisher
#if canImport(CocoaAsyncSocket)
import CocoaAsyncSocket
#endif

/// Serves this device's library to paired Apple TVs (see `ManicTransferProtocol`).
/// Runs only while `TVHostView` is on screen. One pairing code and token are shared by every TV.
final class TVHostServer {
    static let shared = TVHostServer()
    
    /// The only credential the host keeps. Regenerated together when the user asks for a new code.
    struct HostCredential: Codable, Equatable {
        var code: String
        var token: String
    }
    
    /// Called on main after any state change (start / stop / pairing / traffic).
    var onStateChange: (() -> Void)?
    
    private(set) var pairCode = ""
    private(set) var lastActivity: String?
    private var server: GCDWebServer?
    private var inFlightWrites = 0
    private var realmRevision = 0
    private var realmTokens: [NotificationToken] = []
    private let lock = NSLock()
    #if canImport(CocoaAsyncSocket)
    private let heartbeat = TransferHeartbeatServer()
    #endif
    
    private static let keychain = Keychain(service: R.Config.AppIdentifier + ".tv-host")
    private static let credentialKey = "HostCredential"
    private static let hostIdKey = "HostId"
    /// `UserDefaults` key used before the id moved into the Keychain.
    private static let legacyHostIdKey = "TVHostServerHostId"
    private static let hostIdLock = NSLock()
    private static var cachedHostId: String?
    
    var isRunning: Bool { server?.isRunning ?? false }
    
    var pairedControllerEndpoint: NWEndpoint? {
        #if canImport(CocoaAsyncSocket)
        guard isRunning else { return nil }
        return heartbeat.controllerEndpoint(token: loadCredential().token)
        #else
        return nil
        #endif
    }

    func controllerProof(for message: Data) -> Data? {
        guard isRunning else { return nil }
        let key = SymmetricKey(data: Data(loadCredential().token.utf8))
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
    }

    var tcpPort: Int {
        #if canImport(CocoaAsyncSocket)
        return Int(heartbeat.port)
        #else
        return 0
        #endif
    }
    
    /// True while a PUT / records write is being applied; stopping waits for it.
    var hasInFlightWrites: Bool {
        lock.lock(); defer { lock.unlock() }
        return inFlightWrites > 0
    }
    
    /// Stable host id. Stored in the Keychain with the pairing code, so reinstalling the app keeps it.
    /// The TV keys its mode folder and saved token by this id.
    static var hostId: String {
        hostIdLock.lock()
        defer { hostIdLock.unlock() }
        if let cachedHostId { return cachedHostId }
        if let stored = try? keychain.get(hostIdKey), !stored.isEmpty {
            cachedHostId = stored
            return stored
        }
        // Keep the id already issued to paired TVs.
        if let legacy = UserDefaults.standard.string(forKey: legacyHostIdKey), !legacy.isEmpty {
            try? keychain.set(legacy, key: hostIdKey)
            UserDefaults.standard.removeObject(forKey: legacyHostIdKey)
            cachedHostId = legacy
            return legacy
        }
        let id = UUID().uuidString
        try? keychain.set(id, key: hostIdKey)
        cachedHostId = id
        return id
    }
    
    var hostInfo: ManicTransferProtocol.HostInfo {
        .init(hostId: Self.hostId,
              hostName: UIDevice.current.name,
              appVersion: R.Config.AppVersion,
              protocolVersion: ManicTransferProtocol.version,
              schemaVersion: ManicTransferProtocol.schemaVersion,
              deviceModel: Self.currentDeviceModel,
              tcpPort: tcpPort)
    }
    
    private init() {}
    
    // MARK: Lifecycle
    
    func start() throws {
        guard server == nil else { return }
        let credential = loadCredential()
        pairCode = credential.code
        #if canImport(CocoaAsyncSocket)
        heartbeat.start { [weak self] in
            self?.heartbeatPayload()
        }
        #endif
        try? FileManager.default.createDirectory(atPath: ManicTransferProtocol.directory(for: .inbox), withIntermediateDirectories: true)
        let server = GCDWebServer()
        registerHandlers(on: server)
        let info = hostInfo
        // Captured at start so nearby TVs can show the model and version before pairing.
        // ObjC reads this as NSDictionary<NSString, NSString>; a nested Swift dictionary does not bridge.
        let txt = NSDictionary(dictionary: [
            ManicTransferProtocol.TXTKey.deviceModel: info.deviceModel,
            ManicTransferProtocol.TXTKey.appVersion: info.appVersion,
            ManicTransferProtocol.TXTKey.tcpPort: "\(info.tcpPort)",
            ManicTransferProtocol.TXTKey.hostId: info.hostId
        ])
        do {
            try server.start(options: [
                GCDWebServerOption_Port: 0,
                GCDWebServerOption_BonjourName: info.hostName,
                GCDWebServerOption_BonjourType: ManicTransferProtocol.serviceType,
                GCDWebServerOption_BonjourTXTData: txt,
                GCDWebServerOption_AutomaticallySuspendInBackground: false
            ])
        } catch {
            #if canImport(CocoaAsyncSocket)
            heartbeat.stop()
            #endif
            throw error
        }
        self.server = server
        observeLibrary()
        notify(activity: nil)
    }
    
    func stop() {
        guard let server else { return }
        self.server = nil
        realmTokens.forEach { $0.invalidate() }
        realmTokens.removeAll()
        #if canImport(CocoaAsyncSocket)
        heartbeat.stop()
        #endif
        DispatchQueue.global(qos: .utility).async {
            server.stop()
        }
        try? FileManager.default.removeItem(atPath: ManicTransferProtocol.directory(for: .inbox))
        notify(activity: nil)
    }
    
    /// Replaces both the code and the token. TVs holding the old token must pair again.
    func regeneratePairCode() {
        let credential = HostCredential(code: Self.makePairCode(), token: Self.makeToken())
        saveCredential(credential)
        pairCode = credential.code
        notify(activity: nil)
        #if canImport(CocoaAsyncSocket)
        heartbeat.sendNow()
        #endif
    }
    
    // MARK: Handlers
    
    private func registerHandlers(on server: GCDWebServer) {
        typealias Endpoint = ManicTransferProtocol.Endpoint
        
        server.addHandler(forMethod: "GET", path: Endpoint.info, request: GCDWebServerRequest.self) { [weak self] _ in
            guard let self else { return nil }
            return Self.json(self.hostInfo)
        }
        
        server.addHandler(forMethod: "POST", path: Endpoint.pair, request: GCDWebServerDataRequest.self) { [weak self] request in
            guard let self, let request = request as? GCDWebServerDataRequest,
                  let body = try? JSONDecoder().decode(ManicTransferProtocol.PairRequest.self, from: request.data) else {
                return Self.error(.badRequest)
            }
            return self.pair(body)
        }
        
        server.addHandler(forMethod: "POST", path: Endpoint.unpair, request: GCDWebServerRequest.self) { [weak self] request in
            guard let self, self.authorize(request) else { return Self.error(.pairingExpired) }
            // The token is shared by every TV, so forgetting one device is a client-side action.
            return GCDWebServerResponse(statusCode: 200)
        }
        
        server.addHandler(forMethod: "GET", path: Endpoint.snapshot, request: GCDWebServerRequest.self) { [weak self] request, completion in
            guard let self, self.authorize(request) else { return completion(Self.error(.pairingExpired)) }
            DispatchQueue.main.async {
                completion(self.makeSnapshotResponse())
            }
        }
        
        server.addHandler(forMethod: "GET", path: Endpoint.file, request: GCDWebServerRequest.self) { [weak self] request in
            guard let self, self.authorize(request) else { return Self.error(.pairingExpired) }
            return self.fileResponse(for: request)
        }
        
        server.addHandler(forMethod: "GET", path: Endpoint.cover, request: GCDWebServerRequest.self) { [weak self] request, completion in
            guard let self, self.authorize(request) else { return completion(Self.error(.pairingExpired)) }
            self.deliverCover(gameId: request.query?[ManicTransferProtocol.coverGameIdQueryKey], completion: completion)
        }
        
        server.addHandler(forMethod: "PUT", path: Endpoint.file, request: GCDWebServerFileRequest.self) { [weak self] request, completion in
            guard let self, self.authorize(request) else { return completion(Self.error(.pairingExpired)) }
            guard let request = request as? GCDWebServerFileRequest else { return completion(Self.error(.badRequest)) }
            self.beginWrite()
            DispatchQueue.main.async {
                completion(self.storeUpload(request))
                self.endWrite()
            }
        }
        
        server.addHandler(forMethod: "POST", path: Endpoint.records, request: GCDWebServerDataRequest.self) { [weak self] request, completion in
            guard let self, self.authorize(request) else { return completion(Self.error(.pairingExpired)) }
            guard let request = request as? GCDWebServerDataRequest else { return completion(Self.error(.badRequest)) }
            self.beginWrite()
            DispatchQueue.main.async {
                completion(self.applyRecords(request.data))
                self.endWrite()
            }
        }
        
        server.addHandler(forMethod: "POST", path: Endpoint.diff, request: GCDWebServerDataRequest.self) { [weak self] request, completion in
            guard let self, self.authorize(request) else { return completion(Self.error(.pairingExpired)) }
            guard let request = request as? GCDWebServerDataRequest,
                  let body = try? JSONDecoder().decode(ManicTransferProtocol.DiffRequest.self, from: request.data) else {
                return completion(Self.error(.badRequest))
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let response = self.makeDiff(body)
                DispatchQueue.main.async {
                    completion(response)
                }
            }
        }
        
        server.addHandler(forMethod: "POST", path: Endpoint.stat, request: GCDWebServerDataRequest.self) { [weak self] request, completion in
            guard let self, self.authorize(request) else { return completion(Self.error(.pairingExpired)) }
            guard let request = request as? GCDWebServerDataRequest,
                  let body = try? JSONDecoder().decode(ManicTransferProtocol.StatRequest.self, from: request.data) else {
                return completion(Self.error(.badRequest))
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let response = self.makeStat(body)
                DispatchQueue.main.async {
                    completion(response)
                }
            }
        }
    }
    
    private func pair(_ body: ManicTransferProtocol.PairRequest) -> GCDWebServerResponse? {
        let credential = loadCredential()
        guard body.code.count == ManicTransferProtocol.pairCodeLength,
              Self.constantTimeEquals(body.code, credential.code) else {
            return Self.error(.forbidden)
        }
        // The code stays until the user regenerates it. Every TV that knows it receives the same token.
        return Self.json(ManicTransferProtocol.PairResponse(token: credential.token, host: hostInfo))
    }
    
    private func makeSnapshotResponse() -> GCDWebServerResponse? {
        let url = URL(fileURLWithPath: R.Path.Temp.appendingPathComponent("TVHostSnapshot.realm"))
        try? FileManager.default.removeItem(at: url)
        do {
            try Database.realm.writeCopy(toFile: url)
        } catch {
            Log.error("TVHost snapshot failed: \(error)")
            return Self.error(.server)
        }
        notify(activity: R.string.localizable.appleTVHostActivitySnapshot())
        return GCDWebServerFileResponse(file: url.path)
    }
    
    private func fileResponse(for request: GCDWebServerRequest) -> GCDWebServerResponse? {
        guard let wirePath = request.query?[ManicTransferProtocol.pathQueryKey],
              let parsed = ManicTransferProtocol.parse(path: wirePath),
              parsed.root != .inbox,
              let localPath = ManicTransferProtocol.localPath(for: wirePath) else {
            return Self.error(.badRequest)
        }
        guard FileManager.default.fileExists(atPath: localPath),
              let etag = ManicTransferProtocol.etag(forFileAt: localPath) else {
            return Self.error(.notFound)
        }
        if request.headers["If-None-Match"] == etag {
            let response = GCDWebServerResponse(statusCode: 304)
            response.setValue(etag, forAdditionalHeader: "ETag")
            return response
        }
        let response = request.hasByteRange()
            ? GCDWebServerFileResponse(file: localPath, byteRange: request.byteRange)
            : GCDWebServerFileResponse(file: localPath)
        response?.setValue(etag, forAdditionalHeader: "ETag")
        notify(activity: R.string.localizable.appleTVHostActivityFile(wirePath.lastPathComponent))
        return response
    }
    
    /// The picture the host library shows: a local CreamAsset when it decodes, otherwise the online URL.
    /// Read-only. Nothing is written into the iPhone library.
    private func deliverCover(gameId: String?, completion: @escaping (GCDWebServerResponse?) -> Void) {
        final class Gate {
            var done = false
            func finish(_ response: GCDWebServerResponse?, _ completion: @escaping (GCDWebServerResponse?) -> Void) {
                DispatchQueue.main.async {
                    guard !self.done else { return }
                    self.done = true
                    completion(response)
                }
            }
        }
        let gate = Gate()
        let finish: (GCDWebServerResponse?) -> Void = { gate.finish($0, completion) }
        DispatchQueue.main.async {
            guard let gameId, !gameId.isEmpty,
                  let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameId),
                  !game.isDeleted else {
                finish(Self.error(.notFound))
                return
            }
            if let data = game.gameCover?.storedData(), UIImage(data: data) != nil {
                finish(Self.imageResponse(data))
                return
            }
            guard let urlString = game.onlineCoverUrl, let url = URL(string: urlString) else {
                finish(Self.error(.notFound))
                return
            }
            KingfisherManager.shared.retrieveImage(with: url) { result in
                switch result {
                case .success(let value):
                    let data = value.image.jpegData(compressionQuality: 0.85) ?? value.image.pngData()
                    finish(data.map(Self.imageResponse) ?? Self.error(.notFound))
                case .failure:
                    finish(Self.error(.notFound))
                }
            }
        }
    }
    
    private static func imageResponse(_ data: Data) -> GCDWebServerResponse {
        GCDWebServerDataResponse(data: data, contentType: "application/octet-stream")
    }
    
    /// Write to a temp file first (done by GCDWebServer), then rename over the target.
    /// A file that occupies a directory name is removed so the files inside a save folder can be stored.
    private func storeUpload(_ request: GCDWebServerFileRequest) -> GCDWebServerResponse? {
        guard let wirePath = request.query?[ManicTransferProtocol.pathQueryKey],
              let parsed = ManicTransferProtocol.parse(path: wirePath),
              parsed.root.isWritable,
              parsed.root != .documents || FolderROM.rootPath(containing: parsed.relativePath) == nil,
              let localPath = ManicTransferProtocol.localPath(for: wirePath) else {
            return Self.error(.forbidden)
        }
        if parsed.root == .documents, parsed.relativePath.lowercased().hasPrefix(PSVTitle.core.lowercased() + "/") {
            // A disconnected or older TV must never push a stale installation back to the phone.
            guard parsed.relativePath.hasPrefix(PSVTitle.saves + "/"),
                  FolderROM.safePath(parsed.relativePath),
                  (try? FolderROM.checkPath(URL(fileURLWithPath: localPath), under: URL(fileURLWithPath: R.Path.Document))) != nil else {
                return Self.error(.forbidden)
            }
            let titles = PSVTitle.live(in: Database.realm)
            guard titles.contains(where: { parsed.relativePath.hasPrefix($0.save + "/") }) else {
                // Acknowledge a stale queued save without resurrecting a deleted title.
                return GCDWebServerResponse(statusCode: 200)
            }
        }
        let fileManager = FileManager.default
        var destinationIsDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: localPath, isDirectory: &destinationIsDirectory), destinationIsDirectory.boolValue {
            // A save folder must stay a folder. Replacing it with this upload would turn it into a file.
            return Self.error(.forbidden)
        }
        let directory = localPath.deletingLastPathComponent
        guard Self.ensureDirectory(directory, under: ManicTransferProtocol.directory(for: parsed.root), syncRemoval: parsed.root == .documents) else {
            return Self.error(.server)
        }
        let stagingPath = directory.appendingPathComponent(".\(UUID().uuidString).upload")
        do {
            try fileManager.moveItem(atPath: request.temporaryPath, toPath: stagingPath)
            if rename(stagingPath, localPath) != 0 {
                try? fileManager.removeItem(atPath: stagingPath)
                return Self.error(.server)
            }
        } catch {
            Log.error("TVHost upload failed: \(error)")
            return Self.error(.server)
        }
        if parsed.root != .inbox {
            SyncManager.upload(localFilePath: localPath)
        }
        notify(activity: R.string.localizable.appleTVHostActivityFile(wirePath.lastPathComponent))
        let response = GCDWebServerResponse(statusCode: 200)
        if let etag = ManicTransferProtocol.etag(forFileAt: localPath) {
            response.setValue(etag, forAdditionalHeader: "ETag")
        }
        return response
    }
    
    /// Create `path` under `root`. If a file already uses a name that must be a directory, remove that file first.
    private static func ensureDirectory(_ path: String, under root: String, syncRemoval: Bool) -> Bool {
        let fileManager = FileManager.default
        let rootStandard = (root as NSString).standardizingPath
        let target = (path as NSString).standardizingPath
        guard target == rootStandard || target.hasPrefix(rootStandard + "/") else { return false }
        if target == rootStandard { return fileManager.fileExists(atPath: rootStandard) }
        let relative = String(target.dropFirst(rootStandard.count + 1))
        var current = rootStandard
        for part in relative.split(separator: "/") {
            current = (current as NSString).appendingPathComponent(String(part))
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: current, isDirectory: &isDirectory) {
                if isDirectory.boolValue { continue }
                do {
                    try fileManager.removeItem(atPath: current)
                } catch {
                    Log.error("TVHost could not replace file with directory \(current): \(error)")
                    return false
                }
                if syncRemoval {
                    SyncManager.delete(localFilePath: current)
                }
            }
            do {
                try fileManager.createDirectory(atPath: current, withIntermediateDirectories: false)
            } catch {
                Log.error("TVHost could not create directory \(current): \(error)")
                return false
            }
        }
        return true
    }
    
    /// Records are applied on main; with iCloud on, IceCream pushes them to CloudKit as usual.
    private func applyRecords(_ data: Data) -> GCDWebServerResponse? {
        let inbox = URL(fileURLWithPath: ManicTransferProtocol.directory(for: .inbox))
        do {
            let count = try TransferRecordCodec.apply(data, assetDirectory: inbox, realm: Database.realm)
            notify(activity: R.string.localizable.appleTVHostActivityRecords(count))
            return Self.json(["applied": count])
        } catch {
            Log.error("TVHost records failed: \(error)")
            return Self.error(.badRequest)
        }
    }
    
    private func makeDiff(_ body: ManicTransferProtocol.DiffRequest) -> GCDWebServerResponse? {
        guard let directory = ManicTransferProtocol.documentsDirectory(relativeRoot: body.root) else {
            return Self.error(.badRequest)
        }
        let serverEntries = TransferHashCache.shared.entries(inDirectory: directory)
        let serverMap = Dictionary(serverEntries.map { ($0.path, $0.sha256) }, uniquingKeysWith: { _, latest in latest })
        let clientMap = Dictionary(body.entries.map { ($0.path, $0.sha256) }, uniquingKeysWith: { _, latest in latest })
        let paths: [String]
        switch body.intent {
        case .pull:
            // iPhone wins. The TV downloads missing and different files and keeps its own extras.
            paths = serverEntries.compactMap { clientMap[$0.path] == $0.sha256 ? nil : $0.path }
        case .push:
            // The TV uploads new files and files whose contents differ. Host-only files stay.
            paths = body.entries.compactMap { serverMap[$0.path] == $0.sha256 ? nil : $0.path }
        }
        var response = ManicTransferProtocol.DiffResponse(paths: paths)
        if body.intent == .pull && body.root.hasPrefix(PSVTitle.core + "/") {
            response.inventory = serverEntries
        }
        return Self.json(response)
    }
    
    private func makeStat(_ body: ManicTransferProtocol.StatRequest) -> GCDWebServerResponse? {
        guard let localPath = ManicTransferProtocol.documentsDirectory(relativeRoot: body.path) else {
            return Self.error(.badRequest)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localPath, isDirectory: &isDirectory) else {
            return Self.json(ManicTransferProtocol.StatResponse(exists: false, isDirectory: false, size: 0, sha256: ""))
        }
        if isDirectory.boolValue {
            return Self.json(ManicTransferProtocol.StatResponse(exists: true, isDirectory: true, size: 0, sha256: ""))
        }
        guard let hashed = TransferHashCache.shared.hash(ofFile: localPath) else {
            return Self.error(.server)
        }
        TransferHashCache.shared.save()
        return Self.json(ManicTransferProtocol.StatResponse(exists: true, isDirectory: false, size: hashed.size, sha256: hashed.sha256))
    }
    
    // MARK: Library revision
    
    /// Heartbeats carry this so a TV can pull the library only after the host actually changes it.
    private func observeLibrary() {
        realmTokens.forEach { $0.invalidate() }
        let realm = Database.realm
        realmTokens = [
            watch(realm.objects(Game.self)),
            watch(realm.objects(GameSaveState.self)),
            watch(realm.objects(GameCheat.self)),
            watch(realm.objects(Settings.self)),
            watch(realm.objects(ControllerMapping.self)),
            watch(realm.objects(Theme.self)),
            watch(realm.objects(Prefference.self))
        ]
    }
    
    private func watch<T: Object>(_ results: Results<T>) -> NotificationToken {
        results.observe { [weak self] change in
            guard case .update = change else { return }
            self?.bumpRevision()
        }
    }
    
    private func bumpRevision() {
        lock.lock()
        realmRevision += 1
        lock.unlock()
    }
    
    private func heartbeatPayload() -> TransferHeartbeat.Payload? {
        lock.lock()
        let revision = realmRevision
        lock.unlock()
        let credential = loadCredential()
        let cache = TransferHashCache.shared
        return TransferHeartbeat.Payload(hostId: Self.hostId,
                                         deviceModel: Self.currentDeviceModel,
                                         realmRevision: revision,
                                         biosStamp: cache.stamp(relativeRoot: "BIOS"),
                                         shadersStamp: cache.stamp(relativeRoot: "Shaders"),
                                         tokenStamp: ManicTransferProtocol.tokenStamp(credential.token))
    }
    
    // MARK: Helpers
    
    private func authorize(_ request: GCDWebServerRequest) -> Bool {
        guard let token = request.headers[ManicTransferProtocol.tokenHeader], !token.isEmpty else { return false }
        return Self.constantTimeEquals(token, loadCredential().token)
    }
    
    private func loadCredential() -> HostCredential {
        if let data = try? Self.keychain.getData(Self.credentialKey),
           let credential = try? JSONDecoder().decode(HostCredential.self, from: data),
           credential.code.count == ManicTransferProtocol.pairCodeLength,
           !credential.token.isEmpty {
            return credential
        }
        let credential = HostCredential(code: Self.makePairCode(), token: Self.makeToken())
        saveCredential(credential)
        return credential
    }
    
    private func saveCredential(_ credential: HostCredential) {
        if let data = try? JSONEncoder().encode(credential) {
            try? Self.keychain.set(data, key: Self.credentialKey)
        }
    }
    
    private func beginWrite() {
        lock.lock(); inFlightWrites += 1; lock.unlock()
    }
    
    private func endWrite() {
        lock.lock(); inFlightWrites -= 1; lock.unlock()
        notify(activity: nil)
    }
    
    private func notify(activity: String?) {
        let update = {
            if let activity { self.lastActivity = activity }
            self.onStateChange?()
        }
        Thread.isMainThread ? update() : DispatchQueue.main.async(execute: update)
    }
    
    private static func json<T: Encodable>(_ value: T) -> GCDWebServerResponse? {
        guard let data = try? JSONEncoder().encode(value) else { return error(.server) }
        return GCDWebServerDataResponse(data: data, contentType: "application/json")
    }
    
    private static func error(_ code: ManicTransferProtocol.ErrorCode) -> GCDWebServerResponse {
        let body = ManicTransferProtocol.ErrorBody(code: code, message: "\(code)")
        let data = (try? JSONEncoder().encode(body)) ?? Data()
        let response = GCDWebServerDataResponse(data: data, contentType: "application/json")
        response.statusCode = code.rawValue
        return response
    }
    
    private static func makePairCode() -> String {
        String(format: "%06d", Int.random(in: 0..<1_000_000))
    }
    
    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
    }
    
    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<a.count { diff |= a[index] ^ b[index] }
        return diff == 0
    }
    
    /// Same source as `UIDevice.deviceInfo`: `iPhone18Pro_Max` becomes `iPhone 18 Pro Max`.
    static var currentDeviceModel: String {
        let raw = Device.version(detectSimulator: true).rawValue
        guard raw != "unknown", raw != "simulator" else { return UIDevice.current.model }
        var rest = raw
        var prefix = ""
        for candidate in ["iPhone", "iPad", "iPod"] where rest.hasPrefix(candidate) {
            prefix = candidate
            rest.removeFirst(candidate.count)
            break
        }
        if prefix.isEmpty, rest.hasPrefix("apple") {
            prefix = "Apple"
            rest.removeFirst("apple".count)
        }
        rest = rest.replacingOccurrences(of: "_", with: " ")
        rest = rest.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        rest = rest.replacingOccurrences(of: "([A-Za-z])(\\d)", with: "$1 $2", options: .regularExpression)
        rest = rest.replacingOccurrences(of: "(\\d)([A-Za-z])", with: "$1 $2", options: .regularExpression)
        rest = rest.replacingOccurrences(of: "\\b([MA]) (\\d+)", with: "$1$2", options: .regularExpression)
        rest = rest.replacingOccurrences(of: "(\\d+) e\\b", with: "$1e", options: .regularExpression)
        rest = rest.replacingOccurrences(of: "4 K", with: "4K")
        rest = rest.replacingOccurrences(of: " Inch", with: "-inch")
        rest = rest.replacingOccurrences(of: "(\\d+) 0-inch", with: "$1-inch", options: .regularExpression)
        rest = rest.replacingOccurrences(of: "(\\d+) (\\d)-inch", with: "$1.$2-inch", options: .regularExpression)
        rest = rest.replacingOccurrences(of: " Mini", with: " mini")
        let suffix = rest.trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty else { return suffix.isEmpty ? UIDevice.current.model : suffix }
        return suffix.isEmpty ? prefix : "\(prefix) \(suffix)"
    }
}

#if canImport(CocoaAsyncSocket)
/// Accepts one TCP connection per Apple TV and writes a heartbeat every 10 seconds.
private final class TransferHeartbeatServer: NSObject, GCDAsyncSocketDelegate {
    private let queue = DispatchQueue(label: "com.aoshuang.manicemu.transfer-heartbeat")
    private var listener: GCDAsyncSocket?
    private var clients: [GCDAsyncSocket] = []
    private struct ControllerPeer {
        let challenge = UUID()
        var reply: Data?
    }
    private var peers = [ObjectIdentifier: ControllerPeer]()

    func controllerEndpoint(token: String) -> NWEndpoint? {
        queue.sync {
            for socket in clients.reversed() {
                guard let peer = peers[ObjectIdentifier(socket)], let reply = peer.reply,
                      socket.isConnected, let host = socket.connectedHost else { continue }
                let port = UInt16(reply[0]) << 8 | UInt16(reply[1])
                guard port > 0, let endpointPort = NWEndpoint.Port(rawValue: port),
                      reply == TransferHeartbeat.controllerReply(port: port, challenge: peer.challenge, token: token) else { continue }
                return .hostPort(host: NWEndpoint.Host(host), port: endpointPort)
            }
            return nil
        }
    }

    private var timer: DispatchSourceTimer?
    private var payloadBuilder: (() -> TransferHeartbeat.Payload?)?
    private(set) var port: UInt16 = 0
    
    func start(payload: @escaping () -> TransferHeartbeat.Payload?) {
        queue.sync {
            self.stopLocked()
            self.payloadBuilder = payload
            let listener = GCDAsyncSocket(delegate: self, delegateQueue: self.queue)
            do {
                try listener.accept(onPort: 0)
            } catch {
                Log.error("TVHost heartbeat listen failed: \(error)")
                return
            }
            self.listener = listener
            self.port = listener.localPort
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + ManicTransferProtocol.heartbeatInterval,
                           repeating: ManicTransferProtocol.heartbeatInterval)
            timer.setEventHandler { [weak self] in
                self?.broadcast()
            }
            timer.resume()
            self.timer = timer
        }
    }
    
    func stop() {
        queue.sync {
            self.stopLocked()
        }
    }
    
    private func stopLocked() {
        timer?.cancel()
        timer = nil
        clients.forEach { $0.disconnect() }
        clients.removeAll()
        peers.removeAll()
        listener?.disconnect()
        listener = nil
        port = 0
        payloadBuilder = nil
    }
    
    func sendNow() {
        queue.async { self.broadcast() }
    }
    
    func socket(_ sock: GCDAsyncSocket, didAcceptNewSocket newSocket: GCDAsyncSocket) {
        clients.append(newSocket)
        peers[ObjectIdentifier(newSocket)] = ControllerPeer()
        newSocket.readData(toLength: TransferHeartbeat.controllerReplyLength, withTimeout: -1, tag: 0)
        broadcast()
    }
    
    func socket(_ sock: GCDAsyncSocket, didRead data: Data, withTag tag: Int) {
        guard data.count == TransferHeartbeat.controllerReplyLength, peers[ObjectIdentifier(sock)] != nil else { return }
        peers[ObjectIdentifier(sock)]?.reply = data
        sock.readData(toLength: TransferHeartbeat.controllerReplyLength, withTimeout: -1, tag: 0)
    }

    func socketDidDisconnect(_ sock: GCDAsyncSocket, withError err: Error?) {
        peers.removeValue(forKey: ObjectIdentifier(sock))
        clients.removeAll { $0 === sock }
    }
    
    private func broadcast() {
        guard !clients.isEmpty, var payload = payloadBuilder?() else { return }
        for client in clients {
            payload.controllerChallenge = peers[ObjectIdentifier(client)]?.challenge
            guard let frame = TransferHeartbeat.frame(for: payload) else { continue }
            client.write(frame, withTimeout: 5, tag: 1)
        }
    }
}
#endif
