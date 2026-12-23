import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

// MARK: - Models

struct AppItem: Identifiable, Hashable {
    var id: String { path }
    let name: String          // e.g. Xcode
    let path: String          // /Applications/Xcode.app
    let bundleID: String
    var size: Int64 = -1      // -1 = computing
    var migrated: Bool = false
    var linkTarget: String = ""
    var installDate: Double = 0   // creation date, for 最新安装 sort
    var isAppStore: Bool = false  // has _MASReceipt (App Store install)
    var version: String = ""      // CFBundleShortVersionString
    var riskLevel: Int = 0        // 0 normal, 1 caution, 2 not recommended
    var riskReason: String = ""
    var extDiskName: String = ""  // which configured external disk holds it
}

struct DataItem: Identifiable, Hashable {
    var id: String { path }
    let name: String        // folder name
    let path: String        // ~/Library/...
    let kind: String        // Containers / GroupContainers / AppSupport / Caches / Logs /
    // WebKit / HTTPStorages / SavedState
    let appName: String     // matched app, or 未知
    let bundleID: String
    var size: Int64 = -1
    var migrated: Bool = false
    var linkTarget: String = ""
    var appPath: String = ""      // matched app bundle, for icon
    var isSystem: Bool = false    // Apple/system container, hidden by default
    var mtime: Double = 0
    var confidence: String = "unknown"  // confirmed / guessed / unknown
    var matchReason: String = ""
    var isOrphan: Bool = false          // CONFIRMED orphan only (see resolveData)
    var isSuspectedOrphan: Bool = false // maybe orphan, not proven; never mixed with confirmed
    var adviceLevel: Int = 3            // 删除建议: 0 可清 / 1 谨慎 / 2 慎删 / 3 不明
    var adviceText: String = ""         // 这项里面是什么、删了会怎样（知道才写）
    var breakdownText: String = ""      // 内含大头子目录及各自可清与否（算大小时填）
}

struct MigrationRecord: Identifiable, Codable, Hashable {
    var id: String { kind + "|" + sourcePath }
    let kind: String        // 应用 / 数据
    let name: String
    let bundleID: String
    let sourcePath: String
    let targetPath: String
    let date: Double
    var size: Int64 = 0
    var confidence: String? = nil   // pairing confidence when recorded
    var leaveMarker: Bool? = nil    // nil/true = marker file kept; false = record only, no marker
    var dataScope: Bool? = nil      // app record: true = app+data migrated, false = app ONLY
                                    // (repair must NEVER move its data); nil = legacy, infer
                                    // from data records only (none = app-only, safe default)
    var dataPairs: [String]? = nil  // app record: "source\ttarget" per data folder in scope
}

/// One app that updated back onto the internal disk (duplicate copies),
/// waiting to be re-migrated. Shown in the 待处理 tab.
struct UpdatePendingItem: Identifiable, Hashable, Sendable {
    var id: String { sourcePath }
    let name: String
    let bundleID: String
    let sourcePath: String      // internal copy (the update)
    let targetPath: String      // external copy (old version)
    let internalVersion: String
    let externalVersion: String
    var status: String          // pending / running / olderInternal / failed
    var detail: String
    var isRunning: Bool { status == "running" }
}

/// Persisted log of update-duplicate handling (auto or manual).
/// Shown only in 迁移记录 (green 「更新」 badge); 待处理 keeps
/// no history section.
struct UpdateHistoryEntry: Identifiable, Codable, Hashable {
    var id: String
    let date: Double
    let name: String
    let bundleID: String
    let internalVersion: String
    let externalVersion: String
    let status: String          // 已自动迁移 / 已手动迁移 / 处理失败 …
    let detail: String
}

/// Persisted history of completed moves BACK to the internal disk
/// (迁回本机). Kept separate from MigrationRecord on purpose: a
/// MigrationRecord means "currently on the external disk" and repair
/// acts on it, so a restored app/data must NOT stay in records --
/// but the user still wants the restore itself on record in
/// 迁移记录 with a 迁回本机 direction badge.
struct MoveHistoryEntry: Identifiable, Codable, Hashable {
    var id: String
    let date: Double
    let kind: String        // 应用 / 数据
    let name: String        // app display name
    let bundleID: String
    let sourcePath: String  // internal (original) location
    let targetPath: String  // external location it came back from
    let direction: String   // 迁回本机
    var size: Int64 = 0
    var detail: String? = nil  // data folder name when kind == 数据
}

