//
//  PS2CoreSettings.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/27.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
#if !SIMULATOR
import PCSX2
#endif

/// Native cores share the platform and game preference format.
enum NativeCoreSettings {
    struct Choice {
        let value: String
        let title: String
    }

    struct Option {
        let section: String
        let key: String
        let title: String
        let detail: String
        let choices: [Choice]
        let fallback: String
        var storeKey: String { "\(section)|\(key)" }

        func label(for value: String) -> String {
            choices.first(where: { $0.value == value })?.title ?? value
        }
    }

    struct Group {
        let title: String
        let info: String
        let options: [Option]
    }

    static func gameConfigs(gameId: String, defaultCore: Int) -> [String: String] {
        Prefference.defalut.getPrefference(kind: .coreOptions,
                                           storeKey: .coreOptionsKey(gameId: gameId, defaultCore: defaultCore))?.coreOptionsValue ?? [:]
    }

    static func typeConfigs(gameType: GameType, defaultCore: Int) -> [String: String] {
        Prefference.defalut.getPrefference(kind: .coreOptions,
                                           storeKey: .coreOptionsKey(gameType: gameType, defaultCore: defaultCore))?.coreOptionsValue ?? [:]
    }

    static func storeGameConfigs(_ configs: [String: String], gameId: String, defaultCore: Int) {
        let storeKey = Prefference.StoreKey.coreOptionsKey(gameId: gameId, defaultCore: defaultCore)
        if configs.isEmpty {
            Prefference.defalut.deletePrefference(kind: .coreOptions, storeKey: storeKey)
        } else if let jsonString = configs.jsonString() {
            Prefference.defalut.storePrefference(kind: .coreOptions, storeKey: storeKey, storeValue: jsonString)
        }
    }

    static func storeTypeConfigs(_ configs: [String: String], gameType: GameType, defaultCore: Int) {
        let storeKey = Prefference.StoreKey.coreOptionsKey(gameType: gameType, defaultCore: defaultCore)
        if configs.isEmpty {
            Prefference.defalut.deletePrefference(kind: .coreOptions, storeKey: storeKey)
        } else if let jsonString = configs.jsonString() {
            Prefference.defalut.storePrefference(kind: .coreOptions, storeKey: storeKey, storeValue: jsonString)
        }
    }

    static func deleteGameConfigs(gameId: String, defaultCore: Int) {
        Prefference.defalut.deletePrefference(kind: .coreOptions,
                                              storeKey: .coreOptionsKey(gameId: gameId, defaultCore: defaultCore))
    }

    static func deleteTypeConfigs(gameType: GameType, defaultCore: Int) {
        Prefference.defalut.deletePrefference(kind: .coreOptions,
                                              storeKey: .coreOptionsKey(gameType: gameType, defaultCore: defaultCore))
    }

    static func decodeConfigs(_ json: String?) -> [String: String] {
        guard let json,
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return [:]
        }
        return dict
    }
}

/// PS2 advanced settings. Defaults come from the bundled pcsx2.ini, then platform Preference, then the game.
enum PS2CoreSettings {
    typealias Choice = NativeCoreSettings.Choice
    typealias Option = NativeCoreSettings.Option
    typealias Group = NativeCoreSettings.Group

