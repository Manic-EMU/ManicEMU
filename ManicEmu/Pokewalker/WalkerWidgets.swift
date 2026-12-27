// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct WalkerCover: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                LinearGradient(colors: [Color(white: 0.24), Color(white: 0.045)], startPoint: .topLeading, endPoint: .bottomTrailing)
                ZStack {
                    WalkerShell()
                    VStack(spacing: side * 0.055) {
                        Image(systemName: "figure.walk.motion")
                            .font(.system(size: side * 0.23, weight: .black)).foregroundStyle(.black.opacity(0.8))
                            .frame(width: side * 0.47, height: side * 0.32)
                            .background(Color(red: 0.8, green: 0.86, blue: 0.69))
                            .clipShape(RoundedRectangle(cornerRadius: side * 0.04))
                            .overlay(RoundedRectangle(cornerRadius: side * 0.04).stroke(Color(white: 0.14), lineWidth: side * 0.035))
                        HStack(spacing: side * 0.045) {
                            ForEach(0..<3) { key in
                                Circle().fill(Color(white: 0.16)).frame(width: side * (key == 1 ? 0.115 : 0.09))
                            }
                        }
                    }.offset(y: side * 0.045)
                }.frame(width: side * 0.78, height: side * 0.78)
                    .clipShape(Circle()).overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                    .rotationEffect(.degrees(-9)).shadow(radius: 5, y: 4)
            }
        }
    }
}

struct WatchWalkerView: View {
    @ObservedObject private var library = WatchLibrary.shared
    @State private var selected: UUID? = WatchLibrary.shared.walkerSelection
    @State private var options = false

    var body: some View {
        let devices = library.walkers
        let active = devices.first { $0.id == selected } ?? devices.first
        ZStack {
            Color.black.ignoresSafeArea()
            if let active {
                WatchWalkerDevice(unit: active, options: $options, hasOtherDevices: devices.count > 1)
                    .id(active.id)
                    .sheet(isPresented: $options) {
                        NavigationStack {
                            WatchWalkerOptions(unit: active, selected: $selected, options: $options)
                        }
                        .tint(nil)
                    }
            }
        }
        .onChange(of: active?.id, initial: true) { _, id in
            selected = id
            if id == nil { library.showWalker = false }
        }
    }
}

private struct WatchWalkerDevice: View {
    @ObservedObject var unit: WalkerUnit
    @Binding var options: Bool
    let hasOtherDevices: Bool

