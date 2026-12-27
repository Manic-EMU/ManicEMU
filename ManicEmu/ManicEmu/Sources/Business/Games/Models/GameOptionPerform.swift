//
//  GameOptionPerform.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/8/3.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UniformTypeIdentifiers
import IceCream
import Kingfisher
import RealmSwift
#if os(iOS)
import Haptica
#endif
import ProHUD

/// Holds the next BIOS prompt until that import page finishes.
private final class WatchFirmwarePrompt {
    var run: (([String]) -> Void)?
}

extension GameOption {
    private func needsTrayDelay(_ game: Game) -> Bool {
        // Flycast HLE can shut down on an empty tray instead of opening the BIOS menu.
        game.gameType == .ps1 || (game.gameType == .dc &&
            FileManager.default.fileExists(atPath: R.Path.Flycast.appendingPathComponent("dc/dc_boot.bin")))
    }

    func performAction(with games: [Game],
                       in scene: UIWindowScene?,
                       performImmediately: Bool = false,
                       accessoryChange: (() -> Void)? = nil,
                       reloadAll: (() -> Void)? = nil) {
        guard let firstGame = games.first else { return }
        
        switch self {
        case .rename:
            GameInfoView.show(readyAction: .rename, game: firstGame)
            
        case .cover:
            GameCoverModifyView.show(game: firstGame)
            
        case .editLink:
            AddUrlGameView.show(game: firstGame)
            
        case .stateList:
            pauseEmulationIfNeed()
            SaveStateListView.show(game: firstGame, hideCompletion: { savestate in
                if let savestate {
                    if firstGame.isLibretroType {
                        PlayViewController.loadState(savestate)
                        UIView.hideAllAlert {
                            resumeEmulationIfNeed()
                        }
                    } else {
                        UIView.hideAllAlert {
                            PlayViewController.loadState(savestate)
                            resumeEmulationIfNeed()
                        }
                    }
                } else {
                    resumeEmulationIfNeed()
                }
            })

        case .skins:
            pauseEmulationIfNeed()
            SkinSettingsView.show(games: games, hideCompletion: {
                resumeEmulationIfNeed()
            })
            
        case .shareRom:
            ShareManager.shareFiles(games: games, shareFileType: .rom, in: scene)
            
        case .importSave:
            if firstGame.gameType == .psv {
                importPSVSave(firstGame, in: scene)
                return
            }
            if showSaveTipsIfNeed(games: games) {
                return
            }
            var types = UTType.gamesaveTypes
            if firstGame.gameType == .dos,
                let zip = UTType(filenameExtension: "zip") {
                types += [zip]
            }
            FilesImporter.shared.presentImportController(supportedTypes: types, allowsMultipleSelection: false, manualHandle: { urls in
                if var url = urls.first {
                    if firstGame.gameType == ._3ds || firstGame.gameType == .psp {
                        FilesImporter.importFiles(urls: [url], in: scene)
                    } else {
                        //try to fix j2meJS saves
                        if firstGame.gameType == .j2me,
                           firstGame.defaultCore == 0,
                           let fixedUrl = Database.fixJ2meJSSave(fileName: firstGame.fileName, url: url) {
                            url = fixedUrl
                        }
                        
                        func installSave() {
                            do {
                                try firstGame.installSave(from: url, replace: true)
                                UIView.makeToast(message: R.string.localizable.importGameSaveSuccessTitle())
                            } catch {
                                UIView.makeToast(message: error.localizedDescription)
                            }
                        }
                        if firstGame.isSaveExtsts {
                            UIView.makeAlert(title: R.string.localizable.gameSaveAlreadyExistTitle(),
                                             detail: ImportError.saveAlreadyExist(gameSaveUrl: url, game: firstGame).localizedDescription,
                                             confirmTitle: R.string.localizable.confirmTitle(),
                                             enableForceHide: false, confirmAction: installSave)
                        } else {
                            installSave()
                        }
                    }
                }
            }, in: scene)
            
        case .shareSave:
            if firstGame.gameType == .psv {
                sharePSVSave(firstGame, in: scene)
                return
            }
            if showSaveTipsIfNeed(games: games) {
                return
            }
            ShareManager.shareFiles(games: games, shareFileType: .save, in: scene)
            
        case .delete:
            if !performImmediately, games.count == 1, let folder = firstGame.folderROM, folder.parts.count > 1 {
                let addons = folder.parts.filter { $0.role != .base }
                let options = [R.string.localizable.gamesDelete()] + addons.map {
                    $0.role == .update ? R.string.localizable.removeGameUpdate() : R.string.localizable.removeGameDLC()
                }
                ChevronSheetView.show(title: firstGame.displayName, stringOptions: options) { index in
                    guard let index, !firstGame.isInvalidated, firstGame.folderROM == folder else { return }
                    if index == 0 {
                        GameOption.delete.performAction(with: games, in: scene, performImmediately: true)
                        return
                    }
                    UIView.makeAlert(title: options[index], detail: firstGame.displayName,
                                     confirmTitle: R.string.localizable.confirmDelte(), confirmAction: {
                        guard !firstGame.isInvalidated, firstGame.folderROM == folder else { return }
                        do {
                            try FolderROMImporter.remove(addons[index - 1].role, from: firstGame)
                            reloadAll?()
                        } catch {
                            UIView.makeToast(message: error.localizedDescription)
                        }
                    })
                }
                return
            }
            let onlyVMUHome = games.count == 1 && firstGame.isVMUHome
            UIView.makeAlert(title: onlyVMUHome ? firstGame.displayName : R.string.localizable.gamesDelete(),
                             detail: onlyVMUHome ? R.string.localizable.vmuRemoveHome() :
                                (games.contains(where: { $0.isFolderROM }) ? R.string.localizable.removeFolderROMDetail() :
                                    R.string.localizable.deleteGameAlertDetail()),
                             confirmTitle: R.string.localizable.confirmDelte(),
                             confirmAction: {
                let sisUninstallJobs: [(uid: Int, index: Int)] = games.flatMap { game -> [(uid: Int, index: Int)] in
                    guard game.gameType == .symbian, game.ngageRelativeFiles.isEmpty else { return [] }
                    return game.symbianInstallPackages
                }
                // Capture aliases before the core deletes param.sfo. Another edition can own the same DLC or save.
                let titles = games.compactMap { PSVTitle(game: $0) }
                let selected = Set(games.map(\.id))
                let retained: [PSVTitle] = titles.isEmpty ? [] : Database.realm.objects(Game.self).where {
                    !$0.isDeleted && $0.gameType == .psv
                }.compactMap { selected.contains($0.id) ? nil : PSVTitle(game: $0) }
                let keep = Set(retained.flatMap { $0.roots + [$0.save] })
                let removed = Set(titles.flatMap { $0.roots + [$0.save] }).subtracting(keep)
                let native = titles.filter { title in
                    !title.roots.contains(where: keep.contains) && !keep.contains(title.save) && title.hasBase
                }.map(\.id)
                let performDelete = {
                    let folders = games.compactMap { $0.folderROM }
                    let write: (Realm) throws -> Void = { realm in
                        for game in games {
#if os(iOS)
                            if game.isVMUHome {
                                VMUCards.removeHome(game, in: realm)
                                continue
                            }
#endif
                            // Evict Drive copies even if ROM sync was turned off and the cloud file was kept.
                            if !game.isFolderROM && game.gameType != .psv { FilesSyncManager.shared.noteGameROMRemoval(for: game) }
                            if game.gameType == .symbian {
                                // SIS packages were already uninstalled off the main thread.
                                if !game.ngageRelativeFiles.isEmpty {
                                    game.uninstallFromSymbianStorage()
                                }
                            } else if game.gameType == .psv {
                                // The installed app is removed from ux0 before this write.
                            } else if !game.isFolderROM, !game.isUrlGame, game.isRomExtsts {
                                if game.gameType == ._3ds, game.fileExtension.lowercased() == "app", let range = game.romUrl.path.range(of: "/content/") {
                                    let gamePath = String(game.romUrl.path[...range.lowerBound])
                                    try FileManager.safeRemoveItem(at: URL(fileURLWithPath: gamePath))
                                    SyncManager.delete(localFilePath: gamePath)
                                    // Remove DLC and update titles.
                                    let updatePath = gamePath.replacingOccurrences(of: "/00040000/", with: "/0004000e/")
                                    try FileManager.safeRemoveItem(at: URL(fileURLWithPath: updatePath))
                                    SyncManager.deletePath(localPath: updatePath)
                                    let dlcPath = gamePath.replacingOccurrences(of: "/00040000/", with: "/0004008c/")
                                    try FileManager.safeRemoveItem(at: URL(fileURLWithPath: dlcPath))
                                    SyncManager.deletePath(localPath: dlcPath)
                                } else if game.isMultiFileGame {
                                    let romParentPath = game.romUrl.path.deletingLastPathComponent
                                    try FileManager.safeRemoveItem(at: URL(fileURLWithPath: romParentPath))
                                    SyncManager.deletePath(localPath: romParentPath)
                                } else if game.gameType == .ps1, game.fileExtension.lowercased() == "bin" {
                                    let binUrl = URL(fileURLWithPath: R.Path.Data.appendingPathComponent(game.fileName))
                                    let cueUrl = binUrl.deletingPathExtension().appendingPathExtension("cue")
                                    try FileManager.safeRemoveItem(at: binUrl)
                                    try FileManager.safeRemoveItem(at: cueUrl)
                                    SyncManager.delete(localFilePath: binUrl.path)
                                    SyncManager.delete(localFilePath: cueUrl.path)
                                } else {
                                    try FileManager.safeRemoveItem(at: game.romUrl)
                                    SyncManager.delete(localFilePath: game.romUrl.path)
                                }
                            }
                            
                            if game.gameType == .j2me {
                                game.deleteJ2meSaves()
                            } else if game.gameType == .dos {
                                game.deleteDosFiles()
                            } else {
                                // Different editions share the same native Wii U save by title ID.
                                if !game.isFolderROM, game.gameType != .psv, game.isSaveExtsts {
                                    if game.gameType == .psp, let code = game.gameCodeForPSP {
                                        // PSP saves may span multiple folders.
                                        try? FileManager.default.contentsOfDirectory(atPath: R.Path.PSPSave).filter({ $0.hasPrefix(code)}).forEach { savePath in
                                            let deletePath = R.Path.PSPSave.appendingPathComponent(savePath)
                                            try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: deletePath))
                                            SyncManager.deletePath(localPath: deletePath)
                                        }
                                    } else {
                                        try FileManager.safeRemoveItem(at: game.gameSaveUrl)
                                        SyncManager.delete(localFilePath: game.gameSaveUrl.path)
                                    }
                                }
                            }
                            
#if os(iOS) && !targetEnvironment(simulator)
                            if game.gameType == .ds { WalkerStore.shared.archive(game.id) }
#endif
                            if let coverData = game.gameCover {
                                coverData.deleteAndClean(realm: realm)
                            }
                            CreamAsset.batchDeleteAndClean(assets: game.gameSaveStates.compactMap({ $0.stateCover }), realm: realm)
                            CreamAsset.batchDeleteAndClean(assets: game.gameSaveStates.compactMap({ $0.stateData }), realm: realm)
                            if Settings.defalut.iCloudSyncEnable {
                                // Soft-delete while iCloud sync is on.
                                game.gameCheats.forEach { $0.isDeleted = true }
                                game.gameSaveStates.forEach { $0.isDeleted = true }
                                game.isDeleted = true
                            } else {
                                // Local hard delete.
                                realm.delete(game.gameCheats)
                                realm.delete(game.gameSaveStates)
                                realm.delete(game)
                            }
                        }
                    }
                    if folders.isEmpty && removed.isEmpty {
                        Game.change(action: write)
                    } else {
                        do {
                            try FolderROMImporter.removeGames(folders, installedRoots: removed.map(PSVTitle.directory), write: write)
                        } catch {
                            UIView.makeToast(message: error.localizedDescription)
                            return
                        }
                    }
#if os(tvOS)
                    TVStorage.shared.removeRecovery(gameIds: Array(selected))
                    TVTopShelfPublisher.shared.publish()
#endif
                }
                if sisUninstallJobs.isEmpty && titles.isEmpty {
                    performDelete()
                    return
                }
                UIView.makeLoading()
                DispatchQueue.global().async {
                    for job in sisUninstallJobs {
                        LibretroCore.uninstallSymbianGame(withUid: job.uid, index: job.index)
                    }
                    let deleted = titles.isEmpty || PSVEmulatorBridge.deleteApps(native)
                    DispatchQueue.main.async {
                        UIView.hideLoading()
                        guard deleted else {
                            UIView.makeToast(message: FolderROM.Failure.busy.localizedDescription)
                            return
                        }
                        performDelete()
                    }
                }
            })
            