    static let groups: [Group] = [
        Group(title: Ps2GroupGraphics, info: "", options: [
            flag("EmuCore/GS", "OsdShowSpeed", R.string.localizable.ps2Performance(), R.string.localizable.ps2PerformanceDetail(), false),
            pick("EmuCore/GS", "Renderer", Ps2OptRendererTitle, Ps2OptRendererDetail, "17", [
                .init(value: "17", title: Ps2ChoiceMetal),
                .init(value: "13", title: Ps2ChoiceSoftware)
            ]),
            pick("EmuCore/GS", "AspectRatio", Ps2OptAspectTitle, Ps2OptAspectDetail, "Stretch", [
                .init(value: "Stretch", title: Ps2ChoiceStretch),
                .init(value: "Auto 4:3/3:2", title: Ps2ChoiceAuto43),
                .init(value: "4:3", title: "4:3"),
                .init(value: "16:9", title: "16:9"),
                .init(value: "10:7", title: "10:7")
            ]),
            pick("EmuCore/GS", "FMVAspectRatioSwitch", Ps2OptFMVAspectTitle, Ps2OptFMVAspectDetail, "Off", [
                .init(value: "Off", title: Ps2ChoiceOff),
                .init(value: "Auto 4:3/3:2", title: Ps2ChoiceAuto43),
                .init(value: "4:3", title: "4:3"),
                .init(value: "16:9", title: "16:9"),
                .init(value: "10:7", title: "10:7")
            ]),
            pick("EmuCore/GS", "deinterlace_mode", Ps2OptDeinterlaceTitle, Ps2OptDeinterlaceDetail, "0", [
                .init(value: "0", title: Ps2ChoiceDeintAuto),
                .init(value: "1", title: Ps2ChoiceDeintNone),
                .init(value: "2", title: Ps2ChoiceWeaveTFF),
                .init(value: "3", title: Ps2ChoiceWeaveBFF),
                .init(value: "4", title: Ps2ChoiceBobTFF),
                .init(value: "5", title: Ps2ChoiceBobBFF),
                .init(value: "6", title: Ps2ChoiceBlendTFF),
                .init(value: "7", title: Ps2ChoiceBlendBFF),
                .init(value: "8", title: Ps2ChoiceAdaptTFF),
                .init(value: "9", title: Ps2ChoiceAdaptBFF)
            ]),
            flag("EmuCore/GS", "disable_interlace_offset", Ps2OptInterlaceOffsetTitle, Ps2OptInterlaceOffsetDetail, false),
            pick("EmuCore/GS", "linear_present_mode", Ps2OptBilinearTitle, Ps2OptBilinearDetail, "1", [
                .init(value: "0", title: Ps2ChoiceOff),
                .init(value: "1", title: Ps2ChoiceBilinearSmooth),
                .init(value: "2", title: Ps2ChoiceBilinearSharp)
            ]),
            flag("EmuCore/GS", "IntegerScaling", Ps2OptIntegerTitle, Ps2OptIntegerDetail, false),
            flag("EmuCore/GS", "pcrtc_overscan", Ps2OptOverscanTitle, Ps2OptOverscanDetail, false),
            flag("EmuCore/GS", "pcrtc_antiblur", Ps2OptAntiBlurTitle, Ps2OptAntiBlurDetail, true),
            pick("EmuCore/GS", "filter", Ps2OptTextureFilterTitle, Ps2OptTextureFilterDetail, "2", [
                .init(value: "0", title: Ps2ChoiceNearest),
                .init(value: "1", title: Ps2ChoiceBilinearForced),
                .init(value: "2", title: Ps2ChoiceBilinearPS2),
                .init(value: "3", title: Ps2ChoiceBilinearSprite)
            ]),
            pick("EmuCore/GS", "TriFilter", Ps2OptTrilinearTitle, Ps2OptTrilinearDetail, "-1", [
                .init(value: "-1", title: Ps2ChoiceAutomaticDefault),
                .init(value: "0", title: Ps2ChoiceOffNone),
                .init(value: "1", title: Ps2ChoiceTrilinearPS2),
                .init(value: "2", title: Ps2ChoiceTrilinearForced)
            ]),
            pick("EmuCore/GS", "MaxAnisotropy", Ps2OptAnisotropyTitle, Ps2OptAnisotropyDetail, "0", [
                .init(value: "0", title: Ps2ChoiceOffDefault),
                .init(value: "2", title: Ps2Choice2x),
                .init(value: "4", title: Ps2Choice4x),
                .init(value: "8", title: Ps2Choice8x),
                .init(value: "16", title: Ps2Choice16x)
            ]),
            pick("EmuCore/GS", "dithering_ps2", Ps2OptDitherTitle, Ps2OptDitherDetail, "2", [
                .init(value: "0", title: Ps2ChoiceOff),
                .init(value: "1", title: Ps2ChoiceScaled),
                .init(value: "2", title: Ps2ChoiceUnscaled),
                .init(value: "3", title: Ps2ChoiceForce32)
            ]),
            pick("EmuCore/GS", "accurate_blending_unit", Ps2OptBlendingTitle, Ps2OptBlendingDetail, "1", [
                .init(value: "0", title: Ps2ChoiceMinimum),
                .init(value: "1", title: Ps2ChoiceBasic),
                .init(value: "2", title: Ps2ChoiceMedium),
                .init(value: "3", title: Ps2ChoiceHigh),
                .init(value: "4", title: Ps2ChoiceFullSlow),
                .init(value: "5", title: Ps2ChoiceMaximumSlow)
            ]),
            flag("EmuCore/GS", "hw_mipmap", Ps2OptMipmapTitle, Ps2OptMipmapDetail, true),
            flag("EmuCore/GS", "fxaa", Ps2OptFXAATitle, Ps2OptFXAADetail, false),
            pick("EmuCore/GS", "CASMode", Ps2OptCASTitle, Ps2OptCASDetail, "0", [
                .init(value: "0", title: Ps2ChoiceNoneDefault),
                .init(value: "1", title: Ps2ChoiceCASSharp),
                .init(value: "2", title: Ps2ChoiceCASResize)
            ]),
            span("EmuCore/GS", "CASSharpness", Ps2OptSharpnessTitle, Ps2OptSharpnessDetail, 0...100, 50, "%"),
            flag("EmuCore/GS", "ShadeBoost", Ps2OptShadeBoostTitle, Ps2OptShadeBoostDetail, false),
            span("EmuCore/GS", "ShadeBoost_Brightness", Ps2OptBrightnessTitle, Ps2OptBrightnessDetail, 1...100, 50, ""),
            span("EmuCore/GS", "ShadeBoost_Contrast", Ps2OptContrastTitle, Ps2OptContrastDetail, 1...100, 50, ""),
            span("EmuCore/GS", "ShadeBoost_Gamma", Ps2OptGammaTitle, Ps2OptGammaDetail, 1...100, 50, ""),
            span("EmuCore/GS", "ShadeBoost_Saturation", Ps2OptSaturationTitle, Ps2OptSaturationDetail, 1...100, 50, ""),
            flag("EmuCore/GS", "VsyncEnable", Ps2OptVSyncTitle, Ps2OptVSyncDetail, false),
            flag("EmuCore/GS", "SkipDuplicateFrames", Ps2OptSkipFramesTitle, Ps2OptSkipFramesDetail, true),
            pick("EmuCore/GS", "texture_preloading", Ps2OptPreloadTitle, Ps2OptPreloadDetail, "2", [
                .init(value: "0", title: Ps2ChoiceNone),
                .init(value: "1", title: Ps2ChoicePartial),
                .init(value: "2", title: Ps2ChoiceFullHash)
            ]),
            pick("EmuCore/GS", "HWDownloadMode", Ps2OptDownloadTitle, Ps2OptDownloadDetail, "0", [
                .init(value: "0", title: Ps2ChoiceAccurate),
                .init(value: "1", title: Ps2ChoiceAccurateFull),
                .init(value: "2", title: Ps2ChoiceNoReadbacks),
                .init(value: "3", title: Ps2ChoiceUnsynchronized),
                .init(value: "4", title: Ps2ChoiceTransfersIgnored)
            ])
        ]),
        Group(title: Ps2GroupEmulation, info: "", options: [
            flag("EmuCore", "EnableFastBoot", Ps2OptFastBootTitle, Ps2OptFastBootDetail, true),
            flag("EmuCore", "EnableFastBootFastForward", Ps2OptFastBootFFTitle, Ps2OptFastBootFFDetail, false),
            flag("EmuCore", "EnableWideScreenPatches", Ps2OptWidescreenTitle, Ps2OptWidescreenDetail, false),
            flag("EmuCore", "EnableNoInterlacingPatches", Ps2OptNoInterlaceTitle, Ps2OptNoInterlaceDetail, false),
            flag("EmuCore", "EnablePatches", Ps2OptPatchesTitle, Ps2OptPatchesDetail, true),
            flag("EmuCore", "EnableGameFixes", Ps2OptGameFixesTitle, Ps2OptGameFixesDetail, true),
            flag("EmuCore", "ManuallySetRealTimeClock", Ps2OptManualRTCTitle, Ps2OptManualRTCDetail, false),
            years("EmuCore", "RtcYear", Ps2OptYearTitle, Ps2OptYearDetail),
            span("EmuCore", "RtcMonth", Ps2OptMonthTitle, Ps2OptMonthDetail, 1...12, 1, ""),
            span("EmuCore", "RtcDay", Ps2OptDayTitle, Ps2OptDayDetail, 1...31, 1, ""),
            span("EmuCore", "RtcHour", Ps2OptHourTitle, Ps2OptHourDetail, 0...23, 0, ""),
            span("EmuCore", "RtcMinute", Ps2OptMinuteTitle, Ps2OptMinuteDetail, 0...59, 0, ""),
            span("EmuCore", "RtcSecond", Ps2OptSecondTitle, Ps2OptSecondDetail, 0...59, 0, "")
        ]),
        Group(title: Ps2GroupSpeedhacks, info: "", options: [
            pick("EmuCore/Speedhacks", "EECycleRate", Ps2OptEERateTitle, Ps2OptEERateDetail, "0", [
                .init(value: "-3", title: Ps2ChoiceEE50),
                .init(value: "-2", title: Ps2ChoiceEE60),
                .init(value: "-1", title: Ps2ChoiceEE75),
                .init(value: "0", title: Ps2ChoiceEE100),
                .init(value: "1", title: Ps2ChoiceEE130),
                .init(value: "2", title: Ps2ChoiceEE180),
                .init(value: "3", title: Ps2ChoiceEE300)
            ]),
            pick("EmuCore/Speedhacks", "EECycleSkip", Ps2OptEESkipTitle, Ps2OptEESkipDetail, "0", [
                .init(value: "0", title: Ps2ChoiceSkipNormal),
                .init(value: "1", title: Ps2ChoiceSkipMild),
                .init(value: "2", title: Ps2ChoiceSkipModerate),
                .init(value: "3", title: Ps2ChoiceSkipMaximum)
            ]),
            span("EmuCore/Speedhacks", "EECyclePercent", Ps2OptEEPercentTitle, Ps2OptEEPercentDetail, 25...100, 100, "%"),
            flag("EmuCore/Speedhacks", "vuThread", Ps2OptMTVUTitle, Ps2OptMTVUDetail, true),
            flag("EmuCore/Speedhacks", "vu1Instant", Ps2OptInstantVU1Title, Ps2OptInstantVU1Detail, true),
            flag("EmuCore/Speedhacks", "vuFlagHack", Ps2OptVUFlagTitle, Ps2OptVUFlagDetail, true),
            flag("EmuCore/Speedhacks", "fastCDVD", Ps2OptFastCDVDTitle, Ps2OptFastCDVDDetail, false),
            flag("EmuCore/Speedhacks", "IntcStat", Ps2OptINTCTitle, Ps2OptINTCDetail, true),
            flag("EmuCore/Speedhacks", "WaitLoop", Ps2OptWaitLoopTitle, Ps2OptWaitLoopDetail, true)
        ]),
        Group(title: Ps2GroupClamps, info: "", options: [
            flag("EmuCore/CPU/Recompiler", "EnableEEOpt", Ps2OptFastInterpreterTitle, Ps2OptFastInterpreterDetail, true),
            flag("EmuCore/CPU/Recompiler", "EnableVUExactPipeline", Ps2OptExactVU1Title, Ps2OptExactVU1Detail, false),
            flag("EmuCore/CPU/Recompiler", "vu0Overflow", Ps2OptVU0OverflowTitle, Ps2OptClampDetail, true),
            flag("EmuCore/CPU/Recompiler", "vu0ExtraOverflow", Ps2OptVU0ExtraTitle, Ps2OptClampDetail, false),
            flag("EmuCore/CPU/Recompiler", "vu0SignOverflow", Ps2OptVU0SignTitle, Ps2OptClampDetail, false),
            flag("EmuCore/CPU/Recompiler", "vu0Underflow", Ps2OptVU0UnderTitle, Ps2OptClampDetail, false),
            flag("EmuCore/CPU/Recompiler", "vu1Overflow", Ps2OptVU1OverflowTitle, Ps2OptClampDetail, true),
            flag("EmuCore/CPU/Recompiler", "vu1ExtraOverflow", Ps2OptVU1ExtraTitle, Ps2OptClampDetail, false),
            flag("EmuCore/CPU/Recompiler", "vu1SignOverflow", Ps2OptVU1SignTitle, Ps2OptClampDetail, false),
            flag("EmuCore/CPU/Recompiler", "vu1Underflow", Ps2OptVU1UnderTitle, Ps2OptClampDetail, false),
            flag("EmuCore/CPU/Recompiler", "fpuOverflow", Ps2OptFPUOverflowTitle, Ps2OptClampDetail, true),
            flag("EmuCore/CPU/Recompiler", "fpuExtraOverflow", Ps2OptFPUExtraTitle, Ps2OptClampDetail, false),
            flag("EmuCore/CPU/Recompiler", "fpuFullMode", Ps2OptFPUFullTitle, Ps2OptClampDetail, false)
        ]),
        Group(title: Ps2GroupGamefixes, info: Ps2GroupGamefixesInfo, options: [
            flag("EmuCore/Gamefixes", "FpuMulHack", Ps2OptFpuMulTitle, Ps2OptFpuMulDetail, false),
            flag("EmuCore/Gamefixes", "SoftwareRendererFMVHack", Ps2OptSoftwareFMVTitle, Ps2OptSoftwareFMVDetail, false),
            flag("EmuCore/Gamefixes", "SkipMPEGHack", Ps2OptSkipMPEGTitle, Ps2OptSkipMPEGDetail, false),
            flag("EmuCore/Gamefixes", "GoemonTlbHack", Ps2OptGoemonTitle, Ps2OptGoemonDetail, false),
            flag("EmuCore/Gamefixes", "EETimingHack", Ps2OptEETimingTitle, Ps2OptEETimingDetail, false),
            flag("EmuCore/Gamefixes", "InstantDMAHack", Ps2OptInstantDMATitle, Ps2OptInstantDMADetail, false),
            flag("EmuCore/Gamefixes", "OPHFlagHack", Ps2OptOPHTitle, Ps2OptOPHDetail, false),
            flag("EmuCore/Gamefixes", "GIFFIFOHack", Ps2OptGIFFIFOTitle, Ps2OptGIFFIFODetail, false),
            flag("EmuCore/Gamefixes", "DMABusyHack", Ps2OptDMABusyTitle, Ps2OptDMABusyDetail, false),
            flag("EmuCore/Gamefixes", "VIF1StallHack", Ps2OptVIF1StallTitle, Ps2OptVIF1StallDetail, false),
            flag("EmuCore/Gamefixes", "VIFFIFOHack", Ps2OptVIFFIFOTitle, Ps2OptVIFFIFODetail, false),
            flag("EmuCore/Gamefixes", "FullVU0SyncHack", Ps2OptFullVU0Title, Ps2OptFullVU0Detail, false),
            flag("EmuCore/Gamefixes", "IbitHack", Ps2OptIbitTitle, Ps2OptIbitDetail, false),
            flag("EmuCore/Gamefixes", "VuAddSubHack", Ps2OptVUAddTitle, Ps2OptVUAddDetail, false),
            flag("EmuCore/Gamefixes", "VUOverflowHack", Ps2OptVUOverflowTitle, Ps2OptVUOverflowDetail, false),
            flag("EmuCore/Gamefixes", "VUSyncHack", Ps2OptVUSyncTitle, Ps2OptVUSyncDetail, false),
            flag("EmuCore/Gamefixes", "XgKickHack", Ps2OptXgKickTitle, Ps2OptXgKickDetail, false),
            flag("EmuCore/Gamefixes", "BlitInternalFPSHack", Ps2OptBlitFPSTitle, Ps2OptBlitFPSDetail, false)
        ]),
        Group(title: Ps2GroupAudio, info: "", options: [
            pick("SPU2/Output", "SyncMode", Ps2OptSyncTitle, Ps2OptSyncDetail, "TimeStretch", [
                .init(value: "Disabled", title: Ps2ChoiceSyncDisabled),
                .init(value: "TimeStretch", title: Ps2ChoiceSyncTime)
            ]),
            span("SPU2/Output", "StandardVolume", Ps2OptStandardVolumeTitle, Ps2OptStandardVolumeDetail, 0...200, 100, "%")
        ])
    ]

