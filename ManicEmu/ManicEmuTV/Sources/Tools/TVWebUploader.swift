//
//  TVWebUploader.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/10.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit
import GCDWebUploader
import GCDWebServer
import ProHUD

/// Wi-Fi upload page for tvOS imports. The import-page server stays on port 6969.
final class TVWebUploader: NSObject {
    static let port: UInt = 6970
    private static let sheetIdentifier = "TVWebUploader"
    private static var active: TVWebUploader?
    
    private let allowsMultipleSelection: Bool
    private let allowsGameFolders: Bool
    private let allowedExtensions: Set<String>
    private let directory: String
    private let completion: ([URL]) -> Void
    private let cancel: () -> Void
    
    private var uploader: GCDWebUploader?
    private var didFinish = false
    private var importedURLs: [URL]?
    
    /// `directory == nil` uses `R.Path.UploadWorkSpace` and clears it before the server starts.
    static func present(allowsMultipleSelection: Bool,
                        allowsGameFolders: Bool = false,
                        allowedExtensions: [String],
                        directory: String? = nil,
                        completion: @escaping ([URL]) -> Void,
                        cancel: @escaping () -> Void) {
        active?.forceClose()
        let path = directory ?? R.Path.UploadWorkSpace
        guard prepareDirectory(path, clean: directory == nil) else {
            UIView.makeToast(message: R.string.localizable.tvWebUploadStartFailed())
            cancel()
            return
        }
        let session = TVWebUploader(allowsMultipleSelection: allowsMultipleSelection,
                                    allowsGameFolders: allowsGameFolders,
                                    allowedExtensions: allowedExtensions,
                                    directory: path,
                                    completion: completion,
                                    cancel: cancel)
        active = session
        session.begin()
    }
    
    private init(allowsMultipleSelection: Bool,
                 allowsGameFolders: Bool,
                 allowedExtensions: [String],
                 directory: String,
                 completion: @escaping ([URL]) -> Void,
                 cancel: @escaping () -> Void) {
        self.allowsMultipleSelection = allowsMultipleSelection
        self.allowsGameFolders = allowsGameFolders
        self.allowedExtensions = Set(allowedExtensions.map { $0.lowercased() })
        self.directory = directory
        self.completion = completion
        self.cancel = cancel
    }
    
    private func begin() {
        let server = GCDWebUploader(uploadDirectory: directory)
        server.delegate = self
        if !allowedExtensions.isEmpty {
            server.allowedFileExtensions = Array(allowedExtensions)
        }
        if allowsGameFolders { addFolderUpload(to: server) }
        uploader = server
        guard server.start(withPort: Self.port, bonjourName: nil) else {
            failToStart()
            return
        }
        showSheet()
    }
    
    private func failToStart() {
        didFinish = true
        if Self.active === self {
            Self.active = nil
        }
        uploader?.delegate = nil
        uploader = nil
        try? FileManager.default.removeItem(atPath: directory)
        UIView.makeToast(message: R.string.localizable.tvWebUploadStartFailed())
        cancel()
    }
    
    /// Stops a session that is being replaced. Its sheet dismiss must not cancel twice.
    private func forceClose() {
        guard !didFinish else { return }
        didFinish = true
        if Self.active === self {
            Self.active = nil
        }
        Sheet.find(identifier: Self.sheetIdentifier).forEach { $0.pop() }
        let server = uploader
        uploader = nil
        server?.delegate = nil
        if server?.isRunning == true {
            server?.stop()
        }
        try? FileManager.default.removeItem(atPath: directory)
        cancel()
    }
    
    private func showSheet() {
        let listPage = makeListPage(files: displayedFiles())
        ASSheetView.show(.init(style: .listPage(listPage)),
                         identifier: Self.sheetIdentifier,
                         action: { [weak self] action, _ in
            guard let self else { return .none }
            let importRow = self.allowsGameFolders && action.listPageValue?.normalItemValue?.indexPath.section == 0
            if importRow || action.listPageValue?.isBottom == true {
                self.enforceSingleFileLimit()
                let urls = self.displayedFiles()
                guard !urls.isEmpty else { return .none }
                self.importedURLs = urls
                return .dismiss()
            }
            if action.listPageValue?.navigationValue?.isTapClose == true {
                return .dismiss()
            }
            return .none
        }, showSuccess: { [weak self] _ in
            self?.refreshList()
        }, dismiss: { [weak self] in
            self?.handleDismiss()
        })
    }
    
