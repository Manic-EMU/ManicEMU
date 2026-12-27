//
//  WatchGameView.swift
//  ManicEmu Watch App
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import AVFoundation
import SwiftUI
import UIKit
import ares
import mgba
import Combine
import Synchronization

/// Buttons the on-screen pad and the crown can produce. Raw values match `AresButton`.
private enum WatchPad {
    static let up = AresButton(rawValue: UInt32(1) << 0)
    static let down = AresButton(rawValue: UInt32(1) << 1)
    static let left = AresButton(rawValue: UInt32(1) << 2)
    static let right = AresButton(rawValue: UInt32(1) << 3)
    static let a = AresButton(rawValue: UInt32(1) << 4)
    static let b = AresButton(rawValue: UInt32(1) << 5)
    static let x = AresButton(rawValue: UInt32(1) << 6)
    static let y = AresButton(rawValue: UInt32(1) << 7)
    static let l = AresButton(rawValue: UInt32(1) << 8)
    static let r = AresButton(rawValue: UInt32(1) << 9)
    static let c = AresButton(rawValue: UInt32(1) << 12)
    static let select = AresButton(rawValue: UInt32(1) << 10)
    static let start = AresButton(rawValue: UInt32(1) << 11)

    static func button(_ name: String) -> AresButton {
        switch name {
        case "B": return b
        case "L": return l
        case "R": return r
        case "Select": return select
        case "Start": return start
        case "Up": return up
        case "Down": return down
        case "Left": return left
        case "Right": return right
        default: return a
        }
    }

    static func system(_ id: String) -> AresSystem {
        let raw: Int
        switch id {
        case "gb": raw = 2
        case "gbc": raw = 3
        case "gba": raw = 4
        case "snes": raw = 5
        case "sg1000": raw = 7
        case "ms": raw = 8
        case "md": raw = 9
        case "gg": raw = 10
        case "ngp": raw = 11
        case "ngpc": raw = 12
        case "fds": raw = 13
        default: raw = 6
        }
        return AresSystem(rawValue: raw) ?? AresSystem(rawValue: 6)!
    }
}

/// Width and height from each platform's iOS `DeltaCoreProtocol.videoFormat`.
/// Famicom Disk System uses the NES picture. Neo Geo Pocket Color uses NGP's 160×152.
private enum WatchVideoFormat {
    static func dimensions(for system: String) -> CGSize {
        switch system {
        case "gb", "gbc", "gg": return CGSize(width: 160, height: 144)
        case "gba": return CGSize(width: 240, height: 160)
        case "snes": return CGSize(width: 256, height: 224)
        case "sg1000": return CGSize(width: 256, height: 192)
        case "nes", "fds", "ms": return CGSize(width: 256, height: 240)
        case "md": return CGSize(width: 320, height: 224)
        case "ngp", "ngpc": return CGSize(width: 160, height: 152)
        default: return CGSize(width: 256, height: 240)
        }
    }
}

/// One bottom-row key. Mega Drive A is the west button, so its mask is Y. Master System 1 is B.
private struct WatchFaceButton: Identifiable {
    let id: Int
    let title: String
    let mask: AresButton

    static func row(for system: String) -> [WatchFaceButton] {
        let items: [(String, AresButton)]
        switch system {
        case "gba":
            items = [("L", WatchPad.l), ("B", WatchPad.b), ("A", WatchPad.a), ("R", WatchPad.r)]
        case "snes":
            items = [("L", WatchPad.l), ("Y", WatchPad.y), ("X", WatchPad.x), ("B", WatchPad.b), ("A", WatchPad.a), ("R", WatchPad.r)]
        case "md":
            items = [("A", WatchPad.y), ("B", WatchPad.b), ("C", WatchPad.c)]
        case "ms", "gg":
            items = [("1", WatchPad.b), ("2", WatchPad.a)]
        case "sg1000":
            items = [("", WatchPad.b), ("", WatchPad.a)]
        case "ngp", "ngpc":
            items = [("A", WatchPad.a), ("B", WatchPad.b)]
        default:
            items = [("B", WatchPad.b), ("A", WatchPad.a)]
        }
        return items.enumerated().map { WatchFaceButton(id: $0.offset, title: $0.element.0, mask: $0.element.1) }
    }
}

/// Insets that keep one straight key row inside the display. Side inset is the same on every case.
private enum WatchControlMargins {
    static let horizontal: CGFloat = 13

    /// Point size of the case, then the bottom inset for that case.
    private static let bottoms: [(width: CGFloat, height: CGFloat, bottom: CGFloat)] = [
        (162, 197, 12), // 40mm
        (184, 224, 12), // 44mm
        (187, 223, 16), // 42mm
        (205, 251, 16), // 49mm
        (208, 248, 16), // 46mm
        (211, 257, 16), // 49mm
    ]

    static func bottom(fitting size: CGSize) -> CGFloat {
        var best: (distance: CGFloat, bottom: CGFloat)?
        for entry in bottoms {
            let distance = hypot(size.width - entry.width, size.height - entry.height)
            if best == nil || distance < best!.distance {
                best = (distance, entry.bottom)
            }
        }
        return best?.bottom ?? 12
    }
}

/// Stereo frames the emulator writes and the speaker reads. The play queue is the only writer and the
/// render callback the only reader, so two atomic cursors replace a lock: the real-time audio thread
/// never waits on the emulator and never allocates.
private nonisolated final class WatchAudioRing: @unchecked Sendable {
    /// Power of two so the wrapping cursors can be masked into slots. About 340 ms at 48 kHz.
    private static let size = 16_384
    /// About 100 ms. Playback starts, and restarts after running dry, only once this much is queued.
    let cushion = 4_800
    /// More than 250 ms queued means the output stopped pulling for a while; the stale part is dropped.
    private let ceiling = 12_000
    /// About 5 ms. Starting and running dry ramp the level so neither edge clicks.
    private let fadeFrames = 256
    private let mask = WatchAudioRing.size - 1
    private let left = UnsafeMutablePointer<Float>.allocate(capacity: WatchAudioRing.size)
    private let right = UnsafeMutablePointer<Float>.allocate(capacity: WatchAudioRing.size)
    private let written = Atomic<Int>(0)
    private let consumed = Atomic<Int>(0)

    // Owned by the render thread.
    private var playing = false
    private var fadeIn = 0
    private var fadeOut = 0
    private var holdLeft: Float = 0
    private var holdRight: Float = 0

    init() {
        left.initialize(repeating: 0, count: WatchAudioRing.size)
        right.initialize(repeating: 0, count: WatchAudioRing.size)
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    /// Frames queued right now, as seen from the play queue.
    var available: Int {
        written.load(ordering: .relaxed) &- consumed.load(ordering: .acquiring)
    }

    /// Drops everything queued. Called after the render thread has stopped, so a resumed
    /// engine does not play the samples that piled up during an interruption.
    func discard() {
        let head = written.load(ordering: .acquiring)
        consumed.store(head, ordering: .releasing)
    }

    /// Appends interleaved int16 stereo on the play queue. A full queue keeps what it has and drops the rest.
    func write(_ samples: UnsafePointer<Int16>, frames: Int) {
        let head = written.load(ordering: .relaxed)
        let room = WatchAudioRing.size - (head &- consumed.load(ordering: .acquiring))
        let count = min(frames, room)
        guard count > 0 else { return }
        let scale: Float = 1 / 32768
        for index in 0..<count {
            let slot = (head &+ index) & mask
            left[slot] = Float(samples[2 * index]) * scale
            right[slot] = Float(samples[2 * index + 1]) * scale
        }
        written.store(head &+ count, ordering: .releasing)
    }

    /// Fills one render buffer. Silent until a cushion is queued, then ramps in. When the queue runs dry
    /// it ramps the last sample down and waits for a full cushion again, instead of playing the scraps
    /// that trickle in while the emulator catches up, which is what crackled.
    func render(left outLeft: UnsafeMutablePointer<Float>, right outRight: UnsafeMutablePointer<Float>?, frames: Int) {
        let head = written.load(ordering: .acquiring)
        var tail = consumed.load(ordering: .relaxed)
        var queued = head &- tail
        if !playing, queued >= cushion {
            // Start from the newest cushion so a catch-up burst does not add latency.
            tail = head &- cushion
            queued = cushion
            playing = true
            fadeIn = 0
            fadeOut = 0
        } else if playing, queued > ceiling {
            tail = head &- cushion
            queued = cushion
        }
        var produced = 0
        if playing {
            produced = min(frames, queued)
            for index in 0..<produced {
                let slot = (tail &+ index) & mask
                var gain: Float = 1
                if fadeIn < fadeFrames {
                    gain = Float(fadeIn) / Float(fadeFrames)
                    fadeIn += 1
                }
                outLeft[index] = left[slot] * gain
                outRight?[index] = right[slot] * gain
            }
            if produced > 0 {
                holdLeft = outLeft[produced - 1]
                holdRight = outRight?[produced - 1] ?? holdLeft
            }
            consumed.store(tail &+ produced, ordering: .releasing)
            if produced < frames {
                playing = false
                fadeOut = fadeFrames
            }
        }
        for index in produced..<frames {
            var gain: Float = 0
            if fadeOut > 0 {
                gain = Float(fadeOut) / Float(fadeFrames)
                fadeOut -= 1
            }
            outLeft[index] = holdLeft * gain
            outRight?[index] = holdRight * gain
        }
    }

    static func makeSource(ring: WatchAudioRing, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let leftData = buffers.first?.mData else { return noErr }
            let left = leftData.assumingMemoryBound(to: Float.self)
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            ring.render(left: left, right: right, frames: Int(frameCount))
            return noErr
        }
    }
}