    static let armsx2Groups: [Group] = groups.map { group in
        var options = group.options.filter { !["EECyclePercent", "EnableEEOpt", "EnableVUExactPipeline"].contains($0.key) }
        if let renderer = options.firstIndex(where: { $0.key == "Renderer" }) {
            options.insert(contentsOf: [
                pick("EmuCore/GS", "Upscaler", R.string.localizable.armsUpscaler(), R.string.localizable.armsUpscalerDetail(), "0", [
                    .init(value: "0", title: Ps2ChoiceOff),
                    .init(value: "1", title: "MetalFX Spatial")
                ]),
                pick("EmuCore/GS", "TextureUpscale", R.string.localizable.armsTextureScale(), R.string.localizable.armsTextureScaleDetail(), "0", [
                    .init(value: "0", title: Ps2ChoiceOff),
                    .init(value: "1", title: "RAISR 2×"),
                    .init(value: "2", title: "RAISR 4×")
                ]),
                flag("EmuCore/GS", "LoadTextureReplacements", R.string.localizable.armsTexturePacks(), R.string.localizable.armsTexturePacksDetail(), false)
            ], at: renderer + 1)
        }
        if group.title == Ps2GroupSpeedhacks {
            options += [
                flag("EmuCore/CPU/Recompiler", "EnableFastInterp", Ps2OptFastInterpreterTitle, Ps2OptFastInterpreterDetail, true),
                flag("EmuCore/Speedhacks", "DynamicEECycleRate", R.string.localizable.armsDynamicEE(), R.string.localizable.armsDynamicEEDetail(), false),
                flag("EmuCore/Speedhacks", "iopThread", R.string.localizable.armsIOPThread(), R.string.localizable.armsIOPThreadDetail(), false)
            ]
        }
        return Group(title: group.title, info: group.info, options: options)
    }

