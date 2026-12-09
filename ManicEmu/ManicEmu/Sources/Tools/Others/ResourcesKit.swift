//
//  ResourcesKit.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/3/22.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import ZipArchive
import ZIPFoundation

struct ResourcesKit {
    static func loadResources(completion: ((Bool)->Void)? = nil) {
        #if os(tvOS)
        loadTVResources(completion: completion)
        #else
        // Unzip the bundled encrypted resources into Library.
        
        //新版本更新需要强制刷新资源
        var forceRefresh = false
        if let systemCoreVersion = UserDefaults.standard.string(forKey: R.DefaultKey.SystemCoreVersion) {
            let appVersion = R.Config.AppVersion
            let appVersionNumber = UInt64(appVersion.replacingOccurrences(ofPattern: "\\.", withTemplate: ""))!
            let systemCoreVersionNumber = UInt64(systemCoreVersion.replacingOccurrences(ofPattern: "\\.", withTemplate: ""))!
            if systemCoreVersionNumber < appVersionNumber {
                //需要刷新
                try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: R.Path.Resource))
                forceRefresh = true
            } else {
                //检查一下build version是否更新
                let systemCoreBuildVersion = UserDefaults.standard.integer(forKey: R.DefaultKey.SystemCoreBuildVersion)
                let appBuildVersion = Int(R.Config.AppBuildVersion)!
                if appBuildVersion > systemCoreBuildVersion {
                    //build number增加，也需要进行资源刷新
                    try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: R.Path.Resource))
                    forceRefresh = true
                }
            }
        } else {
            //内容为空 则强制刷新
            try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: R.Path.Resource))
            forceRefresh = true
        }