/// Latest emulator picture. Kept out of the session so a new frame only redraws the picture view.
final class WatchFrameFeed: ObservableObject {
    @Published var image: UIImage?
}

/// Game Boy Advance through mGBA. The battery file is `game.sav` beside the ROM. BIOS is optional.
/// Called only from the play queue. Save states use mGBA's format.
private nonisolated final class WatchGBACore: @unchecked Sendable {
    private static let biosNames = ["gba_bios.bin", "bios.gba", "gba.bios", "bios.bin"]
    /// GBA BIOS images are exactly 16 KiB. mGBA rejects any other size.
    private static let biosSize: Int64 = 0x4000
    private static let outputRate = 48_000.0

    private var core: UnsafeMutablePointer<mCore>?
    private var pixels: UnsafeMutablePointer<mColor>?
    private var rawAudio: [Int16] = []
    private var outputAudio: [Int16] = []
    private var resampleError = 0.0
    private let width = Int(GBA_VIDEO_HORIZONTAL_PIXELS)
    private let height = Int(GBA_VIDEO_VERTICAL_PIXELS)

    var isPaused = false
    var fastForwardRate = 1
    private var muted = false

    deinit {
        shutdown()
    }

    func load(rom romURL: URL, firmwareDirectory: URL) -> Bool {
        guard core == nil, MemoryLayout<mColor>.stride == 4, let created = MGBACoreCreate() else { return false }
        core = created
        let pixels = UnsafeMutablePointer<mColor>.allocate(capacity: width * height)
        pixels.initialize(repeating: 0, count: width * height)
        self.pixels = pixels
        MGBACorePrepare(created, pixels, width, false)

        let romFile = romURL.path.withCString { MGBAOpenRead($0) }
        guard let romFile, MGBACoreLoadROM(created, romFile) else {
            shutdown()
            return false
        }
        // A 16 KiB BIOS is used when the phone sent one. Without it, mGBA still boots and handles SWI itself.
        var loadedBIOS = false
        if let biosPath = Self.findBIOS(in: firmwareDirectory), Self.byteCount(biosPath) == Self.biosSize {
            let biosFile = biosPath.withCString { MGBAOpenRead($0) }
            if let biosFile, MGBACoreLoadBIOS(created, biosFile) {
                loadedBIOS = true
            }
        }
        MGBACoreSetUseBIOS(created, loadedBIOS)
        // Library name is game.sav. MGBAOpenSave creates the file itself; an empty file here would sync as a real save.
        let savePath = romURL.deletingPathExtension().appendingPathExtension("sav").path
        let saveFile = savePath.withCString { MGBAOpenSave($0) }
        guard let saveFile, MGBACoreLoadSave(created, saveFile) else {
            shutdown()
            return false
        }
        MGBACoreReset(created)
        return true
    }

    func shutdown() {
        if let core {
            self.core = nil
            MGBACoreClose(core)
        }
        if let pixels {
            self.pixels = nil
            pixels.deallocate()
        }
    }

    /// Active-high bits follow the GBA key register: A B Select Start Right Left Up Down R L.
    func setKeys(_ mask: AresButton) {
        guard let core else { return }
        var keys: UInt32 = 0
        if mask.contains(WatchPad.a) { keys |= 1 << 0 }
        if mask.contains(WatchPad.b) { keys |= 1 << 1 }
        if mask.contains(WatchPad.select) { keys |= 1 << 2 }
        if mask.contains(WatchPad.start) { keys |= 1 << 3 }
        if mask.contains(WatchPad.right) { keys |= 1 << 4 }
        if mask.contains(WatchPad.left) { keys |= 1 << 5 }
        if mask.contains(WatchPad.up) { keys |= 1 << 6 }
        if mask.contains(WatchPad.down) { keys |= 1 << 7 }
        if mask.contains(WatchPad.r) { keys |= 1 << 8 }
        if mask.contains(WatchPad.l) { keys |= 1 << 9 }
        MGBACoreSetKeys(core, keys)
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        guard let core else { return }
        MGBACoreSetMuted(core, muted)
    }

    func reset() {
        guard let core else { return }
        resampleError = 0
        MGBACoreReset(core)
    }

    func saveState() -> Data? {
        guard let core else { return nil }
        let size = MGBACoreStateSize(core)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let saved = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return MGBACoreSaveState(core, base)
        }
        return saved ? data : nil
    }

    func loadState(_ data: Data) -> Bool {
        guard let core else { return false }
        let size = MGBACoreStateSize(core)
        guard size > 0, data.count == size else { return false }
        let loaded = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return MGBACoreLoadState(core, base)
        }
        if loaded { resampleError = 0 }
        return loaded
    }

    /// One step. Fast forward runs several frames, shows the last, and drops their audio, matching ares.
    func run(video: (UnsafePointer<UInt8>, Int, Int, Int) -> Void,
             audio: (UnsafePointer<Int16>, Int) -> Void) {
        guard let core, let pixels, !isPaused else { return }
        let frames = max(fastForwardRate, 1)
        let pitch = width * MemoryLayout<mColor>.stride
        for index in 1...frames {
            MGBACoreRunFrame(core)
            let last = index == frames
            let samples = drainAudio(publish: last && frames == 1 && !muted)
            if samples > 0 {
                outputAudio.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress {
                        audio(base, samples)
                    }
                }
            }
            if last {
                pixels.withMemoryRebound(to: UInt8.self, capacity: pitch * height) { raw in
                    video(raw, width, height, pitch)
                }
            }
        }
    }

    /// Same search as ares: the firmware directory, then one level of subdirectories.
    private static func findBIOS(in directory: URL) -> String? {
        let root = directory.path
        guard !root.isEmpty else { return nil }
        let files = FileManager.default
        var candidates: [String] = []
        func add(_ directory: String) {
            for name in biosNames {
                candidates.append((directory as NSString).appendingPathComponent(name))
            }
        }
        add(root)
        if let children = try? files.contentsOfDirectory(atPath: root) {
            for child in children {
                let sub = (root as NSString).appendingPathComponent(child)
                var isDirectory: ObjCBool = false
                if files.fileExists(atPath: sub, isDirectory: &isDirectory), isDirectory.boolValue {
                    add(sub)
                }
            }
        }
        return candidates.first { files.fileExists(atPath: $0) }
    }

    private static func byteCount(_ path: String) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? -1
    }

    private func drainAudio(publish: Bool) -> Int {
        guard let core, let buffer = MGBACoreAudio(core) else { return 0 }
        let available = mAudioBufferAvailable(buffer)
        guard available > 0 else { return 0 }
        let count = Int(available)
        if rawAudio.count < count * 2 {
            rawAudio = [Int16](repeating: 0, count: count * 2)
        }
        let read = rawAudio.withUnsafeMutableBufferPointer { pointer -> Int in
            guard let base = pointer.baseAddress else { return 0 }
            return Int(mAudioBufferRead(buffer, base, available))
        }
        guard publish, read > 0 else {
            resampleError = 0
            return 0
        }
        let rate = Double(MGBACoreSampleRate(core))
        guard rate > 0 else { return 0 }
        return resample(frames: read, rate: rate)
    }

    /// The speaker and the pacing clock are 48 kHz. mGBA's rate follows SOUNDBIAS and is usually 32768.
    private func resample(frames: Int, rate: Double) -> Int {
        let exact = Double(frames) * Self.outputRate / rate + resampleError
        let outFrames = min(max(Int(exact), 0), Int(Self.outputRate))
        resampleError = exact - Double(outFrames)
        guard outFrames > 0 else { return 0 }
        if outputAudio.count < outFrames * 2 {
            outputAudio = [Int16](repeating: 0, count: outFrames * 2)
        }
        let span = Double(frames)
        for index in 0..<outFrames {
            let position = min(max((Double(index) + 0.5) * span / Double(outFrames) - 0.5, 0), span - 1)
            let base = Int(position)
            let next = min(frames - 1, base + 1)
            let fraction = Float(position - Double(base))
            let left = Float(rawAudio[base * 2]) + (Float(rawAudio[next * 2]) - Float(rawAudio[base * 2])) * fraction
            let right = Float(rawAudio[base * 2 + 1]) + (Float(rawAudio[next * 2 + 1]) - Float(rawAudio[base * 2 + 1])) * fraction
            outputAudio[index * 2] = Int16(min(max(left.rounded(), -32768), 32767))
            outputAudio[index * 2 + 1] = Int16(min(max(right.rounded(), -32768), 32767))
        }
        return outFrames
    }
}

