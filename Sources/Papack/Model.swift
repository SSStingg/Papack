import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

// MARK: - View model

@MainActor
final class Model: ObservableObject {
    @Published var apps: [AppItem] = []          // in /Applications, not migrated
    @Published var migrated: [AppItem] = []      // symlinks in /Applications
    @Published var selected: Set<String> = []
    @Published var selectedMigrated: Set<String> = []
    @Published var selectedMigratedData: Set<String> = []
    @Published var log: [String] = []
    @AppStorage("logRetentionDays") var logRetentionDays = 30  // 日志保留天数，默认30天，超期自动清
    @Published var busy = false
    @Published var repairing = false
    private var suppressNextHealthNotice = false
    @Published var loading = false
    /// Unified operation lock: manual work, repair, self-update and the
    /// refresh/health scan never run concurrently.
    var operationBusy: Bool { busy || repairing || updatingSelf || loading }
    /// 一键清理独立于应用/数据迁移的全局扫描：全局还在扫/算大小时，
    /// 清理页照样可点、点了才扫自己的。只被真正的写操作挡。
    var cleanupBusy: Bool { busy || repairing || updatingSelf || cleanupScanning }
    private var refreshQueued = false
    private var pendingAutoRepair: String? = nil
    /// Lightweight capacity cache for the sidebar (no diskutil on the
    /// main thread); filled off-main by checkDiskConnections().
    @Published var capacityCache: [String: VolumeInfo] = [:]
    /// Claim the lock for a manual operation; logs why when refused.
    func claimManualOperation() -> Bool {
        if busy { return false }
        if repairing { addLog("⚠ 正在修复中，等修复结束再操作。"); return false }
        if updatingSelf { addLog("⚠ 正在在线升级中，等升级结束再操作。"); return false }
        if loading { addLog("⚠ 正在扫描刷新中，等刷新结束再操作。"); return false }
        return true
    }
    func drainPendingAutoRepair() {
        guard let reason = pendingAutoRepair,
              !busy, !repairing, !updatingSelf, !loading else { return }
        pendingAutoRepair = nil
        oneClickRepair(auto: true, reason: reason)
    }
    @Published var loadProgress = ""
    private var refreshGeneration = 0
    private var rebuildQueued = false
    @Published var tab = 0
    @Published var cleanupItems: [CleanupItem] = []
    @Published var cleanupTicks: Set<String> = []
    @Published var cleanupScanning = false
    @Published var cleanupScanned = false   // false: big scan button page
    @Published var cleanupActionTicks: Set<String> = []  // 可选操作默认不选
    @Published var cleanupResultShown = false  // 清理成功界面
    @Published var cleanupFreed: Int64 = 0
    @Published var cleanupOkCount = 0
    @Published var cleanupFails: [String] = []
    @Published var cleanupWhitelist: [String] = CleanupScanner.whitelist()
    @Published var wechatBuckets: [WeChatBucket] = []
    @Published var wechatTicks: Set<String> = []
    @Published var wechatScanning = false
    @Published var wechatScanned = false
    @Published var wechatAccounts: [String] = []
    @AppStorage("wechatDays") var wechatDays = 90  // 媒体范围：只列 N 天以前，0=全部
    @Published var qqBuckets: [WeChatBucket] = []
    @Published var qqTicks: Set<String> = []
    @Published var qqScanning = false
    @Published var qqScanned = false
    @Published var qqAccounts: [String] = []
    @AppStorage("qqDays") var qqDays = 90
    /// 默认全选：可删项全勾；慎删/大文件/重复/近7天构建须
    /// 手动，可选操作默认不选（副作用大，手动勾才执行）。
    func applyCleanupDefaultTicks() {
        cleanupTicks = Set(cleanupItems.filter(\.preselected).map(\.path))
        cleanupActionTicks = []
    }
    func addCleanupWhitelist(_ item: CleanupItem) {
        if !cleanupWhitelist.contains(item.path) {
            cleanupWhitelist.append(item.path)
            CleanupScanner.setWhitelist(cleanupWhitelist)
        }
        cleanupItems.removeAll { $0.path == item.path }
        cleanupTicks.remove(item.path)
        addLog("已加入清理白名单，以后扫描不再列：\(item.path)（分类页顶部可清空白名单）")
    }
    func clearCleanupWhitelist() {
        cleanupWhitelist = []
        CleanupScanner.setWhitelist([])
        addLog("清理白名单已清空，重新扫描后原白名单项会再列出。")
        scanCleanup()
    }
    @AppStorage("cleanupIncludeBuild") var cleanupIncludeBuild = false  // 构建产物默认关
    @AppStorage("cleanupFDAPrompted") var cleanupFDAPrompted = false  // 一键清理首次进入已提示完全磁盘访问
    @Published var hasFDA = true   // refreshed on cleanup entry/scan
    /// 一键清理完整扫描需要完全磁盘访问：沙盒/共享容器缓存、信息、
    /// 邮件下载、Safari 等位置没授权扫不全、也删不掉，旧代码是
    /// 静默漏掉。首次进入清理页且没授权时弹窗给步骤（只提示一次），
    /// 之后扫描页留一行提醒、扫描日志也写明可能不全。
    func checkCleanupFDAOnEntry() {
        hasFDA = FS.hasFullDiskAccess()
        guard !hasFDA, !cleanupFDAPrompted else { return }
        cleanupFDAPrompted = true
        updateNotice = FS.cleanupFullDiskAccessNotice()
        addLog("一键清理需要完全磁盘访问才能扫全（容器/信息/邮件/Safari 等位置），已弹窗说明授权步骤。没授权也能扫普通缓存，但清单可能不全。")
    }
    @Published var dataItems: [DataItem] = []
    @Published var selectedData: Set<String> = []
    @Published var records: [MigrationRecord] = []
    /// Records files that exist but fail to decode. While a path is
    /// listed here it is NEVER overwritten (the original is kept for
    /// manual recovery) and record-based stub cleanup is suspended:
    /// an unreadable records file must not read as "no records".
    @Published var recordsCorruptedPaths: [String] = []
    private var recordsCorruptSaveWarned: Set<String> = []
    @AppStorage("sortMode") var sortMode = "size"   // size / newest / name
    @AppStorage("showAllData") var showAllData = false  // legacy, kept for prefs compat
    @AppStorage("dataCategory") var dataCategory = "all"  // all / migrated / orphan / system / unknown
    // Legacy single-disk settings; migrated into the first DiskProfile
    // on first launch and kept mirrored to the active profile.
    @AppStorage("extAppFolder") var legacyExtAppFolder = "/Volumes/Disk/Applications"
    @AppStorage("extDataFolder") var legacyExtDataFolder = "/Volumes/Disk/AppData"
    @AppStorage("diskProfilesJSON") var diskProfilesJSON = ""
    @AppStorage("activeDiskProfileID") var activeDiskProfileID = ""
    @Published var diskProfiles: [DiskProfile] = []
    /// profile id -> volume mounted? Kept current by startDiskWatch():
    /// NSWorkspace mount/unmount notifications (immediate) + a 5-second
    /// timer fallback (SMB/NAS drops may not post notifications).
    @Published var diskConnected: [String: Bool] = [:]
    // Online self-update (GitHub Release, like SWizardNeo). Repo is a
    // placeholder for now; a missing repo/release fails silently.
    static let appVersion = "1.0.3"
    static let githubRepo = "SSStingg/Papack"
    @Published var latestVersion: String? = nil
    @Published var updateAssetURL: String? = nil
    @Published var updatingSelf = false
    var hasSelfUpdate: Bool {
        guard let latestVersion else { return false }
        return FS.compareVersions(latestVersion, Self.appVersion) > 0
    }
    func checkSelfUpdate() {
        let url = URL(string: "https://api.github.com/repos/\(Self.githubRepo)/releases/latest")!
        var req = URLRequest(url: url); req.timeoutInterval = 10
        req.setValue("Papack", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = obj["tag_name"] as? String else { return }
            let ver = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            var asset: String? = nil
            if let assets = obj["assets"] as? [[String: Any]] {
                let dmg = assets.first { ($0["name"] as? String ?? "").lowercased().hasSuffix(".dmg") }
                let zip = assets.first { ($0["name"] as? String ?? "").lowercased().hasSuffix(".zip") }
                asset = (dmg ?? zip)?["browser_download_url"] as? String
            }
            DispatchQueue.main.async {
                self.latestVersion = ver
                self.updateAssetURL = asset
            }
        }.resume()
    }
    /// Download the release DMG/ZIP, replace /Applications/Papack.app
    /// (old copy to Trash), relaunch. Any failure leaves the current
    /// app untouched and says so in the log.
    func performSelfUpdate() {
        guard hasSelfUpdate, !updatingSelf else { return }
        guard !busy, !repairing, !loading else {
            addLog("⚠ 正在迁移/修复/扫描中，等它结束再在线升级。"); return
        }
        let targetVersion = latestVersion ?? ""
        guard let asset = updateAssetURL, let url = URL(string: asset),
              url.scheme == "https",
              ["github.com", "objects.githubusercontent.com",
               "release-assets.githubusercontent.com"].contains(url.host ?? "")
        else {
            addLog("⚠ 有新版 v\(latestVersion ?? "")，但 Release 里没有 DMG/ZIP 安装包，去 GitHub 手动下载：https://github.com/\(Self.githubRepo)/releases")
            return
        }
        updatingSelf = true
        addLog("开始在线升级到 v\(latestVersion ?? "")，下载安装包…")
        Task.detached(priority: .userInitiated) {
            func fail(_ msg: String) async {
                await MainActor.run {
                    self.updatingSelf = false
                    self.addLog("✗ 在线升级失败：\(msg)。当前版本未动。")
                }
            }
            do {
                let (tmpFile, _) = try await URLSession.shared.download(from: url)
                let fm = FileManager.default
                let work = NSTemporaryDirectory() + "papack-update-\(UUID().uuidString)"
                try fm.createDirectory(atPath: work, withIntermediateDirectories: true)
                defer { try? fm.removeItem(atPath: work) }
                // Detach defer lives in THIS scope (registered after the
                // work-dir defer, so it runs first): a defer inside the
                // if-block below would detach before the copy even starts.
                var mountPoint: String? = nil
                defer {
                    if let mountPoint {
                        _ = FS.run("/usr/bin/hdiutil", ["detach", mountPoint, "-quiet"])
                    }
                }
                var appSrc: String? = nil
                if asset.lowercased().hasSuffix(".dmg") {
                    let mount = work + "/mnt"
                    try fm.createDirectory(atPath: mount, withIntermediateDirectories: true)
                    let (code, out) = FS.run("/usr/bin/hdiutil",
                        ["attach", tmpFile.path, "-mountpoint", mount, "-nobrowse", "-quiet"])
                    guard code == 0 else { await fail("DMG 挂载失败 \(out)"); return }
                    mountPoint = mount
                    appSrc = ((try? fm.contentsOfDirectory(atPath: mount)) ?? [])
                        .first { $0.hasSuffix(".app") }.map { mount + "/" + $0 }
                } else {
                    let (code, out) = FS.run("/usr/bin/ditto", ["-x", "-k", tmpFile.path, work])
                    guard code == 0 else { await fail("解压失败 \(out)"); return }
                    appSrc = ((try? fm.contentsOfDirectory(atPath: work)) ?? [])
                        .first { $0.hasSuffix(".app") }.map { work + "/" + $0 }
                }
                guard let appSrc, FS.bundleID(ofApp: appSrc).lowercased() == "com.ssstingg.appmover" else {
                    await fail("安装包里没有 Papack.app 或 Bundle ID 不对"); return
                }
                // The package must actually be the advertised version.
                let pkgVersion = FS.appVersion(ofApp: appSrc).0
                guard FS.compareVersions(pkgVersion, targetVersion) == 0 else {
                    await fail("安装包版本 v\(pkgVersion) 与最新版 v\(targetVersion) 对不上，未替换")
                    return
                }
                // Replace the copy that is actually running, wherever it is.
                let dest = Bundle.main.bundlePath
                guard dest.hasSuffix(".app") else {
                    await fail("当前运行位置不是 .app 包（\(dest)），未替换"); return
                }
                let destDir = (dest as NSString).deletingLastPathComponent
                let staged = destDir + "/.Papack-staged-\(UUID().uuidString).app"
                let (ok, msg) = FS.dittoCopy(from: appSrc, to: staged)
                guard ok, FS.bundleID(ofApp: staged).lowercased() == "com.ssstingg.appmover",
                      FS.compareVersions(FS.appVersion(ofApp: staged).0, targetVersion) == 0
                else {
                    _ = FS.removeItem(staged)
                    await fail("复制新版失败/验证不过 \(msg)"); return
                }
                // The staged bundle must carry a valid code
                // signature before quarantine is cleared and it
                // replaces the running app.
                let (signCode, signOut) = FS.run("/usr/bin/codesign",
                    ["--verify", "--deep", "--strict", staged])
                guard signCode == 0 else {
                    _ = FS.removeItem(staged)
                    await fail("新版签名验证失败，未替换 \(signOut)")
                    return
                }
                _ = FS.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged])
                // Park the old copy beside dest under a known name
                // (not Trash: trashItem's resulting URL can come back
                // nil, and then rollback would not know where the old
                // version went -- deleting the new copy to "roll
                // back" could leave no app at all). Rollback here is
                // exact, and the new version is only removed once
                // the old one is provably back in place.
                let parkedOld = destDir + "/.Papack-old-\(UUID().uuidString).app"
                guard (try? fm.moveItem(atPath: dest, toPath: parkedOld)) != nil else {
                    _ = FS.removeItem(staged)
                    await fail("旧版暂存失败，未替换 \(dest)")
                    return
                }
                // Returns true only when the old copy is provably
                // back at dest. The new copy is deleted only after
                // that, never before.
                func rollback() -> Bool {
                    if FS.exists(dest), !FS.exists(staged) {
                        // Move the new copy back to the staged name.
                        _ = try? fm.moveItem(atPath: dest, toPath: staged)
                    }
                    if FS.exists(dest), FS.exists(staged) {
                        // Partial copy at dest; the intact new copy
                        // is still at staged, so clearing dest to
                        // make room for the old copy loses nothing.
                        _ = FS.removeItem(dest)
                    }
                    guard !FS.exists(dest),
                          (try? fm.moveItem(atPath: parkedOld, toPath: dest)) != nil
                    else { return false }
                    _ = FS.removeItem(staged)
                    return true
                }
                guard (try? fm.moveItem(atPath: staged, toPath: dest)) != nil,
                      FS.compareVersions(FS.appVersion(ofApp: dest).0, targetVersion) == 0
                else {
                    let rolledBack = rollback()
                    await fail(rolledBack
                        ? "替换 \(dest) 失败，已回滚旧版"
                        : "替换 \(dest) 失败且回滚未完成，旧版保留在 \(parkedOld)，新版未删除（在 \(dest) 或 \(staged)），请手动处理")
                    return
                }
                // Success: old copy to Trash (recoverable). If that
                // fails, say where it is instead of deleting it.
                if (try? fm.trashItem(at: URL(fileURLWithPath: parkedOld),
                                      resultingItemURL: nil)) == nil {
                    await MainActor.run {
                        self.addLog("⚠ 旧版移入废纸篓失败，保留在 \(parkedOld)，可手动删除。")
                    }
                }
                FS.refreshAppRegistration([dest])
                await MainActor.run {
                    self.updatingSelf = false
                    self.addLog("✓ 已升级到 v\(self.latestVersion ?? "")，正在重启 Papack…")
                }
                _ = FS.run("/usr/bin/open", ["-n", dest])
                try? await Task.sleep(nanoseconds: 500_000_000)
                await MainActor.run { NSApplication.shared.terminate(nil) }
            } catch {
                await fail(error.localizedDescription)
            }
        }
    }
    private var diskWatchTimer: Timer?
    private var diskWatchObservers: [NSObjectProtocol] = []
    private var diskCheckInFlight = false
    private var diskCheckGeneration = 0
    private var diskCheckBackoffUntil: Date? = nil

    /// Active profile = where NEW migrations go. Persisted across launches.
    var activeProfile: DiskProfile? {
        diskProfiles.first { $0.id == activeDiskProfileID } ?? diskProfiles.first
    }
    var extAppFolder: String {
        get { activeProfile?.appFolder ?? legacyExtAppFolder }
        set { updateActiveProfile(appFolder: newValue) }
    }
    var extDataFolder: String {
        get { activeProfile?.dataFolder ?? legacyExtDataFolder }
        set { updateActiveProfile(dataFolder: newValue) }
    }
    /// Every configured disk: identification / health / update handling
    /// scan ALL of them, so migrated items return to their own disk
    /// no matter which profile is active.
    var allAppFolders: [String] {
        let list = diskProfiles.map(\.appFolder)
        return list.isEmpty ? [legacyExtAppFolder] : Array(Set(list))
    }
    var allDataFolders: [String] {
        let list = diskProfiles.map(\.dataFolder)
        return list.isEmpty ? [legacyExtDataFolder] : Array(Set(list))
    }

    /// Load profiles; first launch converts the old single-disk setting
    /// into the first profile (nothing lost).
    func ensureDiskProfiles() {
        if diskProfiles.isEmpty,
           let data = diskProfilesJSON.data(using: .utf8),
           let list = try? JSONDecoder().decode([DiskProfile].self, from: data),
           !list.isEmpty {
            diskProfiles = list
        }
        if diskProfiles.isEmpty {
            let name = Self.defaultProfileName(appFolder: legacyExtAppFolder,
                                               dataFolder: legacyExtDataFolder)
            let profile = DiskProfile(id: UUID().uuidString, name: name,
                                      appFolder: legacyExtAppFolder,
                                      dataFolder: legacyExtDataFolder)
            diskProfiles = [profile]
            activeDiskProfileID = profile.id
            saveDiskProfiles()
            addLog("外置盘设置已升级为多盘配置：现有设置保存为「\(name)」（\(legacyExtAppFolder) / \(legacyExtDataFolder)）。")
        }
        if activeProfile == nil || !diskProfiles.contains(where: { $0.id == activeDiskProfileID }) {
            activeDiskProfileID = diskProfiles[0].id
        }
    }
    static func defaultProfileName(appFolder: String, dataFolder: String) -> String {
        for path in [appFolder, dataFolder] where path.hasPrefix("/Volumes/") {
            let parts = path.split(separator: "/")
            if parts.count >= 2 { return String(parts[1]) }
        }
        return "外置盘"
    }
    func saveDiskProfiles() {
        if let data = try? JSONEncoder().encode(diskProfiles),
           let json = String(data: data, encoding: .utf8) {
            diskProfilesJSON = json
        }
        if let active = activeProfile {
            legacyExtAppFolder = active.appFolder
            legacyExtDataFolder = active.dataFolder
        }
    }
    private func updateActiveProfile(appFolder: String? = nil, dataFolder: String? = nil) {
        ensureDiskProfiles()
        guard let active = activeProfile,
              let i = diskProfiles.firstIndex(where: { $0.id == active.id }) else { return }
        if let appFolder { diskProfiles[i].appFolder = appFolder }
        if let dataFolder { diskProfiles[i].dataFolder = dataFolder }
        saveDiskProfiles()
    }
    /// Validation shared by add/edit. Returns an error message, or nil.
    /// App folder + data folder MUST be on the same volume.
    func validateProfile(name: String, appFolder: String, dataFolder: String,
                         excludingID: String? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "先给这个外置盘起个名字（如 Disk、NAS）。" }
        if diskProfiles.contains(where: { $0.id != excludingID && $0.name == name }) {
            return "已有叫「\(name)」的外置盘配置，换个名字。"
        }
        let appFolder = FS.normalizedFolder(appFolder)
        let dataFolder = FS.normalizedFolder(dataFolder)
        // ".." components or a symlink inside the volume pointing
        // back to the internal disk must not disguise an internal
        // path as an external folder.
        for folder in [appFolder, dataFolder] {
            if folder.split(separator: "/").contains("..") {
                return "文件夹路径不能包含 ..，请直接选择外置盘上的文件夹。"
            }
            let declared = folder.split(separator: "/")
            let resolved = (FS.existingAncestor(folder) as NSString)
                .resolvingSymlinksInPath
            let resolvedComps = resolved.split(separator: "/")
            if declared.count >= 2,
               !(resolvedComps.count >= 2 && resolvedComps[0] == "Volumes"
                 && resolvedComps[1] == declared[1]) {
                return "这个文件夹实际指向 \(resolved)，不在所选外置盘上（可能是符号链接指回了内置盘），已拒绝。"
            }
        }
        guard appFolder.hasPrefix("/Volumes/"), dataFolder.hasPrefix("/Volumes/"),
              appFolder.split(separator: "/").count >= 3,
              dataFolder.split(separator: "/").count >= 3 else {
            return "应用文件夹和数据文件夹必须在外置盘上（/Volumes/… 形式），不能选内置盘路径。"
        }
        if appFolder == dataFolder
            || appFolder.hasPrefix(dataFolder + "/")
            || dataFolder.hasPrefix(appFolder + "/") {
            return "应用文件夹和数据文件夹不能相同，也不能一个套在另一个里面。"
        }
        switch FS.sameVolume(appFolder, dataFolder) {
        case .some(true): break
        case .some(false):
            return "应用文件夹和数据文件夹不在同一个硬盘上，必须选同一块盘里的两个文件夹。"
        case .none:
            return "无法确认两个文件夹在同一块盘（盘没挂载？）。接上盘、确认两个文件夹都存在后再保存。"
        }
        if diskProfiles.contains(where: { $0.id != excludingID
            && FS.normalizedFolder($0.appFolder) == appFolder
            && FS.normalizedFolder($0.dataFolder) == dataFolder }) {
            return "这组文件夹已经添加过了。"
        }
        return nil
    }
    @discardableResult
    func addDiskProfile(name: String, appFolder: String, dataFolder: String) -> String? {
        guard !busy, !repairing, !updatingSelf else { return "正在迁移/修复/升级中，等它结束再改外置盘配置。" }
        ensureDiskProfiles()
        if let err = validateProfile(name: name, appFolder: appFolder, dataFolder: dataFolder) {
            return err
        }
        let profile = DiskProfile(id: UUID().uuidString,
                                  name: name.trimmingCharacters(in: .whitespaces),
                                  appFolder: FS.normalizedFolder(appFolder),
                                  dataFolder: FS.normalizedFolder(dataFolder))
        diskProfiles.append(profile)
        activeDiskProfileID = profile.id
        saveDiskProfiles()
        addLog("已添加外置盘「\(profile.name)」并设为当前：应用 \(appFolder)，数据 \(dataFolder)。")
        refresh()
        return nil
    }
    @discardableResult
    func updateDiskProfile(_ profile: DiskProfile) -> String? {
        guard !busy, !repairing, !updatingSelf else { return "正在迁移/修复/升级中，等它结束再改外置盘配置。" }
        if let err = validateProfile(name: profile.name, appFolder: profile.appFolder,
                                     dataFolder: profile.dataFolder, excludingID: profile.id) {
            return err
        }
        guard let i = diskProfiles.firstIndex(where: { $0.id == profile.id }) else {
            return "这个配置不存在了。"
        }
        var normalized = profile
        normalized.appFolder = FS.normalizedFolder(profile.appFolder)
        normalized.dataFolder = FS.normalizedFolder(profile.dataFolder)
        diskProfiles[i] = normalized
        saveDiskProfiles()
        addLog("已更新外置盘「\(profile.name)」：应用 \(profile.appFolder)，数据 \(profile.dataFolder)。")
        refresh()
        return nil
    }
    func deleteDiskProfile(_ profile: DiskProfile) {
        guard !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在迁移/修复/升级中，等它结束再删外置盘配置。"); return
        }
        guard diskProfiles.count > 1 else {
            addLog("⚠ 至少保留一个外置盘配置，不能删最后一个。")
            return
        }
        diskProfiles.removeAll { $0.id == profile.id }
        if activeDiskProfileID == profile.id {
            activeDiskProfileID = diskProfiles[0].id
        }
        saveDiskProfiles()
        addLog("已删除外置盘配置「\(profile.name)」（只删配置，盘上文件未动；已迁移到这块盘的应用/数据仍按记录识别）。当前使用「\(activeProfile?.name ?? "")」。")
        refresh()
    }
    func selectDiskProfile(_ profile: DiskProfile) {
        guard !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在迁移/修复/升级中，等它结束再切换外置盘。"); return
        }
        guard activeDiskProfileID != profile.id else { return }
        activeDiskProfileID = profile.id
        saveDiskProfiles()
        addLog("当前外置盘切换为「\(profile.name)」：新迁移去这块盘；已迁移的应用/数据更新时仍回各自原来的盘。")
        refresh()
    }
    /// 盘掉线检测：挂载/卸载通知即时触发 + 每 5 秒定时兜底
    /// （NAS/SMB 掉线不一定发通知）。检测在后台跑：死掉的网络卷
    /// stat 可能卡很久，不能堵主线程。状态变化才刷新界面并写日志。
    func startDiskWatch() {
        guard diskWatchTimer == nil else { checkDiskConnections(); return }
        ensureDiskProfiles()
        checkDiskConnections()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkDiskConnections() }
        }
        RunLoop.main.add(timer, forMode: .common)
        diskWatchTimer = timer
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification,
                     NSWorkspace.didUnmountNotification,
                     NSWorkspace.willUnmountNotification] {
            let obs = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.checkDiskConnections() }
            }
            diskWatchObservers.append(obs)
        }
    }
    func checkDiskConnections() {
        guard !diskCheckInFlight else { return }
        // Rate limit after a watchdog timeout: a hung volume must
        // not pile up a new stuck stat thread every timer tick.
        if let until = diskCheckBackoffUntil, Date() < until { return }
        ensureDiskProfiles()
        let profiles = diskProfiles
        guard !profiles.isEmpty else { return }
        diskCheckInFlight = true
        diskCheckGeneration += 1
        let gen = diskCheckGeneration
        // Watchdog: a dead SMB/NAS volume can hang stat forever;
        // without this the in-flight flag would block every later
        // mount notification / timer tick and disk-drop detection
        // would be dead until relaunch. Timeout unlocks, backs off
        // (rate limit), and the generation check below discards
        // the stale hung result if it ever returns.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self, self.diskCheckInFlight,
                  self.diskCheckGeneration == gen else { return }
            self.diskCheckInFlight = false
            self.diskCheckBackoffUntil = Date().addingTimeInterval(30)
            self.addLog("⚠ 磁盘状态检测超时（某块盘无响应），稍后自动重试。")
        }
        Task.detached(priority: .utility) { [weak self] in
            let states: [String: Bool] = Dictionary(uniqueKeysWithValues: profiles.map { p in
                (p.id, FS.volumeMounted(forPath: p.appFolder)
                    && FS.volumeMounted(forPath: p.dataFolder))
            })
            // Lightweight capacity only (no diskutil/smartctl): the
            // sidebar renders from this cache, never probing on main.
            var capacities: [String: VolumeInfo] = [:]
            for p in profiles where states[p.id] == true {
                if let info = FS.volumeInfo(forPath: p.appFolder, includeRows: false) {
                    capacities[p.id] = info
                }
            }
            guard let self else { return }
            await self.applyDiskStates(states, profiles: profiles,
                                       capacities: capacities, generation: gen)
        }
    }
    private func applyDiskStates(_ states: [String: Bool], profiles: [DiskProfile],
                                 capacities: [String: VolumeInfo] = [:],
                                 generation: Int) {
        // Stale result from a check the watchdog already timed out:
        // never let it unlock/overwrite a newer check's state.
        guard generation == diskCheckGeneration else { return }
        diskCheckInFlight = false
        diskCheckBackoffUntil = nil
        capacityCache = capacities
        drainPendingAutoRepair()
        guard states != diskConnected else { return }
        let old = diskConnected
        diskConnected = states
        var reconnected: [DiskProfile] = []
        for p in profiles {
            guard let now = states[p.id], let was = old[p.id], now != was else { continue }
            addLog(now ? "✓ 外置盘「\(p.name)」已重新连接。"
                       : "⚠ 外置盘「\(p.name)」已断开（盘没挂载）。接上后自动恢复，迁移请等它连上再做。")
            if now { reconnected.append(p) }
        }
        // Disk came back: Dock/Launchpad icons may be question marks
        // from the drop. Auto-repair immediately (relink + refresh
        // LaunchServices/Dock/Spotlight registration) instead of
        // waiting for the user to notice. Triggered by mount
        // notification or the 5-second watch, whichever fires first.
        if !reconnected.isEmpty {
            let names = reconnected.map { "「\($0.name)」" }.joined(separator: "、")
            oneClickRepair(auto: true, reason: "外置盘\(names)已重新连接，自动修复图标与链接")
        }
    }

    // MARK: Dock preferences via CFPreferences
    // Directly rewriting com.apple.dock.plist bypasses cfprefsd:
    // the cached value can overwrite the edit (or the edit can
    // clobber newer Dock state). All Dock tile reads/writes go
    // through CFPreferences + synchronize instead. The backup file
    // keeps the previous persistent-apps for manual recovery.
    nonisolated func dockPersistentApps() -> [[String: Any]]? {
        CFPreferencesCopyAppValue("persistent-apps" as CFString,
                                  "com.apple.dock" as CFString)
            as? [[String: Any]]
    }
    /// Back up `oldTiles`, then set persistent-apps to `newTiles`
    /// via CFPreferences, synchronize, and restart Dock. Any
    /// failure leaves Dock preferences untouched (backup failure
    /// aborts before the set).
    nonisolated func writeDockPersistentApps(_ newTiles: [[String: Any]],
                                             replacing oldTiles: [[String: Any]]) -> Bool {
        let fm = FileManager.default
        let backup = NSHomeDirectory()
            + "/Library/Preferences/com.apple.dock.plist.papack-bak"
        let backupTmp = backup + ".tmp-" + String(UUID().uuidString.prefix(8))
        guard let backupData = try? PropertyListSerialization.data(
                fromPropertyList: ["persistent-apps": oldTiles],
                format: .binary, options: 0),
              (try? backupData.write(to: URL(fileURLWithPath: backupTmp),
                                     options: .atomic)) != nil
        else {
            try? fm.removeItem(atPath: backupTmp)
            return false
        }
        // replaceItemAt requires the destination to already exist, so
        // the very first backup (no .papack-bak yet) would always
        // fail and permanently disable every Dock fix on a fresh
        // install. Promote the tmp file by rename instead.
        if fm.fileExists(atPath: backup) {
            if (try? fm.replaceItemAt(URL(fileURLWithPath: backup),
                                      withItemAt: URL(fileURLWithPath: backupTmp))) == nil {
                try? fm.removeItem(atPath: backupTmp)
                return false
            }
        } else {
            try? fm.removeItem(atPath: backup)
            if (try? fm.moveItem(atPath: backupTmp, toPath: backup)) == nil {
                try? fm.removeItem(atPath: backupTmp)
                return false
            }
        }
        CFPreferencesSetAppValue("persistent-apps" as CFString,
                                 newTiles as NSArray,
                                 "com.apple.dock" as CFString)
        guard CFPreferencesAppSynchronize("com.apple.dock" as CFString) else {
            return false
        }
        _ = FS.run("/usr/bin/killall", ["Dock"])
        return true
    }

    /// 一键修复 / 接回盘自动修复。万无一失的顺序：
    /// 1) 掉盘的配置只提示、绝不乱修（盘没接上时任何“修复”都是瞎猜）；
    /// 2) 已连接的盘跑完整健康检查：断链凭记号/记录确证才重链、
    ///    链接被删重建、数据链接恢复、记号补写、临时副本清理；
    ///    两边都有数据/候选不唯一只报告，绝不删有数据的一边；
    /// 3) 所有已迁移应用刷新 LaunchServices + Spotlight 登记并通知
    ///    系统文件变化，Dock/启动台图标直接指外置位置，不变问号；
    /// 4) 逐行汇报结果。手动点 = 用户授意，确证项直接修；
    ///    自动触发时尊重「更新后自动迁移」开关（关 = 只刷新登记+报告）。
    /// 启动台/Apps 列表图标保障（macOS 27 实测 2026-12-19）：
    /// 原位符号链接不进启动台浏览列表——LaunchServices 把本体登记
    /// 在外置路径（directory=Other），/Applications 里的链接本身
    /// 不登记为主应用，所以搜索能搜到、列表里没有。旧版凭链接
    /// 存在就报「启动台图标正常」是误报，已改真实检测。
    /// 可靠入口是 Finder 别名（替身）：在 ~/Applications 放一个
    /// 指向外置本体的别名文件，启动台按别名收录。检测 = 别名
    /// 文件存在且能解析回外置本体；缺了就用 writeBookmarkData
    /// 补建（与 Finder「制作替身」同格式）。同名被占用绝不覆盖。
    /// Dock：绝不擅自添加图标；已有图标指向失效旧路径的，改指原位
    /// 链接（先备份 Dock 偏好），指向正常的只确认不动。

    nonisolated func ensureLaunchpadEntries(records: [MigrationRecord],
                                            recordsCorrupted: Bool = false) -> [RepairResultItem] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var items: [RepairResultItem] = []
        func item(_ r: MigrationRecord, _ text: String, _ status: Int) -> RepairResultItem {
            RepairResultItem(appName: r.name, iconPath: r.targetPath,
                             text: text, status: status)
        }
        let migratedApps = records.filter {
            $0.kind == "应用" && FS.exists($0.targetPath)
                && FS.volumeMounted(forPath: $0.targetPath)
        }
        // Orphaned install/restore temp bundles in Applications:
        // system rescans and re-registers their helpers within
        // seconds, so the temp bundle itself goes to Trash
        // (recoverable) or the blank icons never die.
        for temp in FS.staleTempAppBundles() {
            let base = (temp as NSString).lastPathComponent
            let (ok, msg) = FS.trashItem(temp)
            if ok {
                let trashCopy = "\(home)/.Trash/\(base)"
                FS.unregisterAppRegistration([temp, trashCopy])
                FS.unregisterAppRegistrationDelayed([temp, trashCopy])
                items.append(RepairResultItem(
                    appName: "", iconPath: "",
                    text: "已把安装/恢复临时包 \(base) 移入废纸篓并注销登记（它在应用文件夹里会被系统反复登记，空白图标清不掉；废纸篓里仍可恢复）",
                    status: 0))
            } else {
                items.append(RepairResultItem(
                    appName: "", iconPath: "",
                    text: "安装/恢复临时包 \(base) 移入废纸篓失败：\(msg)，空白图标可能还在",
                    status: 1))
            }
        }
        // Broken/blank Launchpad+Spotlight icons: LaunchServices
        // still registers deleted/trashed bundles and their nested
        // helpers (WorkBuddy AI 2026-12-20: old version deleted,
        // helpers showed as blank grid icons). Unregister only;
        // files in Trash stay recoverable.
        let staleRegs = FS.staleRegisteredAppPaths()
        if !staleRegs.isEmpty {
            FS.unregisterAppRegistration(staleRegs)
            FS.unregisterAppRegistrationDelayed(staleRegs)
            let names = Array(Set(staleRegs.map {
                ($0 as NSString).lastPathComponent
            })).sorted()
            items.append(RepairResultItem(
                appName: "", iconPath: "",
                text: "已清理启动台/Spotlight 损坏图标登记 \(staleRegs.count) 项（\(names.prefix(6).joined(separator: "、"))\(names.count > 6 ? " 等" : "")；已删除/废纸篓应用残留，文件未动，废纸篓里仍可恢复）",
                status: 0))
        }
        // Sweep stale launchers whose migrated record is gone (app
        // restored/deleted). Disk not mounted: keep, never guess.
        // Records file unreadable: the record list may be incomplete,
        // so a "missing" record proves nothing -- delete no stub.
        let homeApps = "\(home)/Applications"
        if recordsCorrupted {
            items.append(RepairResultItem(
                appName: "", iconPath: "",
                text: "迁移记录文件损坏/读不出，已保留原文件不覆盖；启动台启动器清理已暂停（记录不全时不删启动器），先处理损坏的记录文件",
                status: 1))
        }
        for e in (try? fm.contentsOfDirectory(atPath: homeApps)) ?? []
        where e.hasSuffix(".app") && !recordsCorrupted {
            let stub = "\(homeApps)/\(e)"
            guard let target = FS.launcherTarget(ofApp: stub) else { continue }
            let alive = records.contains {
                $0.kind == "应用" && $0.targetPath == target
            }
            if !alive && FS.volumeMounted(forPath: target) {
                try? fm.removeItem(atPath: stub)
            }
        }
        for r in migratedApps {
            // Stale same-bundle-ID copy in Trash can win LaunchServices
            // preference (root volume, system-managed) and hide the
            // external app from the Apps browse list: unregister it
            // (file itself untouched, still recoverable from Trash).
            let base = (r.targetPath as NSString).lastPathComponent
            let trashCopy = "\(home)/.Trash/\(base)"
            if FS.exists(trashCopy), !r.bundleID.isEmpty,
               FS.bundleID(ofApp: trashCopy).lowercased() == r.bundleID.lowercased() {
                let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
                _ = FS.run(lsregister, ["-u", trashCopy])
            }
            let stubPath = "\(homeApps)/\(base)"
            if FS.launcherTarget(ofApp: stubPath) == r.targetPath {
                // Healthy stub: still refresh LS/Spotlight registration
                // silently (stale registration = missing Launchpad icon
                // even though the stub exists). Not reported as a fix.
                FS.refreshAppRegistration([stubPath, r.targetPath])
                continue
            }
            if FS.exists(stubPath) || FS.isSymlink(stubPath) {
                items.append(item(r,
                    "启动台入口同名被占用，未覆盖，手动确认 ~/Applications/\(base)", 1))
                continue
            }
            if !r.bundleID.isEmpty,
               FS.bundleID(ofApp: r.targetPath).lowercased() != r.bundleID.lowercased() {
                items.append(item(r, "外置本体 Bundle ID 与记录对不上，未补启动台入口", 1))
                continue
            }
            // Remove the old Finder-alias attempt (alias-file is not
            // collected by the Apps browse list on macOS 26/27).
            let aliasName = base.hasSuffix(".app") ? String(base.dropLast(4)) : base
            let aliasPath = "\(homeApps)/\(aliasName)"
            if let resolved = try? URL(resolvingAliasFileAt:
                    URL(fileURLWithPath: aliasPath)),
               resolved.path == r.targetPath {
                try? fm.removeItem(atPath: aliasPath)
            }
            // Real launcher bundle in ~/Applications: the only entry
            // form the Apps browse list collects for an external app.
            let macosDir = "\(stubPath)/Contents/MacOS"
            let resDir = "\(stubPath)/Contents/Resources"
            try? fm.createDirectory(atPath: macosDir, withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: resDir, withIntermediateDirectories: true)
            let quoted = "'" + r.targetPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let script = "#!/bin/sh\nexec /usr/bin/open \(quoted)\n"
            let exePath = "\(macosDir)/launcher"
            var info: [String: Any] = [
                "CFBundleName": r.name,
                "CFBundleDisplayName": r.name,
                "CFBundleIdentifier": (r.bundleID.isEmpty
                    ? "com.papack.launcher" : r.bundleID) + ".papack-launcher",
                "CFBundleExecutable": "launcher",
                "CFBundlePackageType": "APPL",
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": "1.0",
                "PapackLauncherTarget": r.targetPath,
                "PapackLauncherFor": r.bundleID,
            ]
            if let icon = FS.infoPlist(ofApp: r.targetPath)?["CFBundleIconFile"] as? String,
               !icon.isEmpty {
                let iconBase = (icon as NSString).lastPathComponent
                let iconName = iconBase.hasSuffix(".icns") ? iconBase : iconBase + ".icns"
                let src = "\(r.targetPath)/Contents/Resources/\(iconName)"
                if FS.exists(src) {
                    try? fm.copyItem(atPath: src, toPath: "\(resDir)/\(iconName)")
                    info["CFBundleIconFile"] = iconName
                }
            }
            let wroteScript = (try? script.write(toFile: exePath,
                atomically: true, encoding: .utf8)) != nil
            try? fm.setAttributes([.posixPermissions: 0o755],
                                  ofItemAtPath: exePath)
            let plistData = try? PropertyListSerialization.data(
                fromPropertyList: info, format: .xml, options: 0)
            let wrotePlist = plistData.flatMap {
                try? $0.write(to: URL(fileURLWithPath:
                    "\(stubPath)/Contents/Info.plist"))
            } != nil
            if wroteScript && wrotePlist
                && FS.launcherTarget(ofApp: stubPath) == r.targetPath {
                _ = FS.run("/usr/bin/codesign",
                           ["--force", "--deep", "--sign", "-", stubPath])
                FS.refreshAppRegistration([stubPath, r.targetPath])
                items.append(item(r,
                    "已补启动台入口（~/Applications/\(base) 启动器指向外置本体；链接和别名都不进启动台列表），打开启动台确认图标", 0))
            } else {
                try? fm.removeItem(atPath: stubPath)
                items.append(item(r,
                    "补启动台入口失败，应用本体在 \(r.targetPath)，Spotlight 搜索可打开", 1))
            }
        }
        // Dock: fix existing tiles only, never add new ones.
        if var tiles = dockPersistentApps() {
            let originalTiles = tiles
            var dockOK: [MigrationRecord] = []
            var dockFixed: [MigrationRecord] = []
            var changed = false

            // Dead tiles first: pointing at Trash or a deleted bundle
            // (deleted app's Dock icon survived, bookmark followed it
            // into Trash — WorkBuddy AI 2026-12-20). Repoint to a
            // remaining same-bundle-ID copy when one exists, else
            // remove the tile. Tiles for migrated apps and apps on
            // unmounted volumes are never touched here.
            let migratedBIDs = Set(migratedApps.map {
                $0.bundleID.lowercased()
            }.filter { !$0.isEmpty })
            let migratedTargets = Set(migratedApps.map(\.targetPath))
            var keptTiles: [[String: Any]] = []
            for var tileDict in tiles {
                guard var tile = tileDict["tile-data"] as? [String: Any],
                      var fileData = tile["file-data"] as? [String: Any],
                      let urlStr = fileData["_CFURLString"] as? String
                else { keptTiles.append(tileDict); continue }
                var path = urlStr
                if path.hasPrefix("file://") { path = String(path.dropFirst(7)) }
                path = path.removingPercentEncoding ?? path
                if path.hasSuffix("/") { path = String(path.dropLast()) }
                let tileBID = (tile["bundle-identifier"] as? String) ?? ""
                if migratedTargets.contains(path)
                    || (!tileBID.isEmpty
                        && migratedBIDs.contains(tileBID.lowercased())) {
                    keptTiles.append(tileDict)
                    continue
                }
                let resolved = FS.dockBookmarkResolvedPath(tile)
                let resolvedAlive = resolved.map {
                    FS.exists($0) && !FS.isTrashPath($0)
                } ?? false
                let dead = FS.isTrashPath(path)
                    || (resolved.map { FS.isTrashPath($0) } ?? false)
                    || (!FS.exists(path)
                        && FS.volumeMounted(forPath: path)
                        && !resolvedAlive)
                if !dead {
                    // App moved: bookmark resolves to the new home.
                    if let resolved, resolved != path, resolvedAlive,
                       let book = FS.dockBookmark(forPath: resolved) {
                        fileData["_CFURLString"] =
                            URL(fileURLWithPath: resolved).absoluteString
                        tile["file-data"] = fileData
                        tile["book"] = book
                        tile["file-type"] = 41
                        tileDict["tile-data"] = tile
                        changed = true
                        items.append(RepairResultItem(
                            appName: (tile["file-label"] as? String) ?? "",
                            iconPath: resolved,
                            text: "Dock 图标指向已修复（应用已移动，改指新位置，未新增图标，Dock 偏好已备份）",
                            status: 0))
                    }
                    keptTiles.append(tileDict)
                    continue
                }
                if let remaining = remainingInstalledApp(
                       bundleID: tileBID, excluding: [path]),
                   let book = FS.dockBookmark(forPath: remaining) {
                    fileData["_CFURLString"] =
                        URL(fileURLWithPath: remaining).absoluteString
                    tile["file-data"] = fileData
                    tile["book"] = book
                    tile["file-type"] = 41
                    tileDict["tile-data"] = tile
                    keptTiles.append(tileDict)
                    changed = true
                    items.append(RepairResultItem(
                        appName: (tile["file-label"] as? String) ?? "",
                        iconPath: remaining,
                        text: "Dock 图标指向已修复（原副本已删除，改指本机同应用，未新增图标，Dock 偏好已备份）",
                        status: 0))
                    continue
                }
                changed = true
                items.append(RepairResultItem(
                    appName: (tile["file-label"] as? String) ?? "",
                    iconPath: "",
                    text: "已移除 Dock 损坏图标（指向已删除/废纸篓里的应用，未新增图标，Dock 偏好已备份）",
                    status: 0))
            }
            tiles = keptTiles
            for i in tiles.indices {
                guard var tile = tiles[i]["tile-data"] as? [String: Any],
                      var fileData = tile["file-data"] as? [String: Any],
                      let urlStr = fileData["_CFURLString"] as? String
                else { continue }
                var path = urlStr
                if path.hasPrefix("file://") { path = String(path.dropFirst(7)) }
                path = path.removingPercentEncoding ?? path
                if path.hasSuffix("/") { path = String(path.dropLast()) }
                let tileBID = (tile["bundle-identifier"] as? String) ?? ""
                guard let r = migratedApps.first(where: {
                    (!tileBID.isEmpty && !$0.bundleID.isEmpty
                        && $0.bundleID.lowercased() == tileBID.lowercased())
                    || (tileBID.isEmpty
                        && ($0.targetPath as NSString).lastPathComponent
                            == (path as NSString).lastPathComponent
                        && (path == $0.targetPath || path == $0.sourcePath
                            || !FS.exists(path)))
                }) else {
                    // App fully restored (record gone) but Dock still
                    // points at the deleted external copy: question
                    // mark / won't open (Transmit 2026-12-20). Repoint
                    // to the real local bundle when bundle IDs match.
                    let local = "/Applications/" + (path as NSString).lastPathComponent
                    if !FS.exists(path), FS.exists(local),
                       !tileBID.isEmpty,
                       FS.bundleID(ofApp: local).lowercased() == tileBID.lowercased(),
                       let book = FS.dockBookmark(forPath: local) {
                        fileData["_CFURLString"] =
                            URL(fileURLWithPath: local).absoluteString
                        tile["file-data"] = fileData
                        tile["book"] = book
                        tile["file-type"] = 41
                        tiles[i]["tile-data"] = tile
                        changed = true
                        items.append(RepairResultItem(
                            appName: (tile["file-label"] as? String) ?? "",
                            iconPath: local,
                            text: "Dock 图标指向已修复（外置副本已不存在，改指本机应用，未新增图标，Dock 偏好已备份）",
                            status: 0))
                    }
                    continue
                }
                // Path string right is NOT enough: a dead bookmark
                // (deleted inode from restore/migrate at same path)
                // shows a Dock question mark. Validate + regenerate.
                // Dock must point at the external real bundle, not the
                // /Applications symlink: a symlink tile shows the alias
                // arrow badge (user reported 2026-12-20).
                if path == r.targetPath,
                   (tile["file-type"] as? Int) == 41,
                   FS.dockBookmarkOK(tile, expected: [r.targetPath]) {
                    dockOK.append(r)
                } else if FS.exists(r.targetPath),
                          let book = FS.dockBookmark(forPath: r.targetPath) {
                    fileData["_CFURLString"] =
                        URL(fileURLWithPath: r.targetPath).absoluteString
                    tile["file-data"] = fileData
                    tile["book"] = book
                    // file-type 13 = alias/symlink tile: Dock keeps the
                    // arrow badge even after path/book point at the real
                    // external bundle. 41 = normal app tile (verified
                    // against every other persistent app 2026-12-20).
                    tile["file-type"] = 41
                    if !r.bundleID.isEmpty { tile["bundle-identifier"] = r.bundleID }
                    tiles[i]["tile-data"] = tile
                    changed = true
                    dockFixed.append(r)
                }
            }
            if changed {
                // Backup failure = abort inside the helper: never
                // change Dock prefs (and killall Dock) without a
                // recoverable copy of the previous tiles.
                if writeDockPersistentApps(tiles, replacing: originalTiles) {
                    for r in dockFixed {
                        items.append(item(r, "Dock 图标指向已修复（未新增图标，Dock 偏好已备份）", 0))
                    }
                } else {
                    items.append(RepairResultItem(appName: "", iconPath: "", text: "Dock 偏好备份/写入失败，未改动 Dock", status: 1))
                }
            }
            _ = dockOK   // healthy Dock tiles are not reported every time
        }
        return items
    }



    /// A still-installed copy of bundleID in the standard app
    /// folders (launcher stubs and Trash copies don't count).
    nonisolated func remainingInstalledApp(bundleID: String,
                                           excluding: Set<String>) -> String? {
        guard !bundleID.isEmpty else { return nil }
        let home = NSHomeDirectory()
        for dir in ["/Applications", "\(home)/Applications",
                    "/System/Applications"] {
            for e in (try? FileManager.default
                .contentsOfDirectory(atPath: dir)) ?? []
            where e.hasSuffix(".app") {
                let p = dir + "/" + e
                if excluding.contains(p) || FS.isTrashPath(p) { continue }
                if FS.launcherTarget(ofApp: p) != nil { continue }
                if FS.exists(p),
                   FS.bundleID(ofApp: p).lowercased()
                       == bundleID.lowercased() {
                    return p
                }
            }
        }
        return nil
    }

    /// Remove Dock tiles for a deleted app (matched by bundle ID,
    /// deleted paths, or a Trash path with the same bundle name).
    /// If another copy of the same bundle ID is still installed,
    /// tiles are repointed at it instead of removed. Backs up Dock
    /// prefs first, restarts Dock only when changed.
    @discardableResult
    nonisolated func removeDockTiles(bundleID: String,
                                     paths: Set<String>) -> [String] {
        if let remaining = remainingInstalledApp(bundleID: bundleID,
                                                 excluding: paths) {
            _ = fixDockTiles(oldPaths: Array(paths), newPath: remaining,
                             bundleID: bundleID)
            return []
        }
        guard let tiles = dockPersistentApps() else { return [] }
        let bases = Set(paths.map { ($0 as NSString).lastPathComponent })
        var kept: [[String: Any]] = []
        var removed: [String] = []
        for tileDict in tiles {
            guard let tile = tileDict["tile-data"] as? [String: Any],
                  let fileData = tile["file-data"] as? [String: Any],
                  let urlStr = fileData["_CFURLString"] as? String
            else { kept.append(tileDict); continue }
            var path = urlStr
            if path.hasPrefix("file://") { path = String(path.dropFirst(7)) }
            path = path.removingPercentEncoding ?? path
            if path.hasSuffix("/") { path = String(path.dropLast()) }
            let tileBID = (tile["bundle-identifier"] as? String) ?? ""
            let mine = paths.contains(path)
                || (!bundleID.isEmpty
                    && tileBID.lowercased() == bundleID.lowercased()
                    && (!FS.exists(path) || FS.isTrashPath(path)))
                || (FS.isTrashPath(path)
                    && bases.contains((path as NSString).lastPathComponent))
            if mine {
                removed.append((tile["file-label"] as? String)
                    ?? (path as NSString).lastPathComponent)
            } else {
                kept.append(tileDict)
            }
        }
        guard !removed.isEmpty else { return [] }
        // Backup failure = abort inside the helper, Dock untouched.
        guard writeDockPersistentApps(kept, replacing: tiles)
        else { return [] }
        return removed
    }

    /// After an app is deleted (moved to Trash): remove its
    /// Launchpad launcher stub, unregister the bundle + nested
    /// helpers + Trash copies from LaunchServices, and remove its
    /// Dock tile, so no broken/blank icons survive the delete.
    /// The trashed bundle itself stays recoverable.
    nonisolated func cleanupDeletedAppIcons(path: String,
                                            linkTarget: String,
                                            bundleID: String) -> String {
        let home = NSHomeDirectory()
        let base = (path as NSString).lastPathComponent
        var gone: [String] = [path]
        if !linkTarget.isEmpty { gone.append(linkTarget) }
        let stub = "\(home)/Applications/\(base)"
        if let t = FS.launcherTarget(ofApp: stub),
           t == linkTarget
               || (!bundleID.isEmpty
                   && (FS.infoPlist(ofApp: stub)?["PapackLauncherFor"]
                       as? String)?.lowercased() == bundleID.lowercased()) {
            try? FileManager.default.removeItem(atPath: stub)
            gone.append(stub)
        }
        let trashCopies = FS.trashAppCopies(baseName: base,
                                            bundleID: bundleID)
        let n = FS.unregisterAppRegistration(gone + trashCopies)
        FS.unregisterAppRegistrationDelayed(gone + trashCopies)
        let removed = removeDockTiles(bundleID: bundleID,
                                      paths: Set(gone + trashCopies))
        let dockNote = removed.isEmpty
            ? "" : "，移除 Dock 图标 \(removed.joined(separator: "、"))"
        return "  ✓ Dock/启动台/Spotlight 图标已清理（注销系统登记 \(n) 项\(dockNote)；应用本体仍在废纸篓可恢复）。"
    }

    /// Point existing Dock tiles that referenced oldPaths (or a now
    /// nonexistent same-name path) at newPath. Never adds tiles.
    /// Backs up Dock prefs first, restarts Dock only when changed.
    @discardableResult
    nonisolated func fixDockTiles(oldPaths: [String], newPath: String,
                                  bundleID: String = "") -> Bool {
        guard var tiles = dockPersistentApps() else { return false }
        let originalTiles = tiles
        let base = (newPath as NSString).lastPathComponent
        var changed = false
        for i in tiles.indices {
            guard var tile = tiles[i]["tile-data"] as? [String: Any],
                  var fileData = tile["file-data"] as? [String: Any],
                  let urlStr = fileData["_CFURLString"] as? String
            else { continue }
            var path = urlStr
            if path.hasPrefix("file://") { path = String(path.dropFirst(7)) }
            path = path.removingPercentEncoding ?? path
            if path.hasSuffix("/") { path = String(path.dropLast()) }
            let tileBID = (tile["bundle-identifier"] as? String) ?? ""
            let mine = oldPaths.contains(path) || path == newPath
                || (!bundleID.isEmpty && tileBID.lowercased() == bundleID.lowercased()
                    && (!FS.exists(path) || FS.isTrashPath(path)))
                || ((path as NSString).lastPathComponent == base && !FS.exists(path))
            guard mine else { continue }
            // Same path string + dead bookmark = Dock question mark
            // (restore/migrate replaced the inode). Regenerate book.
            if path == newPath,
               (tile["file-type"] as? Int) == 41,
               FS.dockBookmarkOK(tile, expected: [newPath] + oldPaths) {
                continue
            }
            guard FS.exists(newPath),
                  let book = FS.dockBookmark(forPath: newPath) else { continue }
            fileData["_CFURLString"] = URL(fileURLWithPath: newPath).absoluteString
            tile["file-data"] = fileData
            tile["book"] = book
            // Clear alias tile type (13) or Dock keeps the arrow badge.
            tile["file-type"] = 41
            if !bundleID.isEmpty { tile["bundle-identifier"] = bundleID }
            tiles[i]["tile-data"] = tile
            changed = true
        }
        guard changed else { return false }
        // Backup failure = abort inside the helper, Dock untouched.
        return writeDockPersistentApps(tiles, replacing: originalTiles)
    }

    /// 迁移/迁回完成后自动修复启动台和 Dock 图标，不用手动点
    /// 一键修复：补启动台入口、清失效启动器、修 Dock 失效指向、
    /// 刷新系统登记。只报真修了的。
    nonisolated func autoFixIconsAfterMove() async {
        let (records, corrupted) = await MainActor.run {
            (self.records, !self.recordsCorruptedPaths.isEmpty)
        }
        let items = ensureLaunchpadEntries(records: records,
                                           recordsCorrupted: corrupted)
        var regPaths: [String] = []
        for r in records where r.kind == "应用" && FS.exists(r.targetPath) {
            regPaths += [r.sourcePath, r.targetPath]
        }
        if !regPaths.isEmpty { FS.refreshAppRegistration(regPaths) }
        for item in items {
            let prefix = item.status == 0 ? "✓" : "⚠"
            await MainActor.run {
                self.addLog("\(prefix) \(item.appName) \(item.text)")
            }
        }
        let warnings = items.filter { $0.status > 0 }.count
        await MainActor.run {
            self.addLog(warnings == 0
                ? "✓ 启动台和 Dock 图标已自动修复，不用手动点一键修复。"
                : "⚠ 启动台/Dock 有 \(warnings) 项未修复，见上方日志。")
        }
    }

    /// Apps sitting in a configured external Applications folder are
    /// migrated apps, record or not (e.g. copied there by hand, like
    /// Draw Things): scan the folder so they join 已迁移应用 and the
    /// repair scope instead of being invisible. A real internal copy
    /// with no marker/record is a duplicate, not a migration — left
    /// to the 待处理 flow, never adopted here.
    nonisolated func discoverExternalApps(profiles: [DiskProfile],
                                          records: [MigrationRecord]) -> [MigrationRecord] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let leaveMarkerPref = UserDefaults.standard.object(forKey: "leaveMarker") as? Bool ?? true
        var out: [MigrationRecord] = []
        var seenTargets = Set<String>()
        for profile in profiles
        where FS.volumeMounted(forPath: profile.appFolder) && FS.exists(profile.appFolder) {
            // Top level plus one nested level, same as /Applications scan.
            var entries: [(name: String, target: String)] = []
            for e in ((try? fm.contentsOfDirectory(atPath: profile.appFolder)) ?? []).sorted() {
                if e.hasSuffix(".app") {
                    entries.append((e, "\(profile.appFolder)/\(e)"))
                } else if !e.hasPrefix(".") {
                    let sub = "\(profile.appFolder)/\(e)"
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: sub, isDirectory: &isDir), isDir.boolValue {
                        for f in ((try? fm.contentsOfDirectory(atPath: sub)) ?? []).sorted()
                        where f.hasSuffix(".app") {
                            entries.append((f, "\(sub)/\(f)"))
                        }
                    }
                }
            }
            for (e, target) in entries {
                guard !seenTargets.contains(target), !FS.isSymlink(target),
                      FS.launcherTarget(ofApp: target) == nil else { continue }
                let name = String(e.dropLast(4))
                if name == "Papack" { continue }
                let bid = FS.bundleID(ofApp: target)
                if bid.isEmpty { continue }
                seenTargets.insert(target)
                if let existing = records.first(where: {
                    $0.kind == "应用" && $0.targetPath == target }) {
                    out.append(existing)
                    continue
                }
                let marker = FS.readMarker(target: target, kind: "应用")
                var source = marker?.sourcePath ?? ""
                if source.isEmpty {
                    for root in ["/Applications", "\(home)/Applications"]
                    where FS.linkTarget("\(root)/\(e)") == target {
                        source = "\(root)/\(e)"
                        break
                    }
                }
                if source.isEmpty { source = "/Applications/\(e)" }
                // Real internal copy + no marker = duplicate pair.
                if marker == nil, FS.exists(source), !FS.isSymlink(source) { continue }
                if FS.isSymlink(source), FS.linkTarget(source) != target { continue }
                let candidate = MigrationRecord(
                    kind: "应用", name: marker?.appName ?? name,
                    bundleID: marker?.bundleID.isEmpty == false ? marker!.bundleID : bid,
                    sourcePath: source, targetPath: target,
                    date: marker?.date ?? Date().timeIntervalSince1970, size: 0,
                    confidence: marker?.confidence
                        ?? (FS.linkTarget(source) == target ? "confirmed" : "guessed"),
                    leaveMarker: marker != nil ? true : leaveMarkerPref,
                    dataScope: marker?.dataScope,
                    dataPairs: marker?.dataPairs)
                // Marker fields come from external-disk JSON: a forged
                // marker must never inject an arbitrary sourcePath /
                // dataPairs into records (same gate as record load).
                guard isValidRecord(candidate,
                                    appFolders: profiles.map(\.appFolder),
                                    dataFolders: profiles.map(\.dataFolder))
                else { continue }
                out.append(candidate)
            }
        }
        return out
    }

    /// Adopt discovered external apps into the records (persisted).
    /// Returns the full record list + the newly adopted ones.
    nonisolated func adoptExternalApps(profiles: [DiskProfile],
                                       records: [MigrationRecord]) async
        -> (records: [MigrationRecord], adopted: [MigrationRecord]) {
        let discovered = discoverExternalApps(profiles: profiles, records: records)
        // Judge by target (same key discover uses): an app hand-moved
        // to another disk has the same sourcePath as the stale record
        // but a new target, and must still be adopted. Within fresh,
        // one source can only be adopted once (two disks holding the
        // same app: first discovered wins, never two records racing
        // for one /Applications link).
        var seenSources = Set<String>()
        let fresh = discovered.filter { d in
            !records.contains { $0.kind == "应用" && $0.targetPath == d.targetPath }
                && seenSources.insert(d.sourcePath).inserted
        }
        if fresh.isEmpty { return (records, []) }
        let merged = await MainActor.run { () -> [MigrationRecord] in
            for r in fresh {
                self.addRecord(kind: "应用", name: r.name, bundleID: r.bundleID,
                               source: r.sourcePath, target: r.targetPath, size: 0,
                               confidence: r.confidence ?? "guessed",
                               leaveMarker: r.leaveMarker,
                               dataScope: r.dataScope, dataPairs: r.dataPairs)
            }
            return self.records
        }
        return (merged, fresh)
    }

    /// Collect scattered legacy markers into the two marker folders
    /// (app markers -> the chosen external app folder/.papack-markers, data markers
    /// -> the chosen external data folder/.papack-markers). Records that chose "no
    /// marker" are left alone.
    nonisolated func migrateScatteredMarkers(profiles: [DiskProfile],
                                             records: [MigrationRecord]) -> Int {
        let fm = FileManager.default
        var todo: [(target: String, kind: String)] = []
        var seen = Set<String>()
        func add(_ target: String, _ kind: String) {
            let key = kind + "|" + target
            guard seen.insert(key).inserted else { return }
            if records.contains(where: {
                $0.kind == kind && $0.targetPath == target && $0.leaveMarker == false
            }) { return }
            todo.append((target, kind))
        }
        for r in records { add(r.targetPath, r.kind) }
        for profile in profiles {
            for e in (try? fm.contentsOfDirectory(atPath: profile.appFolder)) ?? []
            where e.hasSuffix(".app.papack.json") {
                add("\(profile.appFolder)/" + String(e.dropLast(".papack.json".count)), "应用")
            }
            if let en = fm.enumerator(atPath: profile.dataFolder) {
                // rel == ".papack.json" (data root itself) is NOT a
                // data-item marker: targets are dataFolder/<app>/<kind>-<base>,
                // so a root marker has no item to attach to. Skipping it
                // is correct; treating dataFolder as target would corrupt
                // the marker targetPath.
                for case let rel as String in en where rel.hasSuffix("/.papack.json") {
                    add("\(profile.dataFolder)/" + String(rel.dropLast("/.papack.json".count)), "数据")
                }
            }
        }
        var moved = 0
        for item in todo where FS.migrateLegacyMarker(target: item.target, kind: item.kind) {
            moved += 1
        }
        return moved
    }

    func oneClickRepair(auto: Bool, reason: String) {
        if repairing || busy || updatingSelf || loading {
            // Auto repair (disk reconnect) queues and runs when the
            // current operation finishes; manual clicks just wait.
            if auto {
                if pendingAutoRepair == nil {
                    addLog("🔧 外置盘已重新连接，但正在忙，自动修复已排队，忙完自动补跑。")
                }
                pendingAutoRepair = reason
            } else {
                addLog("⚠ 正在迁移/扫描/升级中，一键修复等它结束再点。")
            }
            return
        }
        ensureDiskProfiles()
        loadRecords()
        let profiles = diskProfiles
        var recordsSnapshot = records
        let recordsCorruptedSnapshot = !recordsCorruptedPaths.isEmpty
        let allowFix = auto ? autoFixUpdates : true
        repairing = true
        addLog("🔧 \(auto ? "自动修复" : "一键修复")开始：\(reason)\(allowFix ? "" : "（自动处理已关闭：只刷新登记并报告，不动链接）")")
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var items: [RepairResultItem] = []
            // Health/duplicate notices arrive as sentences; file each
            // under the app it names so the popup groups by app
            // （图标+名称+修复了什么） instead of a paragraph blob.
            func noticeItem(_ raw: String) -> RepairResultItem {
                var text = raw.trimmingCharacters(in: .whitespaces)
                var status = 0
                if text.hasPrefix("✗") || text.contains("失败") { status = 2 }
                else if text.hasPrefix("⚠") || text.contains("未处理")
                    || text.contains("未自动") || text.contains("正在运行")
                    || text.contains("没接上") || text.contains("断了")
                    || text.contains("不可用") || text.contains("找不到")
                    || text.contains("双份仍在") || text.contains("未丢数据") {
                    status = 1
                }
                text = text.trimmingCharacters(
                    in: CharacterSet(charactersIn: "✓⚠✗ "))
                if text.hasSuffix("。") { text = String(text.dropLast()) }
                let named = recordsSnapshot
                    .filter { !$0.name.isEmpty && text.contains($0.name) }
                    .sorted { $0.name.count > $1.name.count }.first
                guard let named else {
                    return RepairResultItem(appName: "", iconPath: "",
                                            text: text, status: status)
                }
                let app = recordsSnapshot.first {
                    $0.kind == "应用"
                        && ($0.name == named.name
                            || (!named.bundleID.isEmpty
                                && $0.bundleID.lowercased()
                                    == named.bundleID.lowercased()))
                }
                var body = text
                for prefix in ["\(named.name)：", "\(named.name) ", named.name]
                where body.hasPrefix(prefix) {
                    body = String(body.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespaces)
                    break
                }
                if body.isEmpty { body = text }
                return RepairResultItem(
                    appName: app?.name ?? named.name,
                    iconPath: app?.targetPath ?? "",
                    text: body, status: status)
            }
            var connected: [DiskProfile] = []
            for p in profiles {
                if FS.volumeMounted(forPath: p.appFolder)
                    && FS.volumeMounted(forPath: p.dataFolder) {
                    connected.append(p)
                } else {
                    items.append(RepairResultItem(appName: "", iconPath: "", text: "外置盘「\(p.name)」没接上，已跳过这块盘，未乱修；接上后会自动修复", status: 1))
                    await MainActor.run {
                        self.addLog("⚠ 外置盘「\(p.name)」没接上，修复跳过这块盘。")
                    }
                }
            }
            if !connected.isEmpty {
                // External Applications folder scan: apps living there
                // without a record (hand-copied, e.g. Draw Things) join
                // 已迁移应用 + repair scope now, not invisible forever.
                let adoption = await self.adoptExternalApps(profiles: connected,
                                                            records: recordsSnapshot)
                recordsSnapshot = adoption.records
                for r in adoption.adopted {
                    items.append(RepairResultItem(
                        appName: r.name, iconPath: r.targetPath,
                        text: "已识别外置应用文件夹里的应用，纳入已迁移管理（\(r.targetPath)）",
                        status: 0))
                    await MainActor.run {
                        self.addLog("✓ 识别外置应用 \(r.name)：\(r.targetPath)，已纳入已迁移管理。")
                    }
                }
                // Bundles already on a NAS that must not live there
                // (migrated before the block existed, or hand-copied):
                // report loudly, never silently move them.
                for r in recordsSnapshot where r.kind == "应用"
                    && FS.isNetworkPath(r.targetPath) && FS.exists(r.targetPath) {
                    if let blockMsg = FS.networkBundleBlockMessage(
                        r.targetPath, r.name,
                        destFolder: (r.targetPath as NSString)
                            .deletingLastPathComponent) {
                        items.append(RepairResultItem(
                            appName: r.name, iconPath: r.targetPath,
                            text: "本体在 NAS 上但不兼容，可能打不开：\(blockMsg) 建议选中它迁回本机（数据可单独留在 NAS），或改迁 USB 外置盘",
                            status: 1))
                        await MainActor.run {
                            self.addLog("⚠ \(r.name) 本体在 NAS 上但不兼容，可能打不开。建议迁回本机或改迁 USB 外置盘，数据可单独留在 NAS。")
                        }
                    }
                }
                var notices = await self.checkHealth(records: recordsSnapshot,
                                                     profiles: connected,
                                                     autoFix: allowFix)
                // Manual repair / disk reconnect also handle update
                // duplicates; ordinary refreshes never auto-fix them.
                notices += await self.checkUpdatedDuplicates(records: recordsSnapshot,
                                                             profiles: connected,
                                                             autoFix: allowFix)
                items += notices.map(noticeItem)
                // Registration refresh only when it can be stale: disk
                // just reconnected, or this repair actually fixed
                // something. A healthy manual repair must not re刷
                // 登记 and repeat the same success lines every click.
                let fixedSomething = !adoption.adopted.isEmpty || notices.contains {
                    $0.hasPrefix("✓") || $0.contains("已自动") || $0.contains("已清理")
                        || $0.contains("已修复") || $0.contains("已重建")
                        || $0.contains("收进记号") || $0.contains("补写")
                }
                var paths: [String] = []
                var okApps: [MigrationRecord] = []
                var badApps: [MigrationRecord] = []
                for r in recordsSnapshot where r.kind == "应用" {
                    if FS.exists(r.targetPath),
                       FS.linkTarget(r.sourcePath) == r.targetPath {
                        paths += [r.sourcePath, r.targetPath]
                        okApps.append(r)
                    } else if FS.volumeMounted(forPath: r.targetPath) {
                        badApps.append(r)
                    }
                }
                if !paths.isEmpty, auto || fixedSomething {
                    FS.refreshAppRegistration(paths)
                    let okCount = okApps.count
                    await MainActor.run {
                        self.addLog("✓ 已刷新系统登记 \(okCount) 个已迁移应用（Spotlight/Dock）。")
                    }
                    if auto {
                        items.append(RepairResultItem(
                            appName: "", iconPath: "",
                            text: "外置盘已重新连接，系统登记已刷新（Dock/启动台/Spotlight 指向外置位置）",
                            status: 0))
                    }
                }
                for r in badApps {
                    items.append(RepairResultItem(
                        appName: r.name, iconPath: r.targetPath,
                        text: "链接仍不正常，未乱动，详见日志", status: 1))
                }
            }
            // Icon cleanup (dead Dock tiles, broken Launchpad/
            // Spotlight registrations) runs even with no external
            // disk connected; unmounted-volume apps are protected
            // inside by volume checks.
            items += self.ensureLaunchpadEntries(
                records: recordsSnapshot,
                recordsCorrupted: recordsCorruptedSnapshot)
            // Dedupe identical lines; nothing fixed and nothing wrong
            // is one short answer, not a repeated success report.
            var seenItems = Set<String>()
            items = items.filter {
                seenItems.insert($0.appName + "|" + $0.text + "|\($0.status)").inserted
            }
            if items.isEmpty {
                items = [RepairResultItem(appName: "", iconPath: "",
                                          text: "一切正常，没有需要修复的", status: 0)]
            }
            let finalItems = items
            await MainActor.run {
                self.repairing = false
                self.addLog("✓ \(auto ? "自动修复" : "一键修复")完成。")
                if !finalItems.isEmpty {
                    self.repairResultTitle = auto ? "自动修复结果" : "一键修复结果"
                    self.repairResult = finalItems
                }
                self.suppressNextHealthNotice = true
                if self.pendingAutoRepair != nil {
                    self.drainPendingAutoRepair()
                } else {
                    // Repair already did health/duplicate checks and
                    // published pendingUpdates: only refresh records,
                    // disk state and the app list (sizes preserved).
                    // A full refresh() here rescanned all 1005 data
                    // folders and recomputed every size after each
                    // repair click.
                    self.refreshAfterRepair()
                }
            }
        }
    }
    /// nil = not checked yet (initial state unknown, never shown as
    /// connected/green). First background check fills it in.
    func isDiskConnected(_ profile: DiskProfile) -> Bool? {
        diskConnected[profile.id]
    }
    @AppStorage("autoFixUpdates") var autoFixUpdates = true  // 更新后自动迁移
    @AppStorage("leaveMarker") var leaveMarker = true  // 在文件夹里留迁移记号（记住上次选择）
    @Published var updateNotice: String? = nil
    @Published var repairResult: [RepairResultItem]? = nil
    @Published var repairResultTitle = "一键修复结果"
    @Published var pendingUpdates: [UpdatePendingItem] = []
    @Published var updateHistory: [UpdateHistoryEntry] = []
    @Published var moveHistory: [MoveHistoryEntry] = []
    var sessionNotifiedUpdates: Set<String> = []  // popup once per launch/session
    var autoUpdateCheckArmed = false   // only UI launch / --check-updates
    /// Notice once per signature (persisted), log every time.
    nonisolated func noteOnce(_ sig: String) -> Bool {
        let key = "notedSignatures"
        var arr = UserDefaults.standard.stringArray(forKey: key) ?? []
        if arr.contains(sig) { return false }
        arr.append(sig)
        if arr.count > 300 { arr = Array(arr.suffix(300)) }
        UserDefaults.standard.set(arr, forKey: key)
        return true
    }

    var logFileURL: URL {
        let dir = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Papack")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("papack.log")
    }
    /// Keep only lines within the retention window (default 30 days).
    /// Lines carry a [yyyy-MM-dd HH:mm:ss] prefix; undated legacy lines
    /// are kept. Also cap the file at ~5MB, dropping oldest first.
    func prunedLogLines(_ lines: [String]) -> [String] {
        let days = max(1, logRetentionDays)
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let cutoffDay = f.string(from: cutoff)
        var kept = lines.filter { line in
            guard line.hasPrefix("["), line.count > 11 else { return true }
            let day = String(line.dropFirst().prefix(10))
            guard day.count == 10, day.allSatisfy({ $0.isNumber || $0 == "-" }) else { return true }
            return day >= cutoffDay
        }
        // Size cap without joining the whole log: addLog runs this on
        // every line, and joining 5000 lines (~1MB) each time starved
        // the main thread during migration+refresh (2026-12-20:
        // WorkBuddy migration succeeded but the log pane went blank).
        var totalBytes = kept.reduce(0) { $0 + $1.utf8.count + 1 }
        while totalBytes > 5_000_000, !kept.isEmpty {
            let drop = min(500, kept.count)
            totalBytes -= kept.prefix(drop).reduce(0) { $0 + $1.utf8.count + 1 }
            kept.removeFirst(drop)
        }
        return kept
    }
    private var lastLogPruneDay = ""
    private var persistedLogLoaded = false
    func loadPersistedLog() {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        lastLogPruneDay = f.string(from: Date())
        persistedLogLoaded = true
        guard let text = try? String(contentsOf: logFileURL, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let kept = prunedLogLines(lines)
        // Retention decides what survives, not a line-count cap:
        // capping memory at 5000 then rewriting the file from
        // memory silently dropped in-retention history.
        log = kept
        if kept.count != lines.count {
            try? kept.joined(separator: "\n").appending(kept.isEmpty ? "" : "\n")
                .write(to: logFileURL, atomically: true, encoding: .utf8)
        }
    }
    func pruneLogNow() {
        // Never rewrite the file from a session-only memory log:
        // load the persisted history first or in-retention lines
        // that only exist in the file would be dropped.
        if !persistedLogLoaded { loadPersistedLog() }
        let kept = prunedLogLines(log)
        log = kept
        try? kept.joined(separator: "\n").appending(kept.isEmpty ? "" : "\n")
            .write(to: logFileURL, atomically: true, encoding: .utf8)
    }
    func clearAllLogs() {
        persistedLogLoaded = true
        log = []
        try? FileManager.default.removeItem(at: logFileURL)
    }
    func addLog(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let now = Date()
        let line = "[\(f.string(from: now))] \(s)"
        log.append(line)
        log = prunedLogLines(log)
        // Persist to a file too: GUI failures must be diagnosable
        // after the fact (in-memory log dies with the process).
        let file = logFileURL
        let dayF = DateFormatter(); dayF.dateFormat = "yyyy-MM-dd"
        let today = dayF.string(from: now)
        let oversize = ((try? FileManager.default
            .attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0) > 5_000_000
        // Rewrite the file from the retention-pruned memory log
        // when it outgrows the size cap or the day rolls over
        // (expired lines must not linger in the file just because
        // it is still small). pruneLogNow writes the current line
        // too, so do not append it again afterwards.
        if persistedLogLoaded,
           oversize || (!lastLogPruneDay.isEmpty && today != lastLogPruneDay) {
            lastLogPruneDay = today
            pruneLogNow()
            return
        }
        if lastLogPruneDay.isEmpty { lastLogPruneDay = today }
        if let fh = try? FileHandle(forWritingTo: file) {
            fh.seekToEndOfFile()
            fh.write(Data((line + "\n").utf8))
            try? fh.close()
        } else {
            try? Data((line + "\n").utf8).write(to: file)
        }
    }

    // MARK: 一键清理
    /// Synchronous orphan residual items for CLI --cleanup-list /
    /// --cleanup-exact: same filter and same orphanItem grading as
    /// the GUI scan, so the CLI list is the GUI list (residual
    /// whole-container/AppSupport/WebKit/HTTPStorages items show as
    /// level=2 tier=2 ticked=false there too).
    func orphanCleanupItems() -> [CleanupItem] {
        ensureDiskProfiles()
        if records.isEmpty { loadRecords() }
        let catalog = appCatalog(extAppFolders: diskProfiles.map(\.appFolder))
        let data = computeDataItems(catalog: catalog, records: records,
                                    extDataFolders: diskProfiles.map(\.dataFolder))
        return data.filter {
            $0.isOrphan && !$0.migrated && !$0.isSystem
                && !CleanupScanner.isAccountSyncLogin($0.path, name: $0.appName + " " + $0.name)
                && !CleanupScanner.isChatData($0.path, name: $0.appName + " " + $0.name)
        }.map { CleanupScanner.orphanItem($0, size: FS.allocatedSize($0.path)) }
    }

    func scanCleanup() {
        guard !cleanupScanning else { return }
        guard !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在迁移/修复/升级中，等它结束再扫描清理。"); return
        }
        cleanupScanning = true
        cleanupScanned = true
        hasFDA = FS.hasFullDiskAccess()
        if !hasFDA {
            addLog("⚠ 未给完全磁盘访问：本次清理扫描的容器/信息/邮件/Safari 等位置可能扫不全、删不掉，清单可能不完整。授权步骤在扫描页提醒里。")
        }
        let includeBuild = cleanupIncludeBuild
        ensureDiskProfiles()
        if records.isEmpty { loadRecords() }
        let profiles = diskProfiles
        let recordsSnapshot = records
        // 应用残留数据并入清理清单。全局扫描（应用/数据迁移页）已
        // 完整结束且大小都算完时才用现成结果；否则在本次清理扫描
        // 里现算残留判定——清理页不等待全局扫描，也绝不合并半成品
        // （残留为空、或大小还没算出来显示 0）。
        let orphanData = dataItems.filter {
            $0.isOrphan && !$0.migrated && !$0.isSystem
                && !CleanupScanner.isAccountSyncLogin($0.path, name: $0.appName + " " + $0.name)
                && !CleanupScanner.isChatData($0.path, name: $0.appName + " " + $0.name)
        }
        let cachedOrphans: [CleanupItem]? =
            (!loading && !dataItems.isEmpty && orphanData.allSatisfy { $0.size >= 0 })
            ? orphanData.map { CleanupScanner.orphanItem($0, size: $0.size) }
            : nil
        let started = Date()
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var items = CleanupScanner.scan(includeBuild: includeBuild,
                                            externalProfiles: profiles)
            let orphans: [CleanupItem]
            if let cachedOrphans {
                orphans = cachedOrphans
            } else {
                let catalog = self.appCatalog(extAppFolders: profiles.map(\.appFolder))
                let data = self.computeDataItems(
                    catalog: catalog, records: recordsSnapshot,
                    extDataFolders: profiles.map(\.dataFolder))
                orphans = data.filter {
                    $0.isOrphan && !$0.migrated && !$0.isSystem
                        && !CleanupScanner.isAccountSyncLogin($0.path, name: $0.appName + " " + $0.name)
                && !CleanupScanner.isChatData($0.path, name: $0.appName + " " + $0.name)
                }
                    .map { CleanupScanner.orphanItem($0, size: FS.allocatedSize($0.path)) }
            }
            items = CleanupScanner.sortedByCategory(
                CleanupScanner.mergingOrphans(items, orphans))
            let secs = Date().timeIntervalSince(started)
            let finalItems = items
            await MainActor.run {
                self.cleanupItems = finalItems
                self.cleanupWhitelist = CleanupScanner.whitelist()
                self.applyCleanupDefaultTicks()
                self.cleanupScanning = false
                let ticked = finalItems.filter(\.preselected)
                let manual = finalItems.filter { $0.tier == 2 && !$0.readOnly }
                self.addLog("一键清理扫描完成（用时 \(String(format: "%.1f", secs)) 秒）：共 \(finalItems.count) 项，默认全选将清 \(ticked.count) 项 \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))；慎删/大文件/重复文件/近7天构建 \(manual.count) 项须手动勾，可选操作默认不选。账号/同步/登录/聊天记录不列不删。")
            }
        }
    }
    func cleanSelectedCleanup() {
        guard !cleanupScanning, !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在扫描清理/迁移/修复/升级中，等它结束再清理。"); return
        }
        let targets = cleanupItems.filter { cleanupTicks.contains($0.path) }
        let actions = CleanupAction.all.filter {
            cleanupActionTicks.contains($0.id) && $0.available }
        guard !targets.isEmpty || !actions.isEmpty else { return }
        busy = true
        addLog("开始一键清理：文件 \(targets.count) 项 \(FS.fmtSize(targets.reduce(0) { $0 + $1.size }))（直接彻底删除、不进废纸篓、不可恢复，空间立即释放；手动勾的需管理员项会弹一次密码）；可选操作 \(actions.count) 个（手动勾选的，标了需管理员的会弹密码框）。")
        Task.detached(priority: .utility) {
            var okCount = 0, okSize: Int64 = 0
            var fails: [String] = []
            for item in targets {
                let (ok, msg) = CleanupScanner.remove(item)
                if ok { okCount += 1; okSize += item.size }
                else { fails.append("\(item.name)：\(msg)") }
            }
            for action in actions {
                let (ok, msg) = action.run()
                if ok { okCount += 1 }
                else { fails.append("可选操作「\(action.title)」：\(msg)") }
            }
            await MainActor.run {
                self.busy = false
                self.cleanupFreed = okSize
                self.cleanupOkCount = okCount
                self.cleanupFails = fails
                self.cleanupResultShown = true
                if fails.isEmpty {
                    self.addLog("✓ 成功：一键清理完成，\(okCount) 项 \(FS.fmtSize(okSize)) 已彻底删除，空间已释放，不可恢复。")
                } else {
                    self.addLog("⚠ 一键清理完成：成功 \(okCount) 项 \(FS.fmtSize(okSize))，失败 \(fails.count) 项留在原地：\(fails.joined(separator: "；"))")
                }
                self.refresh()
            }
        }
    }
    /// 成功界面点返回：回一键清理页并自动重新扫描，可再清。
    func dismissCleanupResultAndRescan() {
        cleanupResultShown = false
        scanCleanup()
    }

    // MARK: 微信专清
    func scanWeChat() {
        guard !wechatScanning else { return }
        guard !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在迁移/修复/升级中，等它结束再扫描微信。"); return
        }
        wechatScanning = true
        wechatScanned = true
        hasFDA = FS.hasFullDiskAccess()
        if !hasFDA {
            addLog("⚠ 未给完全磁盘访问：微信容器可能扫不全、删不掉，清单可能不完整。授权步骤在扫描页提醒里。")
        }
        let days = wechatDays
        let started = Date()
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let result = WeChatScanner.scan(days: days)
            let secs = Date().timeIntervalSince(started)
            await MainActor.run {
                self.wechatBuckets = result.buckets
                self.wechatAccounts = result.accounts
                self.wechatTicks = Set(result.buckets.filter(\.defaultTicked).map(\.id))
                self.wechatScanning = false
                let ticked = result.buckets.filter(\.defaultTicked)
                let media = result.buckets.filter { !$0.defaultTicked }
                self.addLog("微信专清扫描完成（用时 \(String(format: "%.1f", secs)) 秒）：账号 \(result.accounts.isEmpty ? "未找到" : result.accounts.joined(separator: "、"))，共 \(result.buckets.count) 组，默认勾选缓存 \(ticked.count) 组 \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))；聊天图片/视频/文件/语音与小程序缓存 \(media.count) 组 \(FS.fmtSize(media.reduce(0) { $0 + $1.size })) 须手动勾。聊天数据库、登录、配置绝不列不删。")
            }
        }
    }
    func cleanWeChat() {
        guard !wechatScanning, !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在扫描/迁移/修复/升级中，等它结束再清理微信。"); return
        }
        let targets = wechatBuckets.filter { wechatTicks.contains($0.id) }
        guard !targets.isEmpty else { return }
        if WeChatScanner.isRunning {
            addLog("⛔ 微信正在运行，已拦截微信专清，一个文件都没动。先退出微信，再重新扫描后清理。")
            updateNotice = "已拦截：微信正在运行\n先退出微信，再重新扫描后清理"
            return
        }
        busy = true
        let fileCount = targets.reduce(0) { $0 + $1.paths.count }
        addLog("开始微信专清：\(targets.count) 组 \(fileCount) 个文件 \(FS.fmtSize(targets.reduce(0) { $0 + $1.size }))，移入废纸篓（可在废纸篓恢复，清空废纸篓才真释放）。聊天数据库、登录、配置不动。")
        Task.detached(priority: .utility) {
            var okFiles = 0; var okSize: Int64 = 0; var fails: [String] = []
            for bucket in targets {
                let r = WeChatScanner.trash(bucket)
                okFiles += r.ok; okSize += r.okSize; fails += r.fails
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busy = false
                if fails.isEmpty {
                    self.addLog("✓ 成功：微信专清完成，\(okFiles) 个文件 \(FS.fmtSize(okSize)) 已移入废纸篓，可恢复。")
                } else {
                    self.addLog("⚠ 微信专清完成：成功 \(okFiles) 个文件 \(FS.fmtSize(okSize)) 已移入废纸篓，失败 \(fails.count) 个留在原地：\(fails.prefix(8).joined(separator: "；"))\(fails.count > 8 ? " 等" : "")")
                }
                self.scanWeChat()
            }
        }
    }

    // MARK: QQ专清
    func scanQQ() {
        guard !qqScanning else { return }
        guard !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在迁移/修复/升级中，等它结束再扫描QQ。"); return
        }
        qqScanning = true
        qqScanned = true
        hasFDA = FS.hasFullDiskAccess()
        if !hasFDA {
            addLog("⚠ 未给完全磁盘访问：QQ容器可能扫不全、删不掉，清单可能不完整。授权步骤在扫描页提醒里。")
        }
        let days = qqDays
        let started = Date()
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let result = QQScanner.scan(days: days)
            let secs = Date().timeIntervalSince(started)
            await MainActor.run {
                self.qqBuckets = result.buckets
                self.qqAccounts = result.accounts
                self.qqTicks = Set(result.buckets.filter(\.defaultTicked).map(\.id))
                self.qqScanning = false
                let ticked = result.buckets.filter(\.defaultTicked)
                let media = result.buckets.filter { !$0.defaultTicked }
                self.addLog("QQ专清扫描完成（用时 \(String(format: "%.1f", secs)) 秒）：账号 \(result.accounts.isEmpty ? "未找到" : result.accounts.joined(separator: "、"))，共 \(result.buckets.count) 组，默认勾选缓存 \(ticked.count) 组 \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))；聊天图片/视频/文件/语音、表情包与动态资源 \(media.count) 组 \(FS.fmtSize(media.reduce(0) { $0 + $1.size })) 须手动勾。聊天数据库、登录、配置绝不列不删。")
            }
        }
    }
    func cleanQQ() {
        guard !qqScanning, !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在扫描/迁移/修复/升级中，等它结束再清理QQ。"); return
        }
        let targets = qqBuckets.filter { qqTicks.contains($0.id) }
        guard !targets.isEmpty else { return }
        if QQScanner.isRunning {
            addLog("⛔ QQ正在运行，已拦截QQ专清，一个文件都没动。先退出QQ，再重新扫描后清理。")
            updateNotice = "已拦截：QQ正在运行\n先退出QQ，再重新扫描后清理"
            return
        }
        busy = true
        let fileCount = targets.reduce(0) { $0 + $1.paths.count }
        addLog("开始QQ专清：\(targets.count) 组 \(fileCount) 个文件 \(FS.fmtSize(targets.reduce(0) { $0 + $1.size }))，移入废纸篓（可在废纸篓恢复，清空废纸篓才真释放）。聊天数据库、登录、配置不动。")
        Task.detached(priority: .utility) {
            var okFiles = 0; var okSize: Int64 = 0; var fails: [String] = []
            for bucket in targets {
                let r = QQScanner.trash(bucket)
                okFiles += r.ok; okSize += r.okSize; fails += r.fails
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busy = false
                if fails.isEmpty {
                    self.addLog("✓ 成功：QQ专清完成，\(okFiles) 个文件 \(FS.fmtSize(okSize)) 已移入废纸篓，可恢复。")
                } else {
                    self.addLog("⚠ QQ专清完成：成功 \(okFiles) 个文件 \(FS.fmtSize(okSize)) 已移入废纸篓，失败 \(fails.count) 个留在原地：\(fails.prefix(8).joined(separator: "；"))\(fails.count > 8 ? " 等" : "")")
                }
                self.scanQQ()
            }
        }
    }

    /// Clear every record shown in 迁移记录 (migration + update +
    /// move-back). Files and marker files are untouched; records can
    /// be rebuilt by scanning links/markers.
    func clearAllRecords() {
        records = []
        moveHistory = []
        updateHistory = []
        saveRecords()
        if let data = try? JSONEncoder().encode(moveHistory) {
            try? data.write(to: moveHistoryURL, options: .atomic)
        }
        if let data = try? JSONEncoder().encode(updateHistory) {
            try? data.write(to: updateHistoryURL, options: .atomic)
        }
        if recordsCorruptedPaths.isEmpty {
            addLog("已清除全部迁移记录（只删记录，应用和数据文件未动；记号文件还在，可扫描重建）。")
        } else {
            addLog("⚠ 已清除内存中的迁移记录，但损坏的记录文件已保留原样未覆盖（\(recordsCorruptedPaths.joined(separator: "、"))），处理掉它之前记录保存会跳过该文件；应用和数据文件未动。")
        }
    }

    // MARK: Records (persisted JSON)
    private var recordsURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Papack")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("records.json")
    }
    private var externalRecordsURLs: [URL] {
        allDataFolders.filter { $0.hasPrefix("/") && FS.exists($0) }
            .map { URL(fileURLWithPath: $0).appendingPathComponent(".papack-records.json") }
    }
    /// A record from the external copy (NAS/USB, possibly tampered
    /// or stale) is only trusted when every path is exactly where
    /// Papack itself would put it: app sources in /Applications
    /// (or ~/Applications), data sources in the nine Library kinds,
    /// targets inside a configured external folder. Anything else
    /// is dropped on load, so a forged record can never point a
    /// delete/restore/repair at an arbitrary path.
    func isValidRecord(_ r: MigrationRecord) -> Bool {
        isValidRecord(r, appFolders: allAppFolders,
                      dataFolders: allDataFolders)
    }
    nonisolated func isValidRecord(_ r: MigrationRecord,
                                   appFolders: [String],
                                   dataFolders: [String]) -> Bool {
        let home = NSHomeDirectory()
        guard r.kind == "应用" || r.kind == "数据" else { return false }
        guard !r.name.isEmpty, !r.name.contains("/"),
              r.name != ".", r.name != ".." else { return false }
        guard r.bundleID.isEmpty || r.bundleID.allSatisfy({
            $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_"
        }) else { return false }
        let src = FS.standardized(r.sourcePath)
        let dst = FS.standardized(r.targetPath)
        // Never let a forged record point at Papack's own marker /
        // records storage or a hidden entry inside the external folder.
        for p in [src, dst] {
            let comps = p.split(separator: "/").map(String.init)
            if comps.contains(".papack-markers")
                || comps.contains(".papack-records.json") { return false }
        }
        if (dst as NSString).lastPathComponent.hasPrefix(".") { return false }
        guard src == r.sourcePath || src + "/" == r.sourcePath,
              dst == r.targetPath || dst + "/" == r.targetPath else { return false }
        // Source paths are checked LEXICALLY: a migrated source IS a
        // symlink into the external folder, so resolving it (what
        // FS.isPath does) would judge every real migrated record
        // invalid and drop it. Targets keep the resolved check, so
        // a target link escaping the external folder is rejected.
        func isPathLexical(_ path: String, inside folder: String) -> Bool {
            FS.standardized(path).hasPrefix(FS.standardized(folder) + "/")
        }
        func validDataSource(_ p: String) -> Bool {
            let dirs = ["Containers", "Group Containers",
                        "Application Support", "Caches", "Logs", "WebKit",
                        "HTTPStorages", "Saved Application State"]
            for d in dirs {
                let base = home + "/Library/" + d
                if isPathLexical(p, inside: base),
                   !p.dropFirst(base.count + 1).contains("/") {
                    return true
                }
            }
            return false
        }
        func validDataTarget(_ p: String) -> Bool {
            dataFolders.contains { FS.isPath(p, inside: $0) }
        }
        if r.kind == "应用" {
            let appSrc = (isPathLexical(src, inside: "/Applications")
                          || isPathLexical(src, inside: home + "/Applications"))
                && src.hasSuffix(".app")
                && src.split(separator: "/").count <= 5
            guard appSrc,
                  appFolders.contains(where: { FS.isPath(dst, inside: $0) }),
                  dst.hasSuffix(".app") else { return false }
        } else {
            guard validDataSource(src), validDataTarget(dst) else { return false }
        }
        for pair in r.dataPairs ?? [] {
            let parts = pair.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, validDataSource(FS.standardized(parts[0])),
                  validDataTarget(FS.standardized(parts[1])) else { return false }
        }
        return true
    }
    func loadRecords() {
        // Merge local + external copies. Either copy alone is enough;
        // if both are gone, rebuildRecords() rescans symlinks/AppData.
        var merged: [String: MigrationRecord] = [:]
        var corrupted: [String] = []
        ensureDiskProfiles()
        for url in [recordsURL] + externalRecordsURLs {
            // Missing file is normal (first run / disk away). A file
            // that EXISTS but cannot be read/decoded is corruption:
            // flag it, keep the original untouched, and never let
            // the partial list masquerade as the full record set.
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let data = try? Data(contentsOf: url),
                  let list = try? JSONDecoder().decode([MigrationRecord].self, from: data)
            else { corrupted.append(url.path); continue }
            for r in list where isValidRecord(r) {
                if let old = merged[r.id] {
                    // Prefer confirmed confidence, then newer date.
                    let oldConf = old.confidence == "confirmed"
                    let newConf = r.confidence == "confirmed"
                    if newConf && !oldConf { merged[r.id] = r }
                    else if newConf == oldConf && r.date > old.date { merged[r.id] = r }
                } else {
                    merged[r.id] = r
                }
            }
        }
        records = merged.values.sorted { $0.date > $1.date }
        let corruptedNow = Array(Set(corrupted)).sorted()
        if corruptedNow != recordsCorruptedPaths {
            recordsCorruptedPaths = corruptedNow
            if !corruptedNow.isEmpty {
                let msg = "迁移记录文件损坏/读不出：\(corruptedNow.joined(separator: "、"))。原文件已保留、不覆盖不删除，记录可能不全；启动台启动器清理已暂停。请先备份/修复该文件，或移走它后再用「重建记录」从链接和记号重建。"
                addLog("✗ " + msg)
                updateNotice = "失败：" + msg
            }
        }
        loadMoveHistory()
    }
    @discardableResult
    func saveRecords() -> Bool {
        let data: Data
        do { data = try JSONEncoder().encode(records) }
        catch {
            addLog("✗ 迁移记录编码失败，未保存：\(error.localizedDescription)")
            return false
        }
        var ok = true
        if recordsCorruptedPaths.contains(recordsURL.path) {
            ok = false
            if recordsCorruptSaveWarned.insert(recordsURL.path).inserted {
                addLog("✗ 本机迁移记录文件已损坏，保存已跳过、原文件保留不覆盖（\(recordsURL.path)）。外置副本仍会尝试写入。")
            }
        } else {
            do { try data.write(to: recordsURL, options: .atomic) }
            catch {
                ok = false
                addLog("✗ 本机迁移记录保存失败（\(recordsURL.path)）：\(error.localizedDescription)。外置副本仍会尝试写入。")
            }
        }
        // Second copy inside the external data folder, so losing the local
        // Papack data (or reinstalling macOS) does not lose the records.
        for ext in externalRecordsURLs {
            if recordsCorruptedPaths.contains(ext.path) {
                ok = false
                if recordsCorruptSaveWarned.insert(ext.path).inserted {
                    addLog("✗ 外置迁移记录副本已损坏，保存已跳过、原文件保留不覆盖（\(ext.path)）。")
                }
                continue
            }
            do { try data.write(to: ext, options: .atomic) }
            catch {
                ok = false
                addLog("✗ 外置迁移记录副本保存失败（\(ext.path)）：\(error.localizedDescription)。双份记录可能不一致，下次保存成功会自动对齐。")
            }
        }
        return ok
    }

    /// Rebuild records from scratch: scan /Applications symlinks, Library
    /// data symlinks, and the external AppData directory structure.
    /// Works even if both record files were deleted.
    @discardableResult
    func rebuildRecords() -> Int {
        guard !busy, !repairing, !updatingSelf else {
            addLog("⚠ 正在迁移/修复/升级中，记录重建等它结束再点。")
            return 0
        }
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var added = 0
        func upsert(kind: String, name: String, bundleID: String,
                    source: String, target: String, confidence: String,
                    dataScope: Bool? = nil, dataPairs: [String]? = nil) {
            if let i = records.firstIndex(where: { $0.kind == kind && $0.sourcePath == source }) {
                // Correct a stale target only on proof: plain symlink
                // pointing there, or container child links proving it
                // (container source is a real skeleton, linkTarget nil).
                let provenTarget = FS.linkTarget(source)
                    ?? FS.containerKind(forPath: source).flatMap {
                        FS.containerMigratedTarget(kind: $0, path: source)
                    }
                if records[i].targetPath != target, provenTarget == target {
                    records[i] = MigrationRecord(kind: kind, name: name,
                        bundleID: bundleID.isEmpty ? records[i].bundleID : bundleID,
                        sourcePath: source, targetPath: target, date: records[i].date,
                        size: records[i].size,
                        confidence: records[i].confidence ?? confidence,
                        leaveMarker: records[i].leaveMarker,
                        dataScope: records[i].dataScope ?? dataScope,
                        dataPairs: records[i].dataPairs ?? dataPairs)
                    added += 1
                    return
                }
                // Fill in missing bundle ID / upgrade only on exact-ID evidence.
                if records[i].bundleID.isEmpty && !bundleID.isEmpty {
                    records[i] = MigrationRecord(kind: kind, name: name, bundleID: bundleID,
                        sourcePath: source,
                        targetPath: provenTarget == target
                            ? target : records[i].targetPath,
                        date: records[i].date,
                        size: records[i].size,
                        confidence: records[i].confidence ?? confidence,
                        leaveMarker: records[i].leaveMarker,
                        dataScope: records[i].dataScope ?? dataScope,
                        dataPairs: records[i].dataPairs ?? dataPairs)
                    added += 1
                }
                return
            }
            records.insert(MigrationRecord(kind: kind, name: name, bundleID: bundleID,
                sourcePath: source, targetPath: target,
                date: Date().timeIntervalSince1970, size: 0, confidence: confidence,
                dataScope: dataScope, dataPairs: dataPairs), at: 0)
            added += 1
        }
        // 1) Migrated apps: /Applications symlinks into /Volumes.
        for e in (try? fm.contentsOfDirectory(atPath: "/Applications")) ?? []
        where e.hasSuffix(".app") {
            let path = "/Applications/\(e)"
            guard let target = FS.linkTarget(path), target.hasPrefix("/Volumes/") else { continue }
            upsert(kind: "应用", name: String(e.dropLast(4)),
                   bundleID: FS.bundleID(ofApp: target),
                   source: path, target: target, confidence: "confirmed")
        }
        // 2) Migrated data: Library symlinks (resolve identity from the
        //    folder name / container metadata / target structure).
        let catalog = appCatalog(extAppFolders: allAppFolders)
        let dirs: [(String, String)] = [
            ("Containers", "\(home)/Library/Containers"),
            ("GroupContainers", "\(home)/Library/Group Containers"),
            ("AppSupport", "\(home)/Library/Application Support"),
            ("Caches", "\(home)/Library/Caches"),
            ("Logs", "\(home)/Library/Logs"),
            ("WebKit", "\(home)/Library/WebKit"),
            ("HTTPStorages", "\(home)/Library/HTTPStorages"),
            ("SavedState", "\(home)/Library/Saved Application State"),
        ]
        for (kind, dir) in dirs {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let path = "\(dir)/\(e)"
                guard let target = (kind == "Containers" || kind == "GroupContainers")
                        ? FS.containerMigratedTarget(kind: kind, path: path)
                        : FS.linkTarget(path) else { continue }
                let r = resolveData(entry: e, kind: kind, path: path, catalog: catalog, records: records, extDataFolders: allDataFolders, spotlight: SpotlightCache())
                upsert(kind: "数据", name: r.name == "未知" ? e : r.name,
                       bundleID: r.bundleID, source: path, target: target,
                       confidence: r.confidence)
            }
        }
        // 3) External AppData structure: <AppName>/<Kind>-<base> (our layout)
        //    and <AppName>/<base> / bare <bundleID> (manual layouts).
        for extDataFolder in allDataFolders
        where extDataFolder.hasPrefix("/") && FS.exists(extDataFolder) {
            let kindDirs = ["Containers": "\(home)/Library/Containers",
                            "GroupContainers": "\(home)/Library/Group Containers",
                            "AppSupport": "\(home)/Library/Application Support",
                            "Caches": "\(home)/Library/Caches",
                            "Logs": "\(home)/Library/Logs",
                            "WebKit": "\(home)/Library/WebKit",
                            "HTTPStorages": "\(home)/Library/HTTPStorages",
                            "SavedState": "\(home)/Library/Saved Application State"]
            for appFolder in (try? fm.contentsOfDirectory(atPath: extDataFolder)) ?? []
            where !appFolder.hasPrefix(".") {
                let appDir = "\(extDataFolder)/\(appFolder)"
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: appDir, isDirectory: &isDir), isDir.boolValue
                else { continue }
                // Bare bundle-ID folder directly under AppData.
                if appFolder.contains(".") {
                    let source = "\(home)/Library/Containers/\(appFolder)"
                    if FS.linkTarget(source) == appDir {
                        upsert(kind: "数据", name: appFolder, bundleID: appFolder,
                               source: source, target: appDir, confidence: "confirmed")
                    }
                    continue
                }
                for item in (try? fm.contentsOfDirectory(atPath: appDir)) ?? []
                where !item.hasPrefix(".") {
                    let target = "\(appDir)/\(item)"
                    var matched = false
                    for (kind, dir) in kindDirs where item.hasPrefix(kind + "-") {
                        let base = String(item.dropFirst(kind.count + 1))
                        let source = "\(dir)/\(base)"
                        // Structure alone proves nothing: only rebuild a
                        // record when the source really is a symlink
                        // pointing at this external folder.
                        guard FS.linkTarget(source) == target
                                || FS.containerMigratedTarget(kind: kind, path: source) == target
                        else { continue }
                        let bid = stripPrefixes(base)
                        upsert(kind: "数据", name: appFolder,
                               bundleID: bid.contains(".") ? bid : "",
                               source: source, target: target,
                               confidence: bid.contains(".") ? "confirmed" : "guessed")
                        matched = true
                    }
                    if matched { continue }
                    // Manual layout: <AppName>/<original folder name>.
                    for (_, dir) in kindDirs {
                        let source = "\(dir)/\(item)"
                        if FS.linkTarget(source) == target {
                            let bid = stripPrefixes(item)
                            upsert(kind: "数据", name: appFolder,
                                   bundleID: bid.contains(".") ? bid : "",
                                   source: source, target: target,
                                   confidence: bid.contains(".") ? "confirmed" : "guessed")
                        }
                    }
                }
            }
        }
        // 4) Marker files: collect scattered legacy markers into the
        // marker folders first, then scan central folders + any
        // legacy leftovers (old locations stay readable).
        ensureDiskProfiles()
        let swept = migrateScatteredMarkers(profiles: diskProfiles, records: records)
        if swept > 0 {
            addLog("✓ 已把 \(swept) 个散放的记号文件收进记号文件夹（.papack-markers）。")
        }
        for profile in diskProfiles {
            for kind in ["应用", "数据"] {
                let folder = FS.markerFolder(forProfile: profile, kind: kind)
                for e in (try? fm.contentsOfDirectory(atPath: folder)) ?? []
                where e.hasSuffix(".json") {
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: "\(folder)/\(e)")),
                          let marker = try? JSONDecoder().decode(PapackMarker.self, from: data),
                          let target = marker.targetPath, !target.isEmpty,
                          FS.exists(target),
                          // Forged/stale marker: target must live in
                          // this profile's folder for its kind, and
                          // the claimed source must be a real
                          // app/data location.
                          FS.isPath(target, inside: kind == "应用"
                              ? profile.appFolder : profile.dataFolder),
                          marker.kind == kind,
                          isValidRecord(MigrationRecord(
                              kind: kind, name: marker.appName,
                              bundleID: marker.bundleID,
                              sourcePath: marker.sourcePath,
                              targetPath: target, date: marker.date,
                              dataScope: marker.dataScope,
                              dataPairs: marker.dataPairs))
                    else { continue }
                    upsert(kind: kind, name: marker.appName, bundleID: marker.bundleID,
                           source: marker.sourcePath, target: target,
                           confidence: marker.confidence,
                           dataScope: marker.dataScope, dataPairs: marker.dataPairs)
                }
            }
        }
        for extDataFolder in allDataFolders
        where extDataFolder.hasPrefix("/") && FS.exists(extDataFolder) {
            guard let en = fm.enumerator(atPath: extDataFolder) else { continue }
            for case let rel as String in en where rel.hasSuffix("/.papack.json") {
                let target = "\(extDataFolder)/" + String(rel.dropLast("/.papack.json".count))
                if let marker = FS.readMarker(target: target, kind: "数据"),
                   isValidRecord(MigrationRecord(
                       kind: "数据", name: marker.appName,
                       bundleID: marker.bundleID,
                       sourcePath: marker.sourcePath,
                       targetPath: target, date: marker.date,
                       dataScope: marker.dataScope,
                       dataPairs: marker.dataPairs)) {
                    upsert(kind: "数据", name: marker.appName, bundleID: marker.bundleID,
                           source: marker.sourcePath, target: target,
                           confidence: marker.confidence)
                }
            }
        }
        for extAppFolder in allAppFolders
        where extAppFolder.hasPrefix("/") && FS.exists(extAppFolder) {
            for e in (try? fm.contentsOfDirectory(atPath: extAppFolder)) ?? []
            where e.hasSuffix(".app.papack.json") {
                let target = "\(extAppFolder)/" + String(e.dropLast(".papack.json".count))
                if let marker = FS.readMarker(target: target, kind: "应用"),
                   isValidRecord(MigrationRecord(
                       kind: "应用", name: marker.appName,
                       bundleID: marker.bundleID,
                       sourcePath: marker.sourcePath,
                       targetPath: target, date: marker.date,
                       dataScope: marker.dataScope,
                       dataPairs: marker.dataPairs)) {
                    upsert(kind: "应用", name: marker.appName, bundleID: marker.bundleID,
                           source: marker.sourcePath, target: target,
                           confidence: marker.confidence)
                }
            }
        }
        // Backfill markers ONLY where missing; never overwrite an
        // existing marker, never upgrade a guessed pairing.
        var markersWritten = 0
        for r in records where FS.exists(r.targetPath) && r.leaveMarker != false
            && FS.readMarker(target: r.targetPath, kind: r.kind) == nil {
            if FS.writeMarker(target: r.targetPath, kind: r.kind, bundleID: r.bundleID,
                              appName: r.name, sourcePath: r.sourcePath,
                              confidence: r.confidence ?? "guessed",
                              dataScope: r.kind == "数据" ? true
                                  : (r.dataScope ?? records.contains {
                                      $0.kind == "数据" && !$0.bundleID.isEmpty
                                          && $0.bundleID.lowercased() == r.bundleID.lowercased() }),
                              dataPairs: r.dataPairs) {
                markersWritten += 1
            }
        }
        // Prune records whose source and target are both gone. A broken
        // symlink still counts as present, and an unmounted disk proves
        // nothing: never prune while its volume is away.
        let beforePrune = records.count
        records.removeAll {
            !FS.exists($0.sourcePath) && !FS.isSymlink($0.sourcePath)
                && !FS.exists($0.targetPath)
                && FS.volumeMounted(forPath: $0.targetPath)
        }
        if records.count < beforePrune {
            addLog("清理失效记录 \(beforePrune - records.count) 条（源与目标都不存在）。")
        }
        records.sort { $0.date > $1.date }
        saveRecords()
        addLog("记录重建完成：新增/补全 \(added) 条，共 \(records.count) 条（双份保存：本机+外置数据文件夹），写入/更新记号 \(markersWritten) 个。")
        return added
    }
    func addRecord(kind: String, name: String, bundleID: String, source: String, target: String, size: Int64, confidence: String = "confirmed", leaveMarker: Bool? = nil, dataScope: Bool? = nil, dataPairs: [String]? = nil) {
        // Unspecified = keep the existing record's marker choice / scope.
        let existing = records.first { $0.kind == kind && $0.sourcePath == source }
        let keepMarker = leaveMarker ?? existing?.leaveMarker ?? true
        records.removeAll { $0.kind == kind && $0.sourcePath == source }
        records.insert(MigrationRecord(kind: kind, name: name, bundleID: bundleID,
                                       sourcePath: source, targetPath: target,
                                       date: Date().timeIntervalSince1970, size: size,
                                       confidence: confidence, leaveMarker: keepMarker,
                                       dataScope: dataScope ?? existing?.dataScope,
                                       dataPairs: dataPairs ?? existing?.dataPairs), at: 0)
        saveRecords()
    }
    /// Explicit migration scope for an app, from its app record first,
    /// then its app marker. nil = legacy/unknown (infer from data
    /// records only; no data record = app-only, the safe default).
    nonisolated func explicitDataScope(appName: String, bundleID: String,
                                       records: [MigrationRecord]) -> Bool? {
        let appRec = records.first {
            $0.kind == "应用"
                && ((!bundleID.isEmpty && !$0.bundleID.isEmpty
                     && $0.bundleID.lowercased() == bundleID.lowercased())
                    || (bundleID.isEmpty && $0.name == appName))
        }
        if let scope = appRec?.dataScope { return scope }
        if let target = appRec?.targetPath,
           let scope = FS.readMarker(target: target, kind: "应用")?.dataScope {
            return scope
        }
        return nil
    }
    /// true only when the recorded scope is explicitly app-only:
    /// repair/update handling must not touch this app's data at all,
    /// even if a stale data record/marker is lying around.
    nonisolated func scopeBlocksData(appName: String, bundleID: String,
                                     records: [MigrationRecord]) -> Bool {
        explicitDataScope(appName: appName, bundleID: bundleID,
                          records: records) == false
    }
    /// Record a scope change on the app record (+ its marker): separate
    /// data migration turns app-only into app+data; restoring/deleting
    /// the last data folder turns it back to app-only.
    func updateAppDataScope(appName: String, bundleID: String, scope: Bool) {
        guard let i = records.firstIndex(where: {
            $0.kind == "应用"
                && ((!bundleID.isEmpty && !$0.bundleID.isEmpty
                     && $0.bundleID.lowercased() == bundleID.lowercased())
                    || (bundleID.isEmpty && $0.name == appName))
        }) else { return }
        let r = records[i]
        records[i] = MigrationRecord(kind: r.kind, name: r.name, bundleID: r.bundleID,
                                     sourcePath: r.sourcePath, targetPath: r.targetPath,
                                     date: r.date, size: r.size,
                                     confidence: r.confidence, leaveMarker: r.leaveMarker,
                                     dataScope: scope,
                                     dataPairs: scope ? r.dataPairs : [])
        saveRecords()
        if r.leaveMarker != false, FS.exists(r.targetPath) {
            let old = FS.readMarker(target: r.targetPath, kind: "应用")
            _ = FS.writeMarker(target: r.targetPath, kind: "应用",
                               bundleID: r.bundleID, appName: r.name,
                               sourcePath: r.sourcePath,
                               confidence: r.confidence ?? "guessed",
                               dataScope: scope,
                               dataPairs: scope ? (r.dataPairs ?? old?.dataPairs) : [])
        }
    }
    /// Point an app record's dataPairs (and its marker) at a data
    /// folder's new external home after a 合盘 relocation, so repair /
    /// update handling never chase the old disk again.
    func retargetAppDataPair(bundleID: String, appName: String,
                             source: String, oldTarget: String,
                             newTarget: String) {
        guard let i = records.firstIndex(where: {
            $0.kind == "应用"
                && ((!bundleID.isEmpty && !$0.bundleID.isEmpty
                     && $0.bundleID.lowercased() == bundleID.lowercased())
                    || (bundleID.isEmpty && $0.name == appName))
        }) else { return }
        let r = records[i]
        var pairs = r.dataPairs ?? []
        pairs = pairs.map { pair in
            let parts = pair.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0] == source else { return pair }
            return "\(source)\t\(newTarget)"
        }
        if !pairs.contains(where: { $0.hasPrefix(source + "\t") }) {
            pairs.append("\(source)\t\(newTarget)")
        }
        records[i] = MigrationRecord(kind: r.kind, name: r.name,
            bundleID: r.bundleID, sourcePath: r.sourcePath,
            targetPath: r.targetPath, date: r.date, size: r.size,
            confidence: r.confidence, leaveMarker: r.leaveMarker,
            dataScope: true, dataPairs: pairs)
        saveRecords()
        if r.leaveMarker != false, FS.exists(r.targetPath) {
            _ = FS.writeMarker(target: r.targetPath, kind: "应用",
                               bundleID: r.bundleID, appName: r.name,
                               sourcePath: r.sourcePath,
                               confidence: r.confidence ?? "guessed",
                               dataScope: true, dataPairs: pairs)
        }
        _ = oldTarget
    }
    func deleteRecord(_ r: MigrationRecord) {
        records.removeAll { $0.id == r.id }
        saveRecords()
        addLog("已删除记录：\(r.kind) \(r.name)（只删记录，文件未动）")
    }
    private func removeRecord(kind: String, source: String) {
        records.removeAll { $0.kind == kind && $0.sourcePath == source }
        saveRecords()
    }

    // MARK: Update-duplicate history (persisted, shown in 迁移记录)
    private var updateHistoryURL: URL {
        recordsURL.deletingLastPathComponent().appendingPathComponent("update-history.json")
    }
    func loadUpdateHistory() {
        guard let data = try? Data(contentsOf: updateHistoryURL),
              let list = try? JSONDecoder().decode([UpdateHistoryEntry].self, from: data)
        else { return }
        updateHistory = list.sorted { $0.date > $1.date }
    }
    func addUpdateHistory(name: String, bundleID: String, internalVersion: String,
                          externalVersion: String, status: String, detail: String) {
        updateHistory.insert(UpdateHistoryEntry(
            id: UUID().uuidString, date: Date().timeIntervalSince1970,
            name: name, bundleID: bundleID, internalVersion: internalVersion,
            externalVersion: externalVersion, status: status, detail: detail), at: 0)
        if updateHistory.count > 100 { updateHistory = Array(updateHistory.prefix(100)) }
        if let data = try? JSONEncoder().encode(updateHistory) {
            try? data.write(to: updateHistoryURL, options: .atomic)
        }
    }
    // MARK: Move-back history (迁回本机, persisted, shown in 迁移记录)
    private var moveHistoryURL: URL {
        recordsURL.deletingLastPathComponent().appendingPathComponent("move-history.json")
    }
    func loadMoveHistory() {
        guard let data = try? Data(contentsOf: moveHistoryURL),
              let list = try? JSONDecoder().decode([MoveHistoryEntry].self, from: data)
        else { return }
        moveHistory = list.sorted { $0.date > $1.date }
    }
    func addMoveHistory(kind: String, name: String, bundleID: String,
                        sourcePath: String, targetPath: String,
                        size: Int64 = 0, detail: String? = nil) {
        moveHistory.insert(MoveHistoryEntry(
            id: UUID().uuidString, date: Date().timeIntervalSince1970,
            kind: kind, name: name, bundleID: bundleID,
            sourcePath: sourcePath, targetPath: targetPath,
            direction: "迁回本机", size: size, detail: detail), at: 0)
        if moveHistory.count > 200 { moveHistory = Array(moveHistory.prefix(200)) }
        if let data = try? JSONEncoder().encode(moveHistory) {
            try? data.write(to: moveHistoryURL, options: .atomic)
        }
    }
    func deleteMoveHistory(_ e: MoveHistoryEntry) {
        moveHistory.removeAll { $0.id == e.id }
        if let data = try? JSONEncoder().encode(moveHistory) {
            try? data.write(to: moveHistoryURL, options: .atomic)
        }
        addLog("已删除迁回记录：\(e.kind) \(e.name)（只删记录，文件未动）")
    }
    func deleteUpdateHistory(_ e: UpdateHistoryEntry) {
        updateHistory.removeAll { $0.id == e.id }
        if let data = try? JSONEncoder().encode(updateHistory) {
            try? data.write(to: updateHistoryURL, options: .atomic)
        }
        addLog("已删除更新处理记录：\(e.name)（只删记录，文件未动）")
    }
    // MARK: Whole-operation rollback (迁出/迁回任一项失败全部回滚)
    // Every migrate/restore operation is one transaction: preflight
    // everything first, defer external cleanup until the whole group
    // commits, and on any failure inverse-rollback every completed
    // item in reverse order plus records/history snapshot, so the
    // state is exactly as before the operation. Rollback failure is
    // reported loudly and both copies are kept, never silently half.
    struct TxMarker {
        let target: String
        let kind: String
        let marker: PapackMarker?   // nil = no marker before the op
        let known: Bool   // false = volume unmounted at capture, skip
    }
    struct TxState {
        let records: [MigrationRecord]
        let moveHistory: [MoveHistoryEntry]
        let updateHistory: [UpdateHistoryEntry]
        let markers: [TxMarker]
    }
    nonisolated func txCapture() async -> TxState {
        let base = await MainActor.run {
            TxState(records: self.records,
                    moveHistory: self.moveHistory,
                    updateHistory: self.updateHistory,
                    markers: [])
        }
        // Snapshot every recorded marker exactly as it was: rollback
        // paths that re-migrate with includeData:false would
        // otherwise overwrite scope/pairs with app-only and invent
        // a marker the user chose not to leave.
        var seen = Set<String>()
        var markers: [TxMarker] = []
        for r in base.records
        where seen.insert(r.kind + "|" + r.targetPath).inserted {
            markers.append(TxMarker(
                target: r.targetPath, kind: r.kind,
                marker: FS.readMarker(target: r.targetPath, kind: r.kind),
                known: FS.volumeMounted(forPath: r.targetPath)))
        }
        return TxState(records: base.records,
                       moveHistory: base.moveHistory,
                       updateHistory: base.updateHistory,
                       markers: markers)
    }
    nonisolated func txRestore(_ state: TxState) async {
        await MainActor.run {
            self.records = state.records
            self.saveRecords()
            self.moveHistory = state.moveHistory
            if let data = try? JSONEncoder().encode(self.moveHistory) {
                try? data.write(to: self.moveHistoryURL, options: .atomic)
            }
            self.updateHistory = state.updateHistory
            if let data = try? JSONEncoder().encode(self.updateHistory) {
                try? data.write(to: self.updateHistoryURL, options: .atomic)
            }
        }
        // Restore markers to their pre-operation state: original
        // scope/pairs rewritten, a marker invented during the failed
        // operation removed (leaveMarker=false stays markerless).
        for m in state.markers where m.known {
            if let marker = m.marker, FS.exists(m.target) {
                _ = FS.writeMarker(target: m.target, kind: m.kind,
                                   bundleID: marker.bundleID,
                                   appName: marker.appName,
                                   sourcePath: marker.sourcePath,
                                   confidence: marker.confidence,
                                   dataScope: marker.dataScope,
                                   dataPairs: marker.dataPairs)
            } else {
                FS.removeMarker(target: m.target, kind: m.kind)
            }
        }
    }
    /// Undo one restored data folder (external copy still present
    /// because cleanup was deferred): container children re-link via
    /// journal, plain folder local copy removed and link recreated.
    nonisolated func rollbackRestoredData(path: String, target: String) -> Bool {
        if let ckind = FS.containerKind(forPath: path), !FS.isSymlink(path) {
            return FS.rollbackContainerRestore(kind: ckind, src: path, dest: target)
        }
        return rollbackRestoredLink(path: path, target: target)
    }
    /// Undo one restored app (external copy still present): local
    /// copy renamed aside, symlink back, aside to Trash,
    /// registration refreshed. Link failure renames the local copy
    /// back into place -- rollback never leaves the path empty.
    nonisolated func rollbackRestoredApp(path: String, target: String) -> Bool {
        let ok = rollbackRestoredLink(path: path, target: target)
        if ok { FS.refreshAppRegistration([path, target]) }
        return ok
    }
    private nonisolated func rollbackRestoredLink(path: String,
                                                  target: String) -> Bool {
        if FS.linkTarget(path) == target { return true }
        guard FS.exists(target) else { return false }
        let fm = FileManager.default
        func renameAside(_ from: String, _ to: String) -> Bool {
            if (try? fm.moveItem(atPath: from, toPath: to)) != nil {
                return true
            }
            // Root-owned bundle in /Applications: one admin rename.
            return FS.adminShell("mv \(FS.shellQuote(from)) "
                                 + FS.shellQuote(to)).0
                && (FS.exists(to) || FS.isSymlink(to))
                && !FS.exists(from) && !FS.isSymlink(from)
        }
        var aside: String? = nil
        if FS.exists(path) || FS.isSymlink(path) {
            // Rename aside FIRST (not Trash): if link creation then
            // fails, the verified local copy goes straight back.
            let candidate = path + ".papack-rollback-"
                + UUID().uuidString + ".restoring"
            guard renameAside(path, candidate) else { return false }
            aside = candidate
        }
        let linked = (try? fm.createSymbolicLink(
            atPath: path, withDestinationPath: target)) != nil
            && FS.linkTarget(path) == target
        if linked {
            // Link live: aside copy (verified duplicate of the
            // external copy) to Trash, recoverable.
            if let aside, !FS.trashItem(aside).0 {
                _ = FS.removeItem(aside)
            }
            return true
        }
        // Link failed: clear any partial link, put the local copy back.
        if FS.isSymlink(path) { _ = try? fm.removeItem(atPath: path) }
        if let aside {
            _ = renameAside(aside, path)
        }
        return false
    }

    /// Manual re-migration from the 待处理 tab. Works whether or not
    /// 「更新后自动迁移」 is ticked. A running app is NEVER closed by us:
    /// it is reported and left alone until the user quits it.
    func migratePendingUpdate(_ item: UpdatePendingItem) {
        guard claimManualOperation() else { return }
        if runningBundleIDs().contains(item.bundleID.lowercased()) {
            addLog("⚠ \(item.name) 正在运行，未处理，也不会擅自关闭它。退出应用后再点「立即迁移」。")
            updateNotice = "\(item.name) 正在运行，未处理\nPapack 不会擅自关闭正在运行的程序\n请先退出 \(item.name)，再点「立即迁移」"
            refresh()
            return
        }
        busy = true
        addLog("— 手动处理更新双份：\(item.name)（内置 \(item.internalVersion)，外置 \(item.externalVersion)）…")
        let dup = DuplicateApp(name: item.name, bundleID: item.bundleID,
                               sourcePath: item.sourcePath, targetPath: item.targetPath)
        let recordsSnapshot = records
        let extDataFolders = allDataFolders
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let newVer = FS.appVersion(ofApp: dup.sourcePath)
            let oldVer = FS.appVersion(ofApp: dup.targetPath)
            // Internal copy not newer (same/older): just trash it + relink,
            // external copy stays. Newer: full overwrite via fixOneDuplicate.
            let notNewer = !FS.isNewerVersion(newVer, than: oldVer)
            let result = await self.fixOneDuplicate(dup, newVer: newVer, oldVer: oldVer,
                                                    sameVersion: notNewer)
            // Data follows the original migration choice: app+data migrated
            // -> data stays external, checked record by record; app-only
            // migrated -> data is not touched at all. Manual click = consent
            // to auto-fix the provably safe data cases too.
            let running = await MainActor.run { self.runningBundleIDs() }
            let dataMsgs = await self.reconcileAppData(
                appName: dup.name, bundleID: dup.bundleID, records: recordsSnapshot,
                extDataFolders: extDataFolders, autoFix: true, running: running)
            let detail = ([result.1.trimmingCharacters(in: .whitespaces)] + dataMsgs)
                .joined(separator: "\n")
            await MainActor.run {
                self.addLog(result.1)
                for m in dataMsgs { self.addLog("  " + m) }
                self.addUpdateHistory(name: item.name, bundleID: item.bundleID,
                                      internalVersion: item.internalVersion,
                                      externalVersion: item.externalVersion,
                                      status: result.0 ? "已手动迁移" : "处理失败",
                                      detail: detail)
                self.busy = false
                // One item per line; the popup puts a green check at the
                // end of each finished line.
                self.updateNotice = (result.0
                    ? ["\(item.name) 已手动迁移完成",
                       "应用已在外置盘（v\(item.internalVersion)）",
                       "原位置链接已恢复",
                       "内置副本已移入废纸篓"] + dataMsgs
                    : ["\(item.name) 处理失败",
                       "双份仍在，未丢数据",
                       "详见日志"] + dataMsgs).joined(separator: "\n")
                self.refresh()
            }
        }
    }

    /// Lightweight post-repair state update: records, update history,
    /// disk connection dots and the app/migrated lists only, reusing
    /// already-computed sizes. Data items and their sizes are left
    /// untouched (repair does not change data folder contents).
    func refreshAfterRepair() {
        ensureDiskProfiles()
        loadRecords()
        loadUpdateHistory()
        checkDiskConnections()
        let gen = refreshGeneration
        let profilesSnapshot = diskProfiles
        let recordsSnapshot = records
        let oldSizes = Dictionary(
            (apps + migrated).map { ($0.migrated ? $0.linkTarget : $0.path, $0.size) },
            uniquingKeysWith: { first, _ in first })
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var (normal, mig) = self.computeApps(profiles: profilesSnapshot, records: recordsSnapshot)
            for i in normal.indices {
                if let sz = oldSizes[normal[i].path] { normal[i].size = sz }
            }
            for i in mig.indices {
                if let sz = oldSizes[mig[i].linkTarget] { mig[i].size = sz }
            }
            let normalSnapshot = normal
            let migSnapshot = mig
            await MainActor.run {
                // A refresh started meanwhile owns the lists now;
                // this stale snapshot must not overwrite it.
                guard !self.loading, gen == self.refreshGeneration else { return }
                self.apps = normalSnapshot
                self.migrated = migSnapshot
                self.selected = self.selected.intersection(
                    Set(normalSnapshot.map(\.path)))
                self.selectedMigrated = self.selectedMigrated.intersection(
                    Set(migSnapshot.map(\.path)))
            }
        }
    }

    /// Non-blocking refresh: UI appears immediately, apps/data scan runs
    /// off the main actor, sizes stream in afterwards. Previously this ran
    /// synchronously on the main thread (1005 data folders, per-item
    /// Spotlight subprocesses) and the app appeared frozen on launch.
    func refresh() {
        // Single flight: a refresh already running absorbs this call
        // (queued once, rerun after) instead of stacking side effects.
        if loading { refreshQueued = true; return }
        if pendingAutoRepair != nil, !busy, !repairing, !updatingSelf {
            drainPendingAutoRepair(); return
        }
        refreshGeneration += 1
        let gen = refreshGeneration
        loading = true
        loadProgress = "正在扫描应用和数据…"
        ensureDiskProfiles()
        checkDiskConnections()
        loadRecords()
        loadUpdateHistory()
        var recordsSnapshot = records
        let recordsCorruptedSnapshot = !recordsCorruptedPaths.isEmpty
        let profiles = diskProfiles
        // Armed = launch only (consumed here). Disk reconnect and
        // manual repair run their own health+duplicate pass; ordinary
        // refreshes below only scan and report pending duplicates.
        let armed = autoUpdateCheckArmed && !busy && !repairing && !updatingSelf
        if armed { autoUpdateCheckArmed = false }
        let autoFix = autoFixUpdates
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            if armed {
                let adoption = await self.adoptExternalApps(profiles: profiles,
                                                            records: recordsSnapshot)
                recordsSnapshot = adoption.records
                if !adoption.adopted.isEmpty {
                    let names = adoption.adopted.map(\.name).joined(separator: "、")
                    await MainActor.run {
                        self.addLog("✓ 识别外置应用文件夹里的应用：\(names)，已纳入已迁移管理。")
                    }
                }
                var notices = await self.checkHealth(records: recordsSnapshot,
                                                     profiles: profiles,
                                                     autoFix: autoFix)
                notices += await self.checkUpdatedDuplicates(records: recordsSnapshot,
                                                             profiles: profiles,
                                                             autoFix: autoFix)
                // Launch auto-clean: dead Dock tiles + broken
                // Launchpad/Spotlight registrations are removed
                // without waiting for a manual repair click.
                let iconItems = self.ensureLaunchpadEntries(
                    records: recordsSnapshot,
                    recordsCorrupted: recordsCorruptedSnapshot)
                for item in iconItems {
                    let prefix = item.status == 0 ? "✓" : "⚠"
                    await MainActor.run {
                        self.addLog("\(prefix) \(item.appName) \(item.text)")
                    }
                }
                // Reopening after a disk drop/reconnect: refresh
                // Dock/Launchpad/Spotlight registration for healthy
                // migrated apps too, not only after a migration.
                var regPaths: [String] = []
                for r in recordsSnapshot where r.kind == "应用"
                    && FS.exists(r.targetPath)
                    && FS.linkTarget(r.sourcePath) == r.targetPath {
                    regPaths += [r.sourcePath, r.targetPath]
                }
                if !regPaths.isEmpty { FS.refreshAppRegistration(regPaths) }
                if !notices.isEmpty {
                    let text = notices.joined(separator: "\n")
                    await MainActor.run {
                        if self.suppressNextHealthNotice {
                            self.suppressNextHealthNotice = false
                        } else {
                            self.updateNotice = text
                        }
                    }
                } else {
                    await MainActor.run { self.suppressNextHealthNotice = false }
                }
            }
            if !armed {
                // Report-only pending-duplicate scan (never auto-fix on
                // an ordinary refresh), skipped while an operation runs.
                let idle = await MainActor.run {
                    !self.busy && !self.repairing && !self.updatingSelf
                }
                if idle {
                    _ = await self.checkUpdatedDuplicates(records: recordsSnapshot,
                                                          profiles: profiles,
                                                          autoFix: false)
                }
            }
            let (normal, mig) = self.computeApps(profiles: profiles, records: recordsSnapshot)
            await MainActor.run {
                guard gen == self.refreshGeneration else { return }
                self.apps = normal
                self.migrated = mig
                self.selected = self.selected.intersection(Set(normal.map(\.path)))
                self.selectedMigrated = self.selectedMigrated.intersection(Set(mig.map(\.path)))
                for a in mig where !self.records.contains(where: { $0.kind == "应用" && $0.sourcePath == a.path }) {
                    self.addRecord(kind: "应用", name: a.name, bundleID: a.bundleID, source: a.path, target: a.linkTarget, size: 0,
                                   confidence: FS.isSymlink(a.path) ? "confirmed" : "guessed")
                }
                self.loadProgress = "正在识别数据文件夹…"
            }
            let catalog = self.appCatalog(extAppFolders: profiles.map(\.appFolder))
            let items = self.computeDataItems(catalog: catalog, records: recordsSnapshot,
                                              extDataFolders: profiles.map(\.dataFolder))
            await MainActor.run {
                guard gen == self.refreshGeneration else { return }
                self.dataItems = items
                self.selectedData = self.selectedData.intersection(Set(items.map(\.path)))
                self.selectedMigratedData = self.selectedMigratedData.intersection(
                    Set(items.filter(\.migrated).map(\.path)))
                for d in items where d.migrated
                    && profiles.contains(where: { FS.isPath(d.linkTarget, inside: $0.dataFolder) })
                    && !self.records.contains(where: { $0.kind == "数据" && $0.sourcePath == d.path }) {
                    self.addRecord(kind: "数据", name: d.appName == "未知" ? d.name : d.appName,
                              bundleID: d.bundleID, source: d.path, target: d.linkTarget, size: 0,
                              confidence: d.confidence)
                }
                if self.records.isEmpty, !self.rebuildQueued {
                    // Records lost: rebuild in background too (scans
                    // links/AppData). One in flight at a time.
                    self.rebuildQueued = true
                    Task.detached(priority: .utility) { [weak self] in
                        await MainActor.run {
                            self?.rebuildQueued = false
                            self?.rebuildRecords()
                        }
                    }
                }
                self.loadProgress = "正在计算大小…"
            }
            // Sizes: stream in batches so the list stays responsive.
            // Per-item timeout + 90s overall deadline: one stuck item
            // (dead NAS/SMB, huge container) is skipped, never blocks
            // the whole phase — 「正在计算大小」always finishes.
            let sizeDeadline = Date().addingTimeInterval(90)
            var skippedSizes = 0
            var appSizes: [(String, Int64)] = []
            for a in normal + mig {
                let key = a.migrated ? a.linkTarget : a.path
                let remain = sizeDeadline.timeIntervalSinceNow
                let size = remain > 0 ? FS.allocatedSize(key, timeout: min(15, remain)) : -2
                if size == -2 { skippedSizes += 1 }
                appSizes.append((key, size))
            }
            await MainActor.run {
                guard gen == self.refreshGeneration else { return }
                for (key, size) in appSizes {
                    if let i = self.apps.firstIndex(where: { $0.path == key }) { self.apps[i].size = size }
                    if let i = self.migrated.firstIndex(where: { $0.linkTarget == key }) { self.migrated[i].size = size }
                }
            }
            var batch: [(String, Int64, String)] = []
            var doneCount = 0
            for d in items {
                doneCount += 1
                let key = d.migrated ? d.linkTarget : d.path
                if key.isEmpty { continue }
                let remain = sizeDeadline.timeIntervalSinceNow
                var size: Int64 = -2
                var breakdown = ""
                // AppSupport/Caches: partition the same walk by
                // top-level sub-entry so the row can say what the
                // big parts inside are （更新包/浏览器资料/缓存…).
                // Same files visited once, just summed per child.
                let children = (d.kind == "AppSupport" || d.kind == "Caches")
                    ? ((try? FileManager.default.contentsOfDirectory(atPath: key)) ?? [])
                    : []
                if remain > 0 && children.count >= 1 && children.count <= 80 {
                    let itemDeadline = Date().addingTimeInterval(min(8, remain))
                    var entries: [(String, Int64)] = []
                    var total: Int64 = 0
                    var timedOut = false
                    for child in children {
                        // Symlink children (Chromium Singleton* locks)
                        // are never followed: size 0, no double count.
                        if FS.isSymlink(key + "/" + child) {
                            entries.append((child, 0)); continue
                        }
                        let left = itemDeadline.timeIntervalSinceNow
                        if left <= 0 { timedOut = true; break }
                        let cs = FS.allocatedSize(key + "/" + child, timeout: left)
                        if cs == -2 { timedOut = true; break }
                        entries.append((child, cs))
                        total += cs
                    }
                    if timedOut {
                        size = -2
                    } else {
                        size = total
                        breakdown = Self.makeBreakdown(kind: d.kind, entries: entries)
                    }
                } else {
                    size = remain > 0 ? FS.allocatedSize(key, timeout: min(8, remain)) : -2
                }
                if size == -2 { skippedSizes += 1 }
                batch.append((d.path, size, breakdown))
                if batch.count >= 60 {
                    let flush = batch; batch = []
                    let doneSnapshot = doneCount
                    await MainActor.run {
                        guard gen == self.refreshGeneration else { return }
                        for (path, size, breakdown) in flush {
                            if let i = self.dataItems.firstIndex(where: { $0.path == path }) {
                                self.dataItems[i].size = size
                                if !breakdown.isEmpty {
                                    self.dataItems[i].breakdownText = breakdown
                                }
                            }
                        }
                        self.loadProgress = "正在计算大小… \(doneSnapshot)/\(items.count)"
                    }
                }
            }
            let rest = batch
            let skippedSnapshot = skippedSizes
            await MainActor.run {
                guard gen == self.refreshGeneration else { return }
                for (path, size, breakdown) in rest {
                    if let i = self.dataItems.firstIndex(where: { $0.path == path }) {
                        self.dataItems[i].size = size
                        if !breakdown.isEmpty {
                            self.dataItems[i].breakdownText = breakdown
                        }
                    }
                }
                self.loading = false
                self.loadProgress = ""
                if self.refreshQueued {
                    self.refreshQueued = false
                    self.refresh()
                } else {
                    self.drainPendingAutoRepair()
                }
                if skippedSnapshot > 0 {
                    self.addLog("⚠ \(skippedSnapshot) 项大小计算超时已跳过（多半在掉线或很慢的网络盘上），大小显示「超时跳过」，点刷新可重试。")
                }
            }
        }
    }

    nonisolated private func computeApps(profiles: [DiskProfile],
                                         records: [MigrationRecord]) -> ([AppItem], [AppItem]) {
        let fm = FileManager.default
        var normal: [AppItem] = []
        var mig: [AppItem] = []
        // Which configured disk holds an external target (longest folder
        // prefix wins). ALL added disks count, not only the active one.
        func diskName(forTarget target: String) -> String {
            var best: (name: String, len: Int)? = nil
            for profile in profiles
            where target == profile.appFolder
                || target.hasPrefix(profile.appFolder + "/") {
                if best == nil || profile.appFolder.count > best!.len {
                    best = (profile.name, profile.appFolder.count)
                }
            }
            return best?.name ?? ""
        }
        var seenPaths = Set<String>()
        for root in ["/Applications", "\(NSHomeDirectory())/Applications"] {
        // Top level plus one nested level (e.g. ~/Applications/Edge Apps.localized/*.app),
        // so subfolder apps are not missed. Utilities holds system tools: skip it.
        var appPaths: [String] = []
        for e in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted() {
            if e.hasSuffix(".app") { appPaths.append("\(root)/\(e)") }
            else if e != "Utilities" {
                let sub = "\(root)/\(e)"
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: sub, isDirectory: &isDir), isDir.boolValue {
                    for f in ((try? fm.contentsOfDirectory(atPath: sub)) ?? []).sorted() where f.hasSuffix(".app") {
                        appPaths.append("\(sub)/\(f)")
                    }
                }
            }
        }
        for path in appPaths {
            let e = (path as NSString).lastPathComponent
            if seenPaths.contains(path) { continue }
            seenPaths.insert(path)
            let name = String(e.dropLast(4))
            if name == "Papack" { continue }  // Papack 不能迁移自己，列表排除
            let attrs = try? fm.attributesOfItem(atPath: path)
            let created = (attrs?[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0
            if FS.isSymlink(path) {
                let target = FS.linkTarget(path) ?? ""
                if !target.hasPrefix("/Volumes/") { continue }
                let bid = FS.bundleID(ofApp: target)
                let risk = FS.migrationRisk(name: name, bundleID: bid, path: target)
                mig.append(AppItem(name: name, path: path, bundleID: bid,
                                   migrated: true, linkTarget: target, installDate: created,
                                   isAppStore: FS.isAppStoreApp(target),
                                   version: FS.appVersion(ofApp: target).0,
                                   riskLevel: risk.0, riskReason: risk.1,
                                   extDiskName: diskName(forTarget: target)))
            } else {
                if FS.launcherTarget(ofApp: path) != nil { continue }
                let bid = FS.bundleID(ofApp: path)
                let risk = FS.migrationRisk(name: name, bundleID: bid, path: path)
                normal.append(AppItem(name: name, path: path, bundleID: bid,
                                      installDate: created,
                                      isAppStore: FS.isAppStoreApp(path),
                                      version: FS.appVersion(ofApp: path).0,
                                      riskLevel: risk.0, riskReason: risk.1))
            }
        }
        }
        // External Applications folder scan: migrated apps whose
        // internal link is missing (hand-copied to the external disk,
        // e.g. Draw Things) still belong in 已迁移应用. Real internal
        // duplicates stay out (待处理 flow owns those).
        for r in discoverExternalApps(profiles: profiles, records: records) {
            if mig.contains(where: { $0.linkTarget == r.targetPath || $0.path == r.sourcePath }) {
                continue
            }
            if FS.exists(r.sourcePath), !FS.isSymlink(r.sourcePath) { continue }
            let risk = FS.migrationRisk(name: r.name, bundleID: r.bundleID, path: r.targetPath)
            let attrs = try? fm.attributesOfItem(atPath: r.targetPath)
            let created = (attrs?[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0
            mig.append(AppItem(name: r.name, path: r.sourcePath, bundleID: r.bundleID,
                               migrated: true, linkTarget: r.targetPath, installDate: created,
                               isAppStore: FS.isAppStoreApp(r.targetPath),
                               version: FS.appVersion(ofApp: r.targetPath).0,
                               riskLevel: risk.0, riskReason: risk.1,
                               extDiskName: diskName(forTarget: r.targetPath)))
        }
        // Records on ANY added disk still show in 已迁移应用 even when
        // that disk is currently unmounted (scan above can only see
        // mounted folders). A real internal copy is a duplicate, not
        // migrated — left to 待处理.
        for r in records where r.kind == "应用" {
            if mig.contains(where: { $0.linkTarget == r.targetPath || $0.path == r.sourcePath }) {
                continue
            }
            let dn = diskName(forTarget: r.targetPath)
            if dn.isEmpty { continue }
            if FS.exists(r.sourcePath), !FS.isSymlink(r.sourcePath) { continue }
            if FS.isSymlink(r.sourcePath), FS.linkTarget(r.sourcePath) != r.targetPath { continue }
            let risk = FS.migrationRisk(name: r.name, bundleID: r.bundleID, path: r.targetPath)
            mig.append(AppItem(name: r.name, path: r.sourcePath, bundleID: r.bundleID,
                               migrated: true, linkTarget: r.targetPath,
                               isAppStore: FS.isAppStoreApp(r.targetPath),
                               version: FS.appVersion(ofApp: r.targetPath).0,
                               riskLevel: risk.0, riskReason: risk.1,
                               extDiskName: dn))
        }
        return (normal, mig)
    }

    /// Lowercased bundle IDs of running apps; every caller compares
    /// with bundleID.lowercased() (bundle IDs are case-insensitive,
    /// records/markers may carry different casing than the process).
    private func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications
            .compactMap(\.bundleIdentifier).map { $0.lowercased() })
    }

    // MARK: Data-only migration

    struct CatalogApp: Sendable { let name: String; let path: String; let bundleID: String }

    /// All installed apps we can match data folders against:
    /// /Applications, /System/Applications, ~/Applications, external app folder (+1 level deep).
    nonisolated private func appCatalog(extAppFolders: [String]) -> [CatalogApp] {
        let fm = FileManager.default
        var out: [CatalogApp] = []
        var seen = Set<String>()
        var roots = ["/Applications", "/System/Applications",
                     "\(NSHomeDirectory())/Applications"] + extAppFolders + [
                     "/Library/Input Methods",
                     "\(NSHomeDirectory())/Library/Input Methods",
                     "/System/Library/Input Methods",
                     "/Library/PreferencePanes",
                     "\(NSHomeDirectory())/Library/PreferencePanes"]
        // Every mounted volume's Applications folder (external disks).
        for vol in (try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? [] {
            roots.append("/Volumes/\(vol)/Applications")
        }
        func scan(_ dir: String, depth: Int) {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let path = "\(dir)/\(e)"
                if e.hasSuffix(".app") {
                    if FS.launcherTarget(ofApp: path) != nil { continue }
                    let real = (path as NSString).resolvingSymlinksInPath
                    let bid = FS.bundleID(ofApp: real)
                    let key = bid.isEmpty ? real : bid.lowercased()
                    if seen.contains(key) { continue }
                    seen.insert(key)
                    var name = String(e.dropLast(4))
                    if let b = Bundle(url: URL(fileURLWithPath: real)),
                       let dn = (b.infoDictionary?["CFBundleDisplayName"] as? String)
                           ?? (b.infoDictionary?["CFBundleName"] as? String), !dn.isEmpty {
                        name = dn
                    }
                    let overrides = ["com.tencent.xinwechat": "微信",
                                     "com.quark.desktop": "夸克",
                                     "com.baidu.baidunetdisk-mac": "百度网盘"]
                    if let o = overrides[bid.lowercased()] { name = o }
                    out.append(CatalogApp(name: name, path: real, bundleID: bid))
                } else if depth > 0 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                       !FS.isSymlink(path) {
                        scan(path, depth: depth - 1)
                    }
                }
            }
        }
        for r in roots { scan(r, depth: 1) }
        return out
    }

    /// Strip group. / team-ID prefixes: group.UBF8T346G9.com.microsoft.x -> com.microsoft.x
    nonisolated private func stripPrefixes(_ id: String) -> String {
        var s = id
        while true {
            if s.lowercased().hasPrefix("group.") { s = String(s.dropFirst(6)); continue }
            let parts = s.split(separator: ".", maxSplits: 1)
            if parts.count == 2, parts[0].count == 10,
               parts[0].allSatisfy({ $0.isUppercase || $0.isNumber }) {
                s = String(parts[1]); continue
            }
            return s
        }
    }

    nonisolated private func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Known vendor / app mappings for data folders whose app may not be installed.
    nonisolated private static let knownApps: [(needle: String, name: String, bundleID: String)] = [
        ("com.microsoft.edgemac", "Microsoft Edge", "com.microsoft.edgemac"),
        ("com.microsoft.oneauth", "Microsoft Edge", "com.microsoft.edgemac"),
        ("com.microsoft", "Microsoft Edge", "com.microsoft.edgemac"),
        ("microsoft", "Microsoft Edge", "com.microsoft.edgemac"),
        ("com.tencent.workbuddy", "WorkBuddy AI", "com.workbuddy.workbuddy-ai"),
        ("com.tencent.xinwechat", "微信", "com.tencent.xinWeChat"),
        ("com.tencent.qq", "QQ", "com.tencent.qq"),
        ("com.tencent.lemon", "Tencent Lemon Lite", "com.tencent.LemonLite"),
        ("com.tencent", "腾讯", "com.tencent.xinWeChat"),
        ("com.bytedance.douyin", "抖音", "com.bytedance.douyin.desktop"),
        ("com.soda.music", "汽水音乐", "com.soda.music"),
        ("io.tailscale", "Tailscale", "io.tailscale.ipn.macos"),
        ("com.macpaw.cleanmymac", "CleanMyMac", ""),
        ("cleanmymac", "CleanMyMac", ""),
        ("eu.exelban.stats", "Stats", "eu.exelban.Stats"),
        ("com.aone.keka", "Keka", "com.aone.keka"),
        ("hiddify", "Hiddify", "apple.hiddify.com"),
        ("swiftgram", "Swiftgram", ""),
        ("com.readdle.smartemail", "Spark", "com.readdle.smartemail-Mac"),
        ("com.openai.codex", "Codex", ""),
        ("com.openai", "OpenAI", ""),
        ("com.google.geminimacos", "Gemini", "com.google.GeminiMacOS"),
        ("com.google.chrome", "Google Chrome", "com.google.Chrome"),
        ("com.google.antigravity", "Antigravity", "com.google.antigravity"),
        ("com.google", "Google Chrome", "com.google.Chrome"),
        ("google", "Google Chrome", "com.google.Chrome"),
        ("com.liuliu.draw-things", "Draw Things", "com.liuliu.draw-things"),
        ("io.ganeshrvel.openmtp", "OpenMTP", "io.ganeshrvel.openmtp"),
        ("com.xiaomi.mihome", "米家", ""),
        ("wpsoffice", "WPS Office", ""),
        ("com.baidu", "百度网盘", "com.baidu.BaiduNetdisk-mac"),
        ("baidunetdisk", "百度网盘", "com.baidu.BaiduNetdisk-mac"),
        ("telegram", "Telegram", "com.tdesktop.Telegram"),
        ("doubaoime", "豆包输入法", "com.bytedance.inputmethod.doubaoime"),
        ("doubao", "豆包输入法", "com.bytedance.inputmethod.doubaoime"),
        ("com.meta.endo", "Muse", "com.meta.endo"),
        ("com.quark", "夸克", "com.quark.desktop"),
        ("org.qbittorrent", "qBittorrent", "org.qbittorrent.qBittorrent"),
        ("com.panic.transmit", "Transmit", "com.panic.Transmit"),
        ("com.colliderli.iina", "IINA", "com.colliderli.iina"),
        ("com.firecore.infuse", "Infuse", "com.firecore.infuse"),
        ("io.playcover", "PlayCover", "io.playcover.PlayCover"),
        ("com.depthpicture.pixpin", "PixPin", "com.depthpicture.PixPin"),
        ("com.finderright", "FinderRight", "com.finderright.app"),
        ("dev.finallyshell", "Finallyshell", "dev.finallyshell.app"),
        ("com.coteditor", "CotEditor", "com.coteditor.CotEditor"),
        ("com.mitchellh.ghostty", "Ghostty", "com.mitchellh.ghostty"),
        ("com.kimen.aptvpro", "APTV", "com.kimen.aptvpro"),
        ("com.wuziqi.senplayer", "SenPlayer", "com.wuziqi.SenPlayer"),
        ("org.s2arm", "S2Arm", "org.s2arm.macos.nx2apple"),
        ("com.swizardneo", "SWizardNeo", "com.swizardneo.app"),
        ("dev.zcode", "ZCode", "dev.zcode.app"),
        ("com.workbuddy", "WorkBuddy AI", "com.workbuddy.workbuddy-ai"),
        ("org.macnativegames", "MNG Launcher", "org.macnativegames.launcher"),
        ("macnativegames", "MNG Launcher", "org.macnativegames.launcher"),
        ("net.mediaarea.mediainfo", "MediaInfo", "net.mediaarea.mediainfo.mac-old"),
        ("com.blackmagic", "Blackmagic Disk Speed Test", "com.blackmagic-design.DiskSpeedTest"),
        ("com.apple.dt.xcode", "Xcode", "com.apple.dt.Xcode"),
        ("com.apple.safari", "Safari", "com.apple.Safari"),
        ("com.netease.uuremote", "UU远程", ""),
        ("uuremote", "UU远程", ""),
        ("codex", "Codex", ""),
        ("com.openai.sky", "ChatGPT", ""),
        ("is.workflow", "Shortcuts", "com.apple.shortcuts"),
        ("com.shrek.rightmouse", "RightMouse", ""),
        ("com.shreklaunch.mouseboostpro", "MouseBoost Pro", ""),
        ("com.kingsoft.wpsoffice", "WPS Office", ""),
        ("wpsoffice", "WPS Office", ""),
        ("ollama", "Ollama", ""),
        ("picgo", "PicGo", ""),
    ]

    /// Chinese names for Apple/system data folders (bundle-ID or folder name).
    /// Value: (display name, related system app bundle ID for icon, may be "").
    nonisolated private static let systemNames: [String: (String, String)] = [
        "com.apple.wallpaper": ("壁纸", "com.apple.systempreferences"),
        "com.apple.weather": ("天气", "com.apple.weather"),
        "com.apple.weatherkit": ("天气", "com.apple.weather"),
        "animoji": ("拟我表情", "com.apple.Messages"),
        "com.apple.ap.promotedcontentd": ("App Store 推广内容", "com.apple.AppStore"),
        "appexit": ("应用退出记录", ""),
        "com.apple.protectedcloudstorage": ("iCloud 钥匙串存储", ""),
        "networkserviceproxy": ("网络服务代理", ""),
        "com.apple.itunescloud": ("iTunes 云端", "com.apple.Music"),
        "com.apple.controlcenter": ("控制中心", "com.apple.controlcenter"),
        "crashreporter": ("崩溃报告", ""),
        "com.apple.callintelligenced": ("通话智能", "com.apple.FaceTime"),
        "com.apple.photolibraryd": ("照片图库", "com.apple.Photos"),
        "com.apple.mobileslideshow": ("照片", "com.apple.Photos"),
        "com.apple.icloud": ("iCloud", ""),
        "clouddocs": ("iCloud 云盘", ""),
        "addressbook": ("通讯录", "com.apple.AddressBook"),
        "callhistorydb": ("通话记录", "com.apple.FaceTime"),
        "callhistorytransactions": ("通话记录", "com.apple.FaceTime"),
        "facetime": ("FaceTime", "com.apple.FaceTime"),
        "fileprovider": ("文件提供程序", "com.apple.finder"),
        "knowledge": ("Siri 知识库", ""),
        "differentialprivacy": ("差分隐私", ""),
        "diskimages": ("磁盘映像", ""),
        "intelligenceflow": ("Apple 智能", ""),
        "gndatastore": ("系统数据", ""),
        "categories": ("系统分类", ""),
        "askpermission": ("权限询问", ""),
        "com.apple.safari": ("Safari 浏览器", "com.apple.Safari"),
        "com.apple.mail": ("邮件", "com.apple.mail"),
        "com.apple.ical": ("日历", "com.apple.iCal"),
        "com.apple.reminders": ("提醒事项", "com.apple.reminders"),
        "com.apple.notes": ("备忘录", "com.apple.Notes"),
        "com.apple.maps": ("地图", "com.apple.Maps"),
        "com.apple.music": ("音乐", "com.apple.Music"),
        "com.apple.podcasts": ("播客", "com.apple.podcasts"),
        "com.apple.tv": ("TV", "com.apple.TV"),
        "com.apple.news": ("新闻", "com.apple.news"),
        "com.apple.stocks": ("股市", "com.apple.stocks"),
        "com.apple.home": ("家庭", "com.apple.Home"),
        "com.apple.shortcuts": ("快捷指令", "com.apple.shortcuts"),
        "com.apple.systempreferences": ("系统设置", "com.apple.systempreferences"),
        "com.apple.finder": ("访达", "com.apple.finder"),
        "com.apple.dock": ("程序坞", "com.apple.dock"),
        "com.apple.spotlight": ("聚焦搜索", ""),
        "com.apple.siri": ("Siri", ""),
        "com.apple.assistant": ("Siri 助理", ""),
        "com.apple.messages": ("信息", "com.apple.MobileSMS"),
        "com.apple.mobilesms": ("信息", "com.apple.MobileSMS"),
        "com.apple.contacts": ("通讯录", "com.apple.AddressBook"),
        "com.apple.keychain": ("钥匙串", ""),
        "com.apple.security": ("安全", ""),
        "com.apple.tips": ("提示", "com.apple.tips"),
        "com.apple.books": ("图书", "com.apple.iBooksX"),
        "com.apple.ibooks": ("图书", "com.apple.iBooksX"),
        "com.apple.preview": ("预览", "com.apple.Preview"),
        "com.apple.textedit": ("文本编辑", "com.apple.TextEdit"),
        "com.apple.terminal": ("终端", "com.apple.Terminal"),
        "com.apple.dt.xcode": ("Xcode", "com.apple.dt.Xcode"),
        "com.apple.appstore": ("App Store", "com.apple.AppStore"),
        "com.apple.calculator": ("计算器", "com.apple.calculator"),
        "com.apple.clock": ("时钟", "com.apple.clock"),
        "com.apple.voicememos": ("语音备忘录", "com.apple.VoiceMemos"),
        "com.apple.freeform": ("无边记", "com.apple.freeform"),
        "com.apple.journal": ("手记", "com.apple.journal"),
        "com.apple.findmy": ("查找", "com.apple.findmy"),
        "com.apple.wallet": ("钱包", ""),
        "com.apple.health": ("健康", ""),
        "com.apple.fitness": ("健身", ""),
        "com.apple.activity": ("健身记录", ""),
        "com.apple.translation": ("翻译", ""),
        "com.apple.dictionary": ("词典", "com.apple.Dictionary"),
        "com.apple.fontbook": ("字体册", "com.apple.FontBook"),
        "com.apple.screenshot": ("截屏", ""),
        "com.apple.screencapture": ("截屏", ""),
        "com.apple.airplay": ("隔空播放", ""),
        "com.apple.bluetooth": ("蓝牙", ""),
        "com.apple.wifi": ("Wi-Fi", ""),
        "com.apple.network": ("网络", ""),
        "com.apple.locationd": ("定位服务", ""),
        "com.apple.privacy": ("隐私", ""),
        "com.apple.accounts": ("账户", ""),
        "com.apple.coreservices": ("核心服务", ""),
        "com.apple.launchservices": ("启动服务", ""),
        "com.apple.metadata": ("元数据索引", ""),
        "com.apple.intelligenceplatform": ("Apple 智能", ""),
        "com.apple.generativeexperiences": ("Apple 智能", ""),
        "com.apple.modelcatalog": ("模型目录", ""),
        "com.apple.siriinferenced": ("Siri 推理", ""),
        "com.apple.knowledgeconstructiond": ("知识构建", ""),
        "com.apple.duetexpertd": ("系统智能调度", ""),
        "com.apple.coreduetd": ("系统智能调度", ""),
        "com.apple.biome": ("系统行为数据", ""),
        "com.apple.suggestions": ("Siri 建议", ""),
        "com.apple.proactive": ("Siri 主动建议", ""),
        "com.apple.spotlightknowledge": ("聚焦知识", ""),
        "com.apple.parsecd": ("Siri 搜索", ""),
        "com.apple.geod": ("地图定位", "com.apple.Maps"),
        "com.apple.maps.mapspushd": ("地图推送", "com.apple.Maps"),
        "com.apple.passd": ("钱包通行证", ""),
        "com.apple.sharingd": ("隔空投送与接力", ""),
        "com.apple.rapportd": ("设备互联", ""),
        "com.apple.identityservicesd": ("Apple ID 服务", ""),
        "com.apple.imagent": ("信息服务", "com.apple.MobileSMS"),
        "com.apple.imdpersistenceagent": ("信息存储", "com.apple.MobileSMS"),
        "com.apple.cloudphotosd": ("iCloud 照片", "com.apple.Photos"),
        "com.apple.photostream": ("照片流", "com.apple.Photos"),
        "com.apple.mediaanalysisd": ("媒体分析", "com.apple.Photos"),
        "com.apple.visionkit": ("视觉识别", ""),
        "com.apple.speech": ("语音识别", ""),
        "com.apple.dictation": ("听写", ""),
        "com.apple.accessibility": ("辅助功能", ""),
        "com.apple.voiceover": ("旁白", ""),
        "com.apple.universalaccess": ("辅助功能", ""),
        "com.apple.inputmethod": ("输入法", ""),
        "com.apple.keyboard": ("键盘", ""),
        "com.apple.emoji": ("表情符号", ""),
        "com.apple.stickers": ("贴纸", "com.apple.Messages"),
        "com.apple.gamecenter": ("Game Center", ""),
        "com.apple.gamed": ("Game Center", ""),
        "com.apple.storekit": ("App 内购买", "com.apple.AppStore"),
        "com.apple.commerce": ("App Store 购买", "com.apple.AppStore"),
        "com.apple.amsaccountsd": ("Apple 媒体账户", ""),
        "com.apple.applemediaservices": ("Apple 媒体服务", ""),
        "com.apple.itunesstore": ("iTunes Store", "com.apple.Music"),
        "com.apple.amp": ("Apple 媒体", "com.apple.Music"),
        "com.apple.newsd": ("新闻", "com.apple.news"),
        "com.apple.stocksd": ("股市", "com.apple.stocks"),
        "com.apple.weatherd": ("天气", "com.apple.weather"),
        "com.apple.tipsd": ("提示", "com.apple.tips"),
        "com.apple.helpd": ("帮助", ""),
        "com.apple.touristd": ("新手引导", ""),
        "com.apple.setupassistant": ("设置助理", ""),
        "com.apple.migrationassistant": ("迁移助理", ""),
        "com.apple.softwareupdate": ("软件更新", "com.apple.systempreferences"),
        "com.apple.preferences": ("系统设置", "com.apple.systempreferences"),
        "com.apple.systemsettings": ("系统设置", "com.apple.systempreferences"),
        "com.apple.notificationcenter": ("通知中心", ""),
        "com.apple.usernotifications": ("通知", ""),
        "com.apple.donotdisturb": ("勿扰模式", ""),
        "com.apple.focus": ("专注模式", ""),
        "com.apple.screenTime": ("屏幕使用时间", ""),
        "com.apple.screentime": ("屏幕使用时间", ""),
        "com.apple.family": ("家人共享", ""),
        "com.apple.parentalcontrols": ("家长控制", ""),
        "com.apple.managedconfiguration": ("设备管理", ""),
        "com.apple.configurationprofiles": ("描述文件", ""),
        "com.apple.mdmclient": ("设备管理", ""),
        "com.apple.trustd": ("证书信任", ""),
        "com.apple.secd": ("安全守护进程", ""),
        "com.apple.cloudd": ("iCloud 同步", ""),
        "com.apple.cloudkit": ("CloudKit 同步", ""),
        "com.apple.bird": ("iCloud 云盘同步", ""),
        "com.apple.fileproviderd": ("文件提供程序", "com.apple.finder"),
        "com.apple.desktopservices": ("访达桌面服务", "com.apple.finder"),
        "com.apple.corespotlight": ("聚焦搜索", ""),
        "com.apple.spotlightd": ("聚焦搜索", ""),
        "com.apple.mds": ("聚焦索引", ""),
        "com.apple.quicklook": ("快速查看", ""),
        "com.apple.thumbnail": ("缩略图", ""),
        "com.apple.iconservices": ("图标服务", ""),
        "com.apple.coreservicesd": ("核心服务", ""),
        "com.apple.launchd": ("系统启动服务", ""),
        "com.apple.loginwindow": ("登录窗口", ""),
        "com.apple.windowserver": ("窗口服务", ""),
        "com.apple.display": ("显示器", ""),
        "com.apple.coreaudio": ("音频", ""),
        "com.apple.audio": ("音频", ""),
        "com.apple.camera": ("相机", ""),
        "com.apple.avfoundation": ("音视频框架", ""),
        "com.apple.coreimage": ("图像处理", ""),
        "com.apple.metal": ("Metal 图形", ""),
        "com.apple.opengl": ("图形", ""),
        "com.apple.webkit": ("WebKit 网页引擎", "com.apple.Safari"),
        "com.apple.safariservices": ("Safari 服务", "com.apple.Safari"),
        "com.apple.passwords": ("密码", "com.apple.Passwords"),
        "com.apple.keychainaccess": ("钥匙串访问", "com.apple.keychainaccess"),
        "com.apple.activitymonitor": ("活动监视器", "com.apple.ActivityMonitor"),
        "com.apple.console": ("控制台", "com.apple.Console"),
        "com.apple.diskutility": ("磁盘工具", "com.apple.DiskUtility"),
        "com.apple.timemachine": ("时间机器", ""),
        "com.apple.backupd": ("时间机器备份", ""),
        "com.apple.apsd": ("推送通知", ""),
        "com.apple.pushnotifications": ("推送通知", ""),
        "com.apple.facetime": ("FaceTime", "com.apple.FaceTime"),
        "com.apple.callservicesd": ("通话服务", "com.apple.FaceTime"),
        "com.apple.telephony": ("电话服务", ""),
        "com.apple.sms": ("短信", "com.apple.MobileSMS"),
        "com.apple.imessage": ("iMessage", "com.apple.MobileSMS"),
        "com.apple.chatkit": ("信息界面", "com.apple.MobileSMS"),
        "com.apple.social": ("社交分享", ""),
        "com.apple.sharing": ("共享", ""),
        "com.apple.airdrop": ("隔空投送", "com.apple.finder"),
        "com.apple.handoff": ("接力", ""),
        "com.apple.continuity": ("连续互通", ""),
        "com.apple.sidecar": ("随航", ""),
        "com.apple.universalcontrol": ("通用控制", ""),
        "com.apple.mirroring": ("镜像", ""),
        "com.apple.airplayaudio": ("隔空播放音频", ""),
    ]

    nonisolated private static let systemSupportNames: Set<String> = [
        "AddressBook", "Animoji", "AskPermission", "CallHistoryDB", "CallHistoryTransactions",
        "Categories", "CloudDocs", "CrashReporter", "DiagnosticReports", "DifferentialPrivacy", "DiskImages",
        "FaceTime", "FileProvider", "GNPDataStore", "IntelligenceFlow", "Knowledge",
        "ProtectedCloudStorage", "networkserviceproxy", "iCloud", "icdd", "lifecycle", "AppExit",
        "locationaccessstored", "homeenergyd", "Contrl_Ability_Cache", "pcsdk",
        "GeoServices", "PassKit", "CloudKit", "GameKit", "FamilyCircle",
        "PHTPhenotype", "GIPPseudonymousID", "CCTClearcutLogger",
    ]

    nonisolated private func isSystemID(_ id: String) -> Bool {
        let l = stripPrefixes(id).lowercased()
        return l.hasPrefix("com.apple.") || l == "com.apple"
            || id.lowercased().contains(".com.apple.") || id.lowercased().hasPrefix("group.com.apple")
    }

    /// Resolve a data folder.
    /// Confidence rules (pairing safety):
    /// - confirmed: folder name / container-metadata identifier EXACTLY equals an
    ///   installed app's Bundle ID (group./team prefixes stripped). Only these
    ///   are auto-paired with an app for migration/deletion.
    /// - guessed: prefix/extension IDs, known-vendor mapping, name/fuzzy match,
    ///   derived name. Never auto-paired; user must tick individually.
    /// - unknown: cannot identify (e.g. UUID container without metadata).
    ///
    /// Orphan rules (100% precision over recall):
    /// - CONFIRMED orphan (isOrphan): identity is proven by a sandbox container
    ///   folder name / container metadata Bundle ID (or a verified migration
    ///   marker/record), AND no related app exists anywhere we can check:
    ///   catalog (/Applications, /System, ~/Applications, every volume's
    ///   Applications, input methods, preference panes), LaunchServices and
    ///   Spotlight exact-Bundle-ID lookup. "Related" is deliberately broad:
    ///   same vendor prefix (first two ID components, e.g. com.kimen.*) or
    ///   component-prefix either way (com.kimen.aptv vs com.kimen.aptvpro)
    ///   means NOT an orphan -- it pairs (guessed) with that app instead.
    /// - SUSPECTED orphan (isSuspectedOrphan): everything weaker -- AppSupport
    ///   named folders, group containers, known-vendor mapping without a
    ///   container-proven ID. Shown in its own category, never mixed into
    ///   confirmed orphans.
    final class SpotlightCache: @unchecked Sendable {
        var map: [String: String] = [:]
    }

    /// iOS-app placeholder bundles left by the App Store / installd in
    /// ~/Library/Daemon Containers/*/Data/Library/Caches/Placeholders*.noindex
    /// carry the real app's Info.plist (localized display name, Chinese
    /// first) even after the app itself is deleted. They are a NAME
    /// source only -- never proof the app is installed. LaunchServices
    /// and Spotlight happily return these placeholder .app paths for a
    /// deleted app, which previously made orphan data look installed.
    nonisolated private static let placeholderLock = NSLock()
    nonisolated(unsafe) private static var placeholderIndex: [String: String]?
    nonisolated private func isPlaceholderPath(_ path: String) -> Bool {
        path.contains("/Daemon Containers/") && path.contains("Placeholders")
            || path.contains("/.Trash/")
    }
    nonisolated private func placeholderName(bundleID bid: String) -> String? {
        Self.placeholderLock.lock()
        defer { Self.placeholderLock.unlock() }
        if Self.placeholderIndex == nil {
            var idx: [String: String] = [:]
            let fm = FileManager.default
            let daemon = NSHomeDirectory() + "/Library/Daemon Containers"
            for c in (try? fm.contentsOfDirectory(atPath: daemon)) ?? [] {
                let caches = daemon + "/" + c + "/Data/Library/Caches"
                for ph in (try? fm.contentsOfDirectory(atPath: caches)) ?? []
                where ph.hasPrefix("Placeholders") {
                    let root = caches + "/" + ph
                    for entry in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
                        let dir = root + "/" + entry
                        for app in (try? fm.contentsOfDirectory(atPath: dir)) ?? []
                        where app.hasSuffix(".app") {
                            let appPath = dir + "/" + app
                            guard let info = NSDictionary(
                                contentsOfFile: appPath + "/Info.plist"),
                                let id = info["CFBundleIdentifier"] as? String,
                                !id.isEmpty else { continue }
                            var name = ""
                            for loc in ["zh-Hans", "zh_CN", "zh"] {
                                if let d = NSDictionary(contentsOfFile:
                                    appPath + "/" + loc + ".lproj/InfoPlist.strings"),
                                   let n = (d["CFBundleDisplayName"] as? String)
                                        ?? (d["CFBundleName"] as? String),
                                   !n.isEmpty { name = n; break }
                            }
                            if name.isEmpty {
                                name = (info["CFBundleDisplayName"] as? String) ?? ""
                            }
                            if name.isEmpty {
                                name = String(app.dropLast(4))
                            }
                            if idx[id.lowercased()] == nil {
                                idx[id.lowercased()] = name
                            }
                        }
                    }
                }
            }
            Self.placeholderIndex = idx
        }
        return Self.placeholderIndex?[bid.lowercased()]
    }

    nonisolated private func spotlightApp(bundleID bid: String, cache: SpotlightCache) -> String {
        if let hit = cache.map[bid] { return hit }
        var found = ""
        if bid.contains("."), !bid.contains("'") {
            let (code, out) = FS.run("/usr/bin/mdfind",
                ["kMDItemCFBundleIdentifier == '\(bid)'"])
            if code == 0 {
                for line in out.split(separator: "\n").map(String.init)
                where line.hasSuffix(".app") && FS.exists(line)
                    && !self.isPlaceholderPath(line) {
                    found = line; break
                }
            }
        }
        cache.map[bid] = found
        return found
    }

    nonisolated private func resolveData(entry: String, kind: String, path: String,
                             catalog: [CatalogApp], records: [MigrationRecord],
                             extDataFolders: [String], spotlight: SpotlightCache)
        -> (name: String, bundleID: String, appPath: String, isSystem: Bool,
            confidence: String, reason: String, isOrphan: Bool,
            isSuspectedOrphan: Bool) {
        var rawID = entry
        // SavedState entries are <bundleID>.savedState folders and
        // HTTPStorages has <bundleID>.binarycookies files beside the
        // <bundleID> folder: strip the suffix so exact Bundle ID
        // pairing works for both forms.
        if kind == "SavedState", rawID.hasSuffix(".savedState") {
            rawID = String(rawID.dropLast(".savedState".count))
        }
        if kind == "HTTPStorages", rawID.hasSuffix(".binarycookies") {
            rawID = String(rawID.dropLast(".binarycookies".count))
        }
        var fromMetadata = false
        if kind == "Containers" {
            // Sandbox container metadata proves whose data this is even
            // when the folder name is not the Bundle ID.
            let meta = "\(path)/.com.apple.containermanagerd.metadata.plist"
            if let dict = NSDictionary(contentsOfFile: meta),
               let ident = dict["MCMMetadataIdentifier"] as? String,
               !ident.isEmpty {
                rawID = ident
                fromMetadata = true
            }
        }
        if UUID(uuidString: entry) != nil && !fromMetadata {
            let meta = "\(path)/.com.apple.containermanagerd.metadata.plist"
            if let dict = NSDictionary(contentsOfFile: meta),
               let ident = dict["MCMMetadataIdentifier"] as? String, !ident.isEmpty {
                rawID = ident
                fromMetadata = true
            } else {
                return ("未知", "", "", false, "unknown",
                        "UUID 容器且无元数据，无法识别", false, false)
            }
        }
        let stripped = stripPrefixes(rawID)
        let system = isSystemID(rawID)
            || ((kind == "AppSupport" || kind == "Logs" || kind == "Caches" || kind == "WebKit" || kind == "HTTPStorages" || kind == "SavedState") && Self.systemSupportNames.contains(entry))
        let installedByID = { (bid: String) -> CatalogApp? in
            catalog.first(where: { !$0.bundleID.isEmpty && $0.bundleID.lowercased() == bid.lowercased() })
        }
        let lsApp = { (bid: String) -> (name: String, path: String)? in
            guard bid.contains("."),
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid),
                  !self.isPlaceholderPath(url.path)
            else { return nil }
            var name = url.deletingPathExtension().lastPathComponent
            if let b = Bundle(url: url),
               let dn = (b.infoDictionary?["CFBundleDisplayName"] as? String)
                   ?? (b.infoDictionary?["CFBundleName"] as? String), !dn.isEmpty { name = dn }
            return (name, url.path)
        }
        // Broad "related app" check: same vendor prefix or component-prefix.
        // Any hit means this data may belong to an installed app -> never orphan.
        let relatedApps = { (bid: String) -> [CatalogApp] in
            let parts = bid.lowercased().split(separator: ".").map(String.init)
            guard parts.count >= 2 else { return [] }
            let vendor = parts[0] + "." + parts[1]
            return catalog.filter { app in
                let ap = app.bundleID.lowercased().split(separator: ".").map(String.init)
                guard ap.count >= 2 else { return false }
                if ap[0] + "." + ap[1] == vendor { return true }
                let a = app.bundleID.lowercased(), b = bid.lowercased()
                return a.hasPrefix(b + ".") || b.hasPrefix(a + ".")
            }
        }
        // Orphan verdict for an identified-but-not-installed bundle ID.
        // provenID: identity proven by container name/metadata/marker.
        let orphanVerdict = { (bid: String, provenID: Bool)
            -> (orphan: Bool, suspected: Bool, related: CatalogApp?) in
            if system { return (false, false, nil) }
            let rel = relatedApps(bid)
            if let first = rel.first {
                // Same-vendor app installed (e.g. APTV com.kimen.aptvpro for
                // group.com.kimen.aptv): pair guessed, never orphan.
                return (false, false, rel.count == 1 ? first : nil)
            }
            if !self.spotlightApp(bundleID: bid, cache: spotlight).isEmpty { return (false, false, nil) }
            // A leftover Preferences plist only proves something once
            // wrote prefs under this ID (helper/extension/shared suite
            // included): suspected orphan, never confirmed.
            // Cache/log folders alone never prove an app is gone
            // (CLI tools and helpers leave them too): suspected only.
            let proven = provenID && !["Caches", "Logs", "WebKit", "HTTPStorages", "SavedState"].contains(kind)
            return proven ? (true, false, nil) : (false, true, nil)
        }

        // CLI tool still installed under this name? Then its AppSupport
        // folder is in use -- never an orphan.
        let cliExists = { (name: String) -> Bool in
            let n = name.lowercased()
            guard !n.isEmpty else { return false }
            return ["/opt/homebrew/bin", "/usr/local/bin",
                    "\(NSHomeDirectory())/.local/bin"]
                .contains { FS.exists("\($0)/\(n)") }
        }
        // Installed app with exactly this (normalized) name?
        let catalogByName = { (name: String) -> CatalogApp? in
            let n = self.normalize(name)
            // 2-char names allowed when CJK (微信/夸克/米家…); unique
            // hit required below either way.
            let cjk = n.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            guard n.count >= 3 || (n.count >= 2 && cjk) else { return nil }
            let hits = catalog.filter {
                self.normalize($0.name) == n
                    || self.normalize(($0.path as NSString).lastPathComponent
                        .replacingOccurrences(of: ".app", with: "")) == n
            }
            return hits.count == 1 ? hits.first : nil
        }

        // 0) MIGRATED data: identify by record + symlink target + Bundle ID,
        // independent of whether the app is currently installed.
        if let target = FS.linkTarget(path) {
            if let marker = FS.readMarker(target: target, kind: "数据"),
               !marker.bundleID.isEmpty {
                let app = installedByID(marker.bundleID)
                var appPath = app?.path ?? lsApp(marker.bundleID)?.path ?? ""
                let sourceOK = marker.sourcePath == path
                let conf = (sourceOK && marker.confidence == "confirmed")
                    ? "confirmed" : "guessed"
                var orphan = false, suspected = false
                var name = app?.name ?? marker.appName
                if appPath.isEmpty {
                    let v = orphanVerdict(marker.bundleID, conf == "confirmed")
                    orphan = v.orphan; suspected = v.suspected
                    if let rel = v.related { name = rel.name; appPath = rel.path }
                }
                return (name, marker.bundleID, appPath, system, conf,
                        sourceOK ? "记号文件核对一致"
                                 : "记号文件原路径不一致，需人工确认",
                        orphan, suspected)
            }
            let record = records.first { $0.kind == "数据" && $0.sourcePath == path }
            if let record, record.targetPath == target, !record.bundleID.isEmpty {
                let app = installedByID(record.bundleID)
                var appPath = app?.path ?? lsApp(record.bundleID)?.path ?? ""
                var displayName = app?.name
                    ?? (record.name == record.bundleID ? nil : record.name)
                    ?? lsApp(record.bundleID)?.name
                    ?? record.name
                let exactID = stripped.lowercased() == record.bundleID.lowercased()
                let conf = (record.confidence == "confirmed" || exactID)
                    ? "confirmed" : "guessed"
                var orphan = false, suspected = false
                if appPath.isEmpty {
                    let v = orphanVerdict(record.bundleID, conf == "confirmed")
                    orphan = v.orphan; suspected = v.suspected
                    if let rel = v.related { displayName = rel.name; appPath = rel.path }
                }
                return (displayName, record.bundleID, appPath, system, conf,
                        conf == "confirmed"
                            ? "迁移记录+链接目标+Bundle ID 核对一致"
                            : "迁移记录+链接目标核对（原配对为推测）",
                        orphan, suspected)
            }
            if record != nil {
                return (record!.name, record!.bundleID, "", system, "guessed",
                        "迁移记录与链接目标不一致，需人工确认", false, false)
            }
            if let extDataFolder = extDataFolders.first(where: { target.hasPrefix($0 + "/") }) {
                let rel = String(target.dropFirst(extDataFolder.count + 1))
                let parts = rel.split(separator: "/").map(String.init)
                if parts.count >= 2 {
                    let appFolder = parts[0]
                    var base = parts[1]
                    for k in ["Containers-", "GroupContainers-", "AppSupport-", "Caches-", "Logs-", "WebKit-", "HTTPStorages-", "SavedState-"]
                    where base.hasPrefix(k) { base = String(base.dropFirst(k.count)) }
                    var baseClean = base
                    if baseClean.hasSuffix(".savedState") {
                        baseClean = String(baseClean.dropLast(".savedState".count))
                    }
                    if baseClean.hasSuffix(".binarycookies") {
                        baseClean = String(baseClean.dropLast(".binarycookies".count))
                    }
                    let baseID = stripPrefixes(baseClean)
                    if baseID.contains("."), let app = installedByID(baseID) {
                        return (app.name, app.bundleID, app.path, system, "confirmed",
                                "链接目标结构+Bundle ID 精确匹配", false, false)
                    }
                    if baseID.contains(".") {
                        var appPath = lsApp(baseID)?.path ?? ""
                        var orphan = false, suspected = false
                        var name = appFolder
                        if appPath.isEmpty {
                            let v = orphanVerdict(baseID, false)
                            orphan = v.orphan; suspected = v.suspected
                            if let rel = v.related { name = rel.name; appPath = rel.path }
                        }
                        return (name, baseID, appPath, system,
                                appPath.isEmpty ? "guessed" : "confirmed",
                                appPath.isEmpty
                                    ? "链接目标结构识别，未找到已安装应用（疑似孤儿）"
                                    : "链接目标结构+Bundle ID 精确匹配",
                                orphan, suspected)
                    }
                    return (appFolder, "", "", system, "guessed",
                            "链接目标结构识别（无 Bundle ID）", false, false)
                }
            }
        }

        // 1) CONFIRMED: exact Bundle ID match with an installed app.
        if stripped.contains("."), let app = installedByID(stripped) {
            return (app.name, app.bundleID, app.path,
                    system && app.bundleID.lowercased().hasPrefix("com.apple."),
                    "confirmed",
                    fromMetadata ? "容器元数据 Bundle ID 精确匹配" : "Bundle ID 精确匹配",
                    false, false)
        }
        if stripped.contains("."), let found = lsApp(stripped) {
            return (found.name, stripped, found.path,
                    system && stripped.lowercased().hasPrefix("com.apple."),
                    "confirmed", "Bundle ID 精确匹配（LaunchServices）", false, false)
        }
        if stripped.contains(".") {
            let spot = system ? "" : spotlightApp(bundleID: stripped, cache: spotlight)
            if !spot.isEmpty {
                return ((spot as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""),
                        stripped, spot,
                        system && stripped.lowercased().hasPrefix("com.apple."),
                        "confirmed", "Bundle ID 精确匹配（Spotlight）", false, false)
            }
        }

        // Candidate IDs dropping trailing components (extension/widget IDs).
        var candidates: [String] = []
        var cur = stripped
        while cur.contains(".") {
            guard let dot = cur.lastIndex(of: ".") else { break }
            cur = String(cur[..<dot])
            if cur.contains(".") { candidates.append(cur) }
        }

        // 2) GUESSED: prefix / extension ID of an installed app.
        for cand in candidates {
            if let app = installedByID(cand) {
                return (app.name, app.bundleID, app.path,
                        system && app.bundleID.lowercased().hasPrefix("com.apple."),
                        "guessed", "Bundle ID 前缀匹配（扩展/组件，推测）", false, false)
            }
        }
        let prefixMatches = catalog.filter {
            !$0.bundleID.isEmpty && stripped.lowercased().hasPrefix($0.bundleID.lowercased() + ".")
        }.sorted { $0.bundleID.count > $1.bundleID.count }
        if let app = prefixMatches.first {
            return (app.name, app.bundleID, app.path,
                    system && app.bundleID.lowercased().hasPrefix("com.apple."),
                    "guessed", "Bundle ID 前缀匹配（扩展/组件，推测）", false, false)
        }
        for cand in candidates {
            if let found = lsApp(cand) {
                return (found.name, cand, found.path,
                        system && cand.lowercased().hasPrefix("com.apple."),
                        "guessed", "Bundle ID 前缀匹配（推测）", false, false)
            }
        }
        // 2c) Placeholder-bundle identification: exact Bundle ID found
        // only in an App Store placeholder bundle (real localized name,
        // Chinese first) and nowhere installed -> the body is gone.
        // Identity is proven by container/metadata or a reverse-DNS
        // folder name; orphanVerdict still vetoes same-vendor apps.
        if stripped.contains("."), !system,
           let realName = self.placeholderName(bundleID: stripped) {
            let lower = stripped.lowercased()
            let parts = lower.split(separator: ".").map(String.init)
            let reverseDNS = parts.count >= 3
                && ["com","io","org","net","eu","app","dev","co","me","tv"]
                    .contains(parts.first ?? "")
            let proven = fromMetadata || kind == "Containers"
                || (reverseDNS && !cliExists(parts.last ?? ""))
            let v = orphanVerdict(stripped, proven)
            if let rel = v.related {
                return (rel.name, rel.bundleID, rel.path, system, "guessed",
                        "同厂商已安装应用（推测，非孤儿）", false, false)
            }
            return (realName, stripped, "", system,
                    proven ? "confirmed" : "guessed",
                    v.orphan
                        ? "占位包元数据识别真实应用名（\(stripped)），全盘查无本体，孤儿数据·本体已删"
                        : "占位包元数据识别真实应用名（\(stripped)），未找到本体（疑似孤儿）",
                    v.orphan, v.suspected)
        }

        // 3) Known vendor mapping. Confirmed orphan only when the folder is a
        // sandbox container proving the ID; otherwise suspected.
        let hay = (entry + " " + rawID).lowercased()
        // Longest needle wins: com.openai.sky (ChatGPT) must not be
        // shadowed by the shorter com.openai entry earlier in the table.
        for known in Self.knownApps.filter({ hay.contains($0.needle) })
            .sorted(by: { $0.needle.count > $1.needle.count }) {
            var appPath = ""
            if !known.bundleID.isEmpty {
                appPath = installedByID(known.bundleID)?.path ?? lsApp(known.bundleID)?.path ?? ""
            }
            if !appPath.isEmpty {
                return (known.name, known.bundleID.isEmpty ? stripped : known.bundleID,
                        appPath, system, "guessed", "已知应用映射（推测）", false, false)
            }
            // Same-name installed app under a different Bundle ID: pair
            // guessed, never orphan.
            if let byName = catalogByName(known.name) ?? catalogByName(entry) {
                return (byName.name, byName.bundleID, byName.path, system,
                        "guessed", "同名已安装应用（推测，非孤儿）", false, false)
            }
            let bid = known.bundleID.isEmpty ? stripped : known.bundleID
            // Strong identity proof -> confirmed orphan when nothing related
            // exists anywhere (orphanVerdict checks same-vendor apps +
            // Spotlight; exact/LS checks already ran above):
            //  - sandbox container folder name is the Bundle ID, or
            //  - AppSupport/Group folder name IS a reverse-DNS Bundle ID
            //    matching the known mapping, or
            //  - named folder exactly matching a known app (Ollama/picgo/
            //    Codex/UURemote) with no same-name app and no CLI tool.
            let lower = stripped.lowercased()
            let reverseDNS = lower.split(separator: ".").count >= 3
                && ["com","io","org","net","eu","app","dev","co","me","tv"]
                    .contains(String(lower.split(separator: ".").first ?? ""))
            let idParts = lower.split(separator: ".").map(String.init)
            let strongNeedle = lower == known.needle
                || lower.hasPrefix(known.needle + ".")
                || (lower.hasPrefix(known.needle)
                    && lower.dropFirst(known.needle.count).first?.isNumber == true)
                || (!known.needle.contains(".")
                    && idParts.contains { $0 == known.needle || $0.hasPrefix(known.needle) })
                || self.normalize(entry) == self.normalize(known.name)
                || self.normalize(entry) == self.normalize(known.needle)
                || (self.normalize(known.needle).count >= 5
                    && self.normalize(entry).hasPrefix(self.normalize(known.needle)))
            let cliInUse = cliExists(entry) || cliExists(known.name)
                || cliExists(String(lower.split(separator: ".").last ?? ""))
            // Sandbox container folder name/metadata IS the Bundle ID:
            // proven identity regardless of mapping strength.
            let proven = !cliInUse && (kind == "Containers"
                ? stripped.contains(".")
                : (strongNeedle && (reverseDNS || !stripped.contains("."))))
            let v = orphanVerdict(bid, proven)
            if let rel = v.related {
                return (rel.name, rel.bundleID, rel.path, system, "guessed",
                        "同厂商已安装应用（推测，非孤儿）", false, false)
            }
            return (self.placeholderName(bundleID: bid) ?? known.name,
                    bid, "", system, "guessed",
                    v.orphan ? "Bundle ID/已知应用确证，全盘查无此应用（孤儿）"
                             : "已知应用映射，未找到已安装应用（疑似孤儿）",
                    v.orphan, v.suspected)
        }

        // 2b) Same-vendor installed app (core segment differs, e.g.
        // group.com.kimen.aptv vs APTV com.kimen.aptvpro): guessed pairing,
        // NEVER orphan. This is the APTV fix.
        if stripped.contains("."), !system {
            let rel = relatedApps(stripped)
            if rel.count == 1, let app = rel.first {
                return (app.name, app.bundleID, app.path,
                        system && app.bundleID.lowercased().hasPrefix("com.apple."),
                        "guessed",
                        "同厂商 Bundle ID 前缀匹配（\(stripped)，推测，非孤儿）",
                        false, false)
            }
            if rel.count > 1 {
                // Several same-vendor apps: cannot pair, but also cannot
                // call it orphan -- it may belong to one of them.
                let parts = stripped.split(separator: ".").map(String.init)
                let pretty = parts.last ?? stripped
                return (pretty.prefix(1).uppercased() + pretty.dropFirst(),
                        stripped, "", system, "guessed",
                        "同厂商有 \(rel.count) 个已安装应用，无法确证配对（非孤儿）",
                        false, false)
            }
        }

        // 4) GUESSED: app-name match (Application Support folders).
        let entryNorm = normalize(entry)
        let entryCJK = entryNorm.unicodeScalars.contains {
            $0.value >= 0x4E00 && $0.value <= 0x9FFF
        }
        if entryNorm.count >= 3 || (entryNorm.count >= 2 && entryCJK) {
            let fuzzy = catalog.filter {
                let names = [normalize($0.name),
                             normalize(($0.path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""))]
                return names.contains { $0.count >= 2 && entryNorm == $0 }
            }
            if fuzzy.count == 1, let app = fuzzy.first {
                return (app.name, app.bundleID, app.path, system,
                        "guessed", "文件夹名与应用名相同（推测）", false, false)
            }
        }

        // 5) Reverse-DNS folder, no related app anywhere. A folder named
        // exactly like a Bundle ID (Containers, Group Containers or
        // Application Support alike) proves whose data it is; with no
        // related app in catalog/LaunchServices/Spotlight and no CLI tool
        // of that name, it is a confirmed orphan. Short/odd IDs stay suspected.
        if stripped.contains("."), !system {
            let lower = stripped.lowercased()
            let parts0 = lower.split(separator: ".").map(String.init)
            let reverseDNS = parts0.count >= 3
                && ["com","io","org","net","eu","app","dev","co","me","tv"].contains(parts0.first ?? "")
            let proven = kind == "Containers"
                || (reverseDNS && !cliExists(parts0.last ?? ""))
            let v = orphanVerdict(stripped, proven)
            if let rel = v.related {
                return (rel.name, rel.bundleID, rel.path, system, "guessed",
                        "同厂商已安装应用（推测，非孤儿）", false, false)
            }
            let parts = stripped.split(separator: ".").map(String.init)
            let skip: Set<String> = ["com", "io", "eu", "org", "net", "app", "dev", "group", "apple"]
            let meaningful = parts.filter { !skip.contains($0.lowercased()) }
            if let last = meaningful.last, last.count >= 2 {
                let pretty = last.replacingOccurrences(
                    of: "(?<=[a-z])(?=[A-Z])", with: " ", options: .regularExpression)
                return (self.placeholderName(bundleID: stripped)
                            ?? (pretty.prefix(1).uppercased() + pretty.dropFirst()),
                        stripped, "",
                        system, "guessed",
                        v.orphan ? "Bundle ID 确证，全盘查无此应用（孤儿）"
                                 : "Bundle ID 识别，未找到已安装应用（疑似孤儿）",
                        v.orphan, v.suspected)
            }
        }
        if kind == "AppSupport", !system {
            // Named folder: could belong to a CLI tool still installed.
            let cliDirs = ["/opt/homebrew/bin", "/usr/local/bin",
                           "\(NSHomeDirectory())/.local/bin"]
            if cliDirs.contains(where: { FS.exists("\($0)/\(entry.lowercased())") }) {
                return (entry, "", "", system, "guessed",
                        "同名命令行工具仍在（非孤儿）", false, false)
            }
            // Electron/Chromium or Tauri app-data signature inside the folder
            // proves a GUI app owned it (CLI tools do not create these).
            // With no same-name app (checked above) and no CLI, it is a
            // confirmed orphan. Plain folders without signature stay suspected.
            let kids = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            let electron = kids.contains("Code Cache") && kids.contains("GPUCache")
            let tauri = kids.contains("window.json")
                && kids.contains(where: { $0.hasSuffix(".db") })
            if electron || tauri {
                // Signature alone does not prove the owner is gone
                // (renamed app, different folder name): suspected only.
                return (entry, "", "", system, "guessed",
                        "GUI 应用数据特征（\(electron ? "Electron" : "Tauri")），全盘查无同名应用/命令行工具（疑似孤儿）",
                        false, true)
            }
            return (entry, "", "", system, "guessed",
                    "未找到同名已安装应用（疑似孤儿）", false, true)
        }
        // System data: Chinese name from mapping table (prefix match), else
        // derive a readable name from the last ID component. Never "未知"
        // for com.apple.* / known system folders.
        if system {
            let key = stripped.lowercased()
            var hit = Self.systemNames[key] ?? Self.systemNames[entry.lowercased()]
            if hit == nil {
                // Longest-prefix match, e.g. com.apple.wallpaper.agent -> 壁纸
                var best = ""
                for (k, v) in Self.systemNames where key.hasPrefix(k + ".") || key == k {
                    if k.count > best.count { best = k; hit = v }
                }
            }
            if let hit {
                let iconPath = hit.1.isEmpty ? "" : (lsApp(hit.1)?.path ?? "")
                return (hit.0, stripped.contains(".") ? stripped : hit.1, iconPath,
                        true, "guessed", "系统数据识别", false, false)
            }
            let parts = stripped.split(separator: ".").map(String.init)
            let last = parts.last ?? entry
            let pretty = last.replacingOccurrences(
                of: "(?<=[a-z])(?=[A-Z])", with: " ", options: .regularExpression)
            return ("系统 · " + pretty.prefix(1).uppercased() + pretty.dropFirst(),
                    stripped.contains(".") ? stripped : "", "",
                    true, "guessed", "系统数据（按 Bundle ID 识别）", false, false)
        }
        return ("未知", stripped.contains(".") ? stripped : "", "", system,
                "unknown", "无法识别", false, false)
    }


    /// Orphan refinement with last-modified evidence (2026-12-20):
    /// - True last-modified = newest file/dir inside, not just the
    ///   top folder mtime (a folder can look old while files inside
    ///   changed yesterday, and vice versa).
    /// - Recently changed (<= 7 days) suspected orphans are downgraded
    ///   to unknown/in-use: something may still be writing there, so
    ///   never call it an orphan. Confirmed orphans changed that
    ///   recently drop to suspected for the same reason -- confirmed
    ///   must stay safe to delete blind.
    /// - Long-unchanged is shown as supporting evidence only; age
    ///   alone never upgrades anything.
    /// - Suspected items upgrade to confirmed only on corroboration:
    ///   a confirmed-orphan sibling of the same program (exact Bundle
    ///   ID or same program name), or two-plus kinds of the same
    ///   program where a Bundle-ID folder ends in the program name
    ///   (e.g. AppSupport/hgplayer + WebKit/com.wails.hgplayer).
    nonisolated private func refineOrphans(_ items: inout [DataItem]) {
        let now = Date().timeIntervalSince1970
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        func latestMtime(_ path: String) -> Double {
            var best = ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let keys: [URLResourceKey] = [.contentModificationDateKey, .isSymbolicLinkKey, .isDirectoryKey]
            guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: path),
                    includingPropertiesForKeys: keys) else { return best }
            var seen = 0
            for case let f as URL in en {
                seen += 1
                if seen > 40000 { break }
                guard let v = try? f.resourceValues(forKeys: Set(keys)) else { continue }
                if v.isSymbolicLink == true {
                    if v.isDirectory == true { en.skipDescendants() }
                    continue
                }
                // Volatile areas: tmp/cache/log churn (system or our
                // own cleanup) is not evidence the app still lives.
                let comps = f.pathComponents
                if v.isDirectory == true,
                   comps.last == "tmp" || comps.last == "Caches"
                    || comps.last == "Logs" {
                    en.skipDescendants()
                    continue
                }
                if f.lastPathComponent == ".DS_Store" { continue }
                if let d = v.contentModificationDate {
                    best = max(best, d.timeIntervalSince1970)
                }
            }
            return best
        }
        for i in items.indices where (items[i].isOrphan || items[i].isSuspectedOrphan)
            && !items[i].migrated && !items[i].isSystem {
            items[i].mtime = max(items[i].mtime, latestMtime(items[i].path))
        }
        func ageDays(_ d: DataItem) -> Double {
            d.mtime > 0 ? (now - d.mtime) / 86400 : 9999
        }
        func dateText(_ d: DataItem) -> String {
            d.mtime > 0 ? df.string(from: Date(timeIntervalSince1970: d.mtime)) : "未知"
        }
        // Recent activity: downgrade, never orphan.
        for i in items.indices where !items[i].migrated && !items[i].isSystem
            && ageDays(items[i]) <= 7 {
            if items[i].isOrphan {
                items[i].isOrphan = false
                items[i].isSuspectedOrphan = true
                items[i].matchReason += "；身份确证但近7天内有变动（最后变动 \(dateText(items[i]))），可能仍有组件在用，降疑似孤儿"
            } else if items[i].isSuspectedOrphan {
                items[i].isSuspectedOrphan = false
                items[i].confidence = "unknown"
                items[i].matchReason += "；近7天内有变动（最后变动 \(dateText(items[i]))），可能在用，降级不明不判孤儿"
            }
        }
        // Corroboration upgrades (age > 7 already enforced above).
        let generic: Set<String> = ["腾讯", "未知", "系统", "google", "microsoft", "apple"]
        let confirmed = items.filter { $0.isOrphan && !$0.migrated && !$0.isSystem }
        let confirmedBIDs = Set(confirmed.map { $0.bundleID.lowercased() }.filter { $0.contains(".") })
        let confirmedNames = Set(confirmed.map { normalize($0.appName) }
            .filter { $0.count >= 3 && !generic.contains($0) })
        var byName: [String: [Int]] = [:]
        for i in items.indices where items[i].isSuspectedOrphan
            && !items[i].migrated && !items[i].isSystem && items[i].appPath.isEmpty {
            byName[normalize(items[i].appName), default: []].append(i)
        }
        var crossKind: Set<Int> = []
        for (name, idxs0) in byName where idxs0.count >= 2 && name.count >= 3
            && !generic.contains(name) {
            // Recently-active items never corroborate an upgrade.
            let idxs = idxs0.filter { ageDays(items[$0]) > 7 }
            guard idxs.count >= 2 else { continue }
            let kinds = Set(idxs.map { items[$0].kind })
            let bidCorroborates = idxs.contains { i in
                let bid = items[i].bundleID.lowercased()
                guard bid.contains(".") else { return false }
                return normalize(bid.split(separator: ".").last.map(String.init) ?? "") == name
            }
            if kinds.count >= 2 && bidCorroborates { crossKind.formUnion(idxs) }
        }
        for i in items.indices where items[i].isSuspectedOrphan
            && !items[i].migrated && !items[i].isSystem && items[i].appPath.isEmpty
            && ageDays(items[i]) > 7 {
            let bidHit = items[i].bundleID.contains(".")
                && confirmedBIDs.contains(items[i].bundleID.lowercased())
            let nameHit = confirmedNames.contains(normalize(items[i].appName))
            if bidHit || nameHit || crossKind.contains(i) {
                items[i].isOrphan = true
                items[i].isSuspectedOrphan = false
                items[i].matchReason += (bidHit || nameHit)
                    ? "；同程序已有应用残留数据项互证，升级应用残留数据"
                    : "；同程序多类数据互证（Bundle ID 与文件夹名一致），升级应用残留数据"
            }
        }
        // Last-modified evidence on every remaining orphan/suspected.
        for i in items.indices where (items[i].isOrphan || items[i].isSuspectedOrphan)
            && !items[i].migrated && !items[i].isSystem && items[i].mtime > 0 {
            let days = Int(ageDays(items[i]))
            items[i].matchReason += days >= 30
                ? "；最后变动 \(dateText(items[i]))（\(days)天未变动，长期未变动）"
                : "；最后变动 \(dateText(items[i]))（\(days)天未变动）"
        }
    }

    nonisolated private func computeDataItems(catalog: [CatalogApp],
                                              records: [MigrationRecord],
                                              extDataFolders: [String]) -> [DataItem] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        let spotlight = SpotlightCache()
        var items: [DataItem] = []
        let dirs: [(String, String)] = [
            ("Containers", "\(home)/Library/Containers"),
            ("GroupContainers", "\(home)/Library/Group Containers"),
            ("AppSupport", "\(home)/Library/Application Support"),
            ("Caches", "\(home)/Library/Caches"),
            ("Logs", "\(home)/Library/Logs"),
            ("WebKit", "\(home)/Library/WebKit"),
            ("HTTPStorages", "\(home)/Library/HTTPStorages"),
            ("SavedState", "\(home)/Library/Saved Application State"),
        ]
        for (kind, dir) in dirs {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                if e == "Papack" || e == "com.ssstingg.appmover" || e.hasPrefix(".") || e == "(null)" { continue }
                // ~/Library/WebKit/Databases is shared WebKit storage,
                // not one app's folder: never pair or move it.
                if kind == "WebKit" && e == "Databases" { continue }
                let path = "\(dir)/\(e)"
                var isDir: ObjCBool = false
                // HTTPStorages also holds <bundleID>.binarycookies
                // FILES; those move with the group like folders.
                guard fm.fileExists(atPath: path, isDirectory: &isDir),
                      isDir.boolValue || FS.isSymlink(path)
                        || (kind == "HTTPStorages" && e.hasSuffix(".binarycookies"))
                else { continue }
                let r = resolveData(entry: e, kind: kind, path: path, catalog: catalog,
                                    records: records, extDataFolders: extDataFolders,
                                    spotlight: spotlight)
                // Container record fallback: a partial restore may
                // have copied every child link back already, leaving
                // no live link to detect, while the record + external
                // copy remain. Still list as migrated so the user can
                // retry and finish (record is removed on success).
                let migTarget = (kind == "Containers" || kind == "GroupContainers")
                    ? (FS.containerMigratedTarget(kind: kind, path: path)
                       ?? records.first(where: {
                           $0.kind == "数据" && $0.sourcePath == path
                               && $0.targetPath.hasPrefix("/Volumes/")
                               && FS.exists($0.targetPath)
                       })?.targetPath)
                    : FS.linkTarget(path)
                let mig = migTarget != nil
                let attrs = try? fm.attributesOfItem(atPath: mig ? (migTarget ?? path) : path)
                let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let advice = Self.dataAdvice(kind: kind, name: e,
                                             path: mig ? (migTarget ?? path) : path,
                                             appName: r.name, bundleID: r.bundleID)
                items.append(DataItem(name: e, path: path, kind: kind, appName: r.name,
                                      bundleID: r.bundleID, migrated: mig,
                                      linkTarget: mig ? (migTarget ?? "") : "",
                                      appPath: r.appPath, isSystem: r.isSystem, mtime: mtime,
                                      confidence: r.confidence, matchReason: r.reason,
                                      isOrphan: r.isOrphan,
                                      isSuspectedOrphan: r.isSuspectedOrphan,
                                      adviceLevel: advice.0, adviceText: advice.1))
            }
        }
        refineOrphans(&items)
        return items
    }

    /// 迁回本机前空间预检（应用/数据都一样）：先算清总大小、本机
    /// 剩余够不够，不够直接提示清理空间、一个都不动，绝不迁一半失败。
    /// 返回 nil = 够；否则返回提示文案。off-main 调用（要算大小）。
    nonisolated func internalSpaceShortfall(need: Int64, what: String) -> String? {
        guard need > 0 else { return nil }
        let free = FS.freeSpace(at: NSHomeDirectory())
        guard free > 0, need > free else { return nil }
        return "本地空间不够：\(what)迁回需 \(FS.fmtSize(need))，本机只剩 \(FS.fmtSize(free))。请清理空间后再选择迁回，一个都没动。"
    }

    func migrateSelectedData() {
        // Whole program group: 数据/缓存/日志/网页缓存/网站存储/窗口状态 together, never single.
        let targets = expandedDataTargets(selected: selectedData, migrated: false)
        guard !targets.isEmpty else { return }
        if targets.contains(where: { FS.isInContainers($0.path) }),
           !FS.hasFullDiskAccess() {
            addLog("容器数据迁移需要完全磁盘访问，已弹窗说明授权步骤，未动任何数据。")
            updateNotice = FS.fullDiskAccessNotice(action: "数据迁移")
            FS.openFullDiskAccessSettings()
            return
        }
        guard claimManualOperation() else { return }
        guard extDataFolder.hasPrefix("/Volumes/") else {
            addLog("✗ 外置数据文件夹不在外置盘上（\(extDataFolder)），拒绝迁移。先改回 /Volumes/… 形式。")
            return
        }
        busy = true
        let extData = extDataFolder
        let keepMarker = leaveMarker
        // 合盘 rule, other direction: if the app already lives on
        // another disk, its data goes to THAT disk, not the active
        // one — data migration must not create a split either.
        var destFolders: [String: String] = [:]
        for d in targets {
            var dest = extData
            if let appRec = records.first(where: {
                    $0.kind == "应用"
                        && ((!d.bundleID.isEmpty && !$0.bundleID.isEmpty
                             && $0.bundleID.lowercased()
                                 == d.bundleID.lowercased())
                            || (d.bundleID.isEmpty && $0.name == d.appName))
                }),
               let profile = diskProfiles.first(where: {
                   appRec.targetPath.hasPrefix($0.appFolder + "/")
               }) {
                dest = profile.dataFolder
                if dest != extData {
                    addLog("✓ \(d.appName) 应用已在「\(profile.name)」，数据跟应用合盘迁到 \(dest)，不迁到当前盘分盘。")
                }
            }
            destFolders[d.path] = dest
        }
        addLog("开始单独迁移 \(targets.count) 个文件夹（数据/缓存/日志/网页缓存/网站存储/窗口状态整组）→ 外置盘「\(activeProfile?.name ?? "")」\(extData)（应用不动；应用已在别的盘的数据跟应用合盘）")
        Task.detached(priority: .userInitiated) {
            let running = await MainActor.run { self.runningBundleIDs() }
            // Preflight whole group: any item unfit = nothing moves.
            let tx = await self.txCapture()
            var preflight: String? = nil
            var needByFolder: [String: Int64] = [:]
            for d in targets {
                let folder = destFolders[d.path] ?? extData
                needByFolder[folder, default: 0] += FS.allocatedSize(d.path)
                let dest = "\(folder)/\(FS.safeComponent(d.appName == "未知" ? d.name : d.appName))/\(d.kind)-\((d.path as NSString).lastPathComponent)"
                if !d.bundleID.isEmpty && running.contains(d.bundleID.lowercased()) {
                    preflight = "\(d.name) 对应应用正在运行"
                } else if FS.exists(dest) || FS.isSymlink(dest) {
                    preflight = "外置已有 \(dest)"
                } else if !FS.exists(d.path) {
                    preflight = "\(d.path) 不存在"
                }
            }
            if preflight == nil,
               needByFolder.keys.contains(where: {
                   !FS.volumeMounted(forPath: $0)
               }) {
                preflight = "外置盘没接上"
            }
            if preflight == nil {
                for (folder, need) in needByFolder {
                    let free = FS.freeSpace(at: folder)
                    if free > 0 && need > free {
                        preflight = "外置空间不足"
                    }
                }
            }
            if let preflight {
                await MainActor.run {
                    self.busy = false
                    self.addLog("✗ 失败：\(preflight)，整组未动（任一项失败全部回滚）。")
                    self.updateNotice = "失败：\(preflight)\n整组未动，没有丢数据"
                        + (preflight.contains("正在运行") ? "\n关闭应用重试" : "")
                    self.refresh()
                }
                return
            }
            var done: [DataItem] = []
            var failed: String? = nil
            for d in targets {
                let ok = await self.migrateDataFolder(kind: d.kind, src: d.path,
                                                 appName: d.appName == "未知" ? d.name : d.appName,
                                                 bundleID: d.bundleID,
                                                 extData: destFolders[d.path] ?? extData,
                                                 confidence: d.confidence,
                                                 leaveMarker: keepMarker)
                if ok { done.append(d) } else { failed = d.name; break }
            }
            if let failed {
                let runningHint = targets.contains {
                    $0.name == failed && running.contains($0.bundleID.lowercased())
                } ? "\n关闭应用重试" : ""
                await MainActor.run { self.addLog("✗ \(failed) 迁移失败，整组回滚中…") }
                var rollbackOK = true
                for d in done.reversed() {
                    let dest = "\(destFolders[d.path] ?? extData)/\(FS.safeComponent(d.appName == "未知" ? d.name : d.appName))/\(d.kind)-\((d.path as NSString).lastPathComponent)"
                    if !(await self.restoreDataFolder(path: d.path, target: dest,
                                                      name: d.name, bundleID: d.bundleID,
                                                      appName: d.appName)) {
                        rollbackOK = false
                    }
                }
                await self.txRestore(tx)
                await MainActor.run {
                    self.busy = false
                    self.addLog(rollbackOK
                        ? "✗ 失败：整组已全部回滚到迁移前状态。"
                        : "✗ 失败：回滚未完全成功，两边副本都保留，见上方日志，未丢数据。")
                    self.updateNotice = (rollbackOK
                        ? "失败：\(failed) 迁移失败\n整组已全部回滚到迁移前状态"
                        : "失败：\(failed) 迁移失败，回滚未完全成功\n两边副本都保留，未丢数据")
                        + runningHint
                    self.refresh()
                }
                return
            }
            await MainActor.run { self.busy = false; self.addLog("✓ 成功：数据迁移结束。"); self.refresh() }
        }
    }

    func restoreSelectedData() {
        // Whole program group: 数据/缓存/日志/网页缓存/网站存储/窗口状态 together, never single.
        let targets = expandedDataTargets(
            selected: selectedMigratedData.union(selectedData), migrated: true)
        guard !targets.isEmpty else { return }
        // First click on container data restore without FDA: explain
        // and guide up front instead of failing after the attempt.
        if targets.contains(where: { FS.isInContainers($0.path) }),
           !FS.hasFullDiskAccess() {
            addLog("容器数据迁回需要完全磁盘访问，已弹窗说明授权步骤，未动任何数据。")
            updateNotice = FS.fullDiskAccessNotice(action: "数据迁回")
            FS.openFullDiskAccessSettings()
            return
        }
        guard claimManualOperation() else { return }
        busy = true
        addLog("开始迁回 \(targets.count) 个文件夹（数据/缓存/日志/网页缓存/网站存储/窗口状态整组）到本机（应用不动）…")
        Task.detached(priority: .userInitiated) {
            // Space preflight FIRST: insufficient = move nothing.
            let need = targets.reduce(Int64(0)) { $0 + FS.allocatedSize($1.linkTarget) }
            if let short = self.internalSpaceShortfall(need: need, what: "数据") {
                await MainActor.run {
                    self.busy = false
                    self.addLog("✗ \(short)")
                    self.updateNotice = short
                }
                return
            }
            // Preflight whole group + defer external cleanup until
            // commit: any item fails = all roll back.
            let running = await MainActor.run { self.runningBundleIDs() }
            var preflight: String? = nil
            for d in targets {
                if !d.bundleID.isEmpty && running.contains(d.bundleID.lowercased()) {
                    preflight = "\(d.name) 对应应用正在运行"
                } else if !FS.exists(d.linkTarget) {
                    preflight = "\(d.name) 外置数据不存在"
                }
            }
            if let preflight {
                await MainActor.run {
                    self.busy = false
                    self.addLog("✗ 失败：\(preflight)，整组未动（任一项失败全部回滚）。")
                    self.updateNotice = "失败：\(preflight)\n整组未动，没有丢数据"
                        + (preflight.contains("正在运行") ? "\n关闭应用重试" : "")
                    self.refresh()
                }
                return
            }
            let tx = await self.txCapture()
            var done: [DataItem] = []
            var failed: String? = nil
            var failedName: String? = nil
            for d in targets {
                let ok = await self.restoreDataFolder(path: d.path, target: d.linkTarget,
                                             name: d.name, bundleID: d.bundleID,
                                             appName: d.appName,
                                             deferCleanup: true)
                if ok { done.append(d) } else {
                    failed = d.name; failedName = d.name; break
                }
            }
            if failed == nil {
                // Commit: clean external copies. Cleanup failure is
                // a failure too: roll the whole group back (items
                // already cleaned are migrated back out).
                for d in done {
                    if !FS.removeExternalClean(target: d.linkTarget, kind: "数据")
                        && FS.exists(d.linkTarget) {
                        failed = d.name + " 外置清理"
                        failedName = d.name
                        break
                    }
                    FS.clearContainerRestoreJournal(d.path)
                }
            }
            if let failed {
                let runningHint = targets.contains {
                    $0.name == (failedName ?? failed)
                        && running.contains($0.bundleID.lowercased())
                } ? "\n关闭应用重试" : ""
                await MainActor.run { self.addLog("✗ \(failed) 迁回失败，整组回滚中…") }
                var rollbackOK = true
                for d in done.reversed() {
                    if FS.exists(d.linkTarget) {
                        if !self.rollbackRestoredData(path: d.path, target: d.linkTarget) {
                            rollbackOK = false
                        }
                    } else {
                        // External already cleaned at commit: migrate
                        // back out to the same layout.
                        let parent = (d.linkTarget as NSString).deletingLastPathComponent
                        let extData = (parent as NSString).deletingLastPathComponent
                        let appName = (parent as NSString).lastPathComponent
                        if !(await self.migrateDataFolder(kind: d.kind, src: d.path,
                                                          appName: appName,
                                                          bundleID: d.bundleID,
                                                          extData: extData,
                                                          confidence: d.confidence)) {
                            rollbackOK = false
                        }
                    }
                }
                await self.txRestore(tx)
                await MainActor.run {
                    self.busy = false
                    self.selectedMigratedData = []
                    self.addLog(rollbackOK
                        ? "✗ 失败：整组已全部回滚到迁回前状态。"
                        : "✗ 失败：回滚未完全成功，两边副本都保留，见上方日志，未丢数据。")
                    self.updateNotice = (rollbackOK
                        ? "失败：\(failed) 数据迁回失败\n整组已全部回滚到迁回前状态"
                        : "失败：\(failed) 数据迁回失败，回滚未完全成功\n两边副本都保留，未丢数据")
                        + runningHint
                    self.refresh()
                }
                return
            }
            let restoredPaths = done.map(\.path)
            await MainActor.run {
                self.busy = false
                self.selectedMigratedData = []
                for i in self.dataItems.indices
                where restoredPaths.contains(self.dataItems[i].path) {
                    self.dataItems[i].migrated = false
                    self.dataItems[i].linkTarget = ""
                }
                self.addLog("✓ 成功：数据迁回结束，外置清理干净。")
            }
        }
    }

    /// 合盘: data already migrated to ANOTHER disk follows its app
    /// to the app's disk (2026-12-20 ZCode: app on Disk, data left
    /// on NAS — a logic defect, never again). Copy old -> new,
    /// verify, swap the link (container: merge local children in,
    /// re-link children), update record + markers + app dataPairs.
    /// Old-copy cleanup is DEFERRED to the caller (commit point):
    /// until then rollbackRelocatedData can put everything back
    /// exactly. Any failure before the swap leaves the old disk
    /// copy live and untouched.
    @discardableResult
    nonisolated func relocateMigratedData(_ d: DataItem, appName: String,
                                          extData: String,
                                          running: Set<String>,
                                          leaveMarker: Bool = true) async -> Bool {
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        let old = d.linkTarget
        let base = (d.path as NSString).lastPathComponent
        let dest = "\(extData)/\(FS.safeComponent(appName))/\(d.kind)-\(base)"
        if old == dest { return true }
        guard d.migrated, !old.isEmpty, FS.exists(old) else {
            await log("  ✗ \(d.name) 数据合盘失败：原外置数据不存在（\(old)），未动。")
            return false
        }
        if !d.bundleID.isEmpty && running.contains(d.bundleID.lowercased()) {
            await log("  ✗ \(d.name) 数据合盘失败：应用正在运行，关闭应用重试，未动。")
            return false
        }
        guard FS.volumeMounted(forPath: extData),
              FS.volumeMounted(forPath: old) else {
            await log("  ✗ \(d.name) 数据合盘失败：有一块盘没接上（\(old) → \(dest)），未动。接上两块盘重试。")
            return false
        }
        if FS.exists(dest) || FS.isSymlink(dest) {
            await log("  ✗ \(d.name) 数据合盘失败：目标已有 \(dest)，不覆盖，未动。")
            return false
        }
        if FS.isInContainers(d.path) && !FS.hasFullDiskAccess() {
            await log("  ✗ \(d.name) 数据合盘失败：容器数据需要完全磁盘访问，未动。")
            await MainActor.run {
                self.updateNotice = FS.fullDiskAccessNotice(action: "数据合盘")
                FS.openFullDiskAccessSettings()
            }
            return false
        }
        let srcSize = FS.allocatedSize(old)
        let srcCount = FS.realFileCount(old)
        let free = FS.freeSpace(at: extData)
        if free > 0 && srcSize > free {
            await log("  ✗ \(d.name) 数据合盘失败：目标盘空间不足（需 \(FS.fmtSize(srcSize))，剩 \(FS.fmtSize(free))），未动。")
            return false
        }
        await log("  数据合盘：\(d.kind) \(old) → \(dest)（跟应用到同一块盘）…")
        try? FileManager.default.createDirectory(
            atPath: "\(extData)/\(appName)", withIntermediateDirectories: true)
        let (copied, copyMsg) = FS.dittoCopy(from: old, to: dest)
        guard copied, FS.realFileCount(dest) >= srcCount,
              srcSize == 0 || FS.allocatedSize(dest) >= srcSize * 9 / 10,
              FS.sampledContentMatches(old, dest) else {
            await log("  ✗ \(d.name) 数据合盘复制/验证失败: \(copyMsg)。原盘数据未动。")
            _ = FS.removeItem(dest)
            return false
        }
        // Marker at the new home BEFORE the swap: a marker failure
        // still aborts cleanly with the old copy live.
        if leaveMarker, !FS.writeMarker(target: dest, kind: "数据",
                bundleID: d.bundleID, appName: appName, sourcePath: d.path,
                confidence: d.confidence, dataScope: true) {
            await log("  ✗ \(d.name) 数据合盘记号写入失败，未动，原盘数据保留。")
            _ = FS.removeExternalClean(target: dest, kind: "数据")
            return false
        }
        var swapped = false
        if let ckind = FS.containerKind(forPath: d.path),
           !FS.isSymlink(d.path) {
            // Local real children (runtime files beside the links)
            // merge into the new copy first, then children re-link
            // to the new disk. Skeleton/Preferences stay local.
            swapped = FS.containerMergeLocalChildren(kind: ckind,
                                                     src: d.path, dest: dest)
                && FS.containerLinkChildren(kind: ckind, src: d.path,
                                            dest: dest)
                && (FS.containerMigratedTarget(kind: ckind, path: d.path) == dest
                    || FS.containerEmptySkeleton(kind: ckind, src: d.path,
                                                 dest: dest))
            if !swapped {
                // Put links back on the old copy; merged local
                // children are merged back into it too, nothing lost.
                _ = FS.mergeLocalIntoExternal(local: dest, ext: old)
                _ = FS.containerLinkChildren(kind: ckind, src: d.path,
                                             dest: old)
            }
        } else if FS.linkTarget(d.path) == old {
            _ = try? FileManager.default.removeItem(atPath: d.path)
            swapped = (try? FileManager.default.createSymbolicLink(
                atPath: d.path, withDestinationPath: dest)) != nil
                && FS.linkTarget(d.path) == dest
            if !swapped, !FS.exists(d.path), !FS.isSymlink(d.path) {
                _ = try? FileManager.default.createSymbolicLink(
                    atPath: d.path, withDestinationPath: old)
            }
        }
        guard swapped else {
            await log("  ✗ \(d.name) 数据合盘链接切换失败，原盘数据保留，未丢。")
            _ = FS.removeExternalClean(target: dest, kind: "数据")
            return false
        }
        await MainActor.run {
            self.addRecord(kind: "数据", name: appName, bundleID: d.bundleID,
                           source: d.path, target: dest, size: srcSize,
                           confidence: d.confidence,
                           leaveMarker: leaveMarker, dataScope: true)
            self.retargetAppDataPair(bundleID: d.bundleID, appName: appName,
                                     source: d.path, oldTarget: old,
                                     newTarget: dest)
        }
        await log("  ✓ 成功：数据 \(d.kind) 已合盘 → \(dest)（与应用同一块盘，原盘副本整组成功后清理）。")
        return true
    }

    /// Undo a 合盘 relocation (old copy still present, cleanup was
    /// deferred): merge anything new back into the old copy, point
    /// the link back, restore record/markers, remove the new copy.
    @discardableResult
    nonisolated func rollbackRelocatedData(_ d: DataItem, appName: String,
                                           extData: String,
                                           leaveMarker: Bool = true) async -> Bool {
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        let old = d.linkTarget
        let base = (d.path as NSString).lastPathComponent
        let dest = "\(extData)/\(FS.safeComponent(appName))/\(d.kind)-\(base)"
        guard FS.exists(old), FS.exists(dest) else { return false }
        var ok = FS.mergeLocalIntoExternal(local: dest, ext: old)
        if let ckind = FS.containerKind(forPath: d.path),
           !FS.isSymlink(d.path) {
            ok = FS.containerLinkChildren(kind: ckind, src: d.path,
                                          dest: old) && ok
                && (FS.containerMigratedTarget(kind: ckind, path: d.path) == old
                    || FS.containerEmptySkeleton(kind: ckind, src: d.path,
                                                 dest: old))
        } else {
            if FS.isSymlink(d.path) {
                _ = try? FileManager.default.removeItem(atPath: d.path)
            }
            ok = (try? FileManager.default.createSymbolicLink(
                atPath: d.path, withDestinationPath: old)) != nil
                && FS.linkTarget(d.path) == old && ok
        }
        guard ok else { return false }
        await MainActor.run {
            self.addRecord(kind: "数据", name: appName, bundleID: d.bundleID,
                           source: d.path, target: old,
                           size: FS.allocatedSize(old),
                           confidence: d.confidence,
                           leaveMarker: leaveMarker, dataScope: true)
            self.retargetAppDataPair(bundleID: d.bundleID, appName: appName,
                                     source: d.path, oldTarget: dest,
                                     newTarget: old)
        }
        if leaveMarker {
            _ = FS.writeMarker(target: old, kind: "数据",
                               bundleID: d.bundleID, appName: appName,
                               sourcePath: d.path,
                               confidence: d.confidence, dataScope: true)
        }
        // Rollback itself already succeeded (link/record/marker back
        // on the old copy): a leftover new copy is a warning, never
        // a rollback failure -- returning false here would make the
        // caller report state that no longer matches the disk.
        let cleaned = FS.removeExternalClean(target: dest, kind: "数据")
            || !FS.exists(dest)
        if !cleaned {
            await log("  ⚠ \(d.name) 合盘回滚已完成，但新盘副本清理不掉（\(dest)），活数据在原盘，可手动删新盘那份。")
        }
        return true
    }

    @discardableResult
    nonisolated func migrateDataFolder(kind: String, src: String, appName: String,
                                       bundleID: String, extData: String,
                                       confidence: String,
                                       leaveMarker: Bool = true) async -> Bool {
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        if FS.isSymlink(src) { await log("  数据 \(kind) \(src)：已是链接，跳过。"); return false }
        if (kind == "Containers" || kind == "GroupContainers"),
           FS.containerMigratedTarget(kind: kind, path: src) != nil {
            await log("  数据 \(kind) \(src)：已迁移（容器骨架+子项链接），跳过。"); return false
        }
        if FS.isInContainers(src), !FS.hasFullDiskAccess() {
            await log("✗ 失败：数据 \(kind) 迁移失败，容器数据需要完全磁盘访问：系统设置 → 隐私与安全性 → 完全磁盘访问，勾选 Papack 后再迁移。原件未动。")
            await MainActor.run {
                self.updateNotice = FS.fullDiskAccessNotice(action: "数据迁移")
                FS.openFullDiskAccessSettings()
            }
            return false
        }
        guard FS.volumeMounted(forPath: extData) else {
            await log("  数据 \(kind)：外置盘没接上（或已改名）：\(extData)。跳过，原件未动。")
            return false
        }
        let fm = FileManager.default
        let base = (src as NSString).lastPathComponent
        let dest = "\(extData)/\(FS.safeComponent(appName))/\(kind)-\(base)"
        if FS.exists(dest) || FS.isSymlink(dest) { await log("  数据 \(kind)：外置已有 \(dest)，跳过，原件未动。"); return false }
        do { try fm.createDirectory(atPath: "\(extData)/\(FS.safeComponent(appName))", withIntermediateDirectories: true) }
        catch { await log("  数据 \(kind)：建文件夹失败 \(error.localizedDescription)，跳过。"); return false }
        let srcSize = FS.allocatedSize(src)
        let srcCount = FS.realFileCount(src)
        let free = FS.freeSpace(at: extData)
        if free > 0 && srcSize > free {
            await log("  数据 \(kind)：外置空间不足（需 \(FS.fmtSize(srcSize))，剩 \(FS.fmtSize(free))），跳过，原件未动。")
            return false
        }
        let (ok, msg) = FS.dittoCopy(from: src, to: dest)
        // File count must match exactly: ditto exit 0 + 90% size can
        // still hide skipped files, and the original is replaced by
        // a link right after this check.
        guard ok, FS.realFileCount(dest) == srcCount,
              FS.allocatedSize(dest) >= srcSize * 9 / 10,
              FS.sampledContentMatches(src, dest) else {
            await log("  数据 \(kind)：复制/验证失败（文件数或大小对不上）\(msg)，原件未动。")
            _ = FS.removeItem(dest); return false
        }
        // Sandbox container: whole-folder symlink breaks app launch
        // (containermanagerd integrity). Keep skeleton local, link
        // only children of Documents/Application Support/Caches/Logs.
        let (lok, lmsg): (Bool, String) =
            (kind == "Containers" || kind == "GroupContainers")
            ? (FS.containerLinkChildren(kind: kind, src: src, dest: dest),
               "容器子项链接失败")
            : FS.replaceWithSymlink(path: src, target: dest)
        if lok {
            await MainActor.run {
                self.addRecord(kind: "数据", name: appName, bundleID: bundleID,
                               source: src, target: dest, size: srcSize,
                               confidence: confidence, leaveMarker: leaveMarker,
                               dataScope: true)
                self.updateAppDataScope(appName: appName, bundleID: bundleID,
                                        scope: true)
            }
            if leaveMarker, !FS.writeMarker(target: dest, kind: "数据", bundleID: bundleID,
                               appName: appName, sourcePath: src, confidence: confidence,
                               dataScope: true) {
                // Any item fails = whole operation rolls back,
                // marker included.
                await log("  ✗ 数据 \(kind) 记号文件写入失败，回滚这一项。")
                _ = await restoreDataFolder(path: src, target: dest,
                                            name: base, bundleID: bundleID,
                                            appName: appName)
                return false
            }
            await log("  ✓ 成功：数据 \(kind) 已迁到外置盘 → \(dest)")
            return true
        }
        // Link failed: roll this item back to pre-migrate state.
        // Container: partial child links merge back local, external
        // copy removed. Plain: local original intact -> external
        // copy removed; local gone -> recreate link (external copy
        // is then the live data, nothing lost).
        await log("  ✗ 数据 \(kind) 链接失败: \(lmsg)，回滚这一项。")
        if kind == "Containers" || kind == "GroupContainers" {
            _ = FS.containerRestoreChildren(kind: kind, src: src, dest: dest)
            FS.clearContainerRestoreJournal(src)
            _ = FS.removeExternalClean(target: dest, kind: "数据")
        } else if FS.exists(src) && !FS.isSymlink(src) {
            _ = FS.removeExternalClean(target: dest, kind: "数据")
        } else if FS.linkTarget(src) != dest {
            _ = try? fm.createSymbolicLink(atPath: src, withDestinationPath: dest)
        }
        return false
    }

    @discardableResult
    nonisolated func restoreDataFolder(path: String, target: String, name: String,
                                       bundleID: String = "",
                                       appName: String = "",
                                       deferCleanup: Bool = false) async -> Bool {
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        // Sandbox container, current form: skeleton local + child
        // links. Restore children to real local copies, clean external.
        if let ckind = FS.containerKind(forPath: path), !FS.isSymlink(path) {
            // migratedTarget nil = earlier restore already copied the
            // child links back but failed before cleanup (partial
            // restore): resume from the recorded external target.
            // A different live target is a real mismatch: refuse.
            let liveTarget = FS.containerMigratedTarget(kind: ckind, path: path)
            guard FS.exists(target), liveTarget == nil || liveTarget == target else {
                await log("✗ 失败：数据 \(name) 迁回失败，容器子项链接与记录不一致或外置目标不存在，跳过。"); return false
            }
            if !bundleID.isEmpty {
                let running = await MainActor.run { self.runningBundleIDs() }
                if running.contains(bundleID.lowercased()) {
                    await log("✗ 失败：数据 \(name) 迁回失败，对应应用正在运行，关闭应用重试，跳过还原。"); return false
                }
            }
            if !FS.hasFullDiskAccess() {
                await log("✗ 失败：数据 \(name) 迁回失败，容器数据需要完全磁盘访问。链接与外置数据未动，没有丢数据。")
                await MainActor.run {
                    self.updateNotice = FS.fullDiskAccessNotice(action: "数据迁回")
                    FS.openFullDiskAccessSettings()
                }
                return false
            }
            let cSize = FS.allocatedSize(target)
            if let short = internalSpaceShortfall(need: cSize, what: "数据 \(name)") {
                await log("✗ 失败：\(short)"); return false
            }
            let tx = await txCapture()
            guard FS.containerRestoreChildren(kind: ckind, src: path, dest: target) else {
                await log("✗ 失败：数据 \(name) 迁回失败，\(FS.lastContainerRestoreError.isEmpty ? "子项拷回失败" : FS.lastContainerRestoreError)，已回滚到迁回前状态，外置数据保留。")
                return false
            }
            // Cleanup deferred until the whole group commits, so a
            // later item's failure can still roll this one back.
            let cleaned = deferCleanup
                || FS.removeExternalClean(target: target, kind: "数据")
            if !deferCleanup { FS.clearContainerRestoreJournal(path) }
            if !cleaned && FS.exists(target) {
                _ = rollbackRestoredData(path: path, target: target)
                await txRestore(tx)
                await log("✗ 失败：数据 \(name) 外置清理失败，已全部回滚到迁回前状态。")
                return false
            }
            await MainActor.run {
                self.removeRecord(kind: "数据", source: path)
                self.addMoveHistory(kind: "数据",
                    name: appName.isEmpty ? name : appName,
                    bundleID: bundleID, sourcePath: path,
                    targetPath: target, size: cSize, detail: name)
                if !self.records.contains(where: {
                    $0.kind == "数据" && !$0.bundleID.isEmpty
                        && $0.bundleID.lowercased() == bundleID.lowercased()
                }) {
                    self.updateAppDataScope(
                        appName: appName.isEmpty ? name : appName,
                        bundleID: bundleID, scope: false)
                }
            }
            await log(deferCleanup ? "✓ 数据 \(name) 已迁回本机，整组完成后再清理外置。"
                              : "✓ 成功：数据 \(name) 已迁回本机，原位置已是真实数据，外置清理干净。")
            return true
        }
        guard FS.linkTarget(path) == target, FS.exists(target) else {
            await log("✗ 失败：数据 \(name) 迁回失败，链接指向与记录不一致或外置目标不存在，跳过。"); return false
        }
        if !bundleID.isEmpty {
            let running = await MainActor.run { self.runningBundleIDs() }
            if running.contains(bundleID.lowercased()) {
                await log("✗ 失败：数据 \(name) 迁回失败，对应应用正在运行，关闭应用重试，跳过还原。"); return false
            }
        }
        if FS.isInContainers(path), !FS.hasFullDiskAccess() {
            await log("✗ 失败：数据 \(name) 迁回失败，容器数据需要完全磁盘访问：系统设置 → 隐私与安全性 → 完全磁盘访问，勾选 Papack 后再迁回。链接与外置数据未动，没有丢数据。")
            await MainActor.run {
                self.updateNotice = FS.fullDiskAccessNotice(action: "数据迁回")
                FS.openFullDiskAccessSettings()
            }
            return false
        }
        let srcCount = FS.realFileCount(target)
        let srcSize = FS.allocatedSize(target)
        if let short = internalSpaceShortfall(need: srcSize, what: "数据 \(name)") {
            await log("✗ 失败：\(short)")
            return false
        }
        // Stage OUTSIDE ~/Library/Containers: any new folder created
        // inside Containers is instantly registered by
        // containermanagerd as a protected container (identity xattr +
        // metadata plist), and a non-Full-Disk-Access app can then
        // neither rename nor delete it -- the swap fails with
        // "替换失败" and the .restoring copy is stranded (Draw Things
        // 2026-12-19). Staging in Application Support also lets ditto
        // copy the container metadata exactly; the final move into
        // Containers is a plain same-volume rename.
        let home = NSHomeDirectory()
        let inContainers = path.hasPrefix(home + "/Library/Containers/")
            || path.hasPrefix(home + "/Library/Group Containers/")
        let tmp: String
        if inContainers {
            let staging = home + "/Library/Application Support/Papack/restoring"
            try? FileManager.default.createDirectory(
                atPath: staging, withIntermediateDirectories: true)
            tmp = staging + "/" + (path as NSString).lastPathComponent
                + "-" + UUID().uuidString
        } else {
            tmp = "\(path).restoring"
        }
        _ = FS.removeItem(tmp)
        let (ok, msg) = FS.dittoCopy(from: target, to: tmp)
        let skippedMetadata = FS.exists(target + "/.com.apple.containermanagerd.metadata.plist")
            && !FS.exists(tmp + "/.com.apple.containermanagerd.metadata.plist")
        guard ok, FS.realFileCount(tmp) == srcCount - (skippedMetadata ? 1 : 0),
              srcSize == 0 || FS.allocatedSize(tmp) >= srcSize * 9 / 10,
              FS.sampledContentMatches(target, tmp) else {
            await log("✗ 失败：数据 \(name) 迁回失败，拷回/验证失败（文件数或大小对不上）\(msg)，链接未动。")
            _ = FS.removeItem(tmp); return false
        }
        // Re-verify the link still points where we think before swapping.
        guard FS.linkTarget(path) == target else {
            await log("✗ 失败：数据 \(name) 迁回失败，链接指向已变化，未替换，外置数据保留。")
            _ = FS.removeItem(tmp); return false
        }
        var swapError = ""
        var swapped = false
        do {
            try FileManager.default.removeItem(atPath: path)
            do {
                try FileManager.default.moveItem(atPath: tmp, toPath: path)
                swapped = true
            } catch {
                swapError = "移入原位置失败: \(error.localizedDescription)"
                // Link already gone: put it back before admin retry.
                _ = try? FileManager.default.createSymbolicLink(
                    atPath: path, withDestinationPath: target)
            }
        } catch {
            swapError = "删除链接失败: \(error.localizedDescription)"
        }
        if !swapped, !inContainers {
            // TCC can still refuse touching ~/Library/Containers from
            // a non-Full-Disk-Access app. One admin prompt finishes
            // the verified swap; external data is untouched until
            // the internal copy is in place.
            let script = "rm -f " + FS.shellQuote(path)
                + " && mv " + FS.shellQuote(tmp) + " " + FS.shellQuote(path)
            let (aok, amsg) = FS.adminShell(script)
            if aok, FS.exists(path), !FS.isSymlink(path) {
                swapped = true
                await log("  普通权限替换被系统拦截（\(swapError)），已用管理员权限完成替换。")
            } else {
                swapError += "；管理员替换也未完成: \(amsg)"
            }
        }
        if swapped {
            _ = FS.removeItem("\(path)/.papack.json")
            // Verified internal copy in place: external cleaned out
            // unless the group defers cleanup until commit.
            let cleaned = deferCleanup
                || FS.removeExternalClean(target: target, kind: "数据")
            if !cleaned && FS.exists(target) {
                _ = rollbackRestoredData(path: path, target: target)
                await log("✗ 失败：数据 \(name) 外置清理失败，已全部回滚到迁回前状态。")
                return false
            }
            await MainActor.run {
                self.removeRecord(kind: "数据", source: path)
                self.addMoveHistory(kind: "数据",
                    name: appName.isEmpty ? name : appName,
                    bundleID: bundleID, sourcePath: path,
                    targetPath: target, size: srcSize, detail: name)
                if !self.records.contains(where: {
                    $0.kind == "数据" && !$0.bundleID.isEmpty
                        && $0.bundleID.lowercased() == bundleID.lowercased()
                }) {
                    self.updateAppDataScope(
                        appName: appName.isEmpty ? name : appName,
                        bundleID: bundleID, scope: false)
                }
            }
            if skippedMetadata {
                await log("  容器 metadata 系统不让复制，已跳过，应用下次打开时系统会自动重建，数据完整。")
            }
            await log(deferCleanup ? "✓ 数据 \(name) 已迁回本机，整组完成后再清理外置。"
                              : "✓ 成功：数据 \(name) 已迁回本机，原位置已是真实数据，外置清理干净。")
            return true
        } else {
            if !FS.exists(path) && !FS.isSymlink(path) {
                _ = try? FileManager.default.createSymbolicLink(
                    atPath: path, withDestinationPath: target)
            }
            await log("✗ 失败：数据 \(name) 迁回失败，替换失败（\(swapError)），链接与外置数据保留。")
            _ = FS.removeItem(tmp)
            return false
        }
    }

    /// Display category for a data folder kind: 数据 / 缓存 / 日志.
    /// Settings (Preferences) are never scanned or moved.
    static func kindLabel(_ kind: String) -> String {
        switch kind {
        case "Containers", "GroupContainers", "AppSupport": return "数据"
        case "Caches": return "缓存"
        case "Logs": return "日志"
        case "WebKit": return "网页缓存"
        case "HTTPStorages": return "网站存储"
        case "SavedState": return "窗口状态"
        default: return ""  // unknown kind: no label rather than a wrong one
        }
    }
    /// Extra known-content label from the folder name itself (e.g. an
    /// icon cache). Only clear-cut names get one; otherwise empty.
    static func contentHint(_ d: DataItem) -> String {
        let n = d.name.lowercased()
        if n.contains("iconcache") || n.contains("iconservices")
            || n.contains("图标") { return "图标" }
        return ""
    }

    nonisolated static func adviceLabel(_ level: Int) -> String {
        switch level {
        case 0: return "可清"
        case 1: return "谨慎"
        case 2: return "慎删"
        default: return "不明"
        }
    }

    /// What a known sub-entry inside a data folder is, and whether
    /// THAT sub-entry alone is safe to clear. Only clear-cut names
    /// (browser/Electron/updater/cache conventions, verified against
    /// real Edge/Chrome/Quark/Electron folders on this Mac
    /// 2026-12-20) get a label; anything else returns nil and is
    /// shown as 内容不明, never guessed.
    /// level: 0 可清 / 1 谨慎（可能掉登录）/ 2 慎删（用户数据）
    nonisolated static func subEntryLabel(_ name: String, kind: String) -> (String, Int)? {
        let n = name.lowercased()
        if n == "default" || n.hasPrefix("profile ") || n == "profiles" {
            return kind == "Caches"
                ? ("浏览器缓存资料", 0)
                : ("浏览器资料：历史/书签/扩展/登录", 2)
        }
        if n.contains("updater") || n == "updates" || n == "update"
            || n.hasSuffix("-update") { return ("更新包/更新器缓存", 0) }
        if n == "ulog" || n == "logs" || n == "log" || n == "crashpad"
            || n == "diagnosticreports" || n.hasSuffix(".log") {
            return ("日志/崩溃报告", 0)
        }
        if n == "history" { return ("历史记录", 2) }
        if n == "bookmarks" { return ("书签", 2) }
        if n == "login data" || n == "logins.json" || n == "key4.db" {
            return ("保存的密码/登录", 2)
        }
        if n == "web data" || n == "account web data" {
            return ("自动填充/支付信息", 2)
        }
        if n == "favicons" { return ("网站图标", 0) }
        if n == "extensions" || n == "local extension settings"
            || n == "extension state" { return ("扩展及扩展数据", 2) }
        if n == "cookies" || n == "network" || n.hasSuffix(".binarycookies") {
            return ("Cookie/登录状态", 1)
        }
        if n == "local storage" || n == "session storage"
            || n == "indexeddb" || n == "webstorage" || n == "storage" {
            return ("网站本地数据", 1)
        }
        if n == "service worker" { return ("网站离线数据/缓存", 1) }
        if n == "sessions" || n == "sessions_encrypted" {
            return ("打开的标签页/会话", 1)
        }
        if n == "session" { return ("会话记录", 2) }
        if n == "documents" || n == "downloads" || n == "pictures"
            || n == "movies" || n == "music" { return ("文件", 2) }
        if n.contains("iconcache") || n.contains("iconservices") {
            return ("图标缓存", 0)
        }
        if n == "certificate revocation" || n == "safe browsing"
            || n == "subresource filter" || n == "widevinecdm"
            || n.hasPrefix("optimization") || n == "zxcvbn data"
            || n == "component_crx_cache" || n == "extensions_crx_cache" {
            return ("组件/安全数据（会重新下载）", 0)
        }
        if n.contains("cache") { return ("缓存", 0) }
        if n == "tmp" || n == "temp" { return ("临时文件", 0) }
        if n == "config" || n == "settings" || n == "preferences" {
            return ("配置/设置", 2)
        }
        if kind != "Caches" && (n.hasSuffix(".db") || n.hasSuffix(".sqlite")
            || n.hasSuffix(".sqlite3")) { return ("数据库", 2) }
        return nil
    }

    /// Deletion advice for one whole data item: what is inside and
    /// what deleting the WHOLE item does. Shallow listing only
    /// (names, no content read, no size walk). Location semantics
    /// are Apple's: Caches/Logs are deletable by design,
    /// Application Support/Containers hold the app's real data.
    /// Unknown internals are said so, never dressed up.
    nonisolated static func dataAdvice(kind: String, name: String, path: String,
                           appName: String, bundleID: String) -> (Int, String) {
        let fm = FileManager.default
        let children = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        let lower = Set(children.map { $0.lowercased() })
        func has(_ names: String...) -> Bool {
            names.contains { lower.contains($0) }
        }
        let bid = bundleID.lowercased()
        switch kind {
        case "Caches":
            if name.lowercased().contains("updater") {
                return (0, "更新器缓存，删后更新时重新下载")
            }
            return (0, "缓存，删后应用会重新生成/重新下载；可能含离线内容，首次打开会慢一点")
        case "Logs":
            return (0, "日志，删了不影响使用")
        case "SavedState":
            return (0, "窗口恢复状态，删后下次打开不恢复上次窗口")
        case "WebKit":
            return (1, "网页缓存与网站数据，删后应用内嵌网页可能要重新登录")
        case "HTTPStorages":
            return (1, "Cookie/网站存储，删后相关网站或内嵌网页可能掉登录")
        case "GroupContainers":
            return (2, "多个应用/扩展共享的数据，可能含文件、登录或小组件数据，整项慎删")
        case "Containers":
            if (bid.contains("xinwechat") || bid.contains("tencent.qq")
                || bid.contains("tdesktop") || bid.contains("telegram"))
                && !bid.contains("share") && !bid.contains("extension")
                && !name.lowercased().contains("share")
                && !name.lowercased().contains("extension") {
                return (2, "聊天记录、收到的文件和登录都在里面，整项删等于清空聊天")
            }
            // Sandbox skeleton always has Data/Documents; only a
            // non-empty Documents means real user files.
            let docs = path + "/Data/Documents"
            let docCount = ((try? fm.contentsOfDirectory(atPath: docs)) ?? []).count
            if docCount > 0 {
                return (2, "沙盒数据，Documents 里有文件，可能含登录/配置，整项慎删")
            }
            return (2, "沙盒应用数据，可能含登录/配置/本地文件，整项慎删")
        case "AppSupport":
            if appName == "未知" {
                return (3, "归属不明、内部结构不明，删前先在访达里看清是什么")
            }
            // Whole folder is only updater/cache/log sub-entries
            // (e.g. Application Support/Microsoft = EdgeUpdater):
            // that is clearable even though it sits in AppSupport.
            let labelled = children.compactMap { subEntryLabel($0, kind: kind) }
            if !children.isEmpty && labelled.count == children.count
                && labelled.allSatisfy({ $0.1 == 0 }) {
                return (0, "里面全是更新包/缓存/日志，删后重新下载/生成")
            }
            // Chromium browser profile (Edge/Chrome/Quark/Brave…):
            // Default/Profile holds History/Bookmarks/Extensions/
            // Cookies. Verified on real Edge/Chrome/Quark folders.
            let profileDirs = children.filter {
                let l = $0.lowercased()
                return l == "default" || l.hasPrefix("profile ")
            }
            for prof in profileDirs {
                let inner = Set(((try? fm.contentsOfDirectory(
                    atPath: path + "/" + prof)) ?? []).map { $0.lowercased() })
                if inner.contains("history") || inner.contains("bookmarks")
                    || inner.contains("extensions") {
                    return (2, "浏览器主资料：历史、书签、扩展、登录都在里面，整项删等于浏览器重置；其中缓存/更新包子目录可清（见内含）")
                }
            }
            if has("profiles") && (has("places.sqlite") || children.contains {
                ((try? fm.contentsOfDirectory(atPath: path + "/" + $0)) ?? [])
                    .contains { $0.lowercased() == "places.sqlite" }
            }) {
                return (2, "浏览器主资料：历史、书签、保存的密码都在里面，整项删等于浏览器重置")
            }
            // Electron app data: Cache/Code Cache are clearable
            // subfolders, but Local Storage/IndexedDB/Cookies hold
            // login and app state, so the whole item is 慎删.
            let electronMarks = ["cache", "code cache", "gpucache",
                                 "local storage", "session storage",
                                 "indexeddb"].filter { lower.contains($0) }
            if electronMarks.count >= 3 {
                return (2, "应用主数据，含登录/配置/网站本地数据，整项慎删；其中 Cache/Code Cache/GPUCache 子目录是缓存可清（见内含）")
            }
            var known: [String] = []
            if has("session", "sessions") { known.append("会话记录") }
            if has("config", "settings", "preferences") { known.append("配置") }
            if has("documents", "downloads") { known.append("文件") }
            if children.contains(where: {
                let l = $0.lowercased()
                return l.hasSuffix(".db") || l.hasSuffix(".sqlite")
            }) { known.append("数据库") }
            if !known.isEmpty {
                return (2, "应用主数据，含\(known.joined(separator: "/"))，可能还有登录，整项慎删")
            }
            return (2, "应用主数据，可能含登录/配置/本地文件；内部结构不明，不细分，整项慎删")
        default:
            return (3, "内容不明，删前先在访达里看清是什么")
        }
    }

    /// "内含：…" line from top-level sub-entry sizes (computed in
    /// the size phase by partitioning the walk, no extra scan).
    /// Top 4 by size, each labelled only when known; clearable
    /// subtotal called out so a 慎删 item still shows how much of
    /// it is just cache/updater/log.
    nonisolated static func makeBreakdown(kind: String,
                              entries: [(String, Int64)]) -> String {
        let sorted = entries.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        guard !sorted.isEmpty else { return "" }
        if sorted.count == 1 && subEntryLabel(sorted[0].0, kind: kind) == nil {
            return ""
        }
        let total = sorted.reduce(Int64(0)) { $0 + $1.1 }
        guard total > 0 else { return "" }
        var parts: [String] = []
        for (name, size) in sorted.prefix(4) {
            if let (label, level) = subEntryLabel(name, kind: kind) {
                parts.append("\(label) \(name) \(FS.fmtSize(size))（\(adviceLabel(level))）")
            } else {
                parts.append("\(name) \(FS.fmtSize(size))（内容不明）")
            }
        }
        var text = "内含：" + parts.joined(separator: " · ")
        let clearable = sorted.reduce(Int64(0)) { acc, e in
            acc + ((subEntryLabel(e.0, kind: kind)?.1 == 0) ? e.1 : 0)
        }
        if clearable >= 10 * 1024 * 1024 && clearable < total {
            text += "；其中可清约 \(FS.fmtSize(clearable))"
        }
        return text
    }
    /// Grouping key on the 数据迁移 page: one program = one row, its
    /// 数据/缓存/日志/网页缓存/网站存储/窗口状态 are summed and always move together (no single
    /// selection). Unknown items stay individual (unique key) so
    /// unrelated folders are never lumped together.
    static func dataGroupKey(_ d: DataItem) -> String {
        if !d.appPath.isEmpty { return "app:" + d.appPath.lowercased() }
        if !d.bundleID.isEmpty { return "bid:" + d.bundleID.lowercased() }
        if d.appName != "未知" && d.confidence != "unknown" {
            return "name:" + d.appName.lowercased()
        }
        return "item:" + d.path
    }
    /// Expand a selection to the whole program group: every
    /// 数据/缓存/日志/网页缓存/网站存储/窗口状态 folder of the same program with the same
    /// migrated state moves together, even ones filtered out of the
    /// current category list (e.g. 0-byte cache). System items only
    /// join when a system item was selected directly.
    func expandedDataTargets(selected: Set<String>, migrated: Bool) -> [DataItem] {
        let seeds = dataItems.filter { selected.contains($0.path) && $0.migrated == migrated }
        var keys = Set<String>()
        var systemKeys = Set<String>()
        for d in seeds {
            keys.insert(Self.dataGroupKey(d))
            if d.isSystem { systemKeys.insert(Self.dataGroupKey(d)) }
        }
        var seen = Set<String>()
        return dataItems.filter { d in
            guard d.migrated == migrated, keys.contains(Self.dataGroupKey(d)),
                  !d.isSystem || systemKeys.contains(Self.dataGroupKey(d)),
                  d.confidence != "unknown" || selected.contains(d.path)
            else { return false }
            return seen.insert(d.path).inserted
        }
    }

    /// Data paired with an app, split by confidence. ONLY confirmed items are
    /// ever auto-included; guessed items need explicit per-item user ticks.
    func pairedData(for app: AppItem) -> (confirmed: [DataItem], guessed: [DataItem]) {
        let appReal = (app.path as NSString).resolvingSymlinksInPath
        var confirmed: [DataItem] = []
        var guessed: [DataItem] = []
        for d in dataItems {
            let sameApp = !d.appPath.isEmpty
                && (d.appPath as NSString).resolvingSymlinksInPath == appReal
            let sameID = !app.bundleID.isEmpty && !d.bundleID.isEmpty
                && d.bundleID.lowercased() == app.bundleID.lowercased()
            if d.confidence == "confirmed" && sameID {
                confirmed.append(d)
            } else if d.confidence == "guessed" && (sameApp || sameID) {
                guessed.append(d)
            }
        }
        return (confirmed.sorted { $0.size > $1.size },
                guessed.sorted { $0.size > $1.size })
    }

    /// Delete selected apps (move to Trash, recoverable).
    /// Confirmed data is deleted only if deleteData; guessed data only if
    /// individually ticked in guessedDataPaths. App first: if trashing the
    /// app fails, its data is left untouched.
    func deleteApps(_ targets: [AppItem], deleteData: Bool, onlyDataPaths: Set<String>? = nil) {
        guard !targets.isEmpty, claimManualOperation() else { return }
        busy = true
        addLog("开始删除 \(targets.count) 个应用（移入废纸篓，可恢复）…")
        // Snapshot pairing before anything changes.
        let plans: [(app: AppItem, data: [DataItem])] = targets.map { app in
            let pair = pairedData(for: app)
            var data: [DataItem] = []
            if deleteData {
                var seen = Set<String>()
                for d in pair.confirmed + pair.guessed where seen.insert(d.path).inserted {
                    // Ticked subset only (delete-app dialog); unticked kept.
                    if let onlyDataPaths, !onlyDataPaths.contains(d.path) { continue }
                    data.append(d)
                }
            }
            return (app, data)
        }
        Task.detached(priority: .userInitiated) {
            let running = await MainActor.run { self.runningBundleIDs() }
            for plan in plans {
                await self.deleteOneApp(plan.app, data: plan.data, running: running)
            }
            await MainActor.run { self.busy = false; self.addLog("删除结束。"); self.refresh() }
        }
    }

    private nonisolated func deleteOneApp(_ app: AppItem, data: [DataItem], running: Set<String>) async {
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        await log("— 删除 \(app.name)")
        if !app.bundleID.isEmpty && running.contains(app.bundleID.lowercased()) {
            await log("  ✗ 正在运行，关闭应用重试。已跳过，数据未动。")
            return
        }
        if app.migrated {
            // Trash the real app on the external disk first, then the link.
            let (ok, msg) = FS.trashItem(app.linkTarget)
            guard ok else {
                await log("  ✗ 外置应用移入废纸篓失败: \(msg)。链接与数据未动。")
                return
            }
            FS.removeMarker(target: app.linkTarget, kind: "应用")
            let (lok, lmsg) = FS.trashItem(app.path)
            await log(lok ? "  ✓ 应用已移入废纸篓（外置本体+链接）。"
                          : "  ⚠ 外置本体已入废纸篓，但链接删除失败: \(lmsg)")
            await MainActor.run { self.removeRecord(kind: "应用", source: app.path) }
            await log(cleanupDeletedAppIcons(path: app.path,
                                             linkTarget: app.linkTarget,
                                             bundleID: app.bundleID))
        } else {
            let (ok, msg) = FS.trashItem(app.path)
            guard ok else {
                await log("  ✗ 移入废纸篓失败: \(msg)。应用与数据未动（App Store 应用可能需在访达删除）。")
                return
            }
            await log("  ✓ 应用已移入废纸篓。")
            await log(cleanupDeletedAppIcons(path: app.path,
                                             linkTarget: "",
                                             bundleID: app.bundleID))
        }
        for d in data {
            await deleteOneData(d)
        }
    }

    /// Delete selected data folders (Trash, recoverable).
    /// exact=true deletes ONLY the given items (the ticked rows in the
    /// delete dialog); unticked items of the same program stay untouched.
    /// exact=false expands to the whole program group (legacy callers).
    func deleteDataItems(_ input: [DataItem], exact: Bool = false) {
        var seenPaths = Set<String>()
        var targets: [DataItem] = []
        if exact {
            for d in input where seenPaths.insert(d.path).inserted {
                targets.append(d)
            }
        } else {
            for mig in [false, true] {
                let sel = Set(input.filter { $0.migrated == mig }.map(\.path))
                for d in expandedDataTargets(selected: sel, migrated: mig)
                where seenPaths.insert(d.path).inserted { targets.append(d) }
            }
        }
        guard !targets.isEmpty, claimManualOperation() else { return }
        busy = true
        addLog("开始删除 \(targets.count) 个数据文件夹（移入废纸篓，可恢复）…")
        Task.detached(priority: .userInitiated) {
            let running = await MainActor.run { self.runningBundleIDs() }
            for d in targets {
                if !d.bundleID.isEmpty && d.confidence == "confirmed" && running.contains(d.bundleID.lowercased()) {
                    await MainActor.run { self.addLog("— \(d.appName) 数据：对应应用正在运行，跳过。") }
                    continue
                }
                await self.deleteOneData(d)
            }
            await MainActor.run { self.busy = false; self.addLog("数据删除结束。"); self.refresh() }
        }
    }

    nonisolated func deleteOneData(_ d: DataItem) async {
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        if d.migrated {
            guard !d.linkTarget.isEmpty else {
                await log("  ✗ 数据 \(d.name)：外置目标为空，未动。")
                return
            }
            // Only trash the external copy the live link actually
            // points at; a link repointed elsewhere means this
            // record no longer describes the live data.
            let liveTarget: String?
            if let ckind = FS.containerKind(forPath: d.path),
               !FS.isSymlink(d.path) {
                liveTarget = FS.containerMigratedTarget(kind: ckind,
                                                        path: d.path)
            } else {
                liveTarget = FS.linkTarget(d.path)
            }
            if let liveTarget, liveTarget != d.linkTarget {
                await log("  ✗ 数据 \(d.name)：链接指向 \(liveTarget)，与记录 \(d.linkTarget) 不一致，未动。")
                return
            }
            let (ok, msg) = FS.trashItem(d.linkTarget)
            guard ok else {
                await log("  ✗ 数据 \(d.name)：外置数据移入废纸篓失败: \(msg)。链接未动。")
                return
            }
            FS.removeMarker(target: d.linkTarget, kind: "数据")
            // Container skeleton stays (system owns it); only the
            // child links into the trashed external copy are removed.
            if let ckind = FS.containerKind(forPath: d.path), !FS.isSymlink(d.path) {
                let fm = FileManager.default
                for rel in FS.containerRelDirs(kind: ckind, root: d.path) {
                    let dir = rel.isEmpty ? d.path : d.path + "/" + rel
                    for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                        let child = dir + "/" + e
                        if let t = FS.linkTarget(child),
                           t == d.linkTarget
                            || t.hasPrefix(d.linkTarget + "/") {
                            _ = try? fm.removeItem(atPath: child)
                        }
                    }
                }
                await log("  ✓ 数据 \(d.name) 已移入废纸篓（外置数据+子项链接，容器骨架保留）。")
                await MainActor.run {
                    self.removeRecord(kind: "数据", source: d.path)
                    if !self.records.contains(where: {
                        $0.kind == "数据" && !$0.bundleID.isEmpty
                            && $0.bundleID.lowercased() == d.bundleID.lowercased()
                    }) {
                        self.updateAppDataScope(appName: d.appName, bundleID: d.bundleID,
                                                scope: false)
                    }
                }
                return
            }
            let (lok, lmsg) = FS.trashItem(d.path)
            await log(lok ? "  ✓ 数据 \(d.name) 已移入废纸篓（外置数据+链接）。"
                          : "  ⚠ 外置数据已入废纸篓，但链接删除失败: \(lmsg)")
        } else {
            let (ok, msg) = FS.trashItem(d.path)
            guard ok else {
                await log("  ✗ 数据 \(d.name) 移入废纸篓失败: \(msg)。未动。")
                return
            }
            await log("  ✓ 数据 \(d.name) 已移入废纸篓。")
        }
        await MainActor.run {
            self.removeRecord(kind: "数据", source: d.path)
            if !self.records.contains(where: {
                $0.kind == "数据" && !$0.bundleID.isEmpty
                    && $0.bundleID.lowercased() == d.bundleID.lowercased()
            }) {
                self.updateAppDataScope(appName: d.appName, bundleID: d.bundleID,
                                        scope: false)
            }
        }
    }


    // MARK: - Updated-duplicate auto-fix
    //
    // A migrated app updated via App Store / installer can land back on the
    // internal disk as a real bundle, replacing our symlink: now there are
    // two copies (internal new, external old). On launch we detect this
    // from migration records + marker files and, when the internal copy is
    // genuinely newer (same Bundle ID, higher version), move it over the
    // external copy and restore the symlink. Data folders are never touched.
    // Old external copy goes to Trash first (recoverable). Running apps are
    // only reported, never touched.

    struct DuplicateApp: Sendable {
        let name: String
        let bundleID: String
        let sourcePath: String   // internal real bundle (the update)
        let targetPath: String   // external old copy
    }

    nonisolated private func findUpdatedDuplicates(records: [MigrationRecord],
                                                   extAppFolders: [String]) -> [DuplicateApp] {
        var bySource: [String: DuplicateApp] = [:]
        func consider(name: String, bundleID: String, source: String, target: String) {
            guard !source.isEmpty, !target.isEmpty, source != target,
                  FS.exists(source), FS.exists(target),
                  !FS.isSymlink(source), FS.isSymlink(target) == false,
                  bySource[source] == nil else { return }
            let srcBID = FS.bundleID(ofApp: source)
            let dstBID = FS.bundleID(ofApp: target)
            guard !srcBID.isEmpty, srcBID.lowercased() == dstBID.lowercased(),
                  bundleID.isEmpty || bundleID.lowercased() == srcBID.lowercased()
            else { return }
            bySource[source] = DuplicateApp(name: name, bundleID: srcBID,
                                            sourcePath: source, targetPath: target)
        }
        for r in records where r.kind == "应用" {
            consider(name: r.name, bundleID: r.bundleID,
                     source: r.sourcePath, target: r.targetPath)
        }
        // Marker files beside external apps on EVERY configured disk
        // (records may be lost). Target path decides which disk the
        // update returns to, never the active profile.
        for extApps in extAppFolders {
        for e in (try? FileManager.default.contentsOfDirectory(atPath: extApps)) ?? []
        where e.hasSuffix(".app") {
            let target = "\(extApps)/\(e)"
            if let m = FS.readMarker(target: target, kind: "应用") {
                consider(name: m.appName, bundleID: m.bundleID,
                         source: m.sourcePath, target: target)
            }
        }
        }
        return Array(bySource.values).sorted { $0.name < $1.name }
    }

    /// Manual-copy duplicates: same Bundle ID inside AND on a configured
    /// external disk, but NO migration record and NO marker (e.g. user
    /// dragged a copy to the external disk by hand, like OpenMTP).
    /// These were previously only a log line in checkHealth, invisible in
    /// the UI. Now they surface in 待处理 as 双份待确认; intent is
    /// unknown, so they are NEVER auto-fixed, only handled on click.
    nonisolated private func findManualDuplicates(records: [MigrationRecord],
                                                  extAppFolders: [String]) -> [DuplicateApp] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var bySource: [String: DuplicateApp] = [:]
        for extApps in extAppFolders {
        for e in (try? fm.contentsOfDirectory(atPath: extApps)) ?? []
        where e.hasSuffix(".app") {
            let target = "\(extApps)/\(e)"
            guard !FS.isSymlink(target),
                  FS.readMarker(target: target, kind: "应用") == nil else { continue }
            for root in ["/Applications", "\(home)/Applications"] {
                let source = "\(root)/\(e)"
                guard FS.exists(source), !FS.isSymlink(source),
                      bySource[source] == nil,
                      !records.contains(where: { $0.kind == "应用" && $0.sourcePath == source })
                else { continue }
                let bidT = FS.bundleID(ofApp: target), bidS = FS.bundleID(ofApp: source)
                guard !bidT.isEmpty, bidT.lowercased() == bidS.lowercased() else { continue }
                let name = String(e.dropLast(4))
                bySource[source] = DuplicateApp(name: name, bundleID: bidS,
                                                sourcePath: source, targetPath: target)
            }
        }
        }
        return Array(bySource.values).sorted { $0.name < $1.name }
    }

    /// Launch health check covering the ways migration state can break.
    /// Auto-fixes only what is provably safe; everything else is logged +
    /// noticed once, never deleted. Returns user-facing notices.
    nonisolated func checkHealth(records: [MigrationRecord],
                                 profiles: [DiskProfile],
                                 autoFix: Bool) async -> [String] {
        // All configured disks are checked, not just the active one.
        let extAppFolders = Array(Set(profiles.map(\.appFolder)))
        let extDataFolders = Array(Set(profiles.map(\.dataFolder)))
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var notices: [String] = []
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        func notice(_ sig: String, _ text: String) {
            if noteOnce(sig) { notices.append(text) }
        }
        let running = await MainActor.run { self.runningBundleIDs() }

        // 0a) Collect scattered legacy markers into the marker folders
        // (app -> the chosen external app folder/.papack-markers, data -> ext
        // AppData/.papack-markers). Our own files only, verified
        // central copy before the scattered one is removed.
        if autoFix {
            let movedMarkers = migrateScatteredMarkers(profiles: profiles,
                                                       records: records)
            if movedMarkers > 0 {
                await log("✓ 已把 \(movedMarkers) 个散放的记号文件收进记号文件夹（.papack-markers）。")
                notices.append("已把 \(movedMarkers) 个散放的记号文件收进记号文件夹（应用记号在外置应用文件夹里的 .papack-markers，数据记号在外置数据文件夹里的 .papack-markers）。")
            }
        }

        // 0) External folders / volume renamed or unplugged.
        for profile in profiles {
            for (label, folder) in [("应用文件夹", profile.appFolder),
                                    ("数据文件夹", profile.dataFolder)]
            where folder.hasPrefix("/Volumes/") && !FS.volumeMounted(forPath: folder) {
                await log("⚠ 外置盘「\(profile.name)」\(label)不可用：\(folder)（盘没接上或已改名）。已迁移到这块盘的应用可能打不开，接上盘即可；改名了在左侧编辑这个配置。")
                notice("volmissing|\(folder)",
                       "外置盘「\(profile.name)」不可用：\(folder)。盘没接上或已改名，接上盘或编辑配置。")
            }
        }

        // 1) Our temp leftovers from interrupted operations (.papack-new /
        //    .restoring): marked names, safe to trash when auto-fix is on.
        var tempPaths: [String] = []
        var tempDirs = extAppFolders + ["/Applications", "\(home)/Applications",
                    "\(home)/Library/Containers", "\(home)/Library/Group Containers",
                    "\(home)/Library/Application Support",
                    "\(home)/Library/Caches", "\(home)/Library/Logs",
                    "\(home)/Library/WebKit", "\(home)/Library/HTTPStorages",
                    "\(home)/Library/Saved Application State"]
        for extData in extDataFolders {
            for sub in (try? fm.contentsOfDirectory(atPath: extData)) ?? [] {
                tempDirs.append("\(extData)/\(sub)")
            }
        }
        for dir in tempDirs {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            where e.hasSuffix(".papack-new") || e.hasSuffix(".restoring") {
                tempPaths.append("\(dir)/\(e)")
            }
        }
        for t in tempPaths {
            // Age gate: a fresh temp copy may belong to an operation in
            // flight right now; only clean leftovers older than 1 hour.
            // Age = newer of creationDate/mtime (a long copy keeps an
            // old creation date while mtime moves, and vice versa);
            // unknown age (both nil) is never cleaned.
            let attrs = try? fm.attributesOfItem(atPath: t)
            let newest = [attrs?[.creationDate] as? Date,
                          attrs?[.modificationDate] as? Date]
                .compactMap { $0 }.max()
            guard let newest else {
                await log("⚠ 临时副本 \(t) 年龄不明（读不到时间），未清理。")
                continue
            }
            if Date().timeIntervalSince(newest) < 3600 {
                await log("⚠ 临时副本 \(t) 不到 1 小时，可能正在使用，未清理。")
                continue
            }
            if autoFix {
                let (ok, msg) = FS.trashItem(t)
                await log(ok ? "✓ 清理迁移中断的临时副本（已移入废纸篓）：\(t)"
                             : "⚠ 临时副本清理失败 \(t): \(msg)")
                if ok { notice("temp|\(t)", "已清理迁移中断留下的临时副本：\((t as NSString).lastPathComponent)（在废纸篓）。") }
            } else {
                await log("⚠ 发现迁移中断的临时副本：\(t)（自动处理已关闭，未动）")
                notice("temp|\(t)", "发现迁移中断的临时副本：\(t)，未自动清理。")
            }
        }

        // 2) Broken app symlinks: volume unplugged -> just report.
        //    Volume present but target gone -> search for the app elsewhere
        //    (disk renamed / folder moved); unique verified hit relinks.
        func relink(source: String, newTarget: String) -> Bool {
            // lstat first: only ever replace a symlink (or a missing
            // entry). A real app/folder now sitting there is not ours
            // to delete.
            if FS.exists(source), !FS.isSymlink(source) { return false }
            _ = try? fm.removeItem(atPath: source)
            if (try? fm.createSymbolicLink(atPath: source, withDestinationPath: newTarget)) != nil {
                return true
            }
            let script = "rm -f \(FS.shellQuote(source)) && ln -s \(FS.shellQuote(newTarget)) \(FS.shellQuote(source))"
            return FS.adminShell(script).0 && FS.linkTarget(source) == newTarget
        }
        for root in ["/Applications", "\(home)/Applications"] {
            for e in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where e.hasSuffix(".app") {
                let path = "\(root)/\(e)"
                guard let target = FS.linkTarget(path), target.hasPrefix("/Volumes/"),
                      !FS.exists(target) else { continue }
                let name = String(e.dropLast(4))
                if !FS.volumeMounted(forPath: target) {
                    await log("⚠ \(name) 链接指向的外置盘没接上：\(target)。接上盘自动恢复，未动。")
                    notice("brokenvol|\(path)|\(target)",
                           "\(name) 在外置盘上，盘没接上打不开。接上盘即可。")
                    continue
                }
                // Search: configured ext folder + every volume's Applications,
                // verified by marker sourcePath or record Bundle ID.
                let rec = records.first { $0.kind == "应用" && $0.sourcePath == path }
                var candidates: [String] = []
                var searchDirs = extAppFolders
                for vol in (try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? [] {
                    searchDirs.append("/Volumes/\(vol)/Applications")
                    searchDirs.append("/Volumes/\(vol)/AppData")
                }
                for dir in searchDirs {
                    let cand = "\(dir)/\(e)"
                    guard FS.exists(cand), !FS.isSymlink(cand) else { continue }
                    let marker = FS.readMarker(target: cand, kind: "应用")
                    let bidOK = rec.map { !$0.bundleID.isEmpty
                        && FS.bundleID(ofApp: cand).lowercased() == $0.bundleID.lowercased() } ?? false
                    if marker?.sourcePath == path || bidOK { candidates.append(cand) }
                }
                candidates = Array(Set(candidates))
                if candidates.count == 1, autoFix {
                    let newTarget = candidates[0]
                    if relink(source: path, newTarget: newTarget) {
                        let oldMarker = FS.readMarker(target: newTarget, kind: "应用")
                        if oldMarker == nil,
                           rec?.leaveMarker
                               ?? (UserDefaults.standard.object(forKey: "leaveMarker") as? Bool ?? true) {
                            _ = FS.writeMarker(target: newTarget, kind: "应用",
                                               bundleID: FS.bundleID(ofApp: newTarget),
                                               appName: name, sourcePath: path,
                                               confidence: rec?.confidence
                                                   ?? "guessed",
                                               dataScope: rec?.dataScope,
                                               dataPairs: rec?.dataPairs)
                        }
                        await MainActor.run {
                            self.addRecord(kind: "应用", name: name,
                                           bundleID: FS.bundleID(ofApp: newTarget),
                                           source: path, target: newTarget, size: 0,
                                           dataScope: rec?.dataScope
                                               ?? oldMarker?.dataScope,
                                           dataPairs: rec?.dataPairs
                                               ?? oldMarker?.dataPairs)
                        }
                        await log("✓ \(name) 外置位置变了（换盘/改名/挪文件夹），链接已修复 → \(newTarget)")
                        notices.append("\(name) 外置位置变了，链接已自动修复。")
                    } else {
                        await log("⚠ \(name) 链接修复失败（权限？），目标在 \(newTarget)。")
                        notice("relinkfail|\(path)", "\(name) 链接修复失败，应用在 \(newTarget)，详见日志。")
                    }
                } else {
                    await log("⚠ \(name) 链接断了：\(path) → \(target) 不存在，候选 \(candidates.count) 个，未自动处理。")
                    notice("broken|\(path)|\(target)",
                           "\(name) 链接断了（外置副本找不到），未自动处理。检查外置盘或还原/重装。")
                }
            }
        }

        // 3) Broken data symlinks + data link topped by a real folder.
        let dataDirs = ["\(home)/Library/Containers", "\(home)/Library/Group Containers",
                        "\(home)/Library/Application Support",
                        "\(home)/Library/Caches", "\(home)/Library/Logs",
                    "\(home)/Library/WebKit", "\(home)/Library/HTTPStorages",
                    "\(home)/Library/Saved Application State"]
        // Markers in external data folder (2 levels: <App>/<Kind>-<base>)
        var dataMarkers: [(target: String, marker: PapackMarker)] = []
        for extData in extDataFolders {
        for appDir in (try? fm.contentsOfDirectory(atPath: extData)) ?? [] {
            let ad = "\(extData)/\(appDir)"
            // Bare layout: <bundleID>/.papack.json (manual migration).
            if let m = FS.readMarker(target: ad, kind: "数据") {
                dataMarkers.append((ad, m))
            }
            for sub in (try? fm.contentsOfDirectory(atPath: ad)) ?? [] {
                let t = "\(ad)/\(sub)"
                if let m = FS.readMarker(target: t, kind: "数据") {
                    dataMarkers.append((t, m))
                }
            }
        }
        }
        // Central data markers (the chosen external data folder/.papack-markers).
        for profile in profiles {
            let folder = FS.markerFolder(forProfile: profile, kind: "数据")
            for e in (try? fm.contentsOfDirectory(atPath: folder)) ?? []
            where e.hasSuffix(".json") {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: "\(folder)/\(e)")),
                      let m = try? JSONDecoder().decode(PapackMarker.self, from: data),
                      let target = m.targetPath, !target.isEmpty,
                      !dataMarkers.contains(where: { $0.target == target })
                else { continue }
                dataMarkers.append((target, m))
            }
        }
        for dir in dataDirs {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let path = "\(dir)/\(e)"
                guard let target = FS.linkTarget(path), target.hasPrefix("/Volumes/"),
                      !FS.exists(target) else { continue }
                if !FS.volumeMounted(forPath: target) {
                    await log("⚠ 数据链接指向的外置盘没接上：\(path) → \(target)。接上盘自动恢复。")
                    notice("databrokenvol|\(path)",
                           "有已迁移数据在外置盘上，盘没接上。接上盘即可。")
                    continue
                }
                // App-only scope: never touch this app's data, even a
                // stale data link/marker left behind.
                let ownerRec = records.first { $0.kind == "数据" && $0.sourcePath == path }
                let ownerMarker = dataMarkers.first { $0.marker.sourcePath == path }?.marker
                if scopeBlocksData(appName: ownerRec?.name ?? ownerMarker?.appName ?? "",
                                   bundleID: ownerRec?.bundleID ?? ownerMarker?.bundleID ?? "",
                                   records: records) {
                    await log("⚠ 数据链接 \(path) 对应应用只迁移了应用（迁移范围已记录），数据未动。")
                    notice("datascope|\(path)",
                           "\(ownerRec?.name ?? ownerMarker?.appName ?? e) 只迁移了应用，数据留在内置盘，一键修复未动它的数据。")
                    continue
                }
                let cands = dataMarkers.filter { $0.marker.sourcePath == path }.map(\.target)
                if cands.count == 1, autoFix, relink(source: path, newTarget: cands[0]) {
                    await log("✓ 数据链接已修复：\(path) → \(cands[0])")
                    notices.append("数据链接已自动修复：\(e)。")
                } else {
                    await log("⚠ 数据链接断了：\(path) → \(target)，候选 \(cands.count) 个，未自动处理。")
                    notice("databroken|\(path)|\(target)",
                           "数据链接断了：\(e)，外置数据找不到，未自动处理。")
                }
            }
        }
        // Data topped / ran back internal: real folder back in place while
        // a migration record says the data belongs on the external disk.
        // reconcileDataRecord decides per record: empty side may be
        // replaced automatically; both sides holding data merge
        // complete into one on the external disk (unique files all
        // kept, same-name newer wins, local keeps nothing).
        // Symlink sources are handled by the broken-link scan above.
        var toppedSeen = Set<String>()
        func checkDataTopped(source: String, target: String, name: String, bundleID: String,
                             confidence: String, leaveMarker: Bool) async {
            guard (!FS.isSymlink(source)
                    || FS.containerKind(forPath: source) != nil),
                  !toppedSeen.contains(source) else { return }
            // STRICT scope: app-only migration -> data is never moved
            // back out by repair, whatever stale record/marker says.
            if scopeBlocksData(appName: name, bundleID: bundleID, records: records) {
                toppedSeen.insert(source)
                await log("⚠ \(name) 只迁移了应用（迁移范围已记录），数据留在内置盘，一键修复未动它的数据：\(source)")
                notice("datascope|\(source)",
                       "\(name) 只迁移了应用，数据留在内置盘，一键修复未动它的数据。")
                return
            }
            toppedSeen.insert(source)
            let r = await reconcileDataRecord(name: name, bundleID: bundleID,
                                              source: source, target: target,
                                              autoFix: autoFix, running: running,
                                              confidence: confidence,
                                              leaveMarker: leaveMarker)
            if r.status == "ok" { return }
            await log(r.message)
            if r.status == "fixed" {
                notices.append(r.message)
            } else {
                notice("datareconcile|\(source)|\(FS.allocatedSize(source))|\(FS.allocatedSize(target))",
                       r.message)
            }
        }
        for r in records where r.kind == "数据" {
            await checkDataTopped(source: r.sourcePath, target: r.targetPath,
                                  name: r.name, bundleID: r.bundleID,
                                  confidence: r.confidence ?? "guessed",
                                  leaveMarker: r.leaveMarker != false)
        }
        for (target, m) in dataMarkers {
            await checkDataTopped(source: m.sourcePath, target: target,
                                  name: m.appName, bundleID: m.bundleID,
                                  confidence: m.confidence, leaveMarker: true)
        }
        // Half-finished data migration: external copy, no marker/record,
        // source still real. Report only.
        let kindDirs = ["Containers": "\(home)/Library/Containers",
                        "GroupContainers": "\(home)/Library/Group Containers",
                        "AppSupport": "\(home)/Library/Application Support",
                            "Caches": "\(home)/Library/Caches",
                            "Logs": "\(home)/Library/Logs",
                            "WebKit": "\(home)/Library/WebKit",
                            "HTTPStorages": "\(home)/Library/HTTPStorages",
                            "SavedState": "\(home)/Library/Saved Application State"]
        for extData in extDataFolders {
        for appDir in (try? fm.contentsOfDirectory(atPath: extData)) ?? [] {
            let ad = "\(extData)/\(appDir)"
            for sub in (try? fm.contentsOfDirectory(atPath: ad)) ?? [] {
                for (kind, dir) in kindDirs where sub.hasPrefix(kind + "-") {
                    let base = String(sub.dropFirst(kind.count + 1))
                    let source = "\(dir)/\(base)"
                    let target = "\(ad)/\(sub)"
                    guard FS.exists(source), !FS.isSymlink(source),
                          FS.containerMigratedTarget(kind: kind, path: source) != target,
                          !(FS.containerKind(forPath: source) != nil
                            && FS.containerEmptySkeleton(kind: kind,
                                                         src: source,
                                                         dest: target)),
                          FS.readMarker(target: target, kind: "数据") == nil,
                          !records.contains(where: { $0.kind == "数据" && $0.targetPath == target })
                    else { continue }
                    await log("⚠ 疑似数据迁移中断双份：\(source) 与 \(target)，未自动处理。")
                    notice("datahalf|\(target)",
                           "疑似数据迁移中断双份：\(appDir)/\(sub)，未自动处理，确认后手动删一份。")
                }
            }
        }
        }

        // 3b) Link deleted entirely: source missing, external copy intact
        //     -> recreate the symlink (nothing to lose).
        for r in records where r.kind == "应用" && !FS.exists(r.sourcePath) && FS.exists(r.targetPath) {
            if autoFix, relink(source: r.sourcePath, newTarget: r.targetPath) {
                await log("✓ \(r.name) 链接被删，已重建：\(r.sourcePath) → \(r.targetPath)")
                notices.append("\(r.name) 链接已自动重建。")
            } else if !autoFix {
                await log("⚠ \(r.name) 链接没了，外置副本在 \(r.targetPath)，自动处理已关闭，未重建。")
                notice("linkgone|\(r.sourcePath)", "\(r.name) 链接没了，未自动重建。")
            }
        }

        // 4) Marker backfill + scope sync for healthy migrated apps/data:
        //    a missing marker is rewritten, and a marker without the
        //    recorded migration scope gets it filled in (app+data vs
        //    app-only), so repair can honour the scope from the marker
        //    alone if records are ever lost.
        var markersFixed = 0
        for r in records where (FS.linkTarget(r.sourcePath) == r.targetPath
                || (FS.containerKind(forPath: r.sourcePath).map {
                        FS.containerMigratedTarget(kind: $0, path: r.sourcePath)
                    } ?? nil) == r.targetPath
                || (FS.containerKind(forPath: r.sourcePath).map {
                        FS.containerEmptySkeleton(kind: $0, src: r.sourcePath,
                                                  dest: r.targetPath)
                    } ?? false))
            && FS.exists(r.targetPath) && r.leaveMarker != false {
            let scope: Bool = r.kind == "数据" ? true
                : (r.dataScope ?? records.contains {
                    $0.kind == "数据" && !$0.bundleID.isEmpty
                        && $0.bundleID.lowercased() == r.bundleID.lowercased() })
            let existing = FS.readMarker(target: r.targetPath, kind: r.kind)
            guard existing == nil || existing?.dataScope != scope else { continue }
            if FS.writeMarker(target: r.targetPath, kind: r.kind, bundleID: r.bundleID,
                              appName: r.name, sourcePath: r.sourcePath,
                              confidence: r.confidence ?? "guessed",
                              dataScope: scope,
                              dataPairs: r.dataPairs ?? existing?.dataPairs) {
                markersFixed += 1
            }
        }
        if markersFixed > 0 {
            await log("✓ 补写/更新记号文件 \(markersFixed) 个（记号文件夹 .papack-markers，含迁移范围）。")
            notices.append("已补写/更新记号文件 \(markersFixed) 个（在记号文件夹 .papack-markers 里，含迁移范围）。")
        }

        // 5) No-record/no-marker duplicate apps: interrupted migration or
        //    intentional two copies (e.g. OpenMTP). Report only, never touch.
        for extApps in extAppFolders {
        for e in (try? fm.contentsOfDirectory(atPath: extApps)) ?? [] where e.hasSuffix(".app") {
            let target = "\(extApps)/\(e)"
            guard !FS.isSymlink(target),
                  FS.readMarker(target: target, kind: "应用") == nil else { continue }
            for root in ["/Applications", "\(home)/Applications"] {
                let source = "\(root)/\(e)"
                guard FS.exists(source), !FS.isSymlink(source),
                      !records.contains(where: { $0.kind == "应用" && $0.sourcePath == source })
                else { continue }
                let bidT = FS.bundleID(ofApp: target), bidS = FS.bundleID(ofApp: source)
                guard !bidT.isEmpty, bidT.lowercased() == bidS.lowercased() else { continue }
                await log("⚠ \(e) 内外双份且无迁移记录（疑似迁移中断，或手动复制的第二份）：\(source) 与 \(target)，未自动处理。")
                notice("appdup|\(source)|\(FS.appVersion(ofApp: source).0)|\(FS.appVersion(ofApp: target).0)",
                       "\(e) 内外双份且无迁移记录，未自动处理，已列入「待处理」待确认。")
            }
        }
        }

        // 6) 合盘: app on one disk, its data on another (2026-12-20
        //    ZCode app on Disk, data left on NAS). Data follows the
        //    app to the app's disk; never leave a split behind.
        //    App-only scope is honoured strictly (data untouched).
        for appRec in records where appRec.kind == "应用"
            && FS.exists(appRec.targetPath)
            && FS.linkTarget(appRec.sourcePath) == appRec.targetPath {
            guard let profile = profiles.first(where: {
                appRec.targetPath.hasPrefix($0.appFolder + "/")
            }) else { continue }
            if scopeBlocksData(appName: appRec.name,
                               bundleID: appRec.bundleID, records: records) {
                continue
            }
            let split = records.filter { r in
                r.kind == "数据"
                    && ((!appRec.bundleID.isEmpty && !r.bundleID.isEmpty
                         && r.bundleID.lowercased()
                             == appRec.bundleID.lowercased())
                        || (appRec.bundleID.isEmpty && r.name == appRec.name))
                    && !r.targetPath.hasPrefix(profile.dataFolder + "/")
                    && FS.exists(r.targetPath)
            }
            for r in split {
                let kind: String
                if r.sourcePath.contains("/Library/Group Containers/") {
                    kind = "GroupContainers"
                } else if r.sourcePath.contains("/Library/Containers/") {
                    kind = "Containers"
                } else if r.sourcePath.contains("/Library/Caches/") {
                    kind = "Caches"
                } else if r.sourcePath.contains("/Library/Logs/") {
                    kind = "Logs"
                } else if r.sourcePath.contains("/Library/WebKit/") {
                    kind = "WebKit"
                } else if r.sourcePath.contains("/Library/HTTPStorages/") {
                    kind = "HTTPStorages"
                } else if r.sourcePath.contains(
                    "/Library/Saved Application State/") {
                    kind = "SavedState"
                } else { kind = "AppSupport" }
                let live = FS.containerKind(forPath: r.sourcePath).map {
                    FS.containerMigratedTarget(kind: $0, path: r.sourcePath)
                } ?? FS.linkTarget(r.sourcePath)
                guard live == r.targetPath
                        || (FS.containerKind(forPath: r.sourcePath).map {
                            FS.containerEmptySkeleton(kind: $0,
                                                      src: r.sourcePath,
                                                      dest: r.targetPath)
                        } ?? false) else {
                    await log("⚠ \(appRec.name) 数据分盘（应用在「\(profile.name)」，数据在 \(r.targetPath)），但链接与记录不一致，未自动合盘。")
                    notice("splitmismatch|\(r.sourcePath)",
                           "\(appRec.name) 数据分盘且链接与记录不一致，未自动合盘，详见日志。")
                    continue
                }
                if !appRec.bundleID.isEmpty
                    && running.contains(appRec.bundleID.lowercased()) {
                    await log("⚠ \(appRec.name) 数据分盘（应用在「\(profile.name)」，数据在 \(r.targetPath)），应用正在运行，未合盘。退出应用后点一键修复自动合盘。")
                    notice("splitrunning|\(r.sourcePath)",
                           "\(appRec.name) 数据分盘，应用正在运行，未合盘。退出后点一键修复。")
                    continue
                }
                guard autoFix else {
                    await log("⚠ \(appRec.name) 数据分盘（应用在「\(profile.name)」，数据在 \(r.targetPath)）。自动处理已关闭，未合盘。")
                    notice("split|\(r.sourcePath)",
                           "\(appRec.name) 数据分盘，未自动合盘。点一键修复合到应用那块盘。")
                    continue
                }
                let item = DataItem(
                    name: (r.sourcePath as NSString).lastPathComponent,
                    path: r.sourcePath, kind: kind, appName: appRec.name,
                    bundleID: r.bundleID, size: r.size, migrated: true,
                    linkTarget: r.targetPath,
                    confidence: r.confidence ?? "guessed")
                if await relocateMigratedData(
                    item, appName: appRec.name,
                    extData: profile.dataFolder, running: running,
                    leaveMarker: r.leaveMarker != false) {
                    _ = FS.removeExternalClean(target: r.targetPath,
                                               kind: "数据")
                    let cleaned = !FS.exists(r.targetPath)
                    await log(cleaned
                        ? "✓ \(appRec.name) 数据已合盘到「\(profile.name)」（\(profile.dataFolder)/\(appRec.name)），原盘副本已清理，应用与数据同一块盘。"
                        : "⚠ \(appRec.name) 数据已合盘到「\(profile.name)」，但原盘副本清理不掉（\(r.targetPath)），活数据在新盘，可手动删原盘那份。")
                    notices.append(cleaned
                        ? "\(appRec.name) 数据已合盘到「\(profile.name)」，与应用同一块盘，原盘副本已清理。"
                        : "\(appRec.name) 数据已合盘到「\(profile.name)」，原盘副本清理不掉，可手动删。")
                } else {
                    notice("splitfail|\(r.sourcePath)",
                           "\(appRec.name) 数据合盘失败，原盘数据保留，详见日志。")
                }
            }
        }
        return notices
    }


    /// Reconcile ONE migrated-data record against reality. This is the
    /// data half of update handling: an update may install the app back
    /// internal AND the app may then recreate its data folder internal
    /// (link topped by a real folder), or the data may end up internal
    /// while the external copy is empty/gone. Rules, never violated:
    /// - a side holding real data is never permanently deleted or merged;
    /// - only an effectively-empty side (no real files: marker/.DS_Store/
    ///   container metadata/empty skeleton dirs) may be replaced outright;
    /// - both sides have data (update pulled data back internal): the
    ///   newer side becomes the live external copy, the older side goes
    ///   to Trash whole (recoverable, never merged, never rm'd);
    /// - app running -> report only, never touch, never close the app.
    /// Returns (status, message): ok / fixed / prompt.
    nonisolated func reconcileDataRecord(name: String, bundleID: String,
                                         source: String, target: String,
                                         autoFix: Bool,
                                         running: Set<String>,
                                         confidence: String = "guessed",
                                         leaveMarker: Bool = true) async -> (status: String, message: String) {
        let fm = FileManager.default
        let label = "\(name) 数据（\((source as NSString).lastPathComponent)）"
        func relink() -> Bool {
            // Source already removed by caller (trashed empty/duplicate).
            // lstat guard: never replace a real folder that appeared.
            if FS.exists(source), !FS.isSymlink(source) { return false }
            if FS.isSymlink(source) { _ = try? fm.removeItem(atPath: source) }
            if (try? fm.createSymbolicLink(atPath: source, withDestinationPath: target)) != nil {
                return FS.linkTarget(source) == target
            }
            let script = "ln -s \(FS.shellQuote(target)) \(FS.shellQuote(source))"
            return FS.adminShell(script).0 && FS.linkTarget(source) == target
        }
        func finishFixed(_ what: String) -> (String, String) {
            if leaveMarker, FS.readMarker(target: target, kind: "数据") == nil {
                _ = FS.writeMarker(target: target, kind: "数据", bundleID: bundleID,
                                   appName: name, sourcePath: source,
                                   confidence: confidence, dataScope: true)
            }
            return ("fixed", "✓ \(label)\(what)，链接已恢复 → \(target)。")
        }
        // Sandbox container: skeleton+child-links is the healthy form.
        // Legacy whole-container symlink breaks app launch
        // (containermanagerd integrity) -> convert to skeleton.
        if let ckind = FS.containerKind(forPath: source), FS.exists(target) {
            let runningNow = !bundleID.isEmpty && running.contains(bundleID.lowercased())
            if !FS.isSymlink(source), FS.exists(source),
               !FS.containerHasRealChildren(kind: ckind, root: source) {
                // No real local children: either an empty skeleton
                // container (nothing migrated yet, nothing to merge
                // -- healthy, never a "double"), or the child links
                // were lost while external data exists (relink).
                if !FS.containerHasRealChildren(kind: ckind, root: target) {
                    return ("ok", "✓ \(label)容器骨架完好（暂无数据子项）。")
                }
                if FS.containerMigratedTarget(kind: ckind, path: source)
                    == target {
                    return ("ok", "✓ \(label)容器骨架完好，数据子项在外置盘。")
                }
                if runningNow {
                    return ("prompt", "⚠ \(label)数据子项链接没了，但应用正在运行，未动。退出应用后重开 Papack 自动恢复。")
                }
                guard autoFix else {
                    return ("prompt", "⚠ \(label)数据子项链接没了，外置数据完好。「更新后自动迁移」未勾选，未自动恢复。")
                }
                if FS.containerLinkChildren(kind: ckind, src: source,
                                            dest: target) {
                    return ("fixed", "✓ \(label)数据子项链接已恢复，数据在外置盘。")
                }
                return ("prompt", "⚠ \(label)数据子项链接恢复失败，外置数据在 \(target)，未丢。")
            }
            if !FS.isSymlink(source),
               FS.containerMigratedTarget(kind: ckind, path: source) == target {
                // Skeleton + child links, but real local children may
                // sit beside the links (update/app wrote data back
                // locally): merge them out so local keeps nothing
                // but the skeleton, same-name newer wins.
                if !FS.containerHasLocalChildren(kind: ckind, src: source,
                                                 dest: target) {
                    return ("ok", "✓ \(label)容器骨架完好，数据子项在外置盘。")
                }
                if runningNow {
                    return ("prompt", "⚠ \(label)本地还有数据子项未合并到外置盘，但应用正在运行，未动。退出应用后重开 Papack 自动合并。")
                }
                guard autoFix else {
                    return ("prompt", "⚠ \(label)本地还有数据子项未合并到外置盘。「更新后自动迁移」未勾选，未自动合并。")
                }
                if FS.containerMergeLocalChildren(kind: ckind, src: source,
                                                  dest: target),
                   FS.containerLinkChildren(kind: ckind, src: source,
                                            dest: target) {
                    return ("fixed", "✓ \(label)本地数据已与外置数据完整合并成一份（独有的都保留，同名选较新的），本地只剩容器骨架，数据全在外置盘。")
                }
                return ("prompt", "⚠ \(label)本地数据合并到外置盘失败，本地数据未删，两边都在，可重试。")
            }
            if FS.isSymlink(source), FS.linkTarget(source) == target {
                if runningNow {
                    return ("prompt", "⚠ \(label)是旧版整容器链接（沙盒完整性会让应用打不开），但应用正在运行，未动。退出应用后点一键修复自动改骨架+子项链接。")
                }
                guard autoFix else {
                    return ("prompt", "⚠ \(label)是旧版整容器链接（沙盒完整性会让应用打不开）。勾选「更新后自动迁移」或点一键修复，自动改容器骨架+子项链接。")
                }
                if FS.containerMakeSkeleton(kind: ckind, src: source, dest: target) {
                    return ("fixed", "✓ \(label)旧版整容器链接已改容器骨架+子项链接，应用可正常打开，数据在外置盘。")
                }
                return ("prompt", "⚠ \(label)整容器链接改骨架失败，外置数据在 \(target)，未丢。")
            }
            if !FS.exists(source) && !FS.isSymlink(source) {
                if runningNow || !autoFix {
                    return ("prompt", "⚠ \(label)容器原位置没了，外置数据在 \(target)，未自动重建骨架。")
                }
                if FS.containerMakeSkeleton(kind: ckind, src: source, dest: target) {
                    return ("fixed", "✓ \(label)容器骨架已重建，数据子项链接恢复 → \(target)。")
                }
                return ("prompt", "⚠ \(label)容器骨架重建失败，外置数据在 \(target)，未丢。")
            }
        }
        // Source is a symlink: healthy, repointed, or broken (broken-link
        // search lives in checkHealth; here we only report).
        if let link = FS.linkTarget(source) {
            if link == target && FS.exists(target) {
                return ("ok", "✓ \(label)链接完好，数据在外置盘。")
            }
            if FS.exists(link) {
                return ("prompt", "⚠ \(label)链接指向别处（\(link)），与迁移记录（\(target)）不一致，未动。确认后手动处理。")
            }
            return ("prompt", "⚠ \(label)链接断了（→ \(link) 不存在），未动。接上外置盘或检查数据位置。")
        }
        let runningApp = !bundleID.isEmpty && running.contains(bundleID.lowercased())
        // Source missing entirely.
        if !FS.exists(source) {
            guard FS.exists(target) else {
                return ("prompt", "⚠ \(label)原位置和外置副本都不存在，未动。")
            }
            if runningApp {
                return ("prompt", "⚠ \(label)链接没了且应用正在运行，未动。退出应用后重开 Papack 自动重建。")
            }
            if autoFix && relink() {
                return finishFixed("链接被删，已重建")
            }
            return ("prompt", "⚠ \(label)链接没了，外置数据在 \(target)，未自动重建。")
        }
        // Source is a real folder again: data ran back internal (or the
        // link was topped). Decide by what each side actually holds.
        let srcData = FS.hasRealData(source)
        if runningApp {
            return ("prompt", "⚠ \(label)已回到内置盘原位置，但应用正在运行，未动，也不会擅自关闭它。退出应用后重开 Papack 自动处理。")
        }
        if !FS.exists(target) {
            // External copy gone. Internal side is the only data: migrate
            // it back out (copy + verify first; internal original goes to
            // Trash only after the external copy is verified).
            guard srcData else {
                return ("prompt", "⚠ \(label)原位置是空文件夹、外置副本也不存在，未动。")
            }
            guard FS.volumeMounted(forPath: target) else {
                return ("prompt", "⚠ \(label)已回到内置盘，外置盘没接上（\(target)），未动。接上盘重开 Papack 自动迁回。")
            }
            guard autoFix else {
                return ("prompt", "⚠ \(label)已回到内置盘，外置副本不存在。「更新后自动迁移」未勾选，未自动迁回。")
            }
            return await migrateDataBack(name: name, bundleID: bundleID,
                                         source: source, target: target,
                                         archiveTarget: false,
                                         confidence: confidence,
                                         leaveMarker: leaveMarker)
        }
        let tgtData = FS.hasRealData(target)
        if !srcData {
            // Empty/skeleton folder topped the link; external holds data.
            guard autoFix else {
                return ("prompt", "⚠ \(label)原位置被空文件夹顶掉，外置数据完好。「更新后自动迁移」未勾选，未自动恢复链接。")
            }
            if let ckind = FS.containerKind(forPath: source) {
                if FS.containerLinkChildren(kind: ckind, src: source, dest: target) {
                    return finishFixed("原位置被空骨架顶掉，已恢复子项链接")
                }
                return ("prompt", "⚠ \(label)容器子项链接恢复失败。外置数据在 \(target)，未丢。")
            }
            let (ok, msg) = FS.trashItem(source)
            guard ok else {
                return ("prompt", "⚠ \(label)空文件夹移入废纸篓失败: \(msg)，未动。")
            }
            if relink() {
                return finishFixed("原位置被空文件夹顶掉（空文件夹在废纸篓），已恢复")
            }
            return ("prompt", "⚠ \(label)空文件夹已移入废纸篓，但链接恢复失败。外置数据在 \(target)，未丢。")
        }
        if srcData && !tgtData {
            // Data ran back internal and the external copy is empty:
            // safe to migrate back out, nothing external to lose.
            guard autoFix else {
                return ("prompt", "⚠ \(label)已回到内置盘，外置副本是空的。「更新后自动迁移」未勾选，未自动迁回。")
            }
            return await migrateDataBack(name: name, bundleID: bundleID,
                                         source: source, target: target,
                                         archiveTarget: true,
                                         confidence: confidence,
                                         leaveMarker: leaveMarker)
        }
        // Both sides hold real data: the update pulled data back to
        // the internal disk while the external copy still exists.
        // Merge them COMPLETE into one on the external disk:
        // local-only and external-only files are all kept, same-name
        // files keep the newer one (older to Trash, recoverable).
        // Same-name is never a failure. Local is removed + relinked
        // only after the merge verifies, so local keeps nothing and
        // any failure leaves local data intact for a retry.
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let srcDate = FS.newestMtime(source)
        let tgtDate = FS.newestMtime(target)
        let srcM = srcDate.map { df.string(from: $0) } ?? "未知"
        let tgtM = tgtDate.map { df.string(from: $0) } ?? "未知"
        let sizes = "内置 \(FS.fmtSize(FS.allocatedSize(source)))（最新修改 \(srcM)），外置 \(FS.fmtSize(FS.allocatedSize(target)))（最新修改 \(tgtM)）"
        guard autoFix else {
            return ("prompt",
                "⚠ \(label)双份：\(sizes)。「更新后自动迁移」未勾选，未自动处理。勾选后重开 Papack 或点一键修复，本地与外置数据会完整合并成一份迁回外置盘（独有的都保留，同名选较新的），本地不留。")
        }
        if let ckind = FS.containerKind(forPath: source) {
            if FS.containerMergeLocalChildren(kind: ckind, src: source,
                                              dest: target),
               FS.containerLinkChildren(kind: ckind, src: source,
                                        dest: target) {
                return ("fixed", "✓ \(label)双份（\(sizes)）已完整合并成一份到外置盘（独有的都保留，同名选较新的），本地只剩容器骨架，数据全在外置盘。")
            }
            return ("prompt", "⚠ \(label)双份合并失败，本地数据未删，两边都在，可重试。")
        }
        guard FS.mergeLocalIntoExternal(local: source, ext: target) else {
            return ("prompt", "⚠ \(label)双份合并失败，本地数据未删，两边都在，可重试。")
        }
        // Merged copy is complete on the external disk: local
        // original to Trash (recoverable), restore the link. Local
        // keeps nothing.
        let (trashed, trashMsg) = FS.trashItem(source)
        guard trashed else {
            return ("prompt", "⚠ \(label)已合并到外置盘，但本地原件移入废纸篓失败: \(trashMsg)。合并结果在外置盘，本地那份确认后可手动删。")
        }
        if relink() {
            return finishFixed("双份（\(sizes)）已完整合并成一份到外置盘（独有的都保留，同名选较新的），本地不留")
        }
        return ("prompt", "⚠ \(label)已合并到外置盘，但链接恢复失败。合并数据在 \(target)，未丢。")
    }

    /// Copy internal data back to its recorded external target, verify,
    /// then trash the internal original and restore the symlink. The
    /// internal original is touched only after the external copy verifies;
    /// any earlier failure leaves it exactly as it was.
    nonisolated private func migrateDataBack(name: String, bundleID: String,
                                             source: String, target: String,
                                             archiveTarget: Bool,
                                             bothSides: String = "",
                                             confidence: String = "guessed",
                                             leaveMarker: Bool = true) async -> (status: String, message: String) {
        let fm = FileManager.default
        let label = "\(name) 数据（\((source as NSString).lastPathComponent)）"
        let srcSize = FS.allocatedSize(source)
        let srcCount = FS.realFileCount(source)
        let parent = (target as NSString).deletingLastPathComponent
        let free = FS.freeSpace(at: parent)
        if free > 0 && srcSize > free {
            return ("prompt", "⚠ \(label)已回到内置盘，但外置空间不足（需 \(FS.fmtSize(srcSize))，剩 \(FS.fmtSize(free))），未迁回，内置数据未动。")
        }
        do { try fm.createDirectory(atPath: parent, withIntermediateDirectories: true) }
        catch {
            return ("prompt", "⚠ \(label)外置文件夹不可用: \(error.localizedDescription)，未迁回，内置数据未动。")
        }
        let tmp = target + ".papack-new"
        _ = FS.removeItem(tmp)
        let (copied, copyMsg) = FS.dittoCopy(from: source, to: tmp)
        guard copied, FS.realFileCount(tmp) == srcCount,
              srcSize == 0 || FS.allocatedSize(tmp) >= srcSize * 9 / 10,
              FS.sampledContentMatches(source, tmp) else {
            _ = FS.removeItem(tmp)
            return ("prompt", "⚠ \(label)迁回外置盘复制/验证失败: \(copyMsg)。内置数据未动。")
        }
        if archiveTarget {
            // External side is empty: the verified new copy is
            // already staged in tmp, so archive the empty external
            // side to Trash (recoverable, never rm'd) to make room.
            // (Both-sides duplicates merge instead — see
            // reconcileDataRecord — and never reach here.)
            let (ok, msg) = FS.trashItem(target)
            guard ok else {
                _ = FS.removeItem(tmp)
                return ("prompt", "⚠ \(label)外置旧副本移入废纸篓失败: \(msg)。内置数据未动，两边都在。")
            }
        }
        do { try fm.moveItem(atPath: tmp, toPath: target) }
        catch {
            return ("prompt", "⚠ \(label)外置副本就位失败: \(error.localizedDescription)。数据在内置盘和 \(tmp)，未丢。")
        }
        if leaveMarker, FS.readMarker(target: target, kind: "数据") == nil {
            _ = FS.writeMarker(target: target, kind: "数据", bundleID: bundleID,
                               appName: name, sourcePath: source,
                               confidence: confidence, dataScope: true)
        }
        // Sandbox container: skeleton stays local, children link out.
        if let ckind = FS.containerKind(forPath: source) {
            if FS.containerLinkChildren(kind: ckind, src: source, dest: target) {
                return ("fixed", bothSides.isEmpty
                    ? "✓ \(label)已自动迁回外置盘（容器骨架留本机，数据子项链接外置），应用可正常打开。"
                    : "✓ \(label)双份（\(bothSides)），内置较新，已自动迁回外置盘，已合并成一份，容器子项链接已恢复。")
            }
            return ("prompt", "⚠ \(label)已迁回外置盘（\(target)），但容器子项链接失败。数据未丢。")
        }
        // External copy verified in place: internal original to Trash
        // (recoverable), then restore the symlink.
        let (trashed, trashMsg) = FS.trashItem(source)
        guard trashed else {
            return ("prompt", "⚠ \(label)已复制回外置盘，但内置原件移入废纸篓失败: \(trashMsg)。现在双份，未删任何一边，确认后手动处理内置那份。")
        }
        if (try? fm.createSymbolicLink(atPath: source, withDestinationPath: target)) != nil,
           FS.linkTarget(source) == target {
            return ("fixed", bothSides.isEmpty
                ? "✓ \(label)已回到内置盘、外置为空，已自动迁回外置盘（内置原件在废纸篓），链接已恢复 → \(target)。"
                : "✓ \(label)双份（\(bothSides)），内置较新，已自动迁回外置盘，已合并成一份，链接已恢复 → \(target)。")
        }
        let script = "ln -s \(FS.shellQuote(target)) \(FS.shellQuote(source))"
        if FS.adminShell(script).0 && FS.linkTarget(source) == target {
            return ("fixed", bothSides.isEmpty
                ? "✓ \(label)已自动迁回外置盘，链接已恢复 → \(target)。"
                : "✓ \(label)双份（\(bothSides)），内置较新，已自动迁回外置盘，已合并成一份，链接已恢复 → \(target)。")
        }
        return ("prompt", "⚠ \(label)已迁回外置盘（\(target)），但链接恢复失败。数据未丢，手动建链接或重开 Papack 再试。")
    }

    /// Data half of update handling for one app, following the ORIGINAL
    /// migration choice: if the app was migrated with its data (data
    /// records/markers exist), every recorded data folder is reconciled
    /// so the data stays external; if only the app was migrated, data is
    /// not touched at all. Returns log/notice lines.
    nonisolated func reconcileAppData(appName: String, bundleID: String,
                                      records: [MigrationRecord], extDataFolders: [String],
                                      autoFix: Bool,
                                      running: Set<String>) async -> [String] {
        // STRICT scope: recorded app-only -> data never touched, even
        // if a stale data record/marker exists.
        if scopeBlocksData(appName: appName, bundleID: bundleID, records: records) {
            return ["\(appName) 只迁移了应用（迁移范围已记录），数据留在内置盘，未动。"]
        }
        var seen = Set<String>()
        var todo: [(name: String, bundleID: String, source: String, target: String, confidence: String, leaveMarker: Bool)] = []
        for r in records where r.kind == "数据" {
            let match = (!bundleID.isEmpty && !r.bundleID.isEmpty
                         && r.bundleID.lowercased() == bundleID.lowercased())
                || (r.bundleID.isEmpty && r.name == appName)
            guard match, !seen.contains(r.sourcePath) else { continue }
            seen.insert(r.sourcePath)
            todo.append((r.name, r.bundleID.isEmpty ? bundleID : r.bundleID,
                         r.sourcePath, r.targetPath, r.confidence ?? "guessed",
                         r.leaveMarker != false))
        }
        // Marker files (records may be lost): <App>/<Kind>-<base> and
        // bare <bundleID> layouts under the external data folder.
        let fm = FileManager.default
        for extData in extDataFolders {
        for appDir in (try? fm.contentsOfDirectory(atPath: extData)) ?? [] {
            let ad = "\(extData)/\(appDir)"
            var targets = [ad]
            for sub in (try? fm.contentsOfDirectory(atPath: ad)) ?? [] {
                targets.append("\(ad)/\(sub)")
            }
            for t in targets {
                guard let m = FS.readMarker(target: t, kind: "数据") else { continue }
                let match = (!bundleID.isEmpty && !m.bundleID.isEmpty
                             && m.bundleID.lowercased() == bundleID.lowercased())
                    || (m.bundleID.isEmpty && m.appName == appName)
                guard match, !seen.contains(m.sourcePath) else { continue }
                seen.insert(m.sourcePath)
                todo.append((m.appName, m.bundleID.isEmpty ? bundleID : m.bundleID,
                             m.sourcePath, t, m.confidence, true))
            }
        }
        }
        // Scope says app+data but data records/markers are gone: fall
        // back to the data pairs recorded on the app record/marker.
        if todo.isEmpty,
           explicitDataScope(appName: appName, bundleID: bundleID,
                             records: records) == true {
            let appRec = records.first {
                $0.kind == "应用"
                    && ((!bundleID.isEmpty && !$0.bundleID.isEmpty
                         && $0.bundleID.lowercased() == bundleID.lowercased())
                        || (bundleID.isEmpty && $0.name == appName))
            }
            // Empty recorded pairs (legacy record) must not short-
            // circuit the marker fallback.
            let recordedPairs = appRec?.dataPairs.flatMap {
                $0.isEmpty ? nil : $0
            }
            let pairs = recordedPairs
                ?? appRec.flatMap { FS.readMarker(target: $0.targetPath, kind: "应用")?.dataPairs }
                ?? []
            for pair in pairs {
                let parts = pair.split(separator: "\t", maxSplits: 1).map(String.init)
                guard parts.count == 2, !seen.contains(parts[0]) else { continue }
                seen.insert(parts[0])
                todo.append((appName, bundleID, parts[0], parts[1],
                             "guessed", appRec?.leaveMarker != false))
            }
        }
        if todo.isEmpty {
            return ["\(appName) 没有数据迁移记录，按只迁移应用处理，数据未动。"]
        }
        var out: [String] = []
        for d in todo {
            let r = await reconcileDataRecord(name: d.name, bundleID: d.bundleID,
                                              source: d.source, target: d.target,
                                              autoFix: autoFix, running: running,
                                              confidence: d.confidence,
                                              leaveMarker: d.leaveMarker)
            out.append(r.message)
        }
        return out
    }

    /// Runs off-main during refresh (only when armed by UI launch or CLI).
    /// Publishes every duplicate to `pendingUpdates` for the 待处理 tab.
    /// Auto-fix only when 「更新后自动迁移」 is ticked (default on); unticked
    /// means report-only (tab + popup), never touch. Running apps are
    /// reported and NEVER closed by us. Every auto/manual attempt is
    /// recorded in updateHistory, shown in 迁移记录.
    nonisolated func checkUpdatedDuplicates(records: [MigrationRecord],
                                            profiles: [DiskProfile],
                                            autoFix: Bool) async -> [String] {
        // Duplicates are found per record/marker target, so an app
        // returns to the disk it was migrated to, not the active one.
        let dups = findUpdatedDuplicates(records: records,
                                         extAppFolders: profiles.map(\.appFolder))
        let extDataFolders = profiles.map(\.dataFolder)
        let running = await MainActor.run { self.runningBundleIDs() }
        var notices: [String] = []
        var items: [UpdatePendingItem] = []
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        // Popup once per launch/session per duplicate; the tab always shows it.
        func sessionNotice(_ sig: String, _ text: String) async {
            let first = await MainActor.run { self.sessionNotifiedUpdates.insert(sig).inserted }
            if first { notices.append(text) }
        }
        for dup in dups {
            let newVer = FS.appVersion(ofApp: dup.sourcePath)
            let oldVer = FS.appVersion(ofApp: dup.targetPath)
            let sig = "\(dup.sourcePath)|\(newVer.0).\(newVer.1)|\(oldVer.0).\(oldVer.1)|\(autoFix)"
            func item(_ status: String, _ detail: String) -> UpdatePendingItem {
                UpdatePendingItem(name: dup.name, bundleID: dup.bundleID,
                                  sourcePath: dup.sourcePath, targetPath: dup.targetPath,
                                  internalVersion: newVer.0, externalVersion: oldVer.0,
                                  status: status, detail: detail)
            }
            if FS.isNewerVersion(oldVer, than: newVer) {
                let dataMsgs = await reconcileAppData(appName: dup.name, bundleID: dup.bundleID,
                                                      records: records, extDataFolders: extDataFolders,
                                                      autoFix: autoFix, running: running)
                for m in dataMsgs { await log("  " + m) }
                let dataNote = dataMsgs.filter { !$0.hasPrefix("✓") }.joined(separator: " ")
                items.append(item("olderInternal",
                    "内置盘是旧版 \(newVer.0)，外置盘是新版 \(oldVer.0)。未自动处理；确认不用内置旧版后，点「删内置旧版」移入废纸篓并恢复链接。" + (dataNote.isEmpty ? "" : " " + dataNote)))
                await log("⚠ \(dup.name)：内置盘有一份旧版（\(newVer.0)），外置盘是新版（\(oldVer.0)），未动。在「待处理」里确认后可删内置旧版。")
                await sessionNotice(sig, "\(dup.name)：内置旧版 \(newVer.0) 与外置新版 \(oldVer.0) 并存，未自动处理。详见左侧「待处理」。")
                continue
            }
            let sameVersion = !FS.isNewerVersion(newVer, than: oldVer)
            if running.contains(dup.bundleID.lowercased()) {
                let dataMsgs = await reconcileAppData(appName: dup.name, bundleID: dup.bundleID,
                                                      records: records, extDataFolders: extDataFolders,
                                                      autoFix: false, running: running)
                for m in dataMsgs { await log("  " + m) }
                let dataNote = dataMsgs.filter { !$0.hasPrefix("✓") }.joined(separator: " ")
                items.append(item("running",
                    "已更新到 \(newVer.0) 并装回内置盘（双份），但应用正在运行。未处理，也不会擅自关闭它；退出应用后点「立即迁移」，或重开 Papack 自动处理。" + (dataNote.isEmpty ? "" : " " + dataNote)))
                await log("⚠ \(dup.name) 已更新到 \(newVer.0) 并装回内置盘（双份），但应用正在运行，未处理，也不会擅自关闭。退出应用后在「待处理」点「立即迁移」，或重开 Papack 自动处理。")
                await sessionNotice(sig, "\(dup.name) 更新后变双份，但正在运行，未处理。退出应用后到左侧「待处理」点「立即迁移」。")
                continue
            }
            if FS.isNetworkPath(dup.targetPath),
               let blockMsg = FS.networkBundleBlockMessage(
                   dup.sourcePath, dup.name,
                   destFolder: (dup.targetPath as NSString)
                       .deletingLastPathComponent) {
                let dataMsgs = await reconcileAppData(appName: dup.name, bundleID: dup.bundleID,
                                                      records: records, extDataFolders: extDataFolders,
                                                      autoFix: false, running: running)
                for m in dataMsgs { await log("  " + m) }
                items.append(item("pending",
                    "已更新到 \(newVer.0) 并装回内置盘（双份，外置旧版 \(oldVer.0) 在 NAS）。" + blockMsg + " 新版留在本机，未自动迁回 NAS；建议把本体迁回本机管理，或改迁 USB 外置盘，数据可继续留在 NAS。"))
                await log("⚠ \(dup.name) 更新后变双份，但本体不能放 NAS，未迁回 NAS，新版留在本机。")
                await sessionNotice(sig, "\(dup.name)：本体不能放 NAS，新版留在本机，未自动迁回。详见左侧「待处理」。")
                continue
            }
            if !autoFix {
                let dataMsgs = await reconcileAppData(appName: dup.name, bundleID: dup.bundleID,
                                                      records: records, extDataFolders: extDataFolders,
                                                      autoFix: false, running: running)
                for m in dataMsgs { await log("  " + m) }
                let dataNote = dataMsgs.filter { !$0.hasPrefix("✓") }.joined(separator: " ")
                items.append(item("pending",
                    "已更新到 \(newVer.0) 并装回内置盘（双份，外置旧版 \(oldVer.0)）。「更新后自动迁移」未勾选，只提示不处理；点「立即迁移」手动处理，或勾选自动迁移后重开 Papack。" + (dataNote.isEmpty ? "" : " " + dataNote)))
                await log("⚠ \(dup.name) 已更新到 \(newVer.0) 并装回内置盘（双份，外置旧版 \(oldVer.0)）。「更新后自动迁移」未勾选，只提示不处理。在「待处理」里可手动迁移。")
                await sessionNotice(sig, "\(dup.name) 更新后变双份（新版 \(newVer.0) 在内置盘，外置旧版 \(oldVer.0)）。自动迁移未勾选，未处理。详见左侧「待处理」，可手动迁移。")
                continue
            }
            await log("— \(dup.name) 更新后变双份：内置新版 \(newVer.0)，外置旧版 \(oldVer.0)，自动处理…")
            let result = await fixOneDuplicate(dup, newVer: newVer, oldVer: oldVer,
                                               sameVersion: sameVersion)
            await log(result.1)
            // Data follows the original choice (app+data -> stays external,
            // checked per record; app-only -> untouched).
            let dataMsgs = await reconcileAppData(appName: dup.name, bundleID: dup.bundleID,
                                                  records: records, extDataFolders: extDataFolders,
                                                  autoFix: true, running: running)
            for m in dataMsgs { await log("  " + m) }
            let detail = ([result.1.trimmingCharacters(in: .whitespaces)] + dataMsgs)
                .joined(separator: "\n")
            await MainActor.run {
                self.addUpdateHistory(name: dup.name, bundleID: dup.bundleID,
                                      internalVersion: newVer.0, externalVersion: oldVer.0,
                                      status: result.0 ? "已自动迁移" : "处理失败",
                                      detail: detail)
            }
            if !result.0 {
                items.append(item("failed",
                    "自动处理失败：\(detail) 双份仍在，未丢数据，可点「立即迁移」重试。"))
            }
            notices.append((result.0
                ? ["\(dup.name) 新版 \(newVer.0) 已自动迁移到外置盘",
                   "旧版已移入废纸篓"] + dataMsgs
                   + ["记录在左侧「迁移记录」"]
                : ["\(dup.name) 自动处理失败",
                   "双份仍在，未丢数据",
                   "详见日志和左侧「待处理」"] + dataMsgs)
                .joined(separator: "\n"))
        }
        // Manual-copy duplicates (no record/marker): report in tab,
        // never auto-fix even when autoFix is on.
        let knownSources = Set(dups.map(\.sourcePath))
        for dup in findManualDuplicates(records: records,
                                        extAppFolders: profiles.map(\.appFolder))
        where !knownSources.contains(dup.sourcePath) {
            let iv = FS.appVersion(ofApp: dup.sourcePath)
            let ev = FS.appVersion(ofApp: dup.targetPath)
            let rel = FS.isNewerVersion(iv, than: ev)
                ? "内置盘版本较新，处理时会把内置新版迁到外置盘覆盖外置旧版（旧版进废纸篓）"
                : (FS.isNewerVersion(ev, than: iv)
                   ? "外置盘版本较新，处理时会把内置旧版移入废纸篓"
                   : "两边同版本，处理时会核对外置副本完好后把内置副本移入废纸篓")
            let runNote = running.contains(dup.bundleID.lowercased())
                ? "应用正在运行，先退出再处理，Papack 不会擅自关闭它。" : ""
            items.append(UpdatePendingItem(
                name: dup.name, bundleID: dup.bundleID,
                sourcePath: dup.sourcePath, targetPath: dup.targetPath,
                internalVersion: iv.0, externalVersion: ev.0,
                status: "manualDuplicate",
                detail: "内外各一份且无迁移记录/记号（多半是手动复制到外置盘的）。未自动处理。\(rel)，原位置恢复链接，并补迁移记录和记号文件；数据不碰。\(runNote)"))
            await log("⚠ \(dup.name) 内外双份且无迁移记录（内置 v\(iv.0)，外置 v\(ev.0)），已列入「待处理」待确认，未自动处理。")
            await sessionNotice("manualdup|\(dup.sourcePath)|\(iv.0)|\(ev.0)",
                                "\(dup.name) 内外各一份（无迁移记录），已列入左侧「待处理」，确认后点「处理双份」。")
        }
        let pending = items
        await MainActor.run { self.pendingUpdates = pending }
        return notices
    }

    /// Returns (success, logLine). Data folders untouched.
    nonisolated private func fixOneDuplicate(_ dup: DuplicateApp,
                                             newVer: (String, String),
                                             oldVer: (String, String),
                                             sameVersion: Bool) async -> (Bool, String) {
        let fm = FileManager.default
        // A bundle that must not live on a network volume is never
        // merged back onto the NAS after an update installed the
        // new version locally: the new version stays local, both
        // copies are kept, and the user is told plainly.
        if FS.isNetworkPath(dup.targetPath),
           let blockMsg = FS.networkBundleBlockMessage(
               dup.sourcePath, dup.name,
               destFolder: (dup.targetPath as NSString)
                   .deletingLastPathComponent) {
            return (false, "  ✗ " + blockMsg
                + " 新版留在本机，双份保留，未丢数据；建议把本体迁回本机管理，或改迁 USB 外置盘，数据可继续留在 NAS。")
        }
        // Running recheck right before touching anything.
        let runningNow = await MainActor.run { self.runningBundleIDs() }
        if runningNow.contains(dup.bundleID.lowercased()) {
            return (false, "  ✗ \(dup.name) 正在运行，未处理，也不会擅自关闭它。退出应用后再试。")
        }
        // Rename-aside helper (admin fallback for root-owned bundles):
        // a copy is only trashed AFTER its replacement is in place,
        // and any failure before that renames it straight back.
        func renameAside(_ from: String, _ to: String) -> Bool {
            if (try? fm.moveItem(atPath: from, toPath: to)) != nil {
                return true
            }
            return FS.adminShell("mv \(FS.shellQuote(from)) "
                                 + FS.shellQuote(to)).0
                && (FS.exists(to) || FS.isSymlink(to))
                && !FS.exists(from) && !FS.isSymlink(from)
        }
        var leftoverNote = ""
        if sameVersion {
            // Same/older internal copy is about to be trashed: first
            // prove the external copy is the real, complete app.
            let extVer = FS.appVersion(ofApp: dup.targetPath)
            guard FS.exists(dup.targetPath), !FS.isSymlink(dup.targetPath),
                  FS.volumeMounted(forPath: dup.targetPath),
                  FS.bundleID(ofApp: dup.targetPath).lowercased() == dup.bundleID.lowercased(),
                  !FS.isNewerVersion(newVer, than: extVer),
                  FS.executableExists(dup.targetPath) else {
                return (false, "  ✗ \(dup.name) 外置副本验证不过（盘未挂载/Bundle ID/版本/可执行文件），内置副本未动，双份保留。")
            }
        }
        if !sameVersion {
            guard FS.volumeMounted(forPath: dup.targetPath) else {
                return (false, "  ✗ \(dup.name) 外置盘没接上（或已改名），未处理。接上盘重开 Papack 会自动处理。")
            }
            let need = FS.allocatedSize(dup.sourcePath)
            let free = FS.freeSpace(at: (dup.targetPath as NSString).deletingLastPathComponent)
            if free > 0 && need > free {
                return (false, "  ✗ \(dup.name) 外置空间不足（需 \(FS.fmtSize(need))，剩 \(FS.fmtSize(free))），未处理，旧版未动。腾出空间重开 Papack 会自动处理。")
            }
            // 1) Copy internal new version to a temp name on external disk.
            let tmp = dup.targetPath + ".papack-new"
            _ = FS.removeItem(tmp)
            let (copied, copyMsg) = FS.dittoCopy(from: dup.sourcePath, to: tmp)
            guard copied, FS.bundleID(ofApp: tmp).lowercased() == dup.bundleID.lowercased(),
                  FS.appVersion(ofApp: tmp) == newVer else {
                _ = FS.removeItem(tmp)
                return (false, "  ✗ \(dup.name) 新版复制到外置盘失败/验证不过: \(copyMsg)。双份未动。")
            }
            // 2) Old external copy renamed aside, new copy swapped
            //    in, old copy trashed only after the new one is
            //    verified in place. Swap failure renames old back:
            //    targetPath is never left empty.
            let oldAside = dup.targetPath + ".papack-old-"
                + UUID().uuidString
            guard renameAside(dup.targetPath, oldAside) else {
                _ = FS.removeItem(tmp)
                return (false, "  ✗ \(dup.name) 外置旧版改名让位失败。双份未动。")
            }
            var swappedIn = (try? fm.moveItem(atPath: tmp,
                                              toPath: dup.targetPath)) != nil
            if !swappedIn {
                swappedIn = renameAside(tmp, dup.targetPath)
            }
            guard swappedIn,
                  FS.bundleID(ofApp: dup.targetPath).lowercased()
                      == dup.bundleID.lowercased(),
                  FS.appVersion(ofApp: dup.targetPath) == newVer else {
                // Put the old copy back; new copy stays internal.
                if FS.exists(dup.targetPath) || FS.isSymlink(dup.targetPath) {
                    if !FS.trashItem(dup.targetPath).0 {
                        _ = FS.removeItem(dup.targetPath)
                    }
                }
                let restored = renameAside(oldAside, dup.targetPath)
                return (false, restored
                    ? "  ✗ \(dup.name) 新版就位失败，旧版已改回原位。双份保留，未丢。"
                    : "  ✗ \(dup.name) 新版就位失败，旧版留在 \(oldAside)，新版在内置盘，未丢。")
            }
            if !FS.trashItem(oldAside).0 {
                leftoverNote = "（外置旧版改名副本清理不掉，留在 \(oldAside)，可手动删）"
            }
        }
        // 3) Internal duplicate: pre-build the replacement symlink
        //    beside it FIRST, rename the internal copy aside, move
        //    the link into place, trash the aside copy last. Any
        //    failure before the link is live renames the internal
        //    copy back -- sourcePath is never left empty, and a
        //    retry can always see the duplicate again.
        // Final external verification immediately before touching internal.
        guard FS.exists(dup.targetPath), !FS.isSymlink(dup.targetPath),
              FS.volumeMounted(forPath: dup.targetPath),
              FS.bundleID(ofApp: dup.targetPath).lowercased() == dup.bundleID.lowercased(),
              FS.executableExists(dup.targetPath) else {
            return (false, "  ✗ \(dup.name) 外置副本最终验证不过，内置副本未动，双份保留。")
        }
        let tmpLink = dup.sourcePath + ".papack-link-"
            + UUID().uuidString
        var prebuilt = (try? fm.createSymbolicLink(
            atPath: tmpLink, withDestinationPath: dup.targetPath)) != nil
        if !prebuilt {
            prebuilt = FS.adminShell(
                "ln -s \(FS.shellQuote(dup.targetPath)) "
                + FS.shellQuote(tmpLink)).0
        }
        guard prebuilt, FS.linkTarget(tmpLink) == dup.targetPath else {
            _ = FS.removeItem(tmpLink)
            return (false, "  ✗ \(dup.name) 内置链接预建失败（可能取消了密码框）。内置副本未动，双份保留，可重试。")
        }
        let internalAside = dup.sourcePath + ".papack-old-"
            + UUID().uuidString
        guard renameAside(dup.sourcePath, internalAside) else {
            _ = FS.removeItem(tmpLink)
            return (false, "  ✗ \(dup.name) 内置副本改名让位失败。未用 rm 强删，双份保留，可在访达手动删内置那份。")
        }
        var linked = renameAside(tmpLink, dup.sourcePath)
        if !linked {
            // Link move failed: internal copy back, tmp link removed.
            _ = FS.removeItem(tmpLink)
            _ = renameAside(internalAside, dup.sourcePath)
            return (false, "  ✗ \(dup.name) 内置链接就位失败，内置副本已改回原位。双份保留，可重试。")
        }
        linked = FS.linkTarget(dup.sourcePath) == dup.targetPath
        guard linked else {
            return (false, "  ✗ \(dup.name) 内置链接指向不对，内置副本留在 \(internalAside)，未丢。")
        }
        if !FS.trashItem(internalAside).0 {
            leftoverNote += "（内置副本改名清理不掉，留在 \(internalAside)，可手动删）"
        }
        let dupLeaveMarker = await MainActor.run {
            self.records.first { $0.kind == "应用" && $0.sourcePath == dup.sourcePath }?.leaveMarker
                ?? self.leaveMarker
        }
        let dupScope = await MainActor.run {
            self.explicitDataScope(appName: dup.name, bundleID: dup.bundleID,
                                   records: self.records)
        }
        let dupMarker = FS.readMarker(target: dup.targetPath, kind: "应用")
        if dupLeaveMarker, dupMarker == nil || dupMarker?.dataScope != dupScope {
            _ = FS.writeMarker(target: dup.targetPath, kind: "应用",
                               bundleID: dup.bundleID, appName: dup.name,
                               sourcePath: dup.sourcePath, confidence: "confirmed",
                               dataScope: dupScope, dataPairs: dupMarker?.dataPairs)
        }
        let size = FS.allocatedSize(dup.targetPath)
        await MainActor.run {
            self.addRecord(kind: "应用", name: dup.name, bundleID: dup.bundleID,
                           source: dup.sourcePath, target: dup.targetPath, size: size)
        }
        return (true, (sameVersion
            ? "  ✓ \(dup.name) 双份同版本 \(newVer.0)，内置副本已移入废纸篓，链接已恢复。"
            : "  ✓ \(dup.name) 新版 \(newVer.0) 已覆盖外置旧版 \(oldVer.0)（旧版在废纸篓），应用链接已恢复。")
            + leftoverNote)
    }

    func migrateSelected(includeData: Bool = true, guessedDataPaths: Set<String> = []) {
        let targets = apps.filter { selected.contains($0.path) }
        guard !targets.isEmpty, claimManualOperation() else { return }
        guard extAppFolder.hasPrefix("/Volumes/"), extDataFolder.hasPrefix("/Volumes/") else {
            addLog("✗ 外置文件夹不在外置盘上（应用：\(extAppFolder)，数据：\(extDataFolder)），拒绝迁移。先改回 /Volumes/… 形式。")
            return
        }
        guard FS.sameVolume(extAppFolder, extDataFolder) != false else {
            addLog("✗ 当前外置盘「\(activeProfile?.name ?? "")」的应用文件夹和数据文件夹不在同一块盘上，拒绝迁移。编辑配置改到同一块盘。")
            return
        }
        if FS.isNetworkPath(extAppFolder) {
            let blockedMsgs = targets.compactMap {
                FS.networkBundleBlockMessage($0.path, $0.name,
                                             destFolder: extAppFolder)
            }
            if !blockedMsgs.isEmpty {
                for msg in blockedMsgs { addLog("✗ " + msg) }
                updateNotice = "失败：本体不能迁到 NAS/网络盘\n"
                    + blockedMsgs.joined(separator: "\n")
                return
            }
        }
        busy = true
        let extApps = extAppFolder, extData = extDataFolder
        let keepMarker = includeData && leaveMarker
        addLog("开始迁移 \(targets.count) 个应用 → 外置盘「\(activeProfile?.name ?? "")」\(extApps)" + (includeData ? "，数据/缓存/日志/网页缓存/网站存储/窗口状态 → \(extData)（一个程序一个文件夹）" : "（只迁移应用，不迁移数据/缓存/日志/网页缓存/网站存储/窗口状态）") + (keepMarker ? "，留迁移记号" : "，只记程序记录、不留记号"))
        // Guessed pairings migrate ONLY when individually ticked in
        // the confirmation sheet (default unticked); confirmed data
        // always goes with the app when includeData is on.
        let plans: [(app: AppItem, data: [DataItem])] = targets.map { app in
            guard includeData else { return (app, []) }
            let pair = pairedData(for: app)
            return (app, pair.confirmed
                + pair.guessed.filter { guessedDataPaths.contains($0.path) })
        }
        // 合盘 rule: data already migrated to a DIFFERENT disk
        // follows the app to the app's disk in the same operation
        // (2026-12-20 ZCode app->Disk, data left on NAS was a logic
        // defect). Only an explicit app-only choice leaves data
        // where it is, and that is said plainly.
        for app in targets {
            let elsewhere = records.filter {
                $0.kind == "数据" && !$0.bundleID.isEmpty
                    && $0.bundleID.lowercased() == app.bundleID.lowercased()
                    && !$0.targetPath.hasPrefix(extDataFolder + "/")
            }
            if !elsewhere.isEmpty {
                addLog(includeData
                    ? "✓ \(app.name) 的数据已在另一块盘上（\(elsewhere[0].targetPath)），本次随应用一起合盘迁到「\(activeProfile?.name ?? "")」，不分盘。"
                    : "⚠ \(app.name) 的数据已在另一块盘上（\(elsewhere[0].targetPath)），本次只迁应用，数据留在原盘，应用和数据分在两块盘。")
            }
        }
        Task.detached(priority: .userInitiated) {
            let running = await MainActor.run { self.runningBundleIDs() }
            // Whole-group preflight + rollback: any app/data item
            // fails = every completed app rolls back.
            let tx = await self.txCapture()
            var done: [(app: AppItem, data: [DataItem])] = []
            var failed: String? = nil
            for plan in plans {
                let ok = await self.migrateOne(plan.app, extApps: extApps, extData: extData,
                                      running: running, data: plan.data,
                                      leaveMarker: keepMarker,
                                      includeData: includeData)
                if ok { done.append(plan) } else { failed = plan.app.name; break }
            }
            if let failed {
                let runningHint = plans.contains {
                    $0.app.name == failed && running.contains($0.app.bundleID.lowercased())
                } ? "\n关闭应用重试" : ""
                await MainActor.run { self.addLog("✗ \(failed) 迁移失败，整组回滚中…") }
                var rollbackOK = true
                for plan in done.reversed() {
                    var migApp = plan.app
                    migApp.migrated = true
                    migApp.linkTarget = "\(extApps)/\(plan.app.name).app"
                    // Rollback plan: newly migrated data AND data
                    // relocated （合盘） from another disk both come
                    // back internal; data already on this disk
                    // before the operation is left as it was.
                    let planned = plan.data.filter {
                        !$0.migrated
                            || !$0.linkTarget.hasPrefix(
                                extData + "/" + FS.safeComponent(plan.app.name) + "/")
                    }.map { d -> DataItem in
                        var m = d
                        m.migrated = true
                        m.linkTarget = "\(extData)/\(FS.safeComponent(plan.app.name))/\(d.kind)-\((d.path as NSString).lastPathComponent)"
                        return m
                    }
                    if !(await self.restoreOne(migApp, extDataFolders: [extData],
                                               running: [],
                                               includeData: includeData,
                                               plannedData: planned)) {
                        rollbackOK = false
                    }
                }
                await self.txRestore(tx)
                await self.autoFixIconsAfterMove()
                await MainActor.run {
                    self.busy = false
                    self.addLog(rollbackOK
                        ? "✗ 失败：整组已全部回滚到迁移前状态。"
                        : "✗ 失败：回滚未完全成功，两边副本都保留，未丢数据。")
                    self.updateNotice = (rollbackOK
                        ? "失败：\(failed) 迁移失败\n整组已全部回滚到迁移前状态"
                        : "失败：\(failed) 迁移失败，回滚未完全成功\n两边副本都保留，未丢数据")
                        + runningHint
                    self.refresh()
                }
                return
            }
            await self.autoFixIconsAfterMove()
            await MainActor.run {
                self.busy = false
                self.addLog("✓ 成功：迁移结束。")
                self.refresh()
            }
        }
    }

    @discardableResult
    private nonisolated func migrateOne(_ app: AppItem, extApps: String, extData: String, running: Set<String>, data: [DataItem] = [], leaveMarker: Bool = true, includeData: Bool = true) async -> Bool {
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        await log("— \(app.name) (\(app.bundleID.isEmpty ? "无 Bundle ID" : app.bundleID))")
        if app.name == "Papack" || app.bundleID.lowercased() == "com.ssstingg.appmover" {
            await log("  ✗ Papack 不能迁移自己（搬走正在运行的自己会中断迁移），已拦截。")
            return false
        }
        guard extApps.hasPrefix("/Volumes/"), extData.hasPrefix("/Volumes/") else {
            await log("  ✗ 外置文件夹不在外置盘上（\(extApps) / \(extData)），拒绝迁移，原件未动。")
            return false
        }
        if FS.isNetworkPath(extApps),
           let blockMsg = FS.networkBundleBlockMessage(
               app.path, app.name, destFolder: extApps) {
            await log("  ✗ " + blockMsg)
            return false
        }
        if !app.bundleID.isEmpty && running.contains(app.bundleID.lowercased()) {
            await log("  ✗ 正在运行，关闭应用重试。已跳过。")
            return false
        }
        guard FS.volumeMounted(forPath: extApps), FS.volumeMounted(forPath: extData) else {
            await log("  ✗ 外置盘没接上（或已改名）：\(extApps)。已跳过，原件未动。接上盘或在设置里重选文件夹。")
            return false
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: extApps, withIntermediateDirectories: true)
            try fm.createDirectory(atPath: extData, withIntermediateDirectories: true)
        } catch {
            await log("  ✗ 外置文件夹不可用（盘没挂载？）: \(error.localizedDescription)。已跳过，原件未动。")
            return false
        }
        let dest = "\(extApps)/\(app.name).app"
        if FS.exists(dest) || FS.isSymlink(dest) {
            await log("  ✗ 外置已有 \(dest)，不覆盖。已跳过，原件未动。")
            return false
        }
        // Whole-item preflight (app+data+cache+logs): any item unfit
        // = nothing moves. Execution failure later rolls all back.
        let dataToMove = includeData ? data.filter { !$0.migrated } : []
        // 已迁到另一块盘的数据：随应用合盘跟走，绝不留分盘。
        let dataElsewhere = includeData ? data.filter {
            $0.migrated
                && !$0.linkTarget.hasPrefix(extData + "/" + FS.safeComponent(app.name) + "/")
        } : []
        for d in dataElsewhere {
            let dDest = "\(extData)/\(FS.safeComponent(app.name))/\(d.kind)-\((d.path as NSString).lastPathComponent)"
            if FS.exists(dDest) || FS.isSymlink(dDest) {
                await log("  ✗ 合盘目标已有数据 \(dDest)，整项未动。")
                return false
            }
            if !FS.exists(d.linkTarget) {
                await log("  ✗ \(d.name) 数据在另一块盘但原副本不存在（\(d.linkTarget)），整项未动。接上那块盘重试。")
                return false
            }
            if !d.bundleID.isEmpty && running.contains(d.bundleID.lowercased()) {
                await log("  ✗ 数据对应应用正在运行，关闭应用重试，整项未动。")
                return false
            }
            if FS.isInContainers(d.path) && !FS.hasFullDiskAccess() {
                await log("  ✗ 容器数据合盘需要完全磁盘访问，整项未动。")
                await MainActor.run {
                    self.updateNotice = FS.fullDiskAccessNotice(action: "数据合盘")
                    FS.openFullDiskAccessSettings()
                }
                return false
            }
        }
        for d in dataToMove {
            let dDest = "\(extData)/\(FS.safeComponent(app.name))/\(d.kind)-\((d.path as NSString).lastPathComponent)"
            if FS.exists(dDest) {
                await log("  ✗ 外置已有数据 \(dDest)，整项未动。")
                return false
            }
            if !d.bundleID.isEmpty && running.contains(d.bundleID.lowercased()) {
                await log("  ✗ 数据对应应用正在运行，关闭应用重试，整项未动。")
                return false
            }
            if FS.isInContainers(d.path) && !FS.hasFullDiskAccess() {
                await log("  ✗ 容器数据需要完全磁盘访问，整项未动。")
                await MainActor.run {
                    self.updateNotice = FS.fullDiskAccessNotice(action: "数据迁移")
                    FS.openFullDiskAccessSettings()
                }
                return false
            }
        }
        let appNeed = FS.allocatedSize(app.path)
        let need = appNeed
            + dataToMove.reduce(Int64(0)) { $0 + FS.allocatedSize($1.path) }
            + dataElsewhere.reduce(Int64(0)) { $0 + FS.allocatedSize($1.linkTarget) }
        let free = FS.freeSpace(at: extApps)
        if free > 0 && need > free {
            await log("  ✗ 外置空间不足（需 \(FS.fmtSize(need))，剩 \(FS.fmtSize(free))）。整项未动。")
            return false
        }
        let tx = await txCapture()
        func rollbackMigrated(doneData: [DataItem],
                              relocated: [DataItem] = []) async -> Bool {
            var ok = true
            for d in relocated.reversed() {
                if !(await rollbackRelocatedData(d, appName: app.name,
                                                  extData: extData,
                                                  leaveMarker: leaveMarker)) {
                    ok = false
                }
            }
            for d in doneData.reversed() {
                let dDest = "\(extData)/\(FS.safeComponent(app.name))/\(d.kind)-\((d.path as NSString).lastPathComponent)"
                if !(await restoreDataFolder(path: d.path, target: dDest,
                                             name: d.name, bundleID: d.bundleID,
                                             appName: app.name)) { ok = false }
            }
            var migApp = app
            migApp.migrated = true
            migApp.linkTarget = dest
            if !(await restoreOne(migApp, extDataFolders: [extData],
                                  running: [], includeData: false,
                                  plannedData: [])) { ok = false }
            await txRestore(tx)
            await autoFixIconsAfterMove()
            return ok
        }
        await log("  复制应用（\(FS.fmtSize(appNeed))）…")
        let appCount = FS.realFileCount(app.path)
        let (copied, copyMsg) = FS.dittoCopy(from: app.path, to: dest)
        guard copied else {
            await log("  ✗ 复制失败: \(copyMsg)。原件未动。")
            _ = FS.removeItem(dest)
            return false
        }
        // Verify: bundle id matches and size is sane.
        let destBID = FS.bundleID(ofApp: dest)
        let destSize = FS.allocatedSize(dest)
        guard destBID.lowercased() == app.bundleID.lowercased(), destSize > 0,
              FS.realFileCount(dest) == appCount,
              destSize >= appNeed * 9 / 10,
              FS.sampledContentMatches(app.path, dest) else {
            await log("  ✗ 验证失败（Bundle ID \(destBID)，大小 \(FS.fmtSize(destSize))，文件数对不上）。删外置副本，原件未动。")
            _ = FS.removeItem(dest)
            return false
        }
        await log("  ✓ 复制验证通过，删除内置并留链接…")
        let (linked, linkMsg) = FS.replaceWithSymlink(path: app.path, target: dest)
        guard linked else {
            await log("  ✗ 内置删除/链接失败: \(linkMsg)，回滚这一项。")
            if FS.exists(app.path) && !FS.isSymlink(app.path) {
                _ = FS.removeExternalClean(target: dest, kind: "应用")
            } else if FS.linkTarget(app.path) != dest {
                _ = try? fm.createSymbolicLink(atPath: app.path,
                                               withDestinationPath: dest)
            }
            await txRestore(tx)
            return false
        }
        if !linkMsg.isEmpty { await log("  （\(linkMsg)）") }
        // Record the migration SCOPE explicitly: app+data vs app-only.
        // Repair/update handling honours this strictly — app-only means
        // its data is never moved, whatever stale record/marker exists.
        let dataPairs: [String] = includeData ? data.map { d in
            let target = (d.migrated
                && d.linkTarget.hasPrefix(extData + "/" + FS.safeComponent(app.name) + "/"))
                ? d.linkTarget
                : "\(extData)/\(FS.safeComponent(app.name))/\(d.kind)-\((d.path as NSString).lastPathComponent)"
            return "\(d.path)\t\(target)"
        } : []
        await MainActor.run {
            self.addRecord(kind: "应用", name: app.name, bundleID: app.bundleID,
                           source: app.path, target: dest, size: appNeed,
                           leaveMarker: leaveMarker,
                           dataScope: includeData, dataPairs: dataPairs)
        }
        if leaveMarker, !FS.writeMarker(target: dest, kind: "应用", bundleID: app.bundleID,
                           appName: app.name, sourcePath: app.path, confidence: "confirmed",
                           dataScope: includeData, dataPairs: dataPairs) {
            await log("  ✗ 应用记号文件写入失败，整项回滚中…")
            let ok = await rollbackMigrated(doneData: [])
            await log(ok ? "  ✗ 失败：已全部回滚到迁移前状态。"
                         : "  ✗ 失败：回滚未完全成功，两边副本都保留，未丢数据。")
            return false
        }
        await log(includeData
            ? "  迁移范围已记录：应用+数据/缓存/日志/网页缓存/网站存储/窗口状态（更新后被拉回内置盘会自动迁回外置盘）。"
            : "  迁移范围已记录：只迁移应用（数据留在内置盘，一键修复绝不动它的数据）。")
        await log("  ✓ 成功：应用已迁到外置盘，已刷新系统登记（Dock/启动台/Spotlight 指向新位置）。")

        // Data folders: only the explicitly paired list (confirmed +
        // user-ticked guessed). Nothing is auto-discovered here.
        if data.isEmpty { await log("  数据：无配对数据。") }
        var doneData: [DataItem] = []
        for d in dataToMove {
            // Carry the pairing's own confidence + bundle ID: a guessed
            // pairing must never be recorded as confirmed/app-owned.
            let ok = await migrateDataFolder(kind: d.kind, src: d.path, appName: app.name,
                                        bundleID: d.bundleID, extData: extData,
                                        confidence: d.confidence,
                                        leaveMarker: leaveMarker)
            if ok { doneData.append(d) } else {
                await log("  ✗ \(d.name) 数据迁移失败，整项回滚中…")
                let rok = await rollbackMigrated(doneData: doneData)
                await log(rok ? "  ✗ 失败：应用+数据已全部回滚到迁移前状态。"
                              : "  ✗ 失败：回滚未完全成功，两边副本都保留，未丢数据。")
                return false
            }
        }
        // 合盘：已在另一块盘的数据跟应用走。原盘副本清理延期到
        // 全部成功（commit），失败时精确回滚到原盘。
        var doneRelocated: [DataItem] = []
        for d in dataElsewhere {
            let ok = await relocateMigratedData(d, appName: app.name,
                                                extData: extData,
                                                running: running,
                                                leaveMarker: leaveMarker)
            if ok { doneRelocated.append(d) } else {
                await log("  ✗ \(d.name) 数据合盘失败，整项回滚中…")
                let rok = await rollbackMigrated(doneData: doneData,
                                                 relocated: doneRelocated)
                await log(rok ? "  ✗ 失败：应用+数据已全部回滚到迁移前状态。"
                              : "  ✗ 失败：回滚未完全成功，两边副本都保留，未丢数据。")
                return false
            }
        }
        for d in doneRelocated {
            _ = FS.removeExternalClean(target: d.linkTarget, kind: "数据")
            if FS.exists(d.linkTarget) {
                await log("  ⚠ \(d.name) 数据已合盘到 \(extData)，但原盘副本清理不掉（\(d.linkTarget)），活数据在新盘，可手动删原盘那份。")
            } else {
                await log("  ✓ \(d.name) 原盘数据副本已清理，应用与数据同在 \(extData)。")
            }
        }
        return true
    }

    /// Migrated data belonging to an app: paired items plus any
    /// migrated data whose target sits under <extData>/<AppName>/ on
    /// ANY configured disk. Deduped by source path.
    func migratedDataForRestore(_ app: AppItem) -> [DataItem] {
        var seen = Set<String>()
        var out: [DataItem] = []
        let pair = pairedData(for: app)
        for d in pair.confirmed + pair.guessed where d.migrated {
            if seen.insert(d.path).inserted { out.append(d) }
        }
        let prefixes = allDataFolders.map { "\($0)/\(FS.safeComponent(app.name))/" }
        for d in dataItems where d.migrated
            && prefixes.contains(where: { d.linkTarget.hasPrefix($0) }) {
            if seen.insert(d.path).inserted { out.append(d) }
        }
        return out.sorted { $0.size > $1.size }
    }

    func restoreSelected(includeData: Bool = true) {
        let targets = migrated.filter { selectedMigrated.contains($0.path) }
        guard !targets.isEmpty, claimManualOperation() else { return }
        busy = true
        let extDataFolders = allDataFolders
        let plans: [(app: AppItem, data: [DataItem])] = targets.map {
            ($0, includeData ? migratedDataForRestore($0) : [])
        }
        addLog("开始迁回 \(targets.count) 个应用到本机"
               + (includeData ? "（同时迁回数据/缓存/日志/网页缓存/网站存储/窗口状态）…" : "（只迁回应用，数据/缓存/日志/网页缓存/网站存储/窗口状态留在外置盘）…"))
        Task.detached(priority: .userInitiated) {
            // Space preflight FIRST, totalled across every app+data:
            // insufficient = move nothing, never half-fail.
            var seenData = Set<String>()
            var need: Int64 = 0
            for plan in plans {
                need += FS.allocatedSize(plan.app.linkTarget)
                for d in plan.data where seenData.insert(d.path).inserted {
                    need += FS.allocatedSize(d.linkTarget)
                }
            }
            if let short = self.internalSpaceShortfall(need: need, what: "应用和数据") {
                await MainActor.run {
                    self.busy = false
                    self.addLog("✗ \(short)")
                    self.updateNotice = short
                }
                return
            }
            let running = await MainActor.run { self.runningBundleIDs() }
            // Whole-group rollback: any app/data item fails = every
            // completed app migrates back out, records restored.
            let tx = await self.txCapture()
            var done: [(app: AppItem, data: [DataItem])] = []
            var failed: String? = nil
            for plan in plans {
                let ok = await self.restoreOne(plan.app, extDataFolders: extDataFolders,
                                      running: running,
                                      includeData: includeData,
                                      plannedData: plan.data)
                if ok { done.append(plan) } else { failed = plan.app.name; break }
            }
            if let failed {
                let runningHint = plans.contains {
                    $0.app.name == failed && running.contains($0.app.bundleID.lowercased())
                } ? "\n关闭应用重试" : ""
                await MainActor.run { self.addLog("✗ \(failed) 迁回失败，整组回滚中…") }
                var rollbackOK = true
                for plan in done.reversed() {
                    for d in plan.data.reversed() {
                        let parent = (d.linkTarget as NSString).deletingLastPathComponent
                        let extData = (parent as NSString).deletingLastPathComponent
                        let appName = (parent as NSString).lastPathComponent
                        if !(await self.migrateDataFolder(kind: d.kind, src: d.path,
                                                          appName: appName,
                                                          bundleID: d.bundleID,
                                                          extData: extData,
                                                          confidence: d.confidence)) {
                            rollbackOK = false
                        }
                    }
                    var localApp = plan.app
                    localApp.migrated = false
                    localApp.linkTarget = ""
                    let extApps = (plan.app.linkTarget as NSString).deletingLastPathComponent
                    if !(await self.migrateOne(localApp, extApps: extApps,
                                               extData: extDataFolders.first ?? extApps,
                                               running: [], data: [],
                                               leaveMarker: true,
                                               includeData: false)) {
                        rollbackOK = false
                    }
                }
                await self.txRestore(tx)
                await self.autoFixIconsAfterMove()
                await MainActor.run {
                    self.busy = false
                    self.selectedMigrated = []
                    self.addLog(rollbackOK
                        ? "✗ 失败：整组已全部回滚到迁回前状态。"
                        : "✗ 失败：回滚未完全成功，两边副本都保留，未丢数据。")
                    self.updateNotice = (rollbackOK
                        ? "失败：\(failed) 迁回失败\n整组已全部回滚到迁回前状态"
                        : "失败：\(failed) 迁回失败，回滚未完全成功\n两边副本都保留，未丢数据")
                        + runningHint
                    self.refresh()
                }
                return
            }
            await self.autoFixIconsAfterMove()
            await MainActor.run {
                self.busy = false
                self.selectedMigrated = []
                self.addLog("✓ 成功：迁回结束。")
                self.refresh()
            }
        }
    }

    @discardableResult
    private nonisolated func restoreOne(_ app: AppItem, extDataFolders: [String],
                                        running: Set<String>,
                                        includeData: Bool = true,
                                        plannedData: [DataItem]? = nil) async -> Bool {
        func log(_ s: String) async { await MainActor.run { self.addLog(s) } }
        await log("— 迁回 \(app.name)")
        if !app.bundleID.isEmpty && running.contains(app.bundleID.lowercased()) {
            await log("  ✗ 正在运行，关闭应用重试。已跳过。")
            return false
        }
        guard FS.exists(app.linkTarget),
              FS.linkTarget(app.path) == app.linkTarget
                || (!FS.exists(app.path) && !FS.isSymlink(app.path)) else {
            await log("  ✗ 链接指向与记录不一致或外置目标不存在（\(app.linkTarget)），已跳过。")
            return false
        }
        // Data plan: explicit list from restoreSelected, else scan
        // every configured disk's <dataFolder>/<AppName>/ (CLI path).
        var dataPlan: [(path: String, target: String, name: String)] = []
        if includeData {
            if let plannedData {
                dataPlan = plannedData.map { ($0.path, $0.linkTarget, $0.name) }
            } else {
                let home = NSHomeDirectory()
                let searchDirs = ["\(home)/Library/Containers",
                                  "\(home)/Library/Group Containers",
                                  "\(home)/Library/Application Support",
                                  "\(home)/Library/Caches",
                                  "\(home)/Library/Logs",
                                  "\(home)/Library/WebKit",
                                  "\(home)/Library/HTTPStorages",
                                  "\(home)/Library/Saved Application State"]
                let prefixes = extDataFolders.map { "\($0)/\(FS.safeComponent(app.name))/" }
                for dir in searchDirs {
                    // Nonexistent Library kind dir: nothing there, skip.
                    // Enumeration failure on an existing dir (no FDA on
                    // Containers etc.) must fail the whole item --
                    // silently skipping would漏迁 data and then clean
                    // the external copy as if it were orphaned.
                    guard FileManager.default.fileExists(atPath: dir)
                    else { continue }
                    let entries: [String]
                    do {
                        entries = try FileManager.default
                            .contentsOfDirectory(atPath: dir)
                    } catch {
                        await log("  ✗ 无法枚举 \(dir)（\(error.localizedDescription)），整项未动。")
                        return false
                    }
                    for e in entries {
                        let p = "\(dir)/\(e)"
                        let ckind = FS.containerKind(forPath: p)
                        guard let target = ckind.map({
                                  FS.containerMigratedTarget(kind: $0, path: p)
                              }) ?? FS.linkTarget(p),
                              prefixes.contains(where: { target.hasPrefix($0) })
                        else { continue }
                        dataPlan.append((p, target, e))
                    }
                }
            }
            // Whole-plan preflight before touching anything: space,
            // external data present, FDA for containers.
            var need = FS.allocatedSize(app.linkTarget)
            for d in dataPlan {
                need += FS.allocatedSize(d.target)
                if !FS.exists(d.target) {
                    await log("  ✗ 数据 \(d.name) 外置副本不存在，整项未动。")
                    return false
                }
                if FS.isInContainers(d.path) && !FS.hasFullDiskAccess() {
                    await log("  ✗ 容器数据需要完全磁盘访问，整项未动。")
                    await MainActor.run {
                        self.updateNotice = FS.fullDiskAccessNotice(action: "数据迁回")
                        FS.openFullDiskAccessSettings()
                    }
                    return false
                }
            }
            if let short = internalSpaceShortfall(need: need, what: "\(app.name)") {
                await log("  ✗ \(short)")
                return false
            }
        }
        let tx = await txCapture()
        // Copy back to a temp name beside the original, then swap.
        let tmp = app.path + ".restoring"
        _ = FS.removeItem(tmp)
        let srcCount = FS.realFileCount(app.linkTarget)
        let srcSize = FS.allocatedSize(app.linkTarget)
        let (ok, msg) = FS.dittoCopy(from: app.linkTarget, to: tmp)
        guard ok, FS.bundleID(ofApp: tmp).lowercased() == app.bundleID.lowercased(),
              FS.appVersion(ofApp: tmp) == FS.appVersion(ofApp: app.linkTarget),
              FS.realFileCount(tmp) == srcCount,
              srcSize == 0 || FS.allocatedSize(tmp) >= srcSize * 9 / 10,
              FS.sampledContentMatches(app.linkTarget, tmp) else {
            await log("  ✗ 拷回/验证失败（Bundle ID/版本/文件数/大小）: \(msg)。链接与外置副本未动。")
            _ = FS.removeItem(tmp)
            return false
        }
        guard FS.linkTarget(app.path) == app.linkTarget
                || (!FS.exists(app.path) && !FS.isSymlink(app.path)) else {
            await log("  ✗ 链接指向已变化，未替换，外置副本保留。")
            _ = FS.removeItem(tmp)
            return false
        }
        // Swap: remove symlink, rename tmp into place (admin if needed).
        let script = "rm -f \(FS.shellQuote(app.path)) && mv \(FS.shellQuote(tmp)) \(FS.shellQuote(app.path))"
        var swapped = false
        if !FS.exists(app.path) && !FS.isSymlink(app.path) {
            swapped = (try? FileManager.default.moveItem(atPath: tmp, toPath: app.path)) != nil
        } else if (try? FileManager.default.removeItem(atPath: app.path)) != nil,
           (try? FileManager.default.moveItem(atPath: tmp, toPath: app.path)) != nil {
            swapped = true
        } else {
            swapped = FS.adminShell(script).0 && FS.exists(app.path) && !FS.isSymlink(app.path)
        }
        guard swapped else {
            await log("  ✗ 替换失败（可能需管理员且已取消）。外置副本保留在 \(app.linkTarget)，已回滚链接。")
            _ = FS.removeItem(tmp)
            if !FS.exists(app.path) && !FS.isSymlink(app.path) {
                _ = try? FileManager.default.createSymbolicLink(
                    atPath: app.path, withDestinationPath: app.linkTarget)
            }
            await txRestore(tx)
            return false
        }
        // External cleanup deferred until app+data all succeed:
        // any data failure rolls the app back to the external copy.
        // Launchpad launcher stub for this app is now stale: remove it,
        // refresh registration, point Dock tiles back at the internal app.
        let home = NSHomeDirectory()
        let stub = "\(home)/Applications/\((app.linkTarget as NSString).lastPathComponent)"
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if FS.launcherTarget(ofApp: stub) == app.linkTarget {
            _ = FS.removeItem(stub)
        }
        // Unregister stub + external copy, else LS/Spotlight Apps list
        // keeps pointing at the deleted stub/external and the restored
        // internal app has no Launchpad icon until clicked in Finder.
        _ = FS.run(lsregister, ["-u", stub])
        _ = FS.run(lsregister, ["-u", app.linkTarget])
        FS.refreshAppRegistration([app.path])
        let dockFixed = fixDockTiles(oldPaths: [app.linkTarget, stub],
                                     newPath: app.path, bundleID: app.bundleID)
        await MainActor.run {
            self.removeRecord(kind: "应用", source: app.path)
            self.addMoveHistory(kind: "应用", name: app.name,
                bundleID: app.bundleID, sourcePath: app.path,
                targetPath: app.linkTarget, size: srcSize)
        }
        if !includeData {
            let cleaned = FS.removeExternalClean(target: app.linkTarget, kind: "应用")
            if !cleaned && FS.exists(app.linkTarget) {
                // Cleanup may have already deleted the external
                // bundle contents leaving an empty shell (SMB,
                // verified 2026-12-20 Transmit): rolling back to
                // that shell would trash the good local copy and
                // symlink to nothing. Only roll back when the
                // external bundle is verified intact; otherwise
                // the verified local copy stays and we report the
                // leftover shell honestly.
                let externalIntact = FS.bundleID(ofApp: app.linkTarget).lowercased() == app.bundleID.lowercased()
                    && FS.executableExists(app.linkTarget)
                if externalIntact {
                    _ = rollbackRestoredApp(path: app.path, target: app.linkTarget)
                    await txRestore(tx)
                    await autoFixIconsAfterMove()
                    await log("  ✗ 失败：外置清理失败，已全部回滚到迁回前状态。")
                    return false
                }
                await log("  ⚠ 应用已迁回本机并验证完整；外置只剩空壳清理不掉（\(app.linkTarget)），本机副本保留、未回滚，可手动删掉空壳。数据未动。")
                return true
            }
            await log("  ✓ 成功：应用已迁回本机，外置清理干净，启动台/Dock 图标已自动修复\(dockFixed ? "（Dock 指向已改回本机）" : "")。")
            await log("  数据按选择留在外置盘，未动（之后可在数据迁移里单独迁回）。")
            return true
        }
        await log("  应用已拷回本机，数据整组完成后再清理外置…")
        var doneData: [(path: String, target: String, name: String)] = []
        var failedData: String? = nil
        for d in dataPlan {
            let ok = await restoreDataFolder(path: d.path, target: d.target,
                                    name: d.name, bundleID: app.bundleID,
                                    appName: app.name, deferCleanup: true)
            if ok { doneData.append(d) } else { failedData = d.name; break }
        }
        if failedData == nil {
            // Commit: clean external data + app. Cleanup failure
            // rolls the whole item back.
            for d in doneData {
                if !FS.removeExternalClean(target: d.target, kind: "数据")
                    && FS.exists(d.target) {
                    failedData = d.name + " 外置清理"
                    break
                }
                FS.clearContainerRestoreJournal(d.path)
            }
            if failedData == nil,
               !FS.removeExternalClean(target: app.linkTarget, kind: "应用"),
               FS.exists(app.linkTarget) {
                failedData = "应用外置清理"
            }
        }
        if let failedData {
            await log("  ✗ \(failedData) 迁回失败，整项回滚中…")
            var rollbackOK = true
            for d in doneData.reversed() {
                if FS.exists(d.target) {
                    if !rollbackRestoredData(path: d.path, target: d.target) {
                        rollbackOK = false
                    }
                } else {
                    let parent = (d.target as NSString).deletingLastPathComponent
                    let extData = (parent as NSString).deletingLastPathComponent
                    let kind = ["Containers", "GroupContainers", "AppSupport",
                                "Caches", "Logs", "WebKit", "HTTPStorages",
                                "SavedState"].first {
                        d.target.contains("/\($0)-")
                    } ?? "AppSupport"
                    if !(await migrateDataFolder(kind: kind, src: d.path,
                                                 appName: app.name,
                                                 bundleID: app.bundleID,
                                                 extData: extData,
                                                 confidence: "confirmed")) {
                        rollbackOK = false
                    }
                }
            }
            var dockTarget = app.linkTarget
            if FS.exists(app.linkTarget),
               FS.bundleID(ofApp: app.linkTarget).lowercased() == app.bundleID.lowercased(),
               FS.executableExists(app.linkTarget) {
                if !rollbackRestoredApp(path: app.path, target: app.linkTarget) {
                    rollbackOK = false
                }
            } else if FS.exists(app.linkTarget) {
                // External shell only (cleanup deleted contents):
                // keep the verified local copy, never symlink to it,
                // and Dock must point at the local copy, not shell.
                await log("  ⚠ 外置应用只剩空壳，本机完整副本保留，未回滚到空壳。")
                rollbackOK = false
                dockTarget = app.path
            } else {
                var localApp = app
                localApp.migrated = false
                localApp.linkTarget = ""
                let extApps = (app.linkTarget as NSString).deletingLastPathComponent
                if !(await migrateOne(localApp, extApps: extApps,
                                      extData: extDataFolders.first ?? extApps,
                                      running: [], data: [],
                                      leaveMarker: true,
                                      includeData: false)) {
                    rollbackOK = false
                }
            }
            await txRestore(tx)
            _ = fixDockTiles(oldPaths: [app.path, app.linkTarget],
                             newPath: dockTarget,
                             bundleID: app.bundleID)
            await autoFixIconsAfterMove()
            await log(rollbackOK
                ? "  ✗ 失败：应用+数据已全部回滚到迁回前状态。"
                : "  ✗ 失败：回滚未完全成功，两边副本都保留，未丢数据。")
            return false
        }
        await log("  ✓ 成功：应用+数据已迁回本机，外置清理干净，启动台/Dock 图标已自动修复\(dockFixed ? "（Dock 指向已改回本机）" : "")。")
        return true
    }
}

// MARK: - CLI self-test (Papack --migrate <AppName> / --restore <AppName>)

extension Model {
    /// Returns success so CLI callers can exit non-zero on failure
    /// instead of automation continuing as if the move worked.
    @discardableResult
    func cliRun(mode: String, appName: String) async -> Bool {
        if mode == "--log-prune" {
            loadPersistedLog()
            print("LOG count=\(log.count) retentionDays=\(logRetentionDays)")
            for l in log.suffix(5) { print("  LOG | \(l)") }
            return true
        }
        if mode == "--clear-logs" {
            clearAllLogs()
            print("LOG cleared count=\(log.count) fileExists=\(FS.exists(logFileURL.path))")
            return true
        }
        if mode == "--clear-all-records" {
            loadRecords(); loadUpdateHistory()
            print("RECORDS before=\(records.count) move=\(moveHistory.count) update=\(updateHistory.count)")
            clearAllRecords()
            print("RECORDS after=\(records.count) move=\(moveHistory.count) update=\(updateHistory.count)")
            return true
        }
        if mode == "--check-updates" || mode == "--migrate-update" { autoUpdateCheckArmed = true }
        refresh()
        while loading { try? await Task.sleep(nanoseconds: 200_000_000) }
        var cliOK = true
        // Let size computation settle not needed; find target directly.
        if mode == "--migrated-list" {
            print("MIGRATED count=\(migrated.count)")
            for a in migrated {
                print("  MIGRATED | \(a.name) | disk=\(a.extDiskName) | \(a.path) -> \(a.linkTarget)")
            }
            print("MIGRATED-DATA count=\(dataItems.filter(\.migrated).count)")
            for d in dataItems.filter(\.migrated) {
                print("  MIGRATED-DATA | \(d.appName) | \(d.path) -> \(d.linkTarget)")
            }
        } else if mode == "--space-check" {
            let need = Int64(appName) ?? 0
            print("SPACE need=\(need) free=\(FS.freeSpace(at: NSHomeDirectory())) shortfall=\(internalSpaceShortfall(need: need, what: "测试") ?? "none")")
        } else if mode == "--data-migrate-group" || mode == "--data-restore-group" {
            // appName arg is ONE data folder path; whole program group
            // （数据/缓存/日志/网页缓存/网站存储/窗口状态） must move together (data page rule).
            guard dataItems.contains(where: { $0.path == appName }) else {
                print("CLI: data folder not found: \(appName)"); return false
            }
            if mode == "--data-migrate-group" {
                selectedData = [appName]
                migrateSelectedData()
            } else {
                selectedMigratedData = [appName]
                restoreSelectedData()
            }
            while busy { try? await Task.sleep(nanoseconds: 200_000_000) }
            while loading { try? await Task.sleep(nanoseconds: 200_000_000) }
            let item = dataItems.first { $0.path == appName }
            cliOK = mode == "--data-migrate-group"
                ? item?.migrated == true
                : item?.migrated == false
        } else if mode == "--data-migrate" {
            // appName arg is a data folder path; match scanned item
            guard let d = dataItems.first(where: { $0.path == appName }) else {
                print("CLI: data folder not found: \(appName)"); return false
            }
            cliOK = await migrateDataFolder(kind: d.kind, src: d.path,
                                        appName: d.appName == "未知" ? d.name : d.appName,
                                        bundleID: d.bundleID, extData: extDataFolder,
                                        confidence: d.confidence)
        } else if mode == "--data-restore" {
            guard let d = dataItems.first(where: { $0.path == appName }) else {
                print("CLI: data folder not found: \(appName)"); return false
            }
            let target = d.linkTarget.isEmpty
                ? (records.first(where: { $0.kind == "数据" && $0.sourcePath == d.path })?.targetPath ?? "")
                : d.linkTarget
            guard !target.isEmpty else {
                print("CLI: no external target recorded for \(appName)")
                return false
            }
            cliOK = await restoreDataFolder(path: d.path, target: target, name: d.name, bundleID: d.bundleID, appName: d.appName)
        } else if mode == "--migrate-update" {
            guard let item = pendingUpdates.first(where: { $0.name == appName }) else {
                print("CLI: no pending update named \(appName) (pending=\(pendingUpdates.count))"); return false
            }
            migratePendingUpdate(item)
            while busy { try? await Task.sleep(nanoseconds: 200_000_000) }
            // migratePendingUpdate refreshes at the end; wait for it to settle.
            while loading { try? await Task.sleep(nanoseconds: 200_000_000) }
            cliOK = updateHistory.first?.name == appName
                && updateHistory.first?.status == "已手动迁移"
            print("MIGRATE-UPDATE done pending=\(pendingUpdates.count) history=\(updateHistory.count)")
            for h in updateHistory.prefix(5) { print("  HISTORY | \(h.name) | \(h.status) | 内置 \(h.internalVersion) 外置 \(h.externalVersion)") }
        } else if mode == "--repair" {
            oneClickRepair(auto: false, reason: "命令行自测一键修复")
            while repairing { try? await Task.sleep(nanoseconds: 200_000_000) }
            // System re-registers just-trashed bundles seconds
            // later; CLI exits soon, so wait and sweep again here
            // (GUI repair uses the delayed unregister instead).
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            FS.unregisterAppRegistration(FS.staleRegisteredAppPaths())
            while loading { try? await Task.sleep(nanoseconds: 200_000_000) }
            cliOK = !(repairResult ?? []).contains { $0.status >= 2 }
            print("REPAIR done items=\((repairResult ?? []).map { "\($0.appName)|\($0.text)|\($0.status)" }.joined(separator: "; "))")
            for l in log.suffix(15) { print("  LOG | \(l)") }
        } else if mode == "--check-updates" {
            print("CHECK-UPDATES done pending=\(pendingUpdates.count) history=\(updateHistory.count) autoFix=\(autoFixUpdates) notice=\(updateNotice ?? "无")")
            for u in pendingUpdates { print("  PENDING | \(u.name) | \(u.status) | 内置 \(u.internalVersion) 外置 \(u.externalVersion) | \(u.detail)") }
            for h in updateHistory.prefix(10) { print("  HISTORY | \(h.name) | \(h.status) | 内置 \(h.internalVersion) 外置 \(h.externalVersion)") }
        } else if mode == "--rebuild-records" {
            let n = rebuildRecords()
            print("REBUILD added=\(n) total=\(records.count)")
            for r in records { print("  RECORD | \(r.kind) | \(r.name) | \(r.bundleID) | \(r.sourcePath) -> \(r.targetPath) | \(r.confidence ?? "-")") }
        } else if mode == "--paired" {
            guard let app = (apps + migrated).first(where: { $0.name == appName }) else {
                print("CLI: app not found: \(appName)"); return false
            }
            let pair = pairedData(for: app)
            print("PAIRED \(app.name) confirmed=\(pair.confirmed.count) guessed=\(pair.guessed.count)")
            for d in pair.confirmed { print("  CONFIRMED | \(d.kind) | \(d.path) | \(d.matchReason)") }
            for d in pair.guessed { print("  GUESSED | \(d.kind) | \(d.path) | \(d.matchReason)") }
        } else if mode == "--delete-app" {
            // appName may be "Name" or "Name+data" (also delete confirmed data)
            let withData = appName.hasSuffix("+data")
            let name = withData ? String(appName.dropLast(5)) : appName
            guard let app = (apps + migrated).first(where: { $0.name == name }) else {
                print("CLI: app not found: \(name)"); return false
            }
            let pair = pairedData(for: app)
            await deleteOneApp(app, data: withData ? pair.confirmed : [], running: runningBundleIDs())
            cliOK = !FS.exists(app.path) && !FS.isSymlink(app.path)
                && (app.linkTarget.isEmpty || !FS.exists(app.linkTarget))
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            FS.unregisterAppRegistration(FS.staleRegisteredAppPaths())
        } else if mode == "--delete-app-exact" {
            // appName = "Name|path,path": delete app + ONLY listed data.
            let parts = appName.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2,
                  let app = (apps + migrated).first(where: { $0.name == parts[0] }) else {
                print("CLI: app not found: \(appName)"); return false
            }
            let wanted = Set(parts[1].split(separator: ",").map(String.init))
            let pair = pairedData(for: app)
            let data = (pair.confirmed + pair.guessed).filter { wanted.contains($0.path) }
            guard data.count == wanted.count else {
                print("CLI: some data not paired: \(wanted) found=\(data.map(\.path))"); return false
            }
            await deleteOneApp(app, data: data, running: runningBundleIDs())
            cliOK = !FS.exists(app.path) && !FS.isSymlink(app.path)
                && data.allSatisfy {
                    $0.migrated
                        ? !$0.linkTarget.isEmpty && !FS.exists($0.linkTarget)
                        : !FS.exists($0.path)
                }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            FS.unregisterAppRegistration(FS.staleRegisteredAppPaths())
            print("DELETE-APP-EXACT done app=\(app.name) data=\(data.count)")
        } else if mode == "--delete-data-exact" {
            // appName arg is comma-separated data folder paths: delete
            // ONLY those (the ticked subset), never expand to the group.
            let wanted = appName.split(separator: ",").map(String.init)
            let items = dataItems.filter { wanted.contains($0.path) }
            guard items.count == wanted.count else {
                print("CLI: some data folders not found: \(wanted) found=\(items.map(\.path))"); return false
            }
            deleteDataItems(items, exact: true)
            while busy { try? await Task.sleep(nanoseconds: 200_000_000) }
            while loading { try? await Task.sleep(nanoseconds: 200_000_000) }
            cliOK = items.allSatisfy {
                $0.migrated
                    ? !$0.linkTarget.isEmpty && !FS.exists($0.linkTarget)
                    : !FS.exists($0.path)
            }
            print("DELETE-DATA-EXACT done deleted=\(items.count)")
        } else if mode == "--delete-data" {
            guard let d = dataItems.first(where: { $0.path == appName }) else {
                print("CLI: data folder not found: \(appName)"); return false
            }
            await deleteOneData(d)
            cliOK = d.migrated
                ? !d.linkTarget.isEmpty && !FS.exists(d.linkTarget)
                : !FS.exists(d.path)
        } else if mode == "--migrate" || mode == "--migrate-app-only" || mode == "--migrate-app-data" {
            guard let app = apps.first(where: { $0.name == appName }) else {
                print("CLI: app not found in /Applications: \(appName)"); return false
            }
            if mode == "--migrate-app-only" {
                cliOK = await migrateOne(app, extApps: extAppFolder, extData: extDataFolder, running: runningBundleIDs(), data: [], leaveMarker: false, includeData: false)
            } else if mode == "--migrate-app-data" {
                let pair = pairedData(for: app)
                cliOK = await migrateOne(app, extApps: extAppFolder, extData: extDataFolder, running: runningBundleIDs(), data: pair.confirmed + pair.guessed, leaveMarker: true, includeData: true)
            } else {
                cliOK = await migrateOne(app, extApps: extAppFolder, extData: extDataFolder, running: runningBundleIDs(), data: pairedData(for: app).confirmed)
            }
        } else if mode == "--migrate-selected-app-data" {
            guard let app = apps.first(where: { $0.name == appName }) else {
                print("CLI: app not found in /Applications: \(appName)"); return false
            }
            selected = [app.path]
            migrateSelected(includeData: true)
            while busy { try? await Task.sleep(nanoseconds: 200_000_000) }
            while loading { try? await Task.sleep(nanoseconds: 200_000_000) }
            cliOK = migrated.contains { $0.name == appName }
        } else if mode == "--restore-selected" || mode == "--restore-selected-app-only" {
            guard let app = migrated.first(where: { $0.name == appName }) else {
                print("CLI: migrated app not found: \(appName)"); return false
            }
            selectedMigrated = [app.path]
            restoreSelected(includeData: mode == "--restore-selected")
            while busy { try? await Task.sleep(nanoseconds: 200_000_000) }
            while loading { try? await Task.sleep(nanoseconds: 200_000_000) }
            cliOK = apps.contains { $0.name == appName }
        } else {
            guard let app = migrated.first(where: { $0.name == appName }) else {
                print("CLI: migrated app not found: \(appName)"); return false
            }
            cliOK = await restoreOne(app, extDataFolders: allDataFolders,
                             running: runningBundleIDs(),
                             includeData: mode != "--restore-app-only")
        }
        for line in log { print(line) }
        return cliOK
    }
}