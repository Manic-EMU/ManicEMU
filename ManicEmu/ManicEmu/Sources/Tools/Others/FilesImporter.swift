//
//  FilesImporter.swift
//  ManicEmu
//
//  Created by Max on 2025/1/19.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UniformTypeIdentifiers
import RealmSwift
import ZipArchive
import ZIPFoundation
import IceCream
import SmartCodable
import PLzmaSDK
import Unrar

class FilesImporter: NSObject {
    static let shared = FilesImporter()
    private override init() {}
    private var manualHandle: (([URL])->Void)? = nil
    private var cancelHandle: (() -> Void)? = nil
    private weak var scene: UIWindowScene? = nil
    
    @MainActor func presentLibraryImport(in scene: UIWindowScene?) {
#if os(tvOS)
        TVFilesImporter.present(supportedTypes: UTType.allTypes, allowsMultipleSelection: true,
                                allowsGameFolders: true, in: scene, completion: { [weak scene] urls in
            Task { @MainActor in TVFilesImporter.importLibrary(urls, scene: scene) }
        }, cancel: {})
#else
        presentImportController(supportedTypes: UTType.allTypes + [.folder], asCopy: false, manualHandle: { [weak scene] urls in
            Task { @MainActor in FolderROMImporter.start(urls, scene: scene) }
        }, in: scene)
#endif
    }

    func presentImportController(supportedTypes: [UTType] = UTType.allTypes,
                                 asCopy: Bool = true,
                                 allowsMultipleSelection: Bool = true,
                                 manualHandle: (([URL])->Void)? = nil,
                                 cancelHandle: (() -> Void)? = nil,
                                 appControllerPresent: Bool = false,
                                 in scene: UIWindowScene?) {
        #if os(tvOS)
        // Apple TV has no document picker. Files come back through Wi-Fi or a saved network service.
        self.manualHandle = manualHandle
        self.cancelHandle = cancelHandle
        self.scene = scene
        TVFilesImporter.present(supportedTypes: supportedTypes,
                                allowsMultipleSelection: allowsMultipleSelection,
                                in: scene,
                                completion: { [weak self] urls in
            guard let self else { return }
            if let manualHandle = self.manualHandle {
                manualHandle(urls)
            } else {
                FilesImporter.importFiles(urls: urls, in: self.scene)
            }
            self.manualHandle = nil
            self.cancelHandle = nil
        }, cancel: { [weak self] in
            self?.cancelHandle?()
            self?.manualHandle = nil
            self?.cancelHandle = nil
        })
        #else
        let documentPickerViewController = UIDocumentPickerViewController(forOpeningContentTypes: supportedTypes, asCopy: asCopy)
        documentPickerViewController.delegate = self
        documentPickerViewController.overrideUserInterfaceStyle = UIDevice.isDarkMode ? .dark : .light
        documentPickerViewController.allowsMultipleSelection = allowsMultipleSelection
        if #available(iOS 27.1, tvOS 27.1, *), DuoTabletopKit.isTabletopMode {
            documentPickerViewController.modalPresentationStyle = .overFullScreen
        } else {
            documentPickerViewController.modalPresentationStyle = .formSheet
        }
        documentPickerViewController.sheetPresentationController?.preferredCornerRadius = R.Size.CornerRadiusLarge
        if appControllerPresent {
            topApplicationViewController()?.present(documentPickerViewController, animated: true)
        } else {
            topViewController(in: scene)?.present(documentPickerViewController, animated: true)
        }
        self.manualHandle = manualHandle
        self.cancelHandle = cancelHandle
        self.scene = scene
        #endif
    }
}

#if !os(tvOS)
extension FilesImporter: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if manualHandle != nil {
            manualHandle?(urls)
            manualHandle = nil
        } else {
            FilesImporter.importFiles(urls: urls, in: scene)
        }
    }
    
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        manualHandle = nil
        cancelHandle?()
        cancelHandle = nil
    }
}
#endif

extension FilesImporter {
    //Pre-processed information specifically for PSP games
    static var importGameInfos = [String: Any]()
    //Prevent crashes during concurrent database inserts when the same content is imported simultaneously.
    static var processingHashes = Set<String>()
    private static let stateLock = NSLock()
    // EKA2L1 shares one install result buffer across SIS packages and N-Gage cards.
    private static let symbianInstallQueue = DispatchQueue(label: "FilesImporter.symbianInstall", qos: .userInitiated)
    
    private static func tryBeginProcessing(_ hash: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return processingHashes.insert(hash).inserted
    }
    
    private static func clearProcessingState() {
        stateLock.lock()
        processingHashes.removeAll()
        importGameInfos.removeAll()
        stateLock.unlock()
    }
    
    private static func setPSPImportGameInfo(_ game: LibretroPSPGame, for path: String) {
        stateLock.lock()
        importGameInfos[path] = game
        stateLock.unlock()
    }
    