        case .platformChange:
            PlatformSelectionView.show(games: games) {
                accessoryChange?()
            }
            
        case .switchCore:
            CoreSelectionView.show(games: games) {
                reloadAll?()
            }
            
        case .changeCategory:
            CategorySelectionView.show(games: games, completion: { success in
                if success {
                    NotificationCenter.default.post(name: R.NotificationName.GameCategoryChange, object: nil)
                    accessoryChange?()
                }
            })
            
        case .playCoins:
#if os(iOS) && !targetEnvironment(simulator)
            ThreeDSPlayCoins.toggle { message in
                if let message { UIView.makeToast(message: message) }
                accessoryChange?()
            }
#endif
            break

        case .pokewalker:
#if os(iOS) && !targetEnvironment(simulator)
            guard let walker = WalkerStore.shared.device(firstGame) else { return }
            pauseEmulationIfNeed()
            let panel = WalkerPanel.show(parameters: walker)
            panel?.closed = { self.resumeEmulationIfNeed() }
            if panel == nil { resumeEmulationIfNeed() }
#else
            break
#endif
        case .vmuManagement:
#if os(iOS)
            VMUManagementView.presentList()
#else
            break
#endif

        case .genHomeMenu:
#if os(iOS)
            if firstGame.gameType == .dc {
                VMUCards.generateHome()
                return
            }
#endif
            let realm = Database.realm
            if realm.object(ofType: Game.self, forPrimaryKey: Game.DOSHomeMenuPrimaryKey) == nil {
                let game = Game()
                game.gameType = .dos
                game.id = Game.DOSHomeMenuPrimaryKey
                game.name = Game.DOSHomeMenuPrimaryKey
                try? realm.write {
                    realm.add(game)
                }
            }
            
        case .copyLink:
#if os(tvOS)
            // Filtered out of tvOS menus (see GameOption.availableOptions).
            break
#else
            if firstGame.gameType == .ns {
                UIPasteboard.general.string = R.URLs.MeloNXGameLaunch(gameId: firstGame.id).absoluteString
            } else if firstGame.gameType == .xbox360 {
                UIPasteboard.general.string = R.URLs.XeniOSGameLaunch(gameId: firstGame.id).absoluteString
            } else if firstGame.gameType == .xbox {
                UIPasteboard.general.string = R.URLs.DukeXGameLaunch(gameId: firstGame.id).absoluteString
            } else if firstGame.isExternalWiiU {
                UIPasteboard.general.string = R.URLs.MeloCafeGameLaunch(gameId: firstGame.id).absoluteString
            } else if firstGame.isExternalPS2 {
                UIPasteboard.general.string = R.URLs.ARMSX2GameLaunch(gameId: firstGame.id).absoluteString
            } else {
                UIPasteboard.general.string = "manicemu://launch/\(firstGame.id)"
            }
            if firstGame.gameCover != nil || firstGame.onlineCoverUrl != nil {
                //弹出提示询问用户是否需要进行封面的保存
                UIView.makeAlert(detail: R.string.localizable.askIfNeedToSaveCover(), confirmTitle: R.string.localizable.saveTitle(), confirmAction: {
                    //保存封面到相册
                    if let imageFilePath = firstGame.gameCover?.filePath, let imageData = try? Data(contentsOf: imageFilePath) {
                        PhotoSaver.save(datas: [imageData])
                    } else if let onlineCoverUrl = firstGame.onlineCoverUrl, let url = URL(string: onlineCoverUrl) {
                        KingfisherManager.shared.retrieveImage(with: url) { result in
                            switch result {
                            case .success(let imageResult):
                                Task { @MainActor in
                                    PhotoSaver.save(image: imageResult.image)
                                }
                            case .failure(_):
                                Task { @MainActor in
                                    UIView.makeToast(message: R.string.localizable.onlineCoverFetchFailed())
                                }
                            }
                        }
                        
                    } else {
                        UIView.makeToast(message: R.string.localizable.onlineCoverFetchFailed())
                    }
                })
            }
#endif
            
        case .retroAchievements:
            if !firstGame.supportRetroAchievements {
                let showName = firstGame.gameType == .arcade ? EmulationCore.MAME.name : firstGame.gameType.localizedShortName
                UIView.makeToast(message: R.string.localizable.achievementsNotSupport(showName))
                return
            }
            pauseEmulationIfNeed()
            RetroAchievementsLaunchView.show(loginedAction: .jumpList(game: firstGame, didClose: {
                resumeEmulationIfNeed()
            }))
            
        case .cheatCode:
            if firstGame.gameType == .arcade {
                if firstGame.defaultCore == 0 {
                    UIView.makeAlert(detail: R.string.localizable.mameCheatCodeDesc(), cancelTitle: R.string.localizable.confirmTitle())
                } else if firstGame.defaultCore == 1, !PlayViewController.isGaming {
                    UIView.makeToast(message: R.string.localizable.fbNeoCheatCodeDesc())
                }
                return
            }

            if firstGame.isDolphinCore {
                if firstGame.gameIDForDolphin == nil {
                    firstGame.ensureDolphinGameID()
                }
                if firstGame.gameIDForDolphin == nil {
                    UIView.makeToast(message: R.string.localizable.dolphinGameIDMissing())
                    return
                }
            }
            
            pauseEmulationIfNeed()
            CheatCodeListView.show(game: firstGame, hideCompletion: {
                resumeEmulationIfNeed()
            })
            
        case .manual:
#if os(tvOS)
            // GameplayManualsView imports PDFKit, which is not in the tvOS dyld cache.
            break
#else
            pauseEmulationIfNeed()
            if firstGame.isManualsExists {
                GameplayManualsView.show(game: firstGame, hideCompletion: {
                    resumeEmulationIfNeed()
                })
            } else {
                UIView.makeAlert(title: R.string.localizable.gameplayManualsNoExists(),
                                 detail: R.string.localizable.gameplayManualsDesc(),
                                 confirmTitle: R.string.localizable.gameListBackgroundUpload(),
                                 confirmAction: {
                    FilesImporter.shared.presentImportController(supportedTypes: [UTType.pdf],
                                                                 allowsMultipleSelection: false,
                                                                 manualHandle: { urls in
                        if let pdfUrl = urls.first, GameplayManualsView.validateManual(at: pdfUrl) {
                            do {
                                let pdfName = pdfUrl.lastPathComponent
                                try FileManager.safeCopyItem(at: pdfUrl, to: URL(fileURLWithPath: R.Path.GameplayManuals.appendingPathComponent(pdfName)), shouldReplace: true)
                                firstGame.updateExtra(key: ExtraKey.manualFileName.rawValue, value: pdfName)
                                GameplayManualsView.show(game: firstGame, hideCompletion: {
                                    resumeEmulationIfNeed()
                                })
                            } catch {
                                resumeEmulationIfNeed()
                            }
                        } else {
                            resumeEmulationIfNeed()
                        }
                    }, in: scene)
                }, hideAction: { type in
                    if type != .confirm {
                        resumeEmulationIfNeed()
                    }
                })
            }
#endif
            
        case .language:
            let languages = firstGame.supportedLanguages
            guard languages.count > 0 else { return }
            var selectedIndex: Int? = nil
            if let accessory = accessory(for: games).chevronValue,
               let _ = accessory.string  {
                selectedIndex = firstGame.region
            }
            pauseEmulationIfNeed()
            OptionsSheetView.show(icon: icon,
                                  title: title,
                                  options: languages,
                                  selectedIndex: selectedIndex,
                                  groupTogether: true,
                                  completion: { index in
                if let index {
                    for game in games {
                        Game.change { _ in
                            game.region = index
                        }
                    }
                    accessoryChange?()
                }
                resumeEmulationIfNeed()
            })
            
            
        case .jit:
            performSwitchAction(with: games,
                                accessoryChange: accessoryChange,
                                reloadAll: reloadAll)
            
        case .citraAdvanceToggle:
            Settings.change { realm in
                Settings.defalut.threeDSAdvancedSettingMode.toggle()
            }
            reloadAll?()
            
        case .citraMode:
            pauseEmulationIfNeed()
            OptionsSheetView.show(icon: icon,
                                  title: title,
                                  options: [
                                    R.string.localizable.threeDSModeCompatibility(),
                                    R.string.localizable.threeDSModePerformance(),
                                    R.string.localizable.threeDSModeQuality()
                                  ],
                                  selectedIndex: Settings.defalut.threeDSMode.rawValue,
                                  completion: { index in
                if let index, let mode = ThreeDSMode(rawValue: index) {
                    Settings.change { realm in
                        Settings.defalut.threeDSMode = mode
                    }
                    accessoryChange?()
                }
                resumeEmulationIfNeed()
            })
            
        case .citraShader:
            performSwitchAction(with: games, accessoryChange: accessoryChange)
            
        case .citraRightEyeRender:
            performSwitchAction(with: games, accessoryChange: accessoryChange)
            
        case .azaharEmulationAccuracy:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .pspJitType:
            break
            
        case .pspRenderer:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .pspTexture:
            performSwitchAction(with: games, accessoryChange: accessoryChange)
            
        case .ps1Bios:
            let ps1Bios = firstGame.ps1ImportedBios
            let extraKey = ExtraKey.biosName.rawValue
            var selectedIndex: Int? = nil
            let firstGameValue = (firstGame.getExtraString(key: extraKey) ?? "OpenBIOS")
            if games.allSatisfy({
                ($0.getExtraString(key: extraKey) ?? "OpenBIOS") == firstGameValue
            }) {
                selectedIndex = (ps1Bios.map({ $0.fileName }) + ["OpenBIOS"]).firstIndex(where: { $0 == firstGameValue })
            }
            
            var cells = ps1Bios.map({
                [ASListPage.Cell.iconTitleDetailRadioCell(title: $0.fileName.deletingPathExtension,
                                                          detail: $0.desc,
                                                          isSelected: selectedIndex == nil ? false : ($0.fileName == firstGameValue))]
            })
            cells.append([ASListPage.Cell.iconTitleDetailRadioCell(title: "OpenBIOS", isSelected: selectedIndex == nil ? false : ("OpenBIOS" == firstGameValue))])
            
            let sheetData = ASSheet(style: .simpleList(icon: icon,
                                                       title: title,
                                                       options: cells))
            
            ASSheetView.show(sheetData, action: { action, _ in
                if let index = action.listPageValue?.normalItemValue?.indexPath.section {
                    let biosName: String
                    if index < ps1Bios.count {
                        biosName = ps1Bios[index].fileName
                    } else {
                        biosName = "OpenBIOS"
                    }
                    for game in games {
                        game.updateExtra(key: ExtraKey.biosName.rawValue, value: biosName)
                    }
                    accessoryChange?()
                }
                return .dismiss()
            })
            
            
        case .ps1ControllerMode:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .ps1Sbi:
            PSXSBIImportView.show(game: firstGame)
            
