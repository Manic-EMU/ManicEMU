import Foundation

/// A standard raw, little-endian Dreamcast flash card. All mutations work on a copy.
struct VMUImage {
    enum Failure: Error { case damaged, invalidGame, gameExists, full, changed }

    struct Entry {
        let offset: Int
        let name: String
        let title: String
        let isGame: Bool
        let chain: [Int]
    }

    static let byteCount = 256 * 512
    static let firmwareName = "vmu_bios.bin"
    static let ports = ["A1", "A2", "B1", "B2", "C1", "C2", "D1", "D2"]
    private static let root = 255 * 512
    private static let fat = 254 * 512
    private static let end = 0xfffa
    private static let free = 0xfffc

    private(set) var bytes: Data
    private(set) var entries: [Entry] = []
    private var emptySlot: Int?
    private(set) var limit = 200
    var available: Int { (0..<limit).filter { next($0) == Self.free }.count }

    /// The same two ROM revisions recognized by EvmuRom_loadBios.
    static func validFirmware(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 65536,
              let rom = try? Data(contentsOf: url), rom.count == 65536 else { return false }
        var crc = UInt32.max
        for byte in rom {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
        }
        return ~crc == 0xc825003a || ~crc == 0x8e0f867a
    }

    init(_ data: Data) throws {
        bytes = data
        guard data.count == Self.byteCount, data.startIndex == 0,
              data[Self.root..<(Self.root + 16)].allSatisfy({ $0 == 0x55 }),
              data.word(Self.root + 70) == 254, data.word(Self.root + 72) == 1,
              data.word(Self.root + 74) == 253, data.word(Self.root + 76) == 13 else {
            throw Failure.damaged
        }
        limit = data.word(Self.root + 80)
        guard (1...241).contains(limit) else { throw Failure.damaged }
        var used = Set<Int>()
        for block in (241...253).reversed() {
            guard next(block) == (block == 241 ? Self.end : block - 1) else { throw Failure.damaged }
            for i in 0..<16 {
                let offset = block * 512 + i * 32
                let type = data[offset]
                if type == 0 || type == 0xff {
                    if emptySlot == nil { emptySlot = offset }
                    continue
                }
                var index = data.word(offset + 2)
                let count = data.word(offset + 24)
                guard (type == 0x33 || type == 0xcc), (1...limit).contains(count) else { throw Failure.damaged }
                var chain: [Int] = []
                for _ in 0..<count {
                    guard index < limit, used.insert(index).inserted,
                          type != 0xcc || index == chain.count else { throw Failure.damaged }
                    chain.append(index)
                    index = next(index)
                }
                guard index == Self.end else { throw Failure.damaged }
                let name = data.vmuText(offset + 4, 12)
                let header = data.word(offset + 26)
                let title = header < count ? data.vmuText(chain[header] * 512, 16) : ""
                entries.append(Entry(offset: offset, name: name, title: title, isGame: type == 0xcc, chain: chain))
            }
        }
    }

#if os(iOS)
    /// VMS icons start 128 bytes into the header block and may continue in a nonadjacent block.
    func iconRGBA(for entry: Entry) -> Data? {
        let header = bytes.word(entry.offset + 26)
        guard header + 1 < entry.chain.count else { return nil }
        let base = entry.chain[header] * 512
        guard (1...3).contains(bytes.word(base + 64)) else { return nil }
        let palette = (0..<16).map { bytes.word(base + 96 + $0 * 2) }
        let next = entry.chain[header + 1] * 512
        var rgba = Data(capacity: 32 * 32 * 4)
        var visible = false
        for i in 0..<512 {
            let pair = Int(bytes[i < 384 ? base + 128 + i : next + i - 384])
            for index in [pair >> 4, pair & 15] {
                let color = palette[index]
                if color >> 12 != 0 { visible = true }
                for shift in [8, 4, 0, 12] {
                    rgba.append(UInt8((color >> shift) & 15) * 17)
                }
            }
        }
        return visible ? rgba : nil
    }
#endif

    private func next(_ block: Int) -> Int { bytes.word(Self.fat + 2 * block) }

    static func blank() throws -> VMUImage {
        var data = Data(count: byteCount)
        data[root..<(root + 16)] = Data(repeating: 0x55, count: 16)
        data.stamp(root + 48)
        for (i, value) in [255, 0, 255, 254, 1, 253, 13, 5, 200, 31, 0, 128].enumerated() {
            data.put(value, at: root + 64 + i * 2)
        }
        for block in 0..<256 {
            let link = (242...253).contains(block) ? block - 1 : (block >= 241 ? end : free)
            data.put(link, at: fat + block * 2)
        }
        return try VMUImage(data)
    }

