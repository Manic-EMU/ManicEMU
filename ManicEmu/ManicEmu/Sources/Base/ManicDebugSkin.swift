// SPDX-License-Identifier: AGPL-3.0-or-later
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator) && (os(iOS) || os(tvOS))
import UIKit
import CryptoKit
import DeltaCore
import ZIPFoundation

/// A session-local controller, never connected to a core, preferences or the skin database.
@MainActor
final class ManicDebugSkin: NSObject, @MainActor GameControllerReceiver {
    typealias Reply = [String: Any]
    typealias Traits = ControllerSkin.Traits

    struct Command: Decodable {
        let action: String
        let name: String?
        let ticket: UUID?
        let sha256: String?
        let layout: String?
        let generation: UUID?
        let index: Int?
    }

    private struct Source {
        let skin: ControllerSkin
        let name: String
        let digest: String
        let layouts: [Traits]
        let temporary: Bool
        let issues: [Traits: [String]]
    }

    private struct Probe {
        let item: ControllerSkin.Item
        let expected: [String]
        let point: CGPoint
        let drag: Bool
    }

    private let overlay = UIView()
    private var source: Source?
    private var controller: ControllerView?
    private var generation = UUID()
    private var upload: UUID?
    private var shot: URL?
    private var originalBounds = CGRect.zero
    private var originalIdle = false
    private var lastRequest = 0.0
    private var readyAt = 0.0
    private var probes = [Probe]()
    private var armed: Int?
    private var peaks = [String: Double]()
    private var released = Set<String>()
    private var wrongItem = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var presented: Bool { controller != nil }