/// One line of the 一键修复 result, grouped by app in the popup:
/// app icon + name as the group header, then what was repaired,
/// green check / orange warning at the end of each line.
struct RepairResultItem: Identifiable, Sendable {
    // Unique per row: appName+text repeats (same repair line for
    // several apps / repeated lines) and collided as ForEach id.
    var id = UUID()
    let appName: String    // "" = not tied to one app （外置盘没接上等）
    let iconPath: String   // app bundle for the icon, "" = generic
    let text: String
    let status: Int        // 0 done, 1 attention, 2 failed
}

/// Marker left with migrated data/app on the external disk.
/// All markers are collected in ONE folder per kind, never scattered:
/// app markers in <extAppFolder>/.papack-markers/, data markers in
/// <extDataFolder>/.papack-markers/. (Legacy scattered locations —
/// beside the .app / inside the data folder — are still read, and are
/// migrated into the marker folder by health check / repair.)
struct PapackMarker: Codable {
    var description: String? = nil
    var bundleID: String
    var appName: String
    var sourcePath: String
    var kind: String        // 应用 / 数据
    var date: Double
    var confidence: String
    var targetPath: String? = nil   // external location (central markers)
    var dataScope: Bool? = nil      // migration scope: true = app+data, false = app only
    var dataPairs: [String]? = nil  // app marker: "source\ttarget" per data folder in scope
}

/// One external-disk configuration: a named disk (e.g. Disk, NAS) with an
/// app folder and a data folder that MUST live on the same volume.
/// Several profiles can be connected at once; migration uses the active
/// one, while already-migrated apps/data always return to the disk in
/// their record/marker, regardless of which profile is active.
struct DiskProfile: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var appFolder: String
    var dataFolder: String
}

/// Read-only volume facts for the disk-info popup / capacity bar.
struct VolumeInfo {
    var name = ""
    var mountPoint = ""
    var format = ""
    var total: Int64 = 0
    var available: Int64? = nil   // nil = 读不到，显示未知，绝不编 0
    var used: Int64? { available.map { max(0, total - $0) } }
    var writable = true
    var isInternal = false
    var isLocal = true
    var isEjectable = false
    var connection = ""   // USB / SMB / NFS / AFP / WebDAV
    var uuid = ""
    var rows: [(String, String)] = []   // extra diskutil facts (SMART etc.)
}


// MARK: - Legacy JSON decoding (size added later)
// Synthesized Decodable ignores property defaults, so records
// written before `size` existed would fail to decode entirely.
// Custom decode uses decodeIfPresent for size (and the optionals);
// encode mirrors the synthesized form. Defined in extensions so
// the memberwise initializers stay available.

extension MigrationRecord {
    private enum CodingKeys: String, CodingKey {
        case kind, name, bundleID, sourcePath, targetPath, date, size
        case confidence, leaveMarker, dataScope, dataPairs
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        sourcePath = try c.decode(String.self, forKey: .sourcePath)
        targetPath = try c.decode(String.self, forKey: .targetPath)
        date = try c.decode(Double.self, forKey: .date)
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        confidence = try c.decodeIfPresent(String.self, forKey: .confidence)
        leaveMarker = try c.decodeIfPresent(Bool.self, forKey: .leaveMarker)
        dataScope = try c.decodeIfPresent(Bool.self, forKey: .dataScope)
        dataPairs = try c.decodeIfPresent([String].self, forKey: .dataPairs)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encode(bundleID, forKey: .bundleID)
        try c.encode(sourcePath, forKey: .sourcePath)
        try c.encode(targetPath, forKey: .targetPath)
        try c.encode(date, forKey: .date)
        try c.encode(size, forKey: .size)
        try c.encodeIfPresent(confidence, forKey: .confidence)
        try c.encodeIfPresent(leaveMarker, forKey: .leaveMarker)
        try c.encodeIfPresent(dataScope, forKey: .dataScope)
        try c.encodeIfPresent(dataPairs, forKey: .dataPairs)
    }
}

extension MoveHistoryEntry {
    private enum CodingKeys: String, CodingKey {
        case id, date, kind, name, bundleID, sourcePath, targetPath
        case direction, size, detail
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        date = try c.decode(Double.self, forKey: .date)
        kind = try c.decode(String.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        sourcePath = try c.decode(String.self, forKey: .sourcePath)
        targetPath = try c.decode(String.self, forKey: .targetPath)
        direction = try c.decode(String.self, forKey: .direction)
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encode(kind, forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encode(bundleID, forKey: .bundleID)
        try c.encode(sourcePath, forKey: .sourcePath)
        try c.encode(targetPath, forKey: .targetPath)
        try c.encode(direction, forKey: .direction)
        try c.encode(size, forKey: .size)
        try c.encodeIfPresent(detail, forKey: .detail)
    }
}
