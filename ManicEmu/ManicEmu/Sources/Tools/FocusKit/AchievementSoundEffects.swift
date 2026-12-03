//
//  AchievementSoundEffects.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/12/3.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import AudioToolbox
import UniformTypeIdentifiers

/// RetroAchievements cues. Mixes with other audio and follows the hardware mute switch.
final class AchievementSoundEffects {
    static let shared = AchievementSoundEffects()

    enum Cue: Hashable {
        case info
        case unlock
        case submit

        /// Bundled file inside each sound pack.
        var fileName: String {
            switch self {
            case .info: return "open.caf"
            case .unlock: return "achievement.caf"
            case .submit: return "info.caf"
            }
        }

        var storageKey: String {
            switch self {
            case .info: return ExtraKey.achievementsInfoSound.rawValue
            case .unlock: return ExtraKey.achievementsUnlockSound.rawValue
            case .submit: return ExtraKey.achievementsSubmitSound.rawValue
            }
        }

        var title: String {
            switch self {
            case .info: return R.string.localizable.achievementsInfoSound()
            case .unlock: return R.string.localizable.achievementsUnlockSound()
            case .submit: return R.string.localizable.achievementsSubmitSound()
            }
        }

        /// When this cue plays during a game.
        var detail: String {
            switch self {
            case .info: return R.string.localizable.achievementsInfoSoundDetail()
            case .unlock: return R.string.localizable.achievementsUnlockSoundDetail()
            case .submit: return R.string.localizable.achievementsSubmitSoundDetail()
            }
        }

        /// Folder under Assets/SoundEffects for files the user imports for this cue.
        var customDirectoryName: String {
            switch self {
            case .info: return "info"
            case .unlock: return "unlock"
            case .submit: return "submit"
            }
        }
    }

    struct Pack {
        let name: String
        let directoryURL: URL
    }

    /// One selectable sound. Built-in packs and imported files share this shape.
    struct Sound {
        let name: String
        let fileURL: URL
        let detail: String?
    }

    static let allowedExtensions: Set<String> = ["caf", "aif", "aiff", "aifc", "wav"]
    static let customDirectoryName = "SoundEffects"

    /// CAF, AIFF, and WAV. AudioServicesCreateSystemSoundID only opens these containers.
    static var importTypes: [UTType] {
        var types: [UTType] = [.wav, .aiff]
        for ext in ["caf", "aif", "aifc"] {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        return types
    }

    private static let disabledStoredValue = ""

    private var loadedSounds: [Cue: (packName: String, soundID: SystemSoundID)] = [:]

    private init() {}

    func packs(for cue: Cue) -> [Pack] {
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: FocusSoundEffects.shared.directoryPath),
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            return []
        }
        return urls.compactMap { url -> Pack? in
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDirectory else { return nil }
            guard FileManager.default.fileExists(atPath: url.appendingPathComponent(cue.fileName).path) else { return nil }
            return Pack(name: url.lastPathComponent, directoryURL: url)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func builtInSounds(for cue: Cue) -> [Sound] {
        packs(for: cue).map { pack in
            Sound(name: pack.name,
                  fileURL: pack.directoryURL.appendingPathComponent(cue.fileName),
                  detail: FocusSoundEffects.licenseDetail)
        }
    }

    func customSounds(for cue: Cue) -> [Sound] {
        let directory = customDirectoryURL(for: cue)
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: directory,
                                                               includingPropertiesForKeys: [.isRegularFileKey],
                                                               options: [.skipsHiddenFiles])
        } catch {
            return []
        }
        return urls.compactMap { url -> Sound? in
            let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isRegular, Self.allowedExtensions.contains(url.pathExtension.lowercased()) else { return nil }
            return Sound(name: url.lastPathComponent, fileURL: url, detail: nil)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Copies imported files into this cue's Assets/SoundEffects folder. Same names replace existing files.
    func importFiles(_ urls: [URL], cue: Cue) {
        let directory = customDirectoryURL(for: cue)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for url in urls {
            let fileName = url.lastPathComponent
            guard Self.allowedExtensions.contains(url.pathExtension.lowercased()),
                  !fileName.isEmpty,
                  !fileName.contains("/") else { continue }
            let destination = directory.appendingPathComponent(fileName)
            try? FileManager.safeCopyItem(at: url, to: destination, shouldReplace: true)
        }
        if let loaded = loadedSounds.removeValue(forKey: cue), loaded.soundID != 0 {
            AudioServicesDisposeSystemSoundID(loaded.soundID)
        }
    }

    /// `nil` means this cue is turned off. A missing extra uses the default pack.
    func selectedPackName(for cue: Cue) -> String? {
        guard let stored = Settings.defalut.getExtraString(key: cue.storageKey) else {
            return FocusSoundEffects.defaultPackName
        }
        if stored == Self.disabledStoredValue {
            return nil
        }
        return stored
    }

    func displayName(for cue: Cue) -> String {
        selectedPackName(for: cue) ?? R.string.localizable.off()
    }

    func select(packName: String?, cue: Cue) {
        Settings.defalut.updateExtra(key: cue.storageKey, value: packName ?? Self.disabledStoredValue)
    }

    /// Plays the pack stored for this cue.
    func play(_ cue: Cue) {
        guard let packName = selectedPackName(for: cue) else { return }
        play(cue, packName: packName)
    }

    /// Plays one pack's file for this cue, including a preview of a pack that is not yet stored.
    func play(_ cue: Cue, packName: String) {
        let soundID = soundID(for: cue, packName: packName)
        guard soundID != 0 else { return }
        AudioServicesPlaySystemSound(soundID)
    }

    // MARK: - Private

    private func soundID(for cue: Cue, packName: String) -> SystemSoundID {
        if let loaded = loadedSounds[cue], loaded.packName == packName, loaded.soundID != 0 {
            return loaded.soundID
        }
        if let previous = loadedSounds.removeValue(forKey: cue), previous.soundID != 0 {
            AudioServicesDisposeSystemSoundID(previous.soundID)
        }
        guard let fileURL = fileURL(named: packName, cue: cue) else { return 0 }
        let url = fileURL as CFURL
        var soundID: SystemSoundID = 0
        let status = AudioServicesCreateSystemSoundID(url, &soundID)
        guard status == kAudioServicesNoError, soundID != 0 else {
            Log.error("[AchievementSoundEffects] failed to load \(packName) (\(status))")
            return 0
        }
        loadedSounds[cue] = (packName, soundID)
        return soundID
    }

    private func customDirectoryURL(for cue: Cue) -> URL {
        URL(fileURLWithPath: R.Path.Assets
            .appendingPathComponent(Self.customDirectoryName)
            .appendingPathComponent(cue.customDirectoryName))
    }

    /// Pack names have no extension, so an imported "zen.caf" does not hide the zen pack.
    private func fileURL(named name: String, cue: Cue) -> URL? {
        if let pack = packs(for: cue).first(where: { $0.name == name }) {
            return pack.directoryURL.appendingPathComponent(cue.fileName)
        }
        let fileURL = customDirectoryURL(for: cue).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return fileURL
    }
}
