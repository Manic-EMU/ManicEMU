import SwiftUI
import Combine
import WatchKit
import AVFoundation

/// Separate LCD state keeps live updates out of the library carousel.
final class VMUDisplay: ObservableObject {
    static let shared = VMUDisplay()
    @Published var frame = Data(count: 192)
}

private struct VMULCD: View {
    let frame: Data
    var icons: Int?
    var body: some View {
        VStack(spacing: 1) {
            Canvas { context, size in
                let scale = min(size.width / 48, size.height / 32)
                let ink = Color(red: 0.12, green: 0.20, blue: 0.21)
                var dark = Path()
                var off = Path()
                for i in 0..<1536 {
                    let rect = CGRect(x: CGFloat(i % 48) * scale, y: CGFloat(i / 48) * scale,
                                      width: scale * 0.93, height: scale * 0.93)
                    if frame[i / 8] & (1 << (i % 8)) != 0 { dark.addRect(rect) }
                    else { off.addRect(rect) }
                }
                context.fill(off, with: .color(ink.opacity(0.055)))
                context.fill(dark, with: .color(ink))
            }
            .aspectRatio(1.5, contentMode: .fit)
            if let icons {
                HStack(spacing: 9) {
                    ForEach(0..<4) { index in
                        Image(systemName: ["doc.fill", "suit.spade.fill", "clock.fill", "bolt.fill"][index])
                            .font(.system(size: 7, weight: .bold))
                            .opacity(icons & (1 << index) == 0 ? 0.1 : 0.85)
                    }
                }.foregroundStyle(.black)
            }
        }
        .padding(icons == nil ? 4 : 2)
        .background(LinearGradient(colors: [Color(red: 0.60, green: 0.70, blue: 0.60),
                                           Color(red: 0.78, green: 0.83, blue: 0.71)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.black.opacity(0.45), lineWidth: 1))
    }
}

struct WatchVMUMirror: View {
    @ObservedObject private var display = VMUDisplay.shared
    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / 187
            VStack(spacing: 4 * scale) {
                WatchCircleButton(systemName: "xmark", symbolColor: .white) { WatchLibrary.shared.showMirror = false }
                    .accessibilityLabel(String(localized: "WatchVMUClose", defaultValue: "Close VMU"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 13 * scale)
                    .padding(.top, 10 * scale)
                // Flycast hands the renderer scanlines from bottom to top.
                VMULCD(frame: display.frame)
                    .scaleEffect(x: 1, y: -1)
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
            }
        }
        .background(.black)
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
    }
}

/// Original miniature shell used on the two Dreamcast cards.
struct VMUCover: View {
    let live: Bool
    var body: some View {
        GeometryReader { proxy in
            let s = proxy.size.width / 100
            LinearGradient(colors: live ? [.indigo, .blue, .cyan] : [.red, .orange, .yellow],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
            .overlay {
                ForEach(0..<4) { i in
                    Circle().stroke(.white.opacity(0.18), lineWidth: 1.5 * s)
                        .frame(width: CGFloat(62 + i * 21) * s)
                }
                ZStack {
                    RoundedRectangle(cornerRadius: 10*s).fill(.gray).offset(y: 3*s)
                    RoundedRectangle(cornerRadius: 10*s).fill(.linearGradient(colors: [.white, Color(white: 0.8)], startPoint: .top, endPoint: .bottom))
                    VStack(spacing: 4*s) {
                        Capsule().fill(.orange).frame(width: 14*s, height: 2*s)
                        Image(systemName: live ? "wave.3.right" : "heart.fill")
                            .font(.system(size: 14*s, weight: .black))
                            .frame(width: 39*s, height: 27*s)
                            .background(Color(red: 0.65, green: 0.77, blue: 0.66))
                            .clipShape(RoundedRectangle(cornerRadius: 3*s))
                            .overlay(RoundedRectangle(cornerRadius: 3*s).stroke(.black, lineWidth: 3*s))
                        HStack(spacing: 3*s) {
                            Image(systemName: "plus").font(.system(size: 17*s, weight: .black))
                            Circle().frame(width: 8*s).offset(y: 2*s)
                            Circle().frame(width: 8*s).offset(y: -2*s)
                        }.frame(height: 18*s)
                        HStack {
                            ForEach(0..<2) { _ in Capsule().frame(width: 10*s, height: 3*s) }
                        }
                    }.foregroundStyle(Color(white: 0.16))
                }
                .frame(width: 56*s, height: 77*s)
                .offset(y: -1.5*s)
                .shadow(color: .black.opacity(0.36), radius: 4*s, y: 4*s)
            }
        }
    }
}

private final class VMUTone {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    private var previous = Data()

