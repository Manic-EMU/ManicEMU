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
                        in scene: UIWindowScene?,
                        completion: @escaping ([URL]) -> Void,
                        cancel: @escaping () -> Void) {
        let extensions = filenameExtensions(from: supportedTypes)
        let services = lanServices()
        guard !services.isEmpty else {
            presentWiFi(allowsMultipleSelection: allowsMultipleSelection,
                        allowedExtensions: extensions,
                        completion: completion,
                        cancel: cancel)
            return
        }
        presentChooser(services: services,
                       allowsMultipleSelection: allowsMultipleSelection,
                       allowedExtensions: extensions,
                       in: scene,
                       completion: completion,
                       cancel: cancel)
    }
    
    private static func presentChooser(services: [LanService],
                                       allowsMultipleSelection: Bool,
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
                           allowedExtensions: allowedExtensions,
                           in: scene,
                           completion: completion,
                           cancel: cancel)
        }
    }
    
    private static func presentWiFi(allowsMultipleSelection: Bool,
                                    allowedExtensions: [String],
                                    completion: @escaping ([URL]) -> Void,
                                    cancel: @escaping () -> Void) {
        TVWebUploader.present(allowsMultipleSelection: allowsMultipleSelection,
                              allowedExtensions: allowedExtensions,
                              completion: completion,
                              cancel: cancel)
    }
    
    private static func openLanService(_ service: LanService,
                                       allowsMultipleSelection: Bool,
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