        case .ps1Renderer:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .n64TransferPak:
            let options = [
                R.string.localizable.transferPakFromLibrary(),
                R.string.localizable.transferPakFromFiles(),
                R.string.localizable.off()
            ]
            ChevronSheetView.show(icon: icon,
                                  title: title,
                                  detail: R.string.localizable.transferPakDesc(),
                                  stringOptions: options,
                                  completion: { index in
                if let index {
                    if index == 0 {
                        //from library
                        let realm = Database.realm
                        let objects = realm.objects(Game.self).where({ !$0.isDeleted && ($0.gameType == .gbc || $0.gameType == .gb) }).filter({ $0.isSaveExtsts })
                        var games = [Game]()
                        games.append(contentsOf: objects)
                        if games.count > 0 {
                            GamesSelectionView.show(title: "Transfer Pak",
                                                    detail: R.string.localizable.transferPakFromLibraryDesc(),
                                                    showGames: games,
                                                    completion: { selectedGame in
                                if let selectedGame, selectedGame.isRomExtsts, selectedGame.isSaveExtsts {
                                    try? FileManager.safeCopyItem(at: selectedGame.romUrl, to: URL(fileURLWithPath: firstGame.romUrl.path + ".gb"), shouldReplace: true)
                                    try? FileManager.safeCopyItem(at: selectedGame.gameSaveUrl, to: URL(fileURLWithPath: firstGame.romUrl.path + ".sav"), shouldReplace: true)
                                    UIView.makeToast(message: R.string.localizable.alertImportFilesSuccess())
                                }
                            })
                        } else {
                            UIView.makeToast(message: R.string.localizable.transferPakNoGames())
                        }
                        
                    } else if index == 1 {
                        //from files
                        if let gb = UTType(filenameExtension: "gb"), let gbc = UTType(filenameExtension: "gbc"), let sav = UTType(filenameExtension: "sav") {
                            FilesImporter.shared.presentImportController(supportedTypes: [gb, gbc, sav], manualHandle: { urls in
                                guard urls.count == 2 else {
                                    UIView.makeToast(message: R.string.localizable.transferPakImportError())
                                    return
                                }
                                
                                var romPath = ""
                                var savePath = ""
                                let firstPath = urls.first!.path
                                let firstPathExtension = firstPath.pathExtension.lowercased()
                                if firstPathExtension == "gb" || firstPathExtension == "gbc" {
                                    romPath = firstPath
                                } else if firstPathExtension == "sav" {
                                    savePath = firstPath
                                } else {
                                    UIView.makeToast(message: R.string.localizable.transferPakImportError())
                                    return
                                }
                                
                                let lastPath = urls.last!.path
                                let lastPathExtension = lastPath.pathExtension.lowercased()
                                if romPath.isEmpty {
                                    if lastPathExtension == "gb" || lastPathExtension == "gbc" {
                                        romPath = lastPath
                                    } else {
                                        UIView.makeToast(message: R.string.localizable.transferPakImportError())
                                        return
                                    }
                                } else {
                                    if lastPathExtension == "sav" {
                                        savePath = lastPath
                                    } else {
                                        UIView.makeToast(message: R.string.localizable.transferPakImportError())
                                        return
                                    }
                                }
                                
                                try? FileManager.safeCopyItem(at: URL(fileURLWithPath: romPath), to: URL(fileURLWithPath: firstGame.romUrl.path + ".gb"), shouldReplace: true)
                                try? FileManager.safeCopyItem(at: URL(fileURLWithPath: savePath), to: URL(fileURLWithPath: firstGame.romUrl.path + ".sav"), shouldReplace: true)
                                UIView.makeToast(message: R.string.localizable.alertImportFilesSuccess())
                                
                            }, in: scene)
                        }
                    } else {
                        //turn off
                        try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: firstGame.romUrl.path + ".gb"))
                        try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: firstGame.romUrl.path + ".sav"))
                    }
                    accessoryChange?()
                }
            })
            
            
        case .n64RdpPlugin:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .ndsSystemType:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .ndsGbaSlot:
            func insertCartridge(rom: URL, save: URL?) {
                do {
                    try FileManager.safeCopyItem(at: rom, to: URL(fileURLWithPath: firstGame.romUrl.path + ".slot.gba"), shouldReplace: true)
                    if let save {
                        try FileManager.safeCopyItem(at: save, to: URL(fileURLWithPath: firstGame.romUrl.path + ".slot.sav"), shouldReplace: true)
                    }
                    UIView.makeToast(message: R.string.localizable.alertImportFilesSuccess())
                } catch {
                    UIView.makeToast(message: R.string.localizable.gbaSlotImportError())
                }
                accessoryChange?()
            }
            let options = [
                R.string.localizable.transferPakFromLibrary(),
                R.string.localizable.transferPakFromFiles(),
                R.string.localizable.off()
            ]
            ChevronSheetView.show(icon: icon,
                                  title: title,
                                  detail: R.string.localizable.gbaSlotDesc(),
                                  stringOptions: options,
                                  completion: { index in
                if let index {
                    if index == 0 {
                        //from library
                        let realm = Database.realm
                        let objects = realm.objects(Game.self).where({ !$0.isDeleted && $0.gameType == .gba })
                        var games = [Game]()
                        games.append(contentsOf: objects)
                        if games.count > 0 {
                            GamesSelectionView.show(title: "GBA Slot",
                                                    detail: R.string.localizable.transferPakFromLibraryDesc(),
                                                    showGames: games,
                                                    completion: { selectedGame in
                                if let selectedGame, selectedGame.isRomExtsts {
                                    insertCartridge(rom: selectedGame.romUrl, save: selectedGame.isSaveExtsts ? selectedGame.gameSaveUrl : nil)
                                }
                            })
                        } else {
                            UIView.makeToast(message: R.string.localizable.transferPakNoGames())
                        }
                        
                    } else if index == 1 {
                        //from files
                        if let gba = UTType(filenameExtension: "gba"), let sav = UTType(filenameExtension: "sav") {
                            FilesImporter.shared.presentImportController(supportedTypes: [gba, sav], manualHandle: { urls in
                                guard urls.count == 1 || urls.count == 2 else {
                                    UIView.makeToast(message: R.string.localizable.gbaSlotImportError())
                                    return
                                }
                                
                                var romPath = ""
                                var savePath = ""
                                let firstPath = urls.first!.path
                                let firstPathExtension = firstPath.pathExtension.lowercased()
                                if firstPathExtension == "gba" {
                                    romPath = firstPath
                                } else if firstPathExtension == "sav" {
                                    savePath = firstPath
                                } else {
                                    UIView.makeToast(message: R.string.localizable.gbaSlotImportError())
                                    return
                                }
                                
                                if urls.count == 1, romPath.isEmpty {
                                    UIView.makeToast(message: R.string.localizable.gbaSlotImportError())
                                    return
                                }
                                
                                if urls.count == 2 {
                                    let lastPath = urls.last!.path
                                    let lastPathExtension = lastPath.pathExtension.lowercased()
                                    if romPath.isEmpty {
                                        if lastPathExtension == "gba" {
                                            romPath = lastPath
                                        } else {
                                            UIView.makeToast(message: R.string.localizable.gbaSlotImportError())
                                            return
                                        }
                                    } else {
                                        if lastPathExtension == "sav" {
                                            savePath = lastPath
                                        } else {
                                            UIView.makeToast(message: R.string.localizable.gbaSlotImportError())
                                            return
                                        }
                                    }
                                }
                                insertCartridge(rom: URL(fileURLWithPath: romPath), save: savePath.isEmpty ? nil : URL(fileURLWithPath: savePath))
                            }, in: scene)
                        }
                        
                    } else {
                        //turn off
                        try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: firstGame.romUrl.path + ".slot.gba"))
                        try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: firstGame.romUrl.path + ".slot.sav"))
                        accessoryChange?()
                    }
                }
            })
            
        case .ndsMicrophone:
            performSwitchAction(with: games, accessoryChange: accessoryChange)
            
        case .clownMDTvStandard:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .snesVRAM:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .coreSettings:
            pauseEmulationIfNeed()
            #if os(tvOS)
            if firstGame.isPCSX2Core || firstGame.isMeloCafeCore {
                NativeCoreConfigsView.show(games: games, hideCompletion: { _ in
                    resumeEmulationIfNeed()
                })
            } else if firstGame.isPSVCore {
                PSVCoreConfigsView.show(game: firstGame, hideCompletion: {
                    resumeEmulationIfNeed()
                })
            } else {
                LibretroCoreConfigsView.show(games: games, hideCompletion: { changeConfigs in
                    resumeEmulationIfNeed()
                    if changeConfigs.count > 0,
                       PlayViewController.isGaming {
                        LibretroCore.sharedInstance().updateRunningCoreConfigs(changeConfigs, flush: false)
                    }
                })
            }
            #else
            if firstGame.isJ2MECore {
                J2MESettingView.show(game: firstGame, hideCompletion: {
                    resumeEmulationIfNeed()
                })
            } else if firstGame.isCitra3DS {
                CitraAdvancedSettingView.show(hideCompletion: {
                    resumeEmulationIfNeed()
                })
            } else if firstGame.isPCSX2Core || firstGame.isMeloCafeCore {
                NativeCoreConfigsView.show(games: games, hideCompletion: { _ in
                    resumeEmulationIfNeed()
                })
            } else if firstGame.isPSVCore {
                PSVCoreConfigsView.show(game: firstGame, hideCompletion: {
                    resumeEmulationIfNeed()
                })
            } else {
                LibretroCoreConfigsView.show(games: games, hideCompletion: { changeConfigs in
                    resumeEmulationIfNeed()
                    if changeConfigs.count > 0,
                       PlayViewController.isGaming {
                        LibretroCore.sharedInstance().updateRunningCoreConfigs(changeConfigs, flush: false)
                    }
                })
            }
            #endif
            
        case .saveState:
            if !PurchaseManager.isMember && firstGame.gameSaveStates.filter({ $0.type == .manualSaveState }).count >= R.Numbers.NonMemberManualSaveGameCount {
                pauseEmulationIfNeed()
                UIView.makeAlert(identifier: R.Strings.PlayPurchaseAlertIdentifier,
                                 detail: R.string.localizable.manualGameSaveCountLimit(),
                                 confirmTitle: R.string.localizable.goToUpgrade(),
                                 confirmAutoHide: false,
                                 confirmAction: {
                    topViewController(in: scene)?.present(PurchaseViewController(), animated: true)
                }, hideAction: { _ in
                    resumeEmulationIfNeed()
                })
                return
            }
            PlayViewController.saveState()
            hideSheetInGaming()

        case .quickLoadState:
            if let state = firstGame.latestSaveState(manualOnly: true) {
                PlayViewController.loadState(state)
                hideSheetInGaming()
            } else {
                UIView.makeToast(message: R.string.localizable.gameSaveStateQuickLoadFailed())
            }

        case .volume:
            if performImmediately {
                performVolume(game: firstGame)
            } else {
                performSwitchAction(with: games, accessoryChange: accessoryChange)
            }

        case .fastForward:
            if performImmediately {
                performFastForward(games: games, speed: firstGame.speed.next, in: scene)
            } else {
                performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            }
            
        case .shaders:
            if PlayViewController.isGaming {
                PlayViewController.stopShader()
                UIView.makeLoading()
                pauseEmulationIfNeed()
                PlayViewController.getShaderPreviewImage(completion: { image in
                    UIView.hideLoading()
                    ShaderListView.show(initType: .gamePlay,
                                        isGlsl: games.first?.supportGlslShaders ?? false,
                                        games: games,
                                        previewImage: image,
                                        hideCompletion: {
                        PlayViewController.updateShader()
                        resumeEmulationIfNeed()
                        accessoryChange?()
                    })
                })
            } else {
                ShaderListView.show(initType: .normal,
                                    isGlsl: games.first?.supportGlslShaders ?? false,
                                    games: games, hideCompletion: {
                    accessoryChange?()
                })
            }

        case .screenShot:
            PermissionKit.requestPhoto(authorized: {
                PlayViewController.saveSnapShot()
                hideSheetInGaming()
            })
            
        case .haptic:
            if performImmediately {
                performHaptic(games: games, haptic: firstGame.haptic.next)
            } else {
                performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            }

        case .airplay:
            pauseEmulationIfNeed()
            ASWebView.show(url: R.URLs.AirPlayUsageGuide) {
                resumeEmulationIfNeed()
            }

        case .controllerSetting:
            pauseEmulationIfNeed()
            ControllersSettingView.show(games: games, hideCompletion: {
                resumeEmulationIfNeed()
            })
            
        case .orientation:
            if performImmediately {
                performOrientation(games: games, orientation: firstGame.orientation.next)
            } else {
                performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            }

        case .gameOptionSort:
            pauseEmulationIfNeed()
            GameOptionsSortView.show(hideCompletion: {
                resumeEmulationIfNeed()
            })

        case .swapScreen:
            performSwitchAction(with: games, accessoryChange: accessoryChange)

        case .dualScreenPosition:
            performDualScreenPosition(with: games, accessoryChange: accessoryChange)

        case .resolution:
            if performImmediately {
                let next = firstGame.gameType == .ps2 ? firstGame.resolution.nextForPS2 : firstGame.resolution.next
                performResolution(games: games, resolution: next)
            } else {
                performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            }

        case .consoleHome:
            PlayViewController.consoleHome()
            hideSheetInGaming()

        case .figures:
            guard let family = firstGame.figureFamily,
                  family != .amiibo || PlayViewController.isPlaying(firstGame) else { return }
            pauseEmulationIfNeed()
            FiguresManageView.show(game: firstGame) {
                resumeEmulationIfNeed()
            }

        case .hideControls:
            performSwitchAction(with: games, accessoryChange: accessoryChange)

        case .simBlowing:
            PlayViewController.simBlowing()
            hideSheetInGaming()

        case .palette:
            if firstGame.gameType == .nes || firstGame.gameType == .fds {
                let nesPalettes = firstGame.nesPalettes
                let nestopias = nesPalettes.filter({ $0.type == .nestopia })
                let buildIns = nesPalettes.filter({ $0.type == .buildIn })
                let customs = nesPalettes.filter({ $0.type == .custom })
                var sections = [ASListPage.Section]()
                let selectedName = accessory(for: games).chevronValue?.string
                sections.append(.init(cells: nestopias.map({
                    .iconTitleDetailRadioCell(title: $0.name,
                                              isSelected: selectedName == $0.name)
                })))
                sections.append(.init(cells: buildIns.map({
                    .iconTitleDetailRadioCell(title: $0.name,
                                              isSelected: selectedName == $0.name)
                })))
                if customs.count > 0 {
                    sections.append(.init(cells: customs.map({
                        .iconTitleDetailRadioCell(title: $0.name,
                                                  isSelected: selectedName == $0.name)
                    })))
                }
                sections.append(.init(cells: [.iconTitleChevronCell(icon: .symbolImage(R.image.folder_iconSymbols()),
                                                                        title: R.string.localizable.gameListBackgroundUpload())]))
                pauseEmulationIfNeed()
                var isUploadDismiss = false
                ASSheetView.show(.init(style: .listPage(.init(navigation: .defaultNavigation(title: title, titleIcon: icon),
                                                              sections: sections))),
                                 action: { action, updation in
                    if let indexPath = action.listPageValue?.normalItemValue?.indexPath {
                        if (customs.count == 0 && indexPath.section == 2) || indexPath.section == 3 {
                            //upload
                            isUploadDismiss = true
                            return .dismiss(completion: {
                                FilesImporter.shared.presentImportController(supportedTypes: [UTType(filenameExtension: "pal") ?? UTType.data],
                                                                             allowsMultipleSelection: false,
                                                                             manualHandle: { urls in
                                    if let url = urls.first {
                                        let toPath = R.Path.CustomPalettes.appendingPathComponent(firstGame.gameType.localizedShortName).appendingPathComponent(url.lastPathComponent)
                                        if FileManager.default.fileExists(atPath: toPath) {
                                            UIView.makeToast(message: R.string.localizable.filesImporterErrorFileExist(url.lastPathComponent))
                                            return
                                        }
                                        try? FileManager.safeCopyItem(at: url, to: URL(fileURLWithPath: toPath), shouldReplace: true)
                                        let palette = Game.NESPalette(name: url.lastPathComponent.deletingPathExtension, type: .custom)
                                        firstGame.nesPalettes.append(palette)
                                        GameOption.palette.performAction(with: games,
                                                                         in: scene,
                                                                         accessoryChange: accessoryChange)
                                    }
                                }, in: scene)
                            })
                        }
                        
                        let palette: Game.NESPalette
                        if indexPath.section == 0 {
                            palette = nestopias[indexPath.row]
                        } else if indexPath.section == 1 {
                            palette = buildIns[indexPath.row]
                        } else {
                            palette = customs[indexPath.row]
                        }
                        if PlayViewController.isGaming {
                            PlayViewController.updateNESPalette(palette)
                        } else {
                            games.forEach({
                                $0.updateExtra(key: ExtraKey.nesPalette.rawValue, value: palette.name)
                            })
                        }
                        accessoryChange?()
                    }
                    resumeEmulationIfNeed()
                    return .dismiss()
                }, dismiss: {
                    if !isUploadDismiss {
                        resumeEmulationIfNeed()
                    }
                })
                
            } else {
                performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            }

        case .swapDisk:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)

        case .airPlayScaling:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)

        case .airPlayLayout:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)

        case .triggerPro:
