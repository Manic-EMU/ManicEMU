//
//  FilesSyncIO.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/9/10.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
import SwiftCloudDrive

/// Opens the shared iCloud Drive container off the main thread.
/// A nil identity token is not treated as signed-out until the container URL has been requested once.
enum FilesSyncUbiquity {
    /// Same container both apps entitle, and the same document scope iOS declares.
    static let containerIdentifier = "iCloud.com.aoshuang.manicemu"

    private static let lock = NSLock()
    private static var waiters: [CheckedContinuation<Bool, Never>] = []
    private static var probing = false
    /// One daemon call serves a burst of transfers. Failures are cached too, so a signed-out
    /// account does not repeat the lookup for every file.
    private static var cached: (ready: Bool, until: TimeInterval)?

    /// Safe to call from the main thread. The daemon request always runs in the background.
    static func prepareContainer() async -> Bool {
        await withCheckedContinuation { continuation in
            lock.lock()
            let now = Date().timeIntervalSince1970
            if let cached, now < cached.until {
                let ready = cached.ready
                lock.unlock()
                continuation.resume(returning: ready)
                return
            }
            waiters.append(continuation)
            let startProbe = !probing
            probing = true
            lock.unlock()
            guard startProbe else { return }
            DispatchQueue.global(qos: .utility).async {
                let ready = probeContainer()
                lock.lock()
                cached = (ready, Date().timeIntervalSince1970 + 2)
                probing = false
                let pending = waiters
                waiters.removeAll()
                lock.unlock()
                pending.forEach { $0.resume(returning: ready) }
            }
        }
    }

    /// One request. Repeating it does not make a missing container appear, and sleeping here
    /// stalls every transfer that is waiting on the result.
    private static func probeContainer() -> Bool {
#if !SIDE_LOAD
        let url = FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier)
        let token = FileManager.default.ubiquityIdentityToken != nil
        Log.debug("[iCloud Sync] ubiquity container url=\(url?.path ?? "nil") token=\(token)")
        return url != nil
#else
        return false
#endif
    }
}

/// Legacy iCloud Drive `Documents` data written before 2.1.0. Read-only on iOS until the
/// user deletes it from settings; tvOS never had it.
enum FilesSyncLegacyDrive {
    private static let retiredKey = "FilesSyncLegacyDriveRetired"
    
    /// The user deleted the Drive copy on this device, so the bridge stays off.
    static var isRetired: Bool {
        UserDefaults.standard.bool(forKey: retiredKey)
    }
    
    /// Whether the read-only bridge may run. The Drive inventory decides whether there is
    /// anything to import.
    static var isActive: Bool {
#if !SIDE_LOAD && !os(tvOS)
        return !isRetired
#else
        return false
#endif
    }
    
    static func markRetired() {
        UserDefaults.standard.set(true, forKey: retiredKey)
    }
    
    /// Called when Drive shows legacy data again, e.g. an old device refilled it after a delete.
    static func clearRetired() {
        UserDefaults.standard.removeObject(forKey: retiredKey)
    }
    
    /// Blocks on the iCloud daemon; call off the main thread.
    static func documentsURL() -> URL? {
#if !SIDE_LOAD
        FileManager.default.url(forUbiquityContainerIdentifier: FilesSyncUbiquity.containerIdentifier)?
            .appendingPathComponent("Documents", isDirectory: true)
#else
        nil
#endif
    }
    
    /// Logical bytes under Drive `Documents`, including files not downloaded to this device.
    /// Blocks; call off the main thread.
    static func documentsSize() -> Int64 {
        guard let root = documentsURL(), FileManager.default.fileExists(atPath: root.path) else { return 0 }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .totalFileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isRegularFile == true {
                total += Int64(values.totalFileSize ?? values.fileSize ?? 0)
            } else if item.pathExtension == "icloud", let size = placeholderSize(item) {
                // Evicted items show up as `.name.icloud` stubs that carry the real size.
                total += size
            }
        }
        return total
    }
    
    /// Removes Drive `Documents` with a coordinated delete so iCloud propagates it.
    /// Blocks; call off the main thread.
    static func deleteDocuments() throws {
        guard let root = documentsURL(), FileManager.default.fileExists(atPath: root.path) else {
            markRetired()
            return
        }
        var coordinatorError: NSError?
        var deleteError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: root, options: .forDeleting, error: &coordinatorError) { url in
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                // The accessor closure types the caught error as `any Error`, which cannot be
                // assigned straight to an `Error` stored outside it.
                deleteError = error as NSError
            }
        }
        if let coordinatorError { throw coordinatorError }
        if let deleteError { throw deleteError }
        markRetired()
        Log.debug("[iCloud Sync] legacy Drive Documents deleted")
    }
    
    private static func placeholderSize(_ url: URL) -> Int64? {
        guard let dict = NSDictionary(contentsOf: url),
              let size = dict["NSURLFileSizeKey"] as? NSNumber else { return nil }
        return size.int64Value
    }
}

/// Read-only access to legacy iCloud Drive files, plus local file helpers shared by the engine.
final class FilesSyncIO {
    /// A drain transfers a batch concurrently, so every access goes through `stateLock`.
    private let stateLock = NSLock()
    private var cloudDrive: CloudDrive?
    private var lastAccountCheckAt: TimeInterval = 0
    
