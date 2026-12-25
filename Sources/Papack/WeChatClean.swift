import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

// MARK: - 微信专清 (own implementation; category/time ideas only,
// no third-party code). Auto-detects WeChat 4.x accounts under
// xwechat_files (plus legacy 3.x MessageTemp leftovers), groups
// chat media by type + month with an age filter, and lists
// mini-program / web / emoticon caches separately. Chat databases
// (db_storage), config, login, mmkv, favorites and backups are
// NEVER listed and NEVER deleted; text records stay untouched.
// Media buckets are never pre-ticked (they are chat content: the
// user ticks by month after seeing sizes); only plain caches are.
// Removal moves files to the Trash (recoverable), re-validated
// per file against the WeChat container root and banned segments.
// While WeChat is running nothing is pre-ticked and trash() hard-
// refuses: quit WeChat and rescan first.

struct WeChatBucket: Identifiable {
    var id: String
    var category: String
    var account: String
    var label: String
    var paths: [String]
    var size: Int64
    var level: Int          // 0 可清 / 1 谨慎 / 2 慎删
    var defaultTicked: Bool
    var note: String
}


/// Shared scan/trash guards for 微信专清 / QQ专清. Banned-segment
/// matching is case-insensitive (Backup/backup, Config/config...),
/// symlinked directories are never descended into, and trash
/// re-validates the symlink-resolved path stays inside an allowed
/// root, so a parent symlink cannot redirect deletion outside.
enum SocialClean {
    /// Banned-segment match is compound-aware: a segment equal to
    /// a banned name OR starting with it plus a separator counts
    /// (Cookies-journal, Login Data-journal, db_storage.bak), and
    /// any *-journal / *-wal / *-shm file is protected whatever
    /// its base name. Plain cache dirs (Cache, Code Cache,
    /// GPUCache) match none of these and stay clearable.
    /// `exemptPrefix` strips one explicitly allowed root (WeChat
    /// all_users/head_imgs avatar cache) before segment matching;
    /// banned names/exts INSIDE it are still banned.
    static func isBanned(_ path: String, segments: Set<String>,
                         exts: Set<String>,
                         exemptPrefix: String? = nil) -> Bool {
        let lower = Set(segments.map { $0.lowercased() })
        var effective = path
        if let exemptPrefix,
           path == exemptPrefix || path.hasPrefix(exemptPrefix + "/") {
            effective = String(path.dropFirst(exemptPrefix.count))
        }
        let parts = effective.split(separator: "/").map { $0.lowercased() }
        if parts.contains(where: { part in
            lower.contains { seg in
                part == seg || part.hasPrefix(seg + "-")
                    || part.hasPrefix(seg + ".")
                    || part.hasPrefix(seg + "_")
                    || part.hasPrefix(seg + " ")
            }
        }) { return true }
        if let last = parts.last,
           ["-journal", "-wal", "-shm"].contains(
               where: { last.hasSuffix($0) }) { return true }
        let ext = (path as NSString).pathExtension.lowercased()
        return exts.contains(ext)
    }
    static func files(under root: String, olderThanDays days: Int,
                      segments: Set<String>, exts: Set<String>,
                      exemptRoot: Bool = false)
        -> [(path: String, size: Int64, mtime: Date)] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root), !FS.isSymlink(root) else { return [] }
        let cutoff = days > 0
            ? Date().addingTimeInterval(-Double(days) * 86400) : Date.distantFuture
        var out: [(String, Int64, Date)] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey,
                                      .fileSizeKey, .totalFileAllocatedSizeKey,
                                      .contentModificationDateKey]
        guard let en = fm.enumerator(at: URL(fileURLWithPath: root),
                                     includingPropertiesForKeys: keys,
                                     options: [.skipsHiddenFiles]) else { return [] }
        for case let url as URL in en {
            let name = url.lastPathComponent
            if isBanned(name, segments: segments, exts: exts) {
                en.skipDescendants(); continue
            }
            guard let vals = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if vals.isSymbolicLink == true {
                en.skipDescendants(); continue
            }
            guard vals.isRegularFile == true else { continue }
            let path = url.path
            if isBanned(path, segments: segments, exts: exts,
                        exemptPrefix: exemptRoot ? root : nil) { continue }
            let mtime = vals.contentModificationDate ?? .distantPast
            if days > 0, mtime > cutoff { continue }
            let size = Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
            out.append((path, size, mtime))
        }
        return out
    }
    static func monthLabel(path: String, mtime: Date) -> String {
        for part in path.split(separator: "/") {
            let t = String(part)
            if t.count == 7, t[t.index(t.startIndex, offsetBy: 4)] == "-",
               Int(t.prefix(4)) != nil, Int(t.suffix(2)) != nil,
               (1...12).contains(Int(t.suffix(2)) ?? 0) {
                return t
            }
        }
        // Fixed Gregorian + POSIX locale: the user's calendar
        // (Buddhist/Japanese era years) or locale must not shift
        // the yyyy-MM bucket label away from path month folders.
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM"
        return df.string(from: mtime)
    }
    static func trash(paths: [String], roots: [String],
                      segments: Set<String>, exts: Set<String>,
                      label: String, exemptPrefixes: [String] = [])
        -> (ok: Int, okSize: Int64, fails: [String]) {
        var ok = 0; var okSize: Int64 = 0; var fails: [String] = []
        let resolvedRoots = roots.map {
            ($0 as NSString).resolvingSymlinksInPath
        }
        for path in paths {
            guard roots.contains(where: { path.hasPrefix($0 + "/") }) else {
                fails.append("\(path)：不在\(label)数据目录内，未动"); continue
            }
            let resolved = (path as NSString).resolvingSymlinksInPath
            guard resolvedRoots.contains(where: { resolved.hasPrefix($0 + "/") }) else {
                fails.append("\(path)：链接指向\(label)目录外，未动"); continue
            }
            let exempt = exemptPrefixes.first(
                where: { path.hasPrefix($0 + "/") })
            if isBanned(path, segments: segments, exts: exts,
                        exemptPrefix: exempt) {
                fails.append("\(path)：受保护数据，未动"); continue
            }
            if FS.isSymlink(path) {
                fails.append("\(path)：是符号链接，未动"); continue
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
                  !isDir.boolValue else {
                fails.append("\((path as NSString).lastPathComponent)：已不存在或不是文件，未动")
                continue
            }
            let size = FS.allocatedSize(path)
            let (done, msg) = FS.trashItem(path)
            if done { ok += 1; okSize += size }
            else { fails.append("\((path as NSString).lastPathComponent)：\(msg)") }
        }
        return (ok, okSize, fails)
    }
}