#if os(tvOS)
            // Filtered out of tvOS menus (see GameOption.availableOptions).
            break
#else
            let triggers = Trigger.supportTriggers(gameType: firstGame.gameType)
            if triggers.count == 0 {
                pauseEmulationIfNeed()
                TriggerProManageView.show(hideCompletion: {
                    accessoryChange?()
                    resumeEmulationIfNeed()
                })
            } else {
                var options = [[ASListPage.Cell]]()
                var usingTriggerId: Int? = nil
                let firstGameUsingTriggerId = Prefference.defalut.getPrefference(kind: .triggerPro, storeKey: .game(gameId: firstGame.id), bestEfforts: true)?.triggerProValue
                if let firstGameUsingTriggerId, firstGameUsingTriggerId != -1 {
                    if games.allSatisfy({
                        Prefference.defalut.getPrefference(kind: .triggerPro, storeKey: .game(gameId: $0.id), bestEfforts: true)?.triggerProValue == firstGameUsingTriggerId
                    }) {
                        usingTriggerId = firstGameUsingTriggerId
                    }
                }
                if let usingTriggerId {
                    options.append(triggers.map({ ASListPage.Cell.iconTitleDetailRadioCell(title: $0.triggerProName, isSelected: $0.id == usingTriggerId) }))
                } else {
                    options.append(triggers.map({ ASListPage.Cell.iconTitleDetailRadioCell(title: $0.triggerProName) }))
                }
                options.append([ASListPage.Cell.iconTitleChevronCell(title: R.string.localizable.disableTriggerPro())])
                options.append([ASListPage.Cell.iconTitleChevronCell(title: R.string.localizable.manageTriggerPro())])
                let sheet = ASSheet(style: .simpleList(icon: icon, title: title, options: options))
                pauseEmulationIfNeed()
                var isFunctionDismiss = false
                ASSheetView.show(sheet, action: { action, _ in
                    if let indexPath = action.listPageValue?.normalItemValue?.indexPath {
                        if indexPath.section == 0 || indexPath.section == 1 {
                            let storeValue = indexPath.section == 0 ? "\(triggers[indexPath.row].id)" : "-1"
                            //section == 0: trigger pro
                            //section == 1: disableTriggerPro
                            games.forEach({
                                Prefference.defalut.storePrefference(kind: .triggerPro, storeKey: .game(gameId: $0.id), storeValue: storeValue)
                            })
                            PlayViewController.updateTriggerPro()
                            accessoryChange?()
                            isFunctionDismiss = true
                            return .dismiss(completion: {
                                hideSheetInGaming()
                                resumeEmulationIfNeed()
                            })
                        } else if indexPath.section == 2 {
                            //manageTriggerPro
                            isFunctionDismiss = true
                            return .dismiss(completion: {
                                TriggerProManageView.show(hideCompletion: {
                                    accessoryChange?()
                                    resumeEmulationIfNeed()
                                })
                            })
                        }
                    } else if let navigationValue = action.listPageValue?.navigationValue,
                                navigationValue.isTapClose {
                        isFunctionDismiss = true
                        return .dismiss(completion: {
                            resumeEmulationIfNeed()
                        })
                    }
                    return .none
                }, dismiss: {
                    if !isFunctionDismiss {
                        resumeEmulationIfNeed()
                    }
                })
            }
#endif

        case .screenScaling:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)

        case .insertDisc:
            pauseEmulationIfNeed()
            func insertDisc(_ url: URL) {
                let core = LibretroCore.sharedInstance()
                guard !["m3u", "m3u8"].contains(url.pathExtension.lowercased()),
                      core.insertDisk(url.path),
                      let disk = firstGame.diskInfo,
                      disk.currentDiskIndex >= 0, disk.currentDiskIndex < disk.diskCount else {
                    UIView.makeToast(message: R.string.localizable.insertDiscFailed())
                    return
                }
                // PS1 and Dreamcast games poll the lid state while running.
                if needsTrayDelay(firstGame) {
                    core.setDiskIndex(UInt32(disk.currentDiskIndex), delay: true)
                }
                UIView.makeToast(message: R.string.localizable.discInsert(disk.currentDiskIndex + 1))
            }
            UIView.makeAlert(title: R.string.localizable.insertDisc(),
                             detail: R.string.localizable.insertDiscAlert(),
                             cancelTitle: R.string.localizable.transferPakFromLibrary(),
                             confirmTitle: R.string.localizable.transferPakFromFiles(), cancelAction: {
                let realm = Database.realm
                let objects = realm.objects(Game.self).where({ $0.gameType == firstGame.gameType && !$0.isDeleted })
                var games = [Game]()
                games.append(contentsOf: objects)
                if games.count > 0 {
                    GamesSelectionView.show(title: R.string.localizable.insertDisc(),
                                            showGames: games,
                                            completion: { game in
                        if let url = game?.romUrl {
                            insertDisc(url)
                        }
                        resumeEmulationIfNeed()
                    })
                } else {
                    UIView.makeToast(message: R.string.localizable.transferPakNoGames())
                    resumeEmulationIfNeed()
                }
            }, confirmAction: {
                let types = UTType.getGameTypes(gameType: firstGame.gameType)
                DispatchQueue.main.asyncAfter(delay: 1) {
                    FilesImporter.shared.presentImportController(supportedTypes: types,
                                                                 allowsMultipleSelection: false,
                                                                 manualHandle: { urls in
                        if let url = urls.first {
                            let target = URL(fileURLWithPath: R.Path.Cache)
                                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                                .appendingPathComponent(url.lastPathComponent)
                            do {
                                try FileManager.safeCopyItem(at: url, to: target)
                                insertDisc(target)
                            } catch {
                                UIView.makeToast(message: R.string.localizable.insertDiscFailed())
                            }
                        }
                        resumeEmulationIfNeed()
                    }, cancelHandle: {
                        resumeEmulationIfNeed()
                    }, in: scene)
                }
            }, hideAction: { type in
                if type == .other {
                    resumeEmulationIfNeed()
                }
            })
        case .reload:
            PlayViewController.reload()
            hideSheetInGaming()

        case .quit:
            PlayViewController.quit()
            hideSheetInGaming(hideAll: !firstGame.isAzaharArticBase)
            
        case .gameShortcut:
            pauseEmulationIfNeed()
            GameShortcutView.show(games: games, hideCompletion: {
                resumeEmulationIfNeed()
            })
            
        case .deadZone:
            pauseEmulationIfNeed()
            DeadZoneControl.show(hideCompletion: {
                accessoryChange?()
                resumeEmulationIfNeed()
            })
            
        case .rewind:
            performSwitchAction(with: games)
            
        case .netplay:
            if PlayViewController.isGaming {
                pauseEmulationIfNeed()
                LibretroNetplayView.show(game: firstGame, hideCompletion: {
                    resumeEmulationIfNeed()
                })
            } else {
                LibretroNetplayView.show()
            }
            
        case .symbianDevice:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .wiiControllerMode:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .coverScraping:
            GameCoverScrapingView.show(games: games)
            
        case .dolphinCpuCore:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .slowMotion:
            if performImmediately,
               let speed = GameOption.SlowMotionSpeed(rawValue: firstGame.getExtraInt(key: ExtraKey.slowMotionSpeed.rawValue) ?? 0) {
                performSlowMotion(games: games, speed: speed.next, in: scene)
            } else {
                performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            }
            
        case .wswanRotation:
            if performImmediately {
                var rotationIndex = firstGame.getExtraInt(key: ExtraKey.wswanRotation.rawValue) ?? 0
                rotationIndex = rotationIndex == 0 ? 1 : 0
                games.forEach({
                    $0.updateExtra(key: ExtraKey.wswanRotation.rawValue, value: rotationIndex)
                })
                if PlayViewController.isGaming {
                    LibretroCore.sharedInstance().updateRunningCoreConfigs([
                        SpecialCoreOption.wswan_rotate_display.rawValue: rotationIndex == 0 ? "landscape" : "portrait"
                    ], flush: false)
                }
            } else {
                performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            }
            
        case .ndsLidToggle:
            PlayViewController.ndsLidToggle()
            hideSheetInGaming()
            
        case .skinButtonBinding:
