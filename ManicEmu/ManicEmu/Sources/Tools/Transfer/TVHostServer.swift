//
//  TVHostServer.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import GCDWebServer
import KeychainAccess
import RealmSwift

/// Serves this device's library to a paired Apple TV in Transfer mode (see `ManicTransferProtocol`).
/// Runs only while `TVHostView` is on screen, so the two ends never write at the same time.
final class TVHostServer {
    static let shared = TVHostServer()
    
    struct PairedDevice: Codable, Equatable {
        let deviceId: String
        let deviceName: String
        let token: String
        let pairedAt: Date
    }
    
    /// Called on main after any state change (start / stop / pairing / traffic).
    var onStateChange: (() -> Void)?
    
    private(set) var pairCode = TVHostServer.makePairCode()
    private(set) var lastActivity: String?
    private var server: GCDWebServer?
    private var failedPairAttempts = 0
    private var inFlightWrites = 0
    private let lock = NSLock()
    
    private static let keychain = Keychain(service: R.Config.AppIdentifier + ".tv-host")
    private static let devicesKey = "PairedDevices"
    private static let hostIdKey = "TVHostServerHostId"
    private static let maxFailedPairAttempts = 5
    
    var isRunning: Bool { server?.isRunning ?? false }
    
    /// True while a PUT / records write is being applied; stopping waits for it.
    var hasInFlightWrites: Bool {
        lock.lock(); defer { lock.unlock() }
        return inFlightWrites > 0
    }
    
    /// Stable per-install id; the TV keys its mode folder and token by it.
    static var hostId: String {
        if let id = UserDefaults.standard.string(forKey: hostIdKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: hostIdKey)
        return id
    }
    
    var hostInfo: ManicTransferProtocol.HostInfo {
        .init(hostId: Self.hostId,
              hostName: UIDevice.current.name,
              appVersion: R.Config.AppVersion,
              protocolVersion: ManicTransferProtocol.version,
              schemaVersion: ManicTransferProtocol.schemaVersion)
    }
    
    var pairedDevices: [PairedDevice] {
        guard let data = try? Self.keychain.getData(Self.devicesKey),
              let devices = try? JSONDecoder().decode([PairedDevice].self, from: data) else { return [] }
        return devices
    }
    
    private init() {}
    
    // MARK: Lifecycle
    
    func start() throws {
        guard server == nil else { return }
        pairCode = Self.makePairCode()
        failedPairAttempts = 0
        try? FileManager.default.createDirectory(atPath: ManicTransferProtocol.directory(for: .inbox), withIntermediateDirectories: true)
        let server = GCDWebServer()
        registerHandlers(on: server)
        try server.start(options: [
            GCDWebServerOption_Port: 0,
            GCDWebServerOption_BonjourName: UIDevice.current.name,
            GCDWebServerOption_BonjourType: ManicTransferProtocol.serviceType,
            GCDWebServerOption_AutomaticallySuspendInBackground: false
        ])
        self.server = server
        notify(activity: nil)
    }
    
    func stop() {
        guard let server else { return }
        self.server = nil
        DispatchQueue.global(qos: .utility).async {
            server.stop()
        }
        try? FileManager.default.removeItem(atPath: ManicTransferProtocol.directory(for: .inbox))
        notify(activity: nil)
    }
    
    func regeneratePairCode() {
        pairCode = Self.makePairCode()
        failedPairAttempts = 0
        notify(activity: nil)
    }
    
    func revoke(deviceId: String) {
        savePairedDevices(pairedDevices.filter { $0.deviceId != deviceId })
        notify(activity: nil)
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
            guard let self, let device = self.authorizedDevice(request) else { return Self.error(.unauthorized) }
            self.revoke(deviceId: device.deviceId)
            return GCDWebServerResponse(statusCode: 200)
        }
        