    private static let fileDefaults: [String: String] = parseDefaults()

    static func value(option: Option, gameConfigs: [String: String], typeConfigs: [String: String]) -> String {
        let key = option.storeKey
        return gameConfigs[key] ?? typeConfigs[key] ?? fileDefaults[key] ?? option.fallback
    }

    static func merged(armsx2: Bool, gameConfigs: [String: String], typeConfigs: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for group in armsx2 ? armsx2Groups : groups {
            for option in group.options {
                result[option.storeKey] = value(option: option, gameConfigs: gameConfigs, typeConfigs: typeConfigs)
            }
        }
        return result
    }

    /// Pushes the merged settings, the resolution multiplier, and the cheat file before the VM starts.
    static func applyBeforeStart(game: Game) {
        let gameConfigs = NativeCoreSettings.gameConfigs(gameId: game.id, defaultCore: game.activeCoreIndex)
        let typeConfigs = NativeCoreSettings.typeConfigs(gameType: game.gameType, defaultCore: game.activeCoreIndex)
        apply(merged(armsx2: game.isARMSX2Core, gameConfigs: gameConfigs, typeConfigs: typeConfigs), armsx2: game.isARMSX2Core)
        applyResolution(game.resolution)
        PS2CheatFile.sync(game: game)
    }

