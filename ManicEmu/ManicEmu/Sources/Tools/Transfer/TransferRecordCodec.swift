//
//  TransferRecordCodec.swift
//  ManicEmu
//
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import CloudKit
import CoreLocation
import RealmSwift
import IceCream

/// Ships Realm objects between devices as CKRecord fields, using IceCream's own record conversion.
/// No DTOs: whatever IceCream syncs to CloudKit is exactly what goes over the wire.
///
/// Wire format (binary plist): `{ version, records: [{ type, name, fields }] }`.
/// Assets travel separately as files; a field holds `{ "__asset": fileName }`.
/// References hold `{ "__ref": recordName }`.
enum TransferRecordCodec {
    static let formatVersion = 1
    
    /// Types accepted over the wire, in apply order (children before parents so list links resolve).
    static let supportedTypes: [String] = [
        GameCheat.className(),
        GameSaveState.className(),
        ControllerMapping.className(),
        Settings.className(),
        Theme.className(),
        Prefference.className(),
        Game.className()
    ]
    
    private enum Key {
        static let version = "version"
        static let records = "records"
        static let type = "type"
        static let name = "name"
        static let fields = "fields"
        static let asset = "__asset"
        static let reference = "__ref"
    }
    
    enum CodecError: Error {
        case malformed
        case unsupportedVersion
    }
    
    struct Package {
        let data: Data
        /// Local asset files referenced by the records; the sender uploads them first.
        let assetFiles: [URL]
    }
    
    // MARK: Encode
    
    /// - Parameter includeAsset: return false to leave an asset property out; the receiver then keeps its own copy.
    static func encode(_ objects: [Object], includeAsset: (_ object: Object, _ property: String) -> Bool = { _, _ in true }) throws -> Package {
        var records: [[String: Any]] = []
        var assetFiles: [URL] = []
        for object in objects {
            guard let convertible = object as? CKRecordConvertible,
                  supportedTypes.contains(type(of: object).className()) else { continue }
            let record = convertible.record
            var fields: [String: Any] = [:]
            for key in record.allKeys() {
                guard let value = record[key] else { continue }
                if value is CKAsset, !includeAsset(object, key) { continue }
                guard let encoded = encodeValue(value, assetFiles: &assetFiles) else { continue }
                fields[key] = encoded
            }
            // `Data` columns (every table's `extras`, plus Prefference blobs) are read from the row.
            // A CKRecord built for CloudKit can omit them, and the receiver would then keep its old bytes.
            mergeDataFields(from: object, into: &fields)
            records.append([Key.type: record.recordType,
                            Key.name: record.recordID.recordName,
                            Key.fields: fields])
        }
        let root: [String: Any] = [Key.version: formatVersion, Key.records: records]
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        return Package(data: data, assetFiles: assetFiles)
    }
    
    private static func encodeValue(_ value: Any, assetFiles: inout [URL]) -> Any? {
        switch value {
        case let asset as CKAsset:
            guard let url = asset.fileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
            assetFiles.append(url)
            return [Key.asset: url.lastPathComponent]
        case let reference as CKRecord.Reference:
            return [Key.reference: reference.recordID.recordName]
        case let references as [CKRecord.Reference]:
            return references.map { [Key.reference: $0.recordID.recordName] }
        case is CLLocation:
            return nil
        case is String, is NSNumber, is Date, is Data, is [String], is [NSNumber], is [Date], is [Data]:
            return value
        default:
            return nil
        }
    }
    
    // MARK: Decode
    
    /// Apply records into `realm`. Asset files are read from `assetDirectory` and copied into CreamAsset by IceCream.
    /// - Returns: number of objects written.
    @discardableResult
    static func apply(_ data: Data, assetDirectory: URL, realm: Realm) throws -> Int {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let records = root[Key.records] as? [[String: Any]] else {
            throw CodecError.malformed
        }
        guard (root[Key.version] as? Int) == formatVersion else { throw CodecError.unsupportedVersion }
        
        let ordered = records.sorted { lhs, rhs in
            let lhsIndex = supportedTypes.firstIndex(of: lhs[Key.type] as? String ?? "") ?? Int.max
            let rhsIndex = supportedTypes.firstIndex(of: rhs[Key.type] as? String ?? "") ?? Int.max
            return lhsIndex < rhsIndex
        }
        var count = 0
        try realm.write {
            for entry in ordered {
                guard let type = entry[Key.type] as? String,
                      let name = entry[Key.name] as? String,
                      let fields = entry[Key.fields] as? [String: Any],
                      let object = makeObject(type: type, name: name, fields: fields, assetDirectory: assetDirectory, realm: realm) else { continue }
                // A delayed TV write-back must not resurrect a deleted game or revert the host's DLC list.
                var payload = fields
                if let game = object as? Game, game.gameType == .psv {
                    guard let host = realm.object(ofType: Game.self, forPrimaryKey: game.id),
                          !host.isDeleted, host.gameType == .psv, host.psvTitleID == game.psvTitleID else { continue }
                    var merged = fields["extras"] as? Data ?? host.extras ?? Data("{}".utf8)
                    for key in [ExtraKey.psvTitleID, .psvInstallation, .iCloudSyncROM] {
                        merged = Game.updateExtra(extras: merged, key: key.rawValue, value: host.getExtra(key: key.rawValue)) ?? host.extras ?? merged
                    }
                    game.extras = merged
                    payload["extras"] = merged
                }
                if let game = object as? Game, game.isFolderROM {
                    guard let host = realm.object(ofType: Game.self, forPrimaryKey: game.id),
                          !host.isDeleted, host.folderROM != nil, let extras = host.extras else { continue }
                    var merged = fields["extras"] as? Data ?? extras
                    for key in [ExtraKey.folderROM, .iCloudSyncROM, .isExternalWiiU] {
                        merged = Game.updateExtra(extras: merged, key: key.rawValue, value: host.getExtra(key: key.rawValue)) ?? extras
                    }
                    game.extras = merged
                    payload["extras"] = merged
                }
                preserveLocalState(of: object, in: realm)
                ignoreIncomingDeletion(of: object, in: realm)
                realm.add(object, update: .modified)
                // `.modified` leaves an existing Data column alone when the rebuilt value does not compare
                // as changed. Write those columns onto the live row from the payload.
                // CreamAsset has no primary key, so the same update can also drop the link or its file name.
                if let managed = existingObject(matching: object, in: realm) {
                    writeDataFields(payload, to: managed)
                    CreamAssetLinks.bind(from: object, to: managed)
                }
                count += 1
            }
        }
        return count
    }
    