#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
import Accelerate

/// Compare software frames on the play queue. Only control messages cross threads.
final class WatchDebugVision {
    private let lock = NSLock()
    private var rule = [Int]()
    private var image = [UInt8](repeating: 0, count: 160 * 90)
    private var sampled = false
    private var scaled = [UInt8](repeating: 0, count: 160 * 90 * 4)
    private var plane = [Float](repeating: 0, count: 160 * 90)
    private var baseline = [Float](repeating: 0, count: 160 * 90)
    private var stats = [String: Int]()
    private var start = 0
    private var matchedAt = 0
    private var hits = 0
    private var remaining = 0
    private var pressed = false
    private var completed = false
    private var origin = DispatchTime.now().uptimeNanoseconds
    private var now: Int { Int((DispatchTime.now().uptimeNanoseconds - origin) / 1000) }
    var busy: Bool { lock.withLock { !rule.isEmpty } }

    func arm(_ words: [UInt32]) {
        lock.withLock {
            rule = words.map { Int($0) }
            sampled = false
            stats = [:]
            origin = DispatchTime.now().uptimeNanoseconds
            start = now
            hits = 0
            remaining = 0
            completed = false
        }
    }

    func cancel() {
        lock.withLock {
            rule.removeAll()
            remaining = 0
            pressed = false
        }
    }

    func result() -> [String: Any] {
        lock.withLock {
            var result: [String: Any] = stats
            result["completed"] = completed
            if sampled { result["gray"] = Data(image).base64EncodedString() }
            return result
        }
    }

    /// Set keys just before the next emulation step. No calls into the core under the lock.
    func next() -> UInt32? {
        lock.withLock {
            guard !rule.isEmpty else { return nil }
            if now - start > (rule[9] + 3) * 1000000 {
                rule.removeAll()
                pressed = false
                return 0
            }
            if remaining > 0 {
                remaining -= 1
                guard !pressed else { return nil }
                pressed = true
                stats["inputUS"] = now - matchedAt
                return UInt32(rule[5])
            }
            if pressed {
                pressed = false
                completed = true
                rule.removeAll()
                return 0
            }
            return nil
        }
    }

    func observe(_ rgba: UnsafePointer<UInt8>, _ width: Int, _ height: Int, _ pitch: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !rule.isEmpty, !pressed, remaining == 0 else { return }
        let sample = now
        guard width > 0, height > 0, width <= 16384, height <= 16384,
              pitch >= width * 4, pitch <= 1048576, sample - start < rule[9] * 1000000,
              !sampled || (stats["width"] == width && stats["height"] == height) else {
            rule.removeAll()
            return
        }
        let x = rule[0], y = rule[1], w = rule[2], h = rule[3]
        let initial = !sampled
        // Resize and convert RGBA in bulk. Core-owned bytes never leave this callback.
        var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: rgba), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: pitch)
        let ok = scaled.withUnsafeMutableBytes { rgbaBytes in
            image.withUnsafeMutableBytes { grayBytes in
                var color = vImage_Buffer(data: rgbaBytes.baseAddress, height: 90, width: 160, rowBytes: 640)
                var gray = vImage_Buffer(data: grayBytes.baseAddress, height: 90, width: 160, rowBytes: 160)
                let flags = vImage_Flags(kvImageDoNotTile)
                guard vImageScale_ARGB8888(&source, &color, nil, flags) == kvImageNoError else { return false }
                let weights: [Int16] = [77, 150, 29, 0]
                return vImageMatrixMultiply_ARGB8888ToPlanar8(&color, &gray, weights, 256, nil, 0, flags) == kvImageNoError
            }
        }
        guard ok else { rule.removeAll(); return }
        let n = vDSP_Length(160 * 90)
        var difference = 0
        vDSP_vfltu8(image, 1, &plane, 1, n)
        if initial {
            sampled = true
            baseline = plane
        } else {
            plane.withUnsafeMutableBufferPointer { values in
                guard let ptr = values.baseAddress else { return }
                vDSP_vsub(baseline, 1, ptr, 1, ptr, 1, n)
                for row in y..<(y + h) {
                    var total: Float = 0
                    vDSP_svemg(ptr.advanced(by: row * 160 + x), 1, &total, vDSP_Length(w))
                    difference += Int(total)
                }
            }
            let changed = difference > w * h * rule[4]
            hits = changed == (rule[7] != 0) ? hits + 1 : 0
        }
        stats["width"] = width
        stats["height"] = height
        stats["samples", default: 0] += 1
        stats["sampleUS"] = sample - start
        stats["difference100"] = difference * 100 / (w * h)
        stats["computeUS"] = now - sample
        guard rule[5] == 0 || hits >= rule[8] else { return }
        matchedAt = sample
        stats["decisionUS"] = now - start
        stats["matchUS"] = now - sample
        stats["mask"] = rule[5]
        if rule[5] == 0 {
            completed = true
            rule.removeAll()
        } else {
            remaining = rule[6]
        }
    }
}
#endif

