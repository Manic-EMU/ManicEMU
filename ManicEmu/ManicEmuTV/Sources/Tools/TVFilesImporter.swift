//
//  TVFilesImporter.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/10.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
import RealmSwift
import UniformTypeIdentifiers
import CloudServiceKit

/// tvOS stand-in for the document picker. Wi-Fi is always available; saved SMB and WebDAV services are offered first.
enum TVFilesImporter {
    private struct LanService {
        let id: Int
        let title: String
        let host: String?
        let icon: UIImage
    }
    
    static func present(supportedTypes: [UTType],
                        allowsMultipleSelection: Bool,
                        allowsGameFolders: Bool = false,
                        in scene: UIWindowScene?,
                        completion: @escaping ([URL]) -> Void,
                        cancel: @escaping () -> Void) {
        let extensions = filenameExtensions(from: supportedTypes)
        if allowsGameFolders && TVStorage.shared.currentMode != .local { cancel(); return }
        let services = lanServices()
        guard !services.isEmpty else {
            presentWiFi(allowsMultipleSelection: allowsMultipleSelection,
                        allowsGameFolders: allowsGameFolders,
                        allowedExtensions: extensions,
                        completion: completion,
                        cancel: cancel)
            return
        }
        presentChooser(services: services,
                       allowsMultipleSelection: allowsMultipleSelection,
                       allowsGameFolders: allowsGameFolders,
                       allowedExtensions: extensions,
                       in: scene,
                       completion: completion,
                       cancel: cancel)
    }
    
    private static func presentChooser(services: [LanService],
                                       allowsMultipleSelection: Bool,
                                       allowsGameFolders: Bool,
                                       allowedExtensions: [String],
                                       in scene: UIWindowScene?,
                                       completion: @escaping ([URL]) -> Void,
                                       cancel: @escaping () -> Void) {
        var cells = [ASListPage.Cell]()
        cells.append(.iconTitleDetailChevronCell(icon: .image(R.image.import_wifi_icon()),
                                                  title: R.string.localizable.importServiceListWiFiTitle(),
                                                  detail: R.string.localizable.importServiceListWiFiOffDetail()))
        for service in services {
            cells.append(.iconTitleDetailChevronCell(icon: .image(service.icon),
                                                     title: service.title,
                                                     detail: service.host))
        }
        ChevronSheetView.show(icon: .symbolImage(R.image.folder_iconSymbols()),
                              title: R.string.localizable.tvFilesImportSourceTitle(),
                              cellOptions: cells) { index in
            guard let index else {
                cancel()
                return
            }
            if index == 0 {
                presentWiFi(allowsMultipleSelection: allowsMultipleSelection,
                            allowsGameFolders: allowsGameFolders,
                            allowedExtensions: allowedExtensions,
                            completion: completion,
                            cancel: cancel)
                return
            }
            let serviceIndex = index - 1
            guard services.indices.contains(serviceIndex) else {
                cancel()
                return
            }
            openLanService(services[serviceIndex],
                           allowsMultipleSelection: allowsMultipleSelection,
                           allowsGameFolders: allowsGameFolders,
                           allowedExtensions: allowedExtensions,
                           in: scene,
                           completion: completion,
                           cancel: cancel)
        }
    }
    
    private static func presentWiFi(allowsMultipleSelection: Bool,
                                    allowsGameFolders: Bool,
                                    allowedExtensions: [String],
                                    completion: @escaping ([URL]) -> Void,
                                    cancel: @escaping () -> Void) {
        let workspace = allowsGameFolders ? URL(fileURLWithPath: R.Path.UploadWorkSpace)
            .appendingPathComponent(UUID().uuidString, isDirectory: true).path : nil
        TVWebUploader.present(allowsMultipleSelection: allowsMultipleSelection,
                              allowsGameFolders: allowsGameFolders,
                              allowedExtensions: allowedExtensions,
                              directory: workspace,
                              completion: completion,
                              cancel: cancel)
    }
    
    private static func openLanService(_ service: LanService,
                                       allowsMultipleSelection: Bool,
                                       allowsGameFolders: Bool,
                                       allowedExtensions: [String],
                                       in scene: UIWindowScene?,
                                       completion: @escaping ([URL]) -> Void,
                                       cancel: @escaping () -> Void) {
        guard PurchaseManager.isMember else {
            topViewController(in: scene)?.present(PurchaseViewController(featuresType: .import), animated: true)
            cancel()
            return
        }
        guard let stored = Database.realm.object(ofType: ImportService.self, forPrimaryKey: service.id),
              !stored.isDeleted,
              let provider = stored.lanDriveProvider else {
            cancel()
            return
        }
        let title = stored.title
        guard prepareWorkspace() else {
            UIView.makeToast(message: R.string.localizable.errorUnknown())
            cancel()
            return
        }
        var finished = false
        let session = FileBrowserView.DownloadSession(allowsMultipleSelection: allowsMultipleSelection,
                                                      allowsGameFolders: allowsGameFolders,
                                                      allowedExtensions: allowedExtensions,
                                                      directory: R.Path.UploadWorkSpace,
                                                      completion: { urls in
            guard !finished else { return }
            finished = true
            completion(urls)
        }, cancel: {
            guard !finished else { return }
            finished = true
            removeWorkspace()
            cancel()
        })
        guard FileBrowserView.show(provider: provider,
                                   navigationTitle: title,
                                   downloadSession: session) != nil else {
            finished = true
            removeWorkspace()
            cancel()
            return
        }
    }
    
