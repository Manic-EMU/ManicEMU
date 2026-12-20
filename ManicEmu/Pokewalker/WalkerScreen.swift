// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import Combine
#if os(watchOS)
import WatchKit
#else
import AudioToolbox
#endif

struct WalkerButton: ButtonStyle {
    let diameter: CGFloat
    var inverted = false

    func makeBody(configuration: Configuration) -> some View {
        let face = inverted ? [Color(white: 0.98), Color(white: 0.68)] : [Color(white: 0.37), Color(white: 0.09)]
        return configuration.label
            .font(.system(size: diameter * (inverted ? 0.47 : 0.33), weight: .black))
            .foregroundColor((inverted ? Color.black : .white).opacity(0.9))
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(LinearGradient(colors: face, startPoint: .top, endPoint: .bottom)))
            .overlay(Circle().strokeBorder((inverted ? Color.white : .black).opacity(0.7), lineWidth: 1.2))
            .shadow(color: .black.opacity(0.48), radius: configuration.isPressed ? 0 : 2, y: configuration.isPressed ? 0 : 2)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .frame(minWidth: inverted ? 44 : 42, minHeight: inverted ? 38 : 42).contentShape(Rectangle())
    }
}

struct WalkerShell: View {
    var body: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            ZStack {
                VStack(spacing: 0) {
                    LinearGradient(colors: [Color(red: 1, green: 0.28, blue: 0.23), Color(red: 0.77, green: 0.035, blue: 0.07)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .frame(height: h * 0.62)
                    Color(white: 0.105).frame(height: h * 0.05)
                    LinearGradient(colors: [Color(white: 0.98), Color(white: 0.75)], startPoint: .top, endPoint: .bottomTrailing)
                }
                RoundedRectangle(cornerRadius: h * 0.19, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .black.opacity(0.21)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
            }.clipShape(RoundedRectangle(cornerRadius: h * 0.19, style: .continuous))
        }
    }
}

struct WalkerScreen: View {
    @ObservedObject var unit: WalkerUnit
#if os(watchOS)
    let showingSettings: Bool
#endif
    var connect: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var frame = Data(count: 6144)
    @State private var shade = 4
    @State private var sleeping = false
    @State private var lastInput = Date()
    @State private var lastQuery = Date.distantPast
    @State private var connecting = false
    @State private var crown: Double = 0
    private let clock = Timer.publish(every: 1.0/12, on: .main, in: .common).autoconnect()

    private var colors: [Color] {
        let pairs: [(Color, Color)] = [
            (Color(red: 0.79, green: 0.84, blue: 0.68),Color(red: 0.12, green: 0.19, blue: 0.15)),
            (Color(white: 0.87),.black), (Color.orange,Color(red: 0.22, green: 0.09, blue: 0.02)),
            (.cyan,Color(red: 0.03, green: 0.11, blue: 0.22)), (.pink.opacity(0.85),.black),
            (Color(red: 1, green: 0.27, blue: 0.19), Color(white: 0.09))]
        let pair = pairs[unit.record.enhanced ? min(5,max(0,unit.record.palette)) : 0]
        return [pair.0,pair.1.opacity(0.31),pair.1.opacity(0.62),pair.1.opacity(min(1, 0.75 + Double(shade)*0.05))]
    }