    private var window: UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }
            .flatMap { $0.windows }.filter { $0.isKeyWindow && !$0.isHidden }
        guard windows.count == 1, let window = windows.first,
              window.rootViewController is HomeViewController,
              window.rootViewController?.presentedViewController == nil else { return nil }
        return window
    }

    private func temporary(_ id: UUID, _ suffix: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("manic-skin-\(id.uuidString).\(suffix)")
    }

    private func discardUpload() {
        if let upload { try? FileManager.default.removeItem(at: temporary(upload, "manicskin")) }
        upload = nil
    }

    func close() {
        discardUpload()
        if let shot { try? FileManager.default.removeItem(at: shot) }
        shot = nil
        if presented { UIApplication.shared.isIdleTimerDisabled = originalIdle }
        controller?.removeReceiver(self)
        controller?.removeFromSuperview()
        overlay.removeFromSuperview()
        controller = nil
        if let source, source.temporary { try? FileManager.default.removeItem(at: source.skin.fileURL) }
        source = nil
        probes.removeAll()
        armed = nil
    }

    func tick() {
        guard presented || upload != nil else { return }
        if now - lastRequest > 120 || (presented && (window == nil || window !== overlay.window ||
            overlay.window?.bounds != originalBounds || overlay.superview?.subviews.last !== overlay)) {
            close()
        }
    }

    private var bundled: [String] {
        let paths = (try? FileManager.default.contentsOfDirectory(atPath: R.Path.Resource)) ?? []
        return paths.filter { $0.lowercased().hasSuffix(".manicskin") }.sorted()
    }

    func handle(_ command: Command) -> Reply {
        tick()
        lastRequest = now
        if command.action == "close" { close(); return ["closed": true] }
        guard let window else { return ["error": "Show one foreground library window without a modal"] }
        switch command.action {
        case "list": return ["skins": bundled]
        case "prepare":
            discardUpload()
            let id = UUID()
            upload = id
            return ["ticket": id.uuidString]
        case "load":
            guard let name = command.name, name.count <= 255 else { return ["error": "Invalid skin name"] }
            let url: URL
            if let ticket = command.ticket {
                guard ticket == upload, command.sha256 != nil else { return ["error": "Stale upload"] }
                url = temporary(ticket, "manicskin")
            } else {
                guard bundled.contains(name) else { return ["error": "Unknown bundled skin"] }
                url = URL(fileURLWithPath: R.Path.Resource).appendingPathComponent(name)
            }
            guard let replacement = read(url, name: name, digest: command.sha256) else {
                discardUpload()
                return ["error": "Invalid skin, digest, archive, layout or asset for this platform"]
            }
            guard let traits = select(command.layout, from: replacement, window: window) else {
                discardUpload()
                return ["error": "Layout unavailable"]
            }
            let result = show(replacement, traits: traits, in: window)
            if result["error"] != nil { discardUpload() }
            return result
        default: break
        }
        guard let source, let view = controller, command.action == "inspect" || command.generation == generation else {
            return ["error": "Preview missing or changed. Load the skin again."]
        }
        switch command.action {
        case "show":
            guard let traits = select(command.layout, from: source, window: window) else {
                return ["error": "Layout unavailable"]
            }
            return show(source, traits: traits, in: window)
        case "inspect": return describe(source, view)
        case "capture":
            guard now >= readyAt else { return ["error": "Preview still settling"] }
            if let shot { try? FileManager.default.removeItem(at: shot) }
            let file = temporary(generation, "png")
            let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
            let image = renderer.image { context in
                overlay.backgroundColor?.setFill()
                context.fill(view.bounds)
                view.layer.render(in: context.cgContext)
            }
            guard let data = image.pngData(), (try? data.write(to: file, options: .atomic)) != nil else {
                return ["error": "Cannot save skin snapshot"]
            }
            shot = file
            return ["generation": generation.uuidString, "bytes": data.count]
#if os(iOS)
        case "arm":
            guard now >= readyAt, let index = command.index, probes.indices.contains(index),
                  window.frame == window.screen.bounds, view.activatedInputs.isEmpty else {
                return ["error": "Requires settled full-screen preview, valid probe and released inputs"]
            }
            let probe = probes[index]
            func point(_ p: CGPoint) -> [Int]? {
                let location = view.convert(CGPoint(x: p.x * view.bounds.width, y: p.y * view.bounds.height), to: window)
                let rounded = CGPoint(x: location.x.rounded(), y: location.y.rounded())
                guard window.bounds.contains(rounded), let target = window.hitTest(rounded, with: nil),
                      target.isDescendant(of: view) else { return nil }
                return [Int(rounded.x), Int(rounded.y)]
            }
            armed = nil
            guard let end = point(probe.point) else { return ["blocked": true] }
            var result: Reply = ["end": end]
            if probe.drag {
                let frame = probe.item.frame
                guard let start = point(CGPoint(x: frame.midX, y: frame.midY)), start != end else {
                    return ["blocked": true]
                }
                result["start"] = start
            }
            peaks.removeAll()
            released.removeAll()
            wrongItem = false
            armed = index
            return result
        case "events":
            guard let index = armed, command.index == index else { return ["error": "Probe changed"] }
            return ["peaks": peaks, "released": released.sorted(), "wrongItem": wrongItem,
                    "held": view.activatedInputs.keys.map(\.stringValue).sorted()]
#endif
        default: return ["error": "Unsupported skin operation"]
        }
    }

    /// Inspect the archive in place. Never extract caller-supplied paths into the app container.
    private func read(_ url: URL, name: String, digest: String?) -> Source? {
        guard let meta = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true, let bytes = meta.fileSize,
              (1...33554432).contains(bytes), let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == nil || digest == hash,
              let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else { return nil }
        var names = Set<String>()
        var total: UInt64 = 0
        for entry in archive {
            guard names.count < 512, entry.type != .symlink, entry.uncompressedSize <= 33554432,
                  !entry.path.hasPrefix("/"), !entry.path.split(separator: "/").contains(".."),
                  names.insert(entry.path).inserted else { return nil }
            total += entry.uncompressedSize
            guard total <= 134217728 else { return nil }
        }
        guard let info = archive["info.json"], info.uncompressedSize <= 2097152 else { return nil }
        var json = Data()
        guard let crc = try? archive.extract(info, consumer: { json.append($0) }), crc == info.checksum,
              let root = try? JSONSerialization.jsonObject(with: json) as? Reply,
              let representations = root["representations"] as? [String: Reply],
              let identifier = root["identifier"] as? String, (1...256).contains(identifier.count) else { return nil }
        var expected = [Traits: Int]()
        var issues = [Traits: [String]]()
        for (deviceKey, displays) in representations {
            guard let device = ControllerSkin.Device(rawValue: deviceKey) else { return nil }
#if os(tvOS)
            if device != .tv { continue }
#else
            if device == .tv { continue }
#endif
            let legacy = displays.keys.allSatisfy { ControllerSkin.Orientation(rawValue: $0) != nil }
            let groups: Reply = legacy ? ["standard": displays] : displays
            for (displayKey, value) in groups {
                guard let display = ControllerSkin.DisplayType(rawValue: displayKey),
                      let orientations = value as? [String: Reply] else { return nil }
                for (key, layout) in orientations {
                    guard let orientation = ControllerSkin.Orientation(rawValue: key) else { return nil }
                    let traits = Traits(device: device, displayType: display, orientation: orientation)
                    let items = layout["items"] as? [Reply] ?? []
                    guard expected[traits] == nil, items.count <= 128,
                          layout["items"] == nil || layout["items"] is [Reply] else { return nil }
                    var assets = Array((layout["assets"] as? [String: String] ?? [:]).values)
                    for item in items {
                        if let stick = item["thumbstick"] as? Reply, let file = stick["name"] as? String { assets.append(file) }
                        if let images = item["asset"] as? Reply {
                            assets += ["normal", "selected", "name"].compactMap { images[$0] as? String }
                        }
                    }
                    for asset in Set(assets) where asset.isEmpty || !names.contains(asset) {
                        issues[traits, default: []].append("Missing asset " + String(asset.prefix(128)))
                    }
                    expected[traits] = items.count
                }
            }
        }
        guard !expected.isEmpty, let skin = ControllerSkin(fileURL: url, originalFilename: name) else { return nil }
        for (traits, count) in expected {
            guard skin.supports(traits), let size = skin.aspectRatio(for: traits),
                  (1...16384).contains(size.width), (1...16384).contains(size.height),
                  let items = skin.items(for: traits), items.count == count else { return nil }
            for item in items {
                let frame = item.frame
                if !CGRect(x: -0.00001, y: -0.00001, width: 1.00002, height: 1.00002).contains(frame) {
                    issues[traits, default: []].append("Control outside layout " + item.id)
                }
                guard !frame.isEmpty, frame.width <= 2, frame.height <= 2,
                      abs(frame.origin.x) <= 2, abs(frame.origin.y) <= 2,
                      (1...16).contains(item.inputs.allInputs.count),
                      item.inputs.allInputs.allSatisfy({ (1...128).contains($0.stringValue.count) }) else { return nil }
            }
        }
        return Source(skin: skin, name: name, digest: hash,
                      layouts: expected.keys.sorted { $0.description < $1.description }, temporary: digest != nil, issues: issues)
    }

    private func select(_ layout: String?, from source: Source, window: UIWindow) -> Traits? {
        let native = Traits.defaults(for: window)
        if layout == "native" { return source.layouts.first { $0 == native } }
        if let layout { return source.layouts.first { $0.description == layout } }
        return source.layouts.first { $0 == native } ?? source.layouts.first
    }

    private func show(_ next: Source, traits: Traits, in window: UIWindow) -> Reply {
        guard let size = next.skin.aspectRatio(for: traits), let items = next.skin.items(for: traits) else {
            return ["error": "Missing layout"]
        }
        let view = ControllerView()
        view.overrideControllerSkinTraits = traits
        view.controllerSkin = next.skin
        view.enableSkinSoundEffects = false
        view.isButtonHapticFeedbackEnabled = false
        view.isThumbstickHapticFeedbackEnabled = false
        view.addReceiver(self, inputMapping: nil)
        if !presented {
            originalIdle = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        controller?.removeReceiver(self)
        controller?.removeFromSuperview()
        originalBounds = window.bounds
        overlay.frame = window.bounds
        overlay.backgroundColor = UIColor(white: 0.16, alpha: 1)
        window.addSubview(overlay)
        let rotate = (size.width > size.height) != (window.bounds.width > window.bounds.height)
        let width = rotate ? window.bounds.height : window.bounds.width
        let height = rotate ? window.bounds.width : window.bounds.height
        let scale = min(width / size.width, height / size.height)
        view.bounds = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
        view.center = CGPoint(x: overlay.bounds.midX, y: overlay.bounds.midY)
        if rotate { view.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        overlay.addSubview(view)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if let source, source.temporary, source.skin.fileURL != next.skin.fileURL {
            try? FileManager.default.removeItem(at: source.skin.fileURL)
        }
        if let upload, next.skin.fileURL == temporary(upload, "manicskin") { self.upload = nil }
        source = next
        controller = view
        generation = UUID()
        probes = items.flatMap { makeProbes($0) }
        armed = nil
        readyAt = now + 0.35
        return describe(next, view)
    }

    private func describe(_ source: Source, _ view: ControllerView) -> Reply {
        guard let traits = view.controllerSkinTraits else { return ["error": "No preview traits"] }
        let screens = source.skin.screens(for: traits)?.compactMap { screen -> [CGFloat]? in
            guard let r = screen.outputFrame else { return nil }
            return [r.minX, r.minY, r.width, r.height]
        } ?? []
        let tests: [Reply] = probes.map { ["item": $0.item.id, "kind": String(describing: $0.item.kind), "expected": $0.expected] }
        return ["generation": generation.uuidString, "name": source.name, "sha256": source.digest,
                "identifier": source.skin.identifier, "layout": traits.description,
                "layouts": source.layouts.map(\.description), "native": overlay.window.map { Traits.defaults(for: $0).description } ?? "",
                "issues": source.issues[traits] ?? [], "screens": screens, "probes": tests, "readyMS": Int(max(0, readyAt - now) * 1000) + 1]
    }

    private func makeProbes(_ item: ControllerSkin.Item) -> [Probe] {
        let frame = item.frame
        if case .directional(let up, let down, let left, let right) = item.inputs {
            let directions: [(any Input, CGFloat, CGFloat)] = [(up, 0, -1), (down, 0, 1), (left, -1, 0), (right, 1, 0)]
            return directions.map { input, dx, dy in
                let point = CGPoint(x: frame.midX + dx * frame.width * 0.34, y: frame.midY + dy * frame.height * 0.34)
                return Probe(item: item, expected: [input.stringValue], point: point, drag: item.kind == .thumbstick)
            }
        }
        return [Probe(item: item, expected: item.inputs.allInputs.map(\.stringValue),
                      point: CGPoint(x: frame.midX, y: frame.midY), drag: false)]
    }

    func gameController(_ gameController: any DeltaCore.GameController, didActivate input: any Input, value: Double) {
        guard let armed, gameController as? ControllerView === controller, value.isFinite else { return }
        if let id = (input as? AnyInput)?.itemID, id != probes[armed].item.id { wrongItem = true }
        peaks[input.stringValue] = max(peaks[input.stringValue] ?? 0, abs(value))
    }

    func gameController(_ gameController: any DeltaCore.GameController, didDeactivate input: any Input) {
        guard armed != nil, gameController as? ControllerView === controller else { return }
        released.insert(input.stringValue)
    }
}
#endif
