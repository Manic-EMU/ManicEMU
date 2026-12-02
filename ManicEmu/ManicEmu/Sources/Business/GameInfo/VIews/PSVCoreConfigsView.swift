//
//  PSVCoreConfigsView.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/30.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import UIKit

/// Shared PS Vita emulation, graphics and audio settings. They apply to every Vita game from the next launch.
class PSVCoreConfigsView: BaseView {
    private struct Choice {
        let value: String
        let title: String
    }
    
    private struct Option {
        let key: String
        let title: String
        let defaultValue: String
        let choices: [Choice]
        /// The control shows the opposite of the stored bool. Surface sync is stored as disable-surface-sync.
        var inverted = false
    }
    
    private struct Group {
        let title: String
        let footer: String
        let options: [Option]
        var includesClearShaders = false
    }
    
    private static let pickerThreshold = 10
    private let game: Game
    private var hideCompletion: (() -> Void)?
    
    private lazy var listView: ASListPageView = {
        let view = ASListPageView(getListPage())
        view.didActionOccurred = { [weak self] action in
            self?.handleAction(action)
        }
        return view
    }()
    
    required init?(parameters: Any...) {
        guard let game = parameters.first as? Game, game.isPSVCore else { return nil }
        self.game = game
        super.init(frame: .zero)
        addSubview(listView)
        listView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
    
    @MainActor required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private static var groups: [Group] {
        let onOff = [
            Choice(value: "true", title: R.string.localizable.on()),
            Choice(value: "false", title: R.string.localizable.off())
        ]
        func toggle(_ key: String, _ title: String, _ defaultValue: String, inverted: Bool = false) -> Option {
            Option(key: key, title: title, defaultValue: defaultValue, choices: onOff, inverted: inverted)
        }
        let resolutions = ["0.5", "0.75", "1", "1.5", "2", "3", "4"].map { value in
            let scale = Double(value) ?? 1
            let factor = scale == scale.rounded() ? "\(Int(scale))×" : "\(value)×"
            return Choice(value: value, title: "\(factor) (\(Int(960 * scale))×\(Int(544 * scale)))")
        }
        let filters = ["Nearest", "Bilinear", "Bicubic", "FXAA", "FSR"].map { Choice(value: $0, title: $0) }
        let anisotropy = ["1", "2", "4", "8", "16"].map { Choice(value: $0, title: "\($0)×") }
        let mapping = [
            Choice(value: "double-buffer", title: R.string.localizable.psvMemoryMappingDouble()),
            Choice(value: "page-table", title: R.string.localizable.psvMemoryMappingNative()),
            Choice(value: "disabled", title: R.string.localizable.psvMemoryMappingOff())
        ]
        let languages: [(String, String)] = [
            ("1", "English (US)"), ("18", "English (UK)"), ("0", "Japanese"), ("2", "French"),
            ("3", "Spanish"), ("4", "German"), ("5", "Italian"), ("6", "Dutch"),
            ("7", "Portuguese (Portugal)"), ("17", "Portuguese (Brazil)"), ("8", "Russian"),
            ("9", "Korean"), ("10", "Chinese (Traditional)"), ("11", "Chinese (Simplified)"),
            ("12", "Finnish"), ("13", "Swedish"), ("14", "Danish"), ("15", "Norwegian"),
            ("16", "Polish"), ("19", "Turkish")
        ]
        let volume = stride(from: 0, through: 100, by: 5).map { Choice(value: "\($0)", title: "\($0)%") }
        return [
            Group(title: R.string.localizable.psvSectionResolution(),
                  footer: R.string.localizable.psvCoreFooterResolution(),
                  options: [
                    Option(key: "resolution-multiplier", title: R.string.localizable.psvInternalResolution(), defaultValue: "1", choices: resolutions),
                    toggle("fps-hack", R.string.localizable.psv60FPS(), "false")
                  ]),
            Group(title: R.string.localizable.psvSectionGraphics(),
                  footer: R.string.localizable.psvCoreFooterGraphics(),
                  options: [
                    Option(key: "screen-filter", title: R.string.localizable.psvScreenFilter(), defaultValue: "Bilinear", choices: filters),
                    Option(key: "anisotropic-filtering", title: R.string.localizable.psvAnisotropic(), defaultValue: "1", choices: anisotropy),
                    toggle("v-sync", R.string.localizable.psvvSync(), "true"),
                    toggle("texture-cache", R.string.localizable.psvTextureCache(), "true"),
                    toggle("high-accuracy", R.string.localizable.psvHighAccuracy(), "false"),
                    Option(key: "memory-mapping", title: R.string.localizable.psvMemoryMapping(), defaultValue: "double-buffer", choices: mapping),
                    toggle("stretch_the_display_area", R.string.localizable.psvStretchDisplay(), "false"),
                    toggle("disable-surface-sync", R.string.localizable.psvSurfaceSync(), "true", inverted: true)
                  ]),
            Group(title: R.string.localizable.psvSectionPerformance(),
                  footer: R.string.localizable.psvCoreFooterPerformance(),
                  options: [
                    toggle("async-pipeline-compilation", R.string.localizable.psvAsyncShaders(), "true"),
                    toggle("fast-cpu", R.string.localizable.psvFastCPU(), "false"),
                    toggle("native-pvrtc", R.string.localizable.psvNativeTextures(), "true"),
                    toggle("keep-cool", R.string.localizable.psvKeepCool(), "true")
                  ]),
            Group(title: R.string.localizable.psvSectionShaders(),
                  footer: R.string.localizable.psvCoreFooterShaders(),
                  options: [
                    toggle("shader-cache", R.string.localizable.psvShaderCache(), "true"),
                    toggle("show-compile-shaders", R.string.localizable.psvShowShaderProgress(), "false"),
                    toggle("import-textures", R.string.localizable.psvTexturePacks(), "false")
                  ],
                  includesClearShaders: true),
            Group(title: R.string.localizable.psvSectionSystem(),
                  footer: R.string.localizable.psvCoreFooterSystem(),
                  options: [
                    Option(key: "sys-lang", title: R.string.localizable.psvSystemLanguage(), defaultValue: "1", choices: languages.map { Choice(value: $0.0, title: $0.1) }),
                    Option(key: "sys-button", title: R.string.localizable.psvConfirmButton(), defaultValue: "1", choices: [
                        Choice(value: "1", title: R.string.localizable.psvConfirmCross()),
                        Choice(value: "0", title: R.string.localizable.psvConfirmCircle())
                    ]),
                    toggle("cpu-opt", R.string.localizable.psvcpuOptimisations(), "true"),
                    toggle("pstv-mode", R.string.localizable.psvpstvMode(), "false"),
                    toggle("performance-overlay", R.string.localizable.psvPerformanceOverlay(), "false")
                  ]),
            Group(title: R.string.localizable.psvSectionAudio(),
                  footer: R.string.localizable.psvCoreFooterAudio(),
                  options: [
                    Option(key: "audio-volume", title: R.string.localizable.psvVolume(), defaultValue: "100", choices: volume),
                    toggle("ngs-enable", R.string.localizable.psvngsAudio(), "true")
                  ])
        ]
    }
    
    private func getListPage() -> ASListPage {
        var navigation = ASListPage.Navigation.defaultNavigation(title: R.string.localizable.coreSettings(),
                                                                 titleIcon: game.gameType.coreConfigIcon)
        navigation.enableClose = true
        let sections = Self.groups.map { group in
            var cells = group.options.map { option in
                ASListPage.Cell.iconTitleDetailChevronCell(title: option.title, chevronTitle: currentTitle(option))
            }
            if group.includesClearShaders {
                cells.append(.iconTitleChevronCell(icon: .symbolImage(UIImage(systemName: "trash"), colors: [R.Color.Red]),
                                                   title: R.string.localizable.psvClearShaderCache(),
                                                   titleColor: R.Color.Red))
            }
            var section = ASListPage.Section(cells: cells)
            section.header = .texts([.init(attributes: .init(text: group.title,
                                                            color: R.Color.LabelSecondary,
                                                            font: R.Font.Subheadline(emphasis: true)))], pin: false)
            section.footer = .texts([.init(attributes: .init(text: group.footer,
                                                            color: R.Color.LabelSecondary,
                                                            font: R.Font.Footnote(),
                                                            numberOfLines: 0))], pin: false)
            return section
        }
        return ASListPage(navigation: navigation,
                          sections: sections,
                          backgroundColor: .clear,
                          pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
    }
    
    private func handleAction(_ action: ASListPage.Action) {
        if let navigationValue = action.navigationValue, navigationValue.isTapClose {
            hide()
            return
        }
        guard let indexPath = action.normalItemValue?.indexPath else { return }
        let groups = Self.groups
        guard indexPath.section < groups.count else { return }
        let group = groups[indexPath.section]
        if indexPath.row == group.options.count, group.includesClearShaders {
            UIView.makeAlert(detail: R.string.localizable.psvCoreFooterShaders(),
                             confirmTitle: R.string.localizable.psvClearShaderCache(),
                             confirmAction: {
                PSVEmulatorBridge.clearShaderCaches()
                UIView.makeToast(message: R.string.localizable.psvShaderCacheCleared())
            })
            return
        }
        guard indexPath.row < group.options.count else { return }
        showEditor(group.options[indexPath.row])
    }
    
    private func showEditor(_ option: Option) {
        let labels = option.choices.map(\.title)
        let selected = selectedIndex(option)
        let apply: (Int) -> Void = { [weak self] index in
            guard let self, index != selected else { return }
            let choice = option.choices[index]
            let stored = option.inverted ? (self.isOn(choice.value) ? "false" : "true") : choice.value
            PSVEmulatorBridge.setSetting(option.key, stored)
            self.listView.updatePage(self.getListPage())
        }
        if option.choices.count <= Self.pickerThreshold {
            OptionsSheetView.show(icon: game.gameType.coreConfigIcon,
                                  title: option.title,
                                  options: labels,
                                  selectedIndex: selected,
                                  completion: { index in
                guard let index else { return }
                apply(index)
            })
        } else {
            var picked: Int?
            ASSheetView.show(.init(style: .picker(title: option.title,
                                                  datas: labels,
                                                  selectedIndex: selected ?? 0)),
                             action: { action, _ in
                if let pickerValue = action.pickerValue {
                    picked = pickerValue.index
                }
                return .none
            }, dismiss: {
                guard let picked else { return }
                apply(picked)
            })
        }
    }
    
    private func currentTitle(_ option: Option) -> String {
        guard let index = selectedIndex(option) else {
            return PSVEmulatorBridge.setting(option.key, default: option.defaultValue)
        }
        return option.choices[index].title
    }
    
    private func selectedIndex(_ option: Option) -> Int? {
        let raw = PSVEmulatorBridge.setting(option.key, default: option.defaultValue)
        let displayed = option.inverted ? (isOn(raw) ? "false" : "true") : raw
        return option.choices.firstIndex { valuesMatch($0.value, displayed) }
    }
    
    private func valuesMatch(_ choice: String, _ stored: String) -> Bool {
        if choice.caseInsensitiveCompare(stored) == .orderedSame { return true }
        if let left = Double(choice), let right = Double(stored) {
            return abs(left - right) < 0.001
        }
        return isOn(choice) == isOn(stored) && ["true", "false", "yes", "no", "on", "off", "1", "0"].contains(stored.lowercased())
    }
    
    private func isOn(_ value: String) -> Bool {
        ["true", "yes", "on", "1"].contains(value.lowercased())
    }
}

extension PSVCoreConfigsView: ShowableView {
    static func show(game: Game, hideCompletion: (() -> Void)? = nil) {
        Self.show(parameters: game)?.hideCompletion = hideCompletion
    }
    
    func didHide() {
        hideCompletion?()
    }
}
