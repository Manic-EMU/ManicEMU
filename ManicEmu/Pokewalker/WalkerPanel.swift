// SPDX-License-Identifier: AGPL-3.0-or-later
import Combine
import SwiftUI
import UniformTypeIdentifiers

final class WalkerPanel: BaseView, ShowableView {
    var closed: (() -> Void)?

    private enum Row: Equatable {
        case watch(on: Bool, locked: Bool, member: Bool)
        case enhanced(Bool), haptics(Bool), palette(Int), goal(Int)
        case history(Int), restore(WalkerBackup), reset, exportFile, importFile, restoreCloud
    }

    private let unit: WalkerUnit
    private var groups = [[Row]]()
    private var changes: AnyCancellable?
    private var loadingSnapshots = false
    private var headerHeight: CGFloat = 1
    private lazy var host = UIHostingController(rootView: WalkerHeader(unit: unit) { [weak self] height in
        self?.resizeHeader(to: height)
    })
    private var list: ASListPageView!
    private var palettes: [String] {
        let strings = R.string.localizable.self
        return [strings.walkerOriginal(), strings.walkerGraphite(), strings.walkerAmber(),
                strings.walkerOcean(), strings.walkerBlossom(), strings.walkerManic()]
    }
    private static let goals = Array(stride(from: 500, through: 99_000, by: 500))
    private lazy var goalStep = ASStep.quickStep(titles: Self.goals.map { $0.formatted() }, fixedWidth: true)

