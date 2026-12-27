//
//  PS2CheatFile.swift
//  ManicEmu
//
//  Writes enabled PNACH groups into the selected core’s cheats folder and toggles EnableCheats.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
#if !SIMULATOR
import PCSX2
#endif

enum PS2CheatFile {
    struct Group {
        let name: String
        let code: String
    }

    /// Each `[Group]` becomes one cheat. Lines before the first group, including `gametitle=`, are ignored.
    /// A later group with the same name is dropped. PCSX2 keeps the first and does not merge the patch lines.
    static func parse(_ text: String) -> [Group] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var groups: [Group] = []
        var seenNames = Set<String>()
        var name: String?
        var lines: [String] = []

        func flush() {
            guard let name, !name.isEmpty, seenNames.insert(name).inserted else { return }
            let code = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if code.contains("patch=") {
                groups.append(Group(name: name, code: code))
            } else {
                seenNames.remove(name)
            }
        }

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), trimmed.count > 2 {
                flush()
                name = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                lines = [String(trimmed)]
                continue
            }
            if name != nil {
                lines.append(String(rawLine))
            }
        }
        flush()
        return groups
    }

    static func gameCRC(_ game: Game) -> UInt32 {
#if !SIMULATOR
        return PS2EmulatorBridge.backend(armsx2: game.isARMSX2Core).gameCRC(for: game)
#else
        return 0
#endif
    }

    // PCSX2 uses CRC.pnach and SERIAL_CRC.pnach. Custom names carry no identity.
    static func matches(_ url: URL, crc: UInt32) -> Bool {
        let stem = url.deletingPathExtension().lastPathComponent
        let suffix = stem.split(separator: "_").last ?? ""
        guard suffix.count == 8, suffix.allSatisfy({ $0.isHexDigit }),
              let expected = UInt32(suffix, radix: 16) else { return true }
        return crc != 0 && expected == crc
    }

    /// Rewrites `<CRC>.pnach` from enabled cheats and updates the core's cheat switch.
    static func sync(game: Game) {
        guard game.fileExtension.lowercased() != "elf" else { return }
        guard game.isPCSX2Core, !game.isExternalPS2 else { return }
        let enabled = game.gameCheats.filter { !$0.isDeleted && $0.activate }
        let names = Array(enabled.map(\.name))
        let body = enabled.map(\.code).joined(separator: "\n")
#if !SIMULATOR
        let core = PS2EmulatorBridge.backend(armsx2: game.isARMSX2Core)
        let crc = core.gameCRC(for: game)
        // A zero CRC while a VM is running means this is not the booted game, or the ELF is not loaded yet.
        if core.isRunning && crc == 0 {
            return
        }
#else
        let crc: UInt32 = 0
#endif
        if crc != 0 {
            let directory = URL(fileURLWithPath: game.ps2DataDirectory).appendingPathComponent("cheats")
            let fileURL = directory.appendingPathComponent(String(format: "%08X.pnach", crc))
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try body.write(to: fileURL, atomically: true, encoding: .utf8)
            } catch {
                Log.error("[PS2CheatFile] failed to write \(fileURL.lastPathComponent): \(error)")
            }
        }
#if !SIMULATOR
        core.applyCheatsEnabled(!names.isEmpty, names: names)
#endif
    }
}