    static func apply(_ values: [String: String], armsx2: Bool) {
#if !SIMULATOR
        var settings = values
        if armsx2 {
            // Keep the saved switches compatible with PCSX2. ARMSX2 uses Auto (0), On (1) and Off (2).
            for (key, choice) in [("vuThread", "VU1ThreadChoice"), ("iopThread", "IOPThreadChoice")] {
                if let enabled = settings.removeValue(forKey: "EmuCore/Speedhacks|\(key)") {
                    settings["EmuCore/Speedhacks|\(choice)"] = enabled == "true" ? "1" : "2"
                }
            }
        }
        if let show = values["EmuCore/GS|OsdShowSpeed"] {
            settings["EmuCore/GS|OsdShowVPS"] = show
            settings["EmuCore/GS|OsdShowCPU"] = show
            settings["EmuCore/GS|OsdPerformancePos"] = show == "true" ? "3" : "0"
        }
        PS2EmulatorBridge.backend(armsx2: armsx2).setSettingValues(settings)
#endif
    }

    static func applyResolution(_ resolution: GameOption.Resolution) {
#if !SIMULATOR
        let scale = multiplier(for: resolution)
        let core = PS2EmulatorBridge.shared.core
        core.upscaleMultiplier = scale
        core.setSettingValue("\(scale)", section: "EmuCore/GS", key: "upscale_multiplier")
#endif
    }

    static func multiplier(for resolution: GameOption.Resolution) -> Int {
        let raw = resolution == .undefine ? 1 : resolution.rawValue
        return min(8, max(1, raw))
    }

    private static func parseDefaults() -> [String: String] {
        guard let text = try? String(contentsOfFile: R.Path.PCSX2DefaultConfig, encoding: .utf8) else {
            return [:]
        }
        var section = ""
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") {
                continue
            }
            if line.hasPrefix("["), line.hasSuffix("]"), line.count > 2 {
                section = String(line.dropFirst().dropLast())
                continue
            }
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            guard !section.isEmpty, !key.isEmpty else { continue }
            result["\(section)|\(key)"] = value
        }
        return result
    }

    private static func flag(_ section: String, _ key: String, _ title: String, _ detail: String, _ on: Bool) -> Option {
        Option(section: section,
               key: key,
               title: title,
               detail: detail,
               choices: [
                .init(value: "true", title: R.string.localizable.on()),
                .init(value: "false", title: R.string.localizable.off())
               ],
               fallback: on ? "true" : "false")
    }

    private static func pick(_ section: String, _ key: String, _ title: String, _ detail: String, _ fallback: String, _ choices: [Choice]) -> Option {
        Option(section: section, key: key, title: title, detail: detail, choices: choices, fallback: fallback)
    }

    private static func span(_ section: String, _ key: String, _ title: String, _ detail: String, _ range: ClosedRange<Int>, _ fallback: Int, _ suffix: String) -> Option {
        Option(section: section,
               key: key,
               title: title,
               detail: detail,
               choices: range.map { Choice(value: "\($0)", title: "\($0)\(suffix)") },
               fallback: "\(fallback)")
    }

    /// RtcYear is stored as years after 2000. The list shows the calendar year.
    private static func years(_ section: String, _ key: String, _ title: String, _ detail: String) -> Option {
        Option(section: section,
               key: key,
               title: title,
               detail: detail,
               choices: (0...99).map { Choice(value: "\($0)", title: "\(2000 + $0)") },
               fallback: "0")
    }
}