    func removing(_ offsets: Set<Int>) throws -> VMUImage {
        var result = bytes
        for entry in entries where offsets.contains(entry.offset) {
            for block in entry.chain { result.put(Self.free, at: Self.fat + 2 * block) }
            result[entry.offset..<(entry.offset + 32)] = Data(count: 32)
        }
        return try VMUImage(result)
    }

    /// GAME starts at block zero. Move only obstructing DATA blocks and patch their chains.
    func installing(_ payload: Data, name: String, directory: Data? = nil) throws -> VMUImage {
        guard !entries.contains(where: { $0.isGame }) else { throw Failure.gameExists }
        guard payload.startIndex == 0, payload.count >= 640, payload.count <= 65536, payload.prefix(512).contains(where: { $0 != 0 }),
              payload.word(582) == 0, payload[588..<608].allSatisfy({ $0 == 0 }),
              !payload.vmuText(512, 48).isEmpty else { throw Failure.invalidGame }
        let icons = payload.word(576), art = payload.word(580)
        guard icons <= 3, art <= 3, icons < 2 || payload.word(578) > 0,
              payload.count >= 640 + icons * 512 + [0, 8064, 4544, 2048][art] else { throw Failure.invalidGame }
        let count = (payload.count + 511) / 512
        let maximum = bytes.word(Self.root + 86)
        guard let slot = emptySlot, count <= available, count <= limit, maximum == 0 || count <= maximum else {
            throw Failure.full
        }
        var result = bytes
        var targets = (count..<limit).filter { next($0) == Self.free }
        var occupied = Set((0..<count).filter { next($0) != Self.free })
        for entry in entries where entry.chain.contains(where: { $0 < count }) {
            var chain = entry.chain
            for (i, old) in entry.chain.enumerated() where old < count {
                guard let new = targets.popLast() else { throw Failure.full }
                result[(new * 512)..<((new + 1) * 512)] = bytes[(old * 512)..<((old + 1) * 512)]
                chain[i] = new
                occupied.remove(old)
            }
            result.link(chain, at: entry.offset)
        }
        guard occupied.isEmpty else { throw Failure.damaged }
        result[0..<(count * 512)] = payload + Data(count: count * 512 - payload.count)
        if let directory {
            guard directory.startIndex == 0, directory.count == 32, directory[0] == 0xcc, directory.word(24) == count,
                  directory.word(26) == 1 else { throw Failure.invalidGame }
            result[slot..<(slot + 32)] = directory
        } else {
            result[slot..<(slot + 32)] = Data(count: 32)
            result[slot] = 0xcc
            let raw = Array(name.uppercased().utf8.prefix(12)).map { (33...126).contains($0) ? $0 : 95 }
            result[(slot + 4)..<(slot + 4 + raw.count)] = Data(raw)
            result.stamp(slot + 16)
        }
        result.put(count, at: slot + 24)
        result.put(1, at: slot + 26)
        result.link(Array(0..<count), at: slot)
        return try VMUImage(result)
    }
}

private extension Data {
    func word(_ at: Int) -> Int { Int(self[at]) | Int(self[at + 1]) << 8 }

    mutating func put(_ word: Int, at: Int) {
        self[at] = UInt8(truncatingIfNeeded: word)
        self[at + 1] = UInt8(truncatingIfNeeded: word >> 8)
    }

    mutating func link(_ blocks: [Int], at offset: Int) {
        put(blocks[0], at: offset + 2)
        for (i, block) in blocks.enumerated() {
            put(i + 1 < blocks.count ? blocks[i + 1] : 0xfffa, at: 254 * 512 + 2 * block)
        }
    }

    func vmuText(_ start: Int, _ length: Int) -> String {
        let raw = self[start..<(start + length)].prefix { $0 != 0 }
        return (String(data: raw, encoding: .shiftJIS) ?? String(decoding: raw, as: UTF8.self))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    }

    mutating func stamp(_ at: Int) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: Date())
        let year = parts.year ?? 2000
        let values = [year / 100, year % 100, parts.month ?? 1, parts.day ?? 1,
                      parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0, ((parts.weekday ?? 1) + 5) % 7]
        for (i, value) in values.enumerated() { self[at+i] = UInt8(value / 10 * 16 + value % 10) }
    }
}