    /// Copy every persisted `Data` column from the live row. Nil stays absent so the receiver does not clear a value the sender never had.
    private static func mergeDataFields(from object: Object, into fields: inout [String: Any]) {
        for property in object.objectSchema.properties where property.type == .data && !property.isArray {
            if let data = object[property.name] as? Data {
                fields[property.name] = data
            } else {
                fields.removeValue(forKey: property.name)
            }
        }
    }
    
    /// Assign payload `Data` columns on the managed row inside the caller's write.
    private static func writeDataFields(_ fields: [String: Any], to object: Object) {
        for property in object.objectSchema.properties where property.type == .data && !property.isArray {
            guard let data = fields[property.name] as? Data else { continue }
            object[property.name] = data
        }
    }
    
    /// The sender only knows part of the receiver's data: keep assets it did not send and list items it has not seen.
    private static func preserveLocalState(of object: Object, in realm: Realm) {
        let existing = existingObject(matching: object, in: realm)
        guard let existing else { return }
        for property in object.objectSchema.properties
        where property.type == .object && !property.isArray && property.objectClassName == CreamAsset.className() {
            if object[property.name] == nil, let current = existing[property.name] {
                object[property.name] = current
            }
        }
        if let game = object as? Game, let existingGame = existing as? Game {
            for state in existingGame.gameSaveStates where !game.gameSaveStates.contains(where: { $0.name == state.name }) {
                game.gameSaveStates.append(state)
            }
            for cheat in existingGame.gameCheats where !game.gameCheats.contains(where: { $0.id == cheat.id }) {
                game.gameCheats.append(cheat)
            }
        }
    }
    
    private static func makeObject(type: String, name: String, fields: [String: Any], assetDirectory: URL, realm: Realm) -> Object? {
        let lists = (GameSaveState.self, GameCheat.self, GameSaveState.self)
        switch type {
        case Game.className():
            return Game.object(from: makeRecord(type: type, name: name, zoneID: Game.zoneID, fields: fields, assetDirectory: assetDirectory),
                               realm: realm, listElementTypes: lists)
        case GameSaveState.className():
            return GameSaveState.object(from: makeRecord(type: type, name: name, zoneID: GameSaveState.zoneID, fields: fields, assetDirectory: assetDirectory),
                                        realm: realm, listElementTypes: lists)
        case GameCheat.className():
            return GameCheat.object(from: makeRecord(type: type, name: name, zoneID: GameCheat.zoneID, fields: fields, assetDirectory: assetDirectory),
                                    realm: realm, listElementTypes: lists)
        case ControllerMapping.className():
            return ControllerMapping.object(from: makeRecord(type: type, name: name, zoneID: ControllerMapping.zoneID, fields: fields, assetDirectory: assetDirectory),
                                            realm: realm, listElementTypes: lists)
        case Settings.className():
            return Settings.object(from: makeRecord(type: type, name: name, zoneID: Settings.zoneID, fields: fields, assetDirectory: assetDirectory),
                                   realm: realm, listElementTypes: lists)
        case Theme.className():
            return Theme.object(from: makeRecord(type: type, name: name, zoneID: Theme.zoneID, fields: fields, assetDirectory: assetDirectory),
                                realm: realm, listElementTypes: lists)
        case Prefference.className():
            return Prefference.object(from: makeRecord(type: type, name: name, zoneID: Prefference.zoneID, fields: fields, assetDirectory: assetDirectory),
                                      realm: realm, listElementTypes: lists)
        default:
            return nil
        }
    }
    