extension PS2CoreSettings {
    static let Ps2ChoiceMetal = "Metal"
    static let Ps2ChoiceSoftware = "Software"
    static let Ps2OptRendererTitle = "Graphics API"
    static let Ps2OptRendererDetail = "Selects the API used to render the emulated GS."
    static let Ps2ChoiceStretch = "Stretch"
    static let Ps2ChoiceAuto43 = "Auto 4:3/3:2"
    static let Ps2OptAspectTitle = "Aspect Ratio"
    static let Ps2OptAspectDetail = "Selects the aspect ratio to display the game content at."
    static let Ps2ChoiceOff = "Off"
    static let Ps2OptFMVAspectTitle = "FMV Aspect Ratio Override"
    static let Ps2OptFMVAspectDetail = "Selects the aspect ratio for display when a FMV is detected as playing."
    static let Ps2ChoiceDeintAuto = "Automatic (Default)"
    static let Ps2ChoiceDeintNone = "No Deinterlacing"
    static let Ps2ChoiceWeaveTFF = "Weave (Top Field First, Sawtooth)"
    static let Ps2ChoiceWeaveBFF = "Weave (Bottom Field First, Sawtooth)"
    static let Ps2ChoiceBobTFF = "Bob (Top Field First)"
    static let Ps2ChoiceBobBFF = "Bob (Bottom Field First)"
    static let Ps2ChoiceBlendTFF = "Blend (Top Field First, Half FPS)"
    static let Ps2ChoiceBlendBFF = "Blend (Bottom Field First, Half FPS)"
    static let Ps2ChoiceAdaptTFF = "Adaptive (Top Field First)"
    static let Ps2ChoiceAdaptBFF = "Adaptive (Bottom Field First)"
    static let Ps2OptDeinterlaceTitle = "Deinterlacing"
    static let Ps2OptDeinterlaceDetail = "Determines the deinterlacing method to be used on the interlaced screen of the emulated console.\nAutomatic should be able to correctly deinterlace most games, but if you see visibly shaky graphics, try one of the other options."
    static let Ps2OptInterlaceOffsetTitle = "Disable Interlace Offset"
    static let Ps2OptInterlaceOffsetDetail = "Disables interlacing offset which may reduce blurring in some situations."
    static let Ps2ChoiceBilinearSmooth = "Bilinear (Smooth)"
    static let Ps2ChoiceBilinearSharp = "Bilinear (Sharp)"
    static let Ps2OptBilinearTitle = "Bilinear Filtering"
    static let Ps2OptBilinearDetail = "Smooths out the image when upscaling the console to the screen."
    static let Ps2OptIntegerTitle = "Integer Scaling"
    static let Ps2OptIntegerDetail = "Adds padding to the display area to ensure that the ratio between pixels on the host to pixels in the console is an integer number. May result in a sharper image in some 2D games."
    static let Ps2OptOverscanTitle = "Show Overscan"
    static let Ps2OptOverscanDetail = "Enables the option to show the overscan area on games which draw more than the safe area of the screen."
    static let Ps2OptAntiBlurTitle = "Anti-Blur"
    static let Ps2OptAntiBlurDetail = "Enables internal Anti-Blur hacks. Less accurate than PS2 rendering but will make a lot of games look less blurry."
    static let Ps2ChoiceNearest = "Nearest"
    static let Ps2ChoiceBilinearForced = "Bilinear (Forced)"
    static let Ps2ChoiceBilinearPS2 = "Bilinear (PS2)"
    static let Ps2ChoiceBilinearSprite = "Bilinear (Forced excluding sprite)"
    static let Ps2OptTextureFilterTitle = "Texture Filtering"
    static let Ps2OptTextureFilterDetail = "Selects where bilinear filtering is utilized when rendering textures."
    static let Ps2ChoiceAutomaticDefault = "Automatic (Default)"
    static let Ps2ChoiceOffNone = "Off (None)"
    static let Ps2ChoiceTrilinearPS2 = "Trilinear (PS2)"
    static let Ps2ChoiceTrilinearForced = "Trilinear (Forced)"
    static let Ps2OptTrilinearTitle = "Trilinear Filtering"
    static let Ps2OptTrilinearDetail = "Selects where trilinear filtering is utilized when rendering textures."
    static let Ps2ChoiceOffDefault = "Off (Default)"
    static let Ps2Choice2x = "2x"
    static let Ps2Choice4x = "4x"
    static let Ps2Choice8x = "8x"
    static let Ps2Choice16x = "16x"
    static let Ps2OptAnisotropyTitle = "Anisotropic Filtering"
    static let Ps2OptAnisotropyDetail = "Reduces texture aliasing at extreme viewing angles."
    static let Ps2ChoiceScaled = "Scaled"
    static let Ps2ChoiceUnscaled = "Unscaled (Default)"
    static let Ps2ChoiceForce32 = "Force 32bit"
    static let Ps2OptDitherTitle = "Dithering"
    static let Ps2OptDitherDetail = "Selects the type of dithering applies when the game requests it."
    static let Ps2ChoiceMinimum = "Minimum"
    static let Ps2ChoiceBasic = "Basic (Recommended)"
    static let Ps2ChoiceMedium = "Medium"
    static let Ps2ChoiceHigh = "High"
    static let Ps2ChoiceFullSlow = "Full (Slow)"
    static let Ps2ChoiceMaximumSlow = "Maximum (Very Slow)"
    static let Ps2OptBlendingTitle = "Blending Accuracy"
    static let Ps2OptBlendingDetail = "Determines the level of accuracy when emulating blend modes not supported by the host graphics API."
    static let Ps2OptMipmapTitle = "Mipmapping"
    static let Ps2OptMipmapDetail = "Enables mipmapping, which some games require to render correctly. Mipmapping uses progressively lower resolution variants of textures at progressively further distances to reduce processing load and avoid visual artifacts."
    static let Ps2OptFXAATitle = "FXAA"
    static let Ps2OptFXAADetail = "Applies the FXAA anti-aliasing algorithm to improve the visual quality of games."
    static let Ps2ChoiceNoneDefault = "None (Default)"
    static let Ps2ChoiceCASSharp = "Sharpen Only (Internal Resolution)"
    static let Ps2ChoiceCASResize = "Sharpen and Resize (Display Resolution)"
    static let Ps2OptCASTitle = "Contrast Adaptive Sharpening"
    static let Ps2OptCASDetail = "Enables FidelityFX Contrast Adaptive Sharpening."
    static let Ps2OptSharpnessTitle = "Sharpness"
    static let Ps2OptSharpnessDetail = "Determines the intensity the sharpening effect in CAS post-processing."
    static let Ps2OptShadeBoostTitle = "Shade Boost"
    static let Ps2OptShadeBoostDetail = "Enables brightness/contrast/gamma/saturation adjustment."
    static let Ps2OptBrightnessTitle = "Brightness"
    static let Ps2OptBrightnessDetail = "Adjusts brightness. 50 is normal."
    static let Ps2OptContrastTitle = "Contrast"
    static let Ps2OptContrastDetail = "Adjusts contrast. 50 is normal."
    static let Ps2OptGammaTitle = "Gamma"
    static let Ps2OptGammaDetail = "Adjusts gamma. 50 is normal."
    static let Ps2OptSaturationTitle = "Saturation"
    static let Ps2OptSaturationDetail = "Adjusts saturation. 50 is normal."
    static let Ps2OptVSyncTitle = "Vertical Sync (VSync)"
    static let Ps2OptVSyncDetail = "Synchronizes frame presentation with host refresh."
    static let Ps2OptSkipFramesTitle = "Skip Presenting Duplicate Frames"
    static let Ps2OptSkipFramesDetail = "Skips displaying frames that don't change in 25/30fps games. Can improve speed, but increase input lag/make frame pacing worse."
    static let Ps2ChoiceNone = "None"
    static let Ps2ChoicePartial = "Partial"
    static let Ps2ChoiceFullHash = "Full (Hash Cache)"
    static let Ps2OptPreloadTitle = "Texture Preloading"
    static let Ps2OptPreloadDetail = "Uploads full textures to the GPU on use, rather than only the utilized regions. Can improve performance in some games."
    static let Ps2ChoiceAccurate = "Accurate (Recommended)"
    static let Ps2ChoiceAccurateFull = "Accurate Force Full (Can Reduce Readbacks)"
    static let Ps2ChoiceNoReadbacks = "Disable Readbacks (Synchronize GS Thread)"
    static let Ps2ChoiceUnsynchronized = "Unsynchronized (Non-Deterministic)"
    static let Ps2ChoiceTransfersIgnored = "Disabled (Ignore Transfers)"
    static let Ps2OptDownloadTitle = "Hardware Download Mode"
    static let Ps2OptDownloadDetail = "Changes synchronization behavior for GS downloads."
    static let Ps2OptFastBootTitle = "Fast Boot"
    static let Ps2OptFastBootDetail = "Patches the BIOS to skip the console's boot animation."
    static let Ps2OptFastBootFFTitle = "Fast Forward Boot"
    static let Ps2OptFastBootFFDetail = "Removes emulation speed throttle until the game starts to reduce startup time."
    static let Ps2OptWidescreenTitle = "Apply Widescreen Patches"
    static let Ps2OptWidescreenDetail = "Automatically loads and applies widescreen patches on game start. Can cause issues."
    static let Ps2OptNoInterlaceTitle = "Apply No-Interlacing Patches"
    static let Ps2OptNoInterlaceDetail = "Automatically loads and applies no-interlacing patches on game start. Can cause issues."
    static let Ps2OptPatchesTitle = "Enable Compatibility Patches"
    static let Ps2OptPatchesDetail = "Automatically loads and applies compatibility patches to known problematic games."
    static let Ps2OptGameFixesTitle = "Enable Game Fixes"
    static let Ps2OptGameFixesDetail = "Automatically loads and applies fixes to known problematic games on game start."
    static let Ps2OptManualRTCTitle = "Manually Set Real-Time Clock"
    static let Ps2OptManualRTCDetail = "Manually set a real-time clock to use for the virtual PlayStation 2 instead of using your OS' system clock."
    static let Ps2OptYearTitle = "Year"
    static let Ps2OptYearDetail = "Calendar year for the virtual PS2 RTC."
    static let Ps2OptMonthTitle = "Month"
    static let Ps2OptMonthDetail = "Month of the year (1-12)."
    static let Ps2OptDayTitle = "Day"
    static let Ps2OptDayDetail = "Day of the month (1-31)."
    static let Ps2OptHourTitle = "Hour"
    static let Ps2OptHourDetail = "Hour of the day (0-23)."
    static let Ps2OptMinuteTitle = "Minute"
    static let Ps2OptMinuteDetail = "Minute of the hour (0-59)."
    static let Ps2OptSecondTitle = "Second"
    static let Ps2OptSecondDetail = "Second of the minute (0-59)."
    static let Ps2ChoiceEE50 = "50% Speed"
    static let Ps2ChoiceEE60 = "60% Speed"
    static let Ps2ChoiceEE75 = "75% Speed"
    static let Ps2ChoiceEE100 = "100% Speed (Default)"
    static let Ps2ChoiceEE130 = "130% Speed"
    static let Ps2ChoiceEE180 = "180% Speed"
    static let Ps2ChoiceEE300 = "300% Speed"
    static let Ps2OptEERateTitle = "EE Cycle Rate"
    static let Ps2OptEERateDetail = "Underclocks or overclocks the emulated Emotion Engine CPU."
    static let Ps2ChoiceSkipNormal = "Normal (Default)"
    static let Ps2ChoiceSkipMild = "Mild Underclock"
    static let Ps2ChoiceSkipModerate = "Moderate Underclock"
    static let Ps2ChoiceSkipMaximum = "Maximum Underclock"
    static let Ps2OptEESkipTitle = "EE Cycle Skipping"
    static let Ps2OptEESkipDetail = "Makes the emulated Emotion Engine skip cycles. Helps a small subset of games like SOTC. Most of the time it's harmful to performance."
    static let Ps2OptEEPercentTitle = "EE Cycle Percent"
    static let Ps2OptEEPercentDetail = "Interpreter Emotion Engine clock as a percentage of nominal speed. 100 leaves the clock unchanged. The range is 25 to 100."
    static let Ps2OptMTVUTitle = "Enable Multithreaded VU1 (MTVU)"
    static let Ps2OptMTVUDetail = "Generally a speedup on CPUs with 4 or more cores. Safe for most games, but a few are incompatible and may hang."
    static let Ps2OptInstantVU1Title = "Enable Instant VU1"
    static let Ps2OptInstantVU1Detail = "Runs VU1 instantly. Provides a modest speed improvement in most games. Safe for most games, but a few games may exhibit graphical errors."
    static let Ps2OptVUFlagTitle = "mVU Flag Hack"
    static let Ps2OptVUFlagDetail = "Good speedup and high compatibility, may cause graphical errors."
    static let Ps2OptFastCDVDTitle = "Enable Fast CDVD"
    static let Ps2OptFastCDVDDetail = "Fast disc access, shorter loading times. Check HDLoader compatibility lists for games that are known to have issues with this."
    static let Ps2OptINTCTitle = "INTC Spin Detection"
    static let Ps2OptINTCDetail = "Huge speedup for some games, with almost no compatibility side effects."
    static let Ps2OptWaitLoopTitle = "Wait Loop Detection"
    static let Ps2OptWaitLoopDetail = "Moderate speedup for some games, with no known side effects."
    static let Ps2OptFastInterpreterTitle = "Fast Interpreter"
    static let Ps2OptFastInterpreterDetail = "Caches decoded blocks for the EE and VU interpreters. On by default. Turning it off uses the step interpreter, which is slower."
    static let Ps2OptExactVU1Title = "Exact VU1 Pipeline"
    static let Ps2OptExactVU1Detail = "Uses the cycle-step VU1 interpreter instead of the threaded interpreter. Off by default. Turning it on is slower and more accurate."
    static let Ps2OptVU0OverflowTitle = "VU0 Overflow Clamp"
    static let Ps2OptClampDetail = "Determines how out-of-range floating point numbers are handled. Some games need specific settings."
    static let Ps2OptVU0ExtraTitle = "VU0 Extra Overflow Clamp"
    static let Ps2OptVU0SignTitle = "VU0 Sign Overflow Clamp"
    static let Ps2OptVU0UnderTitle = "VU0 Underflow Clamp"
    static let Ps2OptVU1OverflowTitle = "VU1 Overflow Clamp"
    static let Ps2OptVU1ExtraTitle = "VU1 Extra Overflow Clamp"
    static let Ps2OptVU1SignTitle = "VU1 Sign Overflow Clamp"
    static let Ps2OptVU1UnderTitle = "VU1 Underflow Clamp"
    static let Ps2OptFPUOverflowTitle = "FPU Overflow Clamp"
    static let Ps2OptFPUExtraTitle = "FPU Extra Overflow Clamp"
    static let Ps2OptFPUFullTitle = "FPU Full Mode"
    static let Ps2OptFpuMulTitle = "FPU Multiply Hack"
    static let Ps2OptFpuMulDetail = "For Tales of Destiny."
    static let Ps2OptSoftwareFMVTitle = "Use Software Renderer For FMVs"
    static let Ps2OptSoftwareFMVDetail = "Needed for some games with complex FMV rendering."
    static let Ps2OptSkipMPEGTitle = "Skip MPEG Hack"
    static let Ps2OptSkipMPEGDetail = "Skips videos/FMVs in games to avoid game hanging/freezes."
    static let Ps2OptGoemonTitle = "Preload TLB Hack"
    static let Ps2OptGoemonDetail = "To avoid TLB miss on Goemon."
    static let Ps2OptEETimingTitle = "EE Timing Hack"
    static let Ps2OptEETimingDetail = "General-purpose timing hack. Known to affect following games: Digital Devil Saga, SSX."
    static let Ps2OptInstantDMATitle = "Instant DMA Hack"
    static let Ps2OptInstantDMADetail = "Good for cache emulation problems. Known to affect following games: Fire Pro Wrestling Z."
    static let Ps2OptOPHTitle = "OPH Flag Hack"
    static let Ps2OptOPHDetail = "Known to affect following games: Bleach Blade Battlers, Growlanser II and III, Wizardry."
    static let Ps2OptGIFFIFOTitle = "Emulate GIF FIFO"
    static let Ps2OptGIFFIFODetail = "Correct but slower. Known to affect the following games: FIFA Street 2."
    static let Ps2OptDMABusyTitle = "DMA Busy Hack"
    static let Ps2OptDMABusyDetail = "Known to affect following games: Mana Khemia 1, Metal Saga, Pilot Down Behind Enemy Lines."
    static let Ps2OptVIF1StallTitle = "Delay VIF1 Stalls"
    static let Ps2OptVIF1StallDetail = "For SOCOM 2 HUD and Spy Hunter loading hang."
    static let Ps2OptVIFFIFOTitle = "Emulate VIF FIFO"
    static let Ps2OptVIFFIFODetail = "Simulate VIF1 FIFO read ahead. Known to affect following games: Test Drive Unlimited, Transformers."
    static let Ps2OptFullVU0Title = "Full VU0 Synchronization"
    static let Ps2OptFullVU0Detail = "Forces tight VU0 sync on every COP2 instruction."
    static let Ps2OptIbitTitle = "VU I Bit Hack"
    static let Ps2OptIbitDetail = "Avoids constant recompilation in some games. Known to affect the following games: Scarface The World is Yours, Crash Tag Team Racing."
    static let Ps2OptVUAddTitle = "VU Add Hack"
    static let Ps2OptVUAddDetail = "For Tri-Ace Games: Star Ocean 3, Radiata Stories, Valkyrie Profile 2."
    static let Ps2OptVUOverflowTitle = "VU Overflow Hack"
    static let Ps2OptVUOverflowDetail = "To check for possible float overflows (Superman Returns)."
    static let Ps2OptVUSyncTitle = "VU Sync"
    static let Ps2OptVUSyncDetail = "Run behind. To avoid sync problems when reading or writing VU registers."
    static let Ps2OptXgKickTitle = "VU XGKick Sync"
    static let Ps2OptXgKickDetail = "Use accurate timing for VU XGKicks (slower)."
    static let Ps2OptBlitFPSTitle = "Force Blit Internal FPS Detection"
    static let Ps2OptBlitFPSDetail = "Use alternative method to calculate internal FPS to avoid false readings in some games."
    static let Ps2ChoiceSyncDisabled = "Disabled (Noisy)"
    static let Ps2ChoiceSyncTime = "TimeStretch (Recommended)"
    static let Ps2OptSyncTitle = "Synchronization"
    static let Ps2OptSyncDetail = "When the emulation isn't running at 100% speed, adjusts the tempo of the audio\nwhich produces much nicer sound during fast-forward/slowdown."
    static let Ps2OptStandardVolumeTitle = "Standard Volume"
    static let Ps2OptStandardVolumeDetail = "Controls the volume of the audio played on the host at normal speed."
    static let Ps2GroupGraphics = "Graphics"
    static let Ps2GroupEmulation = "Emulation"
    static let Ps2GroupSpeedhacks = "Speedhacks"
    static let Ps2GroupClamps = "Floating Point"
    static let Ps2GroupGamefixesInfo = "Game fixes should not be modified unless you are aware of what each option does and the implications of doing so."
    static let Ps2GroupGamefixes = "Game Fixes"
    static let Ps2GroupAudio = "Audio"
}