    required init?(parameters: Any...) {
        let values = parameters.first as? [Any] ?? parameters
        guard let unit = values.first as? WalkerUnit else { return nil }
        self.unit = unit
        super.init(frame: .zero)

        host.view.backgroundColor = .clear
        let width = R.Size.SheetWindowMaxSize.width - 2 * (R.Size.ContentSpaceMedium + R.Size.ContentSpaceExtraSmall)
        headerHeight = ceil(host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        groups = makeGroups()
        let option = GameOption.pokewalker
        let page = ASListPage(navigation: .defaultNavigation(title: option.title, titleIcon: option.icon),
                              sections: groups.indices.map(section), backgroundColor: .clear,
                              pageInsets: .insets(top: R.Size.SheetGrabberTopInset))
        list = ASListPageView(page)
        list.didActionOccurred = { [weak self] in self?.handle($0) }
        addSubview(list)
        list.snp.makeConstraints { $0.edges.equalToSuperview() }

        changes = unit.objectWillChange
            .merge(with: NotificationCenter.default.publisher(for: R.NotificationName.MembershipChange).map { _ in () })
            .merge(with: NotificationCenter.default.publisher(for: R.NotificationName.iCloudEnableChange).map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.refreshControls() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func didHide() {
        changes = nil
        unit.snapshots.flush(unit)
        closed?()
        closed = nil
    }

    //MARK: - Sections

    private func makeGroups() -> [[Row]] {
        let record = unit.record
        var result = [[Row]]()
#if SIDE_LOAD_WATCH || !SIDE_LOAD
        let locked = unit.busy || unit.handingOff || !(unit.local || record.phase == .remote) || (unit.local && unit.handle == nil)
        result.append([.watch(on: record.watch, locked: locked, member: PurchaseManager.isMember)])
#endif
        if unit.local {
            var settings: [Row] = [.enhanced(record.enhanced), .haptics(record.haptics)]
            if record.enhanced {
                settings += [.palette(record.palette), .goal(record.goal)]
            }
            result.append(settings)
        }
        result.append([.history(record.history.count + (record.trip == nil ? 0 : 1))])
        var actions = [Row]()
        if unit.local {
            if unit.canRestoreCloud { actions.append(.restoreCloud) }
            if unit.handle != nil { actions.append(.exportFile) }
            actions.append(.importFile)
        }
        if let kind = unit.backupKind { actions.append(.restore(kind)) }
        if unit.local && unit.handle != nil { actions.append(.reset) }
        if !actions.isEmpty { result.append(actions) }
        return result
    }

    private func section(_ index: Int) -> ASListPage.Section {
        let rows = groups[index]
        var section = ASListPage.Section(cells: rows.map(cell))
        if case .watch = rows.first {
            section.footer = .texts([.smallText(R.string.localizable.walkerWatchHelp(), numberOfLines: 0)], pin: false)
        } else if case .enhanced = rows.first {
            section.header = .defaultHeader(title: R.string.localizable.walkerSettings())
        }
        // A non-pinned section header travels with the list from the first point of a drag.
        if index == 0 { section.header = .custom(host.view, pin: false, height: headerHeight) }
        return section
    }

    private func resizeHeader(to height: CGFloat) {
        let height = ceil(height)
        guard let list, height > 0, height != headerHeight else { return }
        headerHeight = height
        list.updateSectionData(section(0), section: 0, reloadView: false)
        list.collectionView.collectionViewLayout.invalidateLayout()
    }

    private func refreshControls() {
        let previous = groups
        groups = makeGroups()
        guard previous != groups else { return }
        guard previous.count == groups.count else {
            list.sections = groups.indices.map(section)
            return
        }
        for index in groups.indices where groups[index] != previous[index] {
            list.updateSectionData(section(index), section: index)
        }
    }

    private func cell(_ row: Row) -> ASListPage.Cell {
        let strings = R.string.localizable.self
        switch row {
        case .watch(let on, let locked, let member):
            let title: ASText = member ? .largeText(strings.walkerWatch()) :
                .largeTextFolowedByIcon(icon: .symbol(.crownFill, colors: [R.Color.Yellow]), text: strings.walkerWatch())
            return .normal([.icon(.symbol(.applewatch)), .title(title),
                            .switch(.init(state: locked ? .disabled : on ? .on : .off))], enablePressEffect: false)
        case .enhanced(let enabled):
            return .normal([.icon(.symbol(.sparkles)), .title(.largeText(strings.walkerEnhanced())),
                            .detail(.extraSmallText(strings.walkerEnhancedHelp(), numberOfLines: 0)),
                            .switch(.init(state: enabled ? .on : .off))], enablePressEffect: false)
        case .haptics(let enabled):
            return .iconTitleDetailSwitchCell(icon: .symbol(.waveform), title: strings.walkerHaptics(),
                                              state: enabled ? .on : .off, enablePressEffect: false)
        case .palette(let index):
            return .iconTitleChevronCell(icon: .symbol(.paintpalette), title: strings.walkerPalette(),
                                         chevronTitle: palettes.indices.contains(index) ? palettes[index] : strings.walkerOriginal())
        case .goal(let value):
            var step = goalStep
            step.index = Self.goals.firstIndex(of: value) ?? 0
            return .normal([.icon(.symbol(.target)), .title(.largeText(strings.walkerGoal())),
                            .step(step)], enablePressEffect: false)
        case .history(let count):
            return .iconTitleChevronCell(icon: .symbol(.clockArrowCirclepath), title: strings.walkerHistory(),
                                         chevronTitle: count > 0 ? count.formatted() : nil)
        case .exportFile:
            return .iconTitleChevronCell(icon: .symbol(.squareAndArrowUp), title: strings.walkerExport())
        case .importFile:
            return .iconTitleChevronCell(icon: .symbol(.squareAndArrowDown), title: strings.walkerImport())
        case .restoreCloud:
            return .iconTitleChevronCell(icon: .symbolImage(R.image.icloudsync_iconSymbols()), title: strings.walkerCloudRestore())
        case .restore(let kind):
            return .iconTitleDetailCell(icon: .symbol(.arrowCounterclockwise),
                                        title: kind == .reset ? strings.walkerUndoReset() : strings.walkerRestore())
        case .reset:
            return .normal([.icon(.symbol(.arrowCounterclockwiseCircle, colors: [R.Color.Red])),
                            .title(.largeText(strings.walkerReset(), color: R.Color.Red)),
                            .button(.smallIconButton(icon: .symbolImage(R.image.info_iconSymbols(),
                                                                        colors: [R.Color.LabelSecondary]),
                                                     background: .clear))])
        }
    }

    //MARK: - Actions

    private func handle(_ action: ASListPage.Action) {
        if action.navigationValue?.isTapClose == true { hide(); return }
        guard let item = action.normalItemValue else { return }
        let index = item.indexPath
        guard groups.indices.contains(index.section), groups[index.section].indices.contains(index.row) else { return }
        let row = groups[index.section][index.row]
        let strings = R.string.localizable.self
        if let sub = item.subActions {
            if let state = sub.itemStyle.switchValue?.state {
                guard state != .disabled else { return }
                let enabled = state == .on
                switch row {
                case .watch:
                    setWatch(enabled)
                    refreshControls()
                    if unit.record.watch != enabled {
                        list.updateCellData(cell(groups[index.section][index.row]), indexPath: index)
                    }
                    return
                case .enhanced: unit.record.enhanced = enabled
                case .haptics: unit.record.haptics = enabled
                default: return
                }
                unit.persist()
            } else if case .goal = row, let step = sub.extraValue as? ASStep, Self.goals.indices.contains(step.index) {
                unit.record.goal = Self.goals[step.index]
                unit.persist()
            } else if row == .reset, sub.itemStyle.buttonValue != nil {
                UIView.makeAlert(title: strings.walkerReset(), detail: strings.walkerOldSave(),
                                 cancelTitle: strings.walkerDone())
            }
            return
        }
        switch row {
        case .palette(let selected):
            OptionsSheetView.show(icon: .symbol(.paintpalette), title: strings.walkerPalette(),
                                  options: palettes, selectedIndex: selected, groupTogether: true) { [weak self] index in
                guard let self, let index, self.unit.local else { return }
                self.unit.record.palette = index
                self.unit.persist()
            }
        case .history: showHistory()
        case .restoreCloud: showCloudSnapshots()
        case .exportFile:
            do {
                let url = try unit.exportBackup()
                ShareManager.shareFile(fileUrl: url, in: hostingWindowScene)
            } catch { unit.problem = error.localizedDescription }
        case .importFile:
            UIView.makeAlert(title: strings.walkerImport(), detail: strings.walkerImportWarning(),
                             confirmTitle: strings.confirmTitle(), confirmTitleColor: R.Color.Red, confirmAction: { [weak self] in
                guard let self else { return }
                FilesImporter.shared.presentImportController(supportedTypes: [.propertyList], allowsMultipleSelection: false,
                    manualHandle: { [weak self] urls in
                        if let url = urls.first { self?.unit.importBackup(url) }
                    }, in: self.hostingWindowScene)
            })
        case .restore(let kind):
            let title = kind == .reset ? strings.walkerUndoReset() : strings.walkerRestore()
            let detail = kind == .handoff ? strings.walkerRecoveryWarning() : strings.walkerImportWarning()
            UIView.makeAlert(title: title, detail: detail, confirmTitle: title, confirmTitleColor: R.Color.Red,
                             confirmAction: { [weak self] in self?.unit.recover(kind) })
        case .reset:
            let detail = strings.walkerConfirm() + "\n\n" + strings.walkerResetGamePairing()
            UIView.makeAlert(title: strings.walkerReset(), detail: detail, confirmTitle: strings.walkerReset(),
                             confirmTitleColor: R.Color.Red, confirmAction: { [weak self] in self?.unit.reset() })
        default: break
        }
    }

    private func showCloudSnapshots() {
        guard !loadingSnapshots, unit.canRestoreCloud, !unit.handingOff, !unit.busy else { return }
        loadingSnapshots = true
        WalkerSnapshots.choices(for: unit) { [weak self] choices in
            guard let self else { return }
            self.loadingSnapshots = false
            guard self.changes != nil, self.unit.canRestoreCloud else { return }
            let strings = R.string.localizable.self
            let title = strings.walkerCloudRestore()
            guard !choices.isEmpty else {
                UIView.makeAlert(title: title, detail: strings.walkerCloudEmpty(), cancelTitle: strings.walkerDone())
                return
            }
            let labels = choices.map { $0.date.formatted(date: .abbreviated, time: .shortened) + " · " + $0.name }
            OptionsSheetView.show(icon: .symbolImage(R.image.icloudsync_iconSymbols()), title: title,
                                  options: labels, optionType: .chevron) { [weak self] index in
                guard let index, choices.indices.contains(index) else { return }
                let choice = choices[index]
                UIView.makeAlert(title: title, detail: labels[index] + "\n\n" + strings.walkerCloudWarning(),
                                 confirmTitle: strings.confirmTitle(), confirmTitleColor: R.Color.Red,
                                 confirmAction: { [weak self] in self?.unit.importBackup(choice.url, cloudDigest: choice.digest) })
            }
        }
    }

    private func setWatch(_ enabled: Bool) {
        guard !unit.busy, !unit.handingOff else { return }
        if enabled {
            guard PurchaseManager.isMember else {
                topViewController(in: hostingWindowScene)?.present(PurchaseViewController(featuresType: .advance), animated: true)
                return
            }
            WalkerLink.shared.send(unit, temporary: false)
        } else if unit.local {
            WalkerLink.shared.unlink(unit)
        } else {
            WalkerLink.shared.request(unit, temporary: false)
        }
    }

    private func showHistory() {
        let strings = R.string.localizable.self
        let trips = [unit.record.trip].compactMap { $0 } + unit.record.history
        var sections = trips.map { trip in
            let partner = trip.partner
            var title = ASText.largeText(partner.name)
            if !partner.needsRouteImage {
                title = .largeText("\(partner.name) · \(partner.route)")
            } else if let image = partner.routeImage {
                let prefix = partner.name + " · "
                title = .largeText(prefix)
                title.textIcons = [.init(icon: .image(image.withTintColor(R.Color.LabelPrimary)),
                                         position: UInt(prefix.count),
                                         iconSize: image.size.width / R.Size.LabelIconSizeToFontSizeRatio)]
            }
            let dates = trip.start.formatted() + " – " + (trip.end?.formatted() ?? strings.walkerActive())
            let stats = "\(trip.steps.formatted()) \(strings.walkerSteps()) · +\(trip.earned) W · −\(trip.spent) W"
            let rewards = "\(strings.walkerCatch()) \(trip.caught) · \(strings.walkerItems()) \(trip.items)"
            let cell = ASListPage.Cell.normal([.title(title), .detail(.smallText("\(stats)\n\(rewards)", numberOfLines: 0))],
                                               enablePressEffect: false)
            return ASListPage.Section(cells: [cell], header: .texts([.smallText(dates, numberOfLines: 0)], pin: false),
                                      itemLayout: .fixedHeight(R.Size.ItemHeightExtraLarge))
        }
        if sections.isEmpty {
            sections = [.init(cells: [.iconTitleDetailCell(icon: .symbol(.figureWalk), title: strings.walkerNoHistory(),
                                                           enablePressEffect: false)])]
        }
        let page = ASListPage(navigation: .defaultNavigation(title: strings.walkerHistory(), titleIcon: .symbol(.clockArrowCirclepath)),
                              sections: sections, backgroundColor: .clear)
        ASSheetView.show(.init(style: .listPage(page)), action: { action, _ in
            if action.isTapBackground || action.listPageValue?.navigationValue?.isTapClose == true { return .dismiss() }
            return .none
        })
    }
}

private struct WalkerHeader: View {
    @ObservedObject var unit: WalkerUnit
    let heightChanged: (CGFloat) -> Void
    @State private var ready = false

    var body: some View {
        VStack(spacing: R.Size.ContentSpaceMedium) {
            device
            if let status = unit.status {
                HStack {
                    metric("WalkerSteps", status.todaySteps)
                    metric("WalkerWatts", status.watts)
                    metric("WalkerDays", status.totalDays ?? 0)
                }
                .padding(R.Size.ContentSpaceSmall)
                .background(Color(uiColor: R.Color.BackgroundSecondary), in: RoundedRectangle(cornerRadius: R.Size.CornerRadiusLarge))
                if unit.record.enhanced && unit.record.trip != nil {
                    ProgressView(value: min(1, Double(status.todaySteps) / Double(max(1, unit.record.goal))))
                    Text("\(20 - (status.partialWatt ?? status.totalSteps % 20)) \(R.string.localizable.walkerNext()) · \(status.watts / 10) × Radar")
                        .font(.caption)
                }
            }
            if let problem = unit.problem {
                Button { unit.problem = nil } label: { Text(problem).font(.footnote).foregroundColor(.orange) }
            }
        }
        .padding(.vertical, R.Size.ContentSpaceMedium)
        .tint(Color(uiColor: R.Color.Main))
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { heightChanged(proxy.size.height) }
                .onChange(of: proxy.size.height) { heightChanged($0) }
        })
        .onChange(of: unit.record.phase) { _ in ready = false }
    }

    private func syncButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
    }

