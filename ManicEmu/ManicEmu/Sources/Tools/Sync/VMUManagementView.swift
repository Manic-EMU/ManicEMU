// SPDX-License-Identifier: AGPL-3.0-or-later

import RealmSwift
import UniformTypeIdentifiers

enum VMUCards {
    private static var token: NotificationToken?
    static let changed = Notification.Name("ManicVMUCardsChanged")
    static var directory: URL { URL(fileURLWithPath: R.Path.Flycast).appendingPathComponent("dc", isDirectory: true) }

    static func observeLibrary() {
        let games = Database.realm.objects(Game.self).where {
            $0.gameType == .dc && $0.id != Game.vmuHomeID && !$0.isDeleted
        }
        token = games.observe(keyPaths: ["gameType", "isDeleted"]) { _ in
            DispatchQueue.main.async {
                let realm = Database.realm
                if games.isEmpty {
                    if let home = realm.object(ofType: Game.self, forPrimaryKey: Game.vmuHomeID), !home.isDeleted {
                        try? realm.write { realm.delete(home) }
                    }
                } else if Settings.defalut.getExtraBool(key: ExtraKey.hideVMUHome.rawValue) != true {
                    generateHome()
                }
            }
        }
    }

    static func generateHome() {
        let realm = Database.realm
        let existing = realm.object(ofType: Game.self, forPrimaryKey: Game.vmuHomeID)
        let title = R.string.localizable.vmuManagement()
        let hidden = Settings.defalut.getExtraBool(key: ExtraKey.hideVMUHome.rawValue) == true
        if let existing, !existing.isDeleted, existing.name == title, !hidden { return }
        Game.change { realm in
            if hidden { setHomeHidden(false) }
            let game = existing ?? Game()
            if existing == nil { game.id = Game.vmuHomeID }
            game.gameType = .dc
            game.name = title
            game.isDeleted = false
            if existing == nil { realm.add(game) }
        }
    }

    /// The launcher has no ROM or save file. Leave Flycast and Watch data alone.
    static func removeHome(_ game: Game, in realm: Realm) {
        setHomeHidden(true)
        if Settings.defalut.iCloudSyncEnable {
            game.isDeleted = true
        } else {
            realm.delete(game)
        }
    }

    /// Persist the preference in the same Realm write as the launcher.
    private static func setHomeHidden(_ hidden: Bool) {
        let settings = Settings.defalut
        let key = ExtraKey.hideVMUHome.rawValue
        settings.extras = Settings.updateExtra(extras: settings.extras ?? Data(), key: key, value: hidden)
            ?? [key: hidden].jsonData()
    }

    private static var biosLocations: [URL] {
        [URL(fileURLWithPath: R.Path.BIOS), directory].map { $0.appendingPathComponent(VMUImage.firmwareName) }
    }

    static var bios: URL? { biosLocations.first(where: VMUImage.validFirmware) }

    static var firmwareRemoved: Bool {
        biosLocations.allSatisfy { url in
            do { _ = try FileManager.default.attributesOfItem(atPath: url.path); return false }
            catch let error as CocoaError { return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile }
            catch { return false }
        }
    }

    // The frontend sorts saves by core. Older unsorted saves may live in Documents.
    private static var locations: [(prefix: String, folder: URL)] {
        [("", directory), ("core/", URL(fileURLWithPath: R.Path.Flycast, isDirectory: true)),
         ("root/", URL(fileURLWithPath: R.Path.LibretroSavePath, isDirectory: true))]
    }

    static func key(_ url: URL) -> String {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        let prefix = locations.first { $0.folder.standardizedFileURL.path == parent }?.prefix ?? ""
        return prefix + url.lastPathComponent
    }