    /// A TV delete must not remove or tombstone the host's row. Keep the host flag, or force false for a new row.
    private static func ignoreIncomingDeletion(of object: Object, in realm: Realm) {
        guard object.objectSchema["isDeleted"] != nil else { return }
        let existingFlag = existingObject(matching: object, in: realm)?.value(forKey: "isDeleted") as? Bool
        object.setValue(existingFlag ?? false, forKey: "isDeleted")
    }
    
    private static func existingObject(matching object: Object, in realm: Realm) -> Object? {
        switch object {
        case let game as Game: return realm.object(ofType: Game.self, forPrimaryKey: game.id)
        case let state as GameSaveState: return realm.object(ofType: GameSaveState.self, forPrimaryKey: state.name)
        case let cheat as GameCheat: return realm.object(ofType: GameCheat.self, forPrimaryKey: cheat.id)
        case let mapping as ControllerMapping: return realm.object(ofType: ControllerMapping.self, forPrimaryKey: mapping.id)
        case let settings as Settings: return realm.object(ofType: Settings.self, forPrimaryKey: settings.name)
        case let theme as Theme: return realm.object(ofType: Theme.self, forPrimaryKey: theme.name)
        case let preference as Prefference: return realm.object(ofType: Prefference.self, forPrimaryKey: preference.name)
        default: return nil
        }
    }
    
    private static func makeRecord(type: String, name: String, zoneID: CKRecordZone.ID, fields: [String: Any], assetDirectory: URL) -> CKRecord {
        let record = CKRecord(recordType: type, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))
        for (key, value) in fields {
            if let decoded = decodeValue(value, zoneID: zoneID, assetDirectory: assetDirectory) {
                record[key] = decoded
            }
        }
        return record
    }
    
    private static func decodeValue(_ value: Any, zoneID: CKRecordZone.ID, assetDirectory: URL) -> CKRecordValue? {
        if let dictionary = value as? [String: String] {
            if let fileName = dictionary[Key.asset] {
                // File names come from the peer; never let them leave the inbox.
                guard !fileName.contains("/"), fileName != "..", fileName != "." else { return nil }
                let url = assetDirectory.appendingPathComponent(fileName)
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return CKAsset(fileURL: url)
            }
            if let recordName = dictionary[Key.reference] {
                return CKRecord.Reference(recordID: CKRecord.ID(recordName: recordName, zoneID: zoneID), action: .none)
            }
            return nil
        }
        if let array = value as? [[String: String]] {
            let references = array.compactMap { $0[Key.reference] }.map {
                CKRecord.Reference(recordID: CKRecord.ID(recordName: $0, zoneID: zoneID), action: .none)
            }
            return references as CKRecordValue
        }
        return value as? CKRecordValue
    }
}

/// CreamAsset links copied between devices. The class has no primary key, so `==` is pointer identity
/// and a Realm update can keep the row while dropping `uniqueFileName`. Callers compare rows with
/// `isSameObject(as:)` and finish a write by pointing every link at the file name from the source.
enum CreamAssetLinks {
    /// File name stored on the asset. An empty name resolves to the CreamAsset directory itself.
    static func fileName(_ asset: CreamAsset?) -> String? {
        guard let asset, !asset.isInvalidated else { return nil }
        let name = asset.filePath.lastPathComponent
        guard !name.isEmpty, !name.contains("/"), !name.contains(":"),
              name != CreamAsset.creamAssetDefaultURL().lastPathComponent else { return nil }
        return name
    }
    
    /// `{primaryKey}_{property}`, the name `CreamAsset.create(objectID:propName:)` writes.
    /// Used when the linked row exists but the copy lost `uniqueFileName`.
    static func conventionalFileName(owner: Object, property: String) -> String? {
        guard let primary = owner.objectSchema.primaryKeyProperty?.name else { return nil }
        let identifier: String
        switch owner[primary] {
        case let string as String where !string.isEmpty:
            identifier = string
        case let number as Int:
            identifier = String(number)
        default:
            return nil
        }
        let name = "\(identifier)_\(property)"
        guard !name.contains("/"), !name.contains(":") else { return nil }
        return name
    }
    
    /// Source file name, or the conventional name when the link exists but the stored name is empty.
    /// A nil link stays nil so this side does not invent an asset the other side does not have.
    static func resolvedFileName(asset: CreamAsset?, owner: Object, property: String) -> String? {
        if let name = fileName(asset) { return name }
        guard asset != nil else { return nil }
        return conventionalFileName(owner: owner, property: property)
    }
    
    /// Point each CreamAsset on `destination` at the file `source` names. Properties `source` leaves empty are unchanged.
    static func bind(from source: Object, to destination: Object) {
        for property in source.objectSchema.properties where isAsset(property) {
            guard let name = resolvedFileName(asset: source[property.name] as? CreamAsset, owner: source, property: property.name) else { continue }
            let current = destination[property.name] as? CreamAsset
            guard fileName(current) != name else { continue }
            destination[property.name] = CreamAsset.reference(fileName: name)
        }
    }
    
    static func isAsset(_ property: Property) -> Bool {
        property.type == .object && !property.isArray && property.objectClassName == CreamAsset.className()
    }
}