    private var display: some View {
        let palette = colors
        let pixels = frame
        return Canvas { context, size in
            guard !sleeping else { return }
            let w = size.width/96, h = size.height/64
            var paths = [Path(),Path(),Path(),Path()]
            for i in pixels.indices where pixels[i] != 0 {
                paths[Int(pixels[i]) & 3].addRect(CGRect(x: CGFloat(i%96)*w, y: CGFloat(i/96)*h, width: w*0.95, height: h*0.95))
            }
            for i in 1...3 { context.fill(paths[i], with: .color(palette[i])) }
        }
        .aspectRatio(1.5, contentMode: .fit)
        .overlay(GeometryReader { geo in
            if unit.record.enhanced {
                let surface = Color.clear.contentShape(Rectangle())
#if os(iOS)
                // Let the surrounding list own vertical swipes across the LCD.
                if #available(iOS 16, *) {
                    surface.onTapGesture(coordinateSpace: .local) { tapLCD($0, in: geo.size) }
                } else {
                    surface.simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { event in
                        guard hypot(event.translation.width, event.translation.height) < 10 else { return }
                        tapLCD(event.location, in: geo.size)
                    })
                }
#else
                surface.gesture(DragGesture(minimumDistance: 0).onEnded { tapLCD($0.location, in: geo.size) })
#endif
            }
        })
        .padding(4).background(palette[0]).cornerRadius(5)
        .padding(5).background(Color(white: 0.14)).cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.black.opacity(0.7), lineWidth: 1.3))
        .shadow(color: .black.opacity(0.4), radius: 2, y: 2)
        .accessibilityLabel(unit.status?.pokemon?.name ?? "Pokéwalker")
    }

    var body: some View {
        GeometryReader { proxy in
            let s = min(proxy.size.width / 187, proxy.size.height / 191)
            ZStack {
                WalkerShell()
                VStack(spacing: 0) {
                    Spacer()
                    display.frame(width: 148*s)
                    Spacer().frame(height: 7*s)
                    HStack(spacing: 6*s) {
                        ForEach(0..<3) { key in
                            Button { press(key) } label: {
                                Image(systemName: ["arrowtriangle.left.fill","circle.fill","arrowtriangle.right.fill"][key])
                            }.buttonStyle(WalkerButton(diameter: (key == 1 ? 38 : 32)*s))
                        }
                    }.frame(height: 48*s)
                    Spacer().frame(height: 7*s)
                }
            }.frame(width: 187*s,height: 191*s)
                .position(x: proxy.size.width/2, y: proxy.size.height/2)
        }
        .aspectRatio(187.0/191.0, contentMode: .fit)
#if os(watchOS)
        .focusable().digitalCrownRotation($crown, from: -10000, through: 10000, by: 1, sensitivity: .low, isContinuous: true, isHapticFeedbackEnabled: false)
        .onChange(of: crown) { old, now in
            if !showingSettings { press(now > old ? 2 : 0) }
        }
        .onChange(of: showingSettings) { _, showing in
            guard !showing, unit.local else { return }
            lastInput = Date()
            sleeping = false
            update()
        }
#endif
        .onAppear {
            unit.record.lastUsed = Date()
#if os(watchOS)
            WatchActivityPublisher.publish()
#endif
            MWPress(unit.handle,-1,-1)
            update()
        }
        .onReceive(clock) { now in
#if os(iOS)
            guard UIApplication.shared.applicationState == .active, unit.local else { return }
#else
            guard phase == .active, unit.local, !showingSettings else { return }
#endif
            if now.timeIntervalSince(lastInput) > 80 { sleeping = true }
            if !sleeping { update() }
            if now.timeIntervalSince(lastQuery) >= 12 {
                lastQuery = now
                WalkerStore.shared.settle(unit)
            }
        }
        .onDisappear { if unit.local && !unit.busy { unit.refresh() } }
    }

    private func tapLCD(_ point: CGPoint, in size: CGSize) {
        guard CGRect(origin: .zero, size: size).contains(point) else { return }
        press(Int(point.x / size.width * 96), y: Int(point.y / size.height * 64))
    }

    private func press(_ button: Int, y: Int = -1) {
        lastInput = Date()
        if sleeping { sleeping = false; return }
        MWPress(unit.handle, Int32(button), Int32(y))
        update()
        if !unit.busy { unit.refresh() }
    }

    private func update() {
        var pixels = Data(count: 6144)
        let flags = pixels.withUnsafeMutableBytes { MWFrame(unit.handle, $0.bindMemory(to: UInt8.self).baseAddress) }
        if frame != pixels { frame = pixels }
        let contrast = Int(flags >> 12)
        if shade != contrast { shade = contrast }
        let sound = flags & 127
        let linking = flags & 128 != 0
        if linking != connecting {
            connecting = linking
            if linking { connect() }
        }
        guard sound != 0 else { return }
#if os(watchOS)
        if unit.record.haptics { WKInterfaceDevice.current().play(sound >= 4 ? .success : .click) }
#else
        if unit.record.haptics {
            if sound >= 4 { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            else { UISelectionFeedbackGenerator().selectionChanged() }
        }
        if flags & 0x300 != 0 { AudioServicesPlaySystemSound(sound >= 4 ? 1057 : 1104) }
#endif
    }
}