    var body: some View {
        let showingScreen = unit.local && unit.handle != nil
        VStack(spacing: 0) {
            HStack {
                Button { WatchLibrary.shared.showWalker = false } label: {
                    Image(systemName: "xmark")
                }.accessibilityLabel(walkerText("WalkerDone"))
                if unit.local || hasOtherDevices || unit.problem != nil {
                    Button { options = true } label: {
                        Image(systemName: unit.problem == nil ? "gearshape.fill" : "exclamationmark")
                    }.accessibilityLabel(walkerText("WalkerSettings"))
                }
                Spacer()
            }
            .buttonStyle(WalkerButton.toolbar)
            .padding(.leading, 18)
            // Keep the controls above the crown's focusable surface.
            .zIndex(1)
            if showingScreen {
                WalkerScreen(unit: unit, showingSettings: options) { WalkerLink.shared.send(unit, temporary: true) }
            } else {
                ViewThatFits(in: .vertical) {
                    connectionStatus
                    ScrollView { connectionStatus }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
        .background {
            if showingScreen { WalkerShell.redPanel }
        }
        .ignoresSafeArea()
    }

    private var connectionStatus: some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone")
                .font(.title)
            Text(walkerText(unit.record.phase == .remote ? "WalkerWaiting" : "WalkerSyncing"))
                .font(.footnote)
                .multilineTextAlignment(.center)
            Button(walkerText("WalkerRetry")) { WalkerLink.shared.retry(unit) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct WatchWalkerOptions: View {
    @ObservedObject private var library = WatchLibrary.shared
    @ObservedObject var unit: WalkerUnit
    @Binding var selected: UUID?
    @Binding var options: Bool

    var body: some View {
        let devices = library.walkers
        let accent = WatchTint.color(library.accentHex)
        List {
            if let error = unit.problem {
                Button { unit.problem = nil } label: {
                    WatchMenuLabel(title: error, symbol: "exclamationmark.triangle", tint: .orange)
                }
            }
            if unit.local {
                Button {
                    options = false
                    WalkerLink.shared.send(unit, temporary: true)
                } label: {
                    WatchMenuLabel(title: walkerText("WalkerConnect"), symbol: "gamecontroller")
                }.disabled(unit.busy)
                if let status = unit.status {
                    WatchMenuLabel(title: "\(status.todaySteps) \(walkerText("WalkerSteps")) · \(status.watts) W",
                                   symbol: "figure.walk")
                }
                Toggle(isOn: $unit.record.enhanced) {
                    WatchMenuLabel(title: walkerText("WalkerEnhanced"), symbol: "sparkles")
                }.tint(accent)
                Toggle(isOn: $unit.record.haptics) {
                    WatchMenuLabel(title: walkerText("WalkerHaptics"), symbol: "waveform")
                }.tint(accent)
                if unit.record.enhanced {
                    NavigationLink {
                        WatchWalkerPalette(unit: unit)
                    } label: {
                        WatchMenuLabel(title: walkerText("WalkerPalette"), symbol: "paintpalette",
                                       detail: WatchWalkerPalette.name(unit.record.palette))
                    }
                }
            }
            if devices.count > 1 {
                Section(walkerText("WalkerPicker")) {
                    ForEach(devices) { device in
                        Button {
                            options = false
                            selected = device.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(device.record.title)
                                    Text(device.status?.pokemon?.name ?? String(device.id.uuidString.prefix(6)))
                                        .font(.caption)
                                }
                                Spacer()
                                WatchRadioMark(selected: unit.id == device.id, accent: accent)
                                    .frame(width: 20, height: 20)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(walkerText("WalkerSettings"))
        .tint(nil)
        .onChange(of: unit.record.enhanced) { _, _ in unit.persist() }
        .onChange(of: unit.record.haptics) { _, _ in unit.persist() }
        .onChange(of: unit.local) { _, local in
            if !local { options = false }
        }
    }
}

private struct WatchWalkerPalette: View {
    @ObservedObject var unit: WalkerUnit
    @Environment(\.dismiss) private var dismiss
    private static let keys = ["WalkerOriginal", "WalkerGraphite", "WalkerAmber", "WalkerOcean", "WalkerBlossom", "WalkerManic"]

    static func name(_ index: Int) -> String {
        walkerText(keys[keys.indices.contains(index) ? index : 0])
    }

    var body: some View {
        List {
            ForEach(Self.keys.indices, id: \.self) { index in
                WatchRadioRow(title: Self.name(index), selected: unit.record.palette == index) {
                    guard unit.local else { return }
                    unit.record.palette = index
                    unit.persist()
                    dismiss()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .environment(\.defaultMinListRowHeight, 50)
        .contentMargins(.horizontal, 6, for: .scrollContent)
        .navigationTitle(walkerText("WalkerPalette"))
    }
}

import WidgetKit

enum WatchActivityPublisher {
    private static var started: Date?
    private static var foreground = false
    private static var queued = false

    static func updatePlaying(active: Bool? = nil) {
        if let active { foreground = active }
        if let start = started {
            UserDefaults.standard.set(UserDefaults.standard.double(forKey: "ManicPlayTime") + max(0, Date().timeIntervalSince(start)), forKey: "ManicPlayTime")
        }
        started = foreground && !WatchLibrary.shared.playingGameId.isEmpty ? Date() : nil
        publish()
    }

    static func publish() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async {
            queued = false
            let library = WatchLibrary.shared
            let games = library.games.filter { $0.record.system != "vmu" }
            var value = FaceSnapshot()
            value.cards = library.cards.count
            value.games = games.count
            value.recent = games.filter { $0.lastPlayed != nil }.max { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }?.record.title ?? ""
            value.minutes = Int(UserDefaults.standard.double(forKey: "ManicPlayTime") / 60)
            // The library sorts devices by most recent use.
            if let unit = library.walkers.first(where: { $0.local && $0.status?.pokemon != nil }), let status = unit.status {
                value.device = unit.id
                value.name = status.pokemon?.name ?? "Pokéwalker"
                value.steps = status.todaySteps
                value.watts = status.watts
                value.goal = unit.record.goal
                value.updated = unit.record.updated
                value.through = unit.record.through
                value.partialWatt = status.partialWatt
            }
            let previous = FaceSnapshot.read()
            var comparable = previous
            if Calendar.current.isDate(previous.updated, inSameDayAs: value.updated) {
                comparable.updated = value.updated
                comparable.through = value.through
            }
            guard comparable != value, let data = try? JSONEncoder().encode(value) else { return }
            FaceSnapshot.shared?.set(data, forKey: FaceSnapshot.kind)
            WidgetCenter.shared.reloadTimelines(ofKind: FaceSnapshot.kind)
        }
    }
}
