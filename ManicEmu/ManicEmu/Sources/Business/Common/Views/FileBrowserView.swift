//
//  FileBrowserView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/7/27.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
import CloudServiceKit
import Tiercel
import struct _Concurrency.Task

typealias FileBrowserPage = (page: any Hashable, items: [CloudItem])

class FileBrowserView: BaseView {
    /// Optional download result. Nil keeps the original import path.
    final class DownloadSession {
        let allowsMultipleSelection: Bool
        let allowsGameFolders: Bool
        let allowedExtensions: Set<String>
        let directory: String
        let completion: ([URL]) -> Void
        let cancel: () -> Void
        
        init(allowsMultipleSelection: Bool,
             allowsGameFolders: Bool = false,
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
        
        func allows(_ item: CloudItem) -> Bool {
            if item.isDirectory { return true }
            if allowedExtensions.isEmpty { return true }
            let ext = URL(fileURLWithPath: item.name).pathExtension.lowercased()
            return allowedExtensions.contains(ext)
        }
    }
    
    /// One file already stored in iCloud, addressed by its Documents-relative path.
    struct ReadOnlyFile {
        var relativePath: String
        var size: Int64
        var modifiedAt: Date?
    }
    
    /// In-memory listing passed to the read-only browser. Distinct from `[ReadOnlyFile]`
    /// so the parameter list cannot be mistaken for another array.
    private struct ReadOnlyListing {
        var files: [ReadOnlyFile]
    }
    
    enum BrowserType {
        case cloudDrive
        case local
        /// Files supplied up front and walked by path. No downloads and no edits.
        case readOnly
    }
    
    private let browserType: BrowserType
    private let allowsEditing: Bool
    private let readOnlyFiles: [ReadOnlyFile]
    private let downloadSession: DownloadSession?
    private var sessionDidFinish = false
#if os(tvOS)
    private var folderDownload: Task<Void, Never>?
    private var pendingBatch: TVFolderDownload?
#endif
    private var pendingImportedURLs: [URL]?
    /// Keeps a custom import session alive until the sheet dismiss callback runs.
    private static var sessionBrowser: FileBrowserView?
    //cloud drive
    private var provider: CloudServiceProvider? = nil
    
    //local
    private var baseUrl: URL? = nil
    
    private var rootNavigationTitle: String? = nil
    
    private var pages = [FileBrowserPage]() {
        didSet {
            if self.isEditMode {
                self.isSelectedAll = false
            } else {
                self.updateContents()
                self.updateNavigation()
            }
        }
    }
    
    private var currentPage: FileBrowserPage? {
        pages.last
    }
    
    private var currentPageItems: [CloudItem] {
        currentPage?.items ?? []
    }

    private var isEditMode: Bool = false {
        didSet {
            if isEditMode {
                updateContents()
                updateNavigation()
            } else {
                isSelectedAll = false
            }
        }
    }
    private var allowsGameFolders: Bool {
#if os(tvOS)
        guard TVStorage.shared.currentMode == .local, downloadSession?.allowsGameFolders != false else { return false }
        if let smb = provider as? SMBServiceProvider { return smb.connectedShare != nil && pages.count > 1 }
        return provider is WebDavServiceProvider
#else
        return false
#endif
    }

    private func canSelect(_ item: CloudItem) -> Bool {
        !item.isDirectory || allowsGameFolders
    }

    private var isSelectedAll: Bool {
        get {
            if currentPageItems.count > 0 {
                return selectedItems.count == currentPageItems.filter(canSelect).count
            }
            return false
        }
        set {
            if newValue {
                selectedItems = Set(currentPageItems.enumerated().filter({ canSelect($1) }).map({ $0.offset }))
            } else {
                selectedItems.removeAll()
            }
        }
    }
    private var selectedItems = Set<Int>() {
        didSet {
            updateContents()
            updateTool()
            updateNavigation()
        }
    }
    private var selectedPageItems: [CloudItem] {
        return currentPageItems.enumerated().filter({
            selectedItems.contains($0.offset)
        }).map({
            $0.element
        })
    }
    
    private var beginDownloadNotification: Any? = nil
    private var stopDownloadNotification: Any? = nil
    
    
    private lazy var listPageView: ASListPageView = {
        let view = ASListPageView(getListPage())
        view.didActionOccurred = { [weak self] action in
            guard let self else { return }
            self.handleAction(action)
        }
        return view
    }()
    
