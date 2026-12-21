//
//  CacheManager.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/2/28.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later
import Tiercel

struct CacheManager {
    private static let workspaces = [
        R.Path.PasteWorkSpace, R.Path.UploadWorkSpace, R.Path.ShareWorkSpace,
        R.Path.SMBWorkSpace, R.Path.SaveStateWorkSpace, R.Path.ZipWorkSpace,
        R.Path.DropWorkSpace, R.Path.ThreeDSStateLoad
    ]

    static func clear(completion: ((_ remaining: String?, _ failed: Bool) -> Void)? = nil) {
        DownloadManager.workspaceQueue.async {
            let manager = DownloadManager.shared.sessionManager
            let tasks = manager.tasks
            var failed = false
            func remove(_ url: URL) {
                do {
                    try FileManager.safeRemoveItem(at: url)
                } catch {
                    failed = true
                }
            }

            // Keep the shared tmp root for URLSession and the zip workspace for pending imports.
            for path in workspaces where tasks.isEmpty || path != R.Path.ZipWorkSpace {
                remove(URL(fileURLWithPath: path))
            }
            remove(URL(fileURLWithPath: R.Path.Document.appendingPathComponent("wpkdata")))
            remove(URL(fileURLWithPath: R.Path.Screenshot))
            do {
                try FileManager.default.createDirectory(atPath: R.Path.Screenshot, withIntermediateDirectories: true)
            } catch {
                failed = true
            }

            // Completed tasks can still be importing. Leave their files and the task database in place.
            let protectedNames = Set(tasks.map { $0.fileName.lowercased() })
            var paths = [manager.cache.downloadFilePath]
            if tasks.isEmpty {
                paths.append(manager.cache.downloadTmpPath)
            }
            for path in paths {
                let directory = URL(fileURLWithPath: path, isDirectory: true)
                do {
                    for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                        if !protectedNames.contains(url.lastPathComponent.lowercased()) {
                            remove(url)
                        }
                    }
                } catch {
                    failed = true
                }
            }
            guard let completion else { return }
            let remaining = totalSize
            DispatchQueue.main.async { [failed] in
                completion(remaining, failed)
            }
        }
    }

    static func measure(completion: @escaping (String?) -> Void) {
        DownloadManager.workspaceQueue.async {
            let size = totalSize
            DispatchQueue.main.async { completion(size) }
        }
    }

    private static var totalSize: String? {
        let cache = DownloadManager.shared.sessionManager.cache
        let paths = workspaces + [cache.downloadFilePath, cache.downloadTmpPath]
        return FileType.humanReadableFileSize(paths.reduce(0) { $0 + folderSize(atPath: $1) })
    }

    private static func folderSize(atPath path: String) -> UInt64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: URL(fileURLWithPath: path),
                                                         includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: UInt64 = 0
        for case let file as URL in files {
            if let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
               let size = values.fileSize, size > 0 {
                total += UInt64(size)
            }
        }
        return total
    }
}
