import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

// MARK: - QQ专清 (own implementation; category/time ideas only,
// no third-party code). QQ NT on macOS keeps chat media under
// Containers/com.tencent.qq/.../Application Support/QQ/
// nt_qq_<hash>/nt_data/{Pic,Video,File,Ptt,Emoji,...} plus
// global/nt_data, Partitions/* web caches and dynamic_*
// downloaded resources. Chat databases (nt_db), mmkv, login,
// auth, config, Cookies/Local/Session Storage, IndexedDB and
// Trust Tokens are NEVER listed and NEVER deleted; text records
// stay untouched. Media + emoticon/dynamic/search/update
// resources are never pre-ticked; only plain caches are.
// Removal moves files to the Trash (recoverable), re-validated
// per file against the QQ roots and banned segments. While QQ is
// running nothing is pre-ticked and trash() hard-refuses. File
// types are whitelist-gated for pre-ticking: an unknown extension
// in a cache bucket is downgraded to manual tick, never deleted
// by default just because it is not on the banned list.

enum QQScanner {
    static let categoryOrder = ["聊天图片", "聊天视频", "聊天文件", "语音消息",
                                "表情包缓存", "头像缓存", "缩略图", "数据线文件",
                                "网页缓存", "搜索缓存", "更新缓存",
                                "动态资源缓存", "日志与崩溃", "临时文件"]
    static func categoryIcon(_ category: String) -> String {
        switch category {
        case "聊天图片": return "photo.on.rectangle"
        case "聊天视频": return "film"
        case "聊天文件": return "doc"
        case "语音消息": return "waveform"
        case "表情包缓存": return "face.smiling"
        case "头像缓存": return "person.crop.circle"
        case "缩略图": return "photo"
        case "数据线文件": return "arrow.left.arrow.right"
        case "网页缓存": return "globe"
        case "搜索缓存": return "magnifyingglass"
        case "更新缓存": return "arrow.down.circle"
        case "动态资源缓存": return "shippingbox"
        case "日志与崩溃": return "doc.text"
        default: return "clock"
        }
    }
    static func categoryNote(_ category: String) -> String {
        switch category {
        case "聊天图片": return "聊天里收发的图片文件，文字记录保留，清后图片需重新下载"
        case "聊天视频": return "聊天里收发的视频文件，文字记录保留，清后视频需重新下载"
        case "聊天文件": return "聊天里收发的文件，文字记录保留，清后文件需重新下载"
        case "语音消息": return "聊天语音文件，文字记录保留，清后语音听不了"
        case "表情包缓存": return "表情包资源与收到表情，清后用到时重新下载，须手动勾"
        case "头像缓存": return "好友/群头像与形象缓存，用到时重新下载"
        case "缩略图": return "图片/视频/文件预览缩略图，可清，预览时重新生成；不受媒体时间范围限制，默认勾选"
        case "数据线文件": return "数据线/传文件收发的文件，文字记录保留，清后需重新传输"
        case "网页缓存": return "QQ 内网页/小程序缓存，不碰登录与账号"
        case "搜索缓存": return "QQ 搜索索引与缓存，清后搜索需重新建索引，须手动勾"
        case "更新缓存": return "QQ 更新下载缓存，清后更新需重新下载，须手动勾"
        case "动态资源缓存": return "动态下载的模块/资源包，清后用到时重新下载，须手动勾"
        case "日志与崩溃": return "QQ 日志与崩溃报告，可清"
        default: return "QQ 临时文件与容器缓存，可清"
        }
    }
    static var containerRoot: String {
        NSHomeDirectory() + "/Library/Containers/com.tencent.qq"
    }
    static var qqBase: String {
        containerRoot + "/Data/Library/Application Support/QQ"
    }
    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.tencent.qq").isEmpty
    }
    static let bannedSegments: Set<String> = [
        "nt_db", "mmkv", "auth", "login", "config", "unitedconfig",
        "cookies", "local storage", "session storage", "indexeddb",
        "webstorage", "trust tokens", "sharedstorage", "preferences",
        "dips", "blob_storage", "shared dictionary",
        "network persistent state", "msf", "remoting",
        "qzone", "skin", "backup", "favorite", "sqlite",
    ]
    static let bannedExts: Set<String> = [
        "db", "sqlite", "sqlite3", "db-wal", "db-shm", "key", "pem",
        "ldb", "mmkv", "crc", "wal", "shm", "journal",
    ]
    static func isBanned(_ path: String) -> Bool {
        SocialClean.isBanned(path, segments: bannedSegments, exts: bannedExts)
    }
    /// Whitelist of file types that may be PRE-TICKED per category.
    /// The banned-segment/ext lists are a blacklist: a new QQ file
    /// type (new persistence format etc.) would slip through and be
    /// default-deleted. So pre-ticking additionally requires the
    /// extension to be known for that category; anything else is
    /// downgraded to a manual-tick 未知类型 bucket (still listed,
    /// user confirms), never pre-ticked. Manual categories (chat
    /// media/files, emoji, dynamic/search/update resources) are
    /// already manual for every type, so they return true here.
    /// Extensionless files are the normal Chromium cache/avatar
    /// shape and stay known only in those cache categories.
    static func isKnownPreTickType(category: String, path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        let images: Set<String> = ["jpg", "jpeg", "png", "gif", "webp",
                                   "bmp", "heic", "tiff", "svg", "ico",
                                   "dat", ""]
        switch category {
        case "头像缓存", "缩略图":
            return images.contains(ext)
        case "日志与崩溃":
            return ["log", "txt", "json", "ips", "crash", "dmp",
                    "gz", ""].contains(ext)
        case "临时文件":
            return images.contains(ext)
                || ["tmp", "temp", "part", "partial", "crdownload",
                    "download", "cache", "log"].contains(ext)
        case "网页缓存":
            return images.contains(ext)
                || ["cache", "js", "css", "html", "htm", "json",
                    "wasm", "txt", "bin"].contains(ext)
        default:
            return true   // already manual-tick categories
        }
    }
    /// QQ NT accounts: nt_qq_<hash> with nt_data/ or nt_db/.
    /// Display name is a short hash prefix only.
    static func accounts() -> [(name: String, path: String)] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: qqBase) else { return [] }
        return names.sorted().compactMap { name in
            guard name.hasPrefix("nt_qq_") else { return nil }
            let path = qqBase + "/" + name
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                  fm.fileExists(atPath: path + "/nt_data")
                    || fm.fileExists(atPath: path + "/nt_db")
            else { return nil }
            return ("账号·" + String(name.dropFirst(6).prefix(6)), path)
        }
    }

    private struct Acc {
        var category: String; var account: String; var label: String
        var paths: [String] = []; var size: Int64 = 0
        var level: Int; var ticked: Bool; var note: String
    }
    private static func files(under root: String, olderThanDays days: Int)
        -> [(path: String, size: Int64, mtime: Date)] {
        SocialClean.files(under: root, olderThanDays: days,
                          segments: bannedSegments, exts: bannedExts)
    }

    static func scan(days: Int) -> (buckets: [WeChatBucket], accounts: [String]) {
        let days = min(max(days, 0), 3650)
        var accs: [String: Acc] = [:]
        var seenPaths: Set<String> = []
        func add(category: String, account: String, label: String,
                 path: String, size: Int64, level: Int, ticked: Bool) {
            guard seenPaths.insert(path).inserted else { return }
            // Whitelist gate: unknown type in a pre-ticked cache
            // bucket -> separate manual bucket, never pre-ticked.
            let unknown = ticked
                && !isKnownPreTickType(category: category, path: path)
            let label = unknown ? "未知类型（须手动）" : label
            let key = category + "|" + account + "|" + label
            if accs[key] == nil {
                accs[key] = Acc(category: category, account: account,
                                label: label,
                                level: unknown ? max(level, 1) : level,
                                ticked: ticked && !unknown,
                                note: unknown
                                    ? categoryNote(category)
                                        + "；未知文件类型不在白名单，默认不删，须手动确认"
                                    : categoryNote(category))
            }
            accs[key]?.paths.append(path)
            accs[key]?.size += size
        }
        func addTree(_ root: String, category: String, account: String,
                     label: String, level: Int, ticked: Bool,
                     ageDays: Int = 0) {
            for f in files(under: root, olderThanDays: ageDays) {
                add(category: category, account: account, label: label,
                    path: f.path, size: f.size, level: level, ticked: ticked)
            }
        }
        func addMedia(_ root: String, category: String, account: String) {
            for f in files(under: root, olderThanDays: days) {
                add(category: category, account: account,
                    label: SocialClean.monthLabel(path: f.path, mtime: f.mtime),
                    path: f.path, size: f.size, level: 1, ticked: false)
            }
        }
        let accts = accounts()
        for acct in accts {
            let data = acct.path + "/nt_data"
            // Chat media by type + month, age-filtered. Never pre-ticked.
            // Pic/Video originals are media (manual); their Thumb
            // previews are plain cache (ticked) and can also be
            // kept when originals go, so old chats are not blank.
            // Thumbnails are EXEMPT from the age filter: they are
            // regenerable cache, so they are always listed and
            // pre-ticked whatever media range is selected. Only
            // originals obey the selected age range.
            let cutoff = days > 0
                ? Date().addingTimeInterval(-Double(days) * 86400)
                : Date.distantFuture
            for (sub, cat) in [("Pic", "聊天图片"), ("Video", "聊天视频")] {
                for f in files(under: data + "/" + sub, olderThanDays: 0) {
                    let parts = f.path.split(separator: "/").map(String.init)
                    if parts.contains("ThumbTemp") {
                        add(category: "临时文件", account: acct.name, label: "全部",
                            path: f.path, size: f.size, level: 0, ticked: true)
                    } else if parts.contains("Thumb") {
                        add(category: "缩略图", account: acct.name, label: "全部",
                            path: f.path, size: f.size, level: 0, ticked: true)
                    } else if f.mtime <= cutoff {
                        add(category: cat, account: acct.name,
                            label: SocialClean.monthLabel(path: f.path, mtime: f.mtime),
                            path: f.path, size: f.size, level: 1, ticked: false)
                    }
                }
            }
            addMedia(data + "/Ptt", category: "语音消息", account: acct.name)
            addMedia(data + "/dataline", category: "数据线文件", account: acct.name)
            // Received files; Thumb/ThumbTemp are previews, not files,
            // and are likewise exempt from the age filter.
            for f in files(under: data + "/File", olderThanDays: 0) {
                let parts = f.path.split(separator: "/").map(String.init)
                if parts.contains("ThumbTemp") {
                    add(category: "临时文件", account: acct.name, label: "全部",
                        path: f.path, size: f.size, level: 0, ticked: true)
                } else if parts.contains("Thumb") {
                    add(category: "缩略图", account: acct.name, label: "全部",
                        path: f.path, size: f.size, level: 0, ticked: true)
                } else if f.mtime <= cutoff {
                    add(category: "聊天文件", account: acct.name,
                        label: SocialClean.monthLabel(path: f.path, mtime: f.mtime),
                        path: f.path, size: f.size, level: 1, ticked: false)
                }
            }
            addTree(data + "/Emoji", category: "表情包缓存",
                    account: acct.name, label: "全部", level: 1, ticked: false)
            addTree(data + "/avatar", category: "头像缓存",
                    account: acct.name, label: "全部", level: 0, ticked: true)
            addTree(data + "/OnlineStatus", category: "头像缓存",
                    account: acct.name, label: "全部", level: 0, ticked: true)
            addTree(data + "/log", category: "日志与崩溃",
                    account: acct.name, label: "全部", level: 0, ticked: true)
            addTree(data + "/log-cache", category: "日志与崩溃",
                    account: acct.name, label: "全部", level: 0, ticked: true)
            addTree(acct.path + "/nt_temp", category: "临时文件",
                    account: acct.name, label: "全部", level: 0, ticked: true)
        }
        // Global (not per account) NT data.
        let global = qqBase + "/global/nt_data"
        addTree(global + "/Emoji", category: "表情包缓存",
                account: "QQ", label: "全部", level: 1, ticked: false)
        addTree(global + "/search", category: "搜索缓存",
                account: "QQ", label: "全部", level: 1, ticked: false)
        addTree(global + "/VasUpdateSystem", category: "更新缓存",
                account: "QQ", label: "全部", level: 1, ticked: false)
        addTree(global + "/WeatherBgCache", category: "头像缓存",
                account: "QQ", label: "全部", level: 0, ticked: true)
        addTree(global + "/PokeFace", category: "头像缓存",
                account: "QQ", label: "全部", level: 0, ticked: true)
        addTree(global + "/Log", category: "日志与崩溃",
                account: "QQ", label: "全部", level: 0, ticked: true)
        // App-level caches and downloaded dynamic resources.
        addTree(qqBase + "/Cache", category: "临时文件",
                account: "QQ", label: "全部", level: 0, ticked: true)
        addTree(qqBase + "/Code Cache", category: "网页缓存",
                account: "QQ", label: "全部", level: 0, ticked: true)
        addTree(qqBase + "/log", category: "日志与崩溃",
                account: "QQ", label: "全部", level: 0, ticked: true)
        for sub in ["dynamic_shiply_res", "dynamic_package", "dynamic_module"] {
            addTree(qqBase + "/" + sub, category: "动态资源缓存",
                    account: "QQ", label: "全部", level: 1, ticked: false)
        }
        // Electron partitions: only plain web caches. IndexedDB /
        // Local / Session Storage / Cookies / DIPS / Shared
        // Dictionary stay banned (never scanned: listing Shared
        // Dictionary here was dead code, bannedSegments filters
        // the whole subtree).
        let partitions = qqBase + "/Partitions"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: partitions) {
            for name in names {
                for sub in ["Cache", "Code Cache", "GPUCache",
                            "DawnGraphiteCache", "DawnWebGPUCache"] {
                    addTree(partitions + "/" + name + "/" + sub,
                            category: "网页缓存", account: "QQ",
                            label: "全部", level: 0, ticked: true)
                }
            }
        }
        addTree(containerRoot + "/Data/tmp", category: "临时文件",
                account: "QQ", label: "全部", level: 0, ticked: true)
        addTree(containerRoot + "/Data/Library/Caches/com.tencent.qq",
                category: "临时文件", account: "QQ",
                label: "全部", level: 0, ticked: true)
        addTree(NSHomeDirectory() + "/Library/Caches/com.tencent.qq",
                category: "临时文件", account: "QQ",
                label: "全部", level: 0, ticked: true)
        let running = isRunning
        let buckets = accs.values
            .filter { $0.size > 0 }
            .map { WeChatBucket(id: $0.category + "|" + $0.account + "|" + $0.label,
                                category: $0.category, account: $0.account,
                                label: $0.label, paths: $0.paths.sorted(),
                                size: $0.size, level: $0.level,
                                defaultTicked: $0.ticked && !running,
                                note: running
                                    ? $0.note + "；QQ正在运行，已拦截删除，退出QQ后重新扫描再清"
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
        // race included): never trash files under a live QQ.
        guard !isRunning else {
            return (0, 0, ["QQ正在运行，已拦截删除，未动任何文件；退出QQ后重新扫描再清"])
        }
        return SocialClean.trash(paths: bucket.paths,
                          roots: [containerRoot,
                                  NSHomeDirectory() + "/Library/Caches/com.tencent.qq"],
                          segments: bannedSegments, exts: bannedExts,
                          label: "QQ")
    }
}

