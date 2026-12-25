import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

@main
struct PapackApp: App {
    @AppStorage("papackLanguage") var papackLanguage = "auto"
    @StateObject private var model = Model()
    init() {
        // One-time: drop the old saved window frame (1111x706 era) so the
        // new 946x644 default actually takes effect on next launch.
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "windowSizeReset946x644v2") {
            for key in defaults.dictionaryRepresentation().keys
            where key.hasPrefix("NSWindow Frame") {
                defaults.removeObject(forKey: key)
            }
            defaults.set(true, forKey: "windowSizeReset946x644v2")
        }
        let args = CommandLine.arguments
        #if DEBUG
        if let shotPath = ProcessInfo.processInfo.environment["PAPACK_SHOT"] {
            // Offscreen render for localization QA screenshots.
            Task { @MainActor in
                let view = ContentView(model: Model())
                    .frame(width: 1180, height: 800)
                    .environment(\.layoutDirection, PapackLang.effective.isRTL ? .rightToLeft : .leftToRight)
                // Let the initial scan populate lists before rendering.
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                if let img = renderer.nsImage,
                   let tiff = img.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: shotPath))
                }
                exit(0)
            }
            while true { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1)) }
        }
        #endif
        if args.count >= 2, args[1] == "--data-list" {
            var done = false
            Task { @MainActor in
                let m = Model()
                m.refresh()
                // Wait for background sizes. On timeout say so on
                // stderr and exit 2: never print incomplete data
                // (size == -1) as if it were a finished scan.
                var scanDone = false
                for _ in 0..<240 {
                    if !m.loading && m.dataItems.allSatisfy({ $0.size >= 0 }) { scanDone = true; break }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                guard scanDone else {
                    FileHandle.standardError.write(Data(
                        "Papack: --data-list scan timed out after 120s, data incomplete, nothing printed\n".utf8))
                    exit(2)
                }
                let all = m.dataItems
                let visible = all.filter { $0.migrated || (!$0.isSystem && $0.size != 0) }
                let unknown = visible.filter { $0.appName == "未知" }
                let appData = all.filter { !$0.isSystem && !$0.isOrphan && !$0.isSuspectedOrphan && $0.confidence != "unknown" && $0.appName != "未知" && ($0.migrated || $0.size != 0) }
                print("APPDATA count=\(appData.count) unknownInAppData=\(appData.filter { $0.confidence == "unknown" }.count)")
                print("DATA total=\(all.count) visible=\(visible.count) unknownVisible=\(unknown.count) system=\(all.filter(\.isSystem).count) zero=\(all.filter { $0.size == 0 }.count) withIcon=\(visible.filter { !$0.appPath.isEmpty }.count) orphan=\(all.filter { $0.isOrphan && !$0.isSystem }.count) suspected=\(all.filter { $0.isSuspectedOrphan && !$0.isSystem }.count) confirmed=\(all.filter { $0.confidence == "confirmed" }.count) guessed=\(all.filter { $0.confidence == "guessed" }.count) unknownAll=\(all.filter { $0.confidence == "unknown" }.count)")
                for d in visible.sorted(by: { $0.size > $1.size }).prefix(200) {
                    print("  \(d.appName) | \(d.kind) | \(d.name) | \(FS.fmtSize(d.size)) | icon=\(d.appPath.isEmpty ? "无" : "有") | \(d.confidence)\(d.isOrphan ? " ORPHAN" : d.isSuspectedOrphan ? " SUSPECTED" : "") | \(Model.adviceLabel(d.adviceLevel)) | \(d.adviceText) | \(d.breakdownText) | \(d.matchReason)")
                }
                for d in unknown { print("  UNKNOWN | \(d.kind) | \(d.name) | \(FS.fmtSize(d.size))") }
                for d in all.filter({ $0.isOrphan && !$0.isSystem }).sorted(by: { $0.size > $1.size }) {
                    print("  AUDIT-ORPHAN | \(d.appName) | \(d.kind) | \(d.name) | \(d.bundleID) | \(FS.fmtSize(d.size)) | \(d.matchReason)")
                }
                for d in all.filter({ $0.isSuspectedOrphan && !$0.isSystem }).sorted(by: { $0.size > $1.size }) {
                    print("  AUDIT-SUSPECTED | \(d.appName) | \(d.kind) | \(d.name) | \(d.bundleID) | \(FS.fmtSize(d.size)) | \(d.matchReason)")
                }
                done = true
            }
            while !done {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
            }
            exit(0)
        }

        if args.count >= 2, args[1] == "--data-advice" {
            // Read-only: print deletion advice for items matching any
            // substring argument (path/app/name), all if none given.
            let needles = Array(args.dropFirst(2))
            var done = false
            Task { @MainActor in
                let m = Model()
                m.refresh()
                var scanDone = false
                for _ in 0..<240 {
                    if !m.loading && m.dataItems.allSatisfy({ $0.size >= 0 }) { scanDone = true; break }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                guard scanDone else {
                    FileHandle.standardError.write(Data(
                        "Papack: --data-advice scan timed out after 120s, data incomplete, nothing printed\n".utf8))
                    exit(2)
                }
                let matched = m.dataItems.filter { d in
                    needles.isEmpty || needles.contains {
                        d.path.contains($0) || d.appName.contains($0) || d.name.contains($0)
                    }
                }.sorted { $0.size > $1.size }
                print("ADVICE count=\(matched.count)")
                for d in matched {
                    print("  ADVICE | \(d.appName) | \(d.kind) | \(d.name) | \(FS.fmtSize(d.size)) | \(Model.adviceLabel(d.adviceLevel)) | \(d.adviceText) | \(d.breakdownText) | \(d.path)")
                }
                done = true
            }
            while !done {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
            }
            exit(0)
        }
        if args.count >= 2, args[1] == "--network-audit" {
            // Destination = the configured active disk profile's app
            // folder (never a hardcoded personal volume path).
            let defaults = UserDefaults.standard
            var destFolder = defaults.string(forKey: "extAppFolder") ?? ""
            if let json = defaults.string(forKey: "diskProfilesJSON"),
               let data = json.data(using: .utf8),
               let profiles = try? JSONDecoder().decode([DiskProfile].self, from: data),
               !profiles.isEmpty {
                let activeID = defaults.string(forKey: "activeDiskProfileID") ?? ""
                destFolder = (profiles.first { $0.id == activeID }
                              ?? profiles.first)?.appFolder ?? destFolder
            }
            guard destFolder.hasPrefix("/") else {
                FileHandle.standardError.write(Data(
                    "Papack: --network-audit needs a configured external disk (set one up in Papack first)\n".utf8))
                exit(2)
            }
            var paths = Array(args.dropFirst(2))
            if paths.isEmpty {
                let fm = FileManager.default
                paths = ((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? [])
                    .filter { $0.hasSuffix(".app") }.sorted()
                    .map { "/Applications/" + $0 }
            }
            for path in paths {
                let name = ((path as NSString).lastPathComponent as NSString)
                    .deletingPathExtension
                if let msg = FS.networkBundleBlockMessage(
                    path, name, destFolder: destFolder) {
                    print("BLOCK | \(name) | \(msg)")
                } else {
                    print("ALLOW | \(name)")
                }
            }
            exit(0)
        }
        if args.count >= 2, args[1] == "--disk-profiles" {
            Task { @MainActor in
                let m = Model()
                m.ensureDiskProfiles()
                print("PROFILES count=\(m.diskProfiles.count) active=\(m.activeProfile?.name ?? "-")")
                for p in m.diskProfiles {
                    let same = FS.sameVolume(p.appFolder, p.dataFolder)
                    print("  PROFILE | \(p.name) | app=\(p.appFolder) | data=\(p.dataFolder) | sameVolume=\(same.map(String.init) ?? "unknown") | active=\(m.activeProfile?.id == p.id)")
                }
                exit(0)
            }
            RunLoop.main.run()
        }
        if args.count >= 4, args[1] == "--same-volume" {
            let r = FS.sameVolume(args[2], args[3])
            print("SAME-VOLUME \(args[2]) | \(args[3]) | \(r.map(String.init) ?? "unknown")")
            exit(0)
        }
        if args.count >= 3, args[1] == "--volume-info" {
            if let info = FS.volumeInfo(forPath: args[2]) {
                print("VOLUME name=\(info.name) mount=\(info.mountPoint) format=\(info.format) total=\(FS.fmtSize(info.total)) used=\(info.used.map(FS.fmtSize) ?? "unknown") available=\(info.available.map(FS.fmtSize) ?? "unknown") writable=\(info.writable) internal=\(info.isInternal) local=\(info.isLocal) uuid=\(info.uuid)")
                for r in info.rows { print("  \(r.0): \(r.1)") }
            } else {
                print("VOLUME none for \(args[2])")
            }
            exit(0)
        }
        if args.count >= 2, args[1] == "--risk-list" {
            Task { @MainActor in
                let m = Model(); m.refresh()
                while m.loading { try? await Task.sleep(nanoseconds: 200_000_000) }
                for a in m.apps + m.migrated where a.riskLevel > 0 {
                    print("RISK | \(a.name) | level=\(a.riskLevel) | \(a.riskReason)")
                }
                print("RISK total=\(m.apps.count + m.migrated.count) flagged=\((m.apps + m.migrated).filter { $0.riskLevel > 0 }.count)")
                exit(0)
            }
            RunLoop.main.run()
        }
        if args.count >= 2, args[1] == "--fda-check" {
            Task { @MainActor in
                let m = Model()
                let home = NSHomeDirectory()
                let paths = [
                    "/Library/Application Support/com.apple.TCC/TCC.db",
                    home + "/Library/Application Support/com.apple.TCC/TCC.db",
                    home + "/Library/Containers/.com.apple.containermanagerd.metadata.plist",
                    home + "/Library/Safari/Bookmarks.plist",
                    home + "/Library/Mail",
                ]
                for path in paths {
                    let fd = open(path, O_RDONLY)
                    let err = fd >= 0 ? 0 : errno
                    if fd >= 0 { close(fd) }
                    m.addLog("FDA-PROBE \(path) open=\(fd >= 0) errno=\(err)")
                }
                m.addLog("FDA-PROBE hasFullDiskAccess=\(FS.hasFullDiskAccess())")
                let containers = (try? FileManager.default.contentsOfDirectory(
                    atPath: home + "/Library/Containers"))?.count ?? -1
                m.addLog("FDA-PROBE containers-list=\(containers)")
                exit(0)
            }
            RunLoop.main.run()
        }

        if args.count >= 2, args[1] == "--cleanup-list" {
            // Read-only scan print. Optional arg "build" includes 构建产物.
            // Includes 应用残留数据 with the same grading as the GUI:
            // confirmed orphans ticked; cookie/chat/login whole
            // containers and WebKit/HTTPStorages tier=2 manual.
            Task { @MainActor in
            let m = Model()
            m.ensureDiskProfiles()
            let items = CleanupScanner.sortedByCategory(
                CleanupScanner.mergingOrphans(
                    CleanupScanner.scan(includeBuild: args.contains("build"),
                                        externalProfiles: m.diskProfiles),
                    m.orphanCleanupItems()))
            let ticked = items.filter(\.preselected)
            print("CLEANUP count=\(items.count) ticked=\(ticked.count) tickedSize=\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size })) totalSize=\(FS.fmtSize(items.filter { !$0.readOnly }.reduce(0) { $0 + $1.size })) manual=\(items.filter { $0.tier == 2 && !$0.readOnly }.count) readOnly=\(items.filter(\.readOnly).count) whitelist=\(CleanupScanner.whitelist().count)")
            for item in items {
                print("  CLEANUP | \(item.category) | level=\(item.level) | tier=\(item.tier) | ticked=\(item.preselected) | readOnly=\(item.readOnly) | needsAdmin=\(item.needsAdmin) | sizeKnown=\(item.sizeKnown) | \(item.name) | \(item.sizeLabel) | \(item.path) | \(item.reason)")
            }
            for action in CleanupAction.all {
                print("  ACTION | \(action.id) | available=\(action.available) | admin=\(action.needsAdmin) | defaultTicked=false | \(action.command) | \(action.note)")
            }
            exit(0)
            }
            RunLoop.main.run()
        }
        if args.count >= 3, args[1] == "--cleanup-exact" {
            // Delete ONLY listed paths, and only if the scanner itself
            // lists them (whitelist re-check, never arbitrary paths).
            // Same merged list as --cleanup-list (incl. 应用残留数据).
            Task { @MainActor in
            let wanted = args[2].split(separator: ",").map(String.init)
            let m = Model()
            m.ensureDiskProfiles()
            let scanned = CleanupScanner.mergingOrphans(
                CleanupScanner.scan(includeBuild: true,
                                    externalProfiles: m.diskProfiles),
                m.orphanCleanupItems())
            let targets = scanned.filter { wanted.contains($0.path) }
            guard targets.count == wanted.count else {
                print("CLI: some paths not in cleanup scan: \(wanted) found=\(targets.map(\.path))")
                exit(1)
            }
            var ok = 0
            for item in targets {
                let (done, msg) = CleanupScanner.remove(item)
                print("CLEANUP-EXACT | \(item.path) | ok=\(done) | \(msg)")
                if done { ok += 1 }
            }
            print("CLEANUP-EXACT done ok=\(ok)/\(targets.count)")
            exit(ok == targets.count ? 0 : 1)
            }
            RunLoop.main.run()
        }
        if args.count >= 2, args[1] == "--cleanup-whitelist" {
            // --cleanup-whitelist list|add <path>|clear
            let sub = args.count >= 3 ? args[2] : "list"
            if sub == "add", args.count >= 4 {
                var list = CleanupScanner.whitelist()
                if !list.contains(args[3]) { list.append(args[3]) }
                CleanupScanner.setWhitelist(list)
            } else if sub == "clear" {
                CleanupScanner.setWhitelist([])
            }
            for path in CleanupScanner.whitelist() {
                print("CLEANUP-WHITELIST | \(path)")
            }
            print("CLEANUP-WHITELIST count=\(CleanupScanner.whitelist().count)")
            exit(0)
        }
        if args.count >= 2, args[1] == "--wechat-list" {
            // Read-only WeChat scan print. Optional arg: age days
            // (0 = all time, default 90). Same buckets as the GUI.
            let days = min(max(args.count >= 3 ? (Int(args[2]) ?? 90) : 90, 0), 3650)
            let result = WeChatScanner.scan(days: days)
            let ticked = result.buckets.filter(\.defaultTicked)
            print("WECHAT days=\(days) accounts=\(result.accounts.joined(separator: ",")) buckets=\(result.buckets.count) ticked=\(ticked.count) tickedSize=\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size })) totalSize=\(FS.fmtSize(result.buckets.reduce(0) { $0 + $1.size })) running=\(WeChatScanner.isRunning)")
            for bucket in result.buckets {
                print("  WECHAT | \(bucket.category) | level=\(bucket.level) | ticked=\(bucket.defaultTicked) | files=\(bucket.paths.count) | \(FS.fmtSize(bucket.size)) | \(bucket.id)")
            }
            exit(0)
        }
        if args.count >= 4, args[1] == "--wechat-exact" {
            // Trash ONLY listed bucket ids, and only if the scanner
            // itself lists them (never arbitrary paths).
            // Usage: --wechat-exact <days> <id1,id2,...>
            let days = min(max(Int(args[2]) ?? 90, 0), 3650)
            let wanted = Array(Set(args[3].split(separator: ",").map(String.init)))
            let scanned = WeChatScanner.scan(days: days).buckets
            let targets = scanned.filter { wanted.contains($0.id) }
            guard targets.count == wanted.count else {
                print("CLI: some buckets not in wechat scan: \(wanted) found=\(targets.map(\.id))")
                exit(1)
            }
            var okFiles = 0; var failCount = 0
            for bucket in targets {
                let r = WeChatScanner.trash(bucket)
                okFiles += r.ok; failCount += r.fails.count
                print("WECHAT-EXACT | \(bucket.id) | okFiles=\(r.ok) | fails=\(r.fails.count) | \(r.fails.joined(separator: "; "))")
            }
            print("WECHAT-EXACT done okFiles=\(okFiles) fails=\(failCount)")
            exit(failCount == 0 ? 0 : 1)
        }
        if args.count >= 2, args[1] == "--qq-list" {
            // Read-only QQ scan print. Optional arg: age days
            // (0 = all time, default 90). Same buckets as the GUI.
            let days = min(max(args.count >= 3 ? (Int(args[2]) ?? 90) : 90, 0), 3650)
            let result = QQScanner.scan(days: days)
            let ticked = result.buckets.filter(\.defaultTicked)
            print("QQ days=\(days) accounts=\(result.accounts.joined(separator: ",")) buckets=\(result.buckets.count) ticked=\(ticked.count) tickedSize=\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size })) totalSize=\(FS.fmtSize(result.buckets.reduce(0) { $0 + $1.size })) running=\(QQScanner.isRunning)")
            for bucket in result.buckets {
                print("  QQ | \(bucket.category) | level=\(bucket.level) | ticked=\(bucket.defaultTicked) | files=\(bucket.paths.count) | \(FS.fmtSize(bucket.size)) | \(bucket.id)")
            }
            exit(0)
        }
        if args.count >= 4, args[1] == "--qq-exact" {
            // Trash ONLY listed bucket ids, and only if the scanner
            // itself lists them (never arbitrary paths).
            // Usage: --qq-exact <days> <id1,id2,...>
            let days = min(max(Int(args[2]) ?? 90, 0), 3650)
            let wanted = Array(Set(args[3].split(separator: ",").map(String.init)))
            let scanned = QQScanner.scan(days: days).buckets
            let targets = scanned.filter { wanted.contains($0.id) }
            guard targets.count == wanted.count else {
                print("CLI: some buckets not in qq scan: \(wanted) found=\(targets.map(\.id))")
                exit(1)
            }
            var okFiles = 0; var failCount = 0
            for bucket in targets {
                let r = QQScanner.trash(bucket)
                okFiles += r.ok; failCount += r.fails.count
                print("QQ-EXACT | \(bucket.id) | okFiles=\(r.ok) | fails=\(r.fails.count) | \(r.fails.joined(separator: "; "))")
            }
            print("QQ-EXACT done okFiles=\(okFiles) fails=\(failCount)")
            exit(failCount == 0 ? 0 : 1)
        }
        let knownCLI: Set<String> = ["--data-list", "--data-advice", "--network-audit", "--disk-profiles", "--same-volume", "--volume-info", "--risk-list", "--fda-check", "--migrate", "--migrate-app-only", "--migrate-app-data", "--migrate-selected-app-data", "--restore", "--restore-app-only", "--restore-selected", "--restore-selected-app-only", "--data-migrate", "--data-restore", "--data-migrate-group", "--data-restore-group", "--paired", "--delete-app", "--delete-app-exact", "--delete-data", "--delete-data-exact", "--rebuild-records", "--check-updates", "--migrate-update", "--repair", "--migrated-list", "--space-check", "--log-prune", "--clear-logs", "--clear-all-records", "--cleanup-list", "--cleanup-exact", "--cleanup-whitelist", "--wechat-list", "--wechat-exact", "--qq-list", "--qq-exact"]
        if args.count >= 2, args[1].hasPrefix("--"), !knownCLI.contains(args[1]) {
            FileHandle.standardError.write(Data("Papack: unknown option \(args[1])\n".utf8))
            exit(2)
        }
        if args.count >= 2, ["--migrate", "--migrate-app-only", "--migrate-app-data", "--migrate-selected-app-data", "--restore", "--restore-app-only", "--restore-selected", "--restore-selected-app-only", "--data-migrate", "--data-restore", "--data-migrate-group", "--data-restore-group", "--paired", "--delete-app", "--delete-app-exact", "--delete-data", "--delete-data-exact", "--rebuild-records", "--check-updates", "--migrate-update", "--repair", "--migrated-list", "--space-check", "--log-prune", "--clear-logs", "--clear-all-records"].contains(args[1]) {
            let mode = args[1], name = args.count >= 3 ? args[2] : ""
            var done = false
            var ok = false
            Task { @MainActor in
                // cliRun returns Bool: failure/rollback must exit
                // non-zero so scripts never march on after a
                // failed migration as if it had succeeded.
                ok = await Model().cliRun(mode: mode, appName: name)
                done = true
            }
            while !done {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
            }
            exit(ok ? 0 : 1)
        }
    }
    var body: some Scene {
        // Single window: a second window would get a second Model and
        // the two could run operations concurrently.
        Window("Papack", id: "main") {
            ContentView(model: model)
                .id(papackLanguage)
                .environment(\.layoutDirection, PapackLang.effective.isRTL ? .rightToLeft : .leftToRight)
        }
            .windowResizability(.contentMinSize)
            .defaultSize(width: 946, height: 644)
    }
}