#if os(tvOS)
            // Filtered out of tvOS menus (see GameOption.availableOptions).
            break
#else
            SkinButtonBindingView.show(games: games)
#endif
            
        case .bitbop:
            BitBopKit.sendToBitBop(games: games, in: scene)
            
        case .tvHideSkin:
            performSwitchAction(with: games, accessoryChange: accessoryChange)
            
        case .tvScaling:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
            
        case .tvLayout:
            performStringAction(with: games, in: scene, accessoryChange: accessoryChange)
        case .playOnWatch:
#if os(iOS) && (SIDE_LOAD_WATCH || !SIDE_LOAD)
            performPlayOnWatch(with: games, in: scene, accessoryChange: accessoryChange)
#else
            break
#endif
        case .psvEnableRearTouch:
            performSwitchAction(with: games, accessoryChange: accessoryChange)
        case .psvSimulatePSNSignIn:
            guard games.count == 1, firstGame.isPSVCore, !PlayViewController.isPlaying(firstGame) else { return }
            firstGame.psvSimulatePSNSignIn.toggle()
            accessoryChange?()
        case .psvUpdate:
            updatePSVCommunityContent()
        case .psvPatch:
            PSVPatchView.show(game: firstGame)
        case .psvMod:
            PSVModView.show(game: firstGame)
        case .psvTrophy:
            PSVTrophyView.show(game: firstGame)
        case .toggleCompanion:
            guard firstGame.gameType == .ds, firstGame.defaultCore == 2, PlayViewController.isGaming else { return }
            let key = SpecialCoreOption.pokedaisy_companion_view.rawValue
            LibretroCore.sharedInstance().updateRunningCoreConfigs([
                key: GameOption.pokeDaisyCompanionEnabled ? "disabled" : "enabled"
            ], flush: true)
            accessoryChange?()

        case .shakeAction:
            hideSheetInGaming()
            PlayViewController.shakeAction()
        }
    }
    
    private func updatePSVCommunityContent() {
        UIView.makeLoading()
        PSVEmulatorBridge.updateCommunityContent { result in
            UIView.hideLoading()
            switch result {
            case .success(let update):
                UIView.makeToast(message: R.string.localizable.psvPatchesDownloaded(update.patches, update.games, update.cheatFiles))
            case .failure:
                UIView.makeToast(message: R.string.localizable.psvPatchesDownloadFailed())
            }
        }
    }
    
    private func importPSVSave(_ game: Game, in scene: UIWindowScene?) {
        var types = [UTType.folder]
        if let zip = UTType(filenameExtension: "zip") {
            types.append(zip)
        }
        // Game is a Realm object. Read it before the background queue; RLMException is not a Swift error.
        let titleID = game.psvTitleID
        FilesImporter.shared.presentImportController(supportedTypes: types,
                                                     allowsMultipleSelection: false,
                                                     manualHandle: { urls in
            guard let url = urls.first else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try PSVEmulatorBridge.importSave(titleID: titleID, from: url)
                    DispatchQueue.main.async {
                        UIView.makeToast(message: R.string.localizable.psvSaveImported())
                    }
                } catch let error as PSVContentError {
                    let message: String
                    switch error {
                    case .encryptedSave: message = R.string.localizable.psvSaveEncrypted()
                    case .wrongSave, .noSave: message = R.string.localizable.psvSaveWrongGame()
                    default: message = R.string.localizable.psvSaveImportFailed()
                    }
                    DispatchQueue.main.async { UIView.makeToast(message: message) }
                } catch {
                    DispatchQueue.main.async { UIView.makeToast(message: R.string.localizable.psvSaveImportFailed()) }
                }
            }
        }, in: scene)
    }
    
    private func sharePSVSave(_ game: Game, in scene: UIWindowScene?) {
        UIView.makeLoading()
        let titleID = game.psvTitleID
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let url = try PSVEmulatorBridge.exportSave(titleID: titleID)
                DispatchQueue.main.async {
                    UIView.hideLoading()
                    ShareManager.shareFile(fileUrl: url, in: scene)
                }
            } catch {
                DispatchQueue.main.async {
                    UIView.hideLoading()
                    UIView.makeToast(message: R.string.localizable.psvNoSave())
                }
            }
        }
    }

#if os(iOS) && (SIDE_LOAD_WATCH || !SIDE_LOAD)
    /// Membership is required to turn the switch on. Turning it off always deletes the watch copy.
    /// NGP, NGPC, and FDS stay off until their BIOS is imported. GB, GBC, and GBA send a BIOS only when one is already imported.
    /// Several games pick On or Off in a sheet instead of toggling from the first mixed row.
    private func performPlayOnWatch(with games: [Game],
                                    in scene: UIWindowScene?,
                                    accessoryChange: (() -> Void)?) {
        guard games.count > 1 else {
            let key = ExtraKey.playOnWatch.rawValue
            let enable = games.contains { ($0.getExtraBool(key: key) ?? false) == false }
            applyPlayOnWatch(enable, games: games, in: scene, accessoryChange: accessoryChange)
            return
        }
        let key = ExtraKey.playOnWatch.rawValue
        let firstValue = games[0].getExtraBool(key: key) ?? false
        let selectedIndex: Int? = games.allSatisfy {
            ($0.getExtraBool(key: key) ?? false) == firstValue
        } ? (firstValue ? 0 : 1) : nil
        OptionsSheetView.show(icon: icon,
                              title: title,
                              detail: R.string.localizable.playOnWatchDetail(),
                              options: [R.string.localizable.on(), R.string.localizable.off()],
                              selectedIndex: selectedIndex,
                              completion: { index in
            guard let index else { return }
            self.applyPlayOnWatch(index == 0, games: games, in: scene, accessoryChange: accessoryChange)
        })
    }

    private func applyPlayOnWatch(_ enable: Bool,
                                  games: [Game],
                                  in scene: UIWindowScene?,
                                  accessoryChange: (() -> Void)?) {
        let key = ExtraKey.playOnWatch.rawValue
        if enable && !PurchaseManager.isMember {
            topViewController(in: scene)?.present(PurchaseViewController(featuresType: .advance), animated: true)
            accessoryChange?()
            return
        }
        let blocked = enable
            ? games.filter { ($0.getExtraBool(key: key) ?? false) == false && !WatchSyncService.shared.firmwareAvailable(for: $0.effectiveGameType) }
            : []
        let blockedIDs = Set(blocked.map(\.id))
        commitPlayOnWatch(enable, games: games.filter { !blockedIDs.contains($0.id) }, key: key)
        if enable && PlayViewController.isGaming, let first = games.first, !blockedIDs.contains(first.id) {
            WatchSyncService.shared.setPlaying(gameId: first.id)
        }
        accessoryChange?()
        guard !blocked.isEmpty else { return }
        let firstID = games.first?.id
        let prompt = WatchFirmwarePrompt()
        prompt.run = { [weak prompt] pendingIDs in
            guard let prompt else { return }
            let pending = pendingIDs.compactMap { Database.realm.object(ofType: Game.self, forPrimaryKey: $0) }
            let ready = pending.filter { WatchSyncService.shared.firmwareAvailable(for: $0.effectiveGameType) }
            let waiting = pending.filter { !WatchSyncService.shared.firmwareAvailable(for: $0.effectiveGameType) }
            if !ready.isEmpty {
                GameOption.playOnWatch.commitPlayOnWatch(true, games: ready, key: key)
                if PlayViewController.isGaming, let firstID, ready.contains(where: { $0.id == firstID }) {
                    WatchSyncService.shared.setPlaying(gameId: firstID)
                }
                accessoryChange?()
            }
            guard let next = waiting.first else { return }
            BIOSSelectionView.show(gameType: next.effectiveGameType, onImported: { [prompt] in
                guard WatchSyncService.shared.firmwareAvailable(for: next.effectiveGameType) else { return }
                prompt.run?(pendingIDs)
            })
        }
        prompt.run?(blocked.map(\.id))
    }

    private func commitPlayOnWatch(_ enable: Bool, games: [Game], key: String) {
        for game in games {
            let current = game.getExtraBool(key: key) ?? false
            if current == enable { continue }
            game.updateExtra(key: key, value: enable)
            WatchSyncService.shared.setEnabled(enable, game: game)
        }
    }