final class WatchPlaySession: NSObject, ObservableObject, AresCoreDelegate {
    let core = AresCore()
    /// Set for Game Boy Advance. Every other system keeps using `core`.
    private var gba: WatchGBACore?
    /// Latest pad mask, so a press that arrives while GBA is still loading is not lost.
    private var heldButtons: AresButton = []
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
    let debugVision = WatchDebugVision()
    private var debugButtons: AresButton = []
    private(set) var debugReady = false
    private(set) var debugPaused = false

    func setDebugMask(_ mask: UInt32) {
        queue.async { [weak self] in
            guard let self, !self.stop else { return }
            self.debugButtons = AresButton(rawValue: mask)
            let buttons = self.heldButtons.union(self.debugButtons)
            self.core.setButtons(buttons, player: 0)
            self.gba?.setKeys(buttons)
        }
    }

    func debugRestore(_ data: Data, done: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self, !self.stop else {
                DispatchQueue.main.async { done(false) }
                return
            }
            let success: Bool
            if let gba = self.gba {
                success = gba.loadState(data)
            } else {
                do {
                    try self.core.loadState(data)
                    success = true
                } catch {
                    success = false
                }
            }
            if success { self.ring.discard() }
            DispatchQueue.main.async { done(success) }
        }
    }
#endif
    /// User-interactive so the emulator is scheduled like the UI and its short sleeps are not stretched
    /// by timer coalescing.
    private let queue = DispatchQueue(label: "dev.ares.watch.play", qos: .userInteractive)
    private var stop = false
    private var looping = false
    private var started = false
    private let paintLock = NSLock()
    private var painting = false
    private var nextFrameTime = 0.0
    /// Real time one emulated frame covers, learned from the audio it produces. 60 Hz until audio arrives.
    private var framePeriod = 1.0 / 60.0
    /// Audio frames delivered during the current `runFrame`.
    private var producedFrames = 0

    let feed = WatchFrameFeed()
    @Published var failure: String?
    @Published var diskSides: [String] = []
    @Published var diskSide = ""

    private let engine = AVAudioEngine()
    private let ring = WatchAudioRing()
    private var source: AVAudioSourceNode?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    /// False once the player is leaving, so a late interruption cannot start the engine again.
    private var audioLive = false
    /// A system event stopped playback. Cleared after the engine is running again.
    private var audioInterrupted = false
    /// One delayed retry per interruption. A failed activate must not reschedule itself.
    private var audioRetried = false
    private var audioObservers: [NSObjectProtocol] = []
    /// Five steps. Five matches the previous fixed mixer level of 0.8.
    private var outputLevel = 5

    deinit {
        for token in audioObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func start(rom: URL, system: AresSystem, firmware: URL) {
        guard !started else { return }
        started = true
        audioLive = true
        prepareAudio()
        observeAudioInterruptions()
        if system == .gameBoyAdvance {
            gba = WatchGBACore()
        } else {
            // Assign on the main actor. The play queue is nonisolated, and using this
            // MainActor conformance there is an error in the Swift 6 language mode.
            core.delegate = self
        }
        queue.async { [weak self] in
            guard let self else { return }
            if self.stop {
                self.finishStop()
                return
            }
            var loaded = false
            var message: String?
            if let gba = self.gba {
                if gba.load(rom: rom, firmwareDirectory: firmware) {
                    gba.isPaused = self.core.paused
                    gba.fastForwardRate = self.core.fastForwardRate
                    gba.setMuted(self.core.muted)
                    gba.setKeys(self.heldButtons)
                    loaded = true
                } else {
                    message = String(localized: "WatchLoadFailed")
                }
            } else {
                do {
                    try self.core.loadROM(at: rom, system: system, firmwareDirectory: firmware)
                    loaded = true
                    let sides = self.core.diskSides()
                    let side = self.core.currentDiskSide() ?? ""
                    DispatchQueue.main.async {
                        self.diskSides = sides
                        self.diskSide = side
                    }
                } catch {
                    message = error.localizedDescription
                }
            }
            if !loaded {
                DispatchQueue.main.async { self.failure = message ?? String(localized: "WatchLoadFailed") }
                if self.stop { self.finishStop() }
                return
            }
            if self.stop {
                self.finishStop()
                return
            }
            self.looping = true
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
            DispatchQueue.main.async { self.debugReady = true }
#endif
            self.startLoop()
        }
    }

    private var onStop: (() -> Void)?

    func stopAndSave(_ done: @escaping () -> Void) {
        audioLive = false
        queue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async(execute: done)
                return
            }
            self.onStop = done
            self.stop = true
            if !self.looping {
                self.finishStop()
            }
        }
    }

    private var didFinish = false

    private func finishStop() {
        let done = onStop
        onStop = nil
        if !didFinish {
            didFinish = true
            gba?.shutdown()
            if core.isLoaded { core.exit() }
            engine.stop()
        }
        looping = false
        DispatchQueue.main.async { done?() }
    }

    func setButtons(_ mask: AresButton) {
        queue.async { [weak self] in
            guard let self else { return }
            self.heldButtons = mask
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
            if !self.debugButtons.isEmpty {
                let combined = mask.union(self.debugButtons)
                self.core.setButtons(combined, player: 0)
                self.gba?.setKeys(combined)
                return
            }
#endif
            self.core.setButtons(mask, player: 0)
            self.gba?.setKeys(mask)
        }
    }

    func setPaused(_ paused: Bool) {
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        debugPaused = paused
#endif
        queue.async { [weak self] in
            guard let self else { return }
            self.core.paused = paused
            self.gba?.isPaused = paused
        }
    }

    func setFastForward(_ rate: Int) {
        let clamped = min(max(rate, 1), 8)
        queue.async { [weak self] in
            guard let self else { return }
            self.core.fastForwardRate = clamped
            self.gba?.fastForwardRate = clamped
        }
    }

    func reset() {
        queue.async { [weak self] in
            guard let self else { return }
            if let gba = self.gba {
                gba.reset()
            } else {
                self.core.reset()
            }
        }
    }

    func captureState(_ done: @escaping (Data?) -> Void) {
        queue.async { [weak self] in
            let data: Data?
            if let gba = self?.gba {
                data = gba.saveState()
            } else {
                data = self?.core.saveState()
            }
            DispatchQueue.main.async { done(data) }
        }
    }

    func loadState(_ data: Data) {
        queue.async { [weak self] in
            guard let self else { return }
            if let gba = self.gba {
                _ = gba.loadState(data)
            } else {
                try? self.core.loadState(data)
            }
        }
    }

    /// Mute switch. `muted` silences the core; the mixer is zeroed so leftover samples stay quiet.
    private var outputMuted = false

    func setMuted(_ muted: Bool) {
        outputMuted = muted
        applyMixerVolume()
        queue.async { [weak self] in
            guard let self else { return }
            self.core.muted = muted
            self.gba?.setMuted(muted)
        }
    }

    /// Global output level, 0...5. Mute still forces the mixer to zero.
    func setOutputLevel(_ level: Int) {
        outputLevel = min(max(level, 0), 5)
        applyMixerVolume()
    }

    func cycleDiskSide() {
        let sides = diskSides
        guard sides.count > 1 else { return }
        let index = sides.firstIndex(of: diskSide) ?? -1
        let next = sides[(index + 1) % sides.count]
        diskSide = next
        queue.async { [weak self] in
            self?.core.setDiskSide(next)
        }
    }

    private func applyMixerVolume() {
        let gain = outputMuted ? Float(0) : 0.8 * Float(outputLevel) / 5
        engine.mainMixerNode.outputVolume = gain
    }

    func screenshotJPEG() -> Data? {
        feed.image?.jpegData(compressionQuality: 0.8)
    }

    private func startLoop() {
        queue.async { [weak self] in
            self?.step()
        }
    }

    /// Runs one frame per tick of a steady clock, so frames reach the screen evenly instead of in the bursts
    /// that refilling to a high-water mark produced. A tick lasts as long as the audio its frame produced,
    /// which keeps every system at its own refresh rate, and a speed trim of at most 1% holds about one
    /// cushion queued. A late tick runs at once to catch up; more than 250 ms behind restarts the clock.
    private func step() {
        guard !stop else {
            looping = false
            finishStop()
            return
        }
        if gba?.isPaused ?? core.paused {
            nextFrameTime = 0
            queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.step() }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if nextFrameTime == 0 || now - nextFrameTime > 0.25 {
            nextFrameTime = now
        } else if now < nextFrameTime {
            Thread.sleep(forTimeInterval: nextFrameTime - now)
        }
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        if let mask = debugVision.next() {
            debugButtons = AresButton(rawValue: mask)
            let buttons = heldButtons.union(debugButtons)
            core.setButtons(buttons, player: 0)
            gba?.setKeys(buttons)
        }
#endif
        let queued = ring.available
        producedFrames = 0
        if let gba {
            gba.run(video: { rgba, width, height, pitch in
                self.aresCore(self.core, didRenderFrame: rgba, width: width, height: height, pitch: pitch)
            }, audio: { samples, frames in
                self.producedFrames += frames
                self.ring.write(samples, frames: frames)
            })
        } else {
            try? core.runFrame()
        }
        var period = framePeriod
        if producedFrames > 0 {
            // A step can carry extra samples (a save state runs the core), so keep the tick in a sane range.
            period = min(max(Double(producedFrames) / 48_000, 1.0 / 120), 1.0 / 30)
            framePeriod += (period - framePeriod) * 0.1
            let error = Double(queued - ring.cushion) / Double(ring.cushion)
            period *= 1 + 0.01 * min(max(error, -1), 1)
        }
        nextFrameTime += period
        queue.async { [weak self] in self?.step() }
    }

    private func prepareAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        installSourceNode()
        applyMixerVolume()
        try? engine.start()
    }

    /// Notifications and incoming calls stop the engine. watchOS often omits
    /// `shouldResume`, and the game loop keeps running, so playback is started again here.
    func resumeAfterInterruption() {
        guard audioLive else { return }
        guard audioInterrupted || !engine.isRunning else { return }
        reconnectAudio()
    }

    private func observeAudioInterruptions() {
        let center = NotificationCenter.default
        audioObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            DispatchQueue.main.async { self?.handleInterruption(note) }
        })
        audioObservers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            // Posted for our own start as well. Only a stopped engine needs another start,
            // and that start has to wait until this notification returns.
            DispatchQueue.main.async {
                guard let self, self.audioLive, !self.engine.isRunning else { return }
                self.audioInterrupted = true
                self.resumeAfterInterruption()
            }
        })
        audioObservers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.audioLive else { return }
                self.audioInterrupted = true
                self.rebuildAudioGraph()
            }
        })
    }

    private func handleInterruption(_ notification: Notification) {
        guard audioLive else { return }
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            audioInterrupted = true
            audioRetried = false
        case .ended:
            audioInterrupted = true
            reconnectAudio()
        default:
            break
        }
    }

    /// Activates the session and starts the existing graph. A failed start rebuilds the node.
    private func reconnectAudio() {
        guard audioLive else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            audioInterrupted = true
            scheduleAudioRetry()
            return
        }
        engine.stop()
        ring.discard()
        applyMixerVolume()
        do {
            try engine.start()
            audioInterrupted = false
            audioRetried = false
        } catch {
            rebuildAudioGraph()
        }
    }

    /// The interruption can end before the session will activate. Try once more.
    private func scheduleAudioRetry() {
        guard audioLive, !audioRetried else { return }
        audioRetried = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.resumeAfterInterruption()
        }
    }

    private func rebuildAudioGraph() {
        guard audioLive else { return }
        engine.stop()
        if let source {
            engine.detach(source)
            self.source = nil
        }
        installSourceNode()
        ring.discard()
        applyMixerVolume()
        do {
            try engine.start()
            audioInterrupted = false
            audioRetried = false
        } catch {
            audioInterrupted = true
            scheduleAudioRetry()
        }
    }

    private func installSourceNode() {
        let source = WatchAudioRing.makeSource(ring: ring, format: format)
        self.source = source
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }

    func aresCore(_ core: AresCore, didRenderFrame rgba: UnsafePointer<UInt8>, width: Int, height: Int, pitch: Int) {
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        debugVision.observe(rgba, width, height, pitch)
#endif
        paintLock.lock()
        let busy = painting
        if !busy { painting = true }
        paintLock.unlock()
        if busy { return }
        let data = Data(bytes: rgba, count: height * pitch)
        DispatchQueue.main.async { [weak self] in
            self?.feed.image = Self.image(data, width: width, height: height, pitch: pitch)
            self?.paintLock.lock()
            self?.painting = false
            self?.paintLock.unlock()
        }
    }

    func aresCore(_ core: AresCore, didRenderAudio interleavedStereo: UnsafePointer<Int16>, frames: Int, sampleRate: Double) {
        guard frames > 0, sampleRate > 0 else { return }
        producedFrames += frames
        ring.write(interleavedStereo, frames: frames)
    }

    private static func image(_ data: Data, width: Int, height: Int, pitch: Int) -> UIImage? {
        guard width > 0, height > 0, let provider = CGDataProvider(data: data as CFData) else { return nil }
        // ares writes 0xFF alpha and mGBA leaves it at 0. noneSkipLast ignores that byte, and marking the
        // bitmap opaque lets Core Animation skip the unpremultiplied-alpha conversion for every frame.
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let image = CGImage(width: width,
                                 height: height,
                                 bitsPerComponent: 8,
                                 bitsPerPixel: 32,
                                 bytesPerRow: pitch,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: info,
                                 provider: provider,
                                 decode: nil,
                                 shouldInterpolate: false,
                                 intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct WatchGameScreen: View {
    let gameID: String
    @ObservedObject private var library = WatchLibrary.shared
    @StateObject private var session = WatchPlaySession()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var held: AresButton = []
    @State private var stick: AresButton = []
    @State private var showSettings = false
    @State private var showGuide = false
    @State private var crown = 0.0
    @State private var crownPulse = false
    @State private var crownUp = true
    @State private var crownRelease = 0
    @State private var quitting = false
    @FocusState private var crownActive: Bool

    private let designWidth: CGFloat = 187

    var body: some View {
        let system = library.game(gameID)?.record.system ?? "nes"
        let video = WatchVideoFormat.dimensions(for: system)
        GeometryReader { proxy in
            let scale = proxy.size.width / designWidth
            let pictureHeight = proxy.size.width * video.height / video.width
            ZStack {
                Color.black
                WatchFramePicture(feed: session.feed, width: proxy.size.width, height: pictureHeight)
                VStack(spacing: 0) {
                    topControls(scale: scale)
                        .padding(.top, 3 * scale)
                    WatchStick { stick = $0 }
                    bottomControls(scale: scale, screen: proxy.size, system: system)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .background(Color.black)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .overlay {
            if showGuide {
                WatchStickGuide {
                    library.markGuideSeen()
                    showGuide = false
                    session.setPaused(false)
                }
            }
        }
        .focusable()
        .focused($crownActive)
        .digitalCrownRotation($crown, from: -10000, through: 10000, by: 1, sensitivity: .medium, isContinuous: true, isHapticFeedbackEnabled: true)
        .onChange(of: crown) { previous, next in
            // Toward 12 o'clock increases the value and uses the up mapping.
            guard next != previous else { return }
            pulseCrown(up: next > previous)
        }
        .onChange(of: held) { _, _ in publishButtons() }
        .onChange(of: stick) { _, _ in publishButtons() }
        .onAppear(perform: appear)
        .onDisappear(perform: leave)
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        .manicDebugPage(2) { debugGamePage() }
#endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { session.resumeAfterInterruption() }
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
            if phase != .active { ManicDebugBridge.shared.watchInactive() }
#endif
        }
        .onChange(of: showGuide) { _, showing in
            if !showing { crownActive = true }
        }
        .onChange(of: showSettings) { _, open in
            guard !quitting else { return }
            session.setPaused(open || showGuide)
            if !open { crownActive = true }
        }
        .onChange(of: session.failure) { _, message in
            if let message {
                library.showToast(message)
                dismiss()
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                WatchGameSettings(gameID: gameID, session: session, finish: {
                    showSettings = false
                }, quit: {
                    quitting = true
                    showSettings = false
                    dismiss()
                })
            }
            .tint(nil)
        }
    }

    private func topControls(scale: CGFloat) -> some View {
        // The glass stays 14pt so it clears the status clock. The row is taller so taps land below the plate.
        let visual: CGFloat = 14
        let hit: CGFloat = 32
        return HStack(spacing: 2 * scale) {
            topPlate(width: 40 * scale, visual: visual, hit: hit, shape: Capsule(), mask: WatchPad.select) {
                Capsule()
                    .fill(.white)
                    .frame(width: 8, height: 1.5)
            }
            topPlate(width: 40 * scale, visual: visual, hit: hit, shape: Capsule()) {
                Image(systemName: "gearshape.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 8, height: 8)
                    .foregroundStyle(.white)
            } onPress: { showSettings = true }
            .accessibilityLabel(String(localized: "WatchMenu"))
            topPlate(width: 40 * scale, visual: visual, hit: hit, shape: Capsule(), mask: WatchPad.start) {
                Image(systemName: "plus")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.white)
            }
        }
    }

    /// Visual plate stays short. Touches in the band underneath belong to the button, so the stick starts lower.
    @ViewBuilder
    private func topPlate<S: Shape, Label: View>(
        width: CGFloat,
        visual: CGFloat,
        hit: CGFloat,
        shape: S,
        mask: AresButton? = nil,
        @ViewBuilder label: () -> Label,
        onPress: (() -> Void)? = nil
    ) -> some View {
        let target = Button(action: { onPress?() }) {
            Color.clear
                .frame(width: width, height: hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        ZStack(alignment: .top) {
            if let mask {
                target.simultaneousGesture(holdGesture(mask))
            } else {
                target
            }
            label()
                .frame(width: width, height: visual)
                .modifier(WatchGlassPlate(shape: shape))
                .allowsHitTesting(false)
        }
    }

    private func bottomControls(scale: CGFloat, screen: CGSize, system: String) -> some View {
        let buttons = WatchFaceButton.row(for: system)
        let spacing = 2 * scale
        let count = CGFloat(buttons.count)
        let gaps = spacing * max(count - 1, 0)
        let side = WatchControlMargins.horizontal
        let available = max(0, screen.width - side * 2)
        let fitted = count > 0 ? (available - gaps) / count : 0
        let buttonWidth = min(48 * scale, max(fitted, 0))
        let buttonHeight = 32 * scale
        let fontSize = min(16 * scale, buttonWidth * 0.45)
        return HStack(spacing: spacing) {
            ForEach(buttons) { button in
                holdPlate(width: buttonWidth, height: buttonHeight, shape: Capsule(), mask: button.mask) {
                    if button.title.isEmpty {
                        Color.clear
                    } else {
                        faceLabel(button.title, size: fontSize)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, side)
        .padding(.bottom, WatchControlMargins.bottom(fitting: screen))
    }

    private func faceLabel(_ title: String, size: CGFloat) -> some View {
        Text(title)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.white)
    }

    /// Fixed-size glass plate. A hold mask keeps the button down; a tap action is only for Menu.
    @ViewBuilder
    private func holdPlate<S: Shape, Label: View>(
        width: CGFloat,
        height: CGFloat,
        shape: S,
        mask: AresButton? = nil,
        @ViewBuilder label: () -> Label,
        onPress: (() -> Void)? = nil
    ) -> some View {
        let plate = Button(action: { onPress?() }) {
            label()
                .frame(width: width, height: height)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .modifier(WatchGlassPlate(shape: shape))
        if let mask {
            plate.simultaneousGesture(holdGesture(mask))
        } else {
            plate
        }
    }

    private func holdGesture(_ mask: AresButton) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                if !held.contains(mask) { held.insert(mask) }
            }
            .onEnded { _ in
                held.remove(mask)
            }
    }

    private func appear() {
        guard let game = library.game(gameID) else {
            dismiss()
            return
        }
        WatchSyncClient.shared.setPlaying(gameID)
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        ManicDebugBridge.shared.attach(session, game: gameID, system: game.record.system)
#endif
#if DEBUG
        showGuide = true
#else
        showGuide = !library.sawStickGuide
#endif
        session.setOutputLevel(library.outputLevel)
        session.setMuted(game.volume <= 0)
        session.setFastForward(game.fastForward)
        session.start(rom: library.romURL(for: game),
                      system: WatchPad.system(game.record.system),
                      firmware: library.firmwareDirectory)
        if showGuide { session.setPaused(true) }
        crownActive = !showGuide
    }

    private func leave() {
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        ManicDebugBridge.shared.attach(nil)
#endif
        let gameID = gameID
        session.stopAndSave {
            self.library.notePlayed(gameID)
            WatchSyncClient.shared.clearPlaying()
            WatchSyncClient.shared.uploadSave(for: gameID)
        }
    }

    private func publishButtons() {
        var mask = held.union(stick)
        if crownPulse {
            let name = crownUp ? library.crownUpButton : library.crownDownButton
            mask.insert(WatchPad.button(name))
        }
        session.setButtons(mask)
    }

    private func pulseCrown(up: Bool) {
        crownUp = up
        crownPulse = true
        publishButtons()
        crownRelease += 1
        let release = crownRelease
        // Keep the mapped button down until rotation pauses, so one detent is not cleared by the previous one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard release == crownRelease else { return }
            crownPulse = false
            publishButtons()
        }
    }
}

/// The emulator picture. Only this view observes the frame feed, so 60 frames a second do not
/// re-evaluate the controls, glass and gestures of the whole screen.
private struct WatchFramePicture: View {
    @ObservedObject var feed: WatchFrameFeed
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        if let image = feed.image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .clipped()
        }
    }
}

/// Glass plate at a fixed size. watchOS 26+ uses clear glass; earlier systems keep the dark fill.
private struct WatchGlassPlate<S: Shape>: ViewModifier {
    var shape: S

    func body(content: Content) -> some View {
        if #available(watchOS 26, *) {
            content.glassEffect(Glass.clear.interactive(), in: shape)
        } else {
            content.background(WatchPalette.backgroundSecondaryDark, in: shape)
        }
    }
}

/// Drag moves the direction from the touch origin. A tap that stays inside the dead zone uses the
/// quadrant of the touch: the larger offset from this view's center picks left/right or up/down.
private struct WatchStick: View {
    var changed: (AresButton) -> Void
    @State private var origin: CGPoint?
    private let dead: CGFloat = 16
    private let follow: CGFloat = 48

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if origin == nil { origin = value.startLocation }
                        guard var origin else { return }
                        var delta = CGSize(width: value.location.x - origin.x, height: value.location.y - origin.y)
                        let distance = hypot(delta.width, delta.height)
                        if distance <= dead {
                            changed(zone(at: value.startLocation, in: proxy.size))
                            return
                        }
                        if distance > follow {
                            let scale = (distance - follow) / distance
                            origin.x += delta.width * scale
                            origin.y += delta.height * scale
                            self.origin = origin
                            delta.width -= delta.width * scale
                            delta.height -= delta.height * scale
                        }
                        var mask = AresButton(rawValue: 0)
                        if abs(delta.width) > dead {
                            mask.insert(delta.width > 0 ? WatchPad.right : WatchPad.left)
                        }
                        if abs(delta.height) > dead {
                            mask.insert(delta.height > 0 ? WatchPad.down : WatchPad.up)
                        }
                        changed(mask)
                    }
                    .onEnded { _ in
                        origin = nil
                        changed([])
                    })
        }
    }

    /// Four wedges meeting at the center. The axis with the larger offset wins, so a tap is one direction.
    private func zone(at point: CGPoint, in size: CGSize) -> AresButton {
        guard size.width > 0, size.height > 0 else { return [] }
        let dx = point.x - size.width / 2
        let dy = point.y - size.height / 2
        if abs(dx) >= abs(dy) {
            return dx >= 0 ? WatchPad.right : WatchPad.left
        }
        return dy >= 0 ? WatchPad.down : WatchPad.up
    }
}