    @ViewBuilder private var device: some View {
        if unit.local && unit.handle != nil {
            WalkerScreen(unit: unit) { ready = true }.frame(maxWidth: 290)
            if unit.status?.registered == false { Text(R.string.localizable.walkerPair()).font(.footnote).foregroundColor(.secondary) }
            if unit.record.temporary || ready {
                Text(R.string.localizable.walkerReady()).font(.footnote.bold())
                if unit.record.temporary {
                    syncButton(R.string.localizable.walkerSendBack()) { WalkerLink.shared.send(unit, temporary: false) }
                }
            }
        } else if unit.local {
            Text(R.string.localizable.walkerOpenFailed()).foregroundStyle(.orange)
        } else {
            Image(systemName: "applewatch").font(.system(size: 72)).foregroundColor(Color(uiColor: R.Color.Main)).padding(.top,28)
            Text(walkerText(unit.record.phase == .remote ? "WalkerOnWatch" : "WalkerSyncing")).font(.headline)
            if unit.record.phase == .revoking {
                Text(R.string.localizable.walkerRetiring()).font(.footnote).multilineTextAlignment(.center)
            }
            Text(unit.record.updated, style: .relative).font(.footnote).foregroundColor(.secondary)
            if unit.record.phase == .remote {
                syncButton(R.string.localizable.walkerConnect()) { WalkerLink.shared.request(unit, temporary: true) }
            } else {
                syncButton(R.string.localizable.walkerRetry()) { WalkerLink.shared.retry(unit) }
            }
        }
        if let partner = unit.status?.pokemon {
            VStack(spacing: 3) {
                Text("\(partner.name) · Lv. \(partner.level)")
                if !partner.needsRouteImage { Text(partner.route) }
                else if let image = partner.routeImage { Image(uiImage: image).renderingMode(.template) }
            }.font(.subheadline.bold()).multilineTextAlignment(.center)
        }
    }