/// QQ official logo: taken at runtime from the installed QQ.app
/// icon (com.tencent.qq), so it is the real Tencent mark and
/// always matches the installed version. Only when QQ is not
/// installed does it fall back to a code-drawn penguin.
struct QQLogo: View {
    var size: CGFloat
    var bubble: Color = .black
    var eye: Color = .white

    private static let officialIcon: NSImage? = {
        let ws = NSWorkspace.shared
        if let url = ws.urlForApplication(withBundleIdentifier: "com.tencent.qq") {
            return ws.icon(forFile: url.path)
        }
        for path in ["/Applications/QQ.app",
                     NSHomeDirectory() + "/Applications/QQ.app"]
        where FileManager.default.fileExists(atPath: path) {
            return ws.icon(forFile: path)
        }
        return nil
    }()

    var body: some View {
        if let icon = Self.officialIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22,
                                            style: .continuous))
        } else {
            drawnPenguin
        }
    }

    private var drawnPenguin: some View {
        Canvas { ctx, sz in
            let w = sz.width, h = sz.height
            let ink = Color(red: 0.08, green: 0.10, blue: 0.14)
            let orange = Color(red: 1.0, green: 0.55, blue: 0.10)
            let red = Color(red: 0.92, green: 0.20, blue: 0.22)
            // Feet
            for cx in [0.36, 0.64] {
                ctx.fill(Path(ellipseIn: CGRect(x: w * cx - w * 0.13,
                                                y: h * 0.88,
                                                width: w * 0.26, height: h * 0.10)),
                         with: .color(orange))
            }
            // Body and belly
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.16, y: h * 0.04,
                                            width: w * 0.68, height: h * 0.90)),
                     with: .color(ink))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.30, y: h * 0.34,
                                            width: w * 0.40, height: h * 0.56)),
                     with: .color(.white))
            // Face patch
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.28, y: h * 0.10,
                                            width: w * 0.44, height: h * 0.34)),
                     with: .color(.white))
            // Eyes and beak
            for cx in [0.41, 0.59] {
                ctx.fill(Path(ellipseIn: CGRect(x: w * cx - w * 0.035,
                                                y: h * 0.20,
                                                width: w * 0.07, height: h * 0.09)),
                         with: .color(ink))
            }
            var beak = Path()
            beak.move(to: CGPoint(x: w * 0.42, y: h * 0.31))
            beak.addLine(to: CGPoint(x: w * 0.58, y: h * 0.31))
            beak.addLine(to: CGPoint(x: w * 0.50, y: h * 0.40))
            beak.closeSubpath()
            ctx.fill(beak, with: .color(orange))
            // Red scarf
            ctx.fill(Path(roundedRect: CGRect(x: w * 0.24, y: h * 0.42,
                                              width: w * 0.52, height: h * 0.11),
                          cornerRadius: h * 0.05),
                     with: .color(red))
            var scarfTail = Path()
            scarfTail.move(to: CGPoint(x: w * 0.62, y: h * 0.50))
            scarfTail.addLine(to: CGPoint(x: w * 0.76, y: h * 0.52))
            scarfTail.addLine(to: CGPoint(x: w * 0.70, y: h * 0.72))
            scarfTail.addLine(to: CGPoint(x: w * 0.58, y: h * 0.66))
            scarfTail.closeSubpath()
            ctx.fill(scarfTail, with: .color(red))
        }
        .frame(width: size, height: size)
    }
}