/// First-launch hint drawn over the game. The plate is the full-screen ultrathin blur from the design.
private struct WatchStickGuide: View {
    var confirm: () -> Void
    private let designWidth: CGFloat = 187

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / designWidth
            let outer = 140 * scale
            let inner = 52 * scale
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                VStack(spacing: 0) {
                    stickMark(outer: outer, inner: inner, scale: scale)
                        .padding(.top, 16 * scale)
                    Spacer(minLength: 0)
                    okButton(scale: scale)
                        .padding(.bottom, 16 * scale)
                }
            }
        }
        .ignoresSafeArea()
    }

    private func stickMark(outer: CGFloat, inner: CGFloat, scale: CGFloat) -> some View {
        ZStack {
            guideDisc(diameter: outer)
            guideDisc(diameter: inner)
            Text(String(localized: "WatchStickGuide"))
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            directionMark("chevron.up")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 2 * scale)
            directionMark("chevron.down")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 2 * scale)
            directionMark("chevron.left")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.leading, 2 * scale)
            directionMark("chevron.right")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .padding(.trailing, 2 * scale)
        }
        .frame(width: outer, height: outer)
    }

    /// Black 10% glass on watchOS 26+. Earlier systems keep the dark fill.
    @ViewBuilder
    private func guideDisc(diameter: CGFloat) -> some View {
        if #available(watchOS 26, *) {
            Color.clear
                .frame(width: diameter, height: diameter)
                .glassEffect(Glass.regular.tint(.black.opacity(0.1)), in: Circle())
        } else {
            Circle()
                .fill(WatchPalette.backgroundSecondaryDark)
                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                .frame(width: diameter, height: diameter)
        }
    }

    private func directionMark(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15))
            .foregroundStyle(.white)
    }

    @ViewBuilder
    private func okButton(scale: CGFloat) -> some View {
        let shape = Capsule()
        let button = Button(action: confirm) {
            Text(String(localized: "WatchOK"))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 161 * scale, height: 40 * scale)
        }
        .buttonStyle(.plain)
        if #available(watchOS 26, *) {
            button.glassEffect(Glass.clear.interactive(), in: shape)
        } else {
            button.background(WatchPalette.backgroundSecondaryDark, in: shape)
        }
    }
}