    private func handleDismiss() {
        guard !didFinish else { return }
        didFinish = true
        let urls = importedURLs
        importedURLs = nil
        if Self.active === self {
            Self.active = nil
        }
        let server = uploader
        uploader = nil
        let directory = directory
        let completion = completion
        let cancel = cancel
        DispatchQueue.global(qos: .userInitiated).async {
            server?.delegate = nil
            if server?.isRunning == true {
                server?.stop()
            }
            // Closing drops the upload. Import keeps the files for the next step.
            if urls == nil {
                try? FileManager.default.removeItem(atPath: directory)
            }
            DispatchQueue.main.async {
                if let urls {
                    completion(urls)
                } else {
                    cancel()
                }
            }
        }
    }
    
    private func refreshList() {
        enforceSingleFileLimit()
        // Assigning sections only reloads the list. The card height is calculated from the list page model.
        ASSheetView.updateListPage(makeListPage(files: displayedFiles()), identifier: Self.sheetIdentifier)
    }
    
    private func scheduleRefresh() {
        // GCDWebUploader delegate calls are on the main thread. Hop only if that changes.
        if Thread.isMainThread {
            refreshList()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.refreshList()
            }
        }
    }
    
    /// One-file imports keep the newest upload and drop the rest from disk and the list.
    private func enforceSingleFileLimit() {
        guard !allowsMultipleSelection else { return }
        let files = uploadedFiles().sorted { modificationDate(of: $0) > modificationDate(of: $1) }
        for url in files.dropFirst() {
            try? FileManager.default.removeItem(at: url)
        }
    }
    
    private func displayedFiles() -> [URL] {
        uploadedFiles().sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }
    
    private func uploadedFiles() -> [URL] {
        let root = URL(fileURLWithPath: directory)
        let urls = (try? FileManager.default.contentsOfDirectory(at: root,
                                                                  includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        return urls.filter { url in
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory { return allowsGameFolders }
            if allowedExtensions.isEmpty { return true }
            return allowedExtensions.contains(url.pathExtension.lowercased())
        }
    }
    
    private func modificationDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }
    
    private var address: String {
        let port = uploader?.serverURL?.port ?? Int(Self.port)
        if let ip = BonjourKit.shared.currentIPAddress, !ip.isEmpty {
            return "\(ip):\(port)"
        }
        if let host = uploader?.serverURL?.host, !host.isEmpty {
            return "\(host):\(port)"
        }
        return ":\(port)"
    }
    
    private func makeListPage(files: [URL]) -> ASListPage {
        let navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.tvWebUploadTitle(),
                                                                 titleIcon: .symbol(.wifi))
        return ASListPage(navigation: navigation,
                          sections: sections(for: files),
                          bottom: files.isEmpty || allowsGameFolders ? nil : Self.importButton,
                          pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
    }
    
    private func sections(for files: [URL]) -> [ASListPage.Section] {
        let header = ASListPage.Supplementary.texts([
            .mediumText(R.string.localizable.tvWebUploadDetail(address), numberOfLines: 0)
        ], pin: true)
        let fileSections = files.map { url in
            ASListPage.Section(cells: [
                .iconTitleDetailCell(icon: .image(url.hasDirectoryPath ? R.image.file_browser_folder() : R.image.file_browser_document()),
                                     title: url.lastPathComponent,
                                     detail: fileDetail(url),
                                     enablePressEffect: false)
            ])
        }
        // The address stays pinned on the first section, including when nothing has been uploaded yet.
        guard var first = fileSections.first else {
            return [ASListPage.Section(cells: [], header: header)]
        }
        if allowsGameFolders {
            // The centered bottom button does not overlap the close button's vertical focus path.
            let action = ASListPage.Cell.iconTitleDetailCell(icon: .symbolImage(R.image.importFill_iconSymbols()),
                                                            title: R.string.localizable.tabbarTitleImport(),
                                                            titleColor: R.Color.Main)
            return [ASListPage.Section(cells: [action], header: header)] + fileSections
        }
        first.header = header
        return [first] + fileSections.dropFirst()
    }
    
    private func fileDetail(_ url: URL) -> String {
        if url.hasDirectoryPath { return "" }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let dateString = values?.contentModificationDate?.dateTimeString(ofStyle: .short) ?? ""
        let size = UInt64(values?.fileSize ?? 0)
        let sizeString = FileType.humanReadableFileSize(size) ?? ""
        if dateString.isEmpty { return sizeString }
        if sizeString.isEmpty { return dateString }
        return dateString + "   " + sizeString
    }
    
    private static var importButton: ASButton {
        .large(title: R.string.localizable.tabbarTitleImport(),
               titleColor: R.Color.LabelPrimary.forceStyle(.dark),
               titleAlignment: .center,
               background: R.Color.Main)
    }
    
    private static func prepareDirectory(_ path: String, clean: Bool) -> Bool {
        if clean, FileManager.default.fileExists(atPath: path) {
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                return false
            }
        }
        if FileManager.default.fileExists(atPath: path) {
            return true
        }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }
}