enum WeChatScanner {
    static let categoryOrder = ["聊天图片", "聊天视频", "聊天文件", "语音消息",
                                "小程序缓存", "网页缓存", "表情包缓存",
                                "头像缓存", "日志与崩溃", "临时文件", "旧版微信残留"]
    static func categoryIcon(_ category: String) -> String {
        switch category {
        case "聊天图片": return "photo.on.rectangle"
        case "聊天视频": return "film"
        case "聊天文件": return "doc"
        case "语音消息": return "waveform"
        case "小程序缓存": return "square.grid.2x2"
        case "网页缓存": return "globe"
        case "表情包缓存": return "face.smiling"
        case "头像缓存": return "person.crop.circle"
        case "日志与崩溃": return "doc.text"
        case "临时文件": return "clock"
        default: return "archivebox"
        }
    }
    static func categoryNote(_ category: String) -> String {
        switch category {
        case "聊天图片": return "聊天里收发的图片文件，文字记录保留，清后图片需重新下载"
        case "聊天视频": return "聊天里收发的视频文件，文字记录保留，清后视频需重新下载"
        case "聊天文件": return "聊天里收发的文件，文字记录保留，清后文件需重新下载"
        case "语音消息": return "聊天语音文件，文字记录保留，清后语音听不了"
        case "小程序缓存": return "小程序/搜索运行时缓存，清后打开小程序需重新加载"
        case "网页缓存": return "微信内网页缓存，不碰登录与账号"
        case "表情包缓存": return "表情包图片缓存，用到时重新下载"
        case "头像缓存": return "好友头像图片缓存，用到时重新下载"
        case "日志与崩溃": return "微信日志与崩溃报告，可清"
        case "临时文件": return "微信临时文件与容器缓存，可清"
        default: return "旧版微信（3.x）残留媒体，确认不用了再手动勾"
        }
    }
    static var containerRoot: String {
        NSHomeDirectory() + "/Library/Containers/com.tencent.xinWeChat"
    }
    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.tencent.xinWeChat").isEmpty
    }
    /// Path segments that must never be listed or deleted.
    static let bannedSegments: Set<String> = [
        "db_storage", "config", "login", "mmkv", "all_users", "Backup",
        "favorite", "resource", "brand_service_box", "sns", "sqlite",
        "udr", "xplugin", "ilink", "net", "loader", "magicdy",
        "migrate", "cookies", "local storage", "session storage",
        "indexeddb", "webstorage", "trust tokens", "device_uuid_0",
        // xweb (embedded Chromium) persistence: login/cookie/web
        // data stores and their -journal companions (compound
        // match in SocialClean.isBanned). xweb Cache/Code Cache/
        // GPUCache dirs match none of these and stay clearable.
        "login data", "web data", "visited links",
        "network persistent state", "dips", "preferences",
        "secure preferences", "history", "favicons", "shortcuts",
        "top sites",
    ]
    static let bannedExts: Set<String> = [
        "db", "sqlite", "sqlite3", "db-wal", "db-shm", "key", "pem",
        // pathExtension of x.db-wal is "wal", of x.db-journal is
        // "journal": the bare suffixes are what actually match.
        "wal", "shm", "journal",
    ]
    static func isBanned(_ path: String) -> Bool {
        SocialClean.isBanned(path, segments: bannedSegments, exts: bannedExts)
    }
    /// 4.x accounts: xwechat_files/<account> with msg/ or db_storage/.
    static func accounts() -> [(name: String, path: String)] {
        let base = containerRoot + "/Data/Documents/xwechat_files"
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: base) else { return [] }
        return names.sorted().compactMap { name in
            guard name != "all_users", name != "Backup" else { return nil }
            let path = base + "/" + name
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                  fm.fileExists(atPath: path + "/msg")
                    || fm.fileExists(atPath: path + "/db_storage")
            else { return nil }
            return (name, path)
        }
    }

    private struct Acc {
        var category: String; var account: String; var label: String
        var paths: [String] = []; var size: Int64 = 0
        var level: Int; var ticked: Bool; var note: String
    }

    private static func files(under root: String, olderThanDays days: Int)
        -> [(path: String, size: Int64, mtime: Date)] {
        // all_users is banned as a segment, which used to make the
        // all_users/head_imgs avatar-cache scan dead code. Exempt
        // exactly that root; everything else under all_users and
        // banned names inside head_imgs stay protected.
        let exempt = root.hasSuffix("/xwechat_files/all_users/head_imgs")
        return SocialClean.files(under: root, olderThanDays: days,
                                 segments: bannedSegments,
                                 exts: bannedExts, exemptRoot: exempt)
    }
    private static func monthLabel(path: String, mtime: Date) -> String {
        SocialClean.monthLabel(path: path, mtime: mtime)
    }

    static func scan(days: Int) -> (buckets: [WeChatBucket], accounts: [String]) {
        let days = min(max(days, 0), 3650)
        var accs: [String: Acc] = [:]
        var seenPaths: Set<String> = []
        func add(category: String, account: String, label: String,
                 path: String, size: Int64, level: Int, ticked: Bool,
                 note: String) {
            guard seenPaths.insert(path).inserted else { return }
            let key = category + "|" + account + "|" + label
            if accs[key] == nil {
                accs[key] = Acc(category: category, account: account,
                                label: label, level: level, ticked: ticked,
                                note: note)
            }
            accs[key]?.paths.append(path)
            accs[key]?.size += size
        }
        let docs = containerRoot + "/Data/Documents"
        let accts = accounts()
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "heic",
                                      "webp", "bmp", "tiff", "dat"]
        let videoExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv"]
        let audioExts: Set<String> = ["amr", "silk", "mp3", "m4a", "wav", "aac"]
        for acct in accts {
            // Chat media by type + month, age-filtered. Never pre-ticked.
            for f in files(under: acct.path + "/msg/attach", olderThanDays: days) {
                let ext = (f.path as NSString).pathExtension.lowercased()
                // Unknown extensions are NOT assumed to be images:
                // they go to 聊天文件 (conservative note, still
                // manual-tick) instead of the re-downloadable
                // image bucket.
                let cat = videoExts.contains(ext) ? "聊天视频"
                    : audioExts.contains(ext) ? "语音消息"
                    : imageExts.contains(ext) ? "聊天图片" : "聊天文件"
                add(category: cat, account: acct.name,
                    label: monthLabel(path: f.path, mtime: f.mtime),
                    path: f.path, size: f.size, level: 1, ticked: false,
                    note: categoryNote(cat))
            }
            for f in files(under: acct.path + "/msg/video", olderThanDays: days) {
                add(category: "聊天视频", account: acct.name,
                    label: monthLabel(path: f.path, mtime: f.mtime),
                    path: f.path, size: f.size, level: 1, ticked: false,
                    note: categoryNote("聊天视频"))
            }
            for f in files(under: acct.path + "/msg/file", olderThanDays: days) {
                add(category: "聊天文件", account: acct.name,
                    label: monthLabel(path: f.path, mtime: f.mtime),
                    path: f.path, size: f.size, level: 1, ticked: false,
                    note: categoryNote("聊天文件"))
            }
            for f in files(under: acct.path + "/business/emoticon", olderThanDays: 0) {
                add(category: "表情包缓存", account: acct.name, label: "全部",
                    path: f.path, size: f.size, level: 0, ticked: true,
                    note: categoryNote("表情包缓存"))
            }
            for sub in ["temp", "cache"] {
                for f in files(under: acct.path + "/" + sub, olderThanDays: 0) {
                    add(category: "临时文件", account: acct.name, label: "全部",
                        path: f.path, size: f.size, level: 0, ticked: true,
                        note: categoryNote("临时文件"))
                }
            }
            // Ad / editor web caches and performance logs: plain
            // re-downloadable cache, default ticked like web cache.
            for sub in ["business/ad", "business/xeditor"] {
                for f in files(under: acct.path + "/" + sub, olderThanDays: 0) {
                    add(category: "网页缓存", account: acct.name, label: "全部",
                        path: f.path, size: f.size, level: 0, ticked: true,
                        note: categoryNote("网页缓存"))
                }
            }
            for f in files(under: acct.path + "/business/InputTemp", olderThanDays: 0) {
                add(category: "临时文件", account: acct.name, label: "全部",
                    path: f.path, size: f.size, level: 0, ticked: true,
                    note: categoryNote("临时文件"))
            }
            for f in files(under: acct.path + "/apm_record", olderThanDays: 0) {
                add(category: "日志与崩溃", account: acct.name, label: "全部",
                    path: f.path, size: f.size, level: 0, ticked: true,
                    note: categoryNote("日志与崩溃"))
            }
        }
        // App-level caches (not per account).
        let appCaches: [(String, String, Int, Bool)] = [
            // (path, category, level, defaultTicked)
            (docs + "/app_data/radium/cache", "小程序缓存", 1, false),
            (docs + "/app_data/radium/web", "网页缓存", 0, true),
            (docs + "/app_data/radium/xeditor/cache", "网页缓存", 0, true),
            (docs + "/app_data/radium/xfile/cache", "网页缓存", 0, true),
            (docs + "/app_data/log", "日志与崩溃", 0, true),
            (docs + "/app_data/crashinfo", "日志与崩溃", 0, true),
            (docs + "/app_data/radium/crashpad", "日志与崩溃", 0, true),
            (containerRoot + "/Data/tmp", "临时文件", 0, true),
            (containerRoot + "/Data/Library/Caches/com.tencent.xinWeChat",
             "临时文件", 0, true),
            (docs + "/xwechat_files/all_users/head_imgs",
             "头像缓存", 0, true),
        ]
        for (root, cat, level, ticked) in appCaches {
            for f in files(under: root, olderThanDays: 0) {
                add(category: cat, account: "微信", label: "全部",
                    path: f.path, size: f.size, level: level, ticked: ticked,
                    note: categoryNote(cat))
            }
        }
        // Mini-program runtime caches per radium user. applet/data,
        // applet/packages and mmkv are data, never listed.
        let radiumUsers = docs + "/app_data/radium/users"
        if let users = try? FileManager.default.contentsOfDirectory(atPath: radiumUsers) {
            for user in users {
                for sub in ["xworker", "applet/codecache", "applet/icon", "applet/publicLib"] {
                    for f in files(under: radiumUsers + "/" + user + "/" + sub,
                                   olderThanDays: 0) {
                        add(category: "小程序缓存", account: "微信", label: "全部",
                            path: f.path, size: f.size, level: 1, ticked: false,
                            note: categoryNote("小程序缓存"))
                    }
                }
            }
        }
        for acct in accts {
            for f in files(under: acct.path + "/business/xweb", olderThanDays: 0) {
                add(category: "网页缓存", account: "微信", label: "全部",
                    path: f.path, size: f.size, level: 0, ticked: true,
                    note: categoryNote("网页缓存"))
            }
        }
        // Legacy 3.x leftovers: MessageTemp media only, manual tick.
        let legacyBase = containerRoot
            + "/Data/Library/Application Support/com.tencent.xinWeChat"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: legacyBase) {
            for version in versions {
                let vPath = legacyBase + "/" + version
                guard let names = try? FileManager.default
                    .contentsOfDirectory(atPath: vPath) else { continue }
                for name in names {
                    let temp = vPath + "/" + name + "/Message/MessageTemp"
                    for f in files(under: temp, olderThanDays: days) {
                        add(category: "旧版微信残留", account: name,
                            label: monthLabel(path: f.path, mtime: f.mtime),
                            path: f.path, size: f.size, level: 2, ticked: false,
                            note: categoryNote("旧版微信残留"))
                    }
                }
            }
        }
        let running = isRunning
        let buckets = accs.values
            .filter { $0.size > 0 }
            .map { WeChatBucket(id: $0.category + "|" + $0.account + "|" + $0.label,
                                category: $0.category, account: $0.account,
                                label: $0.label, paths: $0.paths.sorted(),
                                size: $0.size, level: $0.level,
                                defaultTicked: $0.ticked && !running,
                                note: running
                                    ? $0.note + "；微信正在运行，已拦截删除，退出微信后重新扫描再清"
                                    : $0.note) }
            .sorted {
                let a = categoryOrder.firstIndex(of: $0.category) ?? 99
                let b = categoryOrder.firstIndex(of: $1.category) ?? 99
                if a != b { return a < b }
                if $0.account != $1.account { return $0.account < $1.account }
                return $0.label > $1.label
            }
        return (buckets, accts.map(\.name))
    }

    static func trash(_ bucket: WeChatBucket) -> (ok: Int, okSize: Int64, fails: [String]) {
        // Running gate re-checked at delete time (scan-to-delete
        // race included): never trash files under a live WeChat.
        guard !isRunning else {
            return (0, 0, ["微信正在运行，已拦截删除，未动任何文件；退出微信后重新扫描再清"])
        }
        return SocialClean.trash(
            paths: bucket.paths, roots: [containerRoot],
            segments: bannedSegments, exts: bannedExts, label: "微信",
            exemptPrefixes: [containerRoot
                + "/Data/Documents/xwechat_files/all_users/head_imgs"])
    }
}