    func update(_ vm: OpaquePointer) {
        var samples = [UInt8](repeating: 0, count: 512)
        var rate: UInt32 = 0
        let capacity = samples.count
        let count = ManicVMUTone(vm, &samples, capacity, &rate)
        guard count > 0, rate > 0, WatchLibrary.shared.outputLevel > 0 else {
            if !previous.isEmpty { player.stop(); previous.removeAll() }
            return
        }
        let data = Data(samples.prefix(count))
        guard data != previous else { return }
        if player.engine == nil {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
        if !engine.isRunning {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? engine.start()
        }
        let frames = max(1, count * 44100 / Int(rate))
        guard engine.isRunning, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let output = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { output[i] = samples[i * count / frames] == 0xff ? 0.12 : -0.12 }
        previous = data
        player.stop()
        player.volume = Float(WatchLibrary.shared.outputLevel) / 5
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
    }

    func stop() {
        previous.removeAll()
        player.stop()
        engine.stop()
    }
}

/// High-level system UI. The native CPU only runs with a loaded ROM or a GAME at block zero.
private enum VMUPanel { case files, info, confirm, game, clock, running }

private struct VMUMenuLCD: View {
    @ObservedObject var machine: VMUMachine
    private let ink = Color(red: 0.12, green: 0.20, blue: 0.21)