extension TVWebUploader: GCDWebUploaderDelegate {
    func webUploader(_ uploader: GCDWebUploader, didUploadFileAtPath path: String) {
        scheduleRefresh()
    }
    
    func webUploader(_ uploader: GCDWebUploader, didDeleteItemAtPath path: String) {
        scheduleRefresh()
    }
    
    func webUploader(_ uploader: GCDWebUploader, didMoveItemFromPath fromPath: String, toPath: String) {
        scheduleRefresh()
    }
    
    func webUploader(_ uploader: GCDWebUploader, didCreateDirectoryAtPath path: String) {
        scheduleRefresh()
    }
}

private extension TVWebUploader {
    func addFolderUpload(to server: GCDWebUploader) {
        // One multipart request per selection. The server streams each file to disk.
        server.prologue = """
        <label class="btn btn-primary fileinput-button" id="folder-button">
          <span class="glyphicon glyphicon-folder-open"></span> &nbsp;\(TVUploaderPage.htmlEscape(R.string.localizable.tvUploadFolder()))
          <input id="game-folder" type="file" webkitdirectory multiple>
        </label>
        <span id="folder-status" aria-live="polite" data-error="\(TVUploaderPage.htmlEscape(R.string.localizable.tvFolderUploadFailed()))"></span>
        <script>
        document.addEventListener('DOMContentLoaded', () => {
          const input = document.getElementById('game-folder');
          const status = document.getElementById('folder-status');
          const button = document.getElementById('folder-button');
          if (!('webkitdirectory' in input)) { button.hidden = true; return; }
          document.getElementById('upload-file').after(' ', button, ' ', status);
          input.onchange = () => {
            const body = new FormData();
            let count = 0;
            for (const file of input.files) {
              const path = file.webkitRelativePath;
              if (!path || path.split('/').some(name => name.startsWith('.'))) continue;
              body.append(encodeURIComponent(path), file, 'part');
              count++;
            }
            input.value = '';
            if (!count) { status.textContent = status.dataset.error; return; }
            body.append('count', String(count));
            const upload = new XMLHttpRequest();
            upload.open('POST', '/game-folder');
            input.disabled = true;
            status.textContent = '0%';
            upload.upload.onprogress = e => {
              if (e.lengthComputable) status.textContent = Math.floor(100 * e.loaded / e.total) + '%';
            };
            upload.onloadend = () => {
              input.disabled = false;
              if (upload.status === 201) location.reload();
              else status.textContent = status.dataset.error;
            };
            upload.send(body);
          };
        });
        </script>
        """
        let destination = URL(fileURLWithPath: directory, isDirectory: true)
        server.addHandler(forMethod: "POST", path: "/game-folder", request: GCDWebServerMultiPartFormRequest.self) { [weak self] request in
            guard let request = request as? GCDWebServerMultiPartFormRequest,
                  let count = request.arguments.first(where: { $0.controlName == "count" })?.string,
                  Int(count) == request.files.count, !request.files.isEmpty else {
                return GCDWebServerResponse(statusCode: 400)
            }
            do {
                try Self.receive(request.files, into: destination)
                self?.scheduleRefresh()
                return GCDWebServerResponse(statusCode: 201)
            } catch {
                return GCDWebServerResponse(statusCode: 400)
            }
        }
    }

    static func receive(_ files: [GCDWebServerMultiPartFile], into directory: URL) throws {
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        var root: String?
        for file in files {
            guard let path = file.controlName.removingPercentEncoding, FolderROM.safePath(path),
                  let slash = path.firstIndex(of: "/") else { throw FolderROM.Failure.invalid }
            let name = String(path[..<slash])
            guard root == nil || root == name else { throw FolderROM.Failure.invalid }
            root = name
            let url = staging.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.moveItem(atPath: file.temporaryPath, toPath: url.path)
        }
        guard let root else { throw FolderROM.Failure.invalid }
        // Publish only complete folders. Never merge two uploads that share the same name.
        try manager.moveItem(at: staging.appendingPathComponent(root), to: directory.appendingPathComponent(root))
    }
}
