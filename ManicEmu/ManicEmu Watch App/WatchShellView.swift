//
//  WatchShellView.swift
//  ManicEmu Watch App
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import SwiftUI
import UIKit

struct WatchRootView: View {
    @ObservedObject private var library = WatchLibrary.shared
    @State private var playingID: String?
    @State private var showVMU = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // Navigation starts before the emulator publishes its playing ID.
        let inGame = playingID != nil || showVMU || library.showWalker || !library.playingGameId.isEmpty
        let showingMirror = library.showMirror && library.mirrorTitle != nil && !inGame
        NavigationStack {
            Group {
                if library.displayGames.isEmpty {
                    WatchDefaultPage()
                } else {
                    WatchHomePage(playingID: $playingID, showVMU: $showVMU)
                }
            }
            .navigationDestination(item: $playingID) { id in
                WatchGameScreen(gameID: id)
            }
        }
        .tint(WatchTint.color(library.accentHex))
        .allowsHitTesting(!showVMU && !library.showWalker)
        .accessibilityHidden(showVMU || library.showWalker)
        .overlay {
            if library.showWalker { WatchWalkerView().id(library.walkerSelection) }
            else if showVMU { WatchVMUView { showVMU = false } }
        }
        .allowsHitTesting(!showingMirror)
        .accessibilityHidden(showingMirror)
        .overlay {
            if showingMirror { WatchVMUMirror() }
        }
        .onChange(of: library.showMirror && inGame) { _, blocked in
            if blocked { library.showMirror = false }
        }
        .onChange(of: showingMirror) { _, visible in
            WatchSyncClient.shared.setViewingMirror(visible)
        }
        .onOpenURL { url in
            guard playingID == nil, !showVMU, library.playingGameId.isEmpty, url.scheme == "manicemu" else { return }
            if url.host == "library" {
                library.showWalker = false
                library.showMirror = false
                return
            }
            guard url.host == "walker",
                  let id = UUID(uuidString: url.lastPathComponent), library.walkers.contains(where: { $0.id == id }) else { return }
            library.walkerSelection = id
            library.showWalker = true
        }
        .onChange(of: library.games) { _, _ in WatchActivityPublisher.publish() }
        .onChange(of: library.playingGameId) { _, _ in WatchActivityPublisher.updatePlaying() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            WatchActivityPublisher.updatePlaying(active: phase == .active)
            if phase == .active { WalkerStore.shared.wake() }
            else { WalkerStore.shared.flushSnapshots() }
            WatchSyncClient.shared.setDisplayActive(phase == .active)
        }
        .overlay(alignment: .top) {
            GeometryReader { proxy in
                let top = max(proxy.safeAreaInsets.top, 32) + 6
                ZStack(alignment: .top) {
                    if let toast = library.toast {
                        WatchToastBanner(message: toast, top: top)
                            .id(toast)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: library.toast)
        }
        .overlay {
            if let loading = library.loading {
                VStack(spacing: 6) {
                    ProgressView()
                    Text(loading)
                        .font(.footnote)
                }
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .confirmationDialog(
            String(localized: "WatchSaveReplaceTitle"),
            isPresented: Binding(
                get: { library.pendingSaveGameId != nil && library.playingGameId.isEmpty },
                set: { _ in }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "WatchReplace")) {
                WatchSyncClient.shared.acceptPendingSave()
            }
            Button(String(localized: "WatchKeep"), role: .cancel) {
                WatchSyncClient.shared.rejectPendingSave()
            }
        } message: {
            Text(saveConflictMessage)
        }
    }

    /// Game title goes in the sentence when the translation has `%@`. Otherwise it leads the message.
    private var saveConflictMessage: String {
        let title = library.pendingSaveGameId.flatMap { library.game($0)?.record.title } ?? ""
        let template = String(localized: "WatchSaveReplaceDetail")
        guard !title.isEmpty else { return template }
        guard template.contains("%@") else { return "「\(title)」\n\(template)" }
        return String(format: template, title)
    }
}

/// Drops in from the top edge, the way a system notification does, then slides back out.
private struct WatchToastBanner: View {
    var message: String
    /// Distance from the physical top. Includes the status clock so the capsule sits under the time.
    var top: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: top)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .modifier(WatchToastGlass())
                .padding(.horizontal, 8)
        }
    }
}

