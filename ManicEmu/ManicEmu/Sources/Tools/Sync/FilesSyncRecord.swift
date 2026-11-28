//
//  FilesSyncRecord.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/9/11.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import Foundation
import RealmSwift
import IceCream
import Device

/// CloudKit-synced intent for one Documents-relative file. The row stays when the
/// file is deleted (`intent == .deleted`); IceCream `isDeleted` is only for pruning.
enum FilesSyncIntentKind: Int, PersistableEnum {
    case present = 0
    case deleted = 1
    case excluded = 2
    
    var debugLabel: String {
        switch self {
        case .present: return "present"
        case .deleted: return "deleted"
        case .excluded: return "excluded"
        }
    }
}

extension FilesSyncRecord: CKRecordConvertible & CKRecordRecoverable {}

/// Intent table of the iCloud Drive era (before 2.1.0). Still synced by IceCream so older
/// devices keep working, but this version only reads it for the legacy Drive bridge.
class FilesSyncRecord: Object, ObjectUpdatable {
    /// SHA-256 of `path` so the CloudKit record name stays ASCII and under 255 characters.
    @Persisted(primaryKey: true) var id: String
    @Persisted var path: String
    @Persisted var generation: Int
    @Persisted var size: Int64 = 0
    @Persisted var intent: FilesSyncIntentKind
    @Persisted var updatedAt: Date
    @Persisted var device: String = Device.version().rawValue
    /// IceCream tombstone for this row. Do not use for file deletion.
    @Persisted var isDeleted: Bool = false
    @Persisted var extras: Data?
    
    static func objectId(forPath path: String) -> String {
        path.sha256()
    }
    
    func getExtra(key: String) -> Any? {
        if let extras {
            return Self.getExtra(extras: extras, key: key)
        }
        return nil
    }
    
    func updateExtra(key: String, value: Any?) {
        if let extras, let data = Self.updateExtra(extras: extras, key: key, value: value) {
            Self.change { realm in
                self.extras = data
            }
        } else if let data = [key: value].jsonData() {
            Self.change { realm in
                self.extras = data
            }
        }
    }
}

struct FilesSyncIntentSnapshot {
    var path: String
    var generation: Int
    var size: Int64
    var intent: FilesSyncIntentKind
    var updatedAt: Date
}

/// Read-only access to the legacy intent table. Nothing in this version writes or prunes it:
/// older devices own it, and CloudKit `ManicFile` records carry the new tombstones.
enum FilesSyncIntentStore {
    static func snapshot(relativePath: String) -> FilesSyncIntentSnapshot? {
        let realm = Database.realm
        let id = FilesSyncRecord.objectId(forPath: relativePath)
        guard let record = realm.object(ofType: FilesSyncRecord.self, forPrimaryKey: id),
              !record.isDeleted else { return nil }
        return snapshot(record)
    }
    
    static func allActive() -> [String: FilesSyncIntentSnapshot] {
        let records = Database.realm.objects(FilesSyncRecord.self).where { !$0.isDeleted }
        var result: [String: FilesSyncIntentSnapshot] = [:]
        result.reserveCapacity(records.count)
        for record in records {
            result[record.path] = snapshot(record)
        }
        return result
    }
    
    private static func snapshot(_ record: FilesSyncRecord) -> FilesSyncIntentSnapshot {
        FilesSyncIntentSnapshot(
            path: record.path,
            generation: record.generation,
            size: record.size,
            intent: record.intent,
            updatedAt: record.updatedAt
        )
    }
}