struct WatchMenuLabel: View {
    let title: String
    let symbol: String
    var detail: String? = nil
    var tint: Color = .white

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .frame(width: 24, height: 24)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(tint)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
    }
}

private struct WatchGameSettings: View {
    let gameID: String
    @ObservedObject var session: WatchPlaySession
    var finish: () -> Void
    var quit: () -> Void
    @ObservedObject private var library = WatchLibrary.shared

    var body: some View {
        let game = library.game(gameID)
        List {
            Button(action: saveState) {
                WatchMenuLabel(title: String(localized: "WatchSaveState"), symbol: "square.and.arrow.down")
            }
            Button(action: quickLoad) {
                WatchMenuLabel(title: String(localized: "WatchQuickLoad"), symbol: "arrow.down.doc")
            }
            NavigationLink {
                WatchStateList(gameID: gameID, session: session, finish: finish)
            } label: {
                WatchMenuLabel(title: String(localized: "WatchViewStates"), symbol: "doc.text.magnifyingglass")
            }
            Button(action: captureScreenshot) {
                WatchMenuLabel(title: String(localized: "WatchScreenshot"), symbol: "camera")
            }
            if let game {
                Toggle(isOn: Binding(
                    get: { game.volume > 0 },
                    set: { on in
                        library.update(gameID) { $0.volume = on ? 1 : 0 }
                        session.setMuted(!on)
                        finish()
                    }
                )) {
                    WatchMenuLabel(title: String(localized: "WatchVolume"), symbol: "speaker.wave.2")
                }
                .tint(WatchTint.color(library.accentHex))
                volumeRow
                if session.diskSides.count > 1 {
                    Button {
                        session.cycleDiskSide()
                        finish()
                    } label: {
                        WatchMenuLabel(title: String(localized: "WatchDiskSide"),
                                    symbol: "opticaldisc",
                                    detail: session.diskSide)
                    }
                }
                speedRow(game.fastForward)
            }
            Button {
                session.reset()
                finish()
            } label: {
                WatchMenuLabel(title: String(localized: "WatchReload"), symbol: "arrow.clockwise")
            }
            NavigationLink {
                WatchCrownMapping(up: true)
            } label: {
                WatchMenuLabel(title: String(localized: "WatchCrownUpMapping"), symbol: "digitalcrown.horizontal.press")
            }
            NavigationLink {
                WatchCrownMapping(up: false)
            } label: {
                WatchMenuLabel(title: String(localized: "WatchCrownDownMapping"), symbol: "digitalcrown.horizontal.press")
            }
            Button(action: quit) {
                WatchMenuLabel(title: String(localized: "WatchQuit"), symbol: "power", tint: .red)
            }
        }
        .navigationTitle(String(localized: "WatchMenu"))
        .tint(nil)
#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
        .manicDebugPage(3) { debugSettings() }
#endif
    }