    deinit {
        if let beginDownloadNotification = beginDownloadNotification {
            NotificationCenter.default.removeObserver(beginDownloadNotification)
        }
        if let stopDownloadNotification = stopDownloadNotification {
            NotificationCenter.default.removeObserver(stopDownloadNotification)
        }
    }
    
    required init?(parameters: Any...) {
        let session = parameters.compactMap({ $0 as? DownloadSession }).first
        let listing = parameters.compactMap({ $0 as? ReadOnlyListing }).first
        if let provider = parameters.compactMap({ $0 as? CloudServiceProvider }).first {
            self.browserType = .cloudDrive
            self.provider = provider
            self.allowsEditing = true
            self.readOnlyFiles = []
        } else if let baseUrl = parameters.compactMap({ $0 as? URL }).first {
            self.browserType = .local
            self.baseUrl = baseUrl
            self.allowsEditing = true
            self.readOnlyFiles = []
        } else if let listing {
            self.browserType = .readOnly
            self.allowsEditing = false
            self.readOnlyFiles = listing.files
        } else {
            return nil
        }
        self.downloadSession = session
        super.init(frame: .zero)
        
        self.rootNavigationTitle = parameters.compactMap({ $0 as? String }).first
        
        switch browserType {
        case .cloudDrive:
            self.provider = parameters.compactMap({ $0 as? CloudServiceProvider }).first
            
        case .local, .readOnly:
            break
        }
        
        addSubview(listPageView)
        listPageView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        
        beginDownloadNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.BeginDownload, object: nil, queue: .main) { [weak self] notification in
            guard let self else { return }
            self.updateNavigation()
        }
        
        stopDownloadNotification = NotificationCenter.default.addObserver(forName: R.NotificationName.StopDownload, object: nil, queue: .main) { [weak self] notification in
            guard let self else { return }
            self.updateNavigation()
        }
        
        switch browserType {
        case .cloudDrive:
            guard let page = provider?.rootItem else { return }
            loadFiles(page: page)
            
        case .local:
            guard let baseUrl else { return }
            loadFiles(url: baseUrl)
            
        case .readOnly:
            loadReadOnly(directory: "")
        }
    }
    
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func loadFiles(page: CloudItem) {
        guard let provider else { return }
        UIView.makeLoading()
        provider.contentsOfDirectory(page, completion: { [weak self] result in
            UIView.hideLoading()
            guard let self = self else { return }
            switch result {
            case .success(let items):
                self.pages.append((page, self.visibleItems(items)))
                self.listPageView.collectionView.scrollToTop()
                
            case .failure(let error):
                Log.debug("applySnapshot error:\(error)")
                UIView.makeToast(message: error.localizedDescription)
            }
        })
    }
    