/// Notification glass. watchOS 26 draws a real glass capsule; earlier systems use the thin material.
private struct WatchToastGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 26, *) {
            content
                .glassEffect(Glass.regular, in: Capsule())
                .tint(nil)
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

struct WatchDefaultPage: View {
    /// Design frame is 187×223. Spacing scales with the watch width; type sizes stay at the spec.
    private let designWidth: CGFloat = 187

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / designWidth
            ScrollView {
                VStack(spacing: 0) {
                    Image("import_ip")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 146.939 * scale, height: 110.204 * scale)
                        .padding(.top, 25.41 * scale)
                    Text(String(localized: "WatchEmptyTitle"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.top, 10 * scale)
                    Text(String(localized: "WatchEmptyDetail"))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10 * scale)
                        .padding(.horizontal, 12 * scale)
                        .padding(.bottom, 16)
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.black)
        .ignoresSafeArea(edges: .top)
    }
}

struct WatchHomePage: View {
    @ObservedObject private var library = WatchLibrary.shared
    @Binding var playingID: String?
    @Binding var showVMU: Bool
    @State private var showFilter = false
    /// Stays on through the filter fade, so the carousel is enabled only after the list is gone.
    @State private var coverScrollLocked = false
    /// New carousel after the list leaves. A scroll view that was disabled does not take the crown back.
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
    @State private var debugScrollID: String?
#endif
    @State private var coverEpoch = 0
    /// Card kept on screen while the new carousel scrolls to it. Not a scroll-position binding.
    @State private var coverRestoreID: String?
    @State private var coverRestoreReady = false
    @State private var stableCoverID: String?
    @State private var coverCenters: [String: CGFloat] = [:]
    @State private var coverArt: [String: WatchCoverArt] = [:]

    private let designWidth: CGFloat = 187

    var body: some View {
        let games = library.visibleGames
        GeometryReader { proxy in
            let scale = proxy.size.width / designWidth
            let weights = focusWeights(for: games, width: proxy.size.width)
            ZStack {
                background(for: games, weights: weights)
                VStack(spacing: 0) {
                    header(scale: scale)
                        .padding(.top, 16 * scale)
                        .padding(.horizontal, 13 * scale)
                    Spacer(minLength: 0)
                    if games.isEmpty {
                        Text(String(localized: "WatchFilterEmpty"))
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12 * scale)
                    } else {
                        covers(games, scale: scale, width: proxy.size.width)
                    }
                    Spacer(minLength: 0)
                    if let game = focusedGame(in: games, weights: weights) {
                        infoRow(game: game, games: games, weights: weights, scale: scale)
                            .padding(.horizontal, 13 * scale)
                            .padding(.bottom, 16 * scale)
                    }
                }
                Group {
                    if showFilter {
                        WatchFilterPage(scale: scale) {
                            showFilter = false
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: showFilter)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: showFilter) { _, showing in
            if showing {
                coverScrollLocked = true
                coverRestoreID = nil
                coverRestoreReady = false
                return
            }
            // The list keeps the crown until its fade removes it. Mount a new carousel after that.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                DispatchQueue.main.async {
                    guard !showFilter else { return }
                    coverRestoreID = stableCoverID
                    coverRestoreReady = false
                    coverScrollLocked = false
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        coverEpoch += 1
                    }
                    DispatchQueue.main.async {
                        guard !showFilter, coverRestoreID != nil else { return }
                        coverRestoreReady = true
                    }
                }
            }
        }
        .onChange(of: coverTaskID, initial: true) { _, _ in
            coverArt = loadCoverArt()
        }
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        .manicDebugPage(1) { debugHome() }
#endif
    }

    private var coverTaskID: String {
        library.visibleGames.map { "\($0.id):\($0.record.coverHash)" }.joined(separator: "|")
    }

    private var scopeTitle: String {
        let visible = library.systemsInLibrary.filter { !library.excludedSystems.contains($0) }
        if library.excludedSystems.isEmpty || visible.count != 1 {
            return String(localized: "WatchAllGames")
        }
        return WatchSyncSystems.abbreviation(for: visible[0])
    }

    private func background(for games: [WatchStoredGame], weights: [String: CGFloat]) -> some View {
        let blended = blendedBackground(for: games, weights: weights)
        return LinearGradient(colors: [Color(uiColor: blended), .black], startPoint: .top, endPoint: .bottom)
    }

    private func header(scale: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 0) {
            WatchCircleButton(systemName: "line.3.horizontal.decrease") {
                showFilter = true
            }
            .accessibilityLabel(String(localized: "WatchFilter"))
            Spacer(minLength: 0)
            Text(scopeTitle)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
                // The row stays put; only the title drops clear of the status clock.
                .alignmentGuide(VerticalAlignment.center) { dimensions in
                    dimensions[VerticalAlignment.center] - 8 * scale
                }
        }
    }

    @ViewBuilder
    private func covers(_ games: [WatchStoredGame], scale: CGFloat, width: CGFloat) -> some View {
        let side = 106 * scale
        let gap = 7.2 * scale
        let inset = max(0, (width - side) / 2)
        ScrollViewReader { proxy in
            ZStack {
                ScrollView(.horizontal) {
                    HStack(alignment: .center, spacing: gap) {
                        ForEach(games) { game in
                            Button {
                                withAnimation(.snappy) {
                                    proxy.scrollTo(game.id, anchor: .center)
                                }
                            } label: {
                                coverCard(game, scale: scale, side: side)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(game.id)
                            .accessibilityLabel(game.record.title)
                            .background {
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: WatchCoverCenterKey.self,
                                        value: [game.id: geo.frame(in: .named("watchCovers")).midX]
                                    )
                                }
                            }
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                let progress = min(CGFloat(1), abs(phase.value))
                                return content.scaleEffect(1 - 0.1 * progress)
                            }
                        }
                    }
                    .frame(height: side)
                    .opacity(coverRestoreID == nil ? 1 : 0)
                    .animation(nil, value: coverRestoreID)
                }
                .scrollIndicators(.hidden)
                .scrollDisabled(showFilter || coverScrollLocked)
                .scrollTargetBehavior(WatchCoverSnapBehavior(pitch: side + gap, count: games.count))
                .scrollClipDisabled()
                .contentMargins(.horizontal, inset, for: .scrollContent)
                .coordinateSpace(name: "watchCovers")
                .frame(height: side)
                .allowsHitTesting(coverRestoreID == nil)
                .id(coverEpoch)
                if coverRestoreID != nil {
                    restingCovers(games, scale: scale, side: side, gap: gap, inset: inset, width: width)
                }
            }
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
            .onChange(of: debugScrollID) { _, target in
                guard let target else { return }
                proxy.scrollTo(target, anchor: .center)
                debugScrollID = nil
            }