    /// One list row: system buttons on the sides, tick marks in the middle.
    private var volumeRow: some View {
        let level = library.outputLevel
        return WatchDial(
            filled: level,
            steps: 5,
            canDecrease: level > 0,
            canIncrease: level < 5,
            downSymbol: "speaker.fill",
            upSymbol: "speaker.wave.2.fill"
        ) {
            library.setOutputLevel(level - 1)
            session.setOutputLevel(library.outputLevel)
        } increase: {
            library.setOutputLevel(level + 1)
            session.setOutputLevel(library.outputLevel)
        }
    }

    /// Same row. Three ticks are 1×, 2× and 3×.
    private func speedRow(_ rate: Int) -> some View {
        let speed = min(max(rate, 1), 3)
        return WatchDial(
            filled: speed,
            steps: 3,
            canDecrease: speed > 1,
            canIncrease: speed < 3,
            downSymbol: "tortoise.fill",
            upSymbol: "hare.fill"
        ) {
            setFastForward(speed - 1)
        } increase: {
            setFastForward(speed + 1)
        }
    }

    private func setFastForward(_ rate: Int) {
        let clamped = min(max(rate, 1), 3)
        library.update(gameID) { $0.fastForward = clamped }
        session.setFastForward(clamped)
    }

    private func captureScreenshot() {
        let jpeg = session.screenshotJPEG()
        finish()
        if let jpeg {
            WatchSyncClient.shared.uploadScreenshot(jpeg, gameId: gameID)
        }
    }