//#if DEBUG
//        forceRefresh = true
//#endif
        
        if forceRefresh || !FileManager.default.fileExists(atPath: R.Path.Resource) || !FileManager.default.fileExists(atPath: R.Path.ExtrasDB) {
            //将3DS的文件从Library移到Document 暴露给用户使用
            if FileManager.default.fileExists(atPath: R.Path.Library.appendingPathComponent("3DS")),
               !FileManager.default.fileExists(atPath: R.Path.ThreeDS) {
                try? FileManager.safeMoveItem(at: URL(fileURLWithPath: R.Path.Library.appendingPathComponent("3DS")), to: URL(fileURLWithPath: R.Path.ThreeDS))
            }
            //重新将Documents/Datas/3DS/sdmc 转移回 Documents/3DS/sdmc
            try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: R.Path.ThreeDS.appendingPathComponent("sdmc_location.txt")))
            if !FileManager.default.fileExists(atPath: R.Path.ThreeDS.appendingPathComponent("sdmc")) {
                if FileManager.default.fileExists(atPath: R.Path.Data.appendingPathComponent("3DS/sdmc")) {
                    try? FileManager.safeMoveItem(at: URL(fileURLWithPath: R.Path.Data.appendingPathComponent("3DS/sdmc")),
                                                  to: URL(fileURLWithPath: R.Path.ThreeDS.appendingPathComponent("sdmc")),
                                                  shouldReplace: true)
                    try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: R.Path.Data.appendingPathComponent("3DS")))
                } else {
                    try? FileManager.default.createDirectory(atPath: R.Path.ThreeDS.appendingPathComponent("sdmc"),
                                                             withIntermediateDirectories: true)
                }
            }
            
            let resourceUrl = Bundle.main.url(forResource: "System", withExtension: "core")!
            Log.debug("开始解压资源:\(Date.now.timeIntervalSince1970ms)")
            try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: R.Path.Resource))
            SSZipArchive.unzipFile(atPath: resourceUrl.path, toDestination: R.Path.Resource, overwrite: true, password: nil, progressHandler: nil) { _, isSuccess, error in
                
                //处理复用皮肤
                let reuseCores = System.allCores.filter({ $0.gameType.reuseGameType() != $0.gameType })
                for reuse in reuseCores {
                    let templateStandardSkinPath = R.Path.Resource.appendingPathComponent("\(reuse.gameType.reuseGameType().localizedShortName).manicskin")
                    let newStandardSkinPath = R.Path.Resource.appendingPathComponent("\(reuse.name).manicskin")
                    do {
                        try FileManager.safeCopyItem(at: URL(fileURLWithPath: templateStandardSkinPath), to: URL(fileURLWithPath: newStandardSkinPath), shouldReplace: true)
                        let archive = try Archive(url: URL(fileURLWithPath: newStandardSkinPath), accessMode: .update)
                        if let oldInfoJson = archive["info.json"] {
                            try archive.remove(oldInfoJson)
                        }
                        try archive.addEntry(with: "info.json", fileURL: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("\(reuse.name).skininfo")))
                    } catch {
                        Log.debug("复用皮肤出错:\(error)")
                    }
                    
                    let templateFlexSkinPath = R.Path.Resource.appendingPathComponent("\(reuse.gameType.reuseGameType().localizedShortName)_FLEX.manicskin")
                    let newFlexSkinPath = R.Path.Resource.appendingPathComponent("\(reuse.name)_FLEX.manicskin")
                    do {
                        try FileManager.safeCopyItem(at: URL(fileURLWithPath: templateFlexSkinPath), to: URL(fileURLWithPath: newFlexSkinPath), shouldReplace: true)
                        let archive = try Archive(url: URL(fileURLWithPath: newFlexSkinPath), accessMode: .update)
                        if let oldInfoJson = archive["info.json"] {
                            try archive.remove(oldInfoJson)
                        }
                        try archive.addEntry(with: "info.json", fileURL: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("\(reuse.name)_FLEX.skininfo")))
                    } catch {
                        Log.debug("复用皮肤出错:\(error)")
                    }
                    
                    let templateKeyboardSkinPath = R.Path.Resource.appendingPathComponent("\(reuse.gameType.reuseGameType().localizedShortName)_KEYBOARD.manicskin")
                    let newKeyboardSkinPath = R.Path.Resource.appendingPathComponent("\(reuse.name)_KEYBOARD.manicskin")
                    let keyboardSkinInfoPath = R.Path.Resource.appendingPathComponent("\(reuse.name)_KEYBOARD.skininfo")
                    if FileManager.default.fileExists(atPath: templateKeyboardSkinPath),
                       FileManager.default.fileExists(atPath: keyboardSkinInfoPath) {
                        do {
                            try FileManager.safeCopyItem(at: URL(fileURLWithPath: templateKeyboardSkinPath), to: URL(fileURLWithPath: newKeyboardSkinPath), shouldReplace: true)
                            let archive = try Archive(url: URL(fileURLWithPath: newKeyboardSkinPath), accessMode: .update)
                            if let oldInfoJson = archive["info.json"] {
                                try archive.remove(oldInfoJson)
                            }
                            try archive.addEntry(with: "info.json", fileURL: URL(fileURLWithPath: keyboardSkinInfoPath))
                        } catch {
                            Log.debug("复用皮肤出错:\(error)")
                        }
                    }
                }
                
                // Provide dual-screen support for GB, GBC, and GBA by reusing the DS default skin.
                // Patch info.json in a memory archive so the whole skin is not copied to a temp zip first.
                func handlePokeDaisySkin(sourceData: Data, destinationPath: String, gameType: GameType) throws {
                    let destinationURL = URL(fileURLWithPath: destinationPath)
                    let archive = try Archive(data: sourceData, accessMode: .update)
                    guard let oldInfoJson = archive["info.json"] else {
                        try sourceData.write(to: destinationURL, options: .atomic)
                        return
                    }
                    var infoData = Data()
                    infoData.reserveCapacity(Int(oldInfoJson.uncompressedSize))
                    _ = try archive.extract(oldInfoJson) { infoData.append($0) }
                    guard let jsonString = infoData.string(encoding: .utf8) else {
                        Log.debug("gen \(gameType.localizedShortName) PokeDaisy Skin error")
                        try FileManager.safeRemoveItem(at: destinationURL)
                        return
                    }
                    // Replace the full identifier first. Replacing only the game type would leave ".standard" and collide with the default skin.
                    let newInfoJson = jsonString
                        .replacingOccurrences(of: "\(GameType.ds.rawValue).standard", with: "\(gameType.rawValue).pokedaisy")
                        .replacingOccurrences(of: GameType.ds.rawValue, with: gameType.rawValue)
                        .replacingOccurrences(of: "ManicEmu DS Skin Standard", with: "ManicEmu \(gameType.localizedShortName) PokeDaisy Skin")
                    let newInfoData = Data(newInfoJson.utf8)
                    try archive.remove(oldInfoJson)
                    try archive.addEntry(with: "info.json", type: .file, uncompressedSize: Int64(newInfoData.count)) { position, size in
                        newInfoData.subdata(in: Data.Index(position)..<Int(position) + size)
                    }
                    guard let updated = archive.data else {
                        Log.debug("gen \(gameType.localizedShortName) PokeDaisy Skin error")
                        try FileManager.safeRemoveItem(at: destinationURL)
                        return
                    }
                    try updated.write(to: destinationURL, options: .atomic)
                }
                do {
                    let sourceData = try Data(contentsOf: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("DS.manicskin")))
                    try handlePokeDaisySkin(sourceData: sourceData, destinationPath: R.Path.Resource.appendingPathComponent("GB_PokeDaisy.manicskin"), gameType: .gb)
                    try handlePokeDaisySkin(sourceData: sourceData, destinationPath: R.Path.Resource.appendingPathComponent("GBC_PokeDaisy.manicskin"), gameType: .gbc)
                    try handlePokeDaisySkin(sourceData: sourceData, destinationPath: R.Path.Resource.appendingPathComponent("GBA_PokeDaisy.manicskin"), gameType: .gba)
                } catch {
                    Log.debug("handle PokeDaisy Skin error:\(error)")
                }
                
                Log.debug("资源解压结束:\(Date.now.timeIntervalSince1970ms)")
                completion?(isSuccess)
                if isSuccess {
                    try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("seeddb.bin")), to: URL(fileURLWithPath: R.Path.ThreeDSSystemData.appendingPathComponent("seeddb.bin")), shouldReplace: true)
                    try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("shared_font.bin")), to: URL(fileURLWithPath: R.Path.ThreeDSSystemData.appendingPathComponent("shared_font.bin")), shouldReplace: true)
                    try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("shared_font_tw.bin")), to: URL(fileURLWithPath: R.Path.ThreeDSSystemData.appendingPathComponent("shared_font_tw.bin")), shouldReplace: true)
                    try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("shared_font_kr.bin")), to: URL(fileURLWithPath: R.Path.ThreeDSSystemData.appendingPathComponent("shared_font_kr.bin")), shouldReplace: true)
                    
                    // Copy Libretro resources into their runtime locations.
                    try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/info")), to: URL(fileURLWithPath: R.Path.Libretro.appendingPathComponent("info")), shouldReplace: true)
                    try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/autoconfig")), to: URL(fileURLWithPath: R.Path.Libretro.appendingPathComponent("autoconfig")), shouldReplace: true)
                    try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/shaders/default")), to: URL(fileURLWithPath: R.Path.ShaderDefault), shouldReplace: true)
                    try? FileManager.safeReplaceDirectory(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/system")), to: URL(fileURLWithPath: R.Path.System))
                    try? FileManager.safeReplaceDirectory(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/config")), to: URL(fileURLWithPath: R.Path.Libretro.appendingPathComponent("config")))
                    if !FileManager.default.fileExists(atPath: R.Path.AzaharConfig) {
                        try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.AzaharDefaultConfig), to: URL(fileURLWithPath: R.Path.AzaharConfig))
                    }
                    
                    try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.CitraDefaultConfig), to: URL(fileURLWithPath: R.Path.CitraConfig), shouldReplace: true)
                    
                    if let systemCoreVersion = UserDefaults.standard.string(forKey: R.DefaultKey.SystemCoreVersion) {
                        let systemCoreVersionNumber = UInt64(systemCoreVersion.replacingOccurrences(ofPattern: "\\.", withTemplate: ""))!
                        if systemCoreVersionNumber < 153 {
                            //适配PKSM 将存档位置进行调整
                            if let contents = try? FileManager.default.contentsOfDirectory(atPath: R.Path.Data) {
                                for content in contents {
                                    var newSaveUrl: URL? = nil
                                    if content.hasSuffix(".dsv") {
                                        //将dsv后缀改为srm
                                        newSaveUrl = URL(fileURLWithPath: R.Path.DSSavePath.appendingPathComponent("\(content.deletingPathExtension).srm"))
                                    } else if content.hasSuffix(".gba.sav") {
                                        //将.gba.sav 改成 .sav
                                        newSaveUrl = URL(fileURLWithPath: R.Path.GBASavePath.appendingPathComponent("\(content.replacingOccurrences(of: ".gba.sav", with: ".sav"))"))
                                    } else if content.hasSuffix(".gb.sav") {
                                        //将.gb.sav 改成 .sav
                                        //GB和GBC 都使用了.gb.sav的后缀格式，在这里需要将他们区分开
                                        let gameFileName = content.deletingPathExtension
                                        var isGBC = true
                                        if FileManager.default.fileExists(atPath: R.Path.Data.appendingPathComponent(gameFileName)), gameFileName.pathExtension.lowercased() == "gb" {
                                            isGBC = false
                                        }
                                        if isGBC {
                                            newSaveUrl = URL(fileURLWithPath: R.Path.GBCSavePath.appendingPathComponent("\(content.replacingOccurrences(of: ".gb.sav", with: ".sav"))"))
                                        } else {
                                            newSaveUrl = URL(fileURLWithPath: R.Path.GBSavePath.appendingPathComponent("\(content.replacingOccurrences(of: ".gb.sav", with: ".sav"))"))
                                        }
                                    }
                                    if let newSaveUrl {
                                        try? FileManager.safeMoveItem(at: URL(fileURLWithPath: R.Path.Data.appendingPathComponent(content)), to: newSaveUrl, shouldReplace: true)
                                    }
                                }
                            }
                        }
                        if systemCoreVersionNumber < 181 {
                            if let contents = try? FileManager.default.contentsOfDirectory(atPath: R.Path.Shaders) {
                                for content in contents {
                                    if content != "default" {
                                        try? FileManager.default.removeItem(atPath: R.Path.Shaders.appendingPathComponent(content))
                                    }
                                }
                            }
                        }
                        //升级1.8.3将DeSmuME核心的dsv存档全转转换为srm
                        if systemCoreVersionNumber < 183 {
                            if let contents = try? FileManager.default.contentsOfDirectory(atPath: R.Path.DSSavePath) {
                                for content in contents {
                                    if content.pathExtension.lowercased() == "dsv" {
                                        let contentUrl = URL(fileURLWithPath: R.Path.DSSavePath.appendingPathComponent(content))
                                        let newContentUrl = URL(fileURLWithPath: R.Path.DSSavePath.appendingPathComponent(content.deletingPathExtension + ".srm"))
                                        if FileManager.default.fileExists(atPath: newContentUrl.path) {
                                            continue
                                        } else {
                                            try? FileManager.safeMoveItem(at: contentUrl, to: newContentUrl)
                                        }
                                    }
                                }
                            }
                        }
                        
                        //remove GameList Background
                        if systemCoreVersionNumber < 200 {
                            try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: R.Path.Assets.appendingPathComponent("iphone_background.png")))
                            try? FileManager.safeRemoveItem(at: URL(fileURLWithPath: R.Path.Assets.appendingPathComponent("ipad_background.png")))
                        }
                        
                        //update psp fonts
                        if systemCoreVersionNumber < 201 {
                            try? FileManager.safeCopyItem(at: URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/system/PPSSPP/flash0/font/jpn0.pgf")),
                                                          to: URL(fileURLWithPath: R.Path.Document.appendingPathComponent("PPSSPP/PSP/NAND/flash0/font/jpn0.pgf")),
                                                          shouldReplace: true)
                        }
                    }
                    
                    Log.info("资源解压成功!")
                    UserDefaults.standard.set(R.Config.AppVersion, forKey: R.DefaultKey.SystemCoreVersion)
                    UserDefaults.standard.set(R.Config.AppBuildVersion, forKey: R.DefaultKey.SystemCoreBuildVersion)
                } else {
                    if let error = error {
                        Log.error("资源解压失败! error:\(error)")
                    } else {
                        Log.error("资源解压失败!")
                    }
                }
            }
        } else {
            completion?(true)
        }
        #endif
    }
    
    #if os(tvOS)
    /// Read-only Libretro assets (info) stay in SystemTV.
    /// Writable `system`, `config`, `autoconfig`, and `shaders/default` are seeded into
    /// Caches/Shared when missing (Caches purge) or when the app version/build advances.
    /// Playback loads presets from the runtime Shaders directory, so the bundled default set is copied there.
    private static func loadTVResources(completion: ((Bool)->Void)?) {
        let ready = FileManager.default.fileExists(atPath: R.Path.ExtrasDB)
            && FileManager.default.fileExists(atPath: R.Path.Resource.appendingPathComponent("Libretro/info"))
        guard ready else {
            Log.error("SystemTV resources missing from the app bundle at \(R.Path.Resource)")
            completion?(false)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            seedTVLibretroWritableAssetsIfNeeded()
            DispatchQueue.main.async { completion?(true) }
        }
    }
    
    private static func seedTVLibretroWritableAssetsIfNeeded() {
        let defaults = UserDefaults.standard
        let appVersion = R.Config.AppVersion
        let appBuild = Int(R.Config.AppBuildVersion) ?? 0
        var versionOutdated = true
        if let seededVersion = defaults.string(forKey: R.DefaultKey.SystemCoreVersion) {
            let seededNumber = UInt64(seededVersion.replacingOccurrences(ofPattern: "\\.", withTemplate: "")) ?? 0
            let appNumber = UInt64(appVersion.replacingOccurrences(ofPattern: "\\.", withTemplate: "")) ?? 0
            let seededBuild = defaults.integer(forKey: R.DefaultKey.SystemCoreBuildVersion)
            versionOutdated = seededNumber < appNumber || appBuild > seededBuild
        }
        
        let systemURL = URL(fileURLWithPath: R.Path.System)
        let configURL = URL(fileURLWithPath: R.Path.Libretro.appendingPathComponent("config"))
        let autoconfigURL = URL(fileURLWithPath: R.Path.Libretro.appendingPathComponent("autoconfig"))
        // Runtime destination. tvOS `R.Path.ShaderDefault` is the bundle path used for listing.
        let shaderDefaultURL = URL(fileURLWithPath: R.Path.Shaders.appendingPathComponent("default"))
        let bundledSystem = URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/system"))
        let bundledConfig = URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/config"))
        let bundledAutoconfig = URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/autoconfig"))
        let bundledShaderDefault = URL(fileURLWithPath: R.Path.Resource.appendingPathComponent("Libretro/shaders/default"))
        let fm = FileManager.default
        let systemMissing = !fm.fileExists(atPath: systemURL.path)
        let configMissing = !fm.fileExists(atPath: configURL.path)
        let autoconfigMissing = !fm.fileExists(atPath: autoconfigURL.path)
        let shaderDefaultMissing = !fm.fileExists(atPath: shaderDefaultURL.path)
        guard versionOutdated || systemMissing || configMissing || autoconfigMissing || shaderDefaultMissing else { return }
        
        Log.info("Seeding TV Libretro writable assets (versionOutdated:\(versionOutdated) systemMissing:\(systemMissing) configMissing:\(configMissing) autoconfigMissing:\(autoconfigMissing) shaderDefaultMissing:\(shaderDefaultMissing))")
        try? fm.createDirectory(atPath: R.Path.Libretro, withIntermediateDirectories: true)
        
        // Replace the shipped default set on update, and again after a Caches purge.
        if (versionOutdated || shaderDefaultMissing), fm.fileExists(atPath: bundledShaderDefault.path) {
            try? FileManager.safeCopyItem(at: bundledShaderDefault, to: shaderDefaultURL, shouldReplace: true)
        }
        
        // Merge updates shipped files and keeps user-only BIOS that are not in the bundle.
        if (versionOutdated || systemMissing), fm.fileExists(atPath: bundledSystem.path) {
            try? FileManager.safeMergeDirectories(srcURL: bundledSystem, dstURL: systemURL)
        }
        
        // Libretro may write new controller profiles here; merge keeps those extras.
        if (versionOutdated || autoconfigMissing), fm.fileExists(atPath: bundledAutoconfig.path) {
            try? FileManager.safeMergeDirectories(srcURL: bundledAutoconfig, dstURL: autoconfigURL)
        }
        
        if configMissing, fm.fileExists(atPath: bundledConfig.path) {
            try? FileManager.safeCopyItem(at: bundledConfig, to: configURL, shouldReplace: true)
        } else if versionOutdated, fm.fileExists(atPath: bundledConfig.path) {
            // Fill new default files only; do not overwrite user core .opt settings.
            try? mergeDirectoryPreservingExisting(from: bundledConfig, to: configURL)
        }
        
        if !fm.fileExists(atPath: R.Path.AzaharConfig),
           fm.fileExists(atPath: R.Path.AzaharDefaultConfig) {
            try? FileManager.safeCopyItem(
                at: URL(fileURLWithPath: R.Path.AzaharDefaultConfig),
                to: URL(fileURLWithPath: R.Path.AzaharConfig),
                shouldReplace: false
            )
        }
        
        defaults.set(appVersion, forKey: R.DefaultKey.SystemCoreVersion)
        defaults.set(R.Config.AppBuildVersion, forKey: R.DefaultKey.SystemCoreBuildVersion)
        Log.info("TV Libretro writable assets seeded")
    }
    
    /// Recursively copy files that are not already present under `dstURL`.
    private static func mergeDirectoryPreservingExisting(from srcURL: URL, to dstURL: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: srcURL.path) else { return }
        try FileManager.completePath(url: dstURL)
        let items = try fm.contentsOfDirectory(at: srcURL, includingPropertiesForKeys: [.isDirectoryKey], options: [])
        for item in items {
            let destItem = dstURL.appendingPathComponent(item.lastPathComponent)
            let isDirectory = (try item.resourceValues(forKeys: [.isDirectoryKey])).isDirectory ?? false
            if isDirectory {
                try mergeDirectoryPreservingExisting(from: item, to: destItem)
            } else if !fm.fileExists(atPath: destItem.path) {
                try FileManager.safeCopyItem(at: item, to: destItem, shouldReplace: false)
            }
        }
    }
    #endif
}