#endif
            .onChange(of: coverEpoch) { _, epoch in
                guard epoch > 0, let id = coverRestoreID else { return }
                DispatchQueue.main.async {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        guard coverRestoreID == id else { return }
                        coverRestoreID = nil
                        coverRestoreReady = false
                    }
                }
            }
            .onPreferenceChange(WatchCoverCenterKey.self) { centers in
                guard !centers.isEmpty else { return }
                let weights = focusWeights(for: games, width: width, centers: centers)
                let focusedID = focusedGame(in: games, weights: weights)?.id
                if let restore = coverRestoreID {
                    guard coverRestoreReady, focusedID == restore else { return }
                    coverRestoreID = nil
                    coverRestoreReady = false
                }
                coverCenters = centers
                if let focusedID {
                    stableCoverID = focusedID
                }
            }
        }
    }

    private func coverCard(_ game: WatchStoredGame, scale: CGFloat, side: CGFloat) -> some View {
        let art = coverArt[game.id] ?? WatchCoverArt(image: nil, aspect: 1)
        let size = cardSize(aspect: art.aspect, scale: scale)
        let ready = game.id == WatchLibrary.walkerID || game.record.system == "dc" || FileManager.default.fileExists(atPath: library.romURL(for: game).path)
        return WatchCoverCard(image: art.image, size: size, showsDownload: !ready,
                              walker: game.id == WatchLibrary.walkerID, vmuLive: game.record.system == "dc" ? game.id == WatchLibrary.mirrorID : nil)
            .frame(width: side, height: side)
    }

    /// Holds the current card in place while the recreated carousel catches up.
    private func restingCovers(
        _ games: [WatchStoredGame],
        scale: CGFloat,
        side: CGFloat,
        gap: CGFloat,
        inset: CGFloat,
        width: CGFloat
    ) -> some View {
        let pitch = side + gap
        let index = games.firstIndex(where: { $0.id == coverRestoreID }) ?? 0
        return Color.clear
            .frame(height: side)
            .overlay(alignment: .leading) {
                HStack(alignment: .center, spacing: gap) {
                    ForEach(Array(games.enumerated()), id: \.element.id) { itemIndex, game in
                        let distance = abs(CGFloat(itemIndex - index)) * pitch
                        let progress = min(CGFloat(1), distance / max(width, 1))
                        coverCard(game, scale: scale, side: side)
                            .scaleEffect(1 - 0.1 * progress)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, inset)
                .offset(x: -CGFloat(index) * pitch)
                .fixedSize(horizontal: true, vertical: false)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func open(_ game: WatchStoredGame) {
        if game.id == WatchLibrary.walkerID { library.walkerSelection = nil; library.showWalker = true }
        else if game.id == WatchLibrary.mirrorID { library.showMirror = true }
        else if game.id == WatchLibrary.vmuID { showVMU = true }
        else { playingID = game.id }
    }

    private func infoRow(game: WatchStoredGame, games: [WatchStoredGame], weights: [String: CGFloat], scale: CGFloat) -> some View {
        let ready = game.id == WatchLibrary.walkerID || game.record.system == "dc" || FileManager.default.fileExists(atPath: library.romURL(for: game).path)
        return HStack(alignment: .center, spacing: 8 * scale) {
            ZStack(alignment: .leading) {
                ForEach(games) { item in
                    VStack(alignment: .leading, spacing: 2 * scale) {
                        Text(item.record.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(item.id == WatchLibrary.mirrorID ? String(localized: "WatchVMULive", defaultValue: "Live VMU display") : WatchPlayedText.line(for: item.lastPlayed))
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    .opacity(weights[item.id] ?? 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            WatchCircleButton(systemName: "play.fill") {
                open(game)
            }
            .disabled(!ready)
            .accessibilityLabel(game.record.title)
        }
    }

    private func cardSize(aspect: CGFloat, scale: CGFloat) -> CGSize {
        let maxSide = 106 * scale
        let safeAspect = aspect > 0 ? aspect : 1
        if safeAspect >= 1 {
            return CGSize(width: maxSide, height: maxSide / safeAspect)
        }
        return CGSize(width: maxSide * safeAspect, height: maxSide)
    }

    private func focusWeights(for games: [WatchStoredGame], width: CGFloat, centers: [String: CGFloat]? = nil) -> [String: CGFloat] {
        let resolved = centers ?? coverCenters
        guard let first = games.first else { return [:] }
        guard !resolved.isEmpty else { return [first.id: 1] }
        let pitch = width * (113.2 / designWidth)
        let mid = width / 2
        var weights: [String: CGFloat] = [:]
        for game in games {
            guard let center = resolved[game.id] else { continue }
            weights[game.id] = max(0, 1 - abs(center - mid) / max(pitch, 1))
        }
        if weights.values.allSatisfy({ $0 <= 0 }) {
            weights[first.id] = 1
        }
        return weights
    }

    private func focusedGame(in games: [WatchStoredGame], weights: [String: CGFloat]) -> WatchStoredGame? {
        games.max { (weights[$0.id] ?? 0) < (weights[$1.id] ?? 0) }
    }

    private func blendedBackground(for games: [WatchStoredGame], weights: [String: CGFloat]) -> UIColor {
        let samples = games.compactMap { game -> (UIColor, CGFloat)? in
            let weight = weights[game.id] ?? 0
            guard weight > 0 else { return nil }
            return (uiColor(hex: game.record.dominantHex), weight)
        }
        let total = samples.reduce(CGFloat(0)) { $0 + $1.1 }
        guard total > 0 else { return uiColor(hex: "") }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        for (color, weight) in samples {
            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            let share = weight / total
            red += r * share
            green += g * share
            blue += b * share
        }
        return UIColor(red: red, green: green, blue: blue, alpha: 1)
    }

    private func uiColor(hex: String) -> UIColor {
        var raw = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("#") { raw.removeFirst() }
        if raw.count == 8 { raw.removeFirst(2) }
        guard raw.count == 6, let value = UInt64(raw, radix: 16) else {
            return UIColor(red: 27 / 255, green: 27 / 255, blue: 32 / 255, alpha: 1)
        }
        return UIColor(red: CGFloat((value >> 16) & 0xff) / 255,
                       green: CGFloat((value >> 8) & 0xff) / 255,
                       blue: CGFloat(value & 0xff) / 255,
                       alpha: 1)
    }

    private func loadCoverArt() -> [String: WatchCoverArt] {
        let pairs = library.visibleGames.map { game -> (String, WatchCoverArt) in
            if game.record.system == "dc" || game.id == WatchLibrary.walkerID { return (game.id, WatchCoverArt(image: nil, aspect: 1)) }
            let url = library.coverURL(for: game.id)
            if let data = try? Data(contentsOf: url),
               let image = UIImage(data: data),
               image.size.width > 0,
               image.size.height > 0 {
                return (game.id, WatchCoverArt(image: image, aspect: image.size.width / image.size.height))
            }
            return (game.id, WatchCoverArt(image: nil, aspect: 1))
        }
        return Dictionary(uniqueKeysWithValues: pairs)
    }
}

private struct WatchCoverArt {
    var image: UIImage?
    var aspect: CGFloat
}

private struct WatchCoverCard: View {
    let image: UIImage?
    let size: CGSize
    let showsDownload: Bool
    let walker: Bool
    let vmuLive: Bool?

    private var cornerRadius: CGFloat { size.height * 10 / 57 }

    var body: some View {
        ZStack {
            Color(red: 27 / 255, green: 27 / 255, blue: 32 / 255)
            if walker {
                WalkerCover()
            } else if let vmuLive {
                VMUCover(live: vmuLive)
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image("logogrey")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width * 64.634 / 106, height: size.height * 34.902 / 106)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if showsDownload {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .padding(size.height * 4 / 106)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: size.height * 10 / 106)
    }
}

/// Same ladder as iOS `Date.timeAgo()`: years, months, weeks, days, hours, then minutes.
private enum WatchPlayedText {
    static func line(for date: Date?) -> String {
        guard let date else { return String(localized: "WatchNeverPlayed") }
        let components = Calendar.current.dateComponents([.minute, .hour, .day, .weekOfYear, .month, .year], from: date, to: Date())
        if let years = components.year, years > 0 {
            return format("WatchTimeAgoYearFormat", years)
        }
        if let months = components.month, months > 0 {
            return format("WatchTimeAgoMonthFormat", months)
        }
        if let weeks = components.weekOfYear, weeks > 0 {
            return format("WatchTimeAgoWeekFormat", weeks)
        }
        if let days = components.day, days > 0 {
            return format("WatchTimeAgoDayFormat", days)
        }
        if let hours = components.hour, hours > 0 {
            return format("WatchTimeAgoHourFormat", hours)
        }
        let minutes = components.minute ?? 0
        return format("WatchTimeAgoMinuteFormat", minutes > 0 ? minutes : 1)
    }

    private static func format(_ key: String.LocalizationValue, _ value: Int) -> String {
        String(format: String(localized: key), value)
    }
}

/// Each cover sits in the same container. Rest on the nearest one so touch and the crown both leave it centered.
private struct WatchCoverSnapBehavior: ScrollTargetBehavior {
    var pitch: CGFloat
    var count: Int

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard pitch > 1, count > 0 else { return }
        let index = min(max(Int((target.rect.origin.x / pitch).rounded()), 0), count - 1)
        target.rect.origin.x = CGFloat(index) * pitch
    }
}

private struct WatchCoverCenterKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct WatchFilterPage: View {
    @ObservedObject private var library = WatchLibrary.shared
    var scale: CGFloat
    var onDismiss: () -> Void

    var body: some View {
        // Settings gets the crown haptic from List. A ScrollView on watchOS scrolls the crown without that haptic.
        List {
            WatchRadioRow(title: String(localized: "WatchAllGames"), system: nil, selected: allSelected) {
                library.setExcluded([])
                onDismiss()
            }
            ForEach(library.systemsInLibrary, id: \.self) { system in
                WatchRadioRow(title: WatchSyncSystems.displayName(for: system), system: system, selected: selectedSystem == system) {
                    let excluded = Set(library.systemsInLibrary).subtracting([system])
                    library.setExcluded(excluded)
                    onDismiss()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .environment(\.defaultMinListRowHeight, 50)
        .contentMargins(.horizontal, 6, for: .scrollContent)
        .safeAreaInset(edge: .top, spacing: 8 * scale) {
            filterHeader(scale: scale)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: 24 * scale)
                .accessibilityHidden(true)
        }
        .background(.ultraThinMaterial)
        .ignoresSafeArea()
    }

    private func filterHeader(scale: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 0) {
            WatchCircleButton(systemName: "xmark") {
                onDismiss()
            }
            Spacer(minLength: 0)
            Text(String(localized: "WatchFilter"))
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
                // Same clearance as the library title: below the status clock, button unmoved.
                .alignmentGuide(VerticalAlignment.center) { dimensions in
                    dimensions[VerticalAlignment.center] - 8 * scale
                }
        }
        .padding(.top, 16 * scale)
        .padding(.horizontal, 13 * scale)
    }

    /// Empty exclusion means every platform stays visible.
    private var allSelected: Bool { library.excludedSystems.isEmpty }

    /// A platform is selected only when it is the single visible system.
    private var selectedSystem: String? {
        let visible = library.systemsInLibrary.filter { !library.excludedSystems.contains($0) }
        guard !allSelected, visible.count == 1 else { return nil }
        return visible[0]
    }
}

struct WatchRadioRow: View {
    @ObservedObject private var library = WatchLibrary.shared
    let title: String
    var system: String? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let accent = WatchTint.color(library.accentHex)
        return Button(action: action) {
            HStack(spacing: 8) {
                rowTitle(system: system, fallback: title)
                Spacer(minLength: 8)
                WatchRadioMark(selected: selected, accent: accent)
                    .frame(width: 20, height: 20)
            }
        }
        .buttonStyle(WatchFilterRowButtonStyle())
        .listRowInsets(EdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 6))
        .listRowBackground(Color.clear)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    @ViewBuilder
    private func rowTitle(system: String?, fallback: String) -> some View {
        if let system, let name = WatchBrandImage.name(for: system) {
            Image(name)
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(height: 14)
                .frame(maxWidth: 120, alignment: .leading)
        } else {
            Text(fallback)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}

/// Fixed 50pt row. The system glass button adds its own padding, which made these rows taller than the spec.
private struct WatchFilterRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WatchFilterRowPlate(isPressed: configuration.isPressed) {
            configuration.label
        }
    }
}

private struct WatchFilterRowPlate<Label: View>: View {
    var isPressed: Bool
    @ViewBuilder var label: () -> Label

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let content = label()
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
        if #available(watchOS 26, *) {
            content
                .glassEffect(Glass.clear.interactive(), in: shape)
                .tint(nil)
        } else {
            content
                .background(WatchPalette.backgroundSecondaryDark, in: shape)
                .opacity(isPressed ? 0.65 : 1)
        }
    }
}

/// Symbol-only system button. The plate matches the play symbol so a wider symbol does not grow the circle.
struct WatchCircleButton: View {
    var systemName: String
    var symbolColor: Color = .primary
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            // Keep the sizing symbol in the hit-test tree. `.hidden()` drops it, and a wider
            // symbol then has no view for the glass press to track, so the morph never ends.
            Image(systemName: "play.fill")
                .opacity(0)
                .accessibilityHidden(true)
                .overlay { symbol }
        }
        .watchSystemButton()
        .buttonBorderShape(.circle)
        .fixedSize()
    }

    @ViewBuilder
    private var symbol: some View {
        if systemName == "play.fill" {
            Image(systemName: "play.fill")
                .foregroundStyle(symbolColor)
                .scaledToFit()
        } else {
            Image(systemName: systemName)
                .resizable()
                .scaledToFit()
                .foregroundStyle(symbolColor)
        }
    }
}

/// Selected mark is a filled circle with a center dot. The open ring is the other state.
struct WatchRadioMark: View {
    var selected: Bool
    var accent: Color

    var body: some View {
        ZStack {
            if selected {
                Circle().fill(accent)
                Circle()
                    .fill(.white)
                    .scaleEffect(8.0 / 20.0)
            } else {
                Circle().strokeBorder(.white.opacity(0.5), lineWidth: 2)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Logos shared with iOS `GameType.brandImage`. Mega Drive follows the same US English check.
enum WatchBrandImage {
    static func name(for system: String) -> String? {
        switch system {
        case "dc": return "dc_group_brand"
        case "gb": return "gb_group_brand"
        case "gbc": return "gbc_group_brand"
        case "gba": return "gba_group_brand"
        case "snes": return "snes_group_brand"
        case "nes": return "nes_group_brand"
        case "fds": return "fds_group_brand"
        case "sg1000": return "sg1000_group_brand"
        case "ms": return "ms_group_brand"
        case "md": return prefersUS ? "md_group_brand_us" : "md_group_brand"
        case "gg": return "gg_group_brand"
        case "ngp": return "ngp_group_brand"
        case "ngpc": return "ngp_color_group_brand"
        default: return nil
        }
    }

    private static var prefersUS: Bool {
        let english = Locale.preferredLanguages.contains { $0.lowercased().hasPrefix("en") }
        let region = Locale.current.region?.identifier.uppercased() ?? ""
        return english && region == "US"
    }
}

enum WatchPalette {
    /// Dark value of iOS `R.Color.BackgroundSecondary` (`#1B1B20`).
    static let backgroundSecondaryDark = Color(red: 27.0 / 255.0, green: 27.0 / 255.0, blue: 32.0 / 255.0)
}

extension View {
    /// System button chrome. Clear glass ignores the screen tint, which otherwise fills the plate with the accent.
    /// Earlier systems use a prominent button filled with BackgroundSecondary's dark color.
    @ViewBuilder
    func watchSystemButton() -> some View {
        if #available(watchOS 26, *) {
            self.buttonStyle(.glass(Glass.clear.interactive()))
                .tint(nil)
        } else {
            self.buttonStyle(.borderedProminent)
                .tint(WatchPalette.backgroundSecondaryDark)
        }
    }
}

enum WatchTint {
    static func color(_ hex: String) -> Color {
        var raw = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("#") { raw.removeFirst() }
        if raw.count == 8 { raw.removeFirst(2) }
        guard raw.count == 6, let value = UInt64(raw, radix: 16) else {
            return Color(red: 1, green: 0.23, blue: 0.19)
        }
        return Color(red: Double((value >> 16) & 0xff) / 255,
                     green: Double((value >> 8) & 0xff) / 255,
                     blue: Double(value & 0xff) / 255)
    }
}

#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
private extension WatchHomePage {
    func debugHome() -> ManicDebugUI.Screen {
        if showVMU { return ManicDebugUI.Screen("vmu") }
        if showFilter {
            let page = ManicDebugUI.Screen("filter")
            page.key = { key in
                guard key == "b" else { return false }
                showFilter = false
                return true
            }
            page.controls.append(.init("filter.all", String(localized: "WatchAllGames"), "choice",
                                       value: String(library.excludedSystems.isEmpty), actions: ["tap", "select"]) { _ in
                library.setExcluded([])
                showFilter = false
                return true
            })
            for system in library.systemsInLibrary {
                let excluded = Set(library.systemsInLibrary).subtracting([system])
                page.controls.append(.init("filter." + system, WatchSyncSystems.displayName(for: system), "choice",
                                           value: String(!excluded.isEmpty && library.excludedSystems == excluded),
                                           actions: ["tap", "select"]) { _ in
                    library.setExcluded(excluded)
                    showFilter = false
                    return true
                })
            }
            return page
        }
        let page = ManicDebugUI.Screen("library")
        page.ready = playingID == nil && !coverScrollLocked && coverRestoreID == nil
        page.key = { key in
            let games = library.visibleGames
            guard let index = games.firstIndex(where: { $0.id == stableCoverID }) else { return false }
            if key == "a" {
                let game = games[index]
                guard game.id == WatchLibrary.walkerID || game.record.system == "dc" ||
                        FileManager.default.fileExists(atPath: library.romURL(for: game).path) else { return false }
                open(game)
                return true
            }
            guard key == "left" || key == "right" else { return false }
            let next = index + (key == "right" ? 1 : -1)
            guard games.indices.contains(next) else { return false }
            debugScrollID = games[next].id
            return true
        }
        page.controls.append(.init("library.filter", String(localized: "WatchFilter"), "button", value: scopeTitle) { _ in
            showFilter = true
            return true
        })
        for game in library.visibleGames {
            let available = game.id == WatchLibrary.walkerID || game.record.system == "dc" ||
                FileManager.default.fileExists(atPath: library.romURL(for: game).path)
            page.controls.append(.init("game." + game.id, game.record.title, "game",
                                       visible: game.id == stableCoverID, enabled: available,
                                       focused: game.id == stableCoverID, actions: ["tap", "focus", "scroll"]) { step in
                if step.action != "tap" {
                    debugScrollID = game.id
                    return true
                }
                guard available else { return false }
                open(game)
                return true
            })
        }
        return page
    }
}
#endif