    private static func pspImportGameInfo(for path: String) -> LibretroPSPGame? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return importGameInfos[path] as? LibretroPSPGame
    }
    
    static func importFiles(urls: [URL],
                            preErrors: [ImportError] = [],
                            silentMode: Bool = PlayViewController.isGaming,
                            in scene: UIWindowScene?,
                            importCompletion: ((_ canDiscardSources: Bool) -> Void)? = nil) {
        if urls.isEmpty {
            UIView.hideLoading()
            if preErrors.count > 0 {
                UIView.makeToast(message: String.errorMessage(from: preErrors))
            } else {
                UIView.makeToast(message: R.string.localizable.filesImporterErrorEmptyContent())
            }
            importCompletion?(false)
            return
        }
        
        if !silentMode {
            UIView.makeLoading()
        }
        
        //Process the zip file.
        handleZip(urls: urls, silentMode: silentMode) { unzipUrls in
            var urls = urls.filter({ !FileType.zip.extensions.contains($0.pathExtension.lowercased()) }) + unzipUrls
            //First, handle the cue and m3u.
            let (multiFileResultUrls, multiFileResultError, multiFileResultItems) = handleMultiFiles(urls: urls)
            let (m3uResultUrls, m3uResultError, m3uResultM3uItems, m3uResultMultiFileItems) = handleM3uFiles(urls: multiFileResultUrls, multiFileItems: multiFileResultItems)
            
            urls = m3uResultUrls
            let nGage20Urls = urls.filter { isNGage20PackageURL($0) }
            urls.removeAll { isNGage20PackageURL($0) }
            let group = DispatchGroup()
            var errors: [ImportError] = preErrors
            var gameErrors = [ImportError]()
            gameErrors.append(contentsOf: m3uResultError)
            gameErrors.append(contentsOf: multiFileResultError)
            var skinErrors: [ImportError] = []
            var gameSaveErrors: [ImportError] = []
            var importGames: [(id: String, name: String)] = []
            var importSkins: [String] = []
            var importGameSaves: [(id: String, name: String)] = []
            let hasSymbianFirmware = !(LibretroCore.getSymbianDevices() ?? []).isEmpty
            var skippedSymbianWithoutFirmware = false
            for url in urls {
                if isSymbianImportURL(url) {
                    if !hasSymbianFirmware {
                        skippedSymbianWithoutFirmware = true
                        continue
                    }
                    group.enter()
                    importGame(url: url, items: []) { gameId, gameName, error in
                        DispatchQueue.main.async {
                            if let error = error {
                                gameErrors.append(error)
                            }
                            if let gameId, let gameName {
                                importGames.append((gameId, gameName))
                            }
                            group.leave()
                        }
                    }
                    continue
                }
                if let fileType = FileType(fileExtension: url.pathExtension) {
                    //The file type was identified by its extension.
                    switch fileType {
                    case .game:
                        group.enter()
                        let isCueOrGdi = url.pathExtension.lowercased() == "cue" || (url.pathExtension.lowercased() == "gdi")
                        let isMultiFiles = isCueOrGdi || (url.pathExtension.lowercased() == "m3u")
                        let multiFileRoms = (isCueOrGdi ? m3uResultMultiFileItems : m3uResultM3uItems)
                        let items = multiFileRoms.first(where: { $0.url == url })?.files ?? []
                        importGame(url: url, items: isMultiFiles ? items : []) { gameId, gameName, error in
                            DispatchQueue.main.async {
                                if let error = error {
                                    gameErrors.append(error)
                                }
                                if let gameId, let gameName {
                                    importGames.append((gameId, gameName))
                                }
                                group.leave()
                            }
                        }
                        
                    case .gameSave:
                        group.enter()
                        importSave(url: url) { gameId, gameSaveName, error in
                            DispatchQueue.main.async {
                                if let error = error {
                                    gameSaveErrors.append(error)
                                }
                                if let gameId, let gameSaveName {
                                    importGameSaves.append((gameId, gameSaveName))
                                }
                                group.leave()
                            }
                        }
                        
                    case .skin:
                        group.enter()
                        importSkin(url: url) { skinName, error in
                            DispatchQueue.main.async {
                                if let error = error {
                                    skinErrors.append(error)
                                }
                                if let skinName = skinName {
                                    importSkins.append(skinName)
                                }
                                group.leave()
                            }
                        }
                        
                    default:
                        break
                    }
                } else {
                    //File type cannot be recognized. This basically never happens unless there's a bug in UIDocumentPickerViewController.
                    group.enter()
                    errors.append(.noPermission(fileUrl: url))
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                clearProcessingState()
                
                UIView.hideLoading()
                // Preserve the downloaded sources for partial, failed or deferred imports.
                let canDiscardSources = errors.isEmpty && gameErrors.isEmpty && skinErrors.isEmpty &&
                    gameSaveErrors.isEmpty && !skippedSymbianWithoutFirmware && nGage20Urls.isEmpty &&
                    (!importGames.isEmpty || !importSkins.isEmpty || !importGameSaves.isEmpty)
                importNGage20Packages(nGage20Urls) {
                    if silentMode {
                        importCompletion?(canDiscardSources)
                        return
                    }
                    // Handle save-file errors first.
                ErrorHandler.shared.handleErrors(gameSaveErrors) { error in
                    switch error {
                    case .saveNoMatchGames(_), .saveAlreadyExist(_, _), .saveMatchToMuch(_, _):
                        return true
                    default:
                        return false
                    }
                } handleAction: { error, actionCompletion in
                    if Database.realm.objects(Game.self).where({ !$0.isDeleted }).count == 0 {
                        //没有游戏
                        switch error {
                        case .saveNoMatchGames(let url), .saveMatchToMuch(let url, _):
                            UIView.makeAlert(title: R.string.localizable.importErrorTitle(),
                                             detail: R.string.localizable.importGameSaveFailedNoGameError(url.lastPathComponent), hideAction: { _ in
                                actionCompletion()
                            })
                        default:
                            actionCompletion()
                        }
                    } else {
                        switch error {
                        case .saveNoMatchGames(let url):
                            GamesSelectionView.showSaveMatch(title: R.string.localizable.gameSaveMatchTitle(),
                                                             detail: error.localizedDescription,
                                                             gameSaveUrl: url,
                                                             completion: {
                                actionCompletion()
                            })

                        case .saveAlreadyExist(let url, let game):
                            UIView.makeAlert(title: R.string.localizable.gameSaveAlreadyExistTitle(),
                                             detail: error.localizedDescription,
                                             confirmTitle: R.string.localizable.confirmTitle(),
                                             enableForceHide: false,
                                             confirmAction: {
                                var url = url
                                if game.gameType == .j2me,
                                    game.defaultCore == 0,
                                   let fixedUrl = Database.fixJ2meJSSave(fileName: game.fileName, url: url) {
                                    url = fixedUrl
                                }
                                do { try game.installSave(from: url, replace: true) }
                                catch { UIView.makeToast(message: error.localizedDescription) }
                                actionCompletion()
                            })
                        case .saveMatchToMuch(let url, let games):
                            GamesSelectionView.showSaveMatch(title: R.string.localizable.gameSaveMathToMuchTitle(),
                                                             detail: error.localizedDescription,
                                                             gameSaveUrl: url,
                                                             showGames: games,
                                                             completion: {
                                actionCompletion()
                            })
                        default:
                            actionCompletion()
                        }
                    }
                } completion: { unhandledErrors in
                    func handleImportSuccess() {
                        if importGames.count > 0 && importSkins.count == 0 && importGameSaves.count == 0 {
                            //判断一下gameType是否是未知
                            let realm = Database.realm
                            realm.refresh()
                            let group = DispatchGroup()
                            for importGame in importGames {
                                if let game = realm.object(ofType: Game.self, forPrimaryKey: importGame.id), game.gameType == .unknown {
                                    //弹窗要求用户进行平台选择
                                    group.enter()
                                    PlatformSelectionView.show(games: [game], cancelEnable: false) {
                                        group.leave()
                                    }
                                }
                            }
                            
                            group.notify(queue: .main) {
                                //导入游戏成功
                                if let home = topApplicationViewController() as? HomeViewController,
                                    home.homeTabBar.currentSelection == .games {
                                    UIView.makeToast(message: R.string.localizable.importGameSuccessTitle())
                                } else {
                                    let detail: String
                                    let confirmTitle: String
                                    if importGames.count == 1 {
                                        detail = R.string.localizable.importGameSuccessDetailForOne(String.successMessage(from: importGames.map({ $0.name })))
                                        confirmTitle = R.string.localizable.startGameTitle()
                                    } else {
                                        detail = R.string.localizable.importGameSuccessDetail(String.successMessage(from: importGames.map({ $0.name })))
                                        confirmTitle =  R.string.localizable.checkTitle()
                                    }
                                    
                                    UIView.makeAlert(title: R.string.localizable.importGameSuccessTitle(),
                                                     detail: detail,
                                                     confirmTitle: confirmTitle,
                                                     confirmAction: {
                                        UIView.hideAllAlert {
                                            if importGames.count == 1 {
                                                startGame(gameId: importGames.first!.id, in: scene)
                                            } else {
                                                NotificationCenter.default.post(name: R.NotificationName.HomeSelectionChange, object: HomeTabBar.BarSelection.games)
                                            }
                                        }
                                    })
                                }
                            }

                            
                        } else if importSkins.count > 0 && importGames.count == 0 && importGameSaves.count == 0 {
                            if SkinSettingsView.hasShownInstance {
                                UIView.makeToast(message: R.string.localizable.importSkinSuccessTitle())
                            } else {
                                // Skin import succeeded
                                UIView.makeAlert(title: R.string.localizable.importSkinSuccessTitle(),
                                                 detail: R.string.localizable.importSkinSuccessDetail(String.successMessage(from: importSkins)),
                                                 confirmTitle: R.string.localizable.checkTitle(),
                                                 confirmAction: {
                                    UIView.hideAllAlert {
                                        if importSkins.count == 1 {
                                            let skinName = importSkins.first!
                                            if let gameType = Database.realm.objects(Skin.self).first(where: { $0.name == skinName })?.gameType {
                                                SkinSettingsView.show(gameType: gameType)
                                            } else {
                                                SkinSettingsView.show()
                                            }
                                        } else {
                                            SkinSettingsView.show()
                                        }
                                    }
                                })
                            }
                        } else if importGameSaves.count > 0 && importGames.count == 0 && importSkins.count == 0 {
                            // Save import succeeded
                            let detail: String
                            var confirmTitle: String? = nil
                            if importGameSaves.count == 1 {
                                detail = R.string.localizable.importGameSaveSuccessForOne(String.successMessage(from: importGameSaves.map({ $0.name })))
                                confirmTitle = R.string.localizable.startGameTitle()
                            } else {
                                detail = R.string.localizable.importGameSaveSuccessDetail(String.successMessage(from: importGameSaves.map({ $0.name })))
                            }
                            UIView.makeAlert(title: R.string.localizable.importGameSaveSuccessTitle(),
                                             detail: detail,
                                             confirmTitle: confirmTitle,
                                             confirmAction: {
                                UIView.hideAllAlert {
                                    startGame(gameId: importGameSaves.first!.id, in: scene)
                                }
                            })
                        } else if importGameSaves.count > 0 || importGames.count > 0 || importSkins.count > 0 {
                            //导入多种资源成功
                            UIView.makeToast(message: R.string.localizable.alertImportFilesSuccess())
                        }
                    }
                    
                    errors.append(contentsOf: unhandledErrors)
                    errors.append(contentsOf: gameErrors)
                    errors.append(contentsOf: skinErrors)
                    func finishImport() {
                        if skippedSymbianWithoutFirmware {
                            UIView.makeAlert(detail: R.string.localizable.symbianGameNeedFirmware(),
                                             confirmTitle: R.string.localizable.goToInstallFirmware(),
                                             confirmAction: {
                                SymbianFirmwareView.show()
                            }, hideAction: { _ in
                                handleImportSuccess()
                                importCompletion?(canDiscardSources)
                            })
                        } else {
                            handleImportSuccess()
                            importCompletion?(canDiscardSources)
                        }
                    }
                    if errors.count > 0 {
                        UIView.makeAlert(title: R.string.localizable.importErrorTitle(),
                                         detail: String.errorMessage(from: errors),
                                         cancelTitle: R.string.localizable.confirmTitle(),
                                         hideAction: { _ in
                            finishImport()
                        })
                    } else {
                        finishImport()
                    }
                }
                }
            }
        }
    }
    
    private static func startGame(gameId: String, in scene: UIWindowScene?) {
        let realm = Database.realm
        if let game = realm.object(ofType: Game.self, forPrimaryKey: gameId) {
            game.handleTapAction(in: scene)
        }
    }
    
    class ErrorHandler {
        static let shared = ErrorHandler()
        // 处理错误主方法
        func handleErrors(_ errors: [ImportError],
                          shouldHandle: @escaping (_ error: ImportError)->Bool,
                          handleAction: @escaping (_ error: ImportError, _ actionCompletion: @escaping ()->Void)->Void,
                          completion: @escaping (_ unhandledErrors: [ImportError]) -> Void) {
            var unhandledErrors = [ImportError]()
            var currentIndex = 0
            
            // 递归处理方法
            func processNext() {
                guard currentIndex < errors.count else {
                    completion(unhandledErrors)
                    return
                }
                
                let error = errors[currentIndex]
                currentIndex += 1
                
                if shouldHandle(error) {
                    // 需要处理的错误
                    handleAction(error) {
                        // 继续处理下一个
                        processNext()
                    }
                } else {
                    // 直接收集不需要处理的错误
                    unhandledErrors.append(error)
                    processNext()
                }
            }
            
            processNext()
        }
    }
    
    // Both color and monochrome cartridges can use .ngp. Preserve the color fallback for unknown headers.
    private static func isMonochromeNGP(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 64), header.count == 64,
              header[13..<28].elementsEqual("SNK CORPORATION".utf8) else { return false }
        return header[0x23] == 0
    }

    // Only normalize a double extension for a disc with an ISO 9660 primary volume descriptor.
    private static func isISOImage(_ url: URL) -> Bool {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard try file.read(upToCount: 4) != Data([0x7f, 0x45, 0x4c, 0x46]) else { return false }
            try file.seek(toOffset: 16 * 2048)
            return try file.read(upToCount: 7) == Data([0x01, 0x43, 0x44, 0x30, 0x30, 0x31, 0x01])
        } catch {
            return false
        }
    }

    // Only repair the matched entry on reimport. Keep its primary key and related saves.
    private static func repairPS2Disc(_ game: Game, from source: URL, in realm: Realm) throws -> Bool {
        guard game.gameType == .ps2, !game.isExternalPS2,
              game.fileName.lowercased().hasSuffix(".iso.elf"),
              source.pathExtension.lowercased() == "iso" || source.lastPathComponent.lowercased().hasSuffix(".iso.elf"),
              isISOImage(source) else { return false }

        let previous = game.romUrl
        let disc = previous.deletingPathExtension()
        let manager = FileManager.default
        guard previous.lastPathComponent == game.fileName,
              !disc.deletingPathExtension().lastPathComponent.isEmpty,
              !manager.fileExists(atPath: disc.path) else { return false }
        let hasLocalCopy = manager.fileExists(atPath: previous.path)
        if hasLocalCopy {
            let values = try previous.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  manager.contentsEqual(atPath: previous.path, andPath: source.path) else { return false }
            try manager.moveItem(at: previous, to: disc)
        } else {
            try manager.copyItem(at: source, to: disc)
        }
        do {
            try realm.write {
                guard !game.isInvalidated, game.gameType == .ps2, game.fileName == previous.lastPathComponent else {
                    throw CocoaError(.fileWriteUnknown)
                }
                game.name = disc.deletingPathExtension().lastPathComponent
                game.fileExtension = disc.pathExtension
                game.isDeleted = false
            }
        } catch {
            if hasLocalCopy {
                try manager.moveItem(at: disc, to: previous)
            } else {
                try manager.removeItem(at: disc)
            }
            throw error
        }
        FilesSyncManager.shared.uploadROMFiles(for: game)
        return true
    }

    private static func importGame(url: URL, items: [URL] = [], completion: ((_ gameId: String?, _ gameName: String?, _ error: ImportError?)->Void)?) {
        DispatchQueue.global(qos: .userInitiated).async {
            if url.isFileURL,
               let file = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               file.isRegularFile == true, file.fileSize == 0 {
                Self.discardRommPending(fileName: url.lastPathComponent)
                completion?(nil, nil, .badFile(fileName: url.lastPathComponent))
                return
            }
            if isSymbianImportURL(url) {
                symbianInstallQueue.async {
                    importSymbianGame(url: url, completion: completion)
                }
                return
            }
#if !SIMULATOR
            if isPSVPackageURL(url) {
                importPSVGame(url: url, completion: completion)
                return
            }
#endif
            let realm = Database.realm
            var ciaTitleUrl: URL? = nil
            let originalUrl = url
            var url = url
#if !SIMULATOR
            var threeDSGameInfo: ThreeDS.GameInfo? = nil
            if FileType.get3DSExtensions().contains([url.pathExtension.lowercased()]) {
                if ThreeDS.isEncryptedROM(at: url), !ThreeDS.hasAesKeys {
                    Log.debug("Encrypted 3DS ROM imported without aes_keys.txt")
                    Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                    completion?(nil, nil, .decryptFailed(fileName: url.lastPathComponent))
                    return
                }
                if url.pathExtension.lowercased() == "cia" {
                    Log.debug("开始安装")
                    let status = ThreeDS.installCia(at: url)
                    let ciaInfo = ThreeDS.getCiaInfo(url: url, isSdmc: true)
                    if let titlePath = ciaInfo.titlePath {
                        ciaTitleUrl = URL(fileURLWithPath: titlePath)
                    }
                    guard let ciaPath = ciaInfo.contentPath else {
                        Log.debug("安装CIA出错，无法获取CIA的安装路径")
                        Self.removeCIA(ciaTitleUrl: ciaTitleUrl)
                        Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                        completion?(nil, nil, .badFile(fileName: url.lastPathComponent.deletingPathExtension))
                        return
                    }
                    
                    switch status {
                    case .success:
                        Log.debug("游戏安装目录:\(ciaPath)")
                        if ciaPath.contains("/00040000/") {
                            //游戏本体
                            url = URL(fileURLWithPath: ciaPath)
                        } else {
                            DispatchQueue.main.async {
                                UIView.makeToast(message: R.string.localizable.threeDSUpdateInstallSuccess(), identifier: "threeDSUpdateInstallSuccess")
                            }
                            Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                            completion?(nil, nil, nil)
                            return
                        }
                    case .errorEncrypted:
                        Log.debug("CIA加密了")
                        Self.removeCIA(ciaTitleUrl: ciaTitleUrl)
                        Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                        completion?(nil, nil, .decryptFailed(fileName: url.lastPathComponent))
                        return
                    default:
                        Log.debug("CIA安装失败")
                        Self.removeCIA(ciaTitleUrl: ciaTitleUrl)
                        Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                        completion?(nil, nil, .badFile(fileName: url.lastPathComponent))
                        return
                    }
                }
                if let gameInfo = ThreeDS.getGameInfo(for: url) {
                    Log.debug("获取游戏信息 identifier:\(gameInfo.identifier) title:\(gameInfo.title)")
                    threeDSGameInfo = gameInfo
                } else {
                    Log.debug("无法获取3DS ROM信息")
                    Self.removeCIA(ciaTitleUrl: ciaTitleUrl)
                    Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                    completion?(nil, nil, .badFile(fileName: url.lastPathComponent))
                    return
                }
            }
#endif
            
            if let hash = FileHashUtil.truncatedHash(url: url) {
                guard tryBeginProcessing(hash) else {
                    completion?(nil, nil, .fileExist(fileName: url.lastPathComponent))
                    return
                }
                
                func recoverDeletedGame(_ game: Game, realm: Realm, recoverFaile: (() -> Void)? = nil) {
                    guard game.isDeleted else {
                        recoverFaile?()
                        return
                    }
                    do {
                        try realm.write { game.isDeleted = false }
                        LocalAchievements.indexImportedGame(game)
                        completion?(game.id, game.gameType == ._3ds ? (game.displayName) : game.name, nil)
                    } catch {
                        Log.debug("导入游戏失败，写入数据库失败:\(error)")
                        completion?(nil, nil, .writeDatabase(fileName: game.name))
                    }
                }
                
                if let game = realm.object(ofType: Game.self, forPrimaryKey: hash) {
                    // Already in the library: drop the pending RomM link so an old game is not rebound.
                    Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                    do {
                        if try repairPS2Disc(game, from: url, in: realm) {
                            LocalAchievements.indexImportedGame(game)
                            completion?(game.id, game.name, nil)
                            return
                        }
                    } catch {
                        completion?(nil, nil, .badCopy(fileName: url.lastPathComponent))
                        return
                    }
                    if game.isRomExtsts {
                        //游戏文件也存在
                        Log.debug("导入游戏失败，游戏已经存在数据库")
                        recoverDeletedGame(game, realm: realm, recoverFaile: {
                            completion?(nil, nil, .fileExist(fileName: url.lastPathComponent))
                        })
                        return
                    } else {
                        do {
                            if items.count > 0 {
                                //可能是m3u或者cue或者gdi
                                let romUrl = game.romUrl
                                let romParentPath = romUrl.path.deletingLastPathComponent
                                try FileManager.safeCopyItem(at: url, to: romUrl, shouldReplace: true)
                                for item in items {
                                    try FileManager.safeCopyItem(at: item, to: URL(fileURLWithPath: romParentPath.appendingPathComponent(item.lastPathComponent)), shouldReplace: true)
                                }
                                // Upload all files (main + companions) to iCloud
                                FilesSyncManager.shared.uploadROMFiles(for: game, extraFiles: items.map {
                                    URL(fileURLWithPath: romParentPath.appendingPathComponent($0.lastPathComponent))
                                })
                                recoverDeletedGame(game, realm: realm, recoverFaile: {
                                    completion?(game.id, game.name, nil)
                                })
                                return
                                
                            } else {
                                try FileManager.safeCopyItem(at: url, to: game.romUrl, shouldReplace: true)
                                FilesSyncManager.shared.uploadROMFiles(for: game)
                                //文件复制成功
                                recoverDeletedGame(game, realm: realm, recoverFaile: {
                                    completion?(game.id, game.name, nil)
                                })
                                return
                            }
                        } catch {
                            //复制文件出错
                            Log.debug("导入游戏失败，数据库存在 但是文件不存在 复制失败:\(error)")
                            completion?(nil, nil, .badCopy(fileName: game.name))
                            return
                        }
                    }
                } else {
                    //游戏不存在 创建游戏
                    let game = Game()
                    game.id = hash
                    let stripELF = originalUrl.lastPathComponent.lowercased().hasSuffix(".iso.elf") && isISOImage(url)
                    let fileName = stripELF ? originalUrl.deletingPathExtension() : originalUrl
                    game.name = fileName.deletingPathExtension().lastPathComponent
                    game.fileExtension = stripELF ? fileName.pathExtension : url.pathExtension
                    game.importDate = Date()
#if !SIMULATOR
                    //handle 3ds game info
                    if let threeDSGameInfo {
                        //读取3DS信息
                        game.extras = [
                            ExtraKey.identifier.rawValue: threeDSGameInfo.identifier,
                            ExtraKey.regions.rawValue: threeDSGameInfo.regions
                        ].jsonData()
                        if !threeDSGameInfo.title.isEmpty {
                            game.aliasName = threeDSGameInfo.title
                        }
                        
                        for (index, identifier) in R.Numbers.ThreeDSHomeMenuIdentifiers.enumerated() {
                            if identifier == threeDSGameInfo.identifier {
                                //这是一个home menu app 进行自定义别名
                                game.aliasName = "Home Menu (\(R.Strings.ThreeDSHomeMenuRegions[index]))"
                                break
                            }
                        }
                    }
#endif
                    
                    //handle psp pbp game
                    let isPSPPBP = isPSPPBPGame(url: url)
                    if isPSPPBP, let pspPBPGame = pspImportGameInfo(for: url.path) {
                        game.name = pspPBPGame.title
                        if let icon = pspPBPGame.icon,
                           let iconData = icon.jpegData(compressionQuality: 0.7) {
                            game.gameCover = CreamAsset.create(objectID: game.id, propName: "gameCover", data: iconData)
                        }
                        var extras = [
                            ExtraKey.PSPGameCode.rawValue: pspPBPGame.gameID,
                            ExtraKey.isPSPPBPGame.rawValue: true
                        ]
                        if let range = url.path.range(of: "PPSSPP/PSP/GAME/") {
                            extras[ExtraKey.pspPBPGamePath.rawValue] = String(url.path[range.upperBound...])
                        }
                        game.extras = extras.jsonData()
                    }
                    
                    var gameType = isPSPPBP ? .psp : GameType(fileExtension: game.fileExtension)
                    
                    if (game.fileExtension.lowercased() == "zip" || game.fileExtension.lowercased() == "7z") &&
                        MAMEKit.isSupportTitle(fileName: game.name) {
                        gameType = .arcade
                        if R.Strings.NaomiTitles.contains(game.name) {
                            game.extras = [ExtraKey.arcadeType.rawValue: 1].jsonData()
                        } else if R.Strings.AtomiswaveTitles.contains(game.name) {
                            game.extras = [ExtraKey.arcadeType.rawValue: 2].jsonData()
                        } else if R.Strings.SegaSPTitles.contains(game.name) {
                            game.extras = [ExtraKey.arcadeType.rawValue: 3].jsonData()
                        }
                        if let mameInfo = MAMEKit.getMAMEInfo(fileName: game.name) {
                            game.aliasName = mameInfo.name
                        }
                    }
                    
                    if gameType != .notSupport {
                        game.gameType = gameType
                        if gameType == .wiiu {
                            game.extras = [ExtraKey.isExternalWiiU.rawValue: false].jsonData()
                        }
                        ///Handling game info for specific game types.
#if !SIDE_LOAD
#if os(tvOS)
                        //32x mcd Force the default core
                        if game.gameType == ._32x {
                            game.defaultCore = 2
                        } else if gameType == .mcd {
                            game.defaultCore = 3
                        }
#else
                        if game.gameType == ._32x || gameType == .mcd {
                            game.defaultCore = 1
                        }
#endif
#endif
                        
                        //Using the default core configured by the user.
                        let globalCoreSwitch = GlobalCoreSwitch.getConfig(realm: realm)
                        if let index = globalCoreSwitch.getUsingCoreIndex(gameType: gameType) {
                            Log.debug("[FilesImporter] using \(globalCoreSwitch.getUsingCoreName(gameType: gameType) ?? "Unknown")(\(index)) core for \(gameType.localizedShortName)")
                            game.defaultCore = index
                        }
                        
                        //j2me
                        if game.gameType == .j2me, let j2MEManifest = J2MEManifest.read(from: url.path) {
                            game.aliasName = j2MEManifest.displayName
                            game.extras = [ExtraKey.j2meScreenSize.rawValue: j2MEManifest.screenSize.stringValue].jsonData()
                            if let iconData = j2MEManifest.imageData {
                                game.gameCover = CreamAsset.create(objectID: game.id, propName: "gameCover", data: iconData)
                            }
                        }

                        if game.gameType == .flash, let coverData = FLASHCover.extractJPEGData(from: url) {
                            game.gameCover = CreamAsset.create(objectID: game.id, propName: "gameCover", data: coverData)
                        }
                        
                        //Obtain the game code for PSP.
                        if gameType == .psp, !isPSPPBP, let gameCode = LibretroCore.getPSPGameID(withRomPath: url.path) {
                            game.extras = [ExtraKey.PSPGameCode.rawValue: gameCode].jsonData()
                        }

                        if game.isDolphinCore {
                            if let dolphinID = DolphinGameID.read(from: url) {
                                if let extras = game.extras,
                                   let data = Game.updateExtra(extras: extras, key: ExtraKey.dolphinGameID.rawValue, value: dolphinID) {
                                    game.extras = data
                                } else {
                                    game.extras = [ExtraKey.dolphinGameID.rawValue: dolphinID].jsonData()
                                }
                            }
                            game.region = 1
                        }
                        
                        if game.gameType == .ngp {
                            let category = isMonochromeNGP(url) ? 0 : 1
                            game.extras = [ExtraKey.gameTypeCategory.rawValue: category].jsonData()
                        }
                        
                        if game.gameType == .wsc {
                            let ext = url.pathExtension.lowercased()
                            if ext == "ws" || ext == "pc2" || ext == "pcv2" {
                                game.extras = [ExtraKey.gameTypeCategory.rawValue: 1].jsonData()
                            }
                        }
                        
                        do {
                            //Copy the ROMs
                            if ciaTitleUrl == nil {
                                //cia格式的3DS不需要拷贝了 因为已经安装进游戏目录了
                                if items.count > 0 {
                                    //可能是m3u或者cue或者gdi
                                    let romUrl = game.romUrl
                                    let romParentPath = romUrl.path.deletingLastPathComponent
                                    try FileManager.safeCopyItem(at: url, to: romUrl, shouldReplace: true)
                                    for item in items {
                                        try FileManager.safeCopyItem(at: item, to: URL(fileURLWithPath: romParentPath.appendingPathComponent(item.lastPathComponent)), shouldReplace: true)
                                    }
                                } else if !isPSPPBP {
                                    // A different ROM can own the same path even while its file is offloaded.
                                    let destination = game.romUrl
                                    let owners = realm.objects(Game.self).filter("name ==[c] %@ AND fileExtension ==[c] %@", game.name, game.fileExtension)
                                    let exists = FileManager.default.fileExists(atPath: destination.path)
                                    guard owners.isEmpty, !exists || (!stripELF && FileHashUtil.truncatedHash(url: destination) == hash) else {
                                        Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                                        completion?(nil, nil, .fileExist(fileName: game.fileName))
                                        return
                                    }
                                    if !exists {
                                        try FileManager.safeCopyItem(at: url, to: destination)
                                    }
                                }
                            }
                            do {
                                try realm.write {
                                    FilesSyncPolicy.applyDefaultROMSyncFlag(to: game)
                                    realm.add(game)
                                }
                                LocalAchievements.indexImportedGame(game)
                                FilesSyncManager.shared.uploadROMFiles(for: game, extraFiles: items.map {
                                    URL(fileURLWithPath: game.romUrl.path.deletingLastPathComponent.appendingPathComponent($0.lastPathComponent))
                                })
                                if RommLibrary.shared.hasPendingLink(fileName: originalUrl.lastPathComponent)
                                    || RommLibrary.shared.hasPendingLink(fileName: game.fileName) {
                                    Log.debug("[RomM] import success, apply sidecar original=\(originalUrl.lastPathComponent) gameFile=\(game.fileName) gameId=\(game.id)")
                                    RommLibrary.shared.applyAfterImport(gameId: game.id, fileName: originalUrl.lastPathComponent)
                                } else {
                                    Log.debug("[RomM] import success, no pending link original=\(originalUrl.lastPathComponent) gameFile=\(game.fileName)")
                                    OnlineCoverManager.shared.addCoverMatch(OnlineCoverManager.CoverMatch(game: game))
                                }
                                #if os(tvOS)
                                TVStorage.shared.recordImportedGame(id: game.id,
                                                                    name: game.name,
                                                                    gameType: game.gameType.localizedShortName,
                                                                    fileName: game.fileName,
                                                                    sourceFileName: originalUrl.lastPathComponent)
                                #endif
                                completion?(game.id, game.gameType == ._3ds ? (game.displayName) : game.name, nil)
                                
                                return
                            } catch {
                                //写入数据失败
                                Log.debug("导入游戏失败，写入数据库失败:\(error)")
                                if let ciaTitleUrl {
                                    try? FileManager.safeRemoveItem(at: ciaTitleUrl)
                                }
                                Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                                completion?(nil, nil, .writeDatabase(fileName: game.name))
                                return
                            }
                        } catch {
                            //复制文件失败
                            Log.debug("导入游戏失败，复制失败:\(error)")
                            if let ciaTitleUrl {
                                try? FileManager.safeRemoveItem(at: ciaTitleUrl)
                            }
                            Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                            completion?(nil, nil, .badCopy(fileName: game.name))
                            return
                        }
                    } else {
                        //无法识别文件类型
                        Log.debug("导入游戏失败，后缀不正确\(game.fileName)")
                        Self.removeCIA(ciaTitleUrl: ciaTitleUrl)
                        Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                        completion?(nil, nil, .badExtension(fileName: game.name))
                        return
                    }
                }
            } else {
                //无法计算文件哈希
                Log.debug("导入游戏失败，无法计算文件哈希")
                Self.removeCIA(ciaTitleUrl: ciaTitleUrl)
                Self.discardRommPending(fileName: originalUrl.lastPathComponent)
                completion?(nil, nil, .unableToHash(fileName: url.lastPathComponent))
                return
            }
        }
    }
    
    private static func discardRommPending(fileName: String) {
        RommLibrary.shared.discardPendingLink(fileName: fileName)
    }
    
    private static func removeCIA(ciaTitleUrl: URL?) {
        if let ciaTitleUrl {
            try? FileManager.safeRemoveItem(at: ciaTitleUrl)
        }
    }
    
    private static func importSave(url: URL, completion: ((_ gameId: String?, _ gameName: String?, _ error: ImportError?)->Void)?) {
        DispatchQueue.global().async {
            var url = url
            if url.path.contains(".3ds.sav") {
                handle3DSGameSave(url: url, completion: {
                    completion?(nil, nil, nil)
                })
                return
            }
            
            if url.path.contains(".psp.sav") {
                handlePSPGameSave(url: url, completion: {
                    completion?(nil, nil, nil)
                })
                return
            }
            
            let realm = Database.realm
            let fileExtension = url.pathExtension
            let fileName = url.deletingPathExtension().lastPathComponent
            var games: Results<Game>
            if let gameType = GameType(saveFileExtension: fileExtension) {
                games = realm.objects(Game.self).where { $0.name == fileName && $0.gameType == gameType && !$0.isDeleted }
            } else {
                games = realm.objects(Game.self).where { $0.name == fileName && !$0.isDeleted }
            }
            if games.count == 0 {
                //该存档没有匹配到游戏
                completion?(nil, nil, .saveNoMatchGames(gameSaveUrl: url))
                return
            } else if games.count == 1 {
                //匹配到游戏了
                //注意这个game带到别的线程使用会报错
                let game = games.first!
                if game.isSaveExtsts {
                    //匹配的游戏的存档也存在了 不再复制
                    //要将realm对象传输出去 最好搞到主线程上
                    let ref = ThreadSafeReference(to: game)
                    let gameName = game.displayName
                    DispatchQueue.main.async {
                        let realm = Database.realm
                        if let game = realm.resolve(ref) {
                            completion?(nil, nil, .saveAlreadyExist(gameSaveUrl: url, game: game))
                        } else {
                            completion?(nil, nil, .writeDatabase(fileName: gameName))
                        }
                    }
                    return
                } else {
                    // Never overwrite a save that arrived while matching.
                    do {
                        if game.gameType == .j2me,
                            game.defaultCore == 0,
                           let fixedUrl = Database.fixJ2meJSSave(fileName: game.fileName, url: url) {
                            url = fixedUrl
                        }
                        try game.installSave(from: url, replace: false)
                        completion?(game.id, game.name, nil)
                        return
                    } catch {
                        completion?(nil, nil, .badCopy(fileName: "\(url.lastPathComponent)"))
                        return
                    }
                }
            } else if games.count > 0 {
                //要将realm对象传输出去 最好搞到主线程上
                let ref = ThreadSafeReference(to: games)
                DispatchQueue.main.async {
                    let realm = Database.realm
                    if let games = realm.resolve(ref) {
                        completion?(nil, nil, .saveMatchToMuch(gameSaveUrl: url, games: games.map { $0 }))
                    } else {
                        completion?(nil, nil, .saveMatchToMuch(gameSaveUrl: url, games: []))
                    }
                }
                return
            }
        }
    }
    
    private static func importSkin(url: URL, completion: ((_ skinName: String?, _ error: ImportError?)->Void)?) {
        DispatchQueue.global().async {
            if let controllerSkin = ControllerSkin(fileURL: url) {
                if let hash = FileHashUtil.truncatedHash(url: url) {
                    guard tryBeginProcessing(hash) else {
                        completion?(nil, .fileExist(fileName: url.lastPathComponent))
                        return
                    }
                    let realm = Database.realm
                    if let skin = realm.object(ofType: Skin.self, forPrimaryKey: hash) {
                        //skin数据库已经存在
                        if skin.isFileExtsts {
                            //skin文件也存在
                            completion?(nil, .fileExist(fileName: skin.fileName))
                            return
                        } else {
                            //skin文件不存在
                            do {
                                //复制成功
                                try FileManager.safeCopyItem(at: url, to: skin.fileURL, shouldReplace: true)
                                completion?(skin.name, nil)
                                return
                            } catch {
                                //复制失败
                                completion?(nil, .badCopy(fileName: skin.fileName))
                                return
                            }
                        }
                    } else if realm.objects(Skin.self).where({ $0.identifier == controllerSkin.identifier }).count > 0 {
                        //identifier冲突了
                        completion?(nil, .skinIdentifierConflict(identifier: controllerSkin.identifier))
                        return
                    } else {
                        //数据库skin不存在
                        let skin = Skin()
                        skin.id = hash
                        skin.identifier = controllerSkin.identifier
                        skin.name = controllerSkin.name
                        skin.fileName = url.lastPathComponent
                        skin.gameType = controllerSkin.gameType
                        skin.skinType = url.pathExtension.lowercased() == "playcase" ? .playcase : .import
                        skin.skinData = CreamAsset.create(objectID: skin.id, propName: "skinData", url: url)
                        do {
                            try realm.write {
                                realm.add(skin)
                            }
                            completion?(skin.name, nil)
                            return
                        } catch {
                            completion?(nil, .writeDatabase(fileName: skin.fileName))
                            return
                        }
                    }
                } else {
                    completion?(nil, .noPermission(fileUrl: url))
                    return
                }
            } else {
                //皮肤文件有问题
                completion?(nil, .skinBadFile(fileName: url.lastPathComponent))
                return
            }
        }
    }
    
    static func handleZip(urls: [URL], silentMode: Bool, completion: @escaping ([URL])->Void) {
        DispatchQueue.global().async {
            var results = [URL]()
            var needToHandleUrls = [URL]()
            
            
            for url in urls {
                let fileExtension = url.pathExtension.lowercased()
                if (fileExtension == "zip" || fileExtension == "7z") && MAMEKit.isSupportTitle(fileName: url.lastPathComponent.deletingPathExtension) {
                    results.append(url)
                    continue
                }
                
                if ["zip", "7z", "rar"].contains(fileExtension), isNGage10Archive(url) {
                    results.append(url)
                    continue
                }
                
                
                if url.pathExtension.lowercased() == "7z"  {
                    var sevenZipSnnerResults = [URL]()
                    do {
                        Log.debug("开始解压7z")
                        let archivePath = try Path(url.path)
                        let archivePathInStream = try InStream(path: archivePath)
                        let decoder = try Decoder(stream: archivePathInStream, fileType: .sevenZ)
                        let _ = try decoder.open()
                        let numberOfArchiveItems = try decoder.count()
                        for itemIndex in 0..<numberOfArchiveItems {
                            let item = try decoder.item(at: itemIndex)
                            if item.isDir {
                                continue
                            }
                            let path = try item.path().description
                            if path.lastPathComponent.hasPrefix(".") {
                                //跳过隐藏文件夹
                                continue
                            }
                            let itemArray = try ItemArray(capacity: 1)
                            if let _ = FileType(fileExtension: path.pathExtension) {
                                try itemArray.add(item: item)
                            } else {
                                continue
                            }
                            let dstPath = R.Path.ZipWorkSpace.appendingPathComponent(path)
                            Log.debug("构建路径:\(dstPath)")
                            let destUrl = URL(fileURLWithPath: dstPath)
                            if FileManager.default.fileExists(atPath: dstPath) {
                                try FileManager.safeRemoveItem(at: destUrl)
                            }
                            if !FileManager.default.fileExists(atPath: dstPath.deletingLastPathComponent) {
                                try FileManager.default.createDirectory(at: URL(fileURLWithPath: dstPath.deletingLastPathComponent), withIntermediateDirectories: true)
                            }
                            let _ = try decoder.extract(items: itemArray, to: Path(R.Path.ZipWorkSpace))
                            Log.debug("解压成功!")
                            sevenZipSnnerResults.append(destUrl)
                        }
                        results.append(contentsOf: sevenZipSnnerResults)
                    } catch {
                        Log.debug("解压7z失败:\(error)")
                        DispatchQueue.main.async {
                            UIView.makeToast(message: R.string.localizable.sevenZipDecompressError())
                        }
                    }
                    if sevenZipSnnerResults.isEmpty, !silentMode {
                        DispatchQueue.main.async {
                            UIView.makeToast(message: R.string.localizable.noSupportInZip(url.lastPathComponent))
                        }
                    }
                } else if url.pathExtension.lowercased() == "zip" {
                    //检查是不是PSP的PBP自制程序
                    if let pbpUrl = handlePSPPBPGame(url: url) {
                        results.append(pbpUrl)
                    } else {
                        needToHandleUrls.append(url)
                    }
                }
            }
            
            if needToHandleUrls.count > 0 {
                DispatchQueue.main.async {
                    UIView.hideLoading()
                    ZipHandlerView.show(urls: needToHandleUrls) { unzipUrls, noActionUrls in
                        results.append(contentsOf: noActionUrls)
                        if unzipUrls.count > 0 {
                            if !silentMode {
                                UIView.makeLoading()
                            }
                            
                            DispatchQueue.global().async {
                                for url in unzipUrls {
                                    if FileType.zip.extensions.contains(url.pathExtension) {
                                        var zipInnerResults = [URL]()
                                        if url.pathExtension.lowercased() == "zip" {
                                            
                                            //街机ROM则不解压
                                            if MAMEKit.isSupportTitle(fileName: url.lastPathComponent.deletingPathExtension) {
                                                results.append(url)
                                                continue
                                            }
                                            
                                            //先检查zip里面有没有支持的文件类型
                                            if SSZipArchive.isFilePasswordProtected(atPath: url.path) {
                                                //加密文件先不处理
                                                if !silentMode {
                                                    DispatchQueue.main.async {
                                                        UIView.makeToast(message: R.string.localizable.notSupportPasswordZip(url.lastPathComponent))
                                                    }
                                                }
                                                continue
                                            } else {
                                                //未加密
                                                if let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) {
                                                    for entry in archive {
                                                        if entry.type == .file, let _ = FileType(fileExtension: entry.path.pathExtension) {
                                                            if entry.path.lastPathComponent.hasPrefix(".") {
                                                                //跳过隐藏文件夹
                                                                continue
                                                            }
                                                            do {
                                                                let dstPath = R.Path.ZipWorkSpace.appendingPathComponent(entry.decodedPath)
                                                                let destUrl = URL(fileURLWithPath: dstPath)
                                                                if FileManager.default.fileExists(atPath: dstPath) {
                                                                    try FileManager.safeRemoveItem(at: destUrl)
                                                                }
                                                                _ = try archive.extract(entry, to: destUrl)
                                                                zipInnerResults.append(destUrl)
                                                            } catch {
                                                                if !silentMode {
                                                                    DispatchQueue.main.async {
                                                                        UIView.makeToast(message: R.string.localizable.unzipFailed(entry.path.lastPathComponent))
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                    results.append(contentsOf: zipInnerResults)
                                                } else {
                                                    if !silentMode {
                                                        DispatchQueue.main.async {
                                                            UIView.makeToast(message: R.string.localizable.unzipFailed(url.lastPathComponent))
                                                        }
                                                    }
                                                    continue
                                                }
                                            }
                                        }
                                        if zipInnerResults.isEmpty, !silentMode {
                                            DispatchQueue.main.async {
                                                UIView.makeToast(message: R.string.localizable.noSupportInZip(url.lastPathComponent))
                                            }
                                        }
                                    }
                                }
                                DispatchQueue.main.async {
                                    completion(results)
                                    return
                                }
                            }
                        } else {
                            completion(results)
                            return
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    completion(results)
                    return
                }
            }
        }
    }
    
    static func handle3DSGameSave(url: URL, completion: (()->Void)?) {
        if let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) {
            var isValid = false
            for entry in archive {
                if entry.type == .file, entry.path.hasPrefix("sdmc") {
                    isValid = true
                    break
                }
            }

            guard isValid else {
                DispatchQueue.main.async {
                    UIView.makeToast(message: R.string.localizable.threeDSImportSaveFailed(url.lastPathComponent))
                }
                completion?()
                return
            }

            var isSaveExist = false
            for entry in archive {
                if entry.type == .file {
                    let savePath = R.Path.ThreeDS.appendingPathComponent(entry.path)
                    if FileManager.default.fileExists(atPath: savePath) {
                        isSaveExist = true
                        break
                    }
                }
            }
            
            func extractSaveFiles(archive: ZIPFoundation.Archive) {
                for entry in archive {
                    if entry.type == .file && entry.path.hasPrefix("sdmc") {
                        let savePath = R.Path.ThreeDS.appendingPathComponent(entry.path)
                        if FileManager.default.fileExists(atPath: savePath) {
                            try? FileManager.default.removeItem(atPath: savePath)
                        }
                        let _ = try? archive.extract(entry, to: URL(fileURLWithPath: savePath))
                    }
                }
            }
            
            if isSaveExist {
                //询问是否覆盖
                DispatchQueue.main.async {
                    UIView.hideLoading()
                    UIView.makeAlert(title: R.string.localizable.gameSaveAlreadyExistTitle(),
                                     detail: R.string.localizable.filesImporterErrorSaveAlreadyExist(url.lastPathComponent),
                                     confirmTitle: R.string.localizable.confirmTitle(),
                                     enableForceHide: false,
                                     confirmAction: {
                        if let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) {
                            extractSaveFiles(archive: archive)
                            UIView.makeToast(message: R.string.localizable.importGameSaveSuccessTitle(), identifier: "importGameSaveSuccessTitle")
                        } else {
                            UIView.makeToast(message: R.string.localizable.threeDSImportSaveFailed(url.lastPathComponent))
                        }
                    }, hideAction: { _ in
                        completion?()
                    })
                }
            } else {
                //直接解压
                extractSaveFiles(archive: archive)
                DispatchQueue.main.async {
                    UIView.makeToast(message: R.string.localizable.importGameSaveSuccessTitle(), identifier: "importGameSaveSuccessTitle")
                }
                completion?()
            }
        } else {
            DispatchQueue.main.async {
                UIView.makeToast(message: R.string.localizable.threeDSImportSaveFailed(url.lastPathComponent))
            }
            completion?()
        }
    }
    
    static func handlePSPGameSave(url: URL, completion: (()->Void)?) {
        if let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) {
            var isSaveExist = false
            for entry in archive {
                if entry.type == .file {
                    let realPath = entry.path.components(separatedBy: "/")[1...].reduce("") { $0 + "/" + $1 }
                    let savePath = R.Path.PSPSave.appendingPathComponent(realPath)
                    if FileManager.default.fileExists(atPath: savePath) {
                        isSaveExist = true
                        break
                    }
                }
            }
            
            func extractSaveFiles(archive: ZIPFoundation.Archive) {
                for entry in archive {
                    if entry.type == .file {
                        let realPath = entry.path.components(separatedBy: "/")[1...].reduce("") { $0 + "/" + $1 }
                        let savePath = R.Path.PSPSave.appendingPathComponent(realPath)
                        if FileManager.default.fileExists(atPath: savePath) {
                            try? FileManager.default.removeItem(atPath: savePath)
                        }
                        let _ = try? archive.extract(entry, to: URL(fileURLWithPath: savePath))
                    }
                }
            }
            
            if isSaveExist {
                //询问是否覆盖
                DispatchQueue.main.async {
                    UIView.hideLoading()
                    UIView.makeAlert(title: R.string.localizable.gameSaveAlreadyExistTitle(),
                                     detail: R.string.localizable.filesImporterErrorSaveAlreadyExist(url.lastPathComponent),
                                     confirmTitle: R.string.localizable.confirmTitle(),
                                     enableForceHide: false,
                                     confirmAction: {
                        if let newArchive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) {
                            extractSaveFiles(archive: newArchive)
                            UIView.makeToast(message: R.string.localizable.importGameSaveSuccessTitle(), identifier: "importGameSaveSuccessTitle")
                        } else {
                            UIView.makeToast(message: R.string.localizable.threeDSImportSaveFailed(url.lastPathComponent))
                        }
                    }, hideAction: { _ in
                        completion?()
                    })
                }
            } else {
                //直接解压
                extractSaveFiles(archive: archive)
                DispatchQueue.main.async {
                    UIView.makeToast(message: R.string.localizable.importGameSaveSuccessTitle(), identifier: "importGameSaveSuccessTitle")
                }
                completion?()
            }
        } else {
            DispatchQueue.main.async {
                UIView.makeToast(message: R.string.localizable.threeDSImportSaveFailed(url.lastPathComponent))
            }
            completion?()
        }
    }
    
    static func handlePSPPBPGame(url: URL) -> URL? {
        guard url.pathExtension.lowercased() == "zip" else { return url }
        if let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) {
            var isPSPPSPGame = false
            for entry in archive {
                if entry.path.lastPathComponent.uppercased() == "EBOOT.PBP" {
                    isPSPPSPGame = true
                    break
                }
            }
            
            if isPSPPSPGame {
                if let game = LibretroCore.installPSPGame(withZipPath: url.path, destDir: R.Path.PSPGame) {
                    setPSPImportGameInfo(game, for: game.gamePath)
                    return URL(fileURLWithPath: game.gamePath)
                }
            }

        }
        return nil
    }
    
    static func isPSPPBPGame(url: URL) -> Bool {
        return url.path.contains("PPSSPP/PSP/GAME")
    }
    
    static func handleM3uFiles(urls: [URL], multiFileItems: [MultiFileRom]) -> (result: [URL], errors: [ImportError], m3uItems: [MultiFileRom], multiFileItems: [MultiFileRom]) {
        var resultUrls = [URL]()
        var resultM3uItems = [MultiFileRom]()
        var resultErrors = [ImportError]()
        
        var excludeUrls = [URL]()
        var excludeMultiFiles = [MultiFileRom]()
        for url in urls {
            if url.pathExtension.lowercased() == "m3u" {
                if let content = try? String(contentsOf: url) {
                    var isBadM3u = false
                    var missFileName = ""
                    var m3uFiles = [URL]()
                    let fileNames = playlistEntries(in: content)
                    guard fileNames.count > 0 else {
                        resultErrors.append(.badCopy(fileName: url.lastPathComponent))
                        continue
                    }
                    for fileName in fileNames {
                        // Read each playlist entry and require the referenced file to be in this import batch.
                        if !fileName.isEmpty {
                            if let fileUrl = urls.first(where: { $0.lastPathComponent == fileName}) {
                                let playlistExt = fileUrl.pathExtension.lowercased()
                                if playlistExt == "cue" || playlistExt == "gdi" {
                                    // Attach cue/gdi companion tracks so they are not imported as separate games.
                                    if let companion = multiFileItems.first(where: { $0.url.lastPathComponent == fileName }) {
                                        excludeMultiFiles.append(companion)
                                        excludeUrls.append(companion.url)
                                        m3uFiles.append(companion.url)
                                        m3uFiles.append(contentsOf: companion.files)
                                    } else {
                                        isBadM3u = true
                                        missFileName = fileName
                                    }
                                } else {
                                    excludeUrls.append(fileUrl)
                                    m3uFiles.append(fileUrl)
                                }

                            } else {
                                isBadM3u = true
                                missFileName = fileName
                                break
                            }
                        }
                    }
                    if isBadM3u {
                        excludeUrls.append(url)
                        for fileName in fileNames {
                            if fileName.pathExtension.lowercased() == "cue" || fileName.pathExtension.lowercased() == "gdi" {
                                excludeMultiFiles.append(contentsOf: multiFileItems.filter({ $0.url.lastPathComponent == fileName }))
                            } else {
                                excludeUrls.append(contentsOf: urls.filter({ $0.lastPathComponent == fileName }))
                            }
                        }
                        resultErrors.append(.missingFile(errorFileName: url.lastPathComponent, missingFileName: missFileName))
                    } else {
                        resultUrls.append(url)
                        resultM3uItems.append(MultiFileRom(url: url, files: m3uFiles))
                    }
                } else {
                    resultErrors.append(.badFile(fileName: url.lastPathComponent))
                }
            } else {
                resultUrls.append(url)
            }
        }
        
        resultUrls.removeAll(where: { excludeUrls.contains([$0]) })
        
        let resultCueItems = multiFileItems.filter { originCue in
            if excludeMultiFiles.contains(where: { $0.url == originCue.url }) {
                return false
            }
            return true
        }
        
        return (resultUrls, resultErrors, resultM3uItems, resultCueItems)
    }
    
    static func playlistEntries(in content: String) -> [String] {
        content.components(separatedBy: .newlines).compactMap { line in
            let name = line.trimmingCharacters(in: .whitespaces)
            return name.isEmpty || name.hasPrefix("#") ? nil : name
        }
    }

    fileprivate static func extractCueFilenames(from cueContent: String) -> [String] {
        let pattern = #"FILE\s+(?:"([^"]+)"|'([^']+)'|(\S+))"#
        let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        let nsString = cueContent as NSString
        let matches = regex.matches(in: cueContent, options: [], range: NSRange(location: 0, length: nsString.length))
        return matches.compactMap { match in
            for group in 1...3 {
                let range = match.range(at: group)
                if range.location != NSNotFound {
                    return nsString.substring(with: range)
                }
            }
            return nil
        }
    }
    
    fileprivate static func extractGdiFilenames(from content: String) -> [String] {
        var filenames: [String] = []
        
        // 使用 .newlines 字符集来处理不同系统的换行符（\n, \r\n, \r）
        let lines = content.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        
        // GDI 文件格式：
        // 第一行：轨道总数
        // 后续行：轨道编号 LBA 类型 扇区大小 文件名 偏移量
        // 例如：1 0 4 2352 track01.bin 0
        
        guard lines.count > 1 else {
            return filenames
        }
        
        // 跳过第一行（文件总数）
        for line in lines.dropFirst() {
            // 检查行是否为空或者是注释
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            
            if let quoted = extractQuotedFilename(from: line) {
                filenames.append(quoted)
                continue
            }
            
            let components = line.split(separator: " ", omittingEmptySubsequences: true)
            
            // GDI 标准格式应该有 6 个字段
            // 如果少于 5 个字段，说明格式可能有问题
            if components.count >= 5 {
                // 文件名在倒数第二列（第5列，索引为4）
                let filename = String(components[components.count - 2])
                
                if !filename.isEmpty {
                    filenames.append(filename)
                }
            }
        }
        
        return filenames
    }
    
    fileprivate static func extractQuotedFilename(from line: String) -> String? {
        let pattern = #""([^"]+)"|'([^']+)'"#
        let regex = try! NSRegularExpression(pattern: pattern, options: [])
        let nsString = line as NSString
        guard let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsString.length)) else {
            return nil
        }
        for group in 1...2 {
            let range = match.range(at: group)
            if range.location != NSNotFound {
                let name = nsString.substring(with: range)
                return name.isEmpty ? nil : name
            }
        }
        return nil
    }
    
    static func handleMultiFiles(urls: [URL]) -> (results: [URL], errors: [ImportError], cueItems: [MultiFileRom]) {
        var results = [URL]()
        var excludes = [URL]()
        var errors = [ImportError]()
        var cueItems = [MultiFileRom]()
        for url in urls {
            if url.pathExtension.lowercased() == "cue" || url.pathExtension.lowercased() == "gdi" {
                if let content = try? String(contentsOf: url) {
                    let isCue = url.pathExtension.lowercased() == "cue"
                    var isBadFile = false
                    var missFileName = ""
                    var multiFiles = [URL]()
                    let fileNames = isCue ? extractCueFilenames(from: content) : extractGdiFilenames(from: content)
                    guard fileNames.count > 0 else {
                        errors.append(.badMultiFile(fileName: url.lastPathComponent))
                        continue
                    }
                    for fileName in fileNames {
                        //读取每一个文件
                        if !fileName.isEmpty {
                            //查询这个文件是否存在
                            if let fileUrl = urls.first(where: { $0.lastPathComponent == fileName}) {
                                //文件存在 则将这个文件排除，不再需要导入
                                excludes.append(fileUrl)
                                multiFiles.append(fileUrl)
                            } else {
                                //文件不存在 说明这个多文件格式不合法，文件有缺失 则不导入这个文件，并且将其他文件也一并排除
                                isBadFile = true
                                missFileName = fileName
                                break
                            }
                        }
                    }
                    if isBadFile {
                        //排除错误文件
                        excludes.append(url)
                        for fileName in fileNames {
                            excludes.append(contentsOf: urls.filter({ $0.lastPathComponent == fileName }))
                        }
                        errors.append(.missingFile(errorFileName: url.lastPathComponent, missingFileName: missFileName))
                    } else {
                        //cue文件合法
                        results.append(url)
                        cueItems.append(MultiFileRom(url: url, files: multiFiles))
                    }
                } else {
                    //无法读取cue文件
                    errors.append(.badMultiFile(fileName: url.lastPathComponent))
                }
            } else {
                results.append(url)
            }
        }
        
        //排除files
        results.removeAll(where: { excludes.contains([$0]) })
        
        return (results, errors, cueItems)
    }
    
    private static func isNGage20PackageURL(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "n-gage"
    }
    
    private static func nGage20StagedPackages() -> [URL] {
        let dir = URL(fileURLWithPath: R.Path.EKA2L1DriveENGage)
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter { $0.pathExtension.lowercased() == "n-gage" }
    }
    
    /// N-Gage 2.0 packages are staged for the in-OS installer; no Realm row.
    private static func importNGage20Packages(_ urls: [URL], completion: @escaping () -> Void) {
        var remaining = urls
        func next() {
            guard let url = remaining.first else {
                completion()
                return
            }
            remaining.removeFirst()
            importOneNGage20Package(url, completion: next)
        }
        next()
    }
    
    private static func importOneNGage20Package(_ url: URL, completion: @escaping () -> Void) {
        let stageAndNotify = {
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try stageNGage20Package(url)
                    DispatchQueue.main.async {
                        UIView.makeAlert(title: R.string.localizable.nGage2Install(),
                                         detail: R.string.localizable.nGagePackageReady(),
                                         cancelTitle: R.string.localizable.gotIt(),
                                         enableForceHide: false,
                                         cancelAction: completion)
                    }
                } catch {
                    DispatchQueue.main.async {
                        UIView.makeToast(message: R.string.localizable.importErrorTitle())
                        completion()
                    }
                }
            }
        }
        if nGage20StagedPackages().isEmpty {
            stageAndNotify()
            return
        }
        UIView.makeAlert(title: R.string.localizable.nGage2Install(),
                         detail: R.string.localizable.nGagePendingInstallOverwrite(),
                         confirmTitle: R.string.localizable.confirmTitle(),
                         enableForceHide: false,
                         cancelAction: completion,
                         confirmAction: stageAndNotify)
    }
    
    private static func stageNGage20Package(_ url: URL) throws {
        let dir = URL(fileURLWithPath: R.Path.EKA2L1DriveENGage)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for old in nGage20StagedPackages() {
            try? FileManager.safeRemoveItem(at: old)
        }
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try FileManager.safeCopyItem(at: url, to: dest, shouldReplace: true)
    }
    
    private static func isSymbianPackageExtension(_ ext: String) -> Bool {
        ext == "sis" || ext == "sisx"
    }
    
    private static func isSymbianImportURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if isSymbianPackageExtension(ext) {
            return true
        }
        guard ["zip", "7z", "rar"].contains(ext) else { return false }
        if MAMEKit.isSupportTitle(fileName: url.lastPathComponent.deletingPathExtension) {
            return false
        }
        return isNGage10Archive(url)
    }
    
    private static func isNGage10Archive(_ url: URL) -> Bool {
        nGageDumpInfo(from: archiveEntryPaths(url)) != nil
    }
    
    private struct NGageDumpInfo {
        /// Path from archive extract root to the folder that contains `system/apps`. Empty if that folder is the archive root.
        let dumpRootRelative: String
        let gameFolder: String
    }
    
    /// N-Gage 1.0 card dumps register as `system/apps/<GameName>/<GameName>.aif` (case-insensitive). An extra wrapper folder is allowed.
    private static func nGageDumpInfo(from entries: [String]) -> NGageDumpInfo? {
        for entry in entries {
            let parts = entry.replacingOccurrences(of: "\\", with: "/")
                .split(separator: "/")
                .map(String.init)
                .filter { !$0.isEmpty && $0 != "." }
            guard let systemIdx = parts.firstIndex(where: { $0.lowercased() == "system" }) else { continue }
            let after = Array(parts[(systemIdx + 1)...])
            guard after.count >= 3, after[0].lowercased() == "apps" else { continue }
            let folder = after[1]
            let file = after[2]
            guard file.lowercased() == folder.lowercased() + ".aif" else { continue }
            let prefix = parts[..<systemIdx].joined(separator: "/")
            return NGageDumpInfo(dumpRootRelative: prefix, gameFolder: folder)
        }
        return nil
    }
    
    private static func archiveEntryPaths(_ url: URL) -> [String] {
        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            guard let archive = try? ZIPFoundation.Archive(url: url, accessMode: .read, pathEncoding: nil) else { return [] }
            return archive.compactMap { $0.type == .file ? $0.path : nil }
        }
        if ext == "7z" {
            do {
                let decoder = try Decoder(stream: InStream(path: Path(url.path)), fileType: .sevenZ)
                _ = try decoder.open()
                let count = try decoder.count()
                var paths: [String] = []
                paths.reserveCapacity(Int(count))
                for index in 0..<count {
                    let item = try decoder.item(at: index)
                    if item.isDir { continue }
                    paths.append(try item.path().description)
                }
                return paths
            } catch {
                return []
            }
        }
        if ext == "rar" {
            do {
                let archive = try Unrar.Archive(fileURL: url)
                return try archive.entries().compactMap { $0.directory ? nil : $0.fileName }
            } catch {
                return []
            }
        }
        return []
    }
    
    private static func extractArchive(_ url: URL, to dest: URL) -> Bool {
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            return SSZipArchive.unzipFile(atPath: url.path, toDestination: dest.path)
        }
        if ext == "7z" {
            do {
                let decoder = try Decoder(stream: InStream(path: Path(url.path)), fileType: .sevenZ)
                _ = try decoder.open()
                return try decoder.extract(to: Path(dest.path), itemsFullPath: true)
            } catch {
                Log.debug("Failed to extract N-Gage 7z: \(error)")
                return false
            }
        }
        if ext == "rar" {
            do {
                let archive = try Unrar.Archive(fileURL: url)
                for entry in try archive.entries() {
                    if entry.directory { continue }
                    let relative = entry.fileName.replacingOccurrences(of: "\\", with: "/")
                    let fileURL = dest.appendingPathComponent(relative)
                    try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let data = try archive.extract(entry)
                    try data.write(to: fileURL)
                }
                return true
            } catch {
                Log.debug("Failed to extract N-Gage rar: \(error)")
                return false
            }
        }
        return false
    }
    
    /// Unique E: prefixes `system/<dir>/<name>` (e.g. `system/apps/6rbc`, `system/libs/foo.dll`).
    private static func collectNGageInstalledFiles(dumpRoot: URL) -> [String] {
        var prefixes = Set<String>()
        let root = dumpRoot.resolvingSymlinksInPath()
        if let enumerator = FileManager.default.enumerator(at: root,
                                                           includingPropertiesForKeys: [.isRegularFileKey],
                                                           options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                let isFile = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isFile else { continue }
                if let relative = nGageEDriveRelativePath(of: fileURL, dumpRoot: root) {
                    prefixes.insert(relative)
                }
            }
        }
        return prefixes.sorted()
    }
    
    /// E: relative prefix `system/<first>/<second>`. Drops extract-root / `/private/var` prefixes.
    private static func nGageEDriveRelativePath(of fileURL: URL, dumpRoot: URL) -> String? {
        let rootPath = dumpRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let filePath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        var relative = filePath
        if filePath.hasPrefix(rootPath) {
            relative = String(filePath.dropFirst(rootPath.count))
        }
        return nGageEDriveRelativePath(relative)
    }
    
    private static func nGageEDriveRelativePath(_ path: String) -> String? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        guard let range = normalized.range(of: "system/") else { return nil }
        let parts = String(normalized[range.lowerBound...]).split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "system" else { return nil }
        return "\(parts[0])/\(parts[1])/\(parts[2])"
    }
    
    private static func installSymbianGameSync(_ path: String) -> (LibretroSymbianGameInstallResult, LibretroSymbianGame?) {
        let lock = DispatchSemaphore(value: 0)
        var mapped = LibretroSymbianGameInstallResult.unknown
        var installed: LibretroSymbianGame?
        LibretroCore.installSymbianGame(path) { result, game in
            mapped = result
            installed = game
            lock.signal()
        }
        lock.wait()
        return (mapped, installed)
    }
    
    private static func importSymbianGame(url: URL, completion: ((_ gameId: String?, _ gameName: String?, _ error: ImportError?)->Void)?) {
        let originalName = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        var installPath = url.path
        var ngageFiles: [String] = []
        var tempRoot: URL?
        var isNGageArchive = false
        
        if ["zip", "7z", "rar"].contains(ext) {
            isNGageArchive = true
            let entries = archiveEntryPaths(url)
            guard let info = nGageDumpInfo(from: entries) else {
                completion?(nil, nil, .badFile(fileName: originalName))
                return
            }
            let temp = URL(fileURLWithPath: R.Path.Temp.appendingPathComponent("NGageImport-\(UUID().uuidString)"))
            tempRoot = temp
            guard extractArchive(url, to: temp) else {
                try? FileManager.default.removeItem(at: temp)
                completion?(nil, nil, .badFile(fileName: originalName))
                return
            }
            let dumpRoot = info.dumpRootRelative.isEmpty ? temp : temp.appendingPathComponent(info.dumpRootRelative)
            guard FileManager.default.fileExists(atPath: dumpRoot.path) else {
                try? FileManager.default.removeItem(at: temp)
                completion?(nil, nil, .badFile(fileName: originalName))
                return
            }
            ngageFiles = collectNGageInstalledFiles(dumpRoot: dumpRoot)
            installPath = dumpRoot.path
        }
        defer {
            if let tempRoot {
                try? FileManager.default.removeItem(at: tempRoot)
            }
        }
        
        let (result, installed) = installSymbianGameSync(installPath)
        guard result == .OK, let installed else {
            Log.debug("Symbian game install failed result:\(result.rawValue) \(originalName)")
            if result == .alreadyExist {
                completion?(nil, nil, .fileExist(fileName: originalName))
            } else {
                completion?(nil, nil, .badFile(fileName: originalName))
            }
            return
        }
        
        let uidString = installed.uidString
        guard tryBeginProcessing(uidString) else {
            completion?(nil, nil, .fileExist(fileName: originalName))
            return
        }
        
        let realm = Database.realm
        if let game = realm.object(ofType: Game.self, forPrimaryKey: uidString) {
            if game.isDeleted {
                do {
                    try realm.write { game.isDeleted = false }
                    if let device = installed.compatibleDevice {
                        game.updateSymbianGame(device: device,
                                               changeSkin: SymbianOS.getOS(by: device).rawValue > SymbianOS.S60v3.rawValue)
                    }
                    completion?(game.id, game.displayName, nil)
                } catch {
                    completion?(nil, nil, .writeDatabase(fileName: originalName))
                }
            } else {
                completion?(nil, nil, .fileExist(fileName: originalName))
            }
            return
        }
        
        let game = Game()
        game.id = uidString
        let caption = [installed.longCaption, installed.shortCaption]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        game.name = caption ?? originalName
        game.fileExtension = isNGageArchive ? "nge" : ext
        game.importDate = Date()
        game.gameType = .symbian
        
        let installedIcon = installed.icon?.jpegData(compressionQuality: 0.7)
        if let iconData = installedIcon {
            game.gameCover = CreamAsset.create(objectID: game.id, propName: "gameCover", data: iconData)
        }
        
        var extras: [String: Any] = [:]
        if !ngageFiles.isEmpty {
            extras[ExtraKey.ngageFiles.rawValue] = ngageFiles
        }
        let packages: [[String: Any]] = installed.packages.map { package in
            ["uid": package.uid, "index": package.index]
        }
        if !packages.isEmpty {
            extras[ExtraKey.symbianPackages.rawValue] = packages
        } else if ngageFiles.isEmpty {
            extras[ExtraKey.symbianPackages.rawValue] = [["uid": installed.uid, "index": 0]]
        }
        if let device = installed.compatibleDevice {
            extras[ExtraKey.symbianFirmwareCode.rawValue] = device.firmwareCode
            extras[ExtraKey.symbianFirmwareModel.rawValue] = device.model
            extras[ExtraKey.symbianOSVer.rawValue] = SymbianOS.getOS(by: device).rawValue
        }
        if !extras.isEmpty {
            game.extras = extras.jsonData()
        }
        
        do {
            try realm.write { realm.add(game) }
            if let device = installed.compatibleDevice {
                game.updateSymbianGame(device: device,
                                       changeSkin: SymbianOS.getOS(by: device).rawValue > SymbianOS.S60v3.rawValue)
            }
            // Only this import may replace the original application icon with verified artwork.
            var match = OnlineCoverManager.CoverMatch(game: game)
            if game.gameCover != nil { match.installedIcon = installedIcon }
            OnlineCoverManager.shared.addCoverMatch(match)
            completion?(game.id, game.displayName, nil)
        } catch {
            Log.debug("Failed to insert Symbian game into database:\(error)")
            completion?(nil, nil, .writeDatabase(fileName: originalName))
        }
    }
    
