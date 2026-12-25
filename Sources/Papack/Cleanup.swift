import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

// MARK: - 一键清理 (own implementation; category ideas only, no
// third-party code). Whitelist scan of known junk locations, every
// item listed with path+size; tier alone decides pre-ticking
// (tier 0/1 ticked, tier 2 manual: 慎删/用户文件/大文件/重复/
// 近7天构建/空容器壳/应用临时与更新残留) plus read-only hints.
// Removal is PERMANENT (never Trash, no undo, space freed at once). Items the
// user cannot delete (e.g. root-owned app in Trash) are manual-tick
// only and excluded from the expected-free total; ticking one by
// hand pops ONE admin prompt to finish it, never by default.
// Items already in the Trash are the one exception -- emptying
// them is permanent, so the confirmation dialog says so
// explicitly; the badge itself is plain 可清 (user's call).
// Account/sync/login-related items are never listed and never
// deleted by cleanup (already-trashed items excepted: the user
// already discarded those).

struct CleanupItem: Identifiable {
    var id: String { path }
    var category: String
    var name: String
    var path: String
    var size: Int64
    var level: Int          // 0 可清 / 1 谨慎 / 2 慎删
    var note: String
    var permanent: Bool = false   // already in Trash: removal is final
    var tier: Int = 0       // 唯一勾选开关：0/1 默认勾选 / 2 须手动勾（慎删/用户文件/大文件/重复/近7天构建/空容器壳）
    var scanMtime: Date? = nil    // 扫描时 mtime，删除前 TOCTOU 复核（普通文件严格比对）
    var emptyContainerShell: Bool = false  // 空容器壳：删除前复验仍空（无真实文件、无符号链接）
    var reason: String = "" // 为何入选 / 为何不预选
    var sizeKnown: Bool = true
    var readOnly: Bool = false       // iCloud 只读提示，永不勾、永不删
    var verifyPath: String = ""      // 删除前复验：保留件/最新版须仍在
    var verifyHash: String = ""      // 删除前复验：重复文件 SHA256
    var needsAdmin: Bool = false     // 属主非本人/不可写：默认不勾，手动勾才弹管理员密码
    /// 勾选只看 tier：tier 0/1 默认勾，tier 2（慎删/下载与桌面
    /// 用户文件/大文件/重复/近7天构建/空容器壳）与只读提示须
    /// 手动。运行中应用的
    /// 缓存也勾也清（直接删除，应用自动重建），不再跳过——
    /// 跳过曾让 69 项 4.6GB 缓存默认不勾，总量少一大截。
    var preselected: Bool { tier <= 1 && !readOnly }
    var sizeLabel: String { sizeKnown ? FS.fmtSize(size) : "大小未知" }
}