    private func metric(_ label: String, _ n: Int) -> some View {
        VStack { Text(walkerText(label)).font(.caption).foregroundColor(.secondary); Text(n.formatted()).bold().monospacedDigit() }
            .frame(maxWidth: .infinity)
    }

}

private extension WalkerStatus.Partner {
    /// Both headers and history cells use the cartridge label for custom character tables.
    var routeImage: UIImage? {
        guard let routePixels, routePixels.count == 320 else { return nil }
        let bytes = [UInt8](routePixels)
        let columns = (0..<80).filter { x in
            bytes[x*2] | bytes[x*2+1] | bytes[160+x*2] | bytes[161+x*2] != 0
        }
        guard let start = columns.first, let end = columns.last else { return nil }
        let size = CGSize(width: end - start + 1, height: 16)
        return UIGraphicsImageRenderer(size: size).image { context in
            for y in 0..<16 {
                for x in start...end {
                    let index = y / 8 * 160 + 2 * x
                    let high = Int(bytes[index] >> (y % 8) & 1)
                    let low = Int(bytes[index + 1] >> (y % 8) & 1)
                    let ink = high * 2 + low
                    guard ink != 0 else { continue }
                    UIColor(white: 0, alpha: CGFloat(ink) / 3).setFill()
                    context.fill(CGRect(x: x - start, y: y, width: 1, height: 1))
                }
            }
        }
    }
}