/// WeChat-style double speech-bubble mark, drawn in code (no image
/// asset): big bubble top-left, small bubble bottom-right, eye dots.
struct WeChatLogo: View {
    var size: CGFloat
    var bubble: Color
    var eye: Color
    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width, h = sz.height
            // Big bubble
            let big = CGRect(x: w * 0.02, y: h * 0.04,
                             width: w * 0.68, height: h * 0.56)
            ctx.fill(Path(ellipseIn: big), with: .color(bubble))
            var tail = Path()
            tail.move(to: CGPoint(x: w * 0.16, y: h * 0.52))
            tail.addLine(to: CGPoint(x: w * 0.10, y: h * 0.74))
            tail.addLine(to: CGPoint(x: w * 0.34, y: h * 0.58))
            tail.closeSubpath()
            ctx.fill(tail, with: .color(bubble))
            // Small bubble (drawn over, with eye-colour outline gap)
            let small = CGRect(x: w * 0.40, y: h * 0.38,
                               width: w * 0.58, height: h * 0.50)
            ctx.fill(Path(ellipseIn: small.insetBy(dx: -w * 0.035, dy: -h * 0.035)),
                     with: .color(eye))
            ctx.fill(Path(ellipseIn: small), with: .color(bubble))
            var tail2 = Path()
            tail2.move(to: CGPoint(x: w * 0.82, y: h * 0.78))
            tail2.addLine(to: CGPoint(x: w * 0.90, y: h * 0.98))
            tail2.addLine(to: CGPoint(x: w * 0.64, y: h * 0.86))
            tail2.closeSubpath()
            ctx.fill(tail2, with: .color(bubble))
            // Eyes
            for cx in [0.24, 0.48] {
                ctx.fill(Path(ellipseIn: CGRect(x: w * cx - w * 0.045,
                                                y: h * 0.26,
                                                width: w * 0.09, height: h * 0.09)),
                         with: .color(eye))
            }
            for cx in [0.58, 0.78] {
                ctx.fill(Path(ellipseIn: CGRect(x: w * cx - w * 0.04,
                                                y: h * 0.56,
                                                width: w * 0.08, height: h * 0.08)),
                         with: .color(eye))
            }
        }
        .frame(width: size, height: size)
    }
}