        server.addHandler(forMethod: "GET", path: Endpoint.snapshot, request: GCDWebServerRequest.self) { [weak self] request, completion in
            guard let self, self.authorizedDevice(request) != nil else { return completion(Self.error(.unauthorized)) }
            DispatchQueue.main.async {
                completion(self.makeSnapshotResponse())
            }
        }
        
        server.addHandler(forMethod: "GET", path: Endpoint.file, request: GCDWebServerRequest.self) { [weak self] request in
            guard let self, self.authorizedDevice(request) != nil else { return Self.error(.unauthorized) }
            return self.fileResponse(for: request)
        }
        
        server.addHandler(forMethod: "PUT", path: Endpoint.file, request: GCDWebServerFileRequest.self) { [weak self] request, completion in
            guard let self, self.authorizedDevice(request) != nil else { return completion(Self.error(.unauthorized)) }
            guard let request = request as? GCDWebServerFileRequest else { return completion(Self.error(.badRequest)) }
            self.beginWrite()
            DispatchQueue.main.async {
                completion(self.storeUpload(request))
                self.endWrite()
            }
        }
        
        server.addHandler(forMethod: "POST", path: Endpoint.records, request: GCDWebServerDataRequest.self) { [weak self] request, completion in
            guard let self, self.authorizedDevice(request) != nil else { return completion(Self.error(.unauthorized)) }
            guard let request = request as? GCDWebServerDataRequest else { return completion(Self.error(.badRequest)) }
            self.beginWrite()
            DispatchQueue.main.async {
                completion(self.applyRecords(request.data))
                self.endWrite()
            }
        }
    }
    
    private func pair(_ body: ManicTransferProtocol.PairRequest) -> GCDWebServerResponse? {
        lock.lock()
        let expected = pairCode
        lock.unlock()
        guard body.code.count == ManicTransferProtocol.pairCodeLength, Self.constantTimeEquals(body.code, expected) else {
            lock.lock()
            failedPairAttempts += 1
            let exhausted = failedPairAttempts >= Self.maxFailedPairAttempts
            lock.unlock()
            if exhausted {
                // Too many guesses: rotate the code so brute force cannot continue.
                DispatchQueue.main.async { self.regeneratePairCode() }
            }
            return Self.error(.forbidden)
        }
        let device = PairedDevice(deviceId: body.deviceId,
                                  deviceName: body.deviceName,
                                  token: Self.makeToken(),
                                  pairedAt: Date())
        var devices = pairedDevices.filter { $0.deviceId != body.deviceId }
        devices.append(device)
        savePairedDevices(devices)
        DispatchQueue.main.async {
            self.regeneratePairCode()
        }
        return Self.json(ManicTransferProtocol.PairResponse(token: device.token, host: hostInfo))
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
              let localPath = ManicTransferProtocol.localPath(for: wirePath),
              ManicTransferProtocol.parse(path: wirePath)?.root != .inbox else {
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
    
    /// Write to a temp file first (done by GCDWebServer), then rename over the target.
    private func storeUpload(_ request: GCDWebServerFileRequest) -> GCDWebServerResponse? {
        guard let wirePath = request.query?[ManicTransferProtocol.pathQueryKey],
              let parsed = ManicTransferProtocol.parse(path: wirePath),
              parsed.root.isWritable,
              let localPath = ManicTransferProtocol.localPath(for: wirePath) else {
            return Self.error(.forbidden)
        }
        let fileManager = FileManager.default
        let directory = localPath.deletingLastPathComponent
        try? fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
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
    
    // MARK: Helpers
    
    private func authorizedDevice(_ request: GCDWebServerRequest) -> PairedDevice? {
        guard let token = request.headers[ManicTransferProtocol.tokenHeader], !token.isEmpty else { return nil }
        return pairedDevices.first { Self.constantTimeEquals($0.token, token) }
    }
    
    private func savePairedDevices(_ devices: [PairedDevice]) {
        if let data = try? JSONEncoder().encode(devices) {
            try? Self.keychain.set(data, key: Self.devicesKey)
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
}