    private func loadFiles(url: URL) {
        if let contents = try? FileManager.default.contentsOfDirectory(at: url,
                                                                       includingPropertiesForKeys: [.isDirectoryKey]) {
            let items = contents.map({
                let isDirectory = (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                return CloudItem(id: "",
                                 name: $0.lastPathComponent,
                                 path: $0.path,
                                 isDirectory: isDirectory)
            })
            pages.append((url, visibleItems(items)))
        }
    }
    
    /// Lists the immediate children of a Documents-relative directory. Empty is the root.
    private func loadReadOnly(directory: String) {
        pages.append((directory, Self.children(of: directory, files: readOnlyFiles)))
        listPageView.collectionView.scrollToTop()
    }
    
    private static func children(of directory: String, files: [ReadOnlyFile]) -> [CloudItem] {
        let prefix = directory.isEmpty ? "" : directory + "/"
        var folderNames = Set<String>()
        var folderDates: [String: Date] = [:]
        var fileItems: [CloudItem] = []
        for file in files {
            let remainder: Substring
            if directory.isEmpty {
                remainder = Substring(file.relativePath)
            } else if file.relativePath.hasPrefix(prefix) {
                remainder = file.relativePath.dropFirst(prefix.count)
            } else {
                continue
            }
            guard !remainder.isEmpty else { continue }
            if let slash = remainder.firstIndex(of: "/") {
                let name = String(remainder[..<slash])
                folderNames.insert(name)
                if let date = file.modifiedAt, folderDates[name].map({ date > $0 }) ?? true {
                    folderDates[name] = date
                }
            } else {
                let item = CloudItem(id: file.relativePath,
                                     name: String(remainder),
                                     path: file.relativePath,
                                     isDirectory: false)
                item.size = file.size
                item.modificationDate = file.modifiedAt
                fileItems.append(item)
            }
        }
        let folders: [CloudItem] = folderNames.map { name in
            let path = directory.isEmpty ? name : prefix + name
            let item = CloudItem(id: path, name: name, path: path, isDirectory: true)
            item.modificationDate = folderDates[name]
            return item
        }
        return (folders + fileItems).sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
    
    private func visibleItems(_ items: [CloudItem]) -> [CloudItem] {
        guard let downloadSession else { return items }
        return items.filter { downloadSession.allows($0) }
    }
    
    private func handleAction(_ action: ASListPage.Action) {
        if let navigationValue = action.navigationValue {
            //navigation action
            if navigationValue.isTapClose {
                //close
                if showAsSheet {
                    hide()
                }
            } else if let index =  navigationValue.tapToolsValue {
                if index == 0 && showsBatchSelection {
                    //edit mode
                    isEditMode = true
                } else if index == 1 || (index == 0 && !showsBatchSelection) {
                    //download manager
                    DownloadManageView.show()
                }
            } else if navigationValue.isTapEdit {
                //selected/deselected all
                isSelectedAll.toggle()
            } else if navigationValue.isTapCancel {
                //leave edit mode
                isEditMode = false
            } else if navigationValue.isTapTitle {
                pages.removeLast()
            }
        } else if let _ = action.toolValue {
            //download
            switch browserType {
            case .cloudDrive:
                downloadFiles(items: selectedPageItems)
                
            case .local, .readOnly:
                break
            }
            
            
        } else if let index = action.normalItemValue?.indexPath.section {
            if isEditMode {
                guard canSelect(currentPageItems[index]) else { return }
                if selectedItems.contains(index) {
                    //deselected save state
                    selectedItems.remove(index)
                } else {
                    //selected save state
                    selectedItems.insert(index)
                }
            } else {
                let item = currentPageItems[index]
                if let session = downloadSession, !session.allowsMultipleSelection, !item.isDirectory {
                    downloadFiles(items: [item])
                } else {
                    switch browserType {
                    case .cloudDrive:
                        loadFiles(page: item)
                        
                    case .local:
                        loadFiles(url: URL(fileURLWithPath: item.path))
                        
                    case .readOnly:
                        guard item.isDirectory else { return }
                        loadReadOnly(directory: item.path)
                    }
                }
            }
        } else if let index = action.longPressValue?.section {
            guard allowsEditing, !isEditMode else { return }
            if downloadSession?.allowsMultipleSelection == false { return }
            let item = currentPageItems[index]
            guard canSelect(item) else { return }
            isEditMode = true
            selectedItems.insert(index)
        }
    }
    
    private func getListPage() -> ASListPage {
        let blankSlate = ASListPage.BlankSlate(title: R.string.localizable.noContentResult())
        return ASListPage(navigation: getNavigation(),
                          sections: getSections(),
                          blankSlate: blankSlate,
                          backgroundColor: .clear,
                          pageInsets: .insets(top: R.Size.SheetGrabberTopInset),
                          enableLongPress: allowsEditing)
    }
    
    /// Batch edit stays available unless this browser is a single-file import session.
    private var showsBatchSelection: Bool {
        guard allowsEditing else { return false }
        let hasFiles = currentPageItems.contains(where: canSelect)
        let allowsBatchSelection = downloadSession?.allowsMultipleSelection ?? true
        return hasFiles && allowsBatchSelection
    }
    
    private func getNavigation() -> ASListPage.Navigation {
        let icon: ASIcon
        var title: String? = nil
        if pages.count > 1 {
            icon = .symbol(.chevronLeft)
            
            switch browserType {
            case .cloudDrive:
                if let page = currentPage?.page as? CloudItem {
                    title = page.path
                }
                
            case .local:
                if let page = currentPage?.page as? URL {
                    title = page.relativePath
                }
                
            case .readOnly:
                if let page = currentPage?.page as? String, !page.isEmpty {
                    title = page
                }
            }
        } else {
            icon = .symbolImage(R.image.folder_iconSymbols())
            
            title = rootNavigationTitle ?? "/"
        }
        
        let tools: [ASIcon]
        if !allowsEditing {
            tools = []
        } else if showsBatchSelection {
            tools = [
                .symbolImage(R.image.selectedit_iconSymbols()),
                .symbolImage(R.image.cloudDownload_iconSymbols(), animated: DownloadManager.shared.hasDownloadTask)
             ]
        } else {
            tools = [
                .symbolImage(R.image.cloudDownload_iconSymbols(), animated: DownloadManager.shared.hasDownloadTask)
             ]
        }
        
        var navigation = ASListPage.Navigation.defaultNavigation(title: title,
                                                                 titleLineBreakMode: .byTruncatingHead,
                                                                 titleIcon: icon,
                                                                 tools: tools)
        if pages.count > 1 {
            navigation.enableTitleInteractive = true
        }
        return navigation
    }
    
    private func getSections() -> [ASListPage.Section] {
        var cells = [ASListPage.Cell]()
        for (index, item) in currentPageItems.enumerated() {
            let dateString = "\(item.modificationDate?.dateTimeString(ofStyle: .short) ?? "")"
            let sizeString = FileType.humanReadableFileSize(item.size > 0 ? UInt64(item.size) : 0) ?? ""
            let detail = dateString + (!dateString.isEmpty && !sizeString.isEmpty ? "   " : "") + sizeString
            if isEditMode {
                if !canSelect(item) {
                    cells.append(.iconTitleDetailCell(icon: .image(R.image.file_browser_folder()),
                                                      title: item.name,
                                                      detail: detail,
                                                      enablePressEffect: false))
                } else {
                    cells.append(.iconTitleDetailCheckCell(icon: .image(item.isDirectory ? R.image.file_browser_folder() : R.image.file_browser_document()),
                                                           title: item.name,
                                                           detail: detail,
                                                           isSelected: selectedItems.contains(index)))
                }
            } else {
                if item.isDirectory {
                    cells.append(.iconTitleDetailChevronCell(icon: .image(R.image.file_browser_folder()),
                                                             title: item.name,
                                                             detail: detail))
                } else {
                    // A single-file import session downloads the tapped file. The default list does not.
                    let canImportOnTap = downloadSession?.allowsMultipleSelection == false
                    cells.append(.iconTitleDetailCell(icon: .image(R.image.file_browser_document()),
                                                      title: item.name,
                                                      detail: detail,
                                                      enablePressEffect: canImportOnTap))
                }
            }
        }
        
        return cells.map({
            ASListPage.Section(cells: [$0])
        })
    }
    
    private func getToolView() -> ASListPage.Tool? {
        if selectedItems.count > 0 {
            return ASListPage.Tool.defaultTool(otherIcons: [
                .symbol(.arrowDownToLine)
            ], hideMainIcon: true)
        }
        return nil
    }
    
    private func updateNavigation() {
        var navigation = getNavigation()
        navigation.state = isEditMode ? .edit : .normal
        navigation.edit = isSelectedAll ? R.string.localizable.deSelectAll() : R.string.localizable.selectAll()
        listPageView.navigation = navigation
    }
    
    private func updateContents() {
        listPageView.sections = getSections()
    }
    
    private func updateTool() {
        listPageView.tool = getToolView()
    }
    
    private func downloadFiles(items: [CloudItem]) {
        guard !items.isEmpty else { return }
        #if os(tvOS)
        if items.contains(where: { $0.isDirectory }) {
            guard allowsGameFolders, let provider, folderDownload == nil else { return }
            UIView.makeLoading()
            folderDownload = Task { @MainActor [weak self] in
                defer { self?.folderDownload = nil }
                do {
                    let batch = try await TVFolderDownload.fetch(items, from: provider)
                    UIView.hideLoading()
                    guard let self, !Task.isCancelled, !sessionDidFinish else {
                        batch.discard()
                        return
                    }
                    noteImportSources(items: items)
                    if downloadSession != nil {
                        pendingBatch = batch
                        handleSessionResult(urls: batch.urls, failures: [])
                    } else {
                        isSelectedAll = false
                        TVFilesImporter.importLibrary(batch.urls, scene: hostingWindowScene, batch: batch)
                    }
                } catch {
                    UIView.hideLoading()
                    guard !Task.isCancelled else { return }
                    UIView.makeToast(message: R.string.localizable.importDownloadError(error.localizedDescription))
                }
            }
            return
        }
        noteImportSources(items: items)
        #endif
        
        if let session = downloadSession {
            if let provider = provider as? SMBServiceProvider {
                UIView.makeLoading()
                provider.download(paths: items.map({ $0.path }), directory: session.directory) { [weak self] urls, failures in
                    UIView.hideLoading()
                    self?.handleSessionResult(urls: urls, failures: failures)
                }
                return
            }
            if let provider = provider as? WebDavServiceProvider {
                UIView.makeLoading()
                provider.download(items: items, to: session.directory) { [weak self] urls, failures in
                    UIView.hideLoading()
                    self?.handleSessionResult(urls: urls, failures: failures)
                }
                return
            }
            UIView.makeToast(message: R.string.localizable.errorUnknown())
            return
        }
        
        if let provider = provider as? SMBServiceProvider {
            UIView.makeLoading()
            provider.download(paths: items.map({ $0.path })) { [weak self] urls, falures in
                guard let self = self else { return }
                UIView.hideLoading()
                self.isSelectedAll = false
                var error = [ImportError]()
                if !falures.isEmpty {
                    let errorsString = falures.reduce("") { ($0.isEmpty ? $0 : "\n") + $1 }
                    error.append(ImportError.downloadError(filenames: errorsString))
                }
                FilesImporter.importFiles(urls: urls, preErrors: error, in: self.hostingWindowScene)
            }
            return
        }
        
        var downloadItems: [String: URL] = [:]
        var errors: [Error] = []
        var headers: [String: String]? = nil
        let group = DispatchGroup()
        for item in items {
            if DownloadManager.shared.sessionManager.succeededTasks.contains(where: { $0.fileName == item.name })  {
                // Skip files that are already in the download cache.
                errors.append(ImportError.downloadExist(fileName: item.name))
                continue
            } else {
                
                if let provider = provider as? BaiduPanServiceProvider {
                    headers = ["User-Agent": "pan.baidu.com"]
                    group.enter()
                    provider.downloadLink(of: item) { result in
                        switch result {
                        case .success(let success):
                            downloadItems[item.name] = success
                        case .failure(let failure):
                            errors.append(failure)
                        }
                        group.leave()
                    }
                } else if let provider = provider as? AliyunDriveServiceProvider {
                    group.enter()
                    provider.downloadLink(of: item) { result in
                        switch result {
                        case .success(let success):
                            downloadItems[item.name] = success
                        case .failure(let failure):
                            errors.append(failure)
                        }
                        group.leave()
                    }
                } else if let provider = provider as? GoogleDriveServiceProvider {
                    let request = provider.downloadableRequest(of: item)
                    if let url = request?.url {
                        downloadItems[item.name] = url
                    }
                    headers = request?.allHTTPHeaderFields
                } else if let provider = provider as? DropboxServiceProvider {
                    group.enter()
                    provider.getTemporaryLink(item: item) { result in
                        switch result {
                        case .success(let success):
                            downloadItems[item.name] = success
                        case .failure(let failure):
                            errors.append(failure)
                        }
                        group.leave()
                    }
                } else if let provider = provider as? OneDriveServiceProvider {
                    group.enter()
                    provider.downloadLink(of: item) { result in
                        switch result {
                        case .success(let success):
                            downloadItems[item.name] = success
                        case .failure(let failure):
                            errors.append(failure)
                        }
                        group.leave()
                    }
                } else if let provider = provider as? WebDavServiceProvider {
                    let request = provider.downloadableRequest(of: item)
                    if let url = request?.url {
                        downloadItems[item.name] = url
                    }
                    headers = request?.allHTTPHeaderFields
                } else if let provider = provider as? RommServiceProvider {
                    let request = provider.downloadableRequest(of: item)
                    if let url = request?.url {
                        downloadItems[item.name] = url
                        if let romId = Int(item.id.split(separator: "/").first.map(String.init) ?? "") {
                            Log.debug("[RomM] download queue file=\(item.name) romId=\(romId) serviceId=\(provider.serviceId) url=\(url.absoluteString)")
                            RommLibrary.shared.registerDownloadedRom(fileName: item.name,
                                                                    romId: romId,
                                                                    serviceId: provider.serviceId)
                        } else {
                            Log.debug("[RomM] download queue skipped: cannot parse romId from item.id=\(item.id)")
                        }
                    }
                    headers = request?.allHTTPHeaderFields
                }
            }
        }
        
        group.notify(queue: .main) {
            if errors.count > 0 {
                let errorsString = errors.reduce("") {
                    $0 + ($0.isEmpty ? "" : "\n") + $1.localizedDescription
                }
                UIView.makeToast(message: R.string.localizable.importDownloadError(errorsString))
            }
            if !downloadItems.isEmpty {
                var names: [String] = []
                var urls: [URL] = []
                downloadItems.forEach { key, value in
                    names.append(key)
                    urls.append(value)
                }
                DownloadManager.shared.downloads(urls: urls, fileNames: names, headers: headers)
                self.isSelectedAll = false
            }
        }
    }
    
    /// Delivers downloaded files after the sheet closes. An empty success list stays on the page.
    private func handleSessionResult(urls: [URL], failures: [String]) {
        guard !sessionDidFinish else { return }
        isSelectedAll = false
        if !failures.isEmpty {
            UIView.makeToast(message: R.string.localizable.importDownloadError(failures.joined(separator: "\n")))
        }
        guard !urls.isEmpty else { return }
        sessionDidFinish = true
        pendingImportedURLs = urls
        hide()
    }
}

extension FileBrowserView: ShowableView {
    func didHide() {
#if os(tvOS)
        folderDownload?.cancel()
#endif
        defer {
            if FileBrowserView.sessionBrowser === self {
                FileBrowserView.sessionBrowser = nil
            }
        }
        if let urls = pendingImportedURLs {
            pendingImportedURLs = nil
#if os(tvOS)
            if let pendingBatch {
                self.pendingBatch = nil
                let scene = hostingWindowScene
                DispatchQueue.main.async {
                    TVFilesImporter.importLibrary(urls, scene: scene, batch: pendingBatch)
                }
                return
            }
#endif
            let completion = downloadSession?.completion
            // Let this sheet finish dismissing before the import flow presents the next UI.
            DispatchQueue.main.async {
                completion?(urls)
            }
            return
        }
        guard let downloadSession, !sessionDidFinish else { return }
        sessionDidFinish = true
        downloadSession.cancel()
    }
    
    #if os(tvOS)
    /// Local mode keeps where each ROM came from, so it can be fetched again after the system purges Caches.
    private func noteImportSources(items: [CloudItem]) {
        for item in items where !item.isDirectory {
            if let provider = provider as? SMBServiceProvider, let share = provider.connectedShare {
                TVStorage.shared.noteImportSource(fileName: item.name,
                                                  serviceId: provider.serviceID,
                                                  sourcePath: TVStorage.smbSourcePath(share: share, path: item.path))
            } else if let provider = provider as? WebDavServiceProvider {
                TVStorage.shared.noteImportSource(fileName: item.name, serviceId: provider.serviceID, sourcePath: item.path)
            } else if let provider = provider as? RommServiceProvider, let serviceId = Int(provider.serviceId) {
                TVStorage.shared.noteImportSource(fileName: item.name, serviceId: serviceId, sourcePath: item.path)
            }
        }
    }
    #endif
    
    @discardableResult
    static func show(provider: CloudServiceProvider,
                     navigationTitle: String? = nil,
                     downloadSession: DownloadSession? = nil) -> FileBrowserView? {
        let view: FileBrowserView?
        switch (navigationTitle, downloadSession) {
        case let (title?, session?):
            view = Self.show(parameters: provider, title, session)
        case let (title?, nil):
            view = Self.show(parameters: provider, title)
        case let (nil, session?):
            view = Self.show(parameters: provider, session)
        case (nil, nil):
            view = Self.show(parameters: provider)
        }
        if view?.downloadSession != nil {
            sessionBrowser = view
        }
        return view
    }
    
    /// Browses an already-known file list by its relative paths. Editing and navigation tools stay off.
    static func showReadOnly(files: [ReadOnlyFile], navigationTitle: String) {
        _ = Self.show(parameters: ReadOnlyListing(files: files), navigationTitle)
    }
    
    static func show(url: URL) {
        guard url.isFileURL else { return }
        let homePath = R.Path.Document.deletingLastPathComponent
        Self.show(parameters: URL(fileURLWithPath: url.path.replacingOccurrences(of: homePath, with: ""),
                                  relativeTo: URL(fileURLWithPath: homePath)))
    }
}