    var body: some View {
        VStack(spacing: 2) {
            if !machine.sleeping, let image = machine.image {
                Group {
                    switch machine.panel {
                    case .files, .info, .confirm:
                        HStack {
                            Image(systemName: "doc.fill")
                            Text(String(localized: "WatchVMUFiles", defaultValue: "FILES"))
                            Spacer()
                            Text(String(format: String(localized: "WatchVMUFree", defaultValue: "%lld FREE"), Int64(image.available)))
                        }.padding(.horizontal, 2).background(ink).foregroundStyle(Color(white: 0.8))
                        if let entry = machine.entry {
                            Text(entry.name).font(.system(size: 12, weight: .black, design: .monospaced))
                            if machine.panel == .confirm {
                                Text(String(localized: "WatchVMUDelete", defaultValue: "Delete file?"))
                                Text(String(localized: "WatchVMUConfirm", defaultValue: "A Yes   B No"))
                            } else if machine.panel == .info {
                                Text(entry.title)
                                Text(String(format: String(localized: "WatchVMUBlocks", defaultValue: "%lld blocks"), Int64(entry.chain.count)))
                                Text(String(localized: "WatchVMURemove", defaultValue: "A Delete   B Back"))
                            } else {
                                Text(entry.isGame ? String(localized: "WatchVMUMini", defaultValue: "Mini-game") : String(localized: "WatchVMUSave", defaultValue: "Save"))
                                Text("◀  \(machine.index + 1) / \(image.entries.count)  ▶")
                                Text(String(localized: "WatchVMUInfo", defaultValue: "A Info   MODE Next"))
                            }
                        } else {
                            Image(systemName: "tray").font(.title3)
                            Text(String(localized: "WatchVMUEmpty", defaultValue: "Empty · MODE Next"))
                        }
                    case .game:
                        Image(systemName: "gamecontroller.fill").font(.title3)
                        if let entry = image.entries.first(where: \.isGame) {
                            Text(entry.title.isEmpty ? entry.name : entry.title)
                            Text(String(localized: "WatchVMUPlay", defaultValue: "A  START")).padding(.horizontal, 5).background(ink).foregroundStyle(Color(white: 0.8))
                        } else { Text(String(localized: "WatchVMUNoGame", defaultValue: "No mini-game")) }
                    case .clock:
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            VStack(spacing: 4) {
                                Text(context.date, format: .dateTime.weekday().month().day())
                                Text(context.date, format: .dateTime.hour().minute().second())
                                    .font(.system(size: 17, weight: .black, design: .monospaced))
                            }
                        }
                    case .running: EmptyView()
                    }
                }
                HStack(spacing: 10) {
                    ForEach(0..<3) { i in
                        Image(systemName: ["doc.fill", "suit.spade.fill", "clock.fill"][i])
                            .opacity(i == machine.tab ? 1 : 0.22)
                    }
                }.font(.system(size: 7))
            }
        }
        .font(.system(size: 10, weight: .bold, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.55)
        .foregroundStyle(ink)
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [Color(red: 0.60, green: 0.70, blue: 0.60),
                                           Color(red: 0.78, green: 0.83, blue: 0.71)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private final class VMUMachine: ObservableObject {
    @Published var frame = Data(count: 192)
    @Published var icons = 0
    @Published var error: String?
    private let library = WatchLibrary.shared
    private var vm: OpaquePointer?
    private var timer: Timer?
    private var last = 0.0
    private var saved = Data()
    private var snapshot = 0.0
    private var pressed: UInt8 = 0
    private var latched: UInt8 = 0
    private let tone = VMUTone()
    private var id = ""

    @Published var panel = VMUPanel.files
    @Published var index = 0
    @Published var sleeping = false
    @Published var image: VMUImage?
    private var nativeBIOS = false

    var tab: Int { panel == .clock ? 2 : panel == .game ? 1 : 0 }
    var entry: VMUImage.Entry? {
        guard let entries = image?.entries, entries.indices.contains(index) else { return nil }
        return entries[index]
    }

    func open(_ card: WatchStoredGame) {
        guard card.id != id else { return }
        close()
        guard let data = try? Data(contentsOf: library.saveURL(for: card)), let parsed = try? VMUImage(data) else {
            error = String(localized: "WatchVMUInvalid", defaultValue: "Could not start this VMU. Check the card and BIOS on your iPhone.")
            return
        }
        id = card.id
        image = parsed
        saved = data
        error = nil
        sleeping = false
        index = 0
        panel = .files
        library.notePlayed(id)
        WatchSyncClient.shared.setPlaying(id)
        useFirmwareIfAvailable()
    }

    private func useFirmwareIfAvailable() {
        let bios = library.firmwareDirectory.appendingPathComponent(VMUImage.firmwareName)
        guard !id.isEmpty, vm == nil, VMUImage.validFirmware(bios) else { return }
        start(bios)
    }

    private func start(_ bios: URL?) {
        guard bios != nil || image?.entries.contains(where: { $0.isGame && $0.chain.first == 0 }) == true else { return }
        vm = saved.withUnsafeBytes { bytes in
            ManicVMUOpen(bios?.path, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        guard vm != nil else { library.showToast(String(localized: "WatchVMUInvalid", defaultValue: "Could not start this VMU. Check the card and BIOS on your iPhone.")); return }
        nativeBIOS = bios != nil
        frame = Data(count: 192)
        icons = 0
        panel = .running
        resume()
    }

    func key(_ bit: UInt8, down: Bool) {
        if !nativeBIOS {
            if sleeping {
                if down && bit == 128 { sleeping = false; resume() }
                return
            }
            if bit == 128 {
                if down { pause(); sleeping = true }
                return
            }
            if bit == 64 {
                guard down else { return }
                if vm != nil { stopCPU(); panel = .game }
                else { panel = [VMUPanel.game, .clock, .files][tab] }
                return
            }
            if vm == nil {
                if down { menuKey(bit) }
                return
            }
        }
        if down { pressed |= bit; latched |= bit }
        else { pressed &= ~bit }
    }

    private func menuKey(_ bit: UInt8) {
        guard let image else { return }
        let count = image.entries.count
        switch bit {
        case 1, 2, 4, 8:
            let delta = bit == 1 || bit == 4 ? -1 : 1
            if panel == .files && count > 0 { index = (index + delta + count) % count }
            else if panel != .confirm { panel = [VMUPanel.files, .game, .clock][(tab + delta + 3) % 3] }
        case 16:
            switch panel {
            case .files: if entry != nil { panel = .info }
            case .info: panel = .confirm
            case .confirm:
                guard let entry, let updated = try? image.removing([entry.offset]), store(updated) else { return }
                index = max(0, min(index, updated.entries.count - 1))
                panel = .files
            case .game: start(nil)
            default: break
            }
        case 32: panel = panel == .confirm ? .info : .files
        default: break
        }
    }

    func resume() {
        guard !sleeping, timer == nil, vm != nil else { return }
        last = ProcessInfo.processInfo.systemUptime
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
    }

    private func step() {
        guard let vm else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let ns = UInt64(min(max(0, now - last), 0.1) * 1e9)
        last = now
        var pixels = Data(count: 192)
        let status = pixels.withUnsafeMutableBytes {
            ManicVMUStep(vm, ns, pressed | latched, $0.bindMemory(to: UInt8.self).baseAddress)
        }
        latched = 0
        if status < 0 {
            stopCPU()
            panel = .game
            if status == -1 { library.showToast(String(localized: "WatchVMUInvalid", defaultValue: "Could not start this VMU. Check the card and BIOS on your iPhone.")) }
            return
        }
        if pixels != frame { frame = pixels }
        if icons != status { icons = Int(status) }
        tone.update(vm)
        if now - snapshot >= 2 { snapshot = now; persist() }
    }

    private func persist() {
        guard let vm, library.game(id) != nil else { return }
        var data = Data(count: VMUImage.byteCount)
        let copied = data.withUnsafeMutableBytes {
            ManicVMUCopyFlash(vm, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        guard copied, data != saved, let parsed = try? VMUImage(data) else { return }
        _ = store(parsed)
    }

    private func store(_ parsed: VMUImage) -> Bool {
        guard let game = library.game(id) else { return false }
        let url = library.saveURL(for: game)
        do {
            guard try Data(contentsOf: url) == saved else { throw VMUImage.Failure.changed }
            try parsed.bytes.write(to: url, options: .atomic)
            saved = parsed.bytes
            image = parsed
            library.update(id) { $0.record.saveHash = WatchSyncHash.sha256(of: parsed.bytes) }
            return true
        } catch {
            library.showToast(error.localizedDescription)
            return false
        }
    }

    func pause() {
        timer?.invalidate()
        timer = nil
        tone.stop()
        pressed = 0
        latched = 0
        persist()
    }

    private func stopCPU() {
        guard let vm else { return }
        pause()
        ManicVMUClose(vm)
        self.vm = nil
        nativeBIOS = false
    }

    func close() {
        guard !id.isEmpty else { return }
        stopCPU()
        if library.playingGameId == id { WatchSyncClient.shared.clearPlaying() }
        id = ""
    }
}

struct WatchVMUView: View {
    let onClose: () -> Void
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var library = WatchLibrary.shared
    @StateObject private var machine = VMUMachine()
    @AppStorage("vmu.selected") private var selected = ""
    @State private var picker = false
    private var card: WatchStoredGame? { library.cards.first { $0.id == selected } ?? library.cards.first }

    var body: some View {
        GeometryReader { proxy in
            // Keep the bottom of the D-pad clear of the watchOS edge gesture.
            let bottomInset: CGFloat = 20
            let s = min(proxy.size.width / 205, (proxy.size.height - bottomInset) / 225)
            ZStack {
                LinearGradient(colors: [Color(white: 0.97), Color(white: 0.80), Color(white: 0.93)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(spacing: 0) {
                    ZStack(alignment: .leading) {
                        Button(action: close) { Image(systemName: "xmark") }
                            .buttonStyle(VMUCloseKeyStyle(scale: s))
                            .accessibilityLabel(String(localized: "WatchVMUClose", defaultValue: "Close VMU"))
                            .padding(.leading, 11*s)
                        VStack(spacing: 0) {
                            Button { picker = true } label: {
                                HStack(spacing: 4*s) {
                                    Text(card?.record.title ?? "VMU").lineLimit(1).minimumScaleFactor(0.75)
                                    Image(systemName: "chevron.down").font(.system(size: 8*s))
                                }
                                .font(.system(size: 12*s, weight: .heavy, design: .rounded))
                                .frame(width: 76*s, height: 27*s)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color(white: 0.23))
                            HStack(spacing: 4*s) {
                                key("MODE", 64, s)
                                key("SLEEP", 128, s)
                            }
                            .padding(.leading, 10*s)
                        }
                        .padding(.top, 3*s)
                        .frame(maxWidth: .infinity)
                    }
                    .frame(width: 205*s, height: 58*s)
                    ZStack {
                        if let error = machine.error {
                            Text(error).font(.system(size: 11*s)).multilineTextAlignment(.center).padding(4)
                        } else if machine.panel != .running || machine.sleeping {
                            VMUMenuLCD(machine: machine).padding(3.5*s)
                        } else {
                            VMULCD(frame: machine.frame, icons: machine.icons).padding(3.5*s)
                        }
                    }.frame(width: 152*s, height: 113*s)
                        .background(LinearGradient(colors: [Color(white: 0.13), Color(white: 0.28)],
                                                   startPoint: .top, endPoint: .bottom))
                        .clipShape(RoundedRectangle(cornerRadius: 9*s))
                        .overlay(RoundedRectangle(cornerRadius: 9*s).stroke(.black.opacity(0.65), lineWidth: 2*s))
                        .shadow(color: .white, radius: 1, y: 2*s)
                    HStack(spacing: 0) {
                        VMUPad(machine: machine, scale: s)
                        Spacer()
                        key("B", 32, s).offset(y: 5*s)
                        key("A", 16, s).offset(y: -5*s)
                    }
                    .frame(width: 157*s, height: 52*s)
                    .padding(.top, 2*s)
                }
                .padding(.bottom, bottomInset)
            }
        }
        .ignoresSafeArea()
        .accessibilityAction(.escape, close)
        .confirmationDialog("VMU", isPresented: $picker) {
            ForEach(library.cards) { game in
                Button(game.record.title) { selected = game.id }
            }
        }
        .onChange(of: card?.id, initial: true) { _, _ in
            if let card { machine.open(card); updateActivity() } else { close() }
        }
        // Firmware changes take effect on the next card open, preserving sleep and CPU state.
        .onChange(of: phase) { _, newPhase in
            updateActivity()
            if newPhase == .background, let card { WatchSyncClient.shared.uploadSave(for: card.id) }
        }
        .onChange(of: library.showMirror) { _, _ in updateActivity() }
        .onDisappear { machine.close() }
    }

    private func close() {
        machine.close()
        onClose()
    }

    private func updateActivity() {
        if phase == .active && !library.showMirror { machine.resume() }
        else { machine.pause() }
    }

    private func key(_ name: String, _ bit: UInt8, _ s: CGFloat) -> some View {
        VMUKey(label: name, compact: bit >= 64, scale: s) { machine.key(bit, down: $0) }
    }
}

private struct VMUKeyCap: ViewModifier {
    let compact: Bool
    let scale: CGFloat
    let down: Bool

    func body(content: Content) -> some View {
        let s = scale
        return content
            .font(.system(size: (compact ? 8 : 14) * s, weight: .heavy, design: .rounded))
            .foregroundStyle(.white.opacity(0.87))
            .frame(width: (compact ? 45 : 30)*s, height: (compact ? 16 : 30)*s)
            .background(Capsule().fill(.linearGradient(colors: [Color(white: 0.39), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().stroke(.black.opacity(0.6), lineWidth: 1))
            .shadow(color: .black.opacity(0.7), radius: down ? 0 : 1, y: down ? 0 : 2*s)
            .scaleEffect(down ? 0.91 : 1).offset(y: down ? 2*s : 0)
            .animation(.easeOut(duration: 0.07), value: down)
            .frame(width: (compact ? 50 : 39)*s, height: (compact ? 26 : 42)*s)
            .contentShape(Rectangle())
    }
}

/// Close activates on release. Emulated buttons also need the initial press and hold.
private struct VMUCloseKeyStyle: ButtonStyle {
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(VMUKeyCap(compact: false, scale: scale, down: configuration.isPressed))
    }
}

private struct VMUKey: View {
    let label: String
    let compact: Bool
    let scale: CGFloat
    let change: (Bool) -> Void
    @GestureState private var down = false

    var body: some View {
        Text(label)
            .modifier(VMUKeyCap(compact: compact, scale: scale, down: down))
            .gesture(DragGesture(minimumDistance: 0).updating($down) { _, state, _ in state = true })
            .onChange(of: down) { _, value in
                if value { WKInterfaceDevice.current().play(.click) }
                change(value)
            }
    }
}

private struct VMUPad: View {
    let machine: VMUMachine
    let scale: CGFloat
    @GestureState private var direction: UInt8 = 0
    var body: some View {
        let s = scale
        ZStack {
            ForEach(0..<2) { i in
                RoundedRectangle(cornerRadius: 3*s)
                    .frame(width: (i == 0 ? 17 : 48)*s, height: (i == 0 ? 48 : 17)*s)
            }
            Circle().fill(.black.opacity(0.24)).frame(width: 11*s)
        }
        .foregroundStyle(.linearGradient(colors: [Color(white: 0.31), Color(white: 0.16)], startPoint: .top, endPoint: .bottom))
        .compositingGroup()
        .shadow(color: .black.opacity(0.7), radius: 1, y: direction == 0 ? 2 : 0)
        .rotation3DEffect(.degrees(direction == 0 ? 0 : -14),
                          axis: (direction == 1 ? -1 : direction == 2 ? 1 : 0, direction == 4 ? 1 : direction == 8 ? -1 : 0, 0))
        .animation(.easeOut(duration: 0.07), value: direction)
        .frame(width: 58*s, height: 52*s).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).updating($direction) { value, state, _ in
            let dx = value.location.x - 29*s
            let dy = value.location.y - 26*s
            state = abs(dx) > abs(dy) ? (dx < 0 ? 4 : 8) : (dy < 0 ? 1 : 2)
        })
        .onChange(of: direction) { old, new in
            machine.key(old, down: false)
            if new != 0 { machine.key(new, down: true); WKInterfaceDevice.current().play(.click) }
        }
    }
}