#if !SIMULATOR
    private static func isPSVPackageURL(_ url: URL) -> Bool {
        ["vpk", "pkg", "vci"].contains(url.pathExtension.lowercased())
    }
    
    private enum PSVLicenseAnswer {
        case zrif(String)
        case installed
        case cancelled
        case failed(String)
    }
    
    /// Reference so the prompt closures stay Sendable. `DispatchQueue.async` rejects a captured `var`.
    private final class PSVLicenseBox {
        var answer = PSVLicenseAnswer.cancelled
    }
    
    private static func psvNeedsLicense(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("needs its license") || lower.contains("zrif") || lower.contains("work.bin")
    }
    
    /// Asks on the main thread. Call from a background queue.
    private static func askPSVLicense(sourceName: String) -> PSVLicenseAnswer {
        let semaphore = DispatchSemaphore(value: 0)
        let box = PSVLicenseBox()
        DispatchQueue.main.async {
            UIView.hideLoading()
            ChevronSheetView.show(icon: .symbolImage(R.image.key_iconSymbols()),
                                  title: R.string.localizable.psvEncryptionTitle(),
                                  detail: R.string.localizable.psvEncryptionDesc(sourceName),
                                  stringOptions: [
                                    R.string.localizable.psvEnterZRIF(),
                                    R.string.localizable.psvUploadLicense()
                                  ]) { index in
                guard let index else {
                    semaphore.signal()
                    return
                }
                if index == 0 {
                    LimitedTextInputView.show(icon: .symbolImage(R.image.key_iconSymbols()),
                                              title: "zRIF",
                                              detail: R.string.localizable.psvzrifDetail(),
                                              limitedType: .normal(maxTextSize: 512),
                                              confirmAction: { result in
                        if let text = result as? String, !text.trimmed.isEmpty {
                            box.answer = .zrif(text.trimmed)
                        }
                        semaphore.signal()
                    }, cancelAction: {
                        semaphore.signal()
                    })
                } else {
                    if let rif = UTType(filenameExtension: "rif"), let bin = UTType(filenameExtension: "bin") {
                        FilesImporter.shared.presentImportController(supportedTypes: [rif, bin],
                                                                     allowsMultipleSelection: false,
                                                                     manualHandle: { urls in
                            guard let url = urls.first else {
                                semaphore.signal()
                                return
                            }
                            DispatchQueue.global(qos: .userInitiated).async {
                                do {
                                    try PSVEmulatorBridge.installLicense(at: url)
                                    box.answer = .installed
                                } catch {
                                    box.answer = .failed(error.localizedDescription)
                                }
                                semaphore.signal()
                            }
                        }, cancelHandle: {
                            semaphore.signal()
                        }, in: nil)
                    } else {
                        semaphore.signal()
                    }
                }
            }
        }
        semaphore.wait()
        return box.answer
    }
    
    private static func installPSVFile(at url: URL, zrif: String?) -> Result<[PSVInstalledApp], Error> {
        do {
            return .success(try PSVEmulatorBridge.installFile(at: url, zrif: zrif))
        } catch {
            return .failure(error)
        }
    }
    
    private static func showImportLoading() {
        DispatchQueue.main.async {
            UIView.makeLoading()
        }
    }
    
    private static func importPSVGame(url: URL, completion: ((_ gameId: String?, _ gameName: String?, _ error: ImportError?) -> Void)?) {
        let outcome = importPSVContents(url: url,
                                        sourceName: url.deletingPathExtension().lastPathComponent,
                                        fileExtension: url.pathExtension,
                                        replaceGameID: nil,
                                        removePackage: false)
        completion?(outcome.id, outcome.name, outcome.error)
    }
    
    /// Installs a package that was copied in as a zip, then records the Vita title on that library row.
    static func installSelectedPSV(games: [Game]) {
        let items = games.map { (id: $0.id, path: $0.romUrl.path, name: $0.name, ext: $0.fileExtension) }
        UIView.makeLoading()
        DispatchQueue.global(qos: .userInitiated).async {
            var errors: [ImportError] = []
            for item in items {
                let outcome = importPSVContents(url: URL(fileURLWithPath: item.path),
                                                sourceName: item.name,
                                                fileExtension: item.ext,
                                                replaceGameID: item.id,
                                                removePackage: true)
                if let error = outcome.error {
                    errors.append(error)
                }
            }
            let message = errors.isEmpty ? nil : String.errorMessage(from: errors)
            DispatchQueue.main.async {
                UIView.hideLoading()
                if let message {
                    UIView.makeToast(message: message)
                }
                NotificationCenter.default.post(name: R.NotificationName.PlatformSelectionChange, object: nil)
            }
        }
    }
    
    private static func importPSVContents(url: URL,
                                          sourceName: String,
                                          fileExtension: String,
                                          replaceGameID: String?,
                                          removePackage: Bool) -> (id: String?, name: String?, error: ImportError?) {
#if !SIMULATOR
        let package = PSVPackage(url: url)
        let installedTitles = PSVTitle.live(in: Database.realm)
        for (id, kind) in package.supplements where !package.bases.contains(id) {
            let owner = installedTitles.first { $0.id == id || (kind == .dlc && $0.addcont == id) }
            guard let owner, owner.isPresent else {
                if replaceGameID != nil { revertPSVPlaceholder(replaceGameID) }
                return (nil, nil, .badFile(fileName: FolderROM.Failure.missingBase.localizedDescription))
            }
        }
        var zrif: String? = nil
        if url.pathExtension.lowercased() == "pkg", !PSVEmulatorBridge.packageHasLicense(at: url) {
            switch askPSVLicense(sourceName: sourceName) {
            case .cancelled:
                if replaceGameID != nil { revertPSVPlaceholder(replaceGameID) }
                return (nil, nil, nil)
            case .failed(let message):
                if replaceGameID != nil { revertPSVPlaceholder(replaceGameID) }
                return (nil, nil, .badFile(fileName: message))
            case .zrif(let key):
                zrif = key
                showImportLoading()
            case .installed:
                showImportLoading()
            }
        }
        var installed = installPSVFile(at: url, zrif: zrif)
        if case .failure(let error) = installed, zrif == nil, psvNeedsLicense(error.localizedDescription) {
            switch askPSVLicense(sourceName: sourceName) {
            case .cancelled:
                if replaceGameID != nil { revertPSVPlaceholder(replaceGameID) }
                return (nil, nil, nil)
            case .failed(let message):
                if replaceGameID != nil { revertPSVPlaceholder(replaceGameID) }
                return (nil, nil, .badFile(fileName: message))
            case .zrif(let key):
                showImportLoading()
                installed = installPSVFile(at: url, zrif: key)
            case .installed:
                showImportLoading()
                installed = installPSVFile(at: url, zrif: nil)
            }
        }
        switch installed {
        case .failure(let error):
            if replaceGameID != nil { revertPSVPlaceholder(replaceGameID) }
            return (nil, nil, .badFile(fileName: error.localizedDescription))
        case .success(let apps):
            let playable = apps.filter { PSVTitle.validID($0.titleID) }
            let supplement = package.kind
            let installedIDs = package.ids.union(playable.map(\.titleID))
            defer { PSVTitle.didInstall(installedIDs) }
            guard !playable.isEmpty && supplement == nil else {
                // A patch or add-on installs into ux0 and does not create a library game.
                if let supplement {
                    discardPSVPlaceholder(replaceGameID)
                    if removePackage {
                        try? FileManager.safeRemoveItem(at: url)
                    }
                    let message = supplement == .update
                        ? R.string.localizable.psvUpdateInstallSuccess()
                        : R.string.localizable.psvdlcInstallSuccess()
                    let toastID = supplement == .update ? "psvUpdateInstallSuccess" : "psvDLCInstallSuccess"
                    DispatchQueue.main.async {
                        UIView.makeToast(message: message, identifier: toastID)
                    }
                    return (nil, nil, nil)
                }
                if replaceGameID != nil { revertPSVPlaceholder(replaceGameID) }
                return (nil, nil, .badFile(fileName: sourceName))
            }
            let stored = storePSVApps(playable,
                                      sourceName: sourceName,
                                      fileExtension: fileExtension,
                                      replaceGameID: replaceGameID)
            let alreadyInstalled: Bool
            if case .fileExist = stored.error {
                alreadyInstalled = true
            } else {
                alreadyInstalled = false
            }
            if removePackage, stored.error == nil || alreadyInstalled {
                try? FileManager.safeRemoveItem(at: url)
            }
            return stored
        }
#else
        return (nil, nil, ImportError.noPermission(fileUrl: url))
#endif
    }
    
    /// Update (`gp` / content type 0x15) or DLC (content type 0x16 / addcont). Nil when this file is a game.
    private enum PSVSupplement {
        case update
        case dlc
    }

    /// Standalone add-ons may produce no new app row. A mixed archive can contain several title IDs.
    private struct PSVPackage {
        var ids = Set<String>()
        var bases = Set<String>()
        var supplements = [String: PSVSupplement]()
        var kind: PSVSupplement? { bases.isEmpty ? supplements.values.first : nil }

        init(url: URL) {
            if url.pathExtension.lowercased() == "pkg" {
                guard let handle = try? FileHandle(forReadingFrom: url) else { return }
                defer { try? handle.close() }
                // CONTENT_ID starts at 0x30, with the title ID seven bytes in.
                guard let data = try? handle.read(upToCount: 64), data.count == 64,
                      let id = String(data: data[55..<64], encoding: .ascii), PSVTitle.validID(id) else { return }
                ids.insert(id)
                if let kind = FilesImporter.psvPkgSupplementKind(at: url) { supplements[id] = kind }
                else { bases.insert(id) }
                return
            }
            guard let archive = ZIPFoundation.Archive(url: url, accessMode: .read) else { return }
            for entry in archive where entry.path.lowercased().hasSuffix("sce_sys/param.sfo") && entry.uncompressedSize < 1_048_576 {
                var data = Data()
                do {
                    _ = try archive.extract(entry) { data.append($0) }
                } catch { continue }
                guard let id = PSVEmulatorBridge.sfoValue("TITLE_ID", in: data), PSVTitle.validID(id) else { continue }
                ids.insert(id)
                switch PSVEmulatorBridge.sfoValue("CATEGORY", in: data) {
                case "gp": supplements[id] = .update
                case "ac": supplements[id] = .dlc
                default: bases.insert(id)
                }
            }
        }
    }

    /// PKG info table is big-endian. Content type 0x16 is DLC; 0x15 with CATEGORY `gp` is an update.
    private static func psvPkgSupplementKind(at url: URL) -> PSVSupplement? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        func bigEndian32(_ data: Data, _ offset: Int) -> UInt32? {
            guard offset >= 0, data.count >= offset + 4 else { return nil }
            return data.subdata(in: offset..<(offset + 4)).withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) }
        }
        guard let header = try? handle.read(upToCount: 16),
              bigEndian32(header, 0) == 0x7F504B47,
              let infoOffset = bigEndian32(header, 8),
              let infoCount = bigEndian32(header, 12) else { return nil }
        var cursor = Int(infoOffset)
        var contentType: UInt32 = 0
        var sfoOffset = 0
        var sfoSize = 0
        for _ in 0..<min(Int(infoCount), 64) {
            try? handle.seek(toOffset: UInt64(cursor))
            guard let block = try? handle.read(upToCount: 16),
                  let type = bigEndian32(block, 0),
                  let size = bigEndian32(block, 4) else { break }
            if type == 2, let value = bigEndian32(block, 8) {
                contentType = value
            } else if type == 14, let offset = bigEndian32(block, 8), let length = bigEndian32(block, 12) {
                sfoOffset = Int(offset)
                sfoSize = Int(length)
            }
            cursor += 8 + Int(size)
        }
        if contentType == 0x16 {
            return .dlc
        }
        guard contentType == 0x15, sfoSize > 0, sfoSize < 1_048_576 else { return nil }
        try? handle.seek(toOffset: UInt64(sfoOffset))
        guard let sfo = try? handle.read(upToCount: sfoSize), PSVEmulatorBridge.sfoValue("CATEGORY", in: sfo)?.hasPrefix("gp") == true else { return nil }
        return .update
    }

    /// The imported file was only a patch or add-on, so the placeholder row is not a game.
    private static func discardPSVPlaceholder(_ gameID: String?) {
        guard let gameID, let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameID) else { return }
        Game.change { _ in
            game.isDeleted = true
        }
    }

    private static func revertPSVPlaceholder(_ gameID: String?) {
        guard let gameID, let game = Database.realm.object(ofType: Game.self, forPrimaryKey: gameID) else { return }
        Game.change { _ in
            game.gameType = .unknown
        }
    }
    
    static func registerPSVFolders(_ apps: [PSVInstalledApp]) throws {
        let realm = Database.realm
        var added = [Game]()
        try realm.write {
            // ZIP imports can keep an archive hash as the primary key.
            let games = realm.objects(Game.self).where { !$0.isDeleted && $0.gameType == .psv }
            let existingIDs = Set(games.map { $0.psvTitleID })
            for app in apps where !existingIDs.contains(app.titleID) {
                if let existing = realm.object(ofType: Game.self, forPrimaryKey: app.titleID) {
                    guard existing.isDeleted, existing.gameType == .psv else { throw FolderROM.Failure.duplicate }
                    existing.isDeleted = false
                    existing.extras = psvExtras(existing: existing.extras, titleID: app.titleID)
                    if let icon = psvCover(objectID: existing.id, iconPath: app.iconPath) { existing.icon = icon }
                } else {
                    let game = makePSVGame(app, name: app.title.isEmpty ? app.titleID : app.title, fileExtension: "psv")
                    realm.add(game)
                    added.append(game)
                }
            }
        }
        PSVTitle.didInstall(Set(apps.map(\.titleID)))
        for game in added {
            OnlineCoverManager.shared.addCoverMatch(OnlineCoverManager.CoverMatch(game: game))
        }
    }

    private static func makePSVGame(_ app: PSVInstalledApp, name: String, fileExtension: String) -> Game {
        let game = Game()
        game.id = app.titleID
        game.importDate = Date()
        game.name = name
        game.fileExtension = fileExtension
        game.gameType = .psv
        game.extras = psvExtras(existing: nil, titleID: app.titleID)
        FilesSyncPolicy.applyDefaultROMSyncFlag(to: game)
        game.icon = psvCover(objectID: app.titleID, iconPath: app.iconPath)
        return game
    }

    private static func storePSVApps(_ apps: [PSVInstalledApp],
                                     sourceName: String,
                                     fileExtension: String,
                                     replaceGameID: String?) -> (id: String?, name: String?, error: ImportError?) {
        let realm = Database.realm
        var firstID: String?
        var firstName: String?
        var duplicate: ImportError?
        for (index, app) in apps.enumerated() {
            let usePlaceholder = index == 0 ? replaceGameID : nil
            let linked = realm.objects(Game.self).where { !$0.isDeleted && $0.gameType == .psv }
                .first { $0.psvTitleID == app.titleID && $0.id != usePlaceholder }
            if let existing = linked ?? realm.object(ofType: Game.self, forPrimaryKey: app.titleID), existing.id != usePlaceholder {
                let icon = psvCover(objectID: existing.id, iconPath: app.iconPath)
                if existing.isDeleted {
                    do {
                        try realm.write {
                            existing.isDeleted = false
                            existing.extras = psvExtras(existing: existing.extras, titleID: app.titleID)
                            if let icon { existing.icon = icon }
                        }
                        if firstID == nil {
                            firstID = existing.id
                            firstName = existing.displayName
                        }
                    } catch {
                        return (nil, nil, .writeDatabase(fileName: sourceName))
                    }
                } else if firstID == nil {
                    duplicate = .fileExist(fileName: existing.displayName)
                }
                if let usePlaceholder, let placeholder = realm.object(ofType: Game.self, forPrimaryKey: usePlaceholder), placeholder.id != existing.id {
                    try? realm.write {
                        placeholder.isDeleted = true
                        placeholder.gameType = .psv
                        placeholder.extras = psvExtras(existing: placeholder.extras, titleID: app.titleID)
                    }
                }
                continue
            }
            let title = app.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = title.isEmpty ? sourceName : title
            let icon = psvCover(objectID: usePlaceholder ?? app.titleID, iconPath: app.iconPath)
            if let usePlaceholder, let placeholder = realm.object(ofType: Game.self, forPrimaryKey: usePlaceholder) {
                do {
                    try realm.write {
                        placeholder.name = name
                        placeholder.fileExtension = fileExtension
                        placeholder.gameType = .psv
                        placeholder.extras = psvExtras(existing: placeholder.extras, titleID: app.titleID)
                        if let icon { placeholder.icon = icon }
                    }
                } catch {
                    return (nil, nil, .writeDatabase(fileName: sourceName))
                }
                if firstID == nil {
                    firstID = placeholder.id
                    firstName = placeholder.displayName
                }
                continue
            }
            guard tryBeginProcessing(app.titleID) else {
                if firstID == nil { duplicate = .fileExist(fileName: sourceName) }
                continue
            }
            let game = makePSVGame(app, name: name, fileExtension: fileExtension)
            do {
                try realm.write { realm.add(game) }
            } catch {
                return (nil, nil, .writeDatabase(fileName: sourceName))
            }
            OnlineCoverManager.shared.addCoverMatch(OnlineCoverManager.CoverMatch(game: game))
            if firstID == nil {
                firstID = game.id
                firstName = game.displayName
            }
        }
        if firstID == nil {
            return (nil, nil, duplicate ?? .badFile(fileName: sourceName))
        }
        return (firstID, firstName, nil)
    }
    
    private static func psvExtras(existing: Data?, titleID: String) -> Data? {
        if let existing, let data = Game.updateExtra(extras: existing, key: ExtraKey.psvTitleID.rawValue, value: titleID) {
            return data
        }
        return [ExtraKey.psvTitleID.rawValue: titleID].jsonData()
    }
    
    private static func psvCover(objectID: String, iconPath: String?) -> CreamAsset? {
        guard let iconPath,
              let data = try? Data(contentsOf: URL(fileURLWithPath: iconPath)),
              let image = UIImage(data: data),
              let jpeg = image.jpegData(compressionQuality: 0.7) else { return nil }
        return CreamAsset.create(objectID: objectID, propName: "gameCover", data: jpeg)
    }
#endif
}

struct MultiFileRom {
    var url: URL
    var files: [URL]
}
