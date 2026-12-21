import UIKit

final class FiguresManageView: BaseView, ShowableView {
    private let game: Game
    private let family: FigureFamily
    private var files = [URL]()
    private var placements = [Int: URL]()
    private var isEditMode = false
    private var selectedItems = Set<URL>()
    private var hideCompletion: (() -> Void)?
    private var list: ASListPageView!

    static func show(game: Game, hideCompletion: @escaping () -> Void) {
        let view = Self.show(parameters: game)
        view?.hideCompletion = hideCompletion
    }

    func didHide() {
        hideCompletion?()
    }

    required init?(parameters: Any...) {
        guard let game = parameters.first as? Game, let family = game.figureFamily else { return nil }
        self.game = game
        self.family = family
        super.init(frame: .zero)
        list = ASListPageView(ASListPage(backgroundColor: .clear,
                                        pageInsets: .insets(top: R.Size.SheetGrabberTopInset),
                                        enableLongPress: true))
        list.didActionOccurred = { [weak self] action in self?.handle(action) }
        addSubview(list)
        list.snp.makeConstraints { $0.edges.equalToSuperview() }
        reload()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var help: String {
        switch family {
        case .amiibo: return R.string.localizable.figureAmiiboHelp()
        case .skylanders:
            return game.isAzahar3DS ? R.string.localizable.figureIRHelp() : R.string.localizable.figurePortalHelp()
        case .infinity: return R.string.localizable.figureInfinityHelp()
        case .dimensions: return R.string.localizable.figureDimensionsHelp()
        }
    }

    private func position(_ slot: Int) -> String {
        switch family {
        case .amiibo: return R.string.localizable.figureLastScan()
        case .skylanders: return "\(R.string.localizable.figurePortal()) \(slot + 1)"
        case .infinity:
            if slot == 0 { return R.string.localizable.figurePlaySet() }
            if slot < 3 { return "\(R.string.localizable.figureHexDisc()) \(slot)" }
            let player = "\(R.string.localizable.figurePlayer()) \(slot / 3)"
            return slot % 3 == 0 ? player : "\(player) · \(R.string.localizable.figurePowerDisc()) \(slot % 3)"
        case .dimensions:
            if slot == 1 { return R.string.localizable.figureCenter() }
            let side = [0, 3, 4].contains(slot) ? R.string.localizable.figureLeft() : R.string.localizable.figureRight()
            return "\(side) \([1, 1, 1, 2, 3, 2, 3][slot])"
        }
    }

    private func reload() {
        do { files = try family.files() } catch {
            UIView.makeToast(message: R.string.localizable.figureFailed())
        }
        placements = game.figureFiles(for: family)
        selectedItems.formIntersection(files)
        if files.isEmpty { isEditMode = false }
        render()
    }

    // Directory enumeration can return relative URLs while restored paths are absolute.
    private func slot(of file: URL) -> Int? {
        placements.first { $0.value.lastPathComponent == file.lastPathComponent }?.key
    }

    private func render() {
        let all = !files.isEmpty && selectedItems.count == files.count
        var navigation = ASListPage.Navigation.defaultNavigation(
            title: R.string.localizable.manageFigures(), titleIcon: .symbolImage(R.image.amiibo_iconSymbols()),
            tools: files.isEmpty ? [] : [.symbolImage(R.image.selectedit_iconSymbols())],
            edit: all ? R.string.localizable.deSelectAll() : R.string.localizable.selectAll())
        navigation.state = isEditMode ? .edit : .normal
        list.navigation = navigation
        var cells = files.map { file -> ASListPage.Cell in
            let slot = slot(of: file)
            let detail = slot.map(position)
            if isEditMode {
                return .iconTitleDetailRadioCell(title: file.lastPathComponent, detail: detail, isSelected: selectedItems.contains(file))
            }
            return .iconTitleDetailCheckCell(title: file.lastPathComponent, detail: detail, isSelected: slot != nil)
        }
        if cells.isEmpty {
            cells = [.iconTitleDetailCell(title: R.string.localizable.figuresEmpty(),
                                          titleColor: R.Color.LabelSecondary, enablePressEffect: false)]
        }
        list.sections = [.init(cells: cells, header: .texts([.mediumText(family.rawValue),
                                                             .smallText(help, numberOfLines: 0)], pin: false))]
        list.bottom = isEditMode ? nil : .large(title: R.string.localizable.addFigures(),
                                                titleColor: R.Color.LabelPrimary.forceStyle(.dark),
                                                titleAlignment: .center, background: R.Color.Main)
        list.tool = isEditMode && !selectedItems.isEmpty ? .defaultTool(otherIcons: [
            .symbolImage(R.image.shareRa_iconSymbols()),
            .symbolImage(R.image.delete_iconSymbols(), colors: [R.Color.Red])
        ], hideMainIcon: true) : nil
    }

    private func handle(_ action: ASListPage.Action) {
        if let nav = action.navigationValue {
            if nav.isTapClose { hide(); return }
            if nav.isTapCancel {
                isEditMode = false
                selectedItems.removeAll()
            } else if nav.isTapEdit {
                selectedItems = selectedItems.count == files.count ? [] : Set(files)
            } else if nav.tapToolsValue == 0 {
                isEditMode = true
            }
            render()
        } else if let index = action.toolValue?.tapOthersValue {
            if index == 0 {
                ShareManager.shareFiles(fileUrls: files.filter(selectedItems.contains), in: hostingWindowScene)
            } else if index == 1 {
                UIView.makeAlert(detail: R.string.localizable.figureDelete(), confirmTitle: R.string.localizable.removeTitle(),
                                 confirmAction: { [weak self] in self?.deleteSelected() })
            }
        } else if let item = action.normalItemValue, item.subActions == nil, files.indices.contains(item.indexPath.item) {
            let file = files[item.indexPath.item]
            if isEditMode {
                selectedItems.formSymmetricDifference([file])
                render()
            } else {
                choose(file)
            }
        } else if action.isBottom, !isEditMode {
            FilesImporter.shared.presentImportController(supportedTypes: family.fileTypes, allowsMultipleSelection: true,
                                                         manualHandle: { [weak self] urls in
                guard let self else { return }
                var failed = false
                for url in urls {
                    do { try self.family.add(url) } catch { failed = true }
                }
                self.reload()
                if failed { UIView.makeToast(message: R.string.localizable.figureInvalid()) }
            }, in: hostingWindowScene)
        } else if let index = action.longPressValue?.item, !isEditMode, files.indices.contains(index) {
            selectedItems = [files[index]]
            isEditMode = true
            render()
        }
    }

    private func choose(_ file: URL) {
        let old = slot(of: file)
        if family == .amiibo {
            apply(file, slot: 0)
            return
        }
        if let old, family != .dimensions {
            apply(nil, slot: old)
            return
        }
        var free = family.slots(for: game).filter { placements[$0] == nil }
        if family == .skylanders && game.isAzahar3DS { free = [0] }
        guard !free.isEmpty || old != nil else {
            UIView.makeToast(message: R.string.localizable.figureNoSpace())
            return
        }
        if family == .skylanders, let slot = free.first {
            apply(file, slot: slot)
            return
        }
        if family == .infinity {
            free = [3, 6, 0, 1, 2, 4, 5, 7, 8].filter(free.contains)
        }
        var options = free.map(position)
        if old != nil { options.append(R.string.localizable.figureLift()) }
        OptionsSheetView.show(icon: .symbolImage(R.image.amiibo_iconSymbols()), title: file.lastPathComponent,
                              options: options, optionType: .simple) { [weak self] index in
            guard let self, let index else { return }
            if free.indices.contains(index) {
                self.apply(file, slot: free[index], movingFrom: old)
            } else if let old {
                self.apply(nil, slot: old)
            }
        }
    }

    private func apply(_ file: URL?, slot: Int, movingFrom source: Int? = nil) {
        guard family.set(file, slot: slot, game: game, movingFrom: source) else {
            if family != .amiibo { UIView.makeToast(message: R.string.localizable.figureFailed()) }
            return
        }
        if let source { placements[source] = nil }
        placements[slot] = file
        game.saveFigureFiles(placements, family: family)
        render()
    }

    private func deleteSelected() {
        var deleted = [URL]()
        for file in selectedItems {
            let slot = slot(of: file)
            if family != .amiibo, let slot, !family.set(nil, slot: slot, game: game) { continue }
            do {
                try FileManager.default.removeItem(at: file)
                deleted.append(file)
            } catch {
                if family != .amiibo, let slot { _ = family.set(file, slot: slot, game: game) }
            }
        }
        Game.unlinkFigures(deleted, family: family)
        if deleted.count != selectedItems.count { UIView.makeToast(message: R.string.localizable.figureFailed()) }
        selectedItems.removeAll()
        isEditMode = false
        reload()
    }
}
