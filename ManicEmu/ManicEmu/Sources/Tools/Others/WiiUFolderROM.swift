//  WiiUFolderROM.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//  SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Recognizes install packages and extracted titles without depending on the user's folder names.
enum WiiUFolderROM {
    private typealias Failure = FolderROM.Failure

    static func identify(_ directory: URL, children: [URL]) throws -> FolderROMSource? {
        let grouped = Dictionary(grouping: children, by: { $0.lastPathComponent.lowercased() })
        func item(_ key: String) throws -> URL {
            guard let items = grouped[key], items.count == 1, let url = items.first else { throw Failure.invalid }
            return url
        }

        if grouped["title.tmd"] != nil {
            let tmd = try item("title.tmd")
            let ticket = try item("title.tik")
            let data = try metadata(tmd, limit: 4 * 1024 * 1024)
            guard data.count >= 0xb04, number(data, 0, 4) == 0x10004, data[0x180] == 1,
                  let ticketSize = try ticket.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  ticketSize >= 0x2a4 else { throw Failure.invalid }
            let count = Int(number(data, 0x1de, 2))
            guard count > 0, count <= (data.count - 0xb04) / 0x30 else { throw Failure.invalid }
            var files = ["title.tmd": tmd, "title.tik": ticket]
            if grouped["title.cert"] != nil { files["title.cert"] = try item("title.cert") }
            var indices = Set<UInt64>()
            for i in 0..<count {
                let offset = 0xb04 + i * 0x30
                // FSTDataSourceApp opens lowercase hexadecimal names even on case-sensitive volumes.
                let stem = String(format: "%08x", UInt32(number(data, offset, 4)))
                let name = stem + ".app"
                let url = try item(name)
                let length = number(data, offset + 8, 8)
                guard let actual = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      UInt64(actual) == length, files[name] == nil,
                      indices.insert(number(data, offset + 4, 2)).inserted else { throw Failure.invalid }
                files[name] = url
                if grouped[stem + ".h3"] != nil { files[stem + ".h3"] = try item(stem + ".h3") }
            }
            guard indices.contains(0) else { throw Failure.invalid }
            return try source(directory, id: number(data, 0x18c, 8), version: Int(number(data, 0x1dc, 2)),
                              entry: "title.tmd", files: files)
        }

        // Browser folder pickers omit empty directories. Only add-ons can omit content.
        let folders = grouped["content"] == nil ? ["code", "meta"] : ["code", "content", "meta"]
        guard folders.allSatisfy({ grouped[$0] != nil }) else { return nil }
        var files = [String: URL]()
        for name in folders {
            let root = try item(name)
            guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw Failure.invalid }
            try FolderROMImporter.collectFiles(root, prefix: name, files: &files)
        }
        guard let app = files["code/app.xml"], files["code/cos.xml"] != nil,
              files["meta/meta.xml"] != nil else { throw Failure.invalid }
        let reader = AppXML()
        let parser = XMLParser(data: try metadata(app, limit: 1024 * 1024))
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), let id = UInt64(reader.id, radix: 16),
              let version = UInt16(reader.version, radix: 16) else { throw Failure.invalid }
        if id >> 32 == 0x00050000 {
            guard grouped["content"] != nil, files.keys.contains(where: { $0.hasPrefix("code/") && $0.lowercased().hasSuffix(".rpx") }) else {
                throw Failure.invalid
            }
        }
        return try source(directory, id: id, version: Int(version), entry: "", files: files)
    }

    private static func source(_ directory: URL, id: UInt64, version: Int, entry: String,
                               files: [String: URL]) throws -> FolderROMSource {
        let role: FolderROM.Role
        switch id >> 32 {
        case 0x00050000: role = .base
        case 0x0005000e: role = .update
        case 0x0005000c: role = .dlc
        default: throw Failure.invalid
        }
        let titleID = String(format: "00050000%08x", UInt32(truncatingIfNeeded: id))
        return FolderROMSource(directory: directory, platform: .wiiU, titleID: titleID, role: role, version: version,
                               name: directory.lastPathComponent, entry: entry, files: files)
    }

    private static func number(_ data: Data, _ offset: Int, _ length: Int) -> UInt64 {
        data[offset..<(offset + length)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    private static func metadata(_ url: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit else { throw Failure.invalid }
        return data
    }

    private final class AppXML: NSObject, XMLParserDelegate {
        var id = ""
        var version = ""
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if text.count > 4096 { parser.abortParsing() }
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if elementName == "title_id" { id = value }
            if elementName == "title_version" { version = value }
        }
    }
}
