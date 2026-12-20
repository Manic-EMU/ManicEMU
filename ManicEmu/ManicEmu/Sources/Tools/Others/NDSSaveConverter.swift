//
//  NDSSaveConventer.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/2/10.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation

struct NDSSaveConverter {
    private static let footerSize = 122
    private static let footerText = Data("|<--Snip above here to create a raw sav by excluding this DeSmuME savedata footer:".utf8)
    private static let cookie = Data("|-DESMUME SAVE-|".utf8)

    /// Convert before replacing the destination so a failed import preserves the previous save.
    static func write(from source: URL, to destination: URL, coreIndex: Int) throws {
        var data = try Data(contentsOf: source)
        guard !data.isEmpty, data.count <= UInt32.max else { throw CocoaError(.fileReadCorruptFile) }
        let dsv = data.suffix(cookie.count) == cookie
        if (coreIndex == 0 || coreIndex == 2) && dsv {
            guard data.count > footerSize else { throw CocoaError(.fileReadCorruptFile) }
            let padded = Int(readUInt32LE(data, offset: data.count - 36))
            let raw = data.count - footerSize
            data = data.prefix(padded > 0 && padded <= raw ? padded : raw)
        } else if coreIndex == 1 && !dsv {
            let size = UInt32(data.count)
            data.append(footerText)
            for value in [size, size, 0, addrSizeForSaveSize(size), 0, 0] {
                data.append(contentsOf: writeUInt32LE(value))
            }
            data.append(cookie)
        } else if source == destination {
            return
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
    }

    private static func writeUInt32LE(_ value: UInt32) -> [UInt8] {
        return [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ]
    }
    
    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        return UInt32(data[offset]) |
               (UInt32(data[offset + 1]) << 8) |
               (UInt32(data[offset + 2]) << 16) |
               (UInt32(data[offset + 3]) << 24)
    }
    
    /// Mirrors DeSmuME’s addr_size_for_old_save_size.
    private static func addrSizeForSaveSize(_ size: UInt32) -> UInt32 {
        switch size {
        case 0x200:      // 512B = 4Kbits
            return 1
        case 0x2000,     // 8KB = 64Kbits
             0x8000,     // 32KB = 256Kbits
             0x10000:    // 64KB = 512Kbits
            return 2
        case 0x20000,    // 128KB = 1Mbits
             0x40000,    // 256KB = 2Mbits
             0x80000,    // 512KB = 4Mbits
             0x100000,   // 1MB = 8Mbits
             0x200000,   // 2MB = 16Mbits
             0x800000:   // 8MB = 64Mbits
            return 3
        default:
            if size <= 0x200 {
                return 1
            } else if size <= 0x10000 {
                return 2
            } else {
                return 3
            }
        }
    }
}