    /// The drive must never pull files on its own: the engine decides what to fetch, and a
    /// ROM library would otherwise be materialized in full regardless of the user's settings.
    private static let driveOptions = CloudDrive.Options(downloadsAllFilesAutomatically: false)
    /// The token lookup reaches the iCloud daemon, so it is not worth doing per transfer.
    private static let accountCheckInterval: TimeInterval = 5
    
    func prepare() async throws {
        _ = try await resolvedDrive()
    }
    
    func fileExists(relativePath: String) async -> Bool {
        guard let cloudDrive = try? await resolvedDrive() else { return false }
        return (try? await cloudDrive.fileExists(at: RootRelativePath(path: FilesSyncPolicy.cloudRootPath(relativePath: relativePath)))) ?? false
    }
    
    enum FilesSyncIOError: Swift.Error {
        case missingLocal
        case notSignedIn
    }
    
    func resetSession() {
        withStateLock {
            cloudDrive = nil
            lastAccountCheckAt = 0
        }
    }
    
    /// Copies one legacy Drive file over the local one.
    func download(relativePath: String, localURL: URL) async throws {
        let startedAt = Date()
        Log.debug("[iCloud Sync] Drive download begin \(relativePath) main=\(Thread.isMainThread)")
        let drive = try await resolvedDrive()
        let cloudPath = RootRelativePath(path: FilesSyncPolicy.cloudRootPath(relativePath: relativePath))
        // Nothing materializes files for us, so pull this one before copying it out.
        try await drive.ensureDownloaded(at: cloudPath)
        let tempURL = FilesSyncStaging.makeURL(suffix: localURL.lastPathComponent)
        try await drive.download(from: cloudPath, toURL: tempURL)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.coordinateLocalReplace(from: tempURL, to: localURL)
        Log.debug("[iCloud Sync] Drive download end \(relativePath) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
    }
    
    private func resolvedDrive() async throws -> CloudDrive {
        // A sign-out leaves the cached drive pointing at a container we can no longer use, so
        // re-validate the account periodically instead of trusting the cache forever.
        let (cached, needsAccountCheck) = withStateLock { () -> (CloudDrive?, Bool) in
            let now = Date().timeIntervalSince1970
            guard cloudDrive != nil, now - lastAccountCheckAt < Self.accountCheckInterval else {
                lastAccountCheckAt = now
                return (cloudDrive, true)
            }
            return (cloudDrive, false)
        }
        if needsAccountCheck {
            // The identity token is not consulted here: tvOS only fills it in after the
            // container URL is requested, and that request is what `prepareContainer` does.
            let available = await FilesSyncUbiquity.prepareContainer()
            if !available {
                resetSession()
                throw FilesSyncIOError.notSignedIn
            }
        }
        if let cached { return cached }
#if !SIDE_LOAD
        Log.debug("[iCloud Sync] CloudDrive init begin main=\(Thread.isMainThread)")
        let startedAt = Date()
        let drive = try await CloudDrive(ubiquityContainerIdentifier: FilesSyncUbiquity.containerIdentifier,
                                          options: Self.driveOptions)
        Log.debug("[iCloud Sync] CloudDrive init end elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
        // Another task may have won the race; keep its instance so only one file monitor lives.
        return withStateLock { () -> CloudDrive in
            if let existing = cloudDrive { return existing }
            cloudDrive = drive
            return drive
        }
#else
        throw FilesSyncIOError.notSignedIn
#endif
    }
    
    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }
    
    enum EnumerationMode {
        case all
        case saveRoots
    }
    
    static func enumerateLocalFiles(root: URL = URL(fileURLWithPath: R.Path.Document),
                                    mode: EnumerationMode = .all) -> [String: FilesSyncFingerprint] {
        let startedAt = Date()
        var result: [String: FilesSyncFingerprint] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            Log.debug("[iCloud Sync] enumerateLocalFiles failed to create enumerator mode=\(mode) root=\(root.lastPathComponent)")
            return result
        }
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  let relative = FilesSyncPolicy.documentsRelativePath(from: item) else { continue }
            if FilesSyncPolicy.shouldNeverSync(relativePath: relative) {
                if values.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if mode == .saveRoots, FilesSyncPolicy.shouldSkipOnSaveScan(relativePath: relative) {
                if values.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if values.isDirectory == true { continue }
            if values.isRegularFile == true {
                let size = Int64(values.fileSize ?? 0)
                let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                result[relative] = FilesSyncFingerprint(size: size, mtime: mtime, hash: nil)
            }
        }
        Log.debug("[iCloud Sync] enumerateLocalFiles mode=\(mode) count=\(result.count) elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s main=\(Thread.isMainThread)")
        return result
    }
    
    /// Atomically swaps a fully written temp file into Documents, coordinated with
    /// other writers such as the Files app.
    static func coordinateLocalReplace(from tempURL: URL, to localURL: URL) throws {
        var coordinatorError: NSError?
        var replaceError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: localURL, options: .forReplacing, error: &coordinatorError) { url in
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
                } else {
                    try FileManager.safeMoveItem(at: tempURL, to: url, shouldReplace: true)
                }
            } catch {
                replaceError = error as NSError
            }
        }
        if let coordinatorError { throw coordinatorError }
        if let replaceError { throw replaceError }
    }
}