enum CleanupScanner {
    /// 账号同步登录相关：名字/路径带这些字样的一律不列不删
    /// (CloudKit/iCloud/accountsd/auth/token/cookie/session…).
    /// Err on the side of excluding: missing a cache is fine,
    /// dropping someone's login/sync state is not.
    static func isAccountSyncLogin(_ path: String, name: String = "") -> Bool {
        let hay = (path + " " + name).lowercased()
        let keys = ["account", "sync", "login", "signin", "sign-in",
                    "auth", "token", "credential", "keychain",
                    "icloud", "cloud", "identity", "session",
                    "cookie", "password", "passwd", "secret",
                    "账号", "账户", "同步", "登录", "凭据",
                    "钥匙串", "身份", "密码"]
        return keys.contains { hay.contains($0) }
    }
    /// 聊天记录绝不列不删；显式缓存目录（Cache/Caches 等整段名）
    /// 是唯一例外，拿不准不列。
    static func isChatData(_ path: String, name: String = "") -> Bool {
        let hay = (path + " " + name).lowercased()
        let keys = ["聊天记录", "chat history", "chathistory", "chatdata",
                    "msgstore", "messages.db", "chat.db", "wa.db",
                    "message history", "对话记录"]
        guard keys.contains(where: { hay.contains($0) }) else { return false }
        let comps = path.lowercased().split(separator: "/").map(String.init)
        let cacheSegs: Set<String> = ["cache", "caches", "gpucache",
            "code cache", "media cache", "cacheddata"]
        return !comps.contains(where: { cacheSegs.contains($0) })
    }
    /// Trash item whose top name looks harmless but whose inner
    /// entries hold chat/Cookie/login data (whole app folder
    /// trashed). Bounded scan: depth 6, 5000 entries; hitting the
    /// bound unscanned counts as sensitive (慎删, manual tick),
    /// never silently default-ticked for permanent deletion.
    /// Already in Trash, so listed as tier 2 like top-level hits,
    /// not hidden: user discarded it, but must tick knowingly.
    static func trashInnerSensitive(_ path: String) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir),
              isDir.boolValue,
              let en = fm.enumerator(atPath: path) else { return false }
        var seen = 0
        for case let rel as String in en {
            seen += 1
            if seen > 5000 { return true }
            if rel.split(separator: "/").count > 6 {
                en.skipDescendants(); continue
            }
            if isChatData(rel) || isAccountSyncLogin(rel) { return true }
        }
        return false
    }
    /// 普通权限删不掉：属主不是本人，或本人对该项/父目录无写
    /// 权限（如废纸篓里 root 属主的 App Store 应用）。这类项
    /// 默认不勾、不计入预计释放，手动勾选时才弹管理员密码
    /// 一次删完，避免清完重扫又出现、重复清理。
    static func needsAdminToRemove(_ path: String) -> Bool {
        let fm = FileManager.default
        if FS.isSymlink(path) { return false }
        let parent = (path as NSString).deletingLastPathComponent
        if !fm.isWritableFile(atPath: parent) { return true }
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let owner = attrs[.ownerAccountID] as? NSNumber
        else { return false }
        if owner.uint32Value != getuid() { return true }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &isDir),
           isDir.boolValue, !fm.isWritableFile(atPath: path) {
            return true
        }
        return false
    }
    /// 空容器壳判定（扫描与删除前复验共用）：目录本体不是链接，
    /// 内部除 .DS_Store 与容器元数据 plist 外没有任何真实文件，
    /// 且没有任何符号链接子项——内部有链接的是已迁移数据骨架
    /// （链接指向外置盘上的真实数据），绝不算空壳。枚举失败
    /// （读不了）保守判非空。
    static func isEmptyContainerShell(_ path: String) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir),
              isDir.boolValue, !FS.isSymlink(path),
              let en = fm.enumerator(atPath: path) else { return false }
        for case let rel as String in en {
            let full = path + "/" + rel
            if FS.isSymlink(full) { return false }
            let name = (rel as NSString).lastPathComponent
            if name == ".DS_Store"
                || name == ".com.apple.containermanagerd.metadata.plist" {
                continue
            }
            var d: ObjCBool = false
            // Anything that is not a plain directory (regular file,
            // fifo, socket, vanished-but-listed entry) is real
            // content: not an empty shell.
            guard fm.fileExists(atPath: full, isDirectory: &d) else {
                return false
            }
            if !d.boolValue { return false }
            // A directory we cannot READ must be treated as real
            // content, never as empty shell: the enumerator yields
            // the entry itself but does not descend, so its inner
            // files are invisible here. Judging it "empty" sent
            // unreadable containers full of real data to rm -rf.
            if (try? fm.contentsOfDirectory(atPath: full)) == nil {
                return false
            }
            // A readable directory is shell structure; keep walking.
        }
        return true
    }
    /// TOCTOU 复核（纯函数）：扫描后文件变了就拒绝删除，宁可
    /// 让用户重新扫描，也不删扫描时没见过的内容。
    /// - 普通文件/链接：size 与 mtime 都严格比对；
    /// - 目录：mtime 随子项增删而变、不可靠，只比对递归
    ///   allocated size（新文件进来大小必变；零字节文件与空
    ///   目录增删测不出，属已知局限，空容器壳另有仍空复验）；
    /// - 扫描时大小未知 / 现在测不出 / 普通文件无扫描 mtime
    ///   记录：拿不准，保守拒绝。
    /// 返回 nil 表示可删，否则是拒绝说明。
    static func changeSinceScan(isDirectory: Bool, isSymlink: Bool,
                                sizeKnown: Bool, scanSize: Int64,
                                currentSize: Int64?,
                                scanMtime: Date?,
                                currentMtime: Date?) -> String? {
        if !isSymlink {
            guard sizeKnown else {
                return "扫描时大小未知，无法复核是否变化，未动；请重新扫描"
            }
            guard let currentSize, currentSize >= 0 else {
                return "现在测不出大小，无法复核是否变化，未动；请重新扫描"
            }
            guard currentSize == scanSize else {
                return "扫描后大小已变化（\(FS.fmtSize(scanSize)) → \(FS.fmtSize(currentSize))），可能有新内容，未动；请重新扫描确认"
            }
        }
        if !isDirectory {
            guard let scanMtime else {
                return "无扫描时间记录，无法复核是否变化，未动；请重新扫描"
            }
            guard let currentMtime else {
                return "现在读不到修改时间，无法复核是否变化，未动；请重新扫描"
            }
            guard abs(currentMtime.timeIntervalSince(scanMtime)) <= 0.01
            else {
                return "扫描后修改时间已变化，文件可能被改过，未动；请重新扫描确认"
            }
        }
        return nil
    }
    static let whitelistKey = "cleanupWhitelist"
    static func whitelist() -> [String] {
        UserDefaults.standard.stringArray(forKey: whitelistKey) ?? []
    }
    static func setWhitelist(_ list: [String]) {
        UserDefaults.standard.set(list, forKey: whitelistKey)
    }
    static func isWhitelisted(_ path: String, in list: [String]) -> Bool {
        list.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
    static let categoryOrder = ["应用残留数据", "浏览器缓存", "应用专项缓存",
                                "外置盘缓存",
                                "旧版本与过时扩展", "孤儿服务与空壳",
                                "设备备份与固件", "云盘与Office", "虚拟化缓存",
                                "AI与开发深水", "开发者缓存", "系统/应用缓存",
                                "日志", "临时文件", "安装包", "大文件",
                                "重复文件", "失效别名与插件", "Finder元数据",
                                "废纸篓", "构建产物", "iCloud本机副本"]
    static func categoryIcon(_ c: String) -> String {
        switch c {
        case "应用残留数据": return "person.crop.circle.badge.xmark"
        case "浏览器缓存": return "globe"
        case "应用专项缓存": return "app.badge"
        case "外置盘缓存": return "externaldrive.badge.plus"
        case "开发者缓存": return "hammer"
        case "系统/应用缓存": return "internaldrive"
        case "日志": return "doc.text"
        case "临时文件": return "clock"
        case "安装包": return "shippingbox"
        case "废纸篓": return "trash"
        case "旧版本与过时扩展": return "clock.arrow.circlepath"
        case "孤儿服务与空壳": return "gearshape.badge.xmark"
        case "云盘与Office": return "cloud"
        case "虚拟化缓存": return "cube.transparent"
        case "AI与开发深水": return "cpu"
        case "Finder元数据": return "doc.badge.gearshape"
        case "构建产物": return "shippingbox.and.arrow.backward"
        case "设备备份与固件": return "iphone"
        case "大文件": return "doc.badge.ellipsis"
        case "重复文件": return "doc.on.doc"
        case "失效别名与插件": return "link.badge.plus"
        case "iCloud本机副本": return "icloud"
        case "可选操作": return "slider.horizontal.3"
        default: return "sparkles"
        }
    }
    static func categoryNote(_ c: String) -> String {
        switch c {
        case "应用残留数据": return "确证孤儿（应用已不存在）默认勾；含登录/Cookie/聊天整容器与网页/网站存储慎删须手动勾"
        case "浏览器缓存": return "各浏览器网页/代码/GPU 缓存，不碰历史、书签、登录"
        case "应用专项缓存": return "聊天、音乐、编辑器等应用自己的缓存目录"
        case "外置盘缓存": return "已添加外置盘的应用/数据路径里的缓存、日志、临时文件与旧版本；主数据、登录与聊天不碰"
        case "开发者缓存": return "Xcode、包管理器、模拟器等可重建缓存"
        case "系统/应用缓存": return "系统与应用缓存、网页存储缓存、窗口状态"
        case "日志": return "应用日志与崩溃报告"
        case "临时文件": return "临时文件默认勾；下载/桌面未下载完残留是用户文件，须手动勾"
        case "安装包": return "下载/桌面上的安装包与压缩包是用户文件，须手动勾确认"
        case "废纸篓": return "已在废纸篓，清理后彻底删除、不可恢复"
        case "旧版本与过时扩展": return "浏览器/工具旧版本与编辑器过时扩展，保留最新版"
        case "孤儿服务与空壳": return "孤儿启动服务确证残留默认勾；空容器壳可能是已迁移骨架，须手动勾"
        case "云盘与Office": return "云盘与 Office 缓存/日志，不碰同步文件与账号"
        case "虚拟化缓存": return "虚拟机工具缓存/日志默认勾（可重新下载），不碰虚拟机磁盘"
        case "AI与开发深水": return "AI 工具缓存默认勾；模型与工作树慎删须手动勾"
        case "Finder元数据": return ".DS_Store 文件夹视图记录，删后自动重建"
        case "构建产物": return "项目构建产物超过 7 天未动默认勾；近 7 天用过的须手动勾"
        case "设备备份与固件": return "固件包默认勾；iOS 备份慎删须手动勾"
        case "大文件": return "下载/桌面/文稿里的大文件，须手动勾"
        case "重复文件": return "内容完全相同（SHA256 一致）的多余副本，须手动勾"
        case "失效别名与插件": return "指向已删文件的别名、过时插件与空收据"
        case "iCloud本机副本": return "只读提示：请在访达里移除下载，这里不删"
        case "可选操作": return "默认不选，手动勾才执行，每项写明问题"
        default: return ""
        }
    }

    /// 应用残留并入一键清理时的分级：确证孤儿（应用已不存在）
    /// 默认勾选，包括整沙盒/共享容器与整应用主数据；例外是整
    /// 网页存储 (WebKit)、整网站存储 (HTTPStorages，含 Cookie)、
    /// 内部含登录/Cookie/聊天数据的整项、近 7 天有活动、非确证
    /// 孤儿与需管理员权限的，一律慎删 (level 2 / tier 2) 须手动勾。
    static func orphanItem(_ d: DataItem, size: Int64) -> CleanupItem {
        // PAPA rule: confirmed orphan (app gone, exact identity,
        // no app found, not recently active -- refineOrphans already
        // downgrades <=7d activity to suspected, excluded upstream)
        // is default-ticked, deletable blind. Red line stays: whole
        // cookie/site-storage (HTTPStorages/WebKit) and any item
        // whose inner entries hold account/login/cookie/chat data
        // stay manual-tick 慎删. Suspected/unknown never reach here.
        let recent = d.mtime > 0
            && Date().timeIntervalSince1970 - d.mtime <= 7 * 86400
        let admin = needsAdminToRemove(d.path)
        let manual = !d.isOrphan || recent || admin
            || d.kind == "HTTPStorages" || d.kind == "WebKit"
            || trashInnerSensitive(d.path)
        let kindLabel: String
        switch d.kind {
        case "Containers": kindLabel = "整沙盒容器"
        case "GroupContainers": kindLabel = "整共享容器"
        case "AppSupport": kindLabel = "整应用主数据"
        case "WebKit": kindLabel = "整网页存储"
        case "HTTPStorages": kindLabel = "整网站存储/Cookie"
        case "Caches": kindLabel = "残留缓存"
        case "Logs": kindLabel = "残留日志"
        case "SavedState": kindLabel = "残留窗口状态"
        default: kindLabel = "残留数据"
        }
        let advice = d.adviceText.isEmpty ? "" : "；\(d.adviceText)"
        return CleanupItem(
            category: "应用残留数据",
            name: d.appName == d.name ? d.name : "\(d.appName) · \(d.name)",
            path: d.path, size: size,
            level: manual ? 2 : 0,
            note: manual
                ? "应用残留数据（\(kindLabel)）：应用已不存在，\(d.matchReason)\(advice)；整项可能含登录/配置/文件，慎删须手动勾，直接彻底删除、不可恢复"
                : "应用残留数据（\(kindLabel)）：应用已不存在，\(d.matchReason)\(advice)；直接彻底删除、不可恢复",
            tier: manual ? 2 : 0,
            // d.mtime is latest INNER activity, not the top path's
            // mtime: capture the top path itself for TOCTOU.
            scanMtime: (try? FileManager.default.attributesOfItem(
                atPath: d.path))?[.modificationDate] as? Date,
            reason: admin
                ? "需管理员权限，默认不勾；手动勾选时弹密码一次删完"
                : !d.isOrphan
                ? "非确证孤儿，慎删默认不勾，须手动勾"
                : recent
                ? "确证孤儿但近 7 天有活动，慎删默认不勾，须手动勾"
                : manual
                ? "确证孤儿，但含登录/Cookie/聊天或网页/网站存储，慎删默认不勾，须手动勾"
                : "确证孤儿（\(d.matchReason)），默认勾选",
            needsAdmin: admin)
    }

    /// Merge orphan residual items into a cleanup scan: whitelist and
    /// overlap with an already-listed item (either direction) win, so
    /// nothing is ever listed (or counted) twice.
    static func mergingOrphans(_ items: [CleanupItem],
                               _ orphans: [CleanupItem]) -> [CleanupItem] {
        var out = items
        for o in orphans where !isWhitelisted(o.path, in: whitelist())
            && !out.contains(where: { !$0.readOnly && (
                $0.path == o.path || o.path.hasPrefix($0.path + "/")
                || $0.path.hasPrefix(o.path + "/")) }) {
            out.append(o)
        }
        return out
    }

    static func sortedByCategory(_ items: [CleanupItem]) -> [CleanupItem] {
        items.sorted {
            let a = categoryOrder.firstIndex(of: $0.category) ?? 99
            let b = categoryOrder.firstIndex(of: $1.category) ?? 99
            return a != b ? a < b : $0.size > $1.size
        }
    }

    /// 删除层复验外置盘缓存：只认明确的缓存/日志/临时目录名、
    /// .DS_Store、框架旧版本，拿不准一律拒绝。
    static func isExternalCleanupPath(_ path: String) -> Bool {
        let comps = path.split(separator: "/").map(String.init)
        guard path.hasPrefix("/Volumes/"), comps.count >= 4 else { return false }
        let last = (comps.last ?? "").lowercased()
        let cacheNames: Set<String> = ["cache", "caches", "gpucache",
            "code cache", "cacheddata", "cachestorage", "media cache",
            "logs", "log", "tmp", "temp", "crashpad", "sentry",
            "telemetry", "updates", "staging", ".ds_store"]
        if cacheNames.contains(last) { return true }
        if [".log", ".tmp", ".part", ".crdownload"].contains(where: { last.hasSuffix($0) }) {
            return true
        }
        // 框架旧版本：.../Contents/Frameworks/X.framework/Versions/<旧版>
        return comps.count >= 3 && comps[comps.count - 2] == "Versions"
            && last != "current"
    }

    static func scan(includeBuild: Bool,
                     home: String = NSHomeDirectory(),
                     whitelistOverride: [String]? = nil,
                     externalProfiles: [DiskProfile] = []) -> [CleanupItem] {
        let fm = FileManager.default
        var items: [CleanupItem] = []
        let white = whitelistOverride ?? whitelist()
        func protected(_ path: String, readOnly: Bool = false,
                       allowBrokenLink: Bool = false) -> Bool {
            // 只读提示永不删除（remove 先拒）。
            if readOnly { return false }
            // 账号同步登录相关不列不删 (already in Trash excepted).
            let inTrash = path.hasPrefix(home + "/.Trash/")
                || path.contains("/.Trashes/")
            // Known cloud-drive cache/log spots only: the word "cloud"
            // in their path must not hide them, but synced files and
            // account state beside them stay unlisted.
            let cloudCache = (path.contains("/Library/CloudStorage/")
                    && (path.contains("/.cache") || path.contains("/Cache")
                        || path.contains("/logs") || path.contains("/Logs")))
                || path.contains("/.dropbox/cache")
                || (path.contains("/DriveFS/")
                    && (path.contains("cache") || path.contains("Cache")))
            // iOS device backups live under MobileSync/Backup: the
            // word "sync" in MobileSync must not hide them. They are
            // listed as 慎删 tier 2 (manual tick) below, never
            // pre-ticked.
            let deviceBackup = path == home + "/Library/Application Support/MobileSync/Backup"
                || path.hasPrefix(home + "/Library/Application Support/MobileSync/Backup/")
            if isChatData(path), !inTrash { return true }
            if isAccountSyncLogin(path), !inTrash, !cloudCache,
               !deviceBackup, !readOnly { return true }
            if FS.isSymlink(path), !allowBrokenLink { return true }   // migrated data link: never
            if FS.isDangerousRemovalPath(path) { return true }
            let banned = ["/Library/Keychains", "/Library/Preferences",
                          "/Library/Mail", "/Library/Messages",
                          "/Library/Mobile Documents",
                          "/Library/Application Support/Papack",
                          "/Library/Containers", "/Library/Group Containers"]
            // Sandbox container caches/tmp are safe; container data is not.
            // Same for the other explicitly whitelisted cache spots
            // below: the broad banned prefixes (Group Containers,
            // Messages, Containers) must not silently kill them --
            // before this, shared-container caches, Messages
            // sticker/preview caches and Mail Downloads were scanned
            // in code but never listed.
            let whitelistedCache =
                (path.contains("/Library/Containers/")
                    && (path.contains("/Data/Library/Caches")
                        || path.contains("/Data/tmp")
                        || path.contains("/Data/Library/Mail Downloads/")))
                || (path.contains("/Library/Group Containers/")
                    && path.contains("/Library/Caches/"))
                || path.contains("/Library/Messages/StickerCache/")
                || path.contains("/Library/Messages/Caches/")
                || (path.hasPrefix(home + "/Library/Containers/")
                    && !path.dropFirst((home + "/Library/Containers/").count)
                        .contains("/"))
            // Segment-boundary match: a sibling folder whose name merely
            // starts with a banned name (e.g. PapackMole11Fake next to
            // Papack, or PreferencesX) must not be hidden by it.
            if !whitelistedCache, !readOnly,
               banned.contains(where: { path.contains($0 + "/") || path.hasSuffix($0) }) { return true }
            return false
        }
        func add(_ category: String, _ name: String, _ path: String,
                 _ level: Int, _ note: String,
                 permanent: Bool = false, minSize: Int64 = 10 * 1024,
                 tier: Int? = nil,
                 reason: String = "", readOnly: Bool = false,
                 emptyContainerShell: Bool = false,
                 verifyPath: String = "", verifyHash: String = "",
                 sizeOverride: Int64? = nil, sizeKnownOverride: Bool? = nil,
                 allowBrokenLink: Bool = false) {
            guard fm.fileExists(atPath: path)
                    || (allowBrokenLink && FS.isSymlink(path)),
                  !protected(path, readOnly: readOnly,
                             allowBrokenLink: allowBrokenLink) else { return }
            if !readOnly, isWhitelisted(path, in: white) { return }
            // Already-trashed items (home or external volume) are
            // listable, but chat/cookie/login ones are forced to
            // tier 2 below instead of being pre-ticked.
            let inTrash = permanent
                && (path.hasPrefix(home + "/.Trash/")
                    || path.contains("/.Trashes/"))
            if isChatData(path, name: name), !inTrash { return }
            // Specific entries win: never list a parent and its child
            // (double-counts size, second removal would fail).
            // Read-only inventory rows claim nothing and block nothing.
            if !readOnly {
                for e in items where !e.readOnly && (e.path == path
                    || path.hasPrefix(e.path + "/")
                    || e.path.hasPrefix(path + "/")) { return }
            } else if items.contains(where: { $0.readOnly && $0.path == path }) {
                return
            }
            let size = sizeOverride ?? FS.allocatedSize(path)
            var known = sizeKnownOverride ?? true
            if size < 0 { known = false }
            // Unreadable dir sizing as 0 is unknown, never shown as 0.
            if known, size == 0, minSize == 0 {
                var d: ObjCBool = false
                if fm.fileExists(atPath: path, isDirectory: &d), d.boolValue,
                   (try? fm.contentsOfDirectory(atPath: path)) == nil {
                    known = false
                }
            }
            guard known ? size >= minSize : minSize == 0 else { return }
            // Tier is the ONLY pre-tick switch: explicit tier wins,
            // else tier = level. 可清(0)/谨慎(1) 默认勾，慎删(2)
            // 与显式 tier 2（用户文件等）须手动勾。
            var t = tier ?? min(level, 2)
            // 废纸篓顶层聊天/Cookie/登录相关：用户丢弃的可能是
            // 整个应用文件夹，未必意识到里面有聊天库/Cookie。
            // 一律慎删 tier 2、默认不勾，须手动勾才彻底删除。
            let trashSensitive = permanent
                && (isChatData(path, name: name)
                    || isAccountSyncLogin(path, name: name)
                    || trashInnerSensitive(path))
            if trashSensitive { t = 2 }
            if readOnly { t = 2 }
            let admin = !readOnly && needsAdminToRemove(path)
            if admin { t = 2 }
            let why = admin
                ? "需管理员权限，默认不勾；手动勾选时弹密码一次删完"
                : trashSensitive
                ? "已在废纸篓，但含聊天/Cookie/登录相关，慎删须手动勾；彻底删除、不可恢复"
                : permanent ? "已在废纸篓，默认勾选；彻底删除、不可恢复"
                : !reason.isEmpty ? reason
                : readOnly ? "只读提示，不预选、不删除"
                : t <= 1 ? "已知可重建/已确证残留，默认勾选"
                : "须逐项确认，手动勾选"
            items.append(CleanupItem(
                category: category, name: name, path: path,
                size: max(size, 0),
                level: trashSensitive ? max(level, 2) : level, note: note,
                permanent: permanent,
                tier: t,
                scanMtime: (try? fm.attributesOfItem(atPath: path))?[
                    .modificationDate] as? Date,
                emptyContainerShell: emptyContainerShell,
                reason: why, sizeKnown: known,
                readOnly: readOnly,
                verifyPath: verifyPath, verifyHash: verifyHash,
                needsAdmin: admin))
        }
        func children(_ category: String, _ dir: String, _ level: Int,
                      _ note: String, permanent: Bool = false,
                      minSize: Int64 = 10 * 1024,
                      namePrefix: String = "",
                      tier: Int? = nil,
                      reason: String = "") {
            for e in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() {
                add(category, namePrefix + e, dir + "/" + e, level, note,
                    permanent: permanent, minSize: minSize,
                    tier: tier, reason: reason)
            }
        }
        // Version-ish ordering: numeric runs compare numerically.
        func versionLess(_ a: String, _ b: String) -> Bool {
            let pa = a.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
            let pb = b.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
            for i in 0..<max(pa.count, pb.count) {
                let x = i < pa.count ? pa[i] : 0
                let y = i < pb.count ? pb[i] : 0
                if x != y { return x < y }
            }
            return a < b
        }
        // Keep the newest child AND the Current-symlink target
        // (the in-use version) of a versioned directory.
        func oldVersions(_ category: String, _ dir: String, _ label: String,
                         _ note: String) {
            let kids = ((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
                .filter { $0 != "Current" && !$0.hasPrefix(".") }
                .filter {
                    var d: ObjCBool = false
                    return fm.fileExists(atPath: dir + "/" + $0, isDirectory: &d)
                        && d.boolValue && !FS.isSymlink(dir + "/" + $0)
                }
            guard kids.count > 1 else { return }
            // The version actually in use is whatever the Current
            // symlink points at, which is NOT always the newest
            // (a staged update can be newer). Never list the
            // in-use version, even when it is not the newest.
            let currentTarget: String? = {
                guard let dest = try? fm.destinationOfSymbolicLink(
                    atPath: dir + "/Current") else { return nil }
                let name = (dest as NSString).lastPathComponent
                return name.isEmpty || name == "Current" ? nil : name
            }()
            let newest: String
            if kids.allSatisfy({ $0.first?.isNumber == true }) {
                newest = kids.max(by: versionLess)!
            } else {
                newest = kids.max {
                    let a = (try? fm.attributesOfItem(atPath: dir + "/" + $0))?[.modificationDate] as? Date ?? .distantPast
                    let b = (try? fm.attributesOfItem(atPath: dir + "/" + $1))?[.modificationDate] as? Date ?? .distantPast
                    return a < b
                }!
            }
            var keep: Set<String> = [newest]
            if let currentTarget, kids.contains(currentTarget) {
                keep.insert(currentTarget)
            }
            // Deleting anything inside a signed .app bundle breaks
            // its code signature, so in-bundle old versions are
            // 慎删 tier 2 (manual tick), never pre-ticked.
            let inBundle = dir.contains(".app/")
            for k in kids where !keep.contains(k) {
                let keptNote = currentTarget != nil && currentTarget != newest
                    ? "（在用版 Current→" + currentTarget! + " 与最新版 "
                        + newest + " 都保留）"
                    : "（保留最新 " + newest + "）"
                add(category, label + " 旧版本 " + k, dir + "/" + k, 1,
                    note + keptNote,
                    minSize: 0, tier: inBundle ? 2 : 0,
                    reason: inBundle
                        ? "应用包内框架旧版本，删了可能破坏应用代码签名，慎删须手动勾；"
                            + (currentTarget.map { "在用版 \($0) 保留" }
                               ?? "最新版 \(newest) 保留")
                        : "旧版本，最新版 \(newest) 保留，默认勾选",
                    verifyPath: dir + "/"
                        + (currentTarget != nil
                           && kids.contains(currentTarget!)
                           ? currentTarget! : newest))
            }
        }

        // 浏览器缓存: cache dirs inside Chromium-family profiles only;
        // history/bookmarks/login data are never listed.
        let appSup = home + "/Library/Application Support"
        let browsers: [(String, String)] = [
            ("Chrome", "Google/Chrome"), ("Edge", "Microsoft Edge"),
            ("Brave", "BraveSoftware/Brave-Browser"),
            ("Arc", "Arc/User Data"), ("夸克", "Quark"),
            ("Chromium", "Chromium"), ("Vivaldi", "Vivaldi"),
            ("Opera", "com.operasoftware.Opera"),
        ]
        for (label, rel) in browsers {
            let base = appSup + "/" + rel
            for profile in (try? fm.contentsOfDirectory(atPath: base)) ?? []
            where profile == "Default" || profile.hasPrefix("Profile ")
                || profile == "Guest Profile" || profile == "System Profile" {
                for sub in ["Cache", "Code Cache", "GPUCache",
                            "Service Worker/CacheStorage",
                            "Service Worker/ScriptCache",
                            "DawnCache", "GrShaderCache"] {
                    add("浏览器缓存", "\(label) \(profile) \(sub)",
                        base + "/" + profile + "/" + sub, 0,
                        "浏览器缓存，删后自动重建，不碰历史/书签/登录")
                }
            }
        }
        add("浏览器缓存", "Safari 缓存", home + "/Library/Caches/com.apple.Safari",
            0, "Safari 网页缓存，删后自动重建")

        // Firefox: profile cache dirs only.
        for root in ["Firefox/Profiles", "Mozilla/Firefox/Profiles"] {
            let base = appSup + "/" + root
            for profile in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
                for sub in ["cache2", "startupCache", "shader-cache",
                            "thumbnails"] {
                    add("浏览器缓存", "Firefox \(profile) \(sub)",
                        base + "/" + profile + "/" + sub, 0,
                        "Firefox 缓存，删后自动重建，不碰历史/书签/登录")
                }
            }
        }
        add("浏览器缓存", "Firefox 缓存", home + "/Library/Caches/Firefox",
            0, "Firefox 缓存，删后自动重建")
        // Browsers also keep big caches directly under ~/Library/Caches
        // (Edge: "Microsoft Edge" + com.microsoft.edgemac). Claim them
        // here so the generic Library/Caches sweep below does not file
        // them under 系统/应用缓存. Updaters are not browser caches.
        for (name, rel) in [
            ("Edge 缓存", "Microsoft Edge"),
            ("Edge 缓存 · com.microsoft.edgemac", "com.microsoft.edgemac"),
            ("Chrome 缓存", "Google/Chrome"),
            ("Chrome 缓存 · com.google.Chrome", "com.google.Chrome"),
            ("夸克缓存", "Quark"),
            ("夸克缓存 · com.quark.desktop", "com.quark.desktop"),
            ("Brave 缓存", "BraveSoftware/Brave-Browser"),
            ("Brave 缓存 · com.brave.Browser", "com.brave.Browser"),
            ("Arc 缓存", "Arc"),
            ("Arc 缓存 · company.thebrowser.Browser", "company.thebrowser.Browser"),
            ("Chromium 缓存", "Chromium"),
            ("Chromium 缓存 · org.chromium.Chromium", "org.chromium.Chromium"),
            ("Vivaldi 缓存", "Vivaldi"),
            ("Vivaldi 缓存 · com.vivaldi.Vivaldi", "com.vivaldi.Vivaldi"),
            ("Opera 缓存", "com.operasoftware.Opera"),
            ("Safari 安全浏览缓存", "com.apple.Safari.SafeBrowsing"),
        ] {
            add("浏览器缓存", name, home + "/Library/Caches/" + rel, 0,
                "浏览器缓存，删后自动重建，不碰历史/书签/登录/Cookie")
        }

        // 应用专项缓存: cache-named dirs one/two levels inside
        // Application Support (Slack/Discord/Spotify/VS Code/Teams/
        // Zoom/Notion etc.). Only dirs literally named cache-like;
        // profile/account data beside them is never listed.
        let cacheNames: Set<String> = ["Cache", "Caches", "GPUCache",
            "Code Cache", "CachedData", "CachedExtensions",
            "PersistentCache", "Media Cache", "DawnCache",
            "GrShaderCache", "ShaderCache", "blob_storage"]
        // 社交/聊天应用只认显式缓存目录名，内部媒体/记录拿不准不列。
        func isSocialApp(_ app: String) -> Bool {
            let a = app.lowercased()
            return ["telegram", "wechat", "微信", "whatsapp", "signal",
                    "discord", "slack", "messenger", "line", "qq",
                    "钉钉", "飞书", "lark"].contains { a.contains($0) }
        }
        let socialCacheNames: Set<String> = ["Cache", "Caches",
            "GPUCache", "Code Cache", "Media Cache"]
        for app in ((try? fm.contentsOfDirectory(atPath: appSup)) ?? []).sorted() {
            let appDir = appSup + "/" + app
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: appDir, isDirectory: &isDir),
                  isDir.boolValue, !FS.isSymlink(appDir) else { continue }
            for e in (try? fm.contentsOfDirectory(atPath: appDir)) ?? [] {
                if isSocialApp(app), !socialCacheNames.contains(e) {
                    continue
                }
                let path = appDir + "/" + e
                let browserApps: Set<String> = ["Microsoft Edge", "Quark",
                    "Chromium", "Vivaldi", "Arc", "BraveSoftware",
                    "com.operasoftware.Opera"]
                let cat = browserApps.contains(app) ? "浏览器缓存" : "应用专项缓存"
                if cacheNames.contains(e) {
                    add(cat, "\(app) · \(e)", path, 0,
                        cat == "浏览器缓存"
                            ? "浏览器缓存，删后自动重建，不碰历史/书签/登录/Cookie"
                            : "应用自己的缓存，删后自动重建")
                } else if ["Default", "User Data"].contains(e)
                            || e.hasPrefix("Profile ") {
                    for sub in (try? fm.contentsOfDirectory(atPath: path)) ?? []
                    where cacheNames.contains(sub) {
                        add(cat, "\(app) · \(e) · \(sub)",
                            path + "/" + sub, 0,
                            cat == "浏览器缓存"
                                ? "浏览器缓存，删后自动重建，不碰历史/书签/登录/Cookie"
                                : "应用自己的缓存，删后自动重建")
                    }
                }
            }
        }
        // WebKit website-data caches + saved window state.
        for e in (try? fm.contentsOfDirectory(
            atPath: home + "/Library/WebKit")) ?? [] {
            add("系统/应用缓存", "WebKit 缓存 · \(e)",
                home + "/Library/WebKit/" + e + "/WebsiteData/Cache", 0,
                "网页缓存，删后自动重建")
        }
        children("系统/应用缓存",
                 home + "/Library/Saved Application State", 0,
                 "窗口状态，删后应用下次打开不恢复上次窗口",
                 namePrefix: "窗口状态 · ")

        // 开发者缓存: rebuildable build/package caches. Dependency
        // stores that need a network re-download are 谨慎 (level 1)
        // but still tier 1, i.e. pre-ticked: re-downloadable cache.
        children("开发者缓存", home + "/Library/Developer/Xcode/DerivedData",
                 0, "Xcode 构建缓存，下次编译自动重建", namePrefix: "DerivedData · ")
        children("开发者缓存", home + "/Library/Developer/Xcode/iOS DeviceSupport",
                 1, "设备调试符号，连接设备时会重新下载", namePrefix: "DeviceSupport · ")
        children("开发者缓存", home + "/Library/Developer/Xcode/Archives",
                 2, "打包归档，删了不能再导出该版本安装包", namePrefix: "Archives · ")
        add("开发者缓存", "Homebrew 缓存", home + "/Library/Caches/Homebrew",
            0, "下载的软件包缓存，需要时重新下载")
        add("开发者缓存", "pip 缓存", home + "/Library/Caches/pip",
            0, "Python 包下载缓存，需要时重新下载")
        add("开发者缓存", "CocoaPods 缓存", home + "/Library/Caches/CocoaPods",
            0, "Pods 下载缓存，需要时重新下载")
        add("开发者缓存", "Yarn 缓存", home + "/Library/Caches/Yarn",
            0, "Yarn 包缓存，需要时重新下载")
        add("开发者缓存", "npm 缓存", home + "/.npm/_cacache",
            0, "npm 包下载缓存，需要时重新下载")
        children("开发者缓存", home + "/.cache", 0,
                 "命令行工具缓存，删后自动重建", namePrefix: "~/.cache · ")
        add("开发者缓存", "Gradle 缓存", home + "/.gradle/caches",
            1, "Gradle 依赖与构建缓存，删后重新下载/编译")
        add("开发者缓存", "Maven 本地仓库", home + "/.m2/repository",
            1, "Maven 依赖仓库，删后重新下载")
        add("开发者缓存", "Cargo 注册表缓存", home + "/.cargo/registry",
            1, "Rust 依赖缓存，删后重新下载")
        add("开发者缓存", "Go 模块缓存", home + "/go/pkg/mod/cache",
            1, "Go 依赖下载缓存，删后重新下载")
        add("开发者缓存", "Pub 缓存", home + "/.pub-cache",
            1, "Dart/Flutter 依赖缓存，删后重新下载")
        add("开发者缓存", "模拟器缓存",
            home + "/Library/Developer/CoreSimulator/Caches", 0,
            "iOS 模拟器缓存，删后自动重建")
        add("开发者缓存", "Xcode 文档缓存",
            home + "/Library/Developer/Xcode/DocumentationCache", 0,
            "Xcode 文档缓存，删后重新下载")
        add("开发者缓存", "Xcode 预览缓存",
            home + "/Library/Developer/Xcode/UserData/Previews", 0,
            "SwiftUI 预览缓存，删后自动重建")
        add("开发者缓存", "SwiftPM 缓存",
            home + "/Library/Caches/org.swift.swiftpm", 0,
            "Swift 包下载缓存，需要时重新下载")
        add("开发者缓存", "pnpm 存储", home + "/Library/pnpm/store", 1,
            "pnpm 包存储，删后重新下载")
        add("开发者缓存", "Bun 安装缓存", home + "/.bun/install/cache", 0,
            "Bun 包下载缓存，需要时重新下载")
        add("开发者缓存", "Composer 缓存", home + "/.composer/cache", 0,
            "PHP 包下载缓存，需要时重新下载")
        add("开发者缓存", "Android 缓存", home + "/.android/cache", 0,
            "Android 工具缓存，删后自动重建")
        add("开发者缓存", "Gradle Wrapper", home + "/.gradle/wrapper/dists", 1,
            "Gradle 发行包，删后重新下载")
        add("开发者缓存", "NuGet 包缓存", home + "/.nuget/packages", 1,
            ".NET 依赖包，删后重新下载")
        add("开发者缓存", "Conda 包缓存", home + "/.conda/pkgs", 1,
            "Conda 包缓存，删后重新下载")

        // 系统/应用缓存: every child of ~/Library/Caches.
        // Account/sync/login-flavoured names never reach here:
        // protected() excludes them from the list entirely.
        for e in ((try? fm.contentsOfDirectory(
            atPath: home + "/Library/Caches")) ?? []).sorted()
        where e != "TemporaryItems" {
            add("系统/应用缓存", e, home + "/Library/Caches/" + e, 0,
                e.hasPrefix("com.apple.")
                    ? "系统缓存，删后自动重建" : "应用缓存，删后自动重建")
        }

        // 日志: app logs + crash reports.
        children("日志", home + "/Library/Logs", 0,
                 "应用日志，删后不影响应用使用")
        children("日志", home + "/Library/Logs/DiagnosticReports", 0,
                 "崩溃报告，删后不影响系统", namePrefix: "崩溃报告 · ")
        children("日志", home + "/Library/DiagnosticReports", 0,
                 "崩溃报告，删后不影响系统", namePrefix: "崩溃报告 · ")

        // 临时文件: user temp dir items idle for over a day, plus
        // the Caches/TemporaryItems children.
        let tmp = NSTemporaryDirectory()
        let dayAgo = Date().addingTimeInterval(-24 * 3600)
        for e in (try? fm.contentsOfDirectory(atPath: tmp)) ?? [] {
            let path = tmp + e
            let mtime = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            guard let mtime, mtime < dayAgo else { continue }
            add("临时文件", e, path, 0, "超过 1 天未动的临时文件",
                minSize: 100 * 1024)
        }
        children("临时文件", home + "/Library/Caches/TemporaryItems", 0,
                 "临时文件，删后不影响应用")

        // 安装包: installers in Downloads/Desktop are USER files,
        // tier 2 manual tick -- never pre-ticked, deleting means
        // re-downloading if needed again.
        for folder in ["Downloads", "Desktop"] {
            for e in (try? fm.contentsOfDirectory(
                atPath: home + "/" + folder)) ?? [] {
                let ext = (e as NSString).pathExtension.lowercased()
                if ["dmg", "pkg", "iso", "xip", "mpkg"].contains(ext) {
                    add("安装包", e, home + "/" + folder + "/" + e, 1,
                        "\(folder) 里的安装包，装完可删；删后需要时重新下载，须手动勾",
                        minSize: 1024 * 1024, tier: 2,
                        reason: "用户文件（\(folder) 安装包）不预选，须手动确认装完不用再删")
                } else if ext == "zip" {
                    // ZIP 内容判定：只看目录清单，不解压。含 .app/
                    // .pkg/.dmg 才算安装包；没见到安装内容的可能
                    // 是资料包。两种都是用户文件，一律 tier 2 手动勾。
                    let zp = home + "/" + folder + "/" + e
                    let (_, listing) = FS.run(
                        "/usr/bin/unzip", ["-l", zp])
                    let low = listing.lowercased()
                    let isInstaller = low.contains(".app/")
                        || low.contains(".pkg") || low.contains(".dmg")
                        || low.contains(".mpkg")
                    add("安装包", e, zp, 1,
                        isInstaller
                            ? "\(folder) 里的 ZIP，内含应用/安装包，装完可删，须手动勾"
                            : "\(folder) 里的大 ZIP，未见应用/安装包内容，可能是资料包，须手动勾",
                        minSize: 10 * 1024 * 1024, tier: 2,
                        reason: isInstaller
                            ? "用户文件（ZIP 清单含 .app/.pkg/.dmg）不预选，须手动确认装完不用再删"
                            : "用户文件（ZIP 清单未见安装内容，可能是资料包）不预选，须手动确认")
                } else if ["tar", "gz", "tgz", "7z", "rar"].contains(ext) {
                    add("安装包", e, home + "/" + folder + "/" + e, 1,
                        "\(folder) 里的大压缩包，确认解压完再删，须手动勾",
                        minSize: 10 * 1024 * 1024, tier: 2,
                        reason: "用户文件（压缩包内容未判定）不预选，须手动确认")
                }
            }
        }


        // 沙盒容器缓存/临时: each container's own Caches and tmp only,
        // never its documents/data. (Coverage beyond plain Caches sweep.)
        for c in (try? fm.contentsOfDirectory(
            atPath: home + "/Library/Containers")) ?? [] {
            let base = home + "/Library/Containers/" + c + "/Data"
            children("系统/应用缓存", base + "/Library/Caches", 0,
                     "沙盒应用缓存，删后自动重建，不碰容器数据",
                     namePrefix: "容器缓存 · " + c + " · ")
            children("临时文件", base + "/tmp", 0,
                     "沙盒应用临时文件，删后不影响应用",
                     namePrefix: "容器临时 · " + c + " · ")
        }
        for c in (try? fm.contentsOfDirectory(
            atPath: home + "/Library/Group Containers")) ?? [] {
            children("系统/应用缓存",
                     home + "/Library/Group Containers/" + c + "/Library/Caches",
                     0, "共享容器缓存，删后自动重建，不碰共享数据",
                     namePrefix: "共享缓存 · " + c + " · ")
        }
        // Misc user-level system caches/logs/state.
        for (name, rel, note) in [
            ("建议缓存", "/Library/Suggestions", "系统建议缓存，删后自动重建"),
            ("日历缓存", "/Library/Calendars", "日历缓存文件，删后自动重建"),
            ("信息贴纸缓存", "/Library/Messages/StickerCache", "贴纸缓存，删后重新下载"),
            ("信息预览缓存", "/Library/Messages/Caches", "附件预览缓存，删后自动重建"),
            ("自动保存", "/Library/Autosave Information", "未保存文档的自动保存副本，确认不用再删"),
            ("壁纸航拍缓存", "/Library/Application Support/com.apple.wallpaper/aerials", "航拍壁纸视频缓存，需要时重新下载"),
            ("邮件下载", "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", "邮件附件下载副本，原件还在邮件里"),
            ("iOS 备份", "/Library/Application Support/MobileSync/Backup", "iPhone/iPad 本地备份，删了不能用它恢复"),
            ("系统更新包", "/Library/Updates", "已下载的系统更新包，删后需要时重新下载"),
        ] {
            let lvl = (name == "iOS 备份" || name == "自动保存") ? 2 : 0
            let cat = name == "iOS 备份" ? "设备备份与固件" : "系统/应用缓存"
            if name == "日历缓存" {
                for e in (try? fm.contentsOfDirectory(atPath: home + rel)) ?? []
                where e.hasPrefix("Calendar Cache") {
                    add("系统/应用缓存", name + " · " + e, home + rel + "/" + e, 0, note)
                }
            } else {
                children(cat, home + rel, lvl, note,
                         namePrefix: name + " · ",
                         reason: name == "iOS 备份"
                            ? "iOS 设备备份，慎删须手动勾；删前确认已有新备份，删了不能用它恢复"
                            : name == "邮件下载"
                            ? "邮件附件下载副本，原件在邮件里，默认勾选"
                            : "")
            }
        }
        for sub in ["iPhone Software Updates", "iPad Software Updates",
                    "iPod Software Updates", "Apple TV Software Updates"] {
            children("设备备份与固件", home + "/Library/iTunes/" + sub, 1,
                     "设备固件更新包，删后需要时重新下载",
                     namePrefix: "固件包 · ",
                     reason: "固件包可重新下载，默认勾选")
        }
        // Xcode/simulator extras.
        for e in (try? fm.contentsOfDirectory(
            atPath: home + "/Library/Developer/Xcode")) ?? []
        where e.hasSuffix("DeviceSupport") && e != "iOS DeviceSupport" {
            children("开发者缓存", home + "/Library/Developer/Xcode/" + e, 1,
                     "设备调试符号，连接设备时会重新下载",
                     namePrefix: e + " · ")
        }
        children("开发者缓存", home + "/Library/Developer/Xcode/Products", 1,
                 "Xcode 构建产物，删后重新编译", namePrefix: "Products · ")
        children("开发者缓存", home + "/Library/Developer/XCTestDevices", 1,
                 "测试设备数据，删后自动重建", namePrefix: "XCTest · ")
        for d in (try? fm.contentsOfDirectory(
            atPath: home + "/Library/Developer/CoreSimulator/Devices")) ?? [] {
            children("临时文件",
                     home + "/Library/Developer/CoreSimulator/Devices/" + d + "/data/tmp",
                     0, "模拟器临时文件，删后不影响模拟器",
                     namePrefix: "模拟器临时 · ")
        }
        // Dotfile tool caches (rebuildable / re-downloadable only).
        for (name, rel) in [
            ("Android 构建缓存", "/.android/build-cache"),
            ("Bundler 缓存", "/.bundle/cache"),
            ("Expo 缓存", "/.expo"),
            ("node-gyp 缓存", "/.node-gyp"),
            ("Turbo 缓存", "/.turbo/cache"),
            ("Vite 缓存", "/.vite/cache"),
            ("Parcel 缓存", "/.parcel-cache"),
            ("tnpm 缓存", "/.tnpm/_cacache"),
            ("pyenv 缓存", "/.pyenv/cache"),
            ("rbenv 缓存", "/.rbenv/cache"),
            ("Sonar 缓存", "/.sonar/cache"),
            ("Ivy 缓存", "/.ivy2/cache"),
            ("sbt 缓存", "/.sbt"),
            ("Cabal 缓存", "/.cabal/packages"),
            ("opam 缓存", "/.opam/download-cache"),
            ("CPAN 构建缓存", "/.cpan/build"),
            ("Mamba 包缓存", "/.mamba/pkgs"),
            ("Micromamba 包缓存", "/micromamba/pkgs"),
            ("Docker buildx 缓存", "/.docker/buildx/cache"),
            ("kubectl 缓存", "/.kube/cache"),
            ("Azure 日志", "/.azure/logs"),
            ("gcloud 日志", "/.config/gcloud/logs"),
            ("CircleCI 缓存", "/.circleci/cache"),
            ("GitHub CLI 缓存", "/.github/cache"),
            ("Grafana 缓存", "/.grafana/cache"),
            ("Vagrant 临时", "/.vagrant.d/tmp"),
            ("NuGet 本地缓存", "/.local/share/NuGet"),
            ("JetBrains 缓存", "/Library/Caches/JetBrains"),
            ("JetBrains 日志", "/Library/Logs/JetBrains"),
        ] {
            if rel == "/.expo" {
                for e in (try? fm.contentsOfDirectory(atPath: home + rel)) ?? []
                where e.contains("cache") {
                    add("开发者缓存", name + " · " + e, home + rel + "/" + e, 0,
                        "工具缓存，删后自动重建/重新下载")
                }
            } else {
                add("开发者缓存", name, home + rel, 0,
                    "工具缓存，删后自动重建/重新下载")
            }
        }
        // Incomplete downloads + old shared temp files.
        for folder in ["Downloads", "Desktop"] {
            for e in (try? fm.contentsOfDirectory(
                atPath: home + "/" + folder)) ?? [] {
                let ext = (e as NSString).pathExtension.lowercased()
                if ["download", "crdownload", "part", "partial", "aria2", "opdownload", "!ut", "bc!"].contains(ext) {
                    add("临时文件", e, home + "/" + folder + "/" + e, 1,
                        "未下载完的残留文件，确认不续传再删，须手动勾",
                        minSize: 100 * 1024, tier: 2,
                        reason: "用户文件（\(folder) 未下载完残留，可能还要续传）不预选，须手动确认")
                }
            }
        }
        for e in (try? fm.contentsOfDirectory(atPath: "/private/tmp")) ?? [] {
            let path = "/private/tmp/" + e
            let mtime = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            guard let mtime, mtime < dayAgo else { continue }
            add("临时文件", e, path, 0, "超过 1 天未动的临时文件",
                minSize: 100 * 1024)
        }


        // ---- 旧版本与过时扩展 ----
        // Chromium-family framework old versions inside the .app
        // (keep Current/newest), updater app old versions, and
        // versioned tool installs. In-bundle copies are tier 2
        // manual (deleting inside a signed .app breaks its code
        // signature); the Current target and newest are always
        // kept. Removal may need admin and is reported honestly.
        for app in ["Google Chrome", "Microsoft Edge", "Brave Browser",
                    "Chromium", "Arc", "Vivaldi"] {
            let fw = "/Applications/" + app + ".app/Contents/Frameworks"
            for f in (try? fm.contentsOfDirectory(atPath: fw)) ?? []
            where f.hasSuffix(".framework") {
                oldVersions("旧版本与过时扩展", fw + "/" + f + "/Versions",
                            app, "浏览器框架旧版本，当前版不动")
            }
        }
        for (label, rel) in [
            ("EdgeUpdater", "/Library/Application Support/Microsoft/EdgeUpdater/apps/msedge-stable"),
            ("Autodesk Fusion", "/Library/Application Support/Autodesk/webdeploy/production"),
            ("Claude 旧版本", "/.local/share/claude/versions"),
            ("Codex 旧版本", "/.local/share/codex/versions"),
            ("Cursor 旧版本", "/Library/Application Support/Cursor/versions"),
        ] {
            oldVersions("旧版本与过时扩展", home + rel, label,
                        "旧版本残留，当前版不动；需要时重新下载")
        }
        // Editor obsolete extensions: same publisher.name, keep the
        // highest version; plus explicit .obsolete markers.
        for root in ["/.vscode/extensions", "/.cursor/extensions",
                     "/.windsurf/extensions", "/.config/Code/User/extensions"] {
            let dir = home + root
            var groups: [String: [(String, String)]] = [:]  // base -> [(ver, name)]
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                guard let dash = e.lastIndex(of: "-") else { continue }
                let base = String(e[..<dash])
                let ver = String(e[e.index(after: dash)...])
                guard ver.first?.isNumber == true else { continue }
                groups[base, default: []].append((ver, e))
            }
            for (base, vers) in groups where vers.count > 1 {
                let newest = vers.max { versionLess($0.0, $1.0) }!
                for (ver, name) in vers where name != newest.1 {
                    add("旧版本与过时扩展", "过时扩展 " + name,
                        dir + "/" + name, 1,
                        "编辑器扩展旧版本（保留 " + base + "-" + newest.0 + "）",
                        minSize: 0, tier: 0,
                        reason: "过时扩展，最新版保留，默认勾选",
                        verifyPath: dir + "/" + newest.1)
                }
            }
            if let data = try? Data(contentsOf: URL(fileURLWithPath: dir + "/.obsolete")),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for name in obj.keys {
                    add("旧版本与过时扩展", "过时扩展 " + name,
                        dir + "/" + name, 1,
                        "编辑器已标记过时的扩展", minSize: 0, tier: 0,
                        reason: "编辑器已标记过时，默认勾选")
                }
            }
        }

        // ---- 孤儿服务与空壳 ----
        // LaunchAgents pointing at a program that no longer exists.
        for e in (try? fm.contentsOfDirectory(
            atPath: home + "/Library/LaunchAgents")) ?? []
        where e.hasSuffix(".plist") {
            let path = home + "/Library/LaunchAgents/" + e
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let obj = try? PropertyListSerialization.propertyList(
                      from: data, format: nil) as? [String: Any] else { continue }
            var prog = obj["Program"] as? String
            if prog == nil, let args = obj["ProgramArguments"] as? [String] {
                prog = args.first
            }
            guard let prog, prog.hasPrefix("/"),
                  !fm.fileExists(atPath: prog) else { continue }
            add("孤儿服务与空壳", "孤儿启动服务 " + e, path, 1,
                "确证孤儿残留：指向已不存在的程序 " + prog + "，登录时只会报错",
                minSize: 0, tier: 1,
                reason: "确证孤儿启动服务（程序已不存在），默认勾选")
        }
        // Empty sandbox container shells: metadata + empty skeleton,
        // no real file and NO symlink anywhere inside. A shell whose
        // skeleton holds symlinks is a migrated-data skeleton (the
        // links point at the real data elsewhere): never listed.
        // Tier 2 manual tick, and remove() re-verifies still-empty.
        for c in (try? fm.contentsOfDirectory(
            atPath: home + "/Library/Containers")) ?? [] {
            let path = home + "/Library/Containers/" + c
            guard isEmptyContainerShell(path) else { continue }
            add("孤儿服务与空壳", "空容器壳 " + c, path, 0,
                "沙盒容器只剩空骨架、没有任何真实数据与符号链接，须手动勾",
                minSize: 0, tier: 2,
                reason: "空容器壳不预选（可能是已迁移骨架），须手动确认；删除前会复验仍空",
                emptyContainerShell: true)
        }

        // ---- 应用内非缓存名目录 (depth-3 sweep) ----
        // Electron/CEF apps hide caches under names that do not say
        // Cache: Service Worker storage, Crashpad, partitions,
        // shader/telemetry/tmp/staging/update leftovers. Account,
        // sync and login flavoured paths are excluded by protected().
        let innerNames: Set<String> = ["cachestorage", "scriptcache",
            "crashpad", "sentry", "telemetry", "shadercache",
            "gpucache", "code cache", "cacheddata", "media cache",
            "blob_storage", "dawncache", "grshadercache",
            "persistentcache", "diskcache", "codecache", "httpcache",
            "tmp", "temp", "staging", "updates",
            "update", "logs", "log", "crash-reports", "crashreports"]
        func innerWalk(_ dir: String, _ depth: Int, _ app: String) {
            guard depth <= 3 else { return }
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let path = dir + "/" + e
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir),
                      isDir.boolValue, !FS.isSymlink(path) else { continue }
                let lower = e.lowercased()
                // Word-boundary cache match only: a standalone
                // "cache"/"caches" word (e.g. "Code Cache") or an
                // exact known cache name above. Names merely
                // CONTAINING the substring (user-cache-store,
                // cache.db, FooCacheBar) are not trusted as cache.
                let tokens = lower.split(separator: " ").map(String.init)
                let isCacheDir = innerNames.contains(lower)
                    || tokens.contains("cache") || tokens.contains("caches")
                if isCacheDir, !isAccountSyncLogin(path),
                   !isChatData(path) {
                    let cautious = ["tmp", "temp", "staging", "updates",
                                    "update"].contains(lower)
                    add("应用专项缓存", app + " · " + e, path,
                        cautious ? 1 : 0,
                        cautious
                            ? "应用临时/更新残留，确认不在更新中再删，须手动勾"
                            : "应用内部缓存，删后自动重建，不碰账号数据",
                        tier: cautious ? 2 : 0,
                        reason: cautious
                            ? "应用临时/更新残留不预选，须手动确认不在更新中"
                            : "应用内部缓存，默认勾选")
                    continue
                }
                if e == "Partitions" || e == "Default"
                    || e.hasPrefix("Profile ") || depth < 2 {
                    innerWalk(path, depth + 1, app)
                }
            }
        }
        for app in ((try? fm.contentsOfDirectory(atPath: appSup)) ?? []).sorted()
        where app != "Papack" && !isSocialApp(app) {
            let appDir = appSup + "/" + app
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: appDir, isDirectory: &isDir),
                  isDir.boolValue, !FS.isSymlink(appDir) else { continue }
            innerWalk(appDir, 1, app)
        }

        // ---- 云盘与Office ----
        for (name, rel, note) in [
            ("Dropbox 缓存", "/.dropbox/cache", "Dropbox 同步缓存，不碰同步文件"),
            ("Dropbox 日志", "/.dropbox/logs", "Dropbox 日志"),
            ("Google Drive 缓存", "/Library/Application Support/Google/DriveFS", "DriveFS 缓存子项（逐项列）"),
            ("OneDrive 日志", "/Library/Application Support/OneDrive/logs", "OneDrive 日志，不碰同步文件"),
            ("OneDrive 缓存", "/Library/Application Support/OneDrive/cache", "OneDrive 缓存，不碰同步文件"),
            ("Office 缓存", "/Library/Application Support/Microsoft/Office", "Office 缓存子项（逐项列）"),
        ] {
            if name == "Google Drive 缓存" || name == "Office 缓存" {
                // Only cache/log-named children, never account data.
                for acct in (try? fm.contentsOfDirectory(atPath: home + rel)) ?? [] {
                    for sub in (try? fm.contentsOfDirectory(
                        atPath: home + rel + "/" + acct)) ?? []
                    where sub.lowercased().contains("cache")
                        || sub.lowercased().contains("log") {
                        add("云盘与Office", name + " · " + sub,
                            home + rel + "/" + acct + "/" + sub, 0, note)
                    }
                }
            } else {
                add("云盘与Office", name, home + rel, 0, note)
            }
        }
        for vol in (try? fm.contentsOfDirectory(
            atPath: home + "/Library/CloudStorage")) ?? [] {
            let base = home + "/Library/CloudStorage/" + vol
            for sub in [".cache", "Cache", "logs", "Logs"] {
                add("云盘与Office", vol + " · " + sub, base + "/" + sub, 0,
                    "云盘缓存/日志，不碰同步文件与账号")
            }
        }

        // ---- 虚拟化缓存 ----
        for (name, rel) in [
            ("Tart 缓存", "/.tart/cache"),
            ("Colima 缓存", "/.colima/_lima/_cache"),
            ("Lima 缓存", "/.lima/_cache"),
            ("UTM 缓存", "/Library/Application Support/UTM/cache"),
            ("VMware 缓存", "/Library/Application Support/VMware Fusion/cache"),
            ("Parallels 日志", "/Library/Logs/parallels.log"),
            ("Docker 日志", "/Library/Containers/com.docker.docker/Data/log"),
            ("OrbStack 缓存", "/.orbstack/cache"),
            ("Vagrant 盒子缓存", "/.vagrant.d/boxes"),
        ] {
            let lvl = name.contains("盒子") ? 1 : 0
            add("虚拟化缓存", name, home + rel, lvl,
                lvl == 1
                    ? "Vagrant 盒子缓存，删后需要时重新下载，不碰虚拟机磁盘"
                    : "虚拟化工具缓存/日志，不碰虚拟机磁盘",
                reason: lvl == 1
                    ? "Vagrant 缓存可重新下载，默认勾选"
                    : "虚拟化工具缓存/日志，默认勾选")
        }

        // ---- AI与开发深水 ----
        for (name, rel, lvl, note) in [
            ("Claude 缓存", "/.claude/cache", 0, "AI 工具缓存，删后自动重建"),
            ("Claude 日志", "/.claude/logs", 0, "AI 工具日志"),
            ("Codex 日志", "/.codex/log", 0, "AI 工具日志"),
            ("Codex 缓存", "/.codex/cache", 0, "AI 工具缓存，删后自动重建"),
            ("Cursor 缓存", "/Library/Application Support/Cursor/Cache", 0, "编辑器缓存"),
            ("Playwright 浏览器", "/.cache/ms-playwright", 1, "自动化浏览器，删后重新下载"),
            ("HuggingFace 缓存", "/.cache/huggingface", 1, "模型下载缓存，删后重新下载"),
            ("LM Studio 模型", "/.lmstudio/models", 2, "本地模型文件，删了要重新下载"),
            ("Ollama 模型", "/.ollama/models", 2, "本地模型文件，删了要重新下载"),
            ("Codex 工作树", "/.codex/worktrees", 2, "代理工作树，可能含未提交改动"),
            ("Claude 工作树", "/.claude/worktrees", 2, "代理工作树，可能含未提交改动"),
            ("mise 缓存", "/.cache/mise", 0, "运行时下载缓存"),
            ("uv 缓存", "/.cache/uv", 0, "Python 包缓存"),
            ("deno 缓存", "/.cache/deno", 1, "Deno 依赖缓存，删后重新下载"),
        ] {
            add("AI与开发深水", name, home + rel, lvl, note,
                reason: lvl == 2
                    ? "模型/工作树慎删不预选，须手动勾"
                    : "AI/开发缓存可重新下载或重建，默认勾选")
        }
        // Handoff / clipboard caches (explicit; generic sweeps may
        // already claim some, dedup keeps one listing).
        for (name, rel) in [
            ("Handoff 缓存", "/Library/Caches/com.apple.sharingd"),
            ("剪贴板缓存", "/Library/Caches/com.apple.pasteboard"),
            ("接力缓存", "/Library/Containers/com.apple.coreservices.useractivityd/Data/Library/Caches"),
        ] {
            add("系统/应用缓存", name, home + rel, 0,
                "接力/剪贴板缓存，删后自动重建")
        }


        // ---- 重复文件 + 大文件（下载/桌面/文稿，浅层有界）----
        // 先认领重复副本，大文件再列时同路径被去重挡下，一份只列一次。
        // 两者都须手动勾：不预选用户文件。
        var userFiles: [(path: String, size: Int64, mtime: Date)] = []
        func userWalk(_ dir: String, _ depth: Int) {
            guard depth <= 3, userFiles.count < 3000 else { return }
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                if e.hasPrefix(".") { continue }
                let path = dir + "/" + e
                if FS.isSymlink(path) || isAccountSyncLogin(path)
                    || isChatData(path) { continue }
                var d: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &d)
                else { continue }
                if d.boolValue {
                    if !e.hasSuffix(".app"), e != "node_modules" {
                        userWalk(path, depth + 1)
                    }
                } else {
                    let attrs = try? fm.attributesOfItem(atPath: path)
                    let sz = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    if sz >= 10 * 1024 * 1024 {
                        userFiles.append((path, sz,
                            attrs?[.modificationDate] as? Date ?? .distantPast))
                    }
                }
            }
        }
        for folder in ["Downloads", "Desktop", "Documents"] {
            userWalk(home + "/" + folder, 0)
        }
        var bySize: [Int64: [(path: String, size: Int64, mtime: Date)]] = [:]
        for f in userFiles { bySize[f.size, default: []].append(f) }
        var hashedBytes: Int64 = 0
        for (_, group) in bySize where group.count > 1 {
            guard hashedBytes < 4 * 1024 * 1024 * 1024 else { break }
            var byHash: [String: [(path: String, size: Int64, mtime: Date)]] = [:]
            for f in group {
                // Budget is enforced INSIDE the group too: one
                // size group of huge files must not blow past the
                // 4GB hashing cap (UI stall) in a single pass.
                guard hashedBytes + f.size <= 4 * 1024 * 1024 * 1024
                else { break }
                hashedBytes += f.size
                if let h = FS.sha256(ofFile: f.path) {
                    byHash[h, default: []].append(f)
                }
            }
            for (hash, dupes) in byHash where dupes.count > 1 {
                let sorted = dupes.sorted { $0.mtime > $1.mtime }
                let keep = sorted[0]
                for extra in sorted.dropFirst() {
                    add("重复文件",
                        (extra.path as NSString).lastPathComponent,
                        extra.path, 1,
                        "与保留件内容完全相同（SHA256 一致），保留："
                            + keep.path,
                        minSize: 0, tier: 2,
                        reason: "重复副本不预选，手动确认保留件无误再勾",
                        verifyPath: keep.path, verifyHash: hash)
                }
            }
        }
        for f in userFiles where f.size >= 200 * 1024 * 1024 {
            let days = Int(Date().timeIntervalSince(f.mtime) / 86400)
            add("大文件", (f.path as NSString).lastPathComponent,
                f.path, 1,
                "大文件，最后变动 \(days) 天前；删前确认不再需要",
                minSize: 0, tier: 2,
                reason: "用户大文件不预选，手动勾选")
        }

        // ---- 失效别名与插件 ----
        for folder in ["Desktop", "Downloads", ""] {
            let dir = folder.isEmpty ? home : home + "/" + folder
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let path = dir + "/" + e
                if FS.isSymlink(path) {
                    // 只看桌面/下载的断链；应用目录的链接是已迁移
                    // 数据，绝不列。home 顶层链接也不碰。
                    if !folder.isEmpty,
                       !fm.fileExists(atPath: path) {
                        add("失效别名与插件", "失效链接 " + e, path, 1,
                            "指向已不存在的目标，留着只会报错",
                            minSize: 0, tier: 1,
                            reason: "目标已不存在，默认勾选",
                            allowBrokenLink: true)
                    }
                    continue
                }
                let url = URL(fileURLWithPath: path)
                let isAlias = (try? url.resourceValues(
                    forKeys: [.isAliasFileKey]))?.isAliasFile == true
                if isAlias,
                   (try? URL(resolvingAliasFileAt: url,
                              options: [.withoutUI])) == nil {
                    add("失效别名与插件", "失效别名 " + e, path, 1,
                        "别名指向的文件已不存在",
                        minSize: 0, tier: 1,
                        reason: "别名目标已不存在，默认勾选")
                }
            }
        }
        // 过时插件：同名去版本号后同组、保留最新，其余列出。
        // 认不出归属的插件绝不凭猜测判孤儿。
        for rel in ["/Library/Audio/Plug-Ins/Components",
                    "/Library/Audio/Plug-Ins/VST",
                    "/Library/Audio/Plug-Ins/VST3",
                    "/Library/Audio/Plug-Ins/CLAP",
                    "/Library/QuickLook", "/Library/Spotlight",
                    "/Library/Internet Plug-Ins", "/Library/Services",
                    "/Library/Screen Savers", "/Library/PreferencePanes",
                    "/Library/Input Methods"] {
            let dir = home + rel
            var groups: [String: [String]] = [:]
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                var base = (e as NSString).deletingPathExtension
                while let last = base.last,
                      last.isNumber || last == "." || last == "-"
                        || last == "_" || last == " " || last == "v" {
                    base = String(base.dropLast())
                }
                if base.count >= 3 { groups[base, default: []].append(e) }
            }
            for (base, names) in groups where names.count > 1 {
                let newest = names.max { a, b in
                    let ma = (try? fm.attributesOfItem(
                        atPath: dir + "/" + a))?[.modificationDate]
                        as? Date ?? .distantPast
                    let mb = (try? fm.attributesOfItem(
                        atPath: dir + "/" + b))?[.modificationDate]
                        as? Date ?? .distantPast
                    return ma < mb
                }!
                for n in names where n != newest {
                    add("失效别名与插件", "过时插件 " + n,
                        dir + "/" + n, 1,
                        "同组插件保留最新 \(newest)（\(base)）",
                        minSize: 0, tier: 1,
                        reason: "同组旧插件，默认勾选；最新版保留",
                        verifyPath: dir + "/" + newest)
                }
            }
        }
        // 空收据：用户收据里无配对 plist 的 .bom / 零字节收据。
        let receipts = home + "/Library/Receipts"
        for e in (try? fm.contentsOfDirectory(atPath: receipts)) ?? [] {
            let path = receipts + "/" + e
            let sz = ((try? fm.attributesOfItem(atPath: path))?[.size]
                as? NSNumber)?.int64Value ?? 0
            let orphanBom = e.hasSuffix(".bom")
                && !fm.fileExists(atPath: receipts + "/"
                    + (e as NSString).deletingPathExtension + ".plist")
            if orphanBom || sz == 0 {
                add("失效别名与插件", "空收据 " + e, path, 1,
                    "安装收据残缺/为空，不影响已装应用",
                    minSize: 0, tier: 1,
                    reason: "空收据，默认勾选")
            }
        }

        // ---- iCloud 本机副本（只读提示）----
        let mobileDocs = home + "/Library/Mobile Documents"
        for e in ((try? fm.contentsOfDirectory(atPath: mobileDocs)) ?? [])
            .sorted() where !e.hasPrefix(".") {
            let path = mobileDocs + "/" + e
            let sz = FS.allocatedSize(path, timeout: 5)
            add("iCloud本机副本", e, path, 1,
                "iCloud 本机副本：请在访达右键「移除下载」释放空间，这里不删、不碰云端",
                minSize: 10 * 1024 * 1024, tier: 2,
                reason: "只读提示，不预选、不删除；账号/同步数据不碰", readOnly: true,
                sizeOverride: sz, sizeKnownOverride: sz >= 0)
        }
        // ---- Finder元数据 (.DS_Store) ----
        var dsFound = 0
        func dsWalk(_ dir: String, _ depth: Int) {
            guard depth <= 4, dsFound < 500 else { return }
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let path = dir + "/" + e
                if e == ".DS_Store" {
                    dsFound += 1
                    add("Finder元数据", ".DS_Store（" + (dir as NSString).lastPathComponent + "）",
                        path, 0, "文件夹视图记录，删后访达自动重建",
                        minSize: 0)
                    continue
                }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir),
                      isDir.boolValue, !FS.isSymlink(path),
                      !e.hasPrefix(".") else { continue }
                dsWalk(path, depth + 1)
            }
        }
        for folder in ["Documents", "Desktop", "Downloads"] {
            dsWalk(home + "/" + folder, 0)
        }
        // Home itself from depth 0 (was 3, which only reached one
        // level and missed nested .DS_Store); Library and the
        // folders already walked above are skipped inside.
        func dsWalkHome(_ dir: String, _ depth: Int) {
            guard depth <= 4, dsFound < 500 else { return }
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                if depth == 0, ["Library", "Documents", "Desktop",
                                "Downloads"].contains(e) { continue }
                let path = dir + "/" + e
                if e == ".DS_Store" {
                    dsFound += 1
                    add("Finder元数据", ".DS_Store（" + (dir as NSString).lastPathComponent + "）",
                        path, 0, "文件夹视图记录，删后访达自动重建",
                        minSize: 0)
                    continue
                }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir),
                      isDir.boolValue, !FS.isSymlink(path),
                      !e.hasPrefix(".") else { continue }
                dsWalkHome(path, depth + 1)
            }
        }
        dsWalkHome(home, 0)


        // ---- 外置盘缓存：只扫已在 Papack 里添加的外置盘的
        // 应用路径与数据路径（核心功能延伸）。只认明确的缓存/
        // 日志/临时子目录、.DS_Store、框架旧版本；整应用、整
        // 主数据、WebKit/HTTPStorages/容器本体、Local/Session
        // Storage、IndexedDB、聊天与登录存储绝不整项列入，
        // 只往里找缓存子目录。记号与记录文件不碰。
        for profile in externalProfiles {
            let cacheNames: Set<String> = ["cache", "caches", "gpucache",
                "code cache", "cacheddata", "cachestorage", "media cache",
                "crashpad"]
            let cautiousNames: Set<String> = ["sentry", "telemetry",
                "updates", "staging"]
            let logNames: Set<String> = ["logs", "log"]
            let tmpNames: Set<String> = ["tmp", "temp"]
            let skipNames: Set<String> = [".papack-markers",
                "local storage", "session storage", "indexeddb",
                "blob_storage", "websitedata", "preferences",
                "cookies", "keychains"]
            func extWalk(_ dir: String, _ depth: Int, _ maxDepth: Int,
                         _ program: String) {
                guard depth <= maxDepth else { return }
                for e in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() {
                    let path = dir + "/" + e
                    let low = e.lowercased()
                    if e == ".papack-records.json" || skipNames.contains(low) {
                        continue
                    }
                    if FS.isSymlink(path) { continue }
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: path, isDirectory: &isDir)
                    else { continue }
                    let prog = program.isEmpty ? e : program
                    if e == ".DS_Store" {
                        add("外置盘缓存", profile.name + " · " + prog + " · .DS_Store",
                            path, 0, "外置盘 " + profile.name + " 文件夹视图记录，删后自动重建",
                            minSize: 0, reason: "外置盘 .DS_Store，默认勾选")
                        continue
                    }
                    if isDir.boolValue {
                        if e.hasSuffix(".app") {
                            // 应用本体不碰，只清框架旧版本（保留最新）。
                            let fw = path + "/Contents/Frameworks"
                            for f in (try? fm.contentsOfDirectory(atPath: fw)) ?? []
                            where f.hasSuffix(".framework") {
                                oldVersions("外置盘缓存",
                                            fw + "/" + f + "/Versions",
                                            profile.name + " · " + e + " " + f,
                                            "外置盘应用框架旧版本")
                            }
                            continue
                        }
                        if cacheNames.contains(low) || logNames.contains(low)
                            || tmpNames.contains(low) || cautiousNames.contains(low) {
                            let level = cautiousNames.contains(low) ? 1 : 0
                            add("外置盘缓存",
                                profile.name + " · " + prog + " · " + e,
                                path, level,
                                "外置盘 " + profile.name + " 已迁移数据里的"
                                    + (logNames.contains(low) ? "日志"
                                       : tmpNames.contains(low) ? "临时文件"
                                       : cautiousNames.contains(low) ? "更新/遥测残留（谨慎）"
                                       : "缓存")
                                    + "，可重建；主数据与登录不碰",
                                reason: "已添加外置盘路径内的明确缓存/日志/临时目录，默认勾选")
                            continue   // 整目录已列，不再往里重复列
                        }
                        extWalk(path, depth + 1, maxDepth, prog)
                    } else if [".log", ".tmp", ".part", ".crdownload",
                               ".download", ".partial"]
                        .contains(where: { low.hasSuffix($0) }) {
                        let partial = [".part", ".crdownload", ".download",
                                       ".partial"].contains(
                                        where: { low.hasSuffix($0) })
                        add("外置盘缓存", profile.name + " · " + prog + " · " + e,
                            path, 1,
                            partial
                                ? "外置盘 " + profile.name + " 未下载完残留，确认不续传再删，须手动勾"
                                : "外置盘 " + profile.name + " 日志/临时文件",
                            tier: partial ? 2 : 1,
                            reason: partial
                                ? "用户文件（外置盘未下载完残留，可能还要续传）不预选，须手动确认"
                                : "外置盘日志/临时文件，默认勾选")
                    }
                }
            }
            for root in [profile.dataFolder, profile.appFolder] {
                var isDir: ObjCBool = false
                guard root.hasPrefix("/Volumes/"),
                      fm.fileExists(atPath: root, isDirectory: &isDir),
                      isDir.boolValue, !FS.isSymlink(root),
                      !FS.isDangerousRemovalPath(root) else { continue }
                extWalk(root, 0, root == profile.dataFolder ? 7 : 3, "")
            }
        }

        // ---- 外置卷废纸篓 ----
        let uid = String(getuid())
        for vol in (try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? [] {
            let trashDir = "/Volumes/" + vol + "/.Trashes/" + uid
            children("废纸篓", trashDir, 0,
                     "外置卷 " + vol + " 废纸篓，彻底删除、不可恢复",
                     permanent: true, minSize: 0,
                     namePrefix: vol + " 废纸篓 · ")
        }

        // 废纸篓: already-trashed items. Emptying is permanent and
        // the confirmation dialog says so; badge is 可清, not red.
        children("废纸篓", home + "/.Trash", 0,
                 "已在废纸篓，清理后彻底删除、不可恢复", permanent: true, minSize: 0)

        // 构建产物 (opt-in scan): project build output with a
        // sibling project marker; idle over 7 days pre-ticked,
        // used within 7 days tier 2 manual.
        if includeBuild {
            let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
            let markers: [String: [String]] = [
                "node_modules": ["package.json"],
                ".next": ["package.json"], ".nuxt": ["package.json"],
                ".turbo": ["package.json"], "dist": ["package.json"],
                "target": ["Cargo.toml", "pom.xml", "build.gradle",
                           "build.gradle.kts"],
                ".build": ["Package.swift"],
                "Pods": ["Podfile"],
                "build": ["build.gradle", "build.gradle.kts",
                          "CMakeLists.txt", "package.json"],
                "venv": ["requirements.txt", "pyproject.toml", "setup.py"],
                ".venv": ["requirements.txt", "pyproject.toml", "setup.py"],
                "__pycache__": [],
                ".pytest_cache": ["pyproject.toml", "pytest.ini", "setup.cfg"],
                ".mypy_cache": ["pyproject.toml", "mypy.ini", "setup.cfg"],
                ".gradle": ["build.gradle", "build.gradle.kts",
                            "settings.gradle", "settings.gradle.kts"],
                "coverage": ["package.json"],
                ".angular": ["angular.json"],
                "DerivedData": [],
            ]
            let skipDirs: Set<String> = ["Library", ".Trash", "Downloads",
                "Pictures", "Movies", "Music", ".cache", "node_modules",
                ".git", "Applications"]
            var found = 0
            func walk(_ dir: String, _ depth: Int) {
                guard depth <= 4, found < 2000 else { return }
                for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                    if e.hasPrefix(".") && markers[e] == nil { continue }
                    let path = dir + "/" + e
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: path, isDirectory: &isDir),
                          isDir.boolValue, !FS.isSymlink(path) else { continue }
                    if let marks = markers[e],
                       marks.isEmpty || marks.contains(where: { fm.fileExists(atPath: dir + "/" + $0) }) {
                        let mtime = (try? fm.attributesOfItem(
                            atPath: path))?[.modificationDate] as? Date
                        if let mtime {
                            found += 1
                            let recent = mtime >= weekAgo
                            add("构建产物", e + "（" + (dir as NSString).lastPathComponent + "）",
                                path, 1,
                                recent ? "项目构建产物，近 7 天用过，默认不勾；删后重新构建即可"
                                       : "项目构建产物，超过 7 天未动；删后重新构建即可",
                                minSize: 1024 * 1024,
                                tier: recent ? 2 : 0,
                                reason: recent
                                    ? "近 7 天用过，不预选，须手动勾"
                                    : "超过 7 天未动的构建产物，默认勾选")
                        }
                        continue   // never descend into build output
                    }
                    if !skipDirs.contains(e) { walk(path, depth + 1) }
                }
            }
            walk(home + "/Documents", 0)
            walk(home + "/Desktop", 0)
            // Direct project folders in home, one level only via walk
            // depth from home would wander Library etc. -- skipDirs
            // covers those, depth cap covers the rest.
            walk(home, 2)
        }

        return items.sorted {
            let a = categoryOrder.firstIndex(of: $0.category) ?? 99
            let b = categoryOrder.firstIndex(of: $1.category) ?? 99
            return a != b ? a < b : $0.size > $1.size
        }
    }

    /// Remove one scanned item PERMANENTLY: direct delete, never
    /// Trash, no undo, space freed immediately. Admin prompt only
    /// for needsAdmin items the user ticked by hand.
    /// All pre-delete re-verification guards stay: whitelist /
    /// read-only / chat / account-sync-login / symlink / protected
    /// path / kept-copy / duplicate-hash / empty-shell still-empty
    /// / TOCTOU size+mtime vs scan time.
    static func remove(_ item: CleanupItem,
                       home: String = NSHomeDirectory()) -> (Bool, String) {
        let fm = FileManager.default
        let path = item.path
        if item.readOnly { return (false, "只读提示项，不删除，未动") }
        if isWhitelisted(path, in: whitelist()) {
            return (false, "已在白名单，未动")
        }
        let parent = (path as NSString).deletingLastPathComponent
        let inTrash = parent == home + "/.Trash"
            || (parent.contains("/.Trashes/")
                && parent.hasPrefix("/Volumes/"))
        if isChatData(path, name: item.name), !inTrash {
            return (false, "聊天记录相关，不列不删，未动")
        }
        // MobileSync/Backup (iOS device backup) is listable as a
        // manual-tick 慎删 item; "sync" in its path must not block
        // a deletion the user explicitly ticked.
        let deviceBackup = path.hasPrefix(
            home + "/Library/Application Support/MobileSync/Backup/")
        if isAccountSyncLogin(path), !inTrash, !deviceBackup {
            return (false, "账号同步登录相关，不列不删，未动")
        }
        if !item.verifyPath.isEmpty,
           !fm.fileExists(atPath: item.verifyPath) {
            return (false, "保留件/最新版已不在，复验不过，未动")
        }
        if !item.verifyHash.isEmpty,
           FS.sha256(ofFile: path) != item.verifyHash {
            return (false, "文件内容已变化，复验不过，未动")
        }
        let brokenLink = item.category == "失效别名与插件"
            && FS.isSymlink(path) && !fm.fileExists(atPath: path)
        if FS.isSymlink(path), !brokenLink {
            return (false, "是符号链接（已迁移数据），未动")
        }
        if FS.isDangerousRemovalPath(path) {
            return (false, "受保护路径，未动")
        }
        if !fm.fileExists(atPath: path), !brokenLink {
            return (true, "已不存在")
        }
        if item.permanent {
            guard inTrash else {
                return (false, "不在废纸篓里，拒绝删除")
            }
        } else {
            let tmp = NSTemporaryDirectory()
            let inBundleOld = path.hasPrefix("/Applications/")
                && path.contains(".app/Contents/Frameworks/")
                && path.contains("/Versions/")
                && (path as NSString).lastPathComponent != "Current"
            let inExternal = item.category == "外置盘缓存"
                && isExternalCleanupPath(path)
            guard path.hasPrefix(home + "/") || path.hasPrefix(tmp)
                    || path.hasPrefix("/private/tmp/")
                    || path.hasPrefix("/tmp/")
                    || inBundleOld || inExternal else {
                return (false, "不在扫描范围内，未动")
            }
        }
        // 空容器壳复验：扫描后出现真实文件或符号链接（已迁移
        // 骨架）就拒绝。仍空时元数据/.DS_Store 的大小抖动不
        // 算变化，跳过下面的 size 复核（仍空是更强的保证）。
        // 标记丢失时按类别+名称+路径形态兜底识别。
        let shellItem = item.emptyContainerShell
            || (item.category == "孤儿服务与空壳"
                && item.name.hasPrefix("空容器壳 ")
                && path.hasPrefix(home + "/Library/Containers/")
                && !path.dropFirst(
                    (home + "/Library/Containers/").count)
                    .contains("/"))
        if shellItem {
            guard isEmptyContainerShell(path) else {
                return (false, "空容器壳复验不过：内部已有真实文件或符号链接（可能是已迁移骨架），未动；请重新扫描")
            }
        } else if !brokenLink || item.scanMtime != nil {
            // TOCTOU：与扫描时 size/mtime 复核，变了拒绝（见
            // changeSinceScan 的分级规则）。断链只比 mtime。
            var isDir: ObjCBool = false
            _ = fm.fileExists(atPath: path, isDirectory: &isDir)
            let curMtime = (try? fm.attributesOfItem(atPath: path))?[
                .modificationDate] as? Date
            if let why = changeSinceScan(
                isDirectory: isDir.boolValue && !brokenLink,
                isSymlink: brokenLink,
                sizeKnown: item.sizeKnown, scanSize: item.size,
                currentSize: brokenLink ? nil
                    : FS.allocatedSize(path),
                scanMtime: item.scanMtime, currentMtime: curMtime) {
                return (false, why)
            }
        }
        // 手动勾选的无权限项：弹一次管理员密码删完（默认勾选
        // 永不含这类项，见扫描 needsAdminToRemove）。
        if item.needsAdmin || needsAdminToRemove(path) {
            let (ok, msg) = FS.adminShell(
                "rm -rf " + FS.shellQuote(path))
            if ok, !fm.fileExists(atPath: path), !FS.isSymlink(path) {
                return (true, "已彻底删除（管理员权限，不可恢复，空间已释放）")
            }
            if !fm.fileExists(atPath: path), !FS.isSymlink(path) {
                return (true, "已彻底删除（原件已不在）")
            }
            return (false, msg.isEmpty
                ? "管理员删除未完成（可能取消了密码），未动" : msg)
        }
        do {
            try fm.removeItem(atPath: path)
        } catch {
            if !fm.fileExists(atPath: path), !FS.isSymlink(path) {
                return (true, "已彻底删除（原件已不在）")
            }
            return (false, error.localizedDescription)
        }
        return (fm.fileExists(atPath: path) || FS.isSymlink(path))
            ? (false, "删除后仍在")
            : (true, "已彻底删除（不可恢复，空间已释放）")
    }

}