    private static func lanServices() -> [LanService] {
        Database.realm.objects(ImportService.self)
            .where { !$0.isDeleted }
            .filter { $0.type == .samba || $0.type == .webdav }
            .map { service in
                let host = service.host.flatMap { $0.isEmpty ? nil : $0 }
                return LanService(id: service.id, title: service.title, host: host, icon: service.iconImage)
            }
    }
    
    private static func filenameExtensions(from types: [UTType]) -> [String] {
        var extensions = Set<String>()
        for type in types {
            let tags = type.tags[.filenameExtension] ?? []
            if tags.isEmpty {
                if let preferred = type.preferredFilenameExtension {
                    extensions.insert(preferred.lowercased())
                }
            } else {
                for tag in tags {
                    extensions.insert(tag.lowercased())
                }
            }
        }
        return Array(extensions)
    }
    
    private static func prepareWorkspace() -> Bool {
        let path = R.Path.UploadWorkSpace
        if FileManager.default.fileExists(atPath: path) {
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                return false
            }
        }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }
    
    private static func removeWorkspace() {
        try? FileManager.default.removeItem(atPath: R.Path.UploadWorkSpace)
    }
}

extension TVFilesImporter {
    @MainActor static func importLibrary(_ urls: [URL], scene: UIWindowScene?, batch download: TVFolderDownload? = nil) {
        guard TVStorage.shared.currentMode == .local else {
            download?.discard()
            return
        }
        guard download != nil || urls.contains(where: { $0.hasDirectoryPath }) else {
            FilesImporter.importFiles(urls: urls, in: scene) { canDiscard in
                if canDiscard { discardUpload(urls) }
            }
            return
        }
        FolderROMImporter.start(urls, scene: scene, origins: download?.origins ?? [:]) {
            if let download { download.discard() }
            else { discardUpload(urls) }
        }
    }

    private static func discardUpload(_ urls: [URL]) {
        guard let directory = urls.first?.deletingLastPathComponent(),
              UUID(uuidString: directory.lastPathComponent) != nil,
              directory.deletingLastPathComponent().standardizedFileURL.path == URL(fileURLWithPath: R.Path.UploadWorkSpace).standardizedFileURL.path
        else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

/// A private workspace keeps nested names and incomplete downloads out of the import list.
struct TVFolderDownload {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private(set) var urls = [URL]()
    private(set) var origins = [String: FolderROMImporter.Origin]()

    func discard() {
        try? FileManager.default.removeItem(at: root)
    }

    static func fetch(_ items: [CloudItem], from provider: CloudServiceProvider,
                      recovery: TVStorage.RecoveryEntry? = nil) async throws -> Self {
        var batch = Self()
        do {
            for item in items {
                let url = batch.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    .appendingPathComponent(item.name, isDirectory: item.isDirectory)
                try await copy(item, to: url, from: provider)
                batch.urls.append(url)
                if let smb = provider as? SMBServiceProvider, let share = smb.connectedShare {
                    batch.origins[url.path] = .init(service: smb.serviceID,
                        path: TVStorage.smbSourcePath(share: share, path: item.path), expected: recovery?.folder, owner: recovery?.gameId)
                } else if let web = provider as? WebDavServiceProvider {
                    batch.origins[url.path] = .init(service: web.serviceID, path: item.path,
                        expected: recovery?.folder, owner: recovery?.gameId)
                }
            }
            return batch
        } catch {
            batch.discard()
            throw error
        }
    }

    private static func copy(_ item: CloudItem, to url: URL, from provider: CloudServiceProvider) async throws {
        let fm = FileManager.default
        var pending = [(item, url, 0)]
        var visited = Set<String>()
        while let (source, target, depth) = pending.popLast() {
            try Task.checkCancellation()
            guard FolderROM.safePath(source.name), !source.name.contains("/"), depth < 128,
                  visited.insert(source.path).inserted, !fm.fileExists(atPath: target.path) else {
                throw FolderROM.Failure.invalid
            }
            if source.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                let children: [CloudItem] = try await withCheckedThrowingContinuation { continuation in
                    provider.contentsOfDirectory(source) { continuation.resume(with: $0) }
                }
                for child in children {
                    guard child.path.split(separator: "/") == source.path.split(separator: "/") + [Substring(child.name)] else {
                        throw FolderROM.Failure.invalid
                    }
                    pending.append((child, target.appendingPathComponent(child.name, isDirectory: child.isDirectory), depth + 1))
                }
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let provider = provider as? SMBServiceProvider, let client = provider.smbClient {
                try await client.download(path: source.path, localPath: target, overwrite: false)
            } else if let web = provider as? WebDavServiceProvider, let request = web.downloadableRequest(of: source) {
                let (temp, response) = try await URLSession.shared.download(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                try fm.moveItem(at: temp, to: target)
            } else {
                throw FolderROM.Failure.invalid
            }
            if source.size > 0, try target.resourceValues(forKeys: [.fileSizeKey]).fileSize != Int(source.size) {
                throw URLError(.cannotDecodeContentData)
            }
        }
    }
}