    static func isPerGame(_ url: URL) -> Bool {
        url.lastPathComponent.range(of: #"(?i)^.+\.[a-d][12]\.bin$"#, options: .regularExpression) != nil
    }

    static func card(for key: String) -> URL? {
        let name = (key as NSString).lastPathComponent
        guard let location = locations.first(where: { $0.prefix + name == key }),
              name.lowercased().hasSuffix(".bin") else { return nil }
        let url = location.folder.appendingPathComponent(name)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return url
    }

    static var urls: [URL] {
        var cards = [URL]()
        for location in locations {
            guard let urls = try? FileManager.default.contentsOfDirectory(at: location.folder,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles) else { continue }
            for url in urls {
                let name = url.lastPathComponent.lowercased()
                guard name.hasSuffix(".bin"), name != "dc_nvmem.bin",
                      location.prefix.isEmpty || isPerGame(url),
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                // Outside dc, require a valid card before offering management or deletion.
                if location.prefix.isEmpty && name.range(of: #"((^|_)vmu_save_|\.)[a-d][12]\.bin$"#, options: .regularExpression) != nil
                    || (try? read(url)) != nil {
                    cards.append(url)
                }
            }
        }
        return cards.sorted {
            if isPerGame($0) != isPerGame($1) { return !isPerGame($0) }
            return key($0).localizedStandardCompare(key($1)) == .orderedAscending
        }
    }

    static func title(_ url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.replacingOccurrences(of: "vmu_save_", with: "VMU ", options: [.caseInsensitive, .backwards])
    }

    static func read(_ url: URL) throws -> VMUImage {
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == VMUImage.byteCount else { throw VMUImage.Failure.damaged }
        return try VMUImage(Data(contentsOf: url))
    }

    static func notify() {
        NotificationCenter.default.post(name: changed, object: nil)
#if SIDE_LOAD_WATCH || !SIDE_LOAD
        WatchSyncService.shared.refresh()
#endif
    }
}

final class VMUManagementView: BaseView, ShowableView {
    private let card: URL?
    private var urls = [URL]()
    private struct CardInfo: Equatable {
        let modified: Date
        let size: Int
        let free: Int?

        init?(_ url: URL) {
            guard let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let date = values.contentModificationDate, let size = values.fileSize else { return nil }
            modified = date
            self.size = size
            free = try? VMUCards.read(url).available
        }
    }
    private var cardInfo = [URL: CardInfo]()
    private var image: VMUImage?
    private enum ItemID: Hashable {
        case card(URL)
        case file(Int)
    }
    private var isEditMode = false
    private var selectedItems = Set<ItemID>()
    private var list: ASListPageView!
    private var entries: [VMUImage.Entry] { image?.entries ?? [] }
    private var itemIDs: [ItemID] { card == nil ? urls.map(ItemID.card) : entries.map { .file($0.offset) } }
    private var icons = [Int: ASIcon]()
    private var allSelected: Bool { !selectedItems.isEmpty && selectedItems.count == itemIDs.count }

    static func presentList() { Self.show() }

    required init?(parameters: Any...) {
        let values = parameters.first as? [Any] ?? parameters
        card = values.first as? URL
        super.init(frame: .zero)
        NotificationCenter.default.addObserver(self, selector: #selector(reloadCards), name: VMUCards.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reloadCards), name: UIApplication.didBecomeActiveNotification, object: nil)
        reloadCards()
        list = ASListPageView(page())
        list.allowsItemLongPress = { [weak self] index in
            guard let self, !self.isEditMode else { return false }
            return index.section == self.list.sections.count - 1 && self.itemIDs.indices.contains(index.item)
        }
        list.didActionOccurred = { [weak self] in self?.handle($0) }
        addSubview(list)
        list.snp.makeConstraints { $0.edges.equalToSuperview() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func reloadCards() {
        urls = card == nil ? VMUCards.urls : []
        cardInfo.removeAll()
        for url in urls { cardInfo[url] = CardInfo(url) }
        image = card.flatMap { try? VMUCards.read($0) }
        icons.removeAll()
        for entry in entries { icons[entry.offset] = fileIcon(entry) }
        isEditMode = false
        selectedItems.removeAll()
        list?.updatePage(page())
    }

    private func fileIcon(_ entry: VMUImage.Entry) -> ASIcon {
        if let rgba = image?.iconRGBA(for: entry),
           let provider = CGDataProvider(data: rgba as CFData),
           let bitmap = CGImage(width: 32, height: 32, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 128,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
            return .image(UIImage(cgImage: bitmap), cornerStyle: .radius(R.Size.ContentSpaceTiny))
        }
        return entry.isGame ? .symbol(.gamecontroller) : .symbolImage(R.image.viewsavestates_iconSymbols())
    }

    private func page() -> ASListPage {
        let strings = R.string.localizable.self
        let canEdit = !itemIDs.isEmpty
        let cardIcon = ASIcon.symbol(.memorychip, weight: .medium)
        var navigation = ASListPage.Navigation.defaultNavigation(
            title: card.map(VMUCards.title) ?? strings.vmuManagement(),
            tools: canEdit ? [.symbolImage(R.image.selectedit_iconSymbols())] : [],
            edit: canEdit ? (allSelected ? strings.deSelectAll() : strings.selectAll()) : nil)
        navigation.titleIcon = cardIcon
        navigation.state = isEditMode ? .edit : .normal
        var sections = [ASListPage.Section]()
        var blank: ASListPage.BlankSlate?
        if let card {
            if let image {
                let used = image.limit - image.available
                sections.append(.init(cells: [.iconTitleProgressCell(
                    icon: .symbol(.externaldrive),
                    title: strings.vmuUsage(used, image.limit),
                    progress: .init(value: Float(used) / Float(image.limit)))]))
            }
#if SIDE_LOAD_WATCH || !SIDE_LOAD
            let enabled = WatchSyncService.shared.sendsVMU(card)
            if !isEditMode, image != nil || enabled {
                let toggle = ASListPage.Cell.iconTitleDetailSwitchCell(
                    icon: .symbol(.applewatch),
                    title: strings.vmuSend(), state: enabled ? .on : .off, enablePressEffect: false)
                sections.append(.init(cells: [toggle],
                                      header: .texts([.smallText("\n" + strings.vmuSyncHelp(), numberOfLines: 0)], pin: false)))
            }
#endif
            if entries.isEmpty {
                let empty = ASListPage.Cell.iconTitleDetailCell(
                    icon: .symbol(image == nil ? .exclamationmarkTriangle : .tray),
                    title: image == nil ? strings.vmuInvalidTitle() : strings.vmuNoFiles(),
                    detail: image == nil ? strings.vmuInvalid() : nil, enablePressEffect: false)
                sections.append(.init(cells: [empty]))
            } else {
                let cells: [ASListPage.Cell] = entries.map { entry in
                    let title = entry.title.isEmpty ? entry.name : entry.title
                    let kind = entry.isGame ? strings.vmuMini() : strings.vmuFile()
                    let detail = strings.vmuEntry(kind, entry.chain.count) + (title == entry.name ? "" : " · " + entry.name)
                    let icon = icons[entry.offset]
                    if isEditMode {
                        return .iconTitleDetailRadioCell(icon: icon, iconSize: R.Size.IconSizeExtraLarge.width,
                            title: title, detail: detail, isSelected: selectedItems.contains(.file(entry.offset)))
                    }
                    return .iconTitleDetailCell(icon: icon, iconSize: R.Size.IconSizeExtraLarge.width,
                                                title: title, detail: detail, enablePressEffect: false)
                }
                sections.append(.init(cells: cells, header: .texts([.smallText(strings.vmuContents())], pin: false)))
            }
        } else {
            let cells: [ASListPage.Cell] = urls.map { url in
                let free = cardInfo[url]?.free
                let kind = VMUCards.isPerGame(url) ? strings.vmuPerGame() : strings.vmuShared()
                var detail = kind + " · " + (free.map { strings.vmuFree($0) } ?? strings.vmuInvalidTitle())
#if SIDE_LOAD_WATCH || !SIDE_LOAD
                if WatchSyncService.shared.sendsVMU(url) { detail += " · Apple Watch" }
#endif
                if isEditMode {
                    return .iconTitleDetailRadioCell(icon: cardIcon, title: url.lastPathComponent, detail: detail,
                                                     isSelected: selectedItems.contains(.card(url)))
                }
                return .iconTitleDetailChevronCell(icon: cardIcon, title: url.lastPathComponent, detail: detail)
            }
            sections.append(.init(cells: cells, header: .texts([.smallText(strings.vmuHelp(), numberOfLines: 0)], pin: false)))
            if cells.isEmpty {
                blank = .init(icon: .image(R.image.dc_group_brand()), title: strings.vmuEmpty(),
                              layoutInsets: .insets(bottom: R.Size.ContentInsetBottom(window: hostingWindow) + R.Size.ButtonExtraLarge))
            }
        }
        let white = R.Color.LabelPrimary.forceStyle(.dark)
        var result = ASListPage(navigation: navigation, sections: sections,
                                bottom: isEditMode || (card != nil && image == nil) ? nil : .large(
                                    title: card == nil ? strings.vmuCreate() : strings.vmuImport(),
                                    titleColor: white, titleAlignment: .center, background: R.Color.Main),
                                blankSlate: blank, backgroundColor: .clear,
                                pageInsets: .insets(top: R.Size.SheetGrabberTopInset), enableLongPress: canEdit)
        if !selectedItems.isEmpty {
            result.tool = .defaultTool(otherIcons: [.symbolImage(R.image.delete_iconSymbols(), colors: [R.Color.Red])], hideMainIcon: true)
        }
        return result
    }

    private func handle(_ action: ASListPage.Action) {
        let wasEditing = isEditMode
        if let nav = action.navigationValue {
            if nav.isTapClose { hide(); return }
            if nav.tapToolsValue != nil { isEditMode = true }
            if nav.isTapEdit { selectedItems = allSelected ? [] : Set(itemIDs) }
            if nav.isTapCancel { isEditMode = false; selectedItems.removeAll() }
        } else if action.isBottom {
            if card == nil { createCard() } else { importGame() }
            return
        } else if action.toolValue?.tapOthersValue == 0 {
            if let image {
                let offsets = Set(entries.filter { selectedItems.contains(.file($0.offset)) }.map(\.offset))
                UIView.makeAlert(detail: R.string.localizable.vmuDelete(), confirmTitle: R.string.localizable.removeTitle(),
                                 confirmAction: { [weak self] in self?.modify(image) { try $0.removing(offsets) } })
            } else if card == nil {
                confirmCardDeletion()
            }
            return
        } else if let index = action.normalItemValue?.indexPath ?? action.longPressValue {
#if SIDE_LOAD_WATCH || !SIDE_LOAD
            if let card, let item = action.normalItemValue, let state = item.subActions?.itemStyle.switchValue?.state {
                if state == .on && !PurchaseManager.isMember {
                    list.updateCellData(item.cellData.updateNormalSwitch(state: .off), indexPath: index)
                    topViewController(in: hostingWindowScene)?.present(PurchaseViewController(featuresType: .advance), animated: true)
                    return
                }
                WatchSyncService.shared.setVMU(card, enabled: state == .on)
                if state == .on, WatchSyncService.shared.vmuWaitingForWatch {
                    UIView.makeToast(message: R.string.localizable.vmuWait())
                }
                NotificationCenter.default.post(name: VMUCards.changed, object: nil)
                return
            }
#endif
            guard action.normalItemValue?.subActions == nil, index.section == list.sections.count - 1,
                  itemIDs.indices.contains(index.item), !(isEditMode && action.longPressValue != nil) else { return }
            let id = itemIDs[index.item]
            if !isEditMode, action.longPressValue == nil {
                if case let .card(url) = id { Self.show(parameters: url) }
                return
            }
            isEditMode = true
            if !selectedItems.insert(id).inserted { selectedItems.remove(id) }
        } else { return }
        let updated = page()
        list.navigation = updated.navigation
        if wasEditing != isEditMode { list.bottom = updated.bottom }
        list.tool = updated.tool
        list.sections = updated.sections
    }

    private func confirmCardDeletion() {
        let targets = urls.filter { selectedItems.contains(.card($0)) }
        guard !targets.isEmpty else { return }
        let strings = R.string.localizable.self
        let names = targets.map { VMUCards.key($0) }.joined(separator: "\n")
        let snapshots = cardInfo
        var detail = strings.vmuDeleteCards(names)
#if SIDE_LOAD_WATCH || !SIDE_LOAD
        if targets.contains(where: WatchSyncService.shared.sendsVMU) {
            detail += "\n\n" + strings.vmuDeleteWatch()
        }
#endif
        UIView.makeAlert(title: strings.vmuDeleteTitle(), detail: detail, confirmTitle: strings.confirmDelte(),
                         confirmAction: { [weak self] in
            guard let self, self.selectedItems == Set(targets.map(ItemID.card)) else { return }
            do {
                let current = Set(VMUCards.urls)
                guard !PlayViewController.isGaming, targets.allSatisfy({ url in
                    guard current.contains(url), let snapshot = snapshots[url] else { return false }
                    return CardInfo(url) == snapshot
                }) else { throw VMUImage.Failure.changed }
                for url in targets {
                    try FileManager.default.removeItem(at: url)
#if SIDE_LOAD_WATCH || !SIDE_LOAD
                    if WatchSyncService.shared.sendsVMU(url) { WatchSyncService.shared.setVMU(url, enabled: false) }
#endif
                }
            } catch {
                UIView.makeToast(message: error as? VMUImage.Failure == .changed ? strings.vmuChange() : strings.vmuDeleteError())
            }
            VMUCards.notify()
        })
    }

    private func createCard() {
        let directory = VMUCards.directory
        let available = VMUImage.ports.filter { !FileManager.default.fileExists(atPath: directory.appendingPathComponent("vmu_save_\($0).bin").path) }
        guard !available.isEmpty else { UIView.makeToast(message: R.string.localizable.vmuFull()); return }
        ChevronSheetView.show(title: R.string.localizable.vmuCreate(), stringOptions: available.map { "VMU " + $0 }, completion: { index in
            guard let index else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent("vmu_save_\(available[index]).bin")
                try VMUImage.blank().bytes.write(to: url, options: .withoutOverwriting)
                VMUCards.notify()
            } catch { UIView.makeToast(message: R.string.localizable.vmuError()) }
        })
    }

    private func modify(_ original: VMUImage, _ transform: (VMUImage) throws -> VMUImage) {
        guard let card else { return }
        let strings = R.string.localizable.self
        do {
            let updated = try transform(original)
            guard !PlayViewController.isGaming, VMUCards.urls.contains(card),
                  try Data(contentsOf: card) == original.bytes else { throw VMUImage.Failure.changed }
            try updated.bytes.write(to: card, options: .atomic)
            VMUCards.notify()
        } catch {
            let message: String
            switch error {
            case VMUImage.Failure.invalidGame: message = strings.vmuInvalidGame()
            case VMUImage.Failure.gameExists: message = strings.vmuGameExists()
            case VMUImage.Failure.full: message = strings.vmuNoSpace()
            case VMUImage.Failure.changed: message = strings.vmuChange()
            default: message = strings.vmuError()
            }
            reloadCards()
            UIView.makeToast(message: message)
        }
    }

    private func importGame() {
        guard let image else { return }
        let types = ["vms", "dci"].compactMap { UTType(filenameExtension: $0) }
        FilesImporter.shared.presentImportController(supportedTypes: types, allowsMultipleSelection: false,
            manualHandle: { [weak self] urls in
                guard let url = urls.first else { return }
                self?.modify(image) { original in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65568 else {
                        throw VMUImage.Failure.invalidGame
                    }
                    let data = try Data(contentsOf: url)
                    let name = url.deletingPathExtension().lastPathComponent
                    if url.pathExtension.lowercased() == "dci" {
                        guard data.count > 32, data.count % 4 == 0 else { throw VMUImage.Failure.invalidGame }
                        var game = Data()
                        for i in stride(from: 32, to: data.count, by: 4) { game.append(contentsOf: data[i..<(i+4)].reversed()) }
                        return try original.installing(game, name: name, directory: Data(data.prefix(32)))
                    }
                    return try original.installing(data, name: name)
                }
            }, in: hostingWindowScene)
    }
}