    private func saveState() {
        session.captureState { data in
            guard let data else {
                library.showToast(String(localized: "WatchStateFailed"))
                return
            }
            let thumb = session.screenshotJPEG()
            _ = library.addState(for: gameID, data: data, thumbnail: thumb)
            library.showToast(String(localized: "WatchStateSaved"))
        }
        finish()
    }

    private func quickLoad() {
        guard let latest = library.states(for: gameID).first,
              let data = library.stateData(latest.id, gameId: gameID) else {
            library.showToast(String(localized: "WatchNoState"))
            finish()
            return
        }
        session.loadState(data)
        finish()
    }
}

private struct WatchStateList: View {
    let gameID: String
    @ObservedObject var session: WatchPlaySession
    var finish: () -> Void
    @ObservedObject private var library = WatchLibrary.shared

    var body: some View {
        let items = library.states(for: gameID)
        List {
            if items.isEmpty {
                Text(String(localized: "WatchNoState"))
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                Button {
                    if let data = library.stateData(item.id, gameId: gameID) {
                        session.loadState(data)
                        finish()
                    }
                } label: {
                    HStack {
                        if let data = try? Data(contentsOf: library.stateThumbnail(item.id, gameId: gameID)),
                           let image = UIImage(data: data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 40, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        VStack(alignment: .leading) {
                            Text(item.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.white)
                            Text(item.date, format: .dateTime.year().month().day().hour().minute())
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets {
                    library.deleteState(items[index].id, gameId: gameID)
                }
            }
        }
        .navigationTitle(String(localized: "WatchViewStates"))
    }
}

private struct WatchCrownMapping: View {
    var up: Bool
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var library = WatchLibrary.shared
    private let buttons = ["Up", "Down", "Left", "Right", "A", "B", "L", "R", "Select", "Start"]

    var body: some View {
        let accent = WatchTint.color(library.accentHex)
        let selected = up ? library.crownUpButton : library.crownDownButton
        List {
            ForEach(buttons, id: \.self) { name in
                Button {
                    library.setCrown(up: up, name)
                    dismiss()
                } label: {
                    HStack {
                        Text(name)
                        Spacer()
                        WatchRadioMark(selected: selected == name, accent: accent)
                            .frame(width: 20, height: 20)
                    }
                }
            }
        }
        .navigationTitle(String(localized: up ? "WatchCrownUpMapping" : "WatchCrownDownMapping"))
    }
}

/// System list-row buttons with tick marks between them. Not a separate plate per section.
private struct WatchDial: View {
    var filled: Int
    var steps: Int
    var canDecrease: Bool
    var canIncrease: Bool
    var downSymbol: String
    var upSymbol: String
    var decrease: () -> Void
    var increase: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            symbolButton(downSymbol, action: decrease)
                .disabled(!canDecrease)
            HStack(spacing: 3) {
                ForEach(1...steps, id: \.self) { step in
                    Capsule()
                        .fill(step <= filled ? Color.green : Color.primary.opacity(0.28))
                        .frame(maxWidth: .infinity)
                        .frame(height: 4)
                }
            }
            .padding(.horizontal, 12)
            symbolButton(upSymbol, action: increase)
                .disabled(!canIncrease)
        }
    }

    private func symbolButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .tint(.white)
    }
}

#if MANIC_DEBUG_BRIDGE && (!SIDE_LOAD || MANIC_CHECKLIST) && !targetEnvironment(simulator)
private extension WatchGameScreen {
    func debugGamePage() -> ManicDebugUI.Screen {
        let page = ManicDebugUI.Screen(showGuide ? "guide" : "game")
        page.ready = session.debugReady && !showSettings && !quitting
        if showGuide {
            page.controls.append(.init("guide.done", "OK", "button") { _ in
                library.markGuideSeen()
                showGuide = false
                session.setPaused(false)
                return true
            })
        } else {
            page.image = { session.screenshotJPEG() }
            page.controls.append(.init("game.menu", String(localized: "WatchMenu"), "button") { _ in
                showSettings = true
                return true
            })
        }
        return page
    }
}

private extension WatchGameSettings {
    func debugSettings() -> ManicDebugUI.Screen {
        let page = ManicDebugUI.Screen("gameSettings")
        page.key = { key in
            guard key == "b" else { return false }
            finish()
            return true
        }
        guard let game = library.game(gameID) else { page.ready = false; return page }
        page.controls.append(.init("game.saveState", String(localized: "WatchSaveState"), "button") { _ in
            saveState()
            return true
        })
        page.controls.append(.init("game.quickLoad", String(localized: "WatchQuickLoad"), "button") { _ in
            quickLoad()
            return true
        })
        page.controls.append(.init("game.quit", String(localized: "WatchQuit"), "button") { _ in
            quit()
            return true
        })
        page.controls.append(.init("game.audio", String(localized: "WatchVolume"), "switch",
                                   value: String(game.volume > 0), actions: ["toggle"]) { _ in
            let on = game.volume <= 0
            library.update(gameID) { $0.volume = on ? 1 : 0 }
            session.setMuted(!on)
            finish()
            return true
        })
        page.controls.append(.init("game.volume", "Volume", "slider",
                                   value: String(library.outputLevel), actions: ["slider"]) { step in
            guard let level = Int(step.value ?? ""), (0...5).contains(level) else { return false }
            library.setOutputLevel(level)
            session.setOutputLevel(library.outputLevel)
            return true
        })
        page.controls.append(.init("game.speed", "Speed", "slider",
                                   value: String(game.fastForward), actions: ["slider"]) { step in
            guard let rate = Int(step.value ?? ""), (1...3).contains(rate) else { return false }
            setFastForward(rate)
            return true
        })
        if session.diskSides.count > 1 {
            page.controls.append(.init("game.disk", String(localized: "WatchDiskSide"), "button",
                                       value: session.diskSide) { _ in
                session.cycleDiskSide()
                finish()
                return true
            })
        }
        return page
    }
}
#endif