#endif
    
    private func performSwitchAction(with games: [Game],
                                     accessoryChange: (() -> Void)? = nil,
                                     reloadAll: (() -> Void)? = nil) {
        guard let firstGame = games.first else { return }
        
        var firstGameTimeConsumingValue: Bool? = nil
        if self == .pspTexture {
            firstGameTimeConsumingValue = (firstGame.getExtraBool(key: ExtraKey.pspTexture.rawValue) ?? false)
        } else if self == .ndsMicrophone {
            firstGameTimeConsumingValue = (firstGame.getExtraBool(key: ExtraKey.microphone.rawValue) ?? false)
        } else if self == .hideControls {
            firstGameTimeConsumingValue = (firstGame.getExtraBool(key: ExtraKey.forceFullSkin.rawValue) ?? false)
        } else if self == .rewind {
            firstGameTimeConsumingValue = (firstGame.getExtraBool(key: ExtraKey.rewind.rawValue) ?? false)
        } else if self == .tvHideSkin {
            firstGameTimeConsumingValue = (firstGame.getExtraBool(key: ExtraKey.tvHideSkin.rawValue) ?? false)
        } else if self == .psvEnableRearTouch {
            firstGameTimeConsumingValue = (firstGame.getExtraBool(key: ExtraKey.psvEnableRearTouch.rawValue) ?? false)
        }
        
        if games.count == 1 {
            if self == .jit {
                Game.change(action: { _ in firstGame.jit.toggle() })
                if firstGame.isDolphinCore {
                    reloadAll?()
                }
            } else if self == .citraShader {
                Game.change(action: { _ in firstGame.accurateShaders.toggle() })
                hideSheetInGaming()
                if PlayViewController.isGaming {
                    var message = R.string.localizable.shaderModeTitle() + " "
                    message += (firstGame.accurateShaders ?  R.string.localizable.enableTitle() : R.string.localizable.disableTitle())
                    UIView.makeToast(message: message)
                }
            } else if self == .citraRightEyeRender {
                Game.change(action: { _ in firstGame.renderRightEye.toggle() })
                hideSheetInGaming()
                if PlayViewController.isGaming {
                    var message = R.string.localizable.renderRightEyeTitle() + " "
                    message += (firstGame.renderRightEye ?  R.string.localizable.enableTitle() : R.string.localizable.disableTitle())
                    UIView.makeToast(message: message)
                }
            } else if self == .pspTexture {
                firstGame.updateExtra(key: ExtraKey.pspTexture.rawValue, value: !(firstGameTimeConsumingValue ?? false))
            } else if self == .ndsMicrophone {
                firstGame.updateExtra(key: ExtraKey.microphone.rawValue, value: !(firstGameTimeConsumingValue ?? false))
            } else if self == .volume {
                performVolume(game: firstGame)
            } else if self == .swapScreen {
                Game.change(action: { _ in firstGame.swapScreen.toggle() })
                hideSheetInGaming()
            } else if self == .hideControls {
                let forceFullSkin = !(firstGameTimeConsumingValue ?? false)
                firstGame.updateExtra(key: ExtraKey.forceFullSkin.rawValue, value: forceFullSkin)
                PlayViewController.forceFullSkin(hideControls: forceFullSkin)
                hideSheetInGaming()
            } else if self == .rewind {
                firstGame.updateExtra(key: ExtraKey.rewind.rawValue, value: !(firstGameTimeConsumingValue ?? false))
                PlayViewController.updateRewind()
            } else if self == .tvHideSkin {
                let hideSkin = !(firstGameTimeConsumingValue ?? false)
                firstGame.updateExtra(key: ExtraKey.tvHideSkin.rawValue, value: hideSkin)
                PlayViewController.updateTVHideSkin()
                hideSheetInGaming()
            } else if self == .psvEnableRearTouch {
                let rear = !(firstGameTimeConsumingValue ?? false)
                firstGame.updateExtra(key: ExtraKey.psvEnableRearTouch.rawValue, value: rear)
                PlayViewController.updatePSVRearTouch()
            }
        } else {
            var selectedIndex: Int? = nil
            
            if games.allSatisfy({
                self == .jit && $0.jit == firstGame.jit ||
                self == .citraShader && $0.accurateShaders == firstGame.accurateShaders ||
                self == .citraRightEyeRender && $0.renderRightEye == firstGame.renderRightEye ||
                self == .pspTexture && ($0.getExtraBool(key: ExtraKey.pspTexture.rawValue) ?? false) == (firstGameTimeConsumingValue ?? false) ||
                self == .ndsMicrophone && ($0.getExtraBool(key: ExtraKey.microphone.rawValue) ?? false) == (firstGameTimeConsumingValue ?? false) ||
                self == .volume && $0.volume == firstGame.volume ||
                self == .swapScreen && $0.swapScreen == firstGame.swapScreen ||
                self == .hideControls && ($0.getExtraBool(key: ExtraKey.forceFullSkin.rawValue) ?? false) == (firstGameTimeConsumingValue ?? false) ||
                self == .rewind && ($0.getExtraBool(key: ExtraKey.rewind.rawValue) ?? false) == (firstGameTimeConsumingValue ?? false) ||
                self == .tvHideSkin && ($0.getExtraBool(key: ExtraKey.tvHideSkin.rawValue) ?? false) == (firstGameTimeConsumingValue ?? false)
            }) {
                if self == .jit {
                    selectedIndex = firstGame.jit ? 0 : 1
                } else if self == .citraShader {
                    selectedIndex = firstGame.accurateShaders ? 0 : 1
                } else if self == .citraRightEyeRender {
                    selectedIndex = firstGame.renderRightEye ? 0 : 1
                } else if self == .pspTexture {
                    selectedIndex = (firstGameTimeConsumingValue ?? false) ? 0 : 1
                } else if self == .ndsMicrophone {
                    selectedIndex = (firstGameTimeConsumingValue ?? false) ? 0 : 1
                } else if self == .volume {
                    selectedIndex = firstGame.volume ? 0 : 1
                } else if self == .swapScreen {
                    selectedIndex = firstGame.swapScreen ? 0 : 1
                } else if self == .hideControls {
                    selectedIndex = (firstGameTimeConsumingValue ?? false) ? 0 : 1
                } else if self == .rewind {
                    selectedIndex = (firstGameTimeConsumingValue ?? false) ? 0 : 1
                } else if self == .tvHideSkin {
                    selectedIndex = (firstGameTimeConsumingValue ?? false) ? 0 : 1
                }
            }
            
            var options = [R.string.localizable.on(), R.string.localizable.off()]
            if self == .citraRightEyeRender {
                options = [R.string.localizable.enableTitle(), R.string.localizable.disableTitle()]
            }
            
            var detail: String? = nil
            if self == .jit {
                detail = R.string.localizable.jitMenuDesc()
            } else if self == .citraShader {
                detail = R.string.localizable.shaderModeDesc()
            } else if self == .citraRightEyeRender {
                detail = R.string.localizable.renderRightEyeDesc()
            } else if self == .pspTexture {
                detail = R.string.localizable.textureReplacement()
            } else if self == .ndsMicrophone {
                detail = R.string.localizable.microphoneTips()
            } else if self == .rewind {
                detail = R.string.localizable.rewindDesc()
            } else if self == .tvHideSkin {
                detail = R.string.localizable.tvHideSkinDetail()
            }
            
            OptionsSheetView.show(icon: icon,
                                  title: title,
                                  detail: detail,
                                  options: options,
                                  selectedIndex: selectedIndex,
                                  completion: { index in
                if let index {
                    for game in games {
                        if self == .jit {
                            Game.change(action: { _ in game.jit = index == 0 })
                        } else if self == .citraShader {
                            Game.change(action: { _ in game.accurateShaders = index == 0 })
                        } else if self == .citraRightEyeRender {
                            Game.change(action: { _ in game.renderRightEye = index == 0 })
                        } else if self == .pspTexture {
                            game.updateExtra(key: ExtraKey.pspTexture.rawValue, value: index == 0)
                        } else if self == .ndsSystemType {
                            game.updateExtra(key: ExtraKey.microphone.rawValue, value: index == 0)
                        } else if self == .volume {
                            Game.change(action: { _ in game.volume = index == 0 })
                        } else if self == .swapScreen {
                            Game.change(action: { _ in game.swapScreen = index == 0 })
                        } else if self == .ndsSystemType {
                            game.forceFullSkin = index == 0
                            game.updateExtra(key: ExtraKey.forceFullSkin.rawValue, value: index == 0)
                        } else if self == .rewind {
                            game.updateExtra(key: ExtraKey.rewind.rawValue, value: index == 0)
                        } else if self == .tvHideSkin {
                            game.updateExtra(key: ExtraKey.tvHideSkin.rawValue, value: index == 0)
                        }
                    }
                    if self == .tvHideSkin {
                        PlayViewController.updateTVHideSkin()
                        hideSheetInGaming()
                    }
                    accessoryChange?()
                    if games.allSatisfy({ $0.isDolphinCore }) {
                        reloadAll?()
                    }
                }
            })
        }
    }
    
    private func performDualScreenPosition(with games: [Game],
                                           accessoryChange: (() -> Void)? = nil) {
        guard let firstGame = games.first else { return }
        var size = firstGame.dualScreenSize
        var corner = firstGame.dualScreenCorner

        func page() -> ASListPage {
            let sizeCells = GameOption.DualScreenSize.allCases.map {
                ASListPage.Cell.iconTitleDetailRadioCell(title: $0.title, isSelected: $0 == size)
            }
            let cornerCells = GameOption.DualScreenCorner.allCases.map {
                ASListPage.Cell.iconTitleDetailRadioCell(title: $0.title, isSelected: $0 == corner)
            }
            return ASListPage(navigation: .defaultNavigation(title: title, titleIcon: icon),
                              sections: [
                                .init(cells: sizeCells,
                                      header: .texts([
                                        .smallText(firstGame.isMeloCafeCore ? R.string.localizable.cafeSecondaryScreenDetail() : R.string.localizable.dualScreenPositionDetail(), numberOfLines: 0),
                                        .mediumText(R.string.localizable.dualScreenSizeGroup(), color: R.Color.LabelSecondary)
                                      ], pin: false)),
                                .init(cells: cornerCells,
                                      header: .texts([
                                        .mediumText(R.string.localizable.dualScreenPositionGroup(), color: R.Color.LabelSecondary)
                                      ], pin: false))
                              ])
        }

        func apply() {
            games.forEach {
                $0.updateExtra(key: ExtraKey.dualScreenSize.rawValue, value: size.rawValue)
                $0.updateExtra(key: ExtraKey.dualScreenPosition.rawValue, value: corner.rawValue)
            }
            accessoryChange?()
            if PlayViewController.isGaming {
                PlayViewController.updateDualScreenViews()
            }
        }

        pauseEmulationIfNeed()
        ASSheetView.show(.init(style: .listPage(page())), action: { action, updation in
            if action.listPageValue?.navigationValue?.isTapClose == true {
                return .dismiss()
            }
            guard let indexPath = action.listPageValue?.normalItemValue?.indexPath else {
                return .dismiss()
            }
            if indexPath.section == 0, let next = GameOption.DualScreenSize(rawValue: indexPath.row) {
                size = next
            } else if indexPath.section == 1, let next = GameOption.DualScreenCorner(rawValue: indexPath.row) {
                corner = next
            } else {
                return .none
            }
            apply()
            updation?(.listPage(page()))
            return .none
        }, dismiss: {
            resumeEmulationIfNeed()
        })
    }

    private func performStringAction(with games: [Game],
                                     in scene: UIWindowScene?,
                                     accessoryChange: (() -> Void)? = nil) {
        guard let firstGame = games.first else { return }
        
        var options = [String]()
        var symbianDevices = [LibretroSymbianDevice]()
        var detail: String? = nil
        if self == .azaharEmulationAccuracy {
            options = ["HLE", "LLE"]
            detail = R.string.localizable.emulationAccuracyDesc()
        } else if self == .pspRenderer {
            options = ["Automatic", "OpenGL", "Vulkan"]
        } else if self == .ps1ControllerMode {
            options = [R.Strings.PSXDualShock, R.Strings.PSXController]
            detail = R.string.localizable.analogModeDesc()
        } else if self == .ps1Renderer {
            options = ["Hardware", "Software"]
            detail = R.string.localizable.rendererDesc()
        } else if self == .n64RdpPlugin {
            options = ["GLideN64", "ParaLLEl-RDP"]
            detail = R.string.localizable.n64RDPDesc()
        } else if self == .ndsSystemType {
            options = ["DS", "DSi"]
            detail = R.string.localizable.ndsSystemTypeDesc()
        } else if self == .clownMDTvStandard {
            options = ["NTSC (59.94HZ)", "PAL (50HZ)"]
            detail = R.string.localizable.tvStandard()
        } else if self == .snesVRAM {
            options = [R.string.localizable.enableTitle(), R.string.localizable.disableTitle()]
            detail = R.string.localizable.snesvramEnable()
        } else if self == .fastForward {
            options = GameOption.FastForwardSpeed.allCases.map({ $0.title })
        } else if self == .haptic {
            options = GameOption.HapticType.allCases.map({ $0.title })
        } else if self == .orientation {
            options = GameOption.OrientationType.allCases.map({ $0.title })
        } else if self == .resolution {
            if firstGame.gameType == .ps1 {
                options = GameOption.Resolution.AllResolutionTitleForPS1
            } else if firstGame.gameType == .ps2 {
                options = GameOption.Resolution.ResolutionForPS2.map(\.title)
            } else if firstGame.isN64ParaLLEl {
                options = GameOption.Resolution.AllResolutionTitleForN64ParaLLEl
            } else {
                options = GameOption.Resolution.allCases.filter({ $0 != .undefine }).map({ $0.title })
            }
        } else if self == .palette {
            if firstGame.gameType == .vb {
                options = GameOption.Palette.AllPaletteTitleForVB
                
            } else if firstGame.gameType == .pm {
                options = GameOption.Palette.AllPaletteTitleForPM
                
            } else if firstGame.gameType == .gb {
                if firstGame.defaultCore == 0 {
                    //Gambatte
                    options = GameOption.Palette.allCases.map({ $0.optionForGambatte })
                    
                } else if firstGame.defaultCore == 1 || firstGame.defaultCore == 4 {
                    //mGBA. The core essence of pokedaisy is also the use of mGBA.
                    options = GameOption.Palette.allCases.map({ $0.optionForMGBA })
                    
                } else if firstGame.defaultCore == 2 {
                    options = GameOption.Palette.allCases.map({ $0.optionForVBAM })
                }
            } else if firstGame.effectiveGameType == .ws {
                options = GameOption.Palette.AllPaletteTitleForWS
            }
        } else if self == .swapDisk {
            if firstGame.gameType == .fds {
                options = [R.string.localizable.diskSideChange(), R.string.localizable.ejectDisk()]
            } else {
                if let diskInfo = firstGame.diskInfo {
                    options = (0..<diskInfo.diskCount).map({ "Disc \($0 + 1)" })
                }
            }
        } else if self == .airPlayScaling {
            options = GameOption.AirPlayScaling.allCases.map({ $0.title })
        } else if self == .tvScaling {
            options = GameOption.AirPlayScaling.allCases.map({ $0.title })
            detail = R.string.localizable.tvScalingDetail()
        } else if self == .tvLayout {
            options = GameOption.AirPlayLayout.allCases.map({ $0.title })
            detail = R.string.localizable.tvLayoutDetail()
        } else if self == .airPlayLayout {
            options = GameOption.AirPlayLayout.allCases.map({ $0.title })
            detail = R.string.localizable.airPlayLayoutTips()
        } else if self == .screenScaling {
            options = GameOption.ScreenScaling.allCases.map({ $0.title })
        } else if self == .symbianDevice {
            if let devices = LibretroCore.getSymbianDevices(),
                devices.count > 0 {
                symbianDevices = devices
                options = devices.map({ $0.model })
                detail = R.string.localizable.symbianOSFirmwareDesc()
            } else {
                UIView.makeToast(message: R.string.localizable.noFirmware())
                SymbianFirmwareView.show()
                return
            }
        } else if self == .wiiControllerMode {
            options = R.Strings.WiiControllers
            detail = R.string.localizable.wiimoteDesc()
        } else if self == .dolphinCpuCore {
            options = R.Strings.DolphinCPUs
            detail = R.string.localizable.dolphinCPUDesc()
        } else if self == .slowMotion {
            options = GameOption.SlowMotionSpeed.allCases.map({ $0.title })
            detail = R.string.localizable.slowMotionDesc()
        } else if self == .wswanRotation {
            options = [R.string.localizable.skinSegmentLandscapeTitle(), R.string.localizable.skinSegmentPortraitTitle()]
        }
        
        guard options.count > 0 else { return }
        
        var selectedIndex: Int? = nil
        if self == .swapDisk, firstGame.gameType != .fds {
            if let index = firstGame.diskInfo?.currentDiskIndex, options.indices.contains(index) {
                selectedIndex = index
            }
        } else if let accessory = accessory(for: games).chevronValue,
                  let accessoryString = accessory.string,
                  let index = options.firstIndex(where: { $0 == accessoryString }) {
            selectedIndex = index
        }
        pauseEmulationIfNeed()
        OptionsSheetView.show(icon: icon,
                              title: title,
                              detail: detail,
                              options: options,
                              selectedIndex: selectedIndex,
                              groupTogether: true,
                              completion: { index in
            if let index {
                if self == .azaharEmulationAccuracy {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.emulationAccuracy.rawValue, value: index)
                    })
                } else if self == .pspRenderer {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.pspRenderer.rawValue, value: index)
                    })
                } else if self == .ps1ControllerMode {
                    if PlayViewController.isGaming {
                        let isAnalog = firstGame.getExtraBool(key: ExtraKey.isAnalog.rawValue) ?? true
                        if (isAnalog && index == 1) || (!isAnalog && index == 0) {
                            PlayViewController.updateAnalogMode()
                        }
                        resumeEmulationIfNeed()
                    }
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.isAnalog.rawValue, value: index == 0)
                    })
                } else if self == .ps1Renderer {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.psxRenderer.rawValue, value: index == 0)
                    })
                } else if self == .n64RdpPlugin {
                    Game.change { realm in
                        games.forEach({
                            $0.resolution = .one
                        })
                    }
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.rdpPlugin.rawValue, value: index == 0)
                    })
                } else if self == .ndsSystemType {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.ndsSystemMode.rawValue, value: options[index])
                    })
                } else if self == .clownMDTvStandard {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.tvStandard.rawValue, value: index)
                    })
                } else if self == .clownMDTvStandard {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.tvStandard.rawValue, value: index)
                    })
                } else if self == .snesVRAM {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.snesVRAM.rawValue, value: index == 0)
                    })
                } else if self == .fastForward {
                    if let speed = GameOption.FastForwardSpeed(rawValue: index+1) {
                        performFastForward(games: games, speed: speed, in: scene)
                    }
                } else if self == .haptic {
                    if let haptic = GameOption.HapticType(rawValue: index) {
                        performHaptic(games: games, haptic: haptic)
                    }
                } else if self == .orientation {
                    if let orientation = GameOption.OrientationType(rawValue: index) {
                        performOrientation(games: games, orientation: orientation)
                    }
                } else if self == .resolution {
                    if let resolution = GameOption.Resolution(rawValue: index+1) {
                        performResolution(games: games, resolution: resolution)
                    }
                    
                } else if self == .palette {
                    if firstGame.effectiveGameType == .ws {
                        games.forEach({
                            $0.updateExtra(key: ExtraKey.wswanPalette.rawValue, value: index)
                        })
                        if PlayViewController.isGaming {
                            LibretroCore.sharedInstance().updateRunningCoreConfigs([
                                SpecialCoreOption.wswan_mono_palette.rawValue: GameOption.Palette.AllPaletteTitleForWS[index]
                            ], flush: false)
                        }
                        
                    } else {
                        if let palette = GameOption.Palette(rawValue: index) {
                            Game.change { realm in
                                games.forEach({
                                    if $0.pallete != palette {
                                        $0.pallete = palette
                                    }
                                })
                            }
                            if PlayViewController.isGaming {
                                if firstGame.gameType == .vb {
                                    LibretroCore.sharedInstance().updateConfig(EmulationCore.BeetleVB.name, key: SpecialCoreOption.vb_color_mode.rawValue, value: palette.paletteTitleForVB, reload: true)
                                } else if firstGame.gameType == .pm {
                                    LibretroCore.sharedInstance().updateConfig(EmulationCore.PokeMini.name, key: SpecialCoreOption.pokemini_palette.rawValue, value: palette.paletteTitleForPM, reload: true)
                                } else if firstGame.gameType == .gb {
                                    if firstGame.defaultCore == 0 {
                                        //Gambatte
                                        LibretroCore.sharedInstance().updateRunningCoreConfigs([
                                            SpecialCoreOption.gambatte_gb_colorization.rawValue: palette == .None ? "disabled" : "internal",
                                            SpecialCoreOption.gambatte_gb_internal_palette.rawValue: palette.optionForGambatte
                                        ], flush: false)
                                    } else if firstGame.defaultCore == 1 || firstGame.defaultCore == 4 {
                                        //mGBA
                                        LibretroCore.sharedInstance().updateRunningCoreConfigs([
                                            SpecialCoreOption.mgba_gb_colors.rawValue: palette.optionForMGBA
                                        ], flush: false)
                                    } else if firstGame.defaultCore == 2 {
                                        LibretroCore.sharedInstance().updateRunningCoreConfigs([
                                            SpecialCoreOption.vbam_palettes.rawValue: palette.optionForVBAM
                                        ], flush: false)
                                    }
                                }
                                resumeEmulationIfNeed()
                            }
                        }
                    }
                    
                } else if self == .swapDisk {
                    if firstGame.isPCSX2Core {
                        guard let playlist = PS2EmulatorBridge.shared.playlist(for: firstGame) else {
                            UIView.makeToast(message: R.string.localizable.insertDiscFailed())
                            resumeEmulationIfNeed()
                            return
                        }
                        playlist.change(to: index, game: firstGame) { success in
                            if success {
                                accessoryChange?()
                                UIView.makeToast(message: R.string.localizable.discInsert(index + 1))
                            } else {
                                UIView.makeToast(message: R.string.localizable.insertDiscFailed())
                            }
                            resumeEmulationIfNeed()
                        }
                        return
                    }
                    if firstGame.gameType == .fds {
                        if index == 0 {
                            //(FDS) Disk Side Change
                            UIView.makeToast(message: R.string.localizable.diskSideChange())
                            DispatchQueue.main.asyncAfter(delay: 1) {
                                LibretroCore.sharedInstance().press(.L1, playerIndex: 0)
                                DispatchQueue.main.asyncAfter(delay: 0.1) {
                                    LibretroCore.sharedInstance().release(.L1, playerIndex: 0)
                                }
                            }
                        } else {
                            //(FDS) Eject Disk
                            UIView.makeToast(message: R.string.localizable.ejectDisk())
                            DispatchQueue.main.asyncAfter(delay: 1) {
                                LibretroCore.sharedInstance().press(.R1, playerIndex: 0)
                                DispatchQueue.main.asyncAfter(delay: 0.1) {
                                    LibretroCore.sharedInstance().release(.R1, playerIndex: 0)
                                }
                            }
                        }
                        hideSheetInGaming()
                    } else {
                        LibretroCore.sharedInstance().setDiskIndex(UInt32(index), delay: needsTrayDelay(firstGame))
                        UIView.makeToast(message: R.string.localizable.discInsert(index + 1))
                    }
                    resumeEmulationIfNeed()
                    
                } else if self == .airPlayScaling {
                    if index != Settings.defalut.airPlayScaling.rawValue {
                        Settings.defalut.updateExtra(key: ExtraKey.airPlayScaling.rawValue, value: index)
                        PlayViewController.updateAirPlay()
                        if PlayViewController.isGaming {
                            UIView.makeToast(message: R.string.localizable.airPlayScaling() + ": " + Settings.defalut.airPlayScaling.title)
                        }
                        hideSheetInGaming()
                        resumeEmulationIfNeed()
                    }
                } else if self == .airPlayLayout {
                    if index != Settings.defalut.airPlayLayout.rawValue {
                        Settings.defalut.updateExtra(key: ExtraKey.airPlayLayout.rawValue, value: index)
                        PlayViewController.updateAirPlay()
                    }
                    if PlayViewController.isGaming {
                        UIView.makeToast(message: R.string.localizable.airPlayLayout() + ": " + Settings.defalut.airPlayLayout.title)
                    }
                    hideSheetInGaming()
                    resumeEmulationIfNeed()
                    
                } else if self == .tvScaling, let scaling = GameOption.AirPlayScaling(rawValue: index) {
                    games.forEach {
                        if $0.tvScaling != scaling {
                            $0.updateExtra(key: ExtraKey.tvScaling.rawValue, value: index)
                        }
                    }
                    // Saved either way. The picture only moves while Hide Skin is on.
                    if PlayViewController.isGaming, firstGame.tvHideSkin {
                        PlayViewController.updateTVScaling()
                        UIView.makeToast(message: R.string.localizable.tvScaling() + ": " + scaling.title)
                        hideSheetInGaming()
                    }
                    resumeEmulationIfNeed()
                    
                } else if self == .tvLayout, let layout = GameOption.AirPlayLayout(rawValue: index) {
                    games.forEach {
                        if $0.tvLayout != layout {
                            $0.updateExtra(key: ExtraKey.tvLayout.rawValue, value: index)
                        }
                    }
                    // Saved either way. The two screens only move while Hide Skin is on.
                    if PlayViewController.isGaming, firstGame.tvHideSkin {
                        PlayViewController.updateTVLayout()
                        UIView.makeToast(message: R.string.localizable.tvLayout() + ": " + layout.title)
                        hideSheetInGaming()
                    }
                    resumeEmulationIfNeed()
                    
                } else if self == .screenScaling {
                    if let screenScaling = GameOption.ScreenScaling(rawValue: index) {
                        games.forEach({
                            if $0.screenScaling != screenScaling {
                                $0.updateExtra(key: ExtraKey.screenScaling.rawValue, value: index)
                            }
                        })
                        PlayViewController.updateScreenScaling()
                        if PlayViewController.isGaming {
                            UIView.makeToast(message: R.string.localizable.screenScaling() + ": " + firstGame.screenScaling.title)
                        }
                        hideSheetInGaming()
                        resumeEmulationIfNeed()
                    }
                } else if self == .symbianDevice {
                    let device = symbianDevices[index]
                    games.forEach({
                        $0.updateSymbianGame(device: device, changeSkin: true)
                    })
                } else if self == .wiiControllerMode {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.wiiController.rawValue, value: index)
                    })
                    if PlayViewController.isGaming {
                        let wiiController = firstGame.getExtraInt(key: ExtraKey.wiiController.rawValue) ?? 0
                        let controllerType = LibretroWiiController(rawValue: wiiController) ?? .classicPro
                        let realm = Database.realm
                        if let currentSkinID = PlayViewController.currentSkinID,
                           let skin = realm.object(ofType: Skin.self, forPrimaryKey: currentSkinID) {
                            if !controllerType.usesWiimoteSkin, skin.skinType != .default {
                                PlayViewController.updateSkin()
                            } else if controllerType.usesWiimoteSkin, skin.skinType == .default {
                                PlayViewController.updateSkin()
                            }
                            
                        }
                        PlayViewController.updateWiiController()
                        resumeEmulationIfNeed()
                    }
                } else if self == .dolphinCpuCore {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.dolphinManicInterpreter.rawValue, value: index == 0)
                    })
                } else if self == .slowMotion {
                    if let speed = GameOption.SlowMotionSpeed(rawValue: index) {
                        performSlowMotion(games: games, speed: speed, in: scene)
                    }
                } else if self == .wswanRotation {
                    games.forEach({
                        $0.updateExtra(key: ExtraKey.wswanRotation.rawValue, value: index)
                    })
                    if PlayViewController.isGaming {
                        LibretroCore.sharedInstance().updateRunningCoreConfigs([
                            SpecialCoreOption.wswan_rotate_display.rawValue: index == 0 ? "landscape" : "portrait"
                        ], flush: false)
                    }
                }
                accessoryChange?()
            } else {
                resumeEmulationIfNeed()
            }
        })
    }
    
    private func performFastForward(games: [Game],
                                    speed: GameOption.FastForwardSpeed,
                                    in scene: UIWindowScene?) {
        guard let firstGame = games.first else { return }
        if !PurchaseManager.isMember && speed.rawValue > GameOption.FastForwardSpeed.two.rawValue {
            pauseEmulationIfNeed()
            
            UIView.makeAlert(identifier: R.Strings.PlayPurchaseAlertIdentifier,
                             detail: R.string.localizable.fastForwardSpeedLimit(),
                             cancelTitle: R.string.localizable.resetSpeed(),
                             confirmTitle: R.string.localizable.goToUpgrade(),
                             confirmAutoHide: false, cancelAction: {
                performFastForward(games: games, speed: .one, in: scene)
                resumeEmulationIfNeed()
            }, confirmAction: {
                topViewController(in: scene)?.present(PurchaseViewController(), animated: true)
            }, hideAction: { type in
                if type == .other {
                    resumeEmulationIfNeed()
                }
            })
        } else {
            let slowKey = ExtraKey.slowMotionSpeed.rawValue
            Game.change { _ in
                for game in games {
                    game.speed = speed
                    if let extras = game.extras, (game.getExtraInt(key: slowKey) ?? 0) != 0,
                       let updated = Game.updateExtra(extras: extras, key: slowKey, value: GameOption.SlowMotionSpeed.off.rawValue) {
                        game.extras = updated
                    }
                }
            }
            if PlayViewController.isGaming {
                if firstGame.gameType == .ps1, firstGame.defaultCore == 0 {
                    pauseEmulationIfNeed()
                }
                PlayViewController.updateFastforward(speed: speed)
                if firstGame.gameType == .ps1, firstGame.defaultCore == 0 {
                    resumeEmulationIfNeed()
                }
                UIView.makeToast(message: speed == .one ? R.string.localizable.gameSettingFastForwardResume() : speed.title, identifier: "gameSpeed")
            }
        }
    }
    
    private func performVolume(game: Game) {
        Game.change(action: { _ in game.volume.toggle() })
        if !GameOptionsView.hasShownInstance {
            PlayViewController.updateAudio()
        }
        if PlayViewController.isGaming {
            UIView.makeToast(message: game.volume ? R.string.localizable.volumeOn(): R.string.localizable.volumeOff(), identifier: "gameVolume")
        }
    }
    
    private func performHaptic(games: [Game], haptic: GameOption.HapticType) {
        switch haptic {
        case .off:
            break
        case .soft:
            Haptic.impact(.soft).generate()
        case .light:
            Haptic.impact(.light).generate()
        case .medium:
            Haptic.impact(.medium).generate()
        case .heavy:
            Haptic.impact(.heavy).generate()
        case .rigid:
            Haptic.impact(.rigid).generate()
        }
        
        Game.change { realm in
            games.forEach({
                if $0.haptic != haptic {
                    $0.haptic = haptic
                }
            })
        }
        
        if PlayViewController.isGaming {
            UIView.makeToast(message: haptic.title, identifier: "hapticType")
            resumeEmulationIfNeed()
        }
    }
    
    private func performOrientation(games: [Game], orientation: GameOption.OrientationType) {
        Game.change { realm in
            games.forEach({
                if $0.orientation != orientation {
                    $0.orientation = orientation
                }
            })
        }
        if PlayViewController.isGaming {
            DispatchQueue.main.asyncAfter(delay: 0.5) {
                UIView.makeToast(message: orientation.title)
                resumeEmulationIfNeed()
            }
        }
    }
    
    private func performResolution(games: [Game], resolution: GameOption.Resolution) {
        guard let firstGame = games.first else { return }
        Game.change { realm in
            games.forEach({
                if $0.resolution != resolution {
                    $0.resolution = resolution
                }
            })
        }
        PlayViewController.updateResolution(resolution)
        let message: String
        if firstGame.gameType == .ps1 && firstGame.defaultCore == 0 {
            message = R.string.localizable.gameSettingResolution(resolution.resolutionTitleForPS1)
        } else if firstGame.isN64ParaLLEl {
            message = R.string.localizable.gameSettingResolution(resolution.resolutionTitleForN64ParaLLEl)
        } else {
            message = resolution.title
        }
        UIView.makeToast(message: message, identifier: "resolution")
        resumeEmulationIfNeed()
    }
    
    private var isGameOptionViewShow: Bool {
        return GameOptionsView.hasShownInstance
    }
    
    private func pauseEmulationIfNeed() {
        if !isGameOptionViewShow {
            PlayViewController.pauseEmulationIfNeed()
        }
    }
    
    private func resumeEmulationIfNeed() {
        if !isGameOptionViewShow {
            PlayViewController.resumeEmulationAndHandleAudio()
        }
    }
    
    private func hideSheetInGaming(hideAll: Bool = true) {
        if PlayViewController.isGaming {
            if hideAll {
                UIView.hideAllAlert()
            } else {
                if GameOptionsView.hasShownInstance {
                    SheetProvider.findAll().last?.pop()
                }
            }
        }
    }
    
    private func showSaveTipsIfNeed(games: [Game]) -> Bool {
        var tips: String? = nil
        if games.contains(where: { $0.isDolphinCore }) {
            tips = R.string.localizable.dolphinSaveTips()
        } else if games.contains(where: { $0.gameType == .symbian }) {
            tips = R.string.localizable.symbianSaveTips()
        } else if games.contains(where: { $0.gameType == .dc || $0.isSegaArcade }) {
            tips = R.string.localizable.dcSaveTips()
        } else if games.contains(where: { $0.gameType == .doom }) {
            tips = R.string.localizable.doomSaveTips()
        } else if games.contains(where: { $0.gameType == .ps2 }) {
            let ps2Games = games.filter { $0.gameType == .ps2 }
            var paths = [String]()
            if ps2Games.contains(where: { !$0.isARMSX2Core }) {
                paths.append(R.string.localizable.ps2SaveTips())
            }
            if ps2Games.contains(where: { $0.isARMSX2Core }) {
                paths.append(R.string.localizable.armsSaveTips())
            }
            tips = paths.joined(separator: "\n")
        } else if games.contains(where: { $0.isMeloCafeCore }) {
            tips = R.string.localizable.cafeSaveTips()
        }
        if let tips {
            UIView.makeAlert(title: R.string.localizable.focusShortcutsTips(),
                             detail: tips,
                             cancelTitle: R.string.localizable.gotIt())
            return true
        } else {
            return false
        }
    }
    
    func showSecondPromptIfNeed(continued: (() -> Void)? = nil) {
        if (self == .quit || self == .reload || self == .quickLoadState) &&
            !UserDefaults.standard.bool(forKey: R.DefaultKey.DisableSecondPrompt) {
            UIView.makeAlert(title: R.string.localizable.headsUp(),
                             detail: R.string.localizable.continuedAlert(self.title),
                             cancelTitle: R.string.localizable.dontshowAgain(),
                             confirmTitle: R.string.localizable.confirmTitle(),
                             cancelAction: {
                UserDefaults.standard.setValue(true, forKey: R.DefaultKey.DisableSecondPrompt)
            }, confirmAction: {
                continued?()
            })
        } else {
            continued?()
        }
    }
    
    private func performSlowMotion(games: [Game],
                                   speed: GameOption.SlowMotionSpeed,
                                   in scene: UIWindowScene?) {
        guard games.count > 0 else { return }
        if !PurchaseManager.isMember && speed.rawValue > GameOption.SlowMotionSpeed.two.rawValue {
            pauseEmulationIfNeed()
            
            UIView.makeAlert(identifier: R.Strings.PlayPurchaseAlertIdentifier,
                             detail: R.string.localizable.slowMotionSpeedLimit(),
                             cancelTitle: R.string.localizable.resetSpeed(),
                             confirmTitle: R.string.localizable.goToUpgrade(),
                             confirmAutoHide: false, cancelAction: {
                performSlowMotion(games: games, speed: .off, in: scene)
                resumeEmulationIfNeed()
            }, confirmAction: {
                topViewController(in: scene)?.present(PurchaseViewController(), animated: true)
            }, hideAction: { type in
                if type == .other {
                    resumeEmulationIfNeed()
                }
            })
        } else {
            Game.change { _ in
                games.forEach { $0.speed = .one }
            }
            games.forEach({
                $0.updateExtra(key: ExtraKey.slowMotionSpeed.rawValue,
                               value: speed.rawValue)
            })
            if PlayViewController.isGaming {
                PlayViewController.updateFastforward(speed: .one)
                UIView.makeToast(message: speed == .off ? R.string.localizable.gameSettingFastForwardResume() : speed.title, identifier: "gameSpeed")
            }
        }
    }
}