/// Optional maintenance commands, listed in 一键清理 but NEVER
/// ticked by default: the user ticks one manually, reads the
/// problem note, and confirms. Admin ones pop the macOS admin
/// password prompt only because the user ticked them by hand;
/// the file cleanup itself never does.
struct CleanupAction: Identifiable {
    var id: String
    var title: String
    var command: String        // shown verbatim
    var note: String           // the problem / side effect, plainly
    var needsAdmin: Bool
    var argv: [String] = []    // non-admin: direct exec, no shell
    var shell: String = ""     // admin: run via admin prompt
    var available: Bool {
        if id == "brew" {
            return FS.exists("/opt/homebrew/bin/brew")
                || FS.exists("/usr/local/bin/brew")
        }
        if id == "docker" {
            return FS.exists("/usr/local/bin/docker")
                || FS.exists("/opt/homebrew/bin/docker")
                || FS.exists("/Applications/Docker.app")
        }
        return true
    }
    static let all: [CleanupAction] = [
        CleanupAction(
            id: "spotlight", title: "删除并重建 Spotlight 索引",
            command: "mdutil -X / && mdutil -E /",
            note: "问题：重建期间 Spotlight 搜索不全甚至搜不到，索引重建要几十分钟到几小时、吃 CPU 和磁盘；索引最后还会长回原来大小，省不了长期空间。只在搜索明显坏了（搜不到、结果乱）时才值得。需要管理员密码。",
            needsAdmin: true, shell: "mdutil -X / && mdutil -E /"),
        CleanupAction(
            id: "quicklook", title: "重置 QuickLook 缩略图缓存",
            command: "qlmanage -r cache",
            note: "问题：访达预览/缩略图要重新生成，第一次打开文件夹会慢、图标先空白后逐个出现。只在预览图错乱、不更新时值得。",
            needsAdmin: false, argv: ["/usr/bin/qlmanage", "-r", "cache"]),
        CleanupAction(
            id: "fontcache", title: "清除字体缓存",
            command: "atsutil databases -remove",
            note: "问题：字体列表要重建，已打开的应用可能要重启才认新字体；只在字体显示错乱、装了字体不出现时值得。",
            needsAdmin: false, argv: ["/usr/bin/atsutil", "databases", "-remove"]),
        CleanupAction(
            id: "launchservices", title: "重建 LaunchServices 登记（打开方式）",
            command: "lsregister -kill -r -domain local -domain user",
            note: "问题：右键「打开方式」列表重建，个别文件类型的默认打开应用可能被重置回系统默认，要重新选；重建期间打开应用可能短暂变慢。只在打开方式重复、指向已删应用时值得。",
            needsAdmin: false,
            argv: ["/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                   "-kill", "-r", "-domain", "local", "-domain", "user"]),
        CleanupAction(
            id: "dns", title: "刷新 DNS 缓存",
            command: "dscacheutil -flushcache && killall -HUP mDNSResponder",
            note: "问题：刷新瞬间域名要重新解析，网页/代理连接可能短暂卡一下；不省空间。只在改了 DNS 或域名解析明显不对时值得。需要管理员密码。",
            needsAdmin: true,
            shell: "dscacheutil -flushcache; killall -HUP mDNSResponder"),
        CleanupAction(
            id: "simulator", title: "删除不可用的模拟器设备",
            command: "xcrun simctl delete unavailable",
            note: "问题：旧 Xcode 留下的不可用模拟器设备连同里面的数据一起删，不可恢复；当前能用的模拟器不动。",
            needsAdmin: false, argv: ["/usr/bin/xcrun", "simctl", "delete", "unavailable"]),
        CleanupAction(
            id: "snapshots", title: "删除本地 Time Machine 快照",
            command: "tmutil deletelocalsnapshots /",
            note: "问题：本地快照删了就不能再从快照恢复旧文件，不可恢复；释放的空间可能延迟到系统整理后才显示。需要管理员密码。",
            needsAdmin: true, shell: "tmutil deletelocalsnapshots /"),
        CleanupAction(
            id: "systemdeep", title: "系统级深度清理（缓存/日志/诊断）",
            command: "清理 /Library/Caches、/Library/Logs、/Library/Updates、诊断与电源日志",
            note: "问题：系统缓存删后自动重建，第一次打开相关功能会慢；诊断日志删了就查不了过去的崩溃/电源记录。需要管理员密码。",
            needsAdmin: true,
            shell: "find /Library/Caches /Library/Logs /Library/Updates /private/var/db/diagnostics /private/var/db/powerlog -mindepth 1 -maxdepth 2 -exec rm -rf {} + 2>/dev/null; true"),
        CleanupAction(
            id: "systemgpu", title: "系统 GPU/Metal 与图标服务缓存",
            command: "清理 /private/var/folders 下 GPU/Metal/iconservices 缓存",
            note: "问题：图标与图形缓存要重建，访达图标先空白后逐个出现、应用首次启动编译着色器会慢。需要管理员密码。",
            needsAdmin: true,
            shell: "find /private/var/folders -maxdepth 4 -type d \\( -name '*GPU*' -o -name '*Metal*' -o -name 'com.apple.iconservices*' \\) -exec rm -rf {} + 2>/dev/null; true"),
        CleanupAction(
            id: "orphansystem", title: "孤儿系统服务（LaunchDaemons/Agents）",
            command: "列出并清理指向已删程序的 /Library 启动服务",
            note: "问题：只删程序文件已不存在的服务 plist；若程序只是暂时在未挂载的外置盘上，删了要重装才恢复。需要管理员密码。",
            needsAdmin: true,
            // Only ABSOLUTE program paths are judged: a relative
            // name (open/sh/python3, resolved via PATH at launch)
            // tested with [ ! -e ] in the cwd would always look
            // missing and delete a valid service.
            shell: "for f in /Library/LaunchAgents/*.plist /Library/LaunchDaemons/*.plist; do [ -f \"$f\" ] || continue; p=$(/usr/libexec/PlistBuddy -c 'Print :Program' \"$f\" 2>/dev/null || /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' \"$f\" 2>/dev/null); case \"$p\" in /*) [ ! -e \"$p\" ] && rm -f \"$f\";; esac; done; true"),
        CleanupAction(
            id: "brew", title: "Homebrew 清理旧版本与下载缓存",
            command: "brew cleanup -s",
            note: "问题：旧版本软件包和下载缓存删掉后，想回退旧版本要重新下载编译；当前版本不动。",
            needsAdmin: false, argv: ["brew", "cleanup", "-s"]),
        CleanupAction(
            id: "docker", title: "Docker 清理未用镜像/容器/网络",
            command: "docker system prune -f",
            note: "问题：已停止的容器、没在用的镜像和网络直接删，不可恢复（数据卷不动）；要用时重新拉取/构建。Docker 没运行时会失败并如实报告。",
            needsAdmin: false, argv: ["docker", "system", "prune", "-f"]),
    ]
    func run() -> (Bool, String) {
        if needsAdmin {
            let (ok, msg) = FS.adminShell(shell)
            return (ok, ok ? "完成" : "未完成（可能取消了管理员密码）：\(msg)")
        }
        var exe = argv[0]
        if !exe.hasPrefix("/") {
            for cand in ["/opt/homebrew/bin/" + exe, "/usr/local/bin/" + exe]
            where FS.exists(cand) { exe = cand; break }
        }
        let (code, out) = FS.run(exe, Array(argv.dropFirst()))
        let tail = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return (code == 0, code == 0 ? "完成"
                : "失败（退出码 \(code)）：\(String(tail.suffix(300)))")
    }
}

