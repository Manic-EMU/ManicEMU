import Foundation

/// Values use the native Cemu enums, percentages and MiB.
struct WiiUCoreSettings {
    enum Key: String {
        case cpu, fixes, language, motion, governor, cache, scale, asyncShaders, fetch, upscale, downscale
        case tvVolume, padVolume, players, firstController, controller, bootSound, scaling, gamma, channels
        case overlay, fps, cpuMode, cpuUsage, ram, drawCalls, shaderProgress
    }

    static let groups: [NativeCoreSettings.Group] = {
        typealias Choice = NativeCoreSettings.Choice
        func option(_ key: Key, _ title: String, _ initial: Int, _ labels: [String],
                    values: [Int]? = nil, detail: String = "") -> NativeCoreSettings.Option {
            let choices = labels.enumerated().map { index, label in
                Choice(value: String(values?[index] ?? index), title: label)
            }
            return .init(section: "MeloCafe", key: key.rawValue, title: title, detail: detail,
                         choices: choices, fallback: String(initial))
        }
        let toggle = [R.string.localizable.off(), R.string.localizable.on()]
        let filters = [R.string.localizable.cafeLinear(), R.string.localizable.cafeBicubic(),
                       R.string.localizable.cafeHermite(), R.string.localizable.cafeNearest()]
        let positions = [R.string.localizable.off(), R.string.localizable.dualScreenCornerTopLeft(),
                         R.string.localizable.dualScreenCornerTopRight(), R.string.localizable.dualScreenCornerBottomLeft(),
                         R.string.localizable.dualScreenCornerBottomRight()]
        let volumes = Array(stride(from: 0, through: 100, by: 5))
        let percent = volumes.map { "\($0)%" }
        var system = [
            option(.cpu, R.string.localizable.cafeCpu(), -1,
                   [R.string.localizable.cafeDefault(), R.string.localizable.cafeSingle(), R.string.localizable.cafeDual(), R.string.localizable.cafeMulti()],
                   values: [-1, 0, 1, 2], detail: R.string.localizable.cafeCpuInfo()),
            option(.fixes, R.string.localizable.cafeFixes(), 1,
                   [R.string.localizable.off(), R.string.localizable.cafeDefault(), R.string.localizable.cafeExtended()],
                   detail: R.string.localizable.cafeFixesInfo()),
            option(.language, R.string.localizable.psvSystemLanguage(), 1, [
                "日本語", "English", "Français", "Deutsch", "Italiano", "Español", "简体中文",
                "한국어", "Nederlands", "Português", "Русский", "繁體中文"
            ]),
            option(.governor, R.string.localizable.cafeMemory(), 1, toggle),
            option(.cache, R.string.localizable.cafeBuffer(), 0, [R.string.localizable.cafeDefault(), "128 MiB", "164 MiB", "256 MiB", "384 MiB"],
                   values: [0, 128, 164, 256, 384])
        ]
#if os(iOS)
        system.append(option(.motion, R.string.localizable.cafeMotion(), 1, toggle))
#endif
        return [
            .init(title: R.string.localizable.psvSectionSystem(), info: R.string.localizable.cafeSettingsInfo(), options: system),
            .init(title: R.string.localizable.psvSectionGraphics(), info: "", options: [
                option(.scale, R.string.localizable.cafeScale(), 100, ["25%", "50%", "75%", "100%"], values: [25, 50, 75, 100]),
                option(.scaling, R.string.localizable.screenScaling(), 0,
                       [R.string.localizable.screenScalingFit(), R.string.localizable.screenScalingStretch()]),
                option(.gamma, R.string.localizable.cafeGamma(), 22, ["sRGB", "1.8", "2.0", "2.2", "2.4"], values: [0, 18, 20, 22, 24]),
                option(.asyncShaders, R.string.localizable.psvAsyncShaders(), 1, toggle),
                option(.fetch, R.string.localizable.cafeFetch(), 1, toggle),
                option(.upscale, R.string.localizable.cafeUp(), 1, filters),
                option(.downscale, R.string.localizable.cafeDown(), 0, filters)
            ]),
            .init(title: R.string.localizable.psvSectionAudio(), info: "", options: [
                option(.bootSound, R.string.localizable.cafeBootSound(), 1, toggle),
                option(.channels, R.string.localizable.cafeChannels(), 1,
                       [R.string.localizable.cafeMono(), R.string.localizable.cafeStereo()]),
                option(.tvVolume, R.string.localizable.cafeTvVolume(), 50, percent, values: volumes),
                option(.padVolume, R.string.localizable.cafePadVolume(), 0, percent, values: volumes)
            ]),
            .init(title: R.string.localizable.psvPerformanceOverlay(), info: "", options: [
                option(.overlay, R.string.localizable.cafePosition(), 0, positions, values: [0, 1, 3, 4, 6]),
                option(.fps, "FPS", 0, toggle),
                option(.cpuMode, R.string.localizable.cafeCpuMode(), 0, toggle),
                option(.cpuUsage, R.string.localizable.cafeCpuUsage(), 0, toggle),
                option(.ram, R.string.localizable.cafeRam(), 0, toggle),
                option(.drawCalls, R.string.localizable.cafeDrawCalls(), 0, toggle),
                option(.shaderProgress, R.string.localizable.psvShowShaderProgress(), 0, toggle)
            ]),
            .init(title: R.string.localizable.gameSettingControllerSetting(), info: R.string.localizable.cafePlayerControlsInfo(), options: [
                option(.players, R.string.localizable.cafePlayers(), 1, (1...8).map(String.init), values: Array(1...8)),
                option(.firstController, R.string.localizable.controllersPlayerIndex(1), 0, ["Wii U GamePad", "Wii Remote"],
                       values: [0, 3], detail: R.string.localizable.cafeFirstControllerInfo()),
                option(.controller, R.string.localizable.cafeControllers(), 1, ["Wii U Pro Controller", "Classic Controller", "Wii Remote"],
                       values: [1, 2, 3])
            ])
        ]
    }()

    private var values: [Key: Int] = [:]

    init(game: Game) {
        let platform = NativeCoreSettings.typeConfigs(gameType: .wiiu, defaultCore: game.defaultCore)
        let overrides = NativeCoreSettings.gameConfigs(gameId: game.id, defaultCore: game.defaultCore)
        for option in Self.groups.flatMap(\.options) {
            guard let key = Key(rawValue: option.key) else { continue }
            let value = game.safeMode ? nil : overrides[option.storeKey] ?? platform[option.storeKey]
            let choice = option.choices.first { $0.value == value }
            values[key] = Int(choice?.value ?? option.fallback)
        }
    }

    subscript(key: Key) -> Int { values[key] ?? 0 }
}
