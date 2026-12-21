import Foundation
import UniformTypeIdentifiers
#if !SIMULATOR
import cemu
#endif

enum FigureFamily: String, CaseIterable {
    case amiibo
    case skylanders = "Skylanders"
    case infinity = "Disney Infinity"
    case dimensions = "LEGO Dimensions"

    var folder: URL {
        URL(fileURLWithPath: R.Path.Document, isDirectory: true)
            .appendingPathComponent("Figures", isDirectory: true)
            .appendingPathComponent(rawValue, isDirectory: true)
    }

    var fileTypes: [UTType] {
        let extensions: [String]
        switch self {
        case .amiibo: extensions = ["bin"]
        case .skylanders: extensions = ["bin", "sky", "dump", "dmp"]
        case .infinity: extensions = ["bin", "inf", "dump"]
        case .dimensions: extensions = ["bin", "dim", "dump"]
        }
        return UTType.binTypes + extensions.compactMap { UTType(filenameExtension: $0) }
    }

    private var sizes: [Int] {
        switch self {
        case .amiibo: return [540, 572]
        case .skylanders: return [1024]
        case .infinity: return [320]
        case .dimensions: return [180]
        }
    }

    private func validSize(_ url: URL) -> Int? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return values.fileSize
    }

    func accepts(_ url: URL) -> Bool {
        guard let size = validSize(url) else { return false }
        return sizes.contains(size)
    }

    func files() throws -> [URL] {
        let manager = FileManager.default
        for family in Self.allCases {
            try manager.createDirectory(at: family.folder, withIntermediateDirectories: true)
        }
        return try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                options: .skipsHiddenFiles)
            .filter(accepts)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func add(_ url: URL) throws {
        guard let size = validSize(url), sizes.contains(size) || (self == .skylanders && size == 2048) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try Data(contentsOf: url)
        guard data.count == size else { throw CocoaError(.fileReadCorruptFile) }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        // Some SWAP Force dumps concatenate two independent portal tags.
        let parts = size == 2048 ? [Data(data.prefix(1024)), Data(data.suffix(1024))] : [data]
        var created = [URL]()
        do {
            for (index, bytes) in parts.enumerated() {
                let base = parts.count == 1 ? name : "\(name) - \(index + 1)"
                var number = 1
                var target = folder.appendingPathComponent(base).appendingPathExtension(ext)
                while FileManager.default.fileExists(atPath: target.path) {
                    number += 1
                    target = folder.appendingPathComponent("\(base) (\(number))").appendingPathExtension(ext)
                }
                try bytes.write(to: target, options: .withoutOverwriting)
                created.append(target)
            }
        } catch {
            for file in created { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    var libretroDevice: Int {
        switch self {
        case .skylanders: return 1
        case .infinity: return 2
        default: return 0
        }
    }

#if !SIMULATOR
    var cafeDevice: CemuUSBDevice? {
        switch self {
        case .amiibo: return nil
        case .skylanders: return .skylanders
        case .infinity: return .infinity
        case .dimensions: return .dimensions
        }
    }
#endif

    func slots(for game: Game) -> Range<Int> {
        switch self {
        case .amiibo: return 0..<1
        case .skylanders: return 0..<(game.gameType == ._3ds ? 1 : 16)
        case .infinity: return 0..<9
        case .dimensions: return 0..<7
        }
    }

    func set(_ url: URL?, slot: Int, game: Game, movingFrom source: Int? = nil) -> Bool {
        guard game.figureFamily == self, slots(for: game).contains(slot),
              url.map(accepts) ?? true else { return false }
        if !PlayViewController.isPlaying(game) { return self != .amiibo }
        let success = placeInCore(url, slot: slot, game: game, movingFrom: source)
        Log.debug("[Figures] \(rawValue) slot \(slot) \(url == nil ? "lift" : "place") \(success)")
        return success
    }

    private func placeInCore(_ url: URL?, slot: Int, game: Game, movingFrom source: Int?) -> Bool {
        if self == .amiibo {
            return url.map { PlayViewController.scanAmiibo($0, for: game) } ?? false
        }
#if !SIMULATOR
        if game.isMeloCafeCore, let device = cafeDevice {
            if let source, self == .dimensions {
                return CemuEmulatedUSBDevices.moveDimensions(from: source, to: slot) == nil
            }
            if let url {
                return CemuEmulatedUSBDevices.load(device, slot: slot, path: url.path) == nil
            }
            return CemuEmulatedUSBDevices.clear(device, slot: slot) == nil
        }
#endif
        return LibretroCore.sharedInstance().placeFigure(libretroDevice, slot: slot, path: url?.path)
    }
}

extension Game {
    // Match region-specific title IDs, independently of file names and user edits.
    var figureFamily: FigureFamily? {
        if gameType == ._3ds {
            switch identifierFor3DS {
            case 0x00040000_00036E00, 0x00040000_0004C000, 0x00040000_000EB500,
                 0x00040000_00091D00, 0x00040000_000A3500, 0x00040000_000A3600,
                 0x00040000_000E6500, 0x00040000_000E7F00, 0x00040000_0013BE00,
                 0x00040000_00131200, 0x00040000_0016AE00, 0x00040000_00165E00:
                return isAzahar3DS ? .skylanders : nil
            default:
                return .amiibo
            }
        }
        if gameType == .wii {
            switch gameIDForDolphin ?? DolphinGameID.read(from: romUrl) {
            case "SK8D52", "SK8E52", "SK8I52", "SK8P52", "SK8V52", "SK8X52",
                 "SKNE52", "SKNP52", "SKYE52", "SKYP52", "SKYX52", "SKYY52", "SKYZ52",
                 "SSPE52", "SSPJGD", "SSPP52", "SSPX52", "SSPY52",
                 "SVXE52", "SVXF52", "SVXI52", "SVXP52", "SVXX52", "SVXY52":
                return .skylanders
            case "SQIE4Q", "SQIP4Q", "SQIY4Q": return .infinity
            default: return nil
            }
        }
#if !SIMULATOR
        if isMeloCafeCore {
            switch WiiUEmulatorBridge.shared.titleID(for: self) {
            case 0x00050000_1010D700, 0x00050000_10116000, 0x00050000_10139200,
                 0x00050000_10140400, 0x00050000_10142D00, 0x00050000_1017C600,
                 0x00050000_10181F00, 0x00050000_101B8500, 0x00050000_101BFC00,
                 0x00050000_101F4D00, 0x00050000_101FB100: return .skylanders
            case 0x00050000_10132900, 0x00050000_10136F00, 0x00050000_10137000,
                 0x00050000_1015A300, 0x00050000_1016DC00, 0x00050000_10188C00,
                 0x00050000_10188D00, 0x00050000_101AC900, 0x00050000_101B3D00,
                 0x00050000_101B3E00, 0x00050000_101DDC00: return .infinity
            case 0x00050000_10194200, 0x00050000_10195D00: return .dimensions
            default: return nil
            }
        }
#endif
        return nil
    }

    private var storedFigureSlots: [String: String] {
        getExtra(key: ExtraKey.figureSlots.rawValue) as? [String: String] ?? [:]
    }

    func figureFiles(for family: FigureFamily) -> [Int: URL] {
        let stored = storedFigureSlots
        var result = [Int: URL]()
        for slot in family.slots(for: self) {
            guard let relative = stored[String(slot)], relative.hasPrefix(family.rawValue + "/") else { continue }
            let name = String(relative.dropFirst(family.rawValue.count + 1))
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0") else { continue }
            let file = family.folder.appendingPathComponent(name)
            if family.accepts(file), !result.values.contains(file) { result[slot] = file }
        }
        return result
    }

    func saveFigureFiles(_ files: [Int: URL], family: FigureFamily) {
        let stored = Dictionary(uniqueKeysWithValues: files.map { (String($0.key), family.rawValue + "/" + $0.value.lastPathComponent) })
        updateExtra(key: ExtraKey.figureSlots.rawValue, value: stored)
    }

    static func unlinkFigures(_ urls: [URL], family: FigureFamily) {
        let removed = Set(urls.map { family.rawValue + "/" + $0.lastPathComponent })
        guard !removed.isEmpty else { return }
        change { realm in
            for game in realm.objects(Game.self) {
                guard let extras = game.extras else { continue }
                let stored = game.storedFigureSlots
                let remaining = stored.filter { !removed.contains($0.value) }
                if remaining.count != stored.count,
                   let updated = Game.updateExtra(extras: extras, key: ExtraKey.figureSlots.rawValue, value: remaining) {
                    game.extras = updated
                }
            }
        }
    }

    func prepareLibretroFigures() {
        let family = gameType == ._3ds || gameType == .wii ? figureFamily : nil
        let device = family?.libretroDevice ?? 0
        var paths = [NSNumber: String]()
        if let family, device != 0 {
            for (slot, file) in figureFiles(for: family) { paths[NSNumber(value: slot)] = file.path }
        }
        LibretroCore.sharedInstance().prepareFigures(device, paths: paths)
    }
}
