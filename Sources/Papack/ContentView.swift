import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

// MARK: - UI

struct ContentView: View {
    @ObservedObject var model: Model
    @State var confirmMigrate = false
    @State var recordToDelete: MigrationRecord?
    @State var updateRecordToDelete: UpdateHistoryEntry?
    @State var moveRecordToDelete: MoveHistoryEntry?
    @State var dataSearch = ""
    @State var showMigrateSheet = false
    @State var migrateIncludeData = true
    @State var migrateGuessedTicks: Set<String> = []
    @State var showDeleteAppSheet = false
    @AppStorage("papackLanguage") var papackLanguage = "auto"
    @AppStorage("deleteAlsoData") var deleteAlsoData = true  // 同时删除配对数据（默认勾选，记住上次选择）
    @State var deleteAppDataTicks: Set<String> = []   // ticked paired-data paths, default all
    @State var showDeleteDataSheet = false
    @State var deleteDataCandidates: [DataItem] = []  // snapshot when dialog opens
    @State var deleteDataTicks: Set<String> = []      // ticked paths, default all
    @State var confirmDeleteAppsFinal = false
    @State var confirmDeleteDataFinal = false
    @State var showMarkerInfo = false
    @State var updateToMigrate: UpdatePendingItem?
    @State var showAddDisk = false
    @State var editingDisk: DiskProfile?
    @State var infoDisk: DiskProfile?
    @State var diskToDelete: DiskProfile?
    @State var showMigratedApps = false
    @State var showMigratedData = false
    @State var showRestoreSheet = false
    @State var restoreIncludeData = true
    @State var showRepairIntro = false
    @State var dataMenuExpanded = false
    @State var cleanupTabHover = false
    @State var showDataMigrateSheet = false
    @State var showDataRestoreSheet = false
    @State var confirmClearRecords1 = false
    @State var confirmClearRecords2 = false
    @State var showLogSheet = false
    @State var logSearch = ""
    @State var logFilter = "全部"
    @State var confirmClearLogs = false
    @State var confirmCleanup = false
    @State var confirmCleanup2 = false
    @State var cleanupCategory: String? = nil   // nil: category cards
    @State var showCleanupRecords = false
    @State var wechatTabHover = false
    @State var confirmWeChat = false
    @State var confirmWeChat2 = false
    @State var wechatCategory: String? = nil
    @State var qqTabHover = false
    @State var confirmQQ = false
    @State var confirmQQ2 = false
    @State var qqCategory: String? = nil
    @State var logActionMsg = ""

    func sortedApps(_ items: [AppItem]) -> [AppItem] {
        switch model.sortMode {
        case "newest": return items.sorted { $0.installDate > $1.installDate }
        case "name": return items.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        default: return items.sorted { $0.size > $1.size }
        }
    }
    /// One program on the 数据迁移 page: 数据/缓存/日志/网页缓存/网站存储/窗口状态 summed into
    /// one row, selected/migrated as a whole (no single selection).
    struct DataGroup: Identifiable {
        var id: String
        var title: String
        var appPath: String
        var items: [DataItem]
        var total: Int64 { items.reduce(0) { $0 + max(0, $1.size) } }
        var computing: Bool { items.contains { $0.size == -1 } }
        var mtime: Double { items.map(\.mtime).max() ?? 0 }
        func sum(_ kinds: [String]) -> Int64 {
            items.filter { kinds.contains($0.kind) }.reduce(0) { $0 + max(0, $1.size) }
        }
        var breakdown: String {
            var parts: [String] = []
            let data = sum(["Containers", "GroupContainers", "AppSupport"])
            let cache = sum(["Caches"]), logs = sum(["Logs"])
            if items.contains(where: { ["Containers", "GroupContainers", "AppSupport"].contains($0.kind) }) {
                parts.append("数据 \(FS.fmtSize(data))")
            }
            if items.contains(where: { $0.kind == "Caches" }) {
                parts.append("缓存 \(FS.fmtSize(cache))")
            }
            if items.contains(where: { $0.kind == "Logs" }) {
                parts.append("日志 \(FS.fmtSize(logs))")
            }
            if items.contains(where: { $0.kind == "WebKit" }) {
                parts.append("网页缓存 \(FS.fmtSize(sum(["WebKit"])))")
            }
            if items.contains(where: { $0.kind == "HTTPStorages" }) {
                parts.append("网站存储 \(FS.fmtSize(sum(["HTTPStorages"])))")
            }
            if items.contains(where: { $0.kind == "SavedState" }) {
                parts.append("窗口状态 \(FS.fmtSize(sum(["SavedState"])))")
            }
            parts.append("\(items.count) 项整组迁移")
            return parts.joined(separator: " · ")
        }
    }
    func groupData(_ items: [DataItem]) -> [DataGroup] {
        var order: [String] = []
        var map: [String: DataGroup] = [:]
        for d in items {
            let key = Model.dataGroupKey(d)
            if map[key] == nil {
                order.append(key)
                map[key] = DataGroup(id: key, title: d.appName,
                                     appPath: d.appPath, items: [])
            }
            map[key]?.items.append(d)
            if map[key]?.appPath.isEmpty == true, !d.appPath.isEmpty {
                map[key]?.appPath = d.appPath
            }
        }
        var groups = order.compactMap { map[$0] }
        switch model.sortMode {
        case "newest": groups.sort { $0.mtime > $1.mtime }
        case "name": groups.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
        default: groups.sort { $0.total > $1.total }
        }
        return groups
    }
    var migratedDataItems: [DataItem] {
        let q = dataSearch.trimmingCharacters(in: .whitespaces).lowercased()
        var items = model.dataItems.filter(\.migrated)
        if !q.isEmpty {
            items = items.filter {
                $0.appName.lowercased().contains(q) || $0.name.lowercased().contains(q)
                    || $0.bundleID.lowercased().contains(q)
            }
        }
        switch model.sortMode {
        case "newest": return items.sorted { $0.mtime > $1.mtime }
        case "name": return items.sorted { $0.appName.localizedCompare($1.appName) == .orderedAscending }
        default: return items.sorted { $0.size > $1.size }
        }
    }
    var visibleData: [DataItem] {
        // 已迁移数据只放在底部折叠的「已迁移数据」里，不混进分类列表。
        var items: [DataItem]
        switch model.dataCategory {
        case "orphan": items = model.dataItems.filter { !$0.migrated && $0.isOrphan && !$0.isSystem }
        case "suspected": items = model.dataItems.filter { !$0.migrated && $0.isSuspectedOrphan && !$0.isSystem }
        case "system": items = model.dataItems.filter { !$0.migrated && $0.isSystem }
        case "unknown": items = model.dataItems.filter { !$0.migrated && $0.confidence == "unknown" }
        default:  // 应用数据: identified app data only; unknown stays in 未知
            items = model.dataItems.filter {
                !$0.migrated && !$0.isSystem && !$0.isOrphan && !$0.isSuspectedOrphan
                    && $0.confidence != "unknown" && $0.appName != "未知"
                    && $0.size != 0 }
        }
        let q = dataSearch.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            items = items.filter {
                $0.appName.lowercased().contains(q) || $0.name.lowercased().contains(q)
                    || $0.bundleID.lowercased().contains(q)
            }
        }
        return items
    }
    func categoryCount(_ cat: String) -> Int {
        // Counts are programs (groups), matching the grouped list:
        // one row = one program, 数据/缓存/日志/网页缓存/网站存储/窗口状态 summed.
        let items: [DataItem]
        switch cat {
        case "orphan": items = model.dataItems.filter { !$0.migrated && $0.isOrphan && !$0.isSystem }
        case "suspected": items = model.dataItems.filter { !$0.migrated && $0.isSuspectedOrphan && !$0.isSystem }
        case "system": items = model.dataItems.filter { !$0.migrated && $0.isSystem }
        case "unknown": items = model.dataItems.filter { !$0.migrated && $0.confidence == "unknown" }
        default: items = model.dataItems.filter {
            !$0.migrated && !$0.isSystem && !$0.isOrphan && !$0.isSuspectedOrphan
                && $0.confidence != "unknown" && $0.appName != "未知"
                && $0.size != 0 }
        }
        return Set(items.map { Model.dataGroupKey($0) }).count
    }
    var sortedData: [DataItem] {
        switch model.sortMode {
        case "newest": return visibleData.sorted { $0.mtime > $1.mtime }
        case "name": return visibleData.sorted { $0.appName.localizedCompare($1.appName) == .orderedAscending }
        default: return visibleData.sorted { $0.size > $1.size }
        }
    }

    var tabTitle: String {
        switch model.tab {
        case 1: return "数据迁移"
        case 2: return "迁移记录"
        case 3: return "待处理"
        case 4: return "一键清理"
        case 5: return "微信专清"
        case 6: return "QQ专清"
        default: return "应用迁移"
        }
    }
    var tabSubtitle: String {
        switch model.tab {
        case 1: return "一个程序一行：数据/缓存/日志/网页缓存/网站存储/窗口状态体积总和，整组迁移不可单选（设置不动）"
        case 2: return "迁移与更新处理记录同列表按时间排；删记录不动文件，记号文件还在仍可识别"
        case 3: return "已迁移应用更新后装回内置盘变双份时出现在这里，合并成一份迁回外置盘；运行中的应用只提醒，绝不擅自关闭"
        case 4: return "先扫描，再按分类看清单；默认全选，不想清的取消勾选；可选操作默认不选"
        case 5: return "按图片/视频/文件/语音和月份清理微信媒体与缓存；聊天数据库、登录、配置不动，移入废纸篓可恢复"
        case 6: return "按图片/视频/文件/语音和月份清理QQ媒体与缓存；聊天数据库、登录、配置不动，移入废纸篓可恢复"
        default: return "勾选应用一键搬到外置盘，原位置留符号链接"
        }
    }

    func sidebarTab(_ tag: Int, _ icon: String, _ label: String, _ count: Int, alert: Bool = false) -> some View {
        Button {
            if tag == 1 {
                if model.tab == 1 { dataMenuExpanded.toggle() }
                else { model.tab = 1; dataMenuExpanded = true }
            } else { model.tab = tag }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
                    .frame(width: 20)
                Text(L(label)).font(.system(size: 13.5, weight: model.tab == tag ? .semibold : .regular))
                if tag == 1 {
                    Image(systemName: dataMenuExpanded && model.tab == 1 ? "chevron.down" : "chevron.right")
                        .font(.caption2).foregroundStyle(model.tab == tag ? .white.opacity(0.85) : .secondary)
                }
                Spacer()
                Text(L("\(count)")).font(.caption.monospacedDigit())
                    .foregroundStyle(alert && count > 0 ? .white
                                     : model.tab == tag ? .white.opacity(0.85) : .secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(alert && count > 0 ? Color.red
                                : model.tab == tag ? Color.white.opacity(0.22) : Color.primary.opacity(0.06),
                                in: Capsule())
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .foregroundStyle(model.tab == tag ? Color.white : Color.primary)
            .background(model.tab == tag ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 一键清理单独成框：与上面四项拉开距离，香槟金细边 +
    /// 淡金底（选中时深金渐变），克制不夸张，一眼能分开
    /// 「迁移」和「清理」两组功能。
    var cleanupSidebarTab: some View {
        let selected = model.tab == 4
        let goldDeep = Color(red: 0.58, green: 0.42, blue: 0.10)
        let gold = Color(red: 0.76, green: 0.58, blue: 0.18)
        let goldLight = Color(red: 0.94, green: 0.83, blue: 0.52)
        let ink = Color(red: 0.36, green: 0.27, blue: 0.09)
        return Button { model.tab = 4 } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(selected ? Color.white.opacity(0.22) : gold.opacity(0.16))
                        .frame(width: 30, height: 30)
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : goldDeep)
                }
                Text(L("一键清理"))
                    .font(.system(size: 17, weight: .bold))
                    .tracking(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 11).padding(.vertical, 11)
            .foregroundStyle(selected ? Color.white : ink)
            .background {
                if selected {
                    LinearGradient(colors: [gold, goldDeep],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    LinearGradient(colors: [Color(red: 1.0, green: 0.985, blue: 0.93)
                                                .opacity(cleanupTabHover ? 1.0 : 0.92),
                                            Color(red: 0.965, green: 0.905, blue: 0.74)
                                                .opacity(cleanupTabHover ? 1.0 : 0.88)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(LinearGradient(colors: [goldLight, goldDeep.opacity(0.75)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1.2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .stroke(Color.white.opacity(selected ? 0.28 : 0.65), lineWidth: 1)
                    .padding(1)
            }
            .shadow(color: gold.opacity(selected ? 0.38 : 0.20),
                    radius: selected ? 8 : 5, y: 3)
            .scaleEffect(cleanupTabHover && !selected ? 1.012 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { cleanupTabHover = $0 }
        .animation(.easeInOut(duration: 0.16), value: cleanupTabHover)
        .animation(.easeInOut(duration: 0.18), value: selected)
        .help(L("一键清理：扫描缓存、日志、旧版本等垃圾，确认后直接彻底删除"))
    }

    /// 微信专清入口：一键清理页扫描圆框下面左侧，微信绿 +
    /// 双气泡标志，与 QQ 专清左右并排，颜色一眼分清。
    var wechatCleanupEntry: some View {
        let selected = model.tab == 5
        let greenDeep = Color(red: 0.03, green: 0.52, blue: 0.24)
        let green = Color(red: 0.07, green: 0.72, blue: 0.32)
        let greenLight = Color(red: 0.45, green: 0.92, blue: 0.58)
        let ink = Color(red: 0.04, green: 0.36, blue: 0.18)
        return Button { model.tab = 5 } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(selected ? Color.white.opacity(0.22) : green.opacity(0.16))
                        .frame(width: 30, height: 30)
                    WeChatLogo(size: 19,
                               bubble: selected ? .white : greenDeep,
                               eye: selected ? greenDeep : .white)
                }
                Text(L("微信专清"))
                    .font(.system(size: 17, weight: .bold))
                    .tracking(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 11).padding(.vertical, 11)
            .foregroundStyle(selected ? Color.white : ink)
            .background {
                if selected {
                    LinearGradient(colors: [green, greenDeep],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    LinearGradient(colors: [Color(red: 0.93, green: 1.0, blue: 0.95)
                                                .opacity(wechatTabHover ? 1.0 : 0.92),
                                            Color(red: 0.78, green: 0.96, blue: 0.84)
                                                .opacity(wechatTabHover ? 1.0 : 0.88)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(LinearGradient(colors: [greenLight, greenDeep.opacity(0.75)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1.2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .stroke(Color.white.opacity(selected ? 0.28 : 0.65), lineWidth: 1)
                    .padding(1)
            }
            .shadow(color: green.opacity(selected ? 0.38 : 0.20),
                    radius: selected ? 8 : 5, y: 3)
            .scaleEffect(wechatTabHover && !selected ? 1.012 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { wechatTabHover = $0 }
        .animation(.easeInOut(duration: 0.16), value: wechatTabHover)
        .animation(.easeInOut(duration: 0.18), value: selected)
        .help(L("微信专清：按图片/视频/文件/语音和月份清理微信媒体与缓存，聊天数据库与登录不动"))
    }

    /// QQ专清入口：一键清理页扫描圆框下面右侧，QQ蓝 +
    /// 官方 logo，与微信专清左右并排，颜色一眼分清。
    var qqCleanupEntry: some View {
        let selected = model.tab == 6
        let blueDeep = Color(red: 0.02, green: 0.36, blue: 0.78)
        let blue = Color(red: 0.05, green: 0.55, blue: 1.0)
        let blueLight = Color(red: 0.45, green: 0.75, blue: 1.0)
        let ink = Color(red: 0.03, green: 0.28, blue: 0.62)
        return Button { model.tab = 6 } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(selected ? Color.white.opacity(0.22) : blue.opacity(0.16))
                        .frame(width: 30, height: 30)
                    QQLogo(size: 24,
                               bubble: selected ? .white : blueDeep,
                               eye: selected ? blueDeep : .white)
                }
                Text(L("QQ专清"))
                    .font(.system(size: 17, weight: .bold))
                    .tracking(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 11).padding(.vertical, 11)
            .foregroundStyle(selected ? Color.white : ink)
            .background {
                if selected {
                    LinearGradient(colors: [blue, blueDeep],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    LinearGradient(colors: [Color(red: 0.92, green: 0.97, blue: 1.0)
                                                .opacity(qqTabHover ? 1.0 : 0.92),
                                            Color(red: 0.78, green: 0.89, blue: 1.0)
                                                .opacity(qqTabHover ? 1.0 : 0.88)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(LinearGradient(colors: [blueLight, blueDeep.opacity(0.75)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1.2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .stroke(Color.white.opacity(selected ? 0.28 : 0.65), lineWidth: 1)
                    .padding(1)
            }
            .shadow(color: blue.opacity(selected ? 0.38 : 0.20),
                    radius: selected ? 8 : 5, y: 3)
            .scaleEffect(qqTabHover && !selected ? 1.012 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { qqTabHover = $0 }
        .animation(.easeInOut(duration: 0.16), value: qqTabHover)
        .animation(.easeInOut(duration: 0.18), value: selected)
        .help(L("QQ专清：按图片/视频/文件/语音和月份清理QQ媒体与缓存，聊天数据库与登录不动"))
    }

    /// 微信 / QQ 专清左右并排，放在一键清理扫描圆框下面；
    /// 扫完的分类页同样放在圆环下面，免得扫完找不到入口。
    @ViewBuilder var socialCleanupEntries: some View {
        // WeChat/QQ cleanup only exists for Chinese users: hide both
        // entries entirely in every other UI language.
        if PapackLang.effective == .zhCN || PapackLang.effective == .zhTW {
            HStack(spacing: 14) {
                wechatCleanupEntry
                qqCleanupEntry
            }
            .frame(maxWidth: 540)
        }
    }

    func folderCompact(label: String, value: Binding<String>) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L(label)).font(.caption2).foregroundStyle(.secondary)
                Text(value.wrappedValue).font(.caption.monospaced())
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 2)
            Image(systemName: FS.exists(value.wrappedValue)
                  ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(FS.exists(value.wrappedValue) ? .green : .orange)
                .help(L(FS.exists(value.wrappedValue) ? "文件夹存在" : "文件夹不存在（盘没挂载？迁移时会自动创建）"))
            Button {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.directoryURL = URL(fileURLWithPath: value.wrappedValue)
                if panel.runModal() == .OK, let url = panel.url {
                    value.wrappedValue = url.path
                }
            } label: { Image(systemName: "folder") }
            .buttonStyle(.borderless)
            .help(L("选择\(label)"))
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(.white.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white.opacity(0.6), lineWidth: 1))
    }

    var sortPicker: some View {
        HStack(spacing: 5) {
            Text(L("排序")).font(.caption).foregroundStyle(.secondary)
            Picker(L(""), selection: $model.sortMode) {
                Text(L("体积大到小")).tag("size")
                Text(L("最新安装")).tag("newest")
                Text(L("名称")).tag("name")
            }
            .labelsHidden().fixedSize()
        }
    }

    func dataSubTab(_ tag: String, _ label: String) -> some View {
        Button { model.tab = 1; model.dataCategory = tag } label: {
            HStack(spacing: 6) {
                Text(L(label)).font(.system(size: 12.5, weight: model.dataCategory == tag ? .semibold : .regular))
                Spacer()
                Text(L("\(categoryCount(tag))")).font(.caption2.monospacedDigit())
                    .foregroundStyle(model.dataCategory == tag ? Color.accentColor : .secondary)
            }
            .padding(.leading, 30).padding(.trailing, 10).padding(.vertical, 5)
            .foregroundStyle(model.dataCategory == tag ? Color.accentColor : Color.primary.opacity(0.75))
            .background(model.dataCategory == tag ? Color.accentColor.opacity(0.12) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func capacityBox(_ title: String, _ bytes: Int64?) -> some View {
        VStack(spacing: 1) {
            Text(L(title)).font(.caption2).foregroundStyle(.secondary)
            Text(L(bytes.map(FS.fmtSize) ?? "未知")).font(.caption.bold()).monospacedDigit().lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    /// Capacity bar + 总/已用/剩余 for one profile's volume.
    func capacityStatus(_ profile: DiskProfile) -> some View {
        // Sidebar reads only the lightweight cache filled off-main;
        // diskutil/smartctl rows load only in the info sheet.
        let connected = model.isDiskConnected(profile)
        let info = connected == true ? model.capacityCache[profile.id] : nil
        return VStack(alignment: .leading, spacing: 3) {
            if connected == nil {
                Capsule().fill(Color.gray.opacity(0.30)).frame(height: 6)
                HStack(spacing: 5) {
                    Circle().fill(Color.gray).frame(width: 7, height: 7)
                    Text(L("正在检测外置盘…")).font(.caption2.bold()).foregroundStyle(.secondary)
                }
            } else if connected == false {
                Capsule().fill(Color.red.opacity(0.35)).frame(height: 6)
                HStack(spacing: 5) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(L("已断开：这块盘没挂载，接上后自动恢复（每 5 秒检测一次）"))
                        .font(.caption2.bold()).foregroundStyle(.red)
                }
            } else if let info, info.total > 0 {
                let frac = info.used.map { min(1, Double($0) / Double(info.total)) }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.10))
                        if let frac {
                            Capsule().fill(frac > 0.9 ? Color.red : Color.blue)
                                .frame(width: max(4, geo.size.width * frac))
                        }
                    }
                }
                .frame(height: 6)
                HStack(spacing: 6) {
                    capacityBox("总容量", info.total)
                    capacityBox("已用", info.used)
                    capacityBox("剩余", info.available)
                }
            } else {
                Text(L("容量读取中…"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    func diskProfileRow(_ profile: DiskProfile) -> some View {
        let active = model.activeProfile?.id == profile.id
        let mounted = model.isDiskConnected(profile)
        return Button { model.selectDiskProfile(profile) } label: {
            HStack(spacing: 7) {
                Image(systemName: active ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(profile.name)
                            .font(.system(size: 13, weight: active ? .semibold : .regular))
                            .lineLimit(1)
                        Circle().fill(mounted == nil ? Color.gray
                                      : mounted == true ? Color.green : Color.red)
                            .frame(width: 7, height: 7)
                            .help(L(mounted == nil ? "正在检测…"
                                  : mounted == true ? "已连接"
                                  : "已断开（盘没挂载，每 5 秒检测一次，接上自动恢复）"))
                        if mounted == true,
                           let conn = model.capacityCache[profile.id]?.connection,
                           !conn.isEmpty {
                            badge(L(conn), conn == "USB" ? .green : .orange)
                        }
                        if mounted == nil { badge(L("检测中"), .gray) }
                        if mounted == false { badge(L("已断开"), .red) }
                        if active { badge(L("当前"), .blue) }
                    }
                    Text(L("\(profile.appFolder) · \(profile.dataFolder)"))
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 2)
                Button { infoDisk = profile } label: {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("查看「\(profile.name)」硬盘信息（容量、格式、健康度）"))
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(active ? Color.accentColor.opacity(0.12) : Color.white.opacity(0.35),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .stroke(active ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.6),
                        lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L(active ? "新迁移去这块盘" : "点选切换：新迁移去「\(profile.name)」"))
        .contextMenu {
            Button(L("硬盘信息…")) { infoDisk = profile }
            Button(L("编辑…")) { editingDisk = profile }
            Button(L("删除配置…"), role: .destructive) { diskToDelete = profile }
                .disabled(model.diskProfiles.count <= 1)
        }
    }

    var extDiskModule: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "externaldrive.fill").foregroundStyle(.blue)
                Text(L("外置盘")).font(.system(size: 13, weight: .bold))
                Spacer()
                Button { showAddDisk = true } label: {
                    Image(systemName: "plus.circle.fill").foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
                .help(L("添加外置盘（可添加多个，如 Disk、NAS；迁移时选当前用哪个）"))
            }
            ForEach(model.diskProfiles) { profile in
                diskProfileRow(profile)
            }
            if let active = model.activeProfile {
                capacityStatus(active)
            }
            Text(L("点选当前盘，新迁移去那里；已迁移的更新时回各自原来的盘。"))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.blue.opacity(0.25), lineWidth: 1))
        .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
        .sheet(isPresented: $showAddDisk) {
            DiskProfileEditor(model: model, editing: nil)
        }
        .sheet(item: $editingDisk) { profile in
            DiskProfileEditor(model: model, editing: profile)
        }
        .sheet(item: $infoDisk) { profile in
            DiskInfoView(profile: profile, canDelete: model.diskProfiles.count > 1) { model.deleteDiskProfile(profile) }
        }
        .alert(Text(verbatim: L("删除外置盘配置「\(diskToDelete?.name ?? "")」？")),
               isPresented: Binding(get: { diskToDelete != nil },
                                    set: { if !$0 { diskToDelete = nil } })) {
            Button(L("取消"), role: .cancel) { diskToDelete = nil }
            Button(L("删除配置"), role: .destructive) {
                if let p = diskToDelete { model.deleteDiskProfile(p) }
                diskToDelete = nil
            }
        } message: {
            Text(L("只删配置，盘上的应用和数据文件不动。已迁移到这块盘的应用/数据仍按迁移记录和记号文件识别，更新时仍回这块盘。"))
        }
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("Papack")).font(.title3.bold())
                    Text(L("应用数据搬家与清理")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            extDiskModule
            // 上面四项（迁移组）收进一个白色毛玻璃框，与外置盘
            // 模块同风格；一键清理往下单独放金色框，分组一眼分清。
            VStack(spacing: 4) {
                sidebarTab(0, "app.badge", "应用迁移", model.apps.count)
                sidebarTab(1, "folder", "数据迁移", categoryCount("all"))
                if model.tab == 1 && dataMenuExpanded {
                    VStack(spacing: 1) {
                        dataSubTab("all", "应用数据")
                        dataSubTab("orphan", "应用残留数据")
                        dataSubTab("suspected", "疑似孤儿")
                        dataSubTab("system", "系统")
                        dataSubTab("unknown", "未知")
                    }
                    .padding(.vertical, 2)
                }
                sidebarTab(2, "clock.arrow.circlepath", "迁移记录",
                           model.records.count + model.updateHistory.count
                               + model.moveHistory.count)
                sidebarTab(3, "arrow.2.circlepath", "待处理", model.pendingUpdates.count, alert: true)
            }
            .padding(6)
            .background(.white.opacity(0.50), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13)
                .stroke(Color.white.opacity(0.65), lineWidth: 1))
            .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
            cleanupSidebarTab
                .padding(.top, 6)
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "globe")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 26, height: 26)
                Picker("", selection: $papackLanguage) {
                    ForEach(PapackLang.allCases, id: \.rawValue) { lang in
                        Text(lang.label).tag(lang.rawValue)
                    }
                }
                .labelsHidden()
                .onChange(of: papackLanguage) { _ in
                    // WeChat/QQ tabs don't exist outside Chinese UI:
                    // switching language while on one returns to cleanup.
                    let lang = PapackLang.effective
                    if lang != .zhCN && lang != .zhTW && (model.tab == 5 || model.tab == 6) {
                        model.tab = 4
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.regular)
            }
            .padding(.bottom, 2)
            HStack(spacing: 6) {
                Button {
                    if model.hasSelfUpdate { model.performSelfUpdate() }
                    else if let u = URL(string: "https://github.com/\(Model.githubRepo)") {
                        NSWorkspace.shared.open(u)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(L("v\(Model.appVersion)"))
                            .font(.caption).foregroundStyle(.secondary)
                        if model.hasSelfUpdate {
                            Image(systemName: "arrow.up.circle.fill")
                                .foregroundStyle(.red)
                            Text(L("有新版 v\(model.latestVersion ?? "")"))
                                .font(.caption.bold()).foregroundStyle(.red)
                        }
                        if model.updatingSelf { ProgressView().controlSize(.small) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L(model.hasSelfUpdate
                      ? "点一下在线升级到 v\(model.latestVersion ?? "")（下载 GitHub Release 安装包替换并重启）"
                      : "Papack v\(Model.appVersion)，点击打开 GitHub"))
            }
        }
        .padding(14)
        .frame(width: 240)
        .background(.ultraThinMaterial)
        .overlay(alignment: .trailing) {
            Rectangle().fill(.white.opacity(0.5)).frame(width: 1)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L(tabTitle)).font(.title2.bold())
                        Text(L(tabSubtitle)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    // Cleanup/WeChat/QQ tabs have their own scan
                    // UI: no 一键修复/刷新 buttons there (tab 6 QQ
                    // was missing from this exclusion).
                    if model.tab != 4 && model.tab != 5 && model.tab != 6 {
                    Button {
                        showRepairIntro = true
                    } label: {
                        if model.repairing {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                Text(L("修复中…")).font(.callout)
                            }
                        } else {
                            Label(L("一键修复"), systemImage: "wrench.and.screwdriver").font(.callout)
                        }
                    }
                    .disabled(model.operationBusy || model.repairing)
                    .help(L("点开先看说明，再开始修复：核对已迁移应用/数据链接、启动台入口、Dock 图标指向。盘没接上时只提示不乱修"))
                    Button {
                        model.refresh()
                    } label: {
                        Label(L("刷新"), systemImage: "arrow.clockwise").font(.callout)
                    }
                    .disabled(model.operationBusy)
                    .help(L("重新扫描应用与数据"))
                    }
                }
            if model.tab == 0 {
                VStack(spacing: 6) {
                    appList(items: sortedApps(model.apps), selection: $model.selected, migrated: false)
                    if !model.migrated.isEmpty {
                        HStack {
                            Button { showMigratedApps.toggle() } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: showMigratedApps ? "chevron.down" : "chevron.right")
                                        .font(.caption.bold())
                                    Text(L("已迁移应用（\(model.migrated.count)）")).font(.headline)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                        if showMigratedApps {
                            appList(items: sortedApps(model.migrated), selection: $model.selectedMigrated, migrated: true)
                                .frame(height: 150)
                        }
                    }
                }
            } else if model.tab == 1 {
                dataList
            } else if model.tab == 3 {
                updateList
            } else if model.tab == 4 {
                cleanupList
            } else if model.tab == 5 {
                wechatList
            } else if model.tab == 6 {
                qqList
            } else {
                recordsList
            }

            HStack {
                Spacer()
                if model.tab == 0 {
                    Text(L("已选 \(model.selected.count + model.selectedMigrated.count) 个")).foregroundStyle(.secondary)
                    Button(L("删除选中应用…"), role: .destructive) {
                        var ticks = Set<String>()
                        for app in selectedAppsForDelete {
                            let pair = model.pairedData(for: app)
                            for d in pair.confirmed + pair.guessed { ticks.insert(d.path) }
                        }
                        deleteAppDataTicks = ticks
                        showDeleteAppSheet = true
                    }
                    .disabled(model.operationBusy || (model.selected.isEmpty && model.selectedMigrated.isEmpty))
                    Button(L("迁回本机")) {
                        restoreIncludeData = true
                        showRestoreSheet = true
                    }
                    .disabled(model.operationBusy || model.selectedMigrated.isEmpty)
                    .help(L("选中已迁移应用后可点：把应用（可选同时数据）迁回本机，外置清理干净"))
                    Button(L("一键迁移到外置盘")) {
                        migrateIncludeData = true; migrateGuessedTicks = []
                        showMigrateSheet = true
                    }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.operationBusy || model.selected.isEmpty)
                } else if model.tab == 1 {
                    Text(L("已选 \(model.selectedData.count + model.selectedMigratedData.count) 个")).foregroundStyle(.secondary)
                    Button(L("数据迁回本机")) { showDataRestoreSheet = true }
                        .disabled(model.operationBusy || model.selectedMigratedData.isEmpty)
                        .help(L("选中底部「已迁移数据」后可点：单独把数据迁回本机，原位置链接还原成真实数据"))
                    Button(L("删除选中数据…"), role: .destructive) {
                        // List EVERYTHING that would be deleted (whole
                        // program group), all ticked by default; the user
                        // unticks what to keep (e.g. cache vs login data).
                        var seen = Set<String>()
                        var cands: [DataItem] = []
                        for mig in [false, true] {
                            let sel = mig ? model.selectedMigratedData
                                          : model.selectedData
                            for d in model.expandedDataTargets(selected: sel, migrated: mig)
                            where seen.insert(d.path).inserted { cands.append(d) }
                        }
                        deleteDataCandidates = cands.sorted { $0.size > $1.size }
                        deleteDataTicks = Set(cands.map(\.path))
                        showDeleteDataSheet = true
                    }
                        .disabled(model.operationBusy
                                  || (model.selectedData.isEmpty
                                      && model.selectedMigratedData.isEmpty))
                    Button(L("只迁移数据")) { showDataMigrateSheet = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.operationBusy || !model.dataItems.contains {
                            model.selectedData.contains($0.path) && !$0.migrated })
                } else if model.tab == 4 {
                    if model.cleanupScanned && !model.cleanupScanning {
                        let ticked = model.cleanupItems.filter { model.cleanupTicks.contains($0.path) }
                        Text(L("已勾选 \(ticked.count) 项 · \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))\(model.cleanupActionTicks.isEmpty ? "" : " + 可选操作 \(model.cleanupActionTicks.count) 个") · 点上方圆形按钮清理"))
                            .foregroundStyle(.secondary)
                    }
                    Button { showCleanupRecords = true } label: {
                        Label(L("清理记录"), systemImage: "clock.arrow.circlepath")
                    }
                    .help(L("查看历次一键清理的扫描与清理结果"))
                } else if model.tab == 5 {
                    if model.wechatScanned && !model.wechatScanning {
                        let ticked = model.wechatBuckets.filter { model.wechatTicks.contains($0.id) }
                        Text(L("已勾选 \(ticked.count) 组 · \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size })) · 点上方圆形按钮清理，移入废纸篓可恢复"))
                            .foregroundStyle(.secondary)
                    }
                } else if model.tab == 6 {
                    if model.qqScanned && !model.qqScanning {
                        let ticked = model.qqBuckets.filter { model.qqTicks.contains($0.id) }
                        Text(L("已勾选 \(ticked.count) 组 · \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size })) · 点上方圆形按钮清理，移入废纸篓可恢复"))
                            .foregroundStyle(.secondary)
                    }
                } else if model.tab == 3 {
                    Text(L(model.pendingUpdates.isEmpty
                         ? "没有待处理的更新双份"
                         : "待处理 \(model.pendingUpdates.count) 个")).foregroundStyle(.secondary)
                    Text(L("处理完的记录在「迁移记录」里")).foregroundStyle(.secondary)
                } else {
                    Text(L("删记录不动文件；记号文件还在，仍可识别")).foregroundStyle(.secondary)
                    Menu {
                        Button(L("扫描重建记录")) { model.rebuildRecords(); model.refresh() }
                            .disabled(model.operationBusy)
                        Button(L("清除全部记录"), role: .destructive) { confirmClearRecords1 = true }
                            .disabled(model.operationBusy
                                      || (model.records.isEmpty && model.moveHistory.isEmpty
                                          && model.updateHistory.isEmpty))
                    } label: {
                        Label(L("记录"), systemImage: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                if model.loading {
                    ProgressView().controlSize(.small)
                    Text(L(model.loadProgress)).font(.caption).foregroundStyle(.secondary)
                }
                if model.busy { ProgressView().controlSize(.small) }
            }

            if model.tab != 4 && model.tab != 5 && model.tab != 6 { logView }
            }
            .padding(14)
        }
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.94, green: 0.97, blue: 1.0),
                                        Color(red: 0.98, green: 0.98, blue: 0.99)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(Color.blue.opacity(0.16))
                    .frame(width: 340, height: 340).blur(radius: 70)
                    .offset(x: -260, y: -190)
                Circle().fill(Color.teal.opacity(0.13))
                    .frame(width: 300, height: 300).blur(radius: 70)
                    .offset(x: 300, y: 210)
            }
            .ignoresSafeArea()
        }
        .preferredColorScheme(.light)
        .frame(minWidth: 780, minHeight: 500)
        .onAppear {
            if model.log.isEmpty { model.loadPersistedLog() }
            model.autoUpdateCheckArmed = true
            model.checkSelfUpdate()
            model.startDiskWatch()
            model.refresh()
            // One-time: force the new 946x644 size once, in case a saved
            // frame from the old larger window survived the defaults clear.
            let defaults = UserDefaults.standard
            if !defaults.bool(forKey: "windowSizeApplied946x644v2") {
                DispatchQueue.main.async {
                    if let w = NSApplication.shared.windows.first(where: { $0.isVisible }) {
                        w.setContentSize(NSSize(width: 946, height: 644))
                        w.center()
                    }
                    defaults.set(true, forKey: "windowSizeApplied946x644v2")
                }
            }
        }
        .confirmationDialog(Text(verbatim: L("清除全部迁移记录？")), isPresented: $confirmClearRecords1) {
            Button(L("清除全部记录"), role: .destructive) { confirmClearRecords2 = true }
            Button(L("取消"), role: .cancel) {}
        } message: {
            Text(L("迁移记录、更新记录、迁回记录全部清除。只删记录，应用和数据文件都不动；记号文件还在，之后可扫描重建。"))
        }
        .confirmationDialog(Text(verbatim: L("再次确认：真的清除全部记录？")), isPresented: $confirmClearRecords2) {
            Button(L("确认清除全部"), role: .destructive) { model.clearAllRecords() }
            Button(L("取消"), role: .cancel) {}
        } message: {
            Text(L("这一步会把迁移记录列表清空。文件不动，记号还在。"))
        }
        .confirmationDialog(Text(verbatim: L("删除这条记录？")), isPresented: Binding(
            get: { recordToDelete != nil }, set: { if !$0 { recordToDelete = nil } })) {
            Button(L("只删记录"), role: .destructive) {
                if let r = recordToDelete { model.deleteRecord(r) }
                recordToDelete = nil
            }
            Button(L("取消"), role: .cancel) { recordToDelete = nil }
        } message: {
            Text(L("只删除这条记录，应用和数据文件都不动。外置数据里的记号文件还在，之后仍可识别已迁移数据，不用担心。"))
        }
        .confirmationDialog(Text(verbatim: L("删除这条更新记录？")), isPresented: Binding(
            get: { updateRecordToDelete != nil }, set: { if !$0 { updateRecordToDelete = nil } })) {
            Button(L("只删记录"), role: .destructive) {
                if let e = updateRecordToDelete { model.deleteUpdateHistory(e) }
                updateRecordToDelete = nil
            }
            Button(L("取消"), role: .cancel) { updateRecordToDelete = nil }
        } message: {
            Text(L("只删除这条更新处理记录，应用和数据文件都不动。"))
        }
        .confirmationDialog(Text(verbatim: L("删除这条迁回记录？")), isPresented: Binding(
            get: { moveRecordToDelete != nil }, set: { if !$0 { moveRecordToDelete = nil } })) {
            Button(L("只删记录"), role: .destructive) {
                if let e = moveRecordToDelete { model.deleteMoveHistory(e) }
                moveRecordToDelete = nil
            }
            Button(L("取消"), role: .cancel) { moveRecordToDelete = nil }
        } message: {
            Text(L("只删除这条迁回记录，应用和数据文件都不动。"))
        }
        .sheet(isPresented: Binding(
            get: { model.updateNotice != nil || model.repairResult != nil },
            set: { if !$0 { model.updateNotice = nil; model.repairResult = nil } })) {
            updateNoticeSheet
        }
        .confirmationDialog(Text(verbatim: L("确认处理更新双份？")), isPresented: Binding(
            get: { updateToMigrate != nil },
            set: { if !$0 { updateToMigrate = nil } })) {
            Button(L(updateToMigrate?.status == "olderInternal" ? "删内置旧版并恢复链接" : (updateToMigrate?.status == "manualDuplicate" ? "处理双份并补记录" : "立即迁移"))) {
                if let item = updateToMigrate { model.migratePendingUpdate(item) }
                updateToMigrate = nil
            }
            Button(L("取消"), role: .cancel) { updateToMigrate = nil }
        } message: {
            if let item = updateToMigrate {
                Text(L(item.status == "manualDuplicate"
                     ? "\(item.name) 内外各一份（内置 \(item.internalVersion)，外置 \(item.externalVersion)，无迁移记录）。处理：核对外置副本，内置副本移入废纸篓（可恢复；内置较新时先把新版迁到外置覆盖旧版），原位置恢复链接，补迁移记录和记号文件。数据不碰。"
                     : item.status == "olderInternal"
                     ? "\(item.name)：内置旧版 \(item.internalVersion) 移入废纸篓（可恢复），原位置恢复为指向外置新版 \(item.externalVersion) 的链接。之前连数据一起迁的，数据保持外置并逐项核对；只迁应用的，数据不碰。"
                     : "\(item.name)：把内置新版 \(item.internalVersion) 迁到外置盘覆盖旧版 \(item.externalVersion)（旧版移入废纸篓，可恢复），原位置恢复链接。之前连数据一起迁的，数据保持外置并逐项核对（两边都有数据完整合并成一份（独有的都保留，同名选较新的，本地不留））；只迁应用的，数据不碰。"))
            }
        }
        .sheet(isPresented: $showRepairIntro) { repairIntroSheet }
        .sheet(isPresented: $showMigrateSheet) { migrateSheet }
        .sheet(isPresented: $showDataMigrateSheet) { dataTransferSheet(restore: false) }
        .sheet(isPresented: $showDataRestoreSheet) { dataTransferSheet(restore: true) }
        .sheet(isPresented: $showLogSheet) { logSheet }
        .sheet(isPresented: $showCleanupRecords) { cleanupRecordsSheet }
        .sheet(isPresented: $model.cleanupResultShown) { cleanupResultSheet }
        .sheet(isPresented: $showRestoreSheet) { restoreSheet }
        .sheet(isPresented: $showDeleteAppSheet) { deleteAppSheet }
        .sheet(isPresented: $showDeleteDataSheet) { deleteDataSheet }
        .confirmationDialog(Text(verbatim: L("最后确认：删除应用？")), isPresented: $confirmDeleteAppsFinal) {
            Button(L("移入废纸篓"), role: .destructive) {
                model.deleteApps(selectedAppsForDelete, deleteData: deleteAlsoData, onlyDataPaths: deleteAppDataTicks)
            }
            Button(L("取消"), role: .cancel) {}
        } message: {
            Text(L(deleteAlsoData ? "选中的应用和勾选的 \(deleteAppDataTicks.count) 项配对数据将移入废纸篓，可在废纸篓恢复。未勾选的数据保留不动。" : "选中的应用将移入废纸篓，可在废纸篓恢复。数据保留不动。"))
        }
        .confirmationDialog(Text(verbatim: L("最后确认：删除数据？")), isPresented: $confirmDeleteDataFinal) {
            Button(L("移入废纸篓"), role: .destructive) {
                // ONLY the ticked rows; unticked items stay untouched.
                model.deleteDataItems(
                    deleteDataCandidates.filter { deleteDataTicks.contains($0.path) },
                    exact: true)
            }
            Button(L("取消"), role: .cancel) {}
        } message: {
            let ticked = deleteDataCandidates.filter { deleteDataTicks.contains($0.path) }
            let kept = deleteDataCandidates.count - ticked.count
            Text(L("勾选的 \(ticked.count) 项（\(FS.fmtSize(ticked.reduce(0) { $0 + max($1.size, 0) }))）将移入废纸篓，可在废纸篓恢复。"
                 + (kept > 0 ? "未勾选的 \(kept) 项保留不动。" : "")))
        }
        .confirmationDialog(Text(verbatim: L("确认一键清理？")), isPresented: $confirmCleanup) {
            Button(L("继续"), role: .destructive) { confirmCleanup2 = true }
            Button(L("取消"), role: .cancel) {}
        } message: {
            let ticked = model.cleanupItems.filter { model.cleanupTicks.contains($0.path) }
            Text(L("勾选的 \(ticked.count) 项（\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))）将直接彻底删除，不进废纸篓、不可恢复，空间立即释放。未勾选的保留不动；手动勾的需管理员项会弹一次密码，失败的留在原地并写日志。"
                 + (model.cleanupActionTicks.isEmpty ? ""
                    : "另有手动勾选的可选操作 \(model.cleanupActionTicks.count) 个将执行，标了需管理员的会弹密码框，副作用见每项说明。")))
        }
        .confirmationDialog(Text(verbatim: L("再次确认：真的开始清理？")), isPresented: $confirmCleanup2) {
            Button(L("开始清理"), role: .destructive) { model.cleanSelectedCleanup() }
            Button(L("取消"), role: .cancel) {}
        } message: {
            let ticked = model.cleanupItems.filter { model.cleanupTicks.contains($0.path) }
            Text(L("将彻底删除勾选的 \(ticked.count) 项（\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))）\(model.cleanupActionTicks.isEmpty ? "" : "和可选操作 \(model.cleanupActionTicks.count) 个")。不进废纸篓、不可恢复，空间立即释放。"))
        }
    }

    var cleanupResultSheet: some View {
        VStack(spacing: 18) {
            Image(systemName: model.cleanupFails.isEmpty
                  ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(model.cleanupFails.isEmpty ? .green : .orange)
            Text(L(model.cleanupFails.isEmpty ? "清理成功" : "清理完成"))
                .font(.title.bold())
            Text(L("已成功释放 \(FS.fmtSize(model.cleanupFreed))"))
                .font(.title2)
            Text(L("成功 \(model.cleanupOkCount) 项"))
                .foregroundStyle(.secondary)
            if !model.cleanupFails.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("失败 \(model.cleanupFails.count) 项，留在原地："))
                            .font(.headline)
                        ForEach(model.cleanupFails, id: \.self) {
                            Text(L($0)).font(.callout).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 180)
            }
            Button(L("返回")) { cleanupCategory = nil; model.dismissCleanupResultAndRescan() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(32)
        .frame(width: 460)
        .interactiveDismissDisabled()
    }

    // MARK: - 微信专清 (scan -> category cards -> month buckets)
    var wechatList: some View {
        Group {
            if model.wechatScanning {
                VStack(spacing: 18) {
                    Spacer()
                    ProgressView().controlSize(.large)
                    Text(L("正在扫描微信数据…")).font(.title3.bold())
                    Text(L("聊天图片 · 聊天视频 · 聊天文件 · 语音消息\n小程序缓存 · 网页缓存 · 表情包缓存 · 日志 · 临时文件"))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 200)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            } else if !model.wechatScanned {
                wechatScanHome
            } else if let category = wechatCategory {
                wechatDetail(category)
            } else {
                wechatCategories
            }
        }
        .onAppear { model.checkCleanupFDAOnEntry() }
        .confirmationDialog(Text(verbatim: L("确认微信专清？")), isPresented: $confirmWeChat) {
            Button(L("继续"), role: .destructive) { confirmWeChat2 = true }
            Button(L("取消"), role: .cancel) {}
        } message: {
            let ticked = model.wechatBuckets.filter { model.wechatTicks.contains($0.id) }
            Text(L("勾选的 \(ticked.count) 组 \(ticked.reduce(0) { $0 + $1.paths.count }) 个文件（\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))）将移入废纸篓，可在废纸篓恢复，清空废纸篓才真释放空间。聊天文字记录、数据库、登录、配置不动；图片/视频/文件清后需重新下载。\(WeChatScanner.isRunning ? "微信正在运行：清理会被拦截、一个文件都不动，先退出微信再重新扫描。" : "")"))
        }
        .confirmationDialog(Text(verbatim: L("再次确认：真的开始清理微信？")), isPresented: $confirmWeChat2) {
            Button(L("开始清理"), role: .destructive) { model.cleanWeChat() }
            Button(L("取消"), role: .cancel) {}
        } message: {
            let ticked = model.wechatBuckets.filter { model.wechatTicks.contains($0.id) }
            Text(L("将把勾选的 \(ticked.count) 组（\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))）移入废纸篓。未勾选的保留不动。"))
        }
    }

    var wechatDaysPicker: some View {
        Picker(L(""), selection: Binding(
            get: { model.wechatDays },
            set: { model.wechatDays = $0
                   if model.wechatScanned { model.scanWeChat() } })) {
            Text(L("全部时间")).tag(0)
            Text(L("30天前")).tag(30)
            Text(L("90天前")).tag(90)
            Text(L("180天前")).tag(180)
            Text(L("365天前")).tag(365)
        }
        .pickerStyle(.segmented)
        .frame(width: 380)
        .help(L("聊天图片/视频/文件/语音只列这个时间以前的，缓存不受影响"))
    }

    var wechatScanHome: some View {
        VStack(spacing: 18) {
            Spacer()
            WeChatLogo(size: 54, bubble: Color(red: 0.07, green: 0.72, blue: 0.32),
                       eye: .white)
            Text(L("微信专清")).font(.largeTitle.bold())
            Text(L("自动识别微信账号，按图片/视频/文件/语音和月份列清单。\n聊天文字记录、数据库、登录、配置绝不列不删；媒体须手动勾，缓存默认勾。"))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(L("媒体范围")).foregroundStyle(.secondary)
                wechatDaysPicker
            }
            Button {
                wechatCategory = nil
                model.scanWeChat()
            } label: {
                VStack(spacing: 4) {
                    WeChatLogo(size: 34, bubble: .white,
                               eye: Color(red: 0.05, green: 0.62, blue: 0.28))
                    Text(L("扫描")).font(.title3.bold())
                    Text(L("微信数据")).font(.caption)
                }
                .foregroundStyle(.white)
                .frame(width: 128, height: 128)
                .background(Circle().fill(LinearGradient(
                    colors: [Color(red: 0.10, green: 0.78, blue: 0.36),
                             Color(red: 0.03, green: 0.58, blue: 0.27)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 2))
                .shadow(color: .green.opacity(0.35), radius: 14, y: 6)
            }
            .buttonStyle(.plain)
            .disabled(model.cleanupBusy || model.wechatScanning)
            if !model.hasFDA {
                Button {
                    model.updateNotice = FS.cleanupFullDiskAccessNotice()
                } label: {
                    Text(L("未给完全磁盘访问：微信容器可能扫不全，点此看授权步骤"))
                        .font(.callout).foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
    }

    var wechatCategories: some View {
        let ticked = model.wechatBuckets.filter { model.wechatTicks.contains($0.id) }
        let release = ticked.reduce(Int64(0)) { $0 + $1.size }
        let ink = Color(red: 0.13, green: 0.16, blue: 0.20)
        let green = Color(red: 0.07, green: 0.66, blue: 0.31)
        return VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 28) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(L("微信账号"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink)
                    Text(L(model.wechatAccounts.isEmpty
                         ? "未找到微信账号数据"
                         : model.wechatAccounts.joined(separator: "、")))
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                    Text(L(WeChatScanner.isRunning ? "微信正在运行，建议退出后再清媒体"
                         : "微信未运行，可放心清理"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(WeChatScanner.isRunning ? .orange : .secondary)
                        .padding(.top, 8)
                    Text(L("移入废纸篓，可恢复；清空废纸篓才真释放"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .frame(width: 200, alignment: .leading)
                Spacer(minLength: 0)
                Button { confirmWeChat = true } label: {
                    VStack(spacing: 3) {
                        if model.busy {
                            ProgressView().controlSize(.small)
                            Text(L("清理中")).font(.system(size: 13, weight: .semibold))
                        } else {
                            WeChatLogo(size: 30, bubble: ticked.isEmpty ? .secondary : green,
                                       eye: .white)
                            Text(L("微信专清")).font(.system(size: 14, weight: .semibold))
                            Text(FS.fmtSize(release))
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit().opacity(0.72)
                        }
                    }
                    .foregroundStyle(ticked.isEmpty ? Color.secondary : ink)
                    .frame(width: 104, height: 104)
                    .background(Circle().fill(LinearGradient(
                        colors: [.white, Color(red: 0.95, green: 0.98, blue: 0.96)],
                        startPoint: .top, endPoint: .bottom)))
                    .overlay(Circle().stroke(
                        ticked.isEmpty ? Color.black.opacity(0.08)
                                       : green.opacity(0.55), lineWidth: 1))
                    .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1).padding(1))
                    .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                }
                .buttonStyle(.plain)
                .disabled(ticked.isEmpty || model.busy || model.wechatScanning)
                .help(L("把已勾选组移入废纸篓，点后二次确认"))
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 0) {
                    Text(L("预计释放")).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    Text(FS.fmtSize(release))
                        .font(.system(size: 36, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(ink).padding(.top, 2)
                    Text(L("将清 \(ticked.count) 组 · \(ticked.reduce(0) { $0 + $1.paths.count }) 个文件"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ink.opacity(0.78)).padding(.top, 6)
                    Text(L("媒体与小程序缓存须手动勾"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .frame(width: 200, alignment: .leading)
            }
            .padding(.horizontal, 28).padding(.vertical, 20)
            .background(RoundedRectangle(cornerRadius: 20)
                .fill(LinearGradient(
                    colors: [Color.white.opacity(0.82),
                             Color(red: 0.96, green: 0.98, blue: 0.97).opacity(0.72)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(RoundedRectangle(cornerRadius: 20)
                .stroke(Color.black.opacity(0.06), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 20)
                .stroke(.white.opacity(0.85), lineWidth: 1).padding(1))
            .shadow(color: .black.opacity(0.07), radius: 16, y: 6)
            HStack(spacing: 10) {
                Text(L("媒体范围")).font(.caption).foregroundStyle(.secondary)
                wechatDaysPicker
                Spacer()
                Button {
                    wechatCategory = nil
                    model.scanWeChat()
                } label: {
                    Label(L("重新扫描"), systemImage: "arrow.clockwise").font(.callout)
                }
                .disabled(model.busy || model.wechatScanning)
            }
            .padding(.horizontal, 8)
            ScrollView {
                VStack(spacing: 8) {
                    if model.wechatBuckets.isEmpty {
                        Text(L("没有扫到可清理的微信数据（账号未找到，或该时间范围内没有媒体）。"))
                            .foregroundStyle(.secondary).padding(.vertical, 24)
                    }
                    ForEach(WeChatScanner.categoryOrder, id: \.self) { category in
                        let rows = model.wechatBuckets.filter { $0.category == category }
                        if !rows.isEmpty {
                            wechatCategoryCard(category, rows: rows)
                        }
                    }
                }
                .padding(8)
            }
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            .frame(minHeight: 200)
        }
    }

    func wechatCategoryCard(_ category: String, rows: [WeChatBucket]) -> some View {
        let total = rows.reduce(0) { $0 + $1.size }
        let ticked = rows.filter { model.wechatTicks.contains($0.id) }
        return HStack(spacing: 12) {
            selectAllBox(paths: rows.map(\.id), selection: $model.wechatTicks)
            Image(systemName: WeChatScanner.categoryIcon(category))
                .font(.title2)
                .foregroundStyle(Color(red: 0.07, green: 0.66, blue: 0.31))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(L(category)).font(.headline)
                Text(L(WeChatScanner.categoryNote(category)))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(FS.fmtSize(total)).font(.headline).monospacedDigit()
                Text(L("\(rows.count) 组 · 已勾选 \(ticked.count) 组 \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.6), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { wechatCategory = category }
    }

    func wechatDetail(_ category: String) -> some View {
        let rows = model.wechatBuckets.filter { $0.category == category }
        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button { wechatCategory = nil } label: {
                    Label(L("返回分类"), systemImage: "chevron.left").font(.callout)
                }
                Image(systemName: WeChatScanner.categoryIcon(category))
                    .foregroundStyle(Color(red: 0.07, green: 0.66, blue: 0.31))
                VStack(alignment: .leading, spacing: 1) {
                    Text(L(category)).font(.headline)
                    Text(L(WeChatScanner.categoryNote(category)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                selectAllBox(paths: rows.map(\.id), selection: $model.wechatTicks)
                Text(L("\(rows.count) 组 · \(FS.fmtSize(rows.reduce(0) { $0 + $1.size }))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            List {
                if rows.isEmpty {
                    Text(L("这一类没有可清理项。")).foregroundStyle(.secondary)
                } else {
                    ForEach(rows) { bucket in wechatRow(bucket) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            .frame(minHeight: 200)
        }
    }

    func wechatRow(_ bucket: WeChatBucket) -> some View {
        HStack(spacing: 10) {
            checkBox(state: model.wechatTicks.contains(bucket.id) ? 2 : 0,
                     disabled: model.busy || model.wechatScanning) {
                if model.wechatTicks.contains(bucket.id) {
                    model.wechatTicks.remove(bucket.id)
                } else { model.wechatTicks.insert(bucket.id) }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(L(bucket.label == "全部"
                     ? "\(bucket.account) · 全部"
                     : "\(bucket.account) · \(bucket.label)"))
                    .lineLimit(1)
                Text(L("\(bucket.paths.count) 个文件｜\(bucket.note)"))
                    .font(.caption)
                    .foregroundStyle(bucket.level == 2 ? Color.red.opacity(0.85)
                                     : bucket.level == 1 ? Color.orange.opacity(0.9)
                                     : Color.green.opacity(0.9))
                    .lineLimit(2)
            }
            Spacer()
            if !bucket.defaultTicked { badge(L("须手动"), .gray) }
            badge(L(bucket.level == 0 ? "🟢可清" : bucket.level == 1 ? "🟠谨慎" : "🔴慎删"),
                  bucket.level == 0 ? .green : bucket.level == 1 ? .orange : .red)
            Text(FS.fmtSize(bucket.size)).foregroundStyle(.secondary)
                .monospacedDigit().lineLimit(1)
                .frame(width: 86, alignment: .trailing)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .contentShape(Rectangle())
        .opacity(model.wechatTicks.contains(bucket.id) ? 1 : 0.55)
        .onTapGesture {
            guard !model.busy, !model.wechatScanning else { return }
            if model.wechatTicks.contains(bucket.id) {
                model.wechatTicks.remove(bucket.id)
            } else { model.wechatTicks.insert(bucket.id) }
        }
    }

    // MARK: - QQ专清 (scan -> category cards -> month buckets)
    var qqList: some View {
        Group {
            if model.qqScanning {
                VStack(spacing: 18) {
                    Spacer()
                    ProgressView().controlSize(.large)
                    Text(L("正在扫描QQ数据…")).font(.title3.bold())
                    Text(L("聊天图片 · 聊天视频 · 聊天文件 · 语音消息\n表情包缓存 · 头像缓存 · 网页缓存 · 日志 · 临时文件"))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 200)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            } else if !model.qqScanned {
                qqScanHome
            } else if let category = qqCategory {
                qqDetail(category)
            } else {
                qqCategories
            }
        }
        .onAppear { model.checkCleanupFDAOnEntry() }
        .confirmationDialog(Text(verbatim: L("确认QQ专清？")), isPresented: $confirmQQ) {
            Button(L("继续"), role: .destructive) { confirmQQ2 = true }
            Button(L("取消"), role: .cancel) {}
        } message: {
            let ticked = model.qqBuckets.filter { model.qqTicks.contains($0.id) }
            Text(L("勾选的 \(ticked.count) 组 \(ticked.reduce(0) { $0 + $1.paths.count }) 个文件（\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))）将移入废纸篓，可在废纸篓恢复，清空废纸篓才真释放空间。聊天文字记录、数据库、登录、配置不动；图片/视频/文件清后需重新下载。\(QQScanner.isRunning ? "QQ正在运行：清理会被拦截、一个文件都不动，先退出QQ再重新扫描。" : "")"))
        }
        .confirmationDialog(Text(verbatim: L("再次确认：真的开始清理QQ？")), isPresented: $confirmQQ2) {
            Button(L("开始清理"), role: .destructive) { model.cleanQQ() }
            Button(L("取消"), role: .cancel) {}
        } message: {
            let ticked = model.qqBuckets.filter { model.qqTicks.contains($0.id) }
            Text(L("将把勾选的 \(ticked.count) 组（\(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))）移入废纸篓。未勾选的保留不动。"))
        }
    }

    var qqDaysPicker: some View {
        Picker(L(""), selection: Binding(
            get: { model.qqDays },
            set: { model.qqDays = $0
                   if model.qqScanned { model.scanQQ() } })) {
            Text(L("全部时间")).tag(0)
            Text(L("30天前")).tag(30)
            Text(L("90天前")).tag(90)
            Text(L("180天前")).tag(180)
            Text(L("365天前")).tag(365)
        }
        .pickerStyle(.segmented)
        .frame(width: 380)
        .help(L("聊天图片/视频/文件/语音只列这个时间以前的，缓存不受影响"))
    }

    var qqScanHome: some View {
        VStack(spacing: 18) {
            Spacer()
            QQLogo(size: 54, bubble: Color(red: 0.05, green: 0.55, blue: 1.0),
                       eye: .white)
            Text(L("QQ专清")).font(.largeTitle.bold())
            Text(L("自动识别QQ账号，按图片/视频/文件/语音和月份列清单。\n聊天文字记录、数据库、登录、配置绝不列不删；媒体须手动勾，缓存默认勾。"))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(L("媒体范围")).foregroundStyle(.secondary)
                qqDaysPicker
            }
            Button {
                qqCategory = nil
                model.scanQQ()
            } label: {
                VStack(spacing: 4) {
                    QQLogo(size: 34, bubble: .white,
                               eye: Color(red: 0.02, green: 0.42, blue: 0.88))
                    Text(L("扫描")).font(.title3.bold())
                    Text(L("QQ数据")).font(.caption)
                }
                .foregroundStyle(.white)
                .frame(width: 128, height: 128)
                .background(Circle().fill(LinearGradient(
                    colors: [Color(red: 0.10, green: 0.62, blue: 1.0),
                             Color(red: 0.02, green: 0.40, blue: 0.85)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 2))
                .shadow(color: .blue.opacity(0.35), radius: 14, y: 6)
            }
            .buttonStyle(.plain)
            .disabled(model.cleanupBusy || model.qqScanning)
            if !model.hasFDA {
                Button {
                    model.updateNotice = FS.cleanupFullDiskAccessNotice()
                } label: {
                    Text(L("未给完全磁盘访问：QQ容器可能扫不全，点此看授权步骤"))
                        .font(.callout).foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
    }

    var qqCategories: some View {
        let ticked = model.qqBuckets.filter { model.qqTicks.contains($0.id) }
        let release = ticked.reduce(Int64(0)) { $0 + $1.size }
        let ink = Color(red: 0.13, green: 0.16, blue: 0.20)
        let blue = Color(red: 0.04, green: 0.48, blue: 0.95)
        return VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 28) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(L("QQ账号"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink)
                    Text(L(model.qqAccounts.isEmpty
                         ? "未找到QQ账号数据"
                         : model.qqAccounts.joined(separator: "、")))
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                    Text(L(QQScanner.isRunning ? "QQ正在运行，建议退出后再清媒体"
                         : "QQ未运行，可放心清理"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(QQScanner.isRunning ? .orange : .secondary)
                        .padding(.top, 8)
                    Text(L("移入废纸篓，可恢复；清空废纸篓才真释放"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .frame(width: 200, alignment: .leading)
                Spacer(minLength: 0)
                Button { confirmQQ = true } label: {
                    VStack(spacing: 3) {
                        if model.busy {
                            ProgressView().controlSize(.small)
                            Text(L("清理中")).font(.system(size: 13, weight: .semibold))
                        } else {
                            QQLogo(size: 30, bubble: ticked.isEmpty ? .secondary : blue,
                                       eye: .white)
                            Text(L("QQ专清")).font(.system(size: 14, weight: .semibold))
                            Text(FS.fmtSize(release))
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit().opacity(0.72)
                        }
                    }
                    .foregroundStyle(ticked.isEmpty ? Color.secondary : ink)
                    .frame(width: 104, height: 104)
                    .background(Circle().fill(LinearGradient(
                        colors: [.white, Color(red: 0.95, green: 0.97, blue: 1.0)],
                        startPoint: .top, endPoint: .bottom)))
                    .overlay(Circle().stroke(
                        ticked.isEmpty ? Color.black.opacity(0.08)
                                       : blue.opacity(0.55), lineWidth: 1))
                    .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1).padding(1))
                    .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                }
                .buttonStyle(.plain)
                .disabled(ticked.isEmpty || model.busy || model.qqScanning)
                .help(L("把已勾选组移入废纸篓，点后二次确认"))
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 0) {
                    Text(L("预计释放")).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    Text(FS.fmtSize(release))
                        .font(.system(size: 36, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(ink).padding(.top, 2)
                    Text(L("将清 \(ticked.count) 组 · \(ticked.reduce(0) { $0 + $1.paths.count }) 个文件"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ink.opacity(0.78)).padding(.top, 6)
                    Text(L("媒体、表情包与动态资源须手动勾"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .frame(width: 200, alignment: .leading)
            }
            .padding(.horizontal, 28).padding(.vertical, 20)
            .background(RoundedRectangle(cornerRadius: 20)
                .fill(LinearGradient(
                    colors: [Color.white.opacity(0.82),
                             Color(red: 0.96, green: 0.97, blue: 1.0).opacity(0.72)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(RoundedRectangle(cornerRadius: 20)
                .stroke(Color.black.opacity(0.06), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 20)
                .stroke(.white.opacity(0.85), lineWidth: 1).padding(1))
            .shadow(color: .black.opacity(0.07), radius: 16, y: 6)
            HStack(spacing: 10) {
                Text(L("媒体范围")).font(.caption).foregroundStyle(.secondary)
                qqDaysPicker
                Spacer()
                Button {
                    qqCategory = nil
                    model.scanQQ()
                } label: {
                    Label(L("重新扫描"), systemImage: "arrow.clockwise").font(.callout)
                }
                .disabled(model.busy || model.qqScanning)
            }
            .padding(.horizontal, 8)
            ScrollView {
                VStack(spacing: 8) {
                    if model.qqBuckets.isEmpty {
                        Text(L("没有扫到可清理的QQ数据（账号未找到，或该时间范围内没有媒体）。"))
                            .foregroundStyle(.secondary).padding(.vertical, 24)
                    }
                    ForEach(QQScanner.categoryOrder, id: \.self) { category in
                        let rows = model.qqBuckets.filter { $0.category == category }
                        if !rows.isEmpty {
                            qqCategoryCard(category, rows: rows)
                        }
                    }
                }
                .padding(8)
            }
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            .frame(minHeight: 200)
        }
    }

    func qqCategoryCard(_ category: String, rows: [WeChatBucket]) -> some View {
        let total = rows.reduce(0) { $0 + $1.size }
        let ticked = rows.filter { model.qqTicks.contains($0.id) }
        return HStack(spacing: 12) {
            selectAllBox(paths: rows.map(\.id), selection: $model.qqTicks)
            Image(systemName: QQScanner.categoryIcon(category))
                .font(.title2)
                .foregroundStyle(Color(red: 0.04, green: 0.48, blue: 0.95))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(L(category)).font(.headline)
                Text(L(QQScanner.categoryNote(category)))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(FS.fmtSize(total)).font(.headline).monospacedDigit()
                Text(L("\(rows.count) 组 · 已勾选 \(ticked.count) 组 \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.6), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { qqCategory = category }
    }

    func qqDetail(_ category: String) -> some View {
        let rows = model.qqBuckets.filter { $0.category == category }
        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button { qqCategory = nil } label: {
                    Label(L("返回分类"), systemImage: "chevron.left").font(.callout)
                }
                Image(systemName: QQScanner.categoryIcon(category))
                    .foregroundStyle(Color(red: 0.04, green: 0.48, blue: 0.95))
                VStack(alignment: .leading, spacing: 1) {
                    Text(L(category)).font(.headline)
                    Text(L(QQScanner.categoryNote(category)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                selectAllBox(paths: rows.map(\.id), selection: $model.qqTicks)
                Text(L("\(rows.count) 组 · \(FS.fmtSize(rows.reduce(0) { $0 + $1.size }))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            List {
                if rows.isEmpty {
                    Text(L("这一类没有可清理项。")).foregroundStyle(.secondary)
                } else {
                    ForEach(rows) { bucket in qqRow(bucket) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            .frame(minHeight: 200)
        }
    }

    func qqRow(_ bucket: WeChatBucket) -> some View {
        HStack(spacing: 10) {
            checkBox(state: model.qqTicks.contains(bucket.id) ? 2 : 0,
                     disabled: model.busy || model.qqScanning) {
                if model.qqTicks.contains(bucket.id) {
                    model.qqTicks.remove(bucket.id)
                } else { model.qqTicks.insert(bucket.id) }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(L(bucket.label == "全部"
                     ? "\(bucket.account) · 全部"
                     : "\(bucket.account) · \(bucket.label)"))
                    .lineLimit(1)
                Text(L("\(bucket.paths.count) 个文件｜\(bucket.note)"))
                    .font(.caption)
                    .foregroundStyle(bucket.level == 2 ? Color.red.opacity(0.85)
                                     : bucket.level == 1 ? Color.orange.opacity(0.9)
                                     : Color.blue.opacity(0.9))
                    .lineLimit(2)
            }
            Spacer()
            if !bucket.defaultTicked { badge(L("须手动"), .gray) }
            badge(L(bucket.level == 0 ? "🟢可清" : bucket.level == 1 ? "🟠谨慎" : "🔴慎删"),
                  bucket.level == 0 ? .green : bucket.level == 1 ? .orange : .red)
            Text(FS.fmtSize(bucket.size)).foregroundStyle(.secondary)
                .monospacedDigit().lineLimit(1)
                .frame(width: 86, alignment: .trailing)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .contentShape(Rectangle())
        .opacity(model.qqTicks.contains(bucket.id) ? 1 : 0.55)
        .onTapGesture {
            guard !model.busy, !model.qqScanning else { return }
            if model.qqTicks.contains(bucket.id) {
                model.qqTicks.remove(bucket.id)
            } else { model.qqTicks.insert(bucket.id) }
        }
    }

    // MARK: - 一键清理 (CleanMyMac-style: big scan button -> category
    // cards -> tap a category for its detail list)
    var cleanupList: some View {
        Group {
            if model.cleanupScanning {
                cleanupScanningView
            } else if !model.cleanupScanned {
                cleanupScanHome
            } else if let category = cleanupCategory {
                cleanupDetail(category)
            } else {
                cleanupCategories
            }
        }
        .onAppear {
            // Entering scans nothing; only the one-time FDA prompt
            // check. Cleanup scans when the big button is tapped,
            // independent of the global app/data scan.
            model.checkCleanupFDAOnEntry()
        }
    }

    var cleanupScanHome: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.system(size: 44)).foregroundStyle(.blue)
            Text(L("一键清理")).font(.largeTitle.bold())
            Text(L("扫描后默认全选，不想清的取消勾选。含已添加外置盘的缓存垃圾。\n账号、同步、登录、聊天记录绝不列不删；慎删、大文件与重复文件须手动勾。"))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button {
                cleanupCategory = nil
                model.scanCleanup()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.system(size: 26, weight: .bold))
                    Text(L("扫描")).font(.title3.bold())
                    Text(L("可清理数据")).font(.caption)
                }
                .foregroundStyle(.white)
                .frame(width: 128, height: 128)
                .background(Circle().fill(LinearGradient(
                    colors: [Color(red: 0.16, green: 0.55, blue: 1.0),
                             Color(red: 0.05, green: 0.75, blue: 0.72)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 2))
                .shadow(color: .blue.opacity(0.35), radius: 14, y: 6)
            }
            .buttonStyle(.plain)
            .disabled(model.cleanupBusy)
            socialCleanupEntries
            Toggle(L("含构建产物（默认关）"), isOn: $model.cleanupIncludeBuild)
                .toggleStyle(.switch).controlSize(.small)
                .help(L("打开后扫描项目里的 node_modules/target/venv 等构建产物（须有项目标记、超过 7 天未动）"))
            if !model.hasFDA {
                Button {
                    model.updateNotice = FS.cleanupFullDiskAccessNotice()
                } label: {
                    Text(L("未给完全磁盘访问：容器/信息/邮件/Safari 等位置可能扫不全，点此看授权步骤"))
                        .font(.callout).foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
    }

    var cleanupScanningView: some View {
        VStack(spacing: 18) {
            Spacer()
            ProgressView().controlSize(.large)
            Text(L("正在扫描可清理数据…")).font(.title3.bold())
            Text(L("应用残留数据 · 浏览器缓存 · 应用专项缓存 · 外置盘缓存 · 开发者缓存\n系统/应用缓存 · 日志 · 临时文件 · 安装包 · 废纸篓\(model.cleanupIncludeBuild ? " · 构建产物" : "")"))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
    }

    // Upper third: quiet disk chart. One idea, restrained colour,
    // tabular figures; the round clean action sits in the ring.
    func cleanupStat(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(L(label))
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(L(value))
                .font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                .foregroundStyle(Color(red: 0.13, green: 0.16, blue: 0.20))
        }
    }

    var cleanupHero: some View {
        let ticked = model.cleanupItems.filter {
            model.cleanupTicks.contains($0.path) }
        let release = ticked.reduce(Int64(0)) { $0 + $1.size }
        let localRelease = ticked.filter { !$0.path.hasPrefix("/Volumes/") }
            .reduce(Int64(0)) { $0 + $1.size }
        let total = Int64((try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeTotalCapacityKey]))?
            .volumeTotalCapacity ?? 0)
        let free = FS.freeSpace(at: NSHomeDirectory())
        let used = max(total - free, 0)
        let ringRelease = min(localRelease, used)
        let usedAfter = used - ringRelease
        let denom = Double(max(total, 1))
        let usedFrac = Double(usedAfter) / denom
        let releaseFrac = Double(ringRelease) / denom
        let canClean = !model.cleanupBusy
            && (!ticked.isEmpty || !model.cleanupActionTicks.isEmpty)
        // Restrained palette: ink slate, muted teal, soft coral.
        let ink = Color(red: 0.13, green: 0.16, blue: 0.20)
        let slate = Color(red: 0.32, green: 0.42, blue: 0.55)
        let teal = Color(red: 0.18, green: 0.62, blue: 0.52)
        let track = Color(red: 0.88, green: 0.90, blue: 0.92)
        return HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 0) {
                Text(L("本机硬盘"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ink)
                Text(L("清理后剩余 \(FS.fmtSize(free + ringRelease))"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.top, 3).padding(.bottom, 14)
                VStack(spacing: 8) {
                    cleanupStat("总容量", FS.fmtSize(total),
                                Color(red: 0.62, green: 0.66, blue: 0.70))
                    cleanupStat("已占用", FS.fmtSize(used), slate)
                    cleanupStat("剩余", FS.fmtSize(free), track)
                }
            }
            .frame(width: 176, alignment: .leading)
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(track.opacity(0.75), lineWidth: 10)
                Circle().trim(from: 0, to: max(usedFrac, 0.001))
                    .stroke(slate,
                            style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Circle().trim(from: usedFrac,
                              to: max(usedFrac + releaseFrac, usedFrac + 0.001))
                    .stroke(teal,
                            style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Button { confirmCleanup = true } label: {
                    VStack(spacing: 3) {
                        if model.cleanupBusy {
                            ProgressView().controlSize(.small)
                            Text(L("清理中"))
                                .font(.system(size: 13, weight: .semibold))
                        } else {
                            Image(systemName: "trash")
                                .font(.system(size: 17, weight: .medium))
                            Text(L("一键清理"))
                                .font(.system(size: 14, weight: .semibold))
                            Text(FS.fmtSize(release))
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit().opacity(0.72)
                        }
                    }
                    .foregroundStyle(canClean ? ink : Color.secondary)
                    .frame(width: 104, height: 104)
                    .background(
                        Circle().fill(LinearGradient(
                            colors: [.white,
                                     Color(red: 0.96, green: 0.97, blue: 0.98)],
                            startPoint: .top, endPoint: .bottom)))
                    .overlay(Circle().stroke(
                        canClean
                            ? Color(red: 0.85, green: 0.30, blue: 0.28).opacity(0.55)
                            : Color.black.opacity(0.08),
                        lineWidth: 1))
                    .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1)
                        .padding(1))
                    .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                    .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
                }
                .buttonStyle(.plain)
                .disabled(!canClean)
                .help(L("彻底删除已勾选项（不进废纸篓、不可恢复），点后二次确认"))
            }
            .frame(width: 148, height: 148)
            .animation(.easeInOut(duration: 0.45), value: release)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                Text(L("预计释放"))
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                Text(FS.fmtSize(release))
                    .font(.system(size: 36, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(ink)
                    .padding(.top, 2)
                Text(L("将清 \(ticked.count) 项"
                     + (model.cleanupActionTicks.isEmpty ? ""
                        : "，可选操作 \(model.cleanupActionTicks.count) 个")))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ink.opacity(0.78))
                    .padding(.top, 6)
                Text(L(localRelease < release
                     ? "本机释放 \(FS.fmtSize(localRelease))，其余为外置盘"
                     : "不想清的在下方取消勾选"))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .frame(width: 176, alignment: .leading)
        }
        .padding(.horizontal, 28).padding(.vertical, 20)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(LinearGradient(
                    colors: [Color.white.opacity(0.82),
                             Color(red: 0.96, green: 0.97, blue: 0.98).opacity(0.72)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: 20)
            .stroke(Color.black.opacity(0.06), lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 20)
            .stroke(.white.opacity(0.85), lineWidth: 1).padding(1))
        .shadow(color: .black.opacity(0.07), radius: 16, y: 6)
        .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
    }

    var cleanupCategories: some View {
        return VStack(spacing: 6) {
            cleanupHero
            socialCleanupEntries
            HStack(spacing: 10) {
                Text(L("慎删、大文件、重复、近7天构建、可选操作须手动勾"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !model.cleanupWhitelist.isEmpty {
                    Menu(L("白名单 \(model.cleanupWhitelist.count)")) {
                        ForEach(model.cleanupWhitelist, id: \.self) {
                            Text(L($0))
                        }
                        Divider()
                        Button(L("清空白名单并重扫")) {
                            model.clearCleanupWhitelist()
                        }
                    }
                    .font(.callout)
                }
                Toggle(L("含构建产物"), isOn: Binding(
                    get: { model.cleanupIncludeBuild },
                    set: { model.cleanupIncludeBuild = $0; model.scanCleanup() }))
                    .toggleStyle(.switch).controlSize(.small)
                Button {
                    cleanupCategory = nil
                    model.scanCleanup()
                } label: {
                    Label(L("重新扫描"), systemImage: "arrow.clockwise").font(.callout)
                }
                .disabled(model.cleanupBusy)
            }
            .padding(.horizontal, 8)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(CleanupScanner.categoryOrder, id: \.self) { category in
                        let rows = model.cleanupItems.filter { $0.category == category }
                        if !rows.isEmpty || (category == "构建产物" && model.cleanupIncludeBuild) {
                            cleanupCategoryCard(category, rows: rows)
                        }
                    }
                    cleanupCategoryCard("可选操作", rows: [])
                }
                .padding(8)
            }
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            .frame(minHeight: 200)
        }
    }

    func cleanupCategoryCard(_ category: String, rows: [CleanupItem]) -> some View {
        let isActions = category == "可选操作"
        let actions = CleanupAction.all.filter(\.available)
        let total = rows.reduce(0) { $0 + $1.size }
        let ticked = rows.filter { model.cleanupTicks.contains($0.path) }
        return HStack(spacing: 12) {
            if isActions {
                Image(systemName: CleanupScanner.categoryIcon(category))
                    .font(.title2).foregroundStyle(.gray)
                    .frame(width: 28)
            } else {
                selectAllBox(paths: rows.filter { !$0.readOnly }.map(\.path),
                             selection: $model.cleanupTicks)
                Image(systemName: CleanupScanner.categoryIcon(category))
                    .font(.title2).foregroundStyle(.blue)
                    .frame(width: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L(category)).font(.headline)
                Text(L(category == "构建产物" && rows.isEmpty
                     ? "没有扫到构建产物"
                     : CleanupScanner.categoryNote(category)))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(L(isActions ? "\(actions.count) 个"
                     : rows.contains { !$0.sizeKnown }
                     ? "≥" + FS.fmtSize(total) : FS.fmtSize(total)))
                    .font(.headline).monospacedDigit()
                Text(L(isActions
                     ? "已勾选 \(model.cleanupActionTicks.count) 个"
                     : "\(rows.count) 项 · 已勾选 \(ticked.count) 项 \(FS.fmtSize(ticked.reduce(0) { $0 + $1.size }))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.6), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { cleanupCategory = category }
    }

    func cleanupDetail(_ category: String) -> some View {
        let rows = model.cleanupItems.filter { $0.category == category }
        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    cleanupCategory = nil
                } label: {
                    Label(L("返回分类"), systemImage: "chevron.left").font(.callout)
                }
                Image(systemName: CleanupScanner.categoryIcon(category))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L(category)).font(.headline)
                    Text(L(CleanupScanner.categoryNote(category)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if category != "可选操作" {
                    selectAllBox(paths: rows.filter { !$0.readOnly }.map(\.path),
                                 selection: $model.cleanupTicks)
                    Text(L("\(rows.count) 项 · \(FS.fmtSize(rows.reduce(0) { $0 + $1.size }))"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            List {
                if category == "可选操作" {
                    ForEach(CleanupAction.all.filter(\.available)) { action in
                        cleanupActionRow(action)
                    }
                } else if rows.isEmpty {
                    Text(L("这一类没有可清理项。")).foregroundStyle(.secondary)
                } else {
                    ForEach(rows) { item in cleanupRow(item) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            .frame(minHeight: 200)
        }
    }


    func cleanupActionRow(_ action: CleanupAction) -> some View {
        HStack(spacing: 10) {
            checkBox(state: model.cleanupActionTicks.contains(action.id) ? 2 : 0,
                     disabled: model.cleanupBusy) {
                if model.cleanupActionTicks.contains(action.id) {
                    model.cleanupActionTicks.remove(action.id)
                } else { model.cleanupActionTicks.insert(action.id) }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(L(action.title)).lineLimit(1)
                Text(L(action.note)).font(.caption)
                    .foregroundStyle(Color.orange.opacity(0.95))
                Text(action.command).font(.caption2.monospaced())
                    .foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            badge(L("可选"), .gray)
            if action.needsAdmin { badge(L("需管理员"), .red) }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .contentShape(Rectangle())
        .opacity(model.cleanupActionTicks.contains(action.id) ? 1 : 0.55)
        .onTapGesture {
            guard !model.cleanupBusy else { return }
            if model.cleanupActionTicks.contains(action.id) {
                model.cleanupActionTicks.remove(action.id)
            } else { model.cleanupActionTicks.insert(action.id) }
        }
    }

    func cleanupRow(_ item: CleanupItem) -> some View {
        let locked = item.readOnly
        return HStack(spacing: 10) {
            checkBox(state: model.cleanupTicks.contains(item.path) ? 2 : 0,
                     disabled: model.cleanupBusy || locked) {
                if model.cleanupTicks.contains(item.path) {
                    model.cleanupTicks.remove(item.path)
                } else { model.cleanupTicks.insert(item.path) }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1)
                Text(L(item.reason.isEmpty ? item.note
                     : item.note + "｜" + item.reason)).font(.caption)
                    .foregroundStyle(item.level == 2 ? Color.red.opacity(0.85)
                                     : item.level == 1 ? Color.orange.opacity(0.9)
                                     : Color.green.opacity(0.9))
                    .lineLimit(2)
                Text(item.path).font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if item.readOnly { badge(L("只读"), .gray) }
            if item.tier == 2 && !item.readOnly { badge(L("须手动"), .gray) }
            badge(L(item.level == 0 ? "🟢可清" : item.level == 1 ? "🟠谨慎" : "🔴慎删"),
                  item.level == 0 ? .green : item.level == 1 ? .orange : .red)
            Text(L(item.sizeLabel)).foregroundStyle(.secondary)
                .monospacedDigit().lineLimit(1)
                .frame(width: 86, alignment: .trailing)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .contentShape(Rectangle())
        .opacity(model.cleanupTicks.contains(item.path) ? 1 : 0.55)
        .onTapGesture {
            guard !model.cleanupBusy, !locked else { return }
            if model.cleanupTicks.contains(item.path) {
                model.cleanupTicks.remove(item.path)
            } else { model.cleanupTicks.insert(item.path) }
        }
        .contextMenu {
            Button(L("在访达显示")) {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: item.path)])
            }
            if !item.readOnly {
                Button(L("加入白名单（以后不列）")) {
                    model.addCleanupWhitelist(item)
                }
            }
        }
    }

    // MARK: - Sheets (preview + second confirmation for destructive ops)

    var selectedAppsForDelete: [AppItem] {
        model.apps.filter { model.selected.contains($0.path) }
            + model.migrated.filter { model.selectedMigrated.contains($0.path) }
    }

    func badge(_ text: String, _ color: Color) -> some View {
        Text(L(text)).font(.caption2.bold())
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    /// Confidence badge in a fixed-width column (确证/推测/未知 always
    /// line up regardless of the size text next to it).
    func confidenceBadge(_ d: DataItem) -> some View {
        Group {
            if d.confidence == "confirmed" { badge(L("确证"), .green) }
            else if d.confidence == "guessed" { badge(L("推测"), .orange) }
            else { badge(L("未知"), .gray) }
        }
        .frame(width: 46, alignment: .center)
    }

    /// Status badge in a fixed-width column; empty placeholder keeps the
    /// size column aligned on rows without a status.
    func statusBadge(_ d: DataItem) -> some View {
        Group {
            if d.isOrphan { badge(L("孤儿数据·本体已删"), .red) }
            else if d.isSuspectedOrphan { badge(L("疑似孤儿"), .orange) }
            else if d.isSystem { badge(L("系统"), .gray) }
            else if d.migrated { badge(L("已迁移"), .blue) }
            else { Color.clear.frame(height: 1) }
        }
        .frame(width: 124, alignment: .center)
    }

    /// Size in a fixed-width right-aligned column (GB/MB/KB/字节 all end
    /// at the same x).
    func sizeText(_ bytes: Int64) -> some View {
        Text(FS.fmtSize(bytes))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .frame(width: 86, alignment: .trailing)
    }

    func dataPreviewRow(_ d: DataItem, tick: Binding<Bool>?, migrateMark: Bool? = nil,
                        plain: Bool = false) -> some View {
        HStack(spacing: 8) {
            if let tick {
                checkBox(state: tick.wrappedValue ? 2 : 0) {
                    tick.wrappedValue.toggle()
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(L("\(d.appName) · \(d.name)")).lineLimit(1)
                    // Category first (数据/缓存/日志/网页缓存/网站存储/
                    // 窗口状态/图标): labelled only when actually known.
                    if !Model.kindLabel(d.kind).isEmpty {
                        badge(L(Model.kindLabel(d.kind)),
                              d.kind == "Caches" ? .orange : d.kind == "Logs" ? .purple : d.kind == "WebKit" ? .blue : d.kind == "HTTPStorages" ? .pink : d.kind == "SavedState" ? .indigo : .teal)
                    }
                    if !Model.contentHint(d).isEmpty {
                        badge(L(Model.contentHint(d)), .brown)
                    }
                    // 删除建议等级: 可清/谨慎/慎删/不明, so one glance
                    // tells what may be cleared and what must not.
                    badge(L(Model.adviceLabel(d.adviceLevel)),
                          d.adviceLevel == 0 ? .green
                            : d.adviceLevel == 1 ? .orange
                            : d.adviceLevel == 2 ? .red : .gray)
                    if plain {
                        if d.migrated { badge(L("已迁移"), .blue) }
                    } else {
                        if d.confidence == "confirmed" { badge(L("确证"), .green) }
                        else if d.confidence == "guessed" { badge(L("推测"), .orange) }
                        else { badge(L("未知"), .gray) }
                        if d.isOrphan { badge(L("孤儿数据·本体已删"), .red) }
                        if d.isSuspectedOrphan { badge(L("疑似孤儿"), .orange) }
                        if d.migrated { badge(L("已迁移"), .blue) }
                        if let migrateMark {
                            badge(L(migrateMark ? "会迁移" : "不迁移"), migrateMark ? .green : .gray)
                        }
                    }
                }
                Text(L(d.migrated ? "\(d.path) → \(d.linkTarget)" : d.path))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !d.adviceText.isEmpty {
                    Text(L(d.adviceText))
                        .font(.caption2)
                        .foregroundStyle(d.adviceLevel == 2 ? Color.red.opacity(0.85)
                                         : d.adviceLevel == 0 ? Color.green.opacity(0.9)
                                         : Color.secondary)
                        .lineLimit(2)
                }
                if !d.breakdownText.isEmpty {
                    Text(L(d.breakdownText))
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if !plain {
                    Text(L(d.matchReason)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            sizeText(d.size)
        }
        .opacity(tick == nil || tick!.wrappedValue ? 1 : 0.45)
    }

    /// One numbered line in a transfer dialog: 1. [类别] 名称 路径 大小
    /// 推测配对明示「推测」徽标；迁移弹窗里推测项带逐项勾选框
    /// (guessedTick 非空时)，默认不勾、不勾不迁。
    func numberedDataRow(_ index: Int, _ d: DataItem,
                         guessedTick: Binding<Bool>? = nil) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let guessedTick {
                checkBox(state: guessedTick.wrappedValue ? 2 : 0) {
                    guessedTick.wrappedValue.toggle()
                }
            }
            Text(L("\(index).")).font(.body.bold()).monospacedDigit()
                .frame(width: 30, alignment: .trailing)
            confidenceBadge(d)
            badge(L(Model.kindLabel(d.kind)),
                  d.kind == "Caches" ? .orange : d.kind == "Logs" ? .purple : d.kind == "WebKit" ? .blue : d.kind == "HTTPStorages" ? .pink : d.kind == "SavedState" ? .indigo : .teal)
            badge(L(Model.adviceLabel(d.adviceLevel)),
                  d.adviceLevel == 0 ? .green
                    : d.adviceLevel == 1 ? .orange
                    : d.adviceLevel == 2 ? .red : .gray)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("\(d.appName) · \(d.name)")).lineLimit(1)
                Text(L(d.migrated && !d.linkTarget.isEmpty ? "\(d.path) → \(d.linkTarget)" : d.path))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            sizeText(d.size)
        }
        .opacity(guessedTick == nil || guessedTick!.wrappedValue ? 1 : 0.5)
    }
    /// Data-only transfer dialog (只迁移数据 / 数据迁回本机):
    /// every detected item on its own numbered line, no paragraph.
    func dataTransferSheet(restore: Bool) -> some View {
        // List the WHOLE program group that will actually move
        // (expandedDataTargets, exactly what migrate/restore
        // use), not just the ticked rows: unlisted group members
        // must never move unseen.
        let items = restore
            ? model.expandedDataTargets(
                selected: model.selectedMigratedData
                    .union(model.selectedData), migrated: true)
            : model.expandedDataTargets(
                selected: model.selectedData, migrated: false)
        let groups = groupData(items)
        let total = items.reduce(Int64(0)) { $0 + max(0, $1.size) }
        let freeLocal = FS.freeSpace(at: NSHomeDirectory())
        let spaceShort = restore && freeLocal > 0 && total > freeLocal
        return VStack(alignment: .leading, spacing: 12) {
            Text(L(restore ? "确认数据迁回本机？" : "确认只迁移数据？"))
                .font(.title3.bold())
            VStack(alignment: .leading, spacing: 3) {
                Text(L("· 只迁数据，应用不动。"))
                if restore {
                    Text(L("· 下面每一项拷回本机原位置，链接还原成真实文件夹。"))
                    Text(L("· 迁回成功后，外置盘上的这些数据自动删除，清理干净。"))
                    Text(L("· 迁回前先检测本机空间，不够会提示清理空间、一个都不动。"))
                    if spaceShort {
                        Text(L("⚠ 本地空间不够：迁回需 \(FS.fmtSize(total))，本机只剩 \(FS.fmtSize(freeLocal))。请清理空间后再迁回。"))
                            .foregroundStyle(.red).bold()
                    } else if freeLocal > 0 {
                        Text(L("· 本机剩余 \(FS.fmtSize(freeLocal))，空间够。"))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(L("· 下面每一项整组挪到外置盘，一个程序一个文件夹。"))
                    Text(L("· 原位置留符号链接，应用照常使用；设置不动。"))
                    Text(L("· 对应应用正在运行时会跳过，先关闭应用再迁移。"))
                }
                Text(L("· 本次识别到 \(groups.count) 个程序、\(items.count) 项数据，共 \(FS.fmtSize(total))："))
                    .bold()
            }
            .font(.callout)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { g in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: g.appPath))
                                    .resizable().frame(width: 20, height: 20)
                                Text(L(g.title)).font(.body.bold())
                                badge(L("\(g.items.count) 项"), .blue)
                                Spacer()
                                Text(FS.fmtSize(g.total)).monospacedDigit()
                            }
                            ForEach(Array(g.items.enumerated()), id: \.element.path) { i, d in
                                numberedDataRow(i + 1, d)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        Divider()
                    }
                    if groups.isEmpty {
                        Text(L("没有选中的数据。")).foregroundStyle(.secondary)
                            .padding(12)
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.gray.opacity(0.25), lineWidth: 1))
            .frame(minHeight: 280)
            HStack {
                Spacer()
                Button(L("取消")) {
                    if restore { showDataRestoreSheet = false }
                    else { showDataMigrateSheet = false }
                }
                Button(L(restore ? "迁回本机" : "迁移数据")) {
                    if restore {
                        showDataRestoreSheet = false
                        model.restoreSelectedData()
                    } else {
                        showDataMigrateSheet = false
                        model.migrateSelectedData()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(items.isEmpty || spaceShort)
            }
        }
        .padding(16)
        .frame(width: 640, height: 560)
    }

    var migrateSheet: some View {
        let selectedApps = model.apps.filter { model.selected.contains($0.path) }
        let appTotal = selectedApps.reduce(Int64(0)) { $0 + max(0, $1.size) }
        var seenDataPaths = Set<String>()
        var dataTotal: Int64 = 0
        for app in selectedApps {
            let pair = model.pairedData(for: app)
            // 推测配对默认不迁：只有逐项勾选的才计入释放量。
            let included = pair.confirmed
                + pair.guessed.filter { migrateGuessedTicks.contains($0.path) }
            for d in included where !d.migrated {
                if seenDataPaths.insert(d.path).inserted {
                    dataTotal += max(0, d.size)
                }
            }
        }
        let releaseTotal = appTotal + (migrateIncludeData ? dataTotal : 0)
        let networkBlocked: [String] = FS.isNetworkPath(model.extAppFolder)
            ? selectedApps.compactMap {
                FS.networkBundleBlockMessage($0.path, $0.name,
                                             destFolder: model.extAppFolder)
              }
            : []
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    (Text(L("确认迁移到外置盘")).font(.title3.bold()) + Text(L("「\(model.activeProfile?.name ?? "")」")).font(.system(size: 24, weight: .heavy)).foregroundColor(.blue))
                    Toggle(L("同时迁移数据/缓存/日志/网页缓存/网站存储/窗口状态"), isOn: $migrateIncludeData)
                        .toggleStyle(.checkbox)
                    if migrateIncludeData {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("· APP 和下面确证的数据一起迁到外置盘；推测配对默认不迁，逐项勾选才迁。"))
                            Text(L("· 一个程序一个文件夹，设置不动。"))
                            Text(L("· 原位置留符号链接，照常使用。"))
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(L("只迁移应用，数据、缓存、日志、网页缓存、网站存储、窗口状态留在内置盘。"))
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Toggle(L("留迁移记号（收进记号文件夹）"), isOn: $model.leaveMarker)
                        .toggleStyle(.checkbox)
                        .disabled(!migrateIncludeData)
                        .opacity(migrateIncludeData ? 1 : 0.45)
                    Text(L(!migrateIncludeData
                         ? "不迁移数据时不留记号，只记在程序里。"
                         : (model.leaveMarker
                            ? "记号文件和程序记录双份，下次自动检测。"
                            : "只记在程序里，不留记号文件。")))
                        .font(.caption).foregroundStyle(.secondary)
                        .opacity(migrateIncludeData ? 1 : 0.65)
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "app.fill").foregroundStyle(.blue)
                        Text(L("程序总大小")).foregroundStyle(Color(red: 0.25, green: 0.35, blue: 0.45))
                        Spacer()
                        Text(FS.fmtSize(appTotal)).fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(Color(red: 0.10, green: 0.25, blue: 0.45))
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").foregroundStyle(.teal)
                        Text(L("勾选数据")).foregroundStyle(Color(red: 0.25, green: 0.35, blue: 0.45))
                        Spacer()
                        Text(L(migrateIncludeData ? FS.fmtSize(dataTotal) : "不迁移"))
                            .fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(migrateIncludeData
                                ? Color(red: 0.05, green: 0.40, blue: 0.38)
                                : Color(red: 0.55, green: 0.60, blue: 0.65))
                    }
                    Divider().overlay(Color.blue.opacity(0.25))
                    HStack(spacing: 6) {
                        Image(systemName: "internaldrive.fill").foregroundStyle(.green)
                        Text(L("本地释放")).fontWeight(.medium)
                            .foregroundStyle(Color(red: 0.15, green: 0.40, blue: 0.25))
                        Spacer()
                        Text(FS.fmtSize(releaseTotal))
                            .font(.system(size: 17, weight: .bold)).monospacedDigit()
                            .foregroundStyle(Color(red: 0.08, green: 0.55, blue: 0.28))
                    }
                }
                .font(.callout)
                .padding(12)
                .frame(width: 218)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.89, green: 0.95, blue: 1.00),
                                     Color(red: 0.86, green: 0.97, blue: 0.93)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.7), lineWidth: 1)
                )
                .shadow(color: Color.blue.opacity(0.12), radius: 6, y: 2)
            }
            if model.apps.contains(where: { model.selected.contains($0.path) && $0.isAppStore }) {
                    Text(L("⚠ 含 App Store 应用：更新时新版可能装回内置盘变双份。打开 Papack 会自动把新版迁回外置盘（「更新后自动迁移」开关开启时），旧版进废纸篓；连数据一起迁的，本地与外置数据完整合并成一份（同名选较新，本地不留）。"))
                    .font(.caption).foregroundStyle(.orange)
            }
            if !networkBlocked.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("⛔ 当前选的是 NAS/网络盘，以下应用本体不能迁到 NAS（数据可以单独迁，点取消后到「数据迁移」）："))
                        .font(.caption.bold()).foregroundStyle(.red)
                    ForEach(networkBlocked, id: \.self) { msg in
                        Text(L("⛔ " + msg))
                            .font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            let risky = model.apps.filter { model.selected.contains($0.path) && $0.riskLevel > 0 }
            if !risky.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(risky) { app in
                        Text(L("⚠ \(app.name)：\(app.riskLevel == 2 ? "不推荐迁移" : "谨慎迁移")（\(app.riskReason)）。迁后出问题可在「已迁移应用」里还原。"))
                            .font(.caption).foregroundStyle(app.riskLevel == 2 ? .red : .orange)
                    }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.apps.filter { model.selected.contains($0.path) }) { app in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.migrated && !app.linkTarget.isEmpty ? app.linkTarget : app.path))
                                    .resizable().frame(width: 20, height: 20)
                                Text(app.name).font(.body.bold())
                            }
                            HStack(spacing: 8) {
                                Text(L("APP")).font(.caption2.bold())
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color.blue.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.blue)
                                Text(app.path).font(.caption).lineLimit(1)
                                Spacer()
                                Text(FS.fmtSize(app.size)).monospacedDigit()
                            }
                            Text(L(FS.updateRoutePrediction(
                                name: app.name, bundleID: app.bundleID,
                                path: app.path)))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if migrateIncludeData {
                                let pair = model.pairedData(for: app)
                                let rows = pair.confirmed + pair.guessed
                                if rows.contains(where: {
                                    $0.migrated && !$0.linkTarget.hasPrefix(
                                        model.extDataFolder + "/" + FS.safeComponent(app.name) + "/")
                                }) {
                                    Text(L("已在另一块盘的确证/勾选数据随应用一起合盘迁过来，不分盘（推测未勾选的不动）。"))
                                        .font(.caption).foregroundStyle(.orange)
                                }
                                if rows.isEmpty {
                                    Text(L("本次识别到数据：无")).font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(L("本次识别到数据 \(rows.count) 项：确证的一起迁；标「推测」的是推测配对，默认不勾、不迁，逐项勾选才迁："))
                                        .font(.caption.bold())
                                    ForEach(Array(rows.enumerated()),
                                            id: \.element.path) { i, d in
                                        if d.confidence == "guessed" {
                                            numberedDataRow(i + 1, d,
                                                guessedTick: Binding(
                                                    get: { migrateGuessedTicks.contains(d.path) },
                                                    set: { on in
                                                        if on { migrateGuessedTicks.insert(d.path) }
                                                        else { migrateGuessedTicks.remove(d.path) }
                                                    }))
                                        } else {
                                            numberedDataRow(i + 1, d)
                                        }
                                    }
                                }
                            } else {
                                Text(L("只迁 APP，数据留在本机。")).font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        Divider()
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.gray.opacity(0.25), lineWidth: 1))
            .frame(minHeight: 260)
            HStack {
                Spacer()
                Button(L("取消")) { showMigrateSheet = false }
                Button(L("开始迁移")) {
                    showMigrateSheet = false
                    model.migrateSelected(includeData: migrateIncludeData,
                                          guessedDataPaths: migrateGuessedTicks)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!networkBlocked.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 640, height: 560)
    }

    /// 迁回本机弹窗：与迁移弹窗同款——同时迁回数据开关、右上角
    /// 汇总框（程序/数据/外置释放）、本机空间预检提示。
    var restoreSheet: some View {
        let targets = model.migrated.filter { model.selectedMigrated.contains($0.path) }
        let appTotal = targets.reduce(Int64(0)) { $0 + max(0, $1.size) }
        var seenDataPaths = Set<String>()
        var dataTotal: Int64 = 0
        for app in targets {
            for d in model.migratedDataForRestore(app) {
                if seenDataPaths.insert(d.path).inserted {
                    dataTotal += max(0, d.size)
                }
            }
        }
        let releaseTotal = appTotal + (restoreIncludeData ? dataTotal : 0)
        let freeLocal = FS.freeSpace(at: NSHomeDirectory())
        let spaceShort = freeLocal > 0 && releaseTotal > freeLocal
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("确认迁回本机")).font(.title3.bold())
                    Toggle(L("同时迁回数据/缓存/日志/网页缓存/网站存储/窗口状态"), isOn: $restoreIncludeData)
                        .toggleStyle(.checkbox)
                    if restoreIncludeData {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("· APP 和下面逐行列出的数据一起迁回本机。"))
                            Text(L("· 链接还原成真实文件夹。"))
                            Text(L("· 迁回成功后，外置盘上的 APP 和数据自动删除，清理干净。"))
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(L("只迁回应用，数据、缓存、日志、网页缓存、网站存储、窗口状态留在外置盘。"))
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text(L("迁回后外置清理干净，什么都不留；启动台和 Dock 图标自动修复。"))
                        .font(.caption).foregroundStyle(.secondary)
                    if spaceShort {
                        Text(L("⚠ 本地空间不够：迁回需 \(FS.fmtSize(releaseTotal))，本机只剩 \(FS.fmtSize(freeLocal))。请清理空间后再选择迁回。"))
                            .font(.caption.bold()).foregroundStyle(.red)
                    } else if freeLocal > 0 {
                        Text(L("本机剩余 \(FS.fmtSize(freeLocal))，空间够。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "app.fill").foregroundStyle(.blue)
                        Text(L("程序总大小")).foregroundStyle(Color(red: 0.25, green: 0.35, blue: 0.45))
                        Spacer()
                        Text(FS.fmtSize(appTotal)).fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(Color(red: 0.10, green: 0.25, blue: 0.45))
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").foregroundStyle(.teal)
                        Text(L("全部数据")).foregroundStyle(Color(red: 0.25, green: 0.35, blue: 0.45))
                        Spacer()
                        Text(L(restoreIncludeData ? FS.fmtSize(dataTotal) : "不迁回"))
                            .fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(restoreIncludeData
                                ? Color(red: 0.05, green: 0.40, blue: 0.38)
                                : Color(red: 0.55, green: 0.60, blue: 0.65))
                    }
                    Divider().overlay(Color.blue.opacity(0.25))
                    HStack(spacing: 6) {
                        Image(systemName: "externaldrive.fill").foregroundStyle(.green)
                        Text(L("外置释放")).fontWeight(.medium)
                            .foregroundStyle(Color(red: 0.15, green: 0.40, blue: 0.25))
                        Spacer()
                        Text(FS.fmtSize(releaseTotal))
                            .font(.system(size: 17, weight: .bold)).monospacedDigit()
                            .foregroundStyle(Color(red: 0.08, green: 0.55, blue: 0.28))
                    }
                }
                .font(.callout)
                .padding(12)
                .frame(width: 218)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.89, green: 0.95, blue: 1.00),
                                     Color(red: 0.86, green: 0.97, blue: 0.93)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.7), lineWidth: 1)
                )
                .shadow(color: Color.blue.opacity(0.12), radius: 6, y: 2)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(targets) { app in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.linkTarget))
                                    .resizable().frame(width: 20, height: 20)
                                Text(app.name).font(.body.bold())
                                if !app.extDiskName.isEmpty {
                                    badge(L("「\(app.extDiskName)」"), .blue)
                                }
                            }
                            HStack(spacing: 8) {
                                Text(L("APP")).font(.caption2.bold())
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color.blue.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.blue)
                                Text(L("\(app.linkTarget) → \(app.path)"))
                                    .font(.caption).lineLimit(1)
                                Spacer()
                                Text(FS.fmtSize(app.size)).monospacedDigit()
                            }
                            if restoreIncludeData {
                                let data = model.migratedDataForRestore(app)
                                if data.isEmpty {
                                    Text(L("本次识别到数据：无")).font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(L("本次识别到数据 \(data.count) 项，一起迁回："))
                                        .font(.caption.bold())
                                    ForEach(Array(data.enumerated()),
                                            id: \.element.path) { i, d in
                                        numberedDataRow(i + 1, d)
                                    }
                                }
                            } else {
                                Text(L("只迁回 APP，数据留在外置盘。")).font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        Divider()
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.gray.opacity(0.25), lineWidth: 1))
            .frame(minHeight: 260)
            HStack {
                Spacer()
                Button(L("取消")) { showRestoreSheet = false }
                Button(L("开始迁回")) {
                    showRestoreSheet = false
                    model.restoreSelected(includeData: restoreIncludeData)
                }
                .buttonStyle(.borderedProminent)
                .disabled(targets.isEmpty || spaceShort)
            }
        }
        .padding(16)
        .frame(width: 640, height: 560)
    }

    var deleteAppSheet: some View {
        let targets = selectedAppsForDelete
        let appTotal = targets.reduce(Int64(0)) { $0 + max(0, $1.size) }
        let localAppTotal = targets.filter { !$0.migrated }
            .reduce(Int64(0)) { $0 + max(0, $1.size) }
        var seenDataPaths = Set<String>()
        var dataTotal: Int64 = 0
        var localDataTotal: Int64 = 0
        var allDataPaths: [String] = []
        for app in targets {
            let pair = model.pairedData(for: app)
            for d in pair.confirmed + pair.guessed {
                if seenDataPaths.insert(d.path).inserted {
                    allDataPaths.append(d.path)
                    if deleteAppDataTicks.contains(d.path) {
                        dataTotal += max(0, d.size)
                        if !d.migrated { localDataTotal += max(0, d.size) }
                    }
                }
            }
        }
        let tickedDataCount = allDataPaths.filter { deleteAppDataTicks.contains($0) }.count
        let releaseTotal = localAppTotal + (deleteAlsoData ? localDataTotal : 0)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("删除应用（移入废纸篓，可恢复）")).font(.title3.bold())
                    Toggle(L("同时删除配对数据/缓存/日志/网页缓存/网站存储/窗口状态"), isOn: $deleteAlsoData)
                        .toggleStyle(.checkbox)
                    if deleteAlsoData {
                        Text(L("下面数据默认全选；取消勾选的保留不动，只删勾选的（已勾选 \(tickedDataCount)/\(allDataPaths.count) 项）。可清=缓存/日志/更新包；谨慎=可能掉登录；慎删=含历史/书签/扩展/聊天/文件；不明=没识别出来。"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(L("只删除应用，数据保留不动。"))
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "app.fill").foregroundStyle(.blue)
                        Text(L("程序总大小")).foregroundStyle(Color(red: 0.25, green: 0.35, blue: 0.45))
                        Spacer()
                        Text(FS.fmtSize(appTotal)).fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(Color(red: 0.10, green: 0.25, blue: 0.45))
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").foregroundStyle(.teal)
                        Text(L("全部数据")).foregroundStyle(Color(red: 0.25, green: 0.35, blue: 0.45))
                        Spacer()
                        Text(L(deleteAlsoData ? FS.fmtSize(dataTotal) : "不删除"))
                            .fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(deleteAlsoData
                                ? Color(red: 0.05, green: 0.40, blue: 0.38)
                                : Color(red: 0.55, green: 0.60, blue: 0.65))
                    }
                    Divider().overlay(Color.blue.opacity(0.25))
                    HStack(spacing: 6) {
                        Image(systemName: "internaldrive.fill").foregroundStyle(.green)
                        Text(L("本地释放")).fontWeight(.medium)
                            .foregroundStyle(Color(red: 0.15, green: 0.40, blue: 0.25))
                        Spacer()
                        Text(FS.fmtSize(releaseTotal))
                            .font(.system(size: 17, weight: .bold)).monospacedDigit()
                            .foregroundStyle(Color(red: 0.08, green: 0.55, blue: 0.28))
                    }
                }
                .font(.callout)
                .padding(12)
                .frame(width: 218)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.89, green: 0.95, blue: 1.00),
                                     Color(red: 0.86, green: 0.97, blue: 0.93)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.7), lineWidth: 1)
                )
                .shadow(color: Color.blue.opacity(0.12), radius: 6, y: 2)
            }
            if deleteAlsoData && !allDataPaths.isEmpty {
                HStack(spacing: 8) {
                    selectAllBox(paths: allDataPaths, selection: $deleteAppDataTicks)
                    Text(L("数据全选")).font(.callout)
                    Spacer()
                    Text(L("已勾选 \(tickedDataCount)/\(allDataPaths.count) 项"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(targets) { app in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.migrated && !app.linkTarget.isEmpty ? app.linkTarget : app.path))
                                    .resizable().frame(width: 20, height: 20)
                                Text(L(app.name + (app.migrated ? "（已迁移）" : "")))
                                    .font(.body.bold())
                            }
                            HStack {
                                Text(L(app.migrated ? "\(app.path) → \(app.linkTarget)" : app.path))
                                    .font(.caption).lineLimit(1)
                                Spacer()
                                Text(FS.fmtSize(app.size)).monospacedDigit()
                            }
                            if deleteAlsoData {
                                let pair = model.pairedData(for: app)
                                ForEach(pair.confirmed + pair.guessed) { d in
                                    dataPreviewRow(d, tick: Binding(
                                        get: { deleteAppDataTicks.contains(d.path) },
                                        set: { on in
                                            if on { deleteAppDataTicks.insert(d.path) }
                                            else { deleteAppDataTicks.remove(d.path) }
                                        }), plain: true)
                                }
                                if pair.confirmed.isEmpty && pair.guessed.isEmpty {
                                    Text(L("无配对数据")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        Divider()
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.gray.opacity(0.25), lineWidth: 1))
            .frame(minHeight: 260)
            HStack {
                Spacer()
                Button(L("取消")) { showDeleteAppSheet = false }
                Button(L("继续删除…"), role: .destructive) {
                    showDeleteAppSheet = false
                    confirmDeleteAppsFinal = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 640, height: 520)
    }

    var deleteDataSheet: some View {
        let targets = deleteDataCandidates
        let ticked = targets.filter { deleteDataTicks.contains($0.path) }
        return VStack(alignment: .leading, spacing: 12) {
            Text(L("删除数据（移入废纸篓，可恢复）")).font(.title3.bold())
            Text(L("每项标明类别和删除建议：可清=缓存/日志/更新包，删后重新生成；谨慎=可能掉登录；慎删=含历史/书签/扩展/聊天/文件等用户数据；不明=内容没识别出来。默认全选；取消勾选的保留不动，只删勾选的。已迁移的删外置数据本体加原位置链接。"))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                selectAllBox(paths: targets.map(\.path), selection: $deleteDataTicks)
                Text(L("全选")).font(.callout)
                Spacer()
                Text(L("已勾选 \(ticked.count)/\(targets.count) 项"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            List {
                ForEach(targets) { d in
                    dataPreviewRow(d, tick: Binding(
                        get: { deleteDataTicks.contains(d.path) },
                        set: { on in
                            if on { deleteDataTicks.insert(d.path) }
                            else { deleteDataTicks.remove(d.path) }
                        }))
                }
            }
            .frame(minHeight: 260)
            HStack {
                Text(L("将删除 \(ticked.count) 项 · \(FS.fmtSize(ticked.reduce(0) { $0 + max($1.size, 0) }))"
                     + (ticked.count < targets.count
                        ? "（保留 \(targets.count - ticked.count) 项不动）" : "")))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("取消")) { showDeleteDataSheet = false }
                Button(L("继续删除…"), role: .destructive) {
                    showDeleteDataSheet = false
                    confirmDeleteDataFinal = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(ticked.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 680, height: 560)
    }

    var header: some View {
        HStack {
            Image(systemName: "externaldrive.fill.badge.plus")
                .font(.title2).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Papack")).font(.title2.bold())
                Text(L("把应用和数据搬到外置硬盘，原位置留符号链接，照常使用。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showMarkerInfo = true
            } label: {
                Image(systemName: "info.circle")
            }
            .help(L("记号文件说明"))
        }
        .alert(Text(verbatim: L("记号文件 .papack-markers")), isPresented: $showMarkerInfo) {
            Button(L("知道了"), role: .cancel) {}
        } message: {
            Text(L("勾选「留迁移记号」时，记号文件统一收进记号文件夹，不散摆：应用记号在你选择的外置应用文件夹的 .papack-markers 里，数据记号在你选择的外置数据文件夹的 .papack-markers 里。不勾选则只记在程序里，不留记号。里面是明文 JSON，记录 Bundle ID、应用名、原路径和外置路径，用途是重装应用后还能认出已迁移的应用/数据、准确配对。无可执行代码，可安全删除；删了也能靠符号链接和迁移记录识别。"))
        }
    }

    var configRows: some View {
        VStack(spacing: 6) {
            Text(L("当前外置盘：\(model.activeProfile?.name ?? "未设置")"))
                .font(.headline)
            Text(L("应用文件夹 \(model.extAppFolder)"))
                .font(.caption).foregroundStyle(.secondary)
            Text(L("数据文件夹 \(model.extDataFolder)"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    func folderRow(label: String, value: Binding<String>) -> some View {
        HStack {
            Text(L(label)).frame(width: 110, alignment: .trailing)
            TextField(L(label), text: value).textFieldStyle(.roundedBorder)
            Button(L("选择…")) {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.directoryURL = URL(fileURLWithPath: value.wrappedValue)
                if panel.runModal() == .OK, let url = panel.url {
                    value.wrappedValue = url.path
                }
            }
            Image(systemName: FS.exists(value.wrappedValue) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(FS.exists(value.wrappedValue) ? .green : .orange)
                .help(L(FS.exists(value.wrappedValue) ? "文件夹存在" : "文件夹不存在（盘没挂载？迁移时会自动创建）"))
        }
    }

    /// Custom checkbox: pure white when unselected, blue with white
    /// check when selected, blue with white minus when mixed.
    /// Fixed 20pt column so header and rows line up exactly.
    func checkBox(state: Int, disabled: Bool = false,
                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(state == 0 ? Color.white : Color.blue)
                    .frame(width: 16, height: 16)
                    .overlay(RoundedRectangle(cornerRadius: 4)
                        .stroke(state == 0 ? Color.gray.opacity(0.55) : Color.blue,
                                lineWidth: 1))
                if state == 2 {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                } else if state == 1 {
                    Image(systemName: "minus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    /// Tri-state select-all checkbox: empty / mixed / all.
    func selectAllBox(paths: [String], selection: Binding<Set<String>>) -> some View {
        let chosen = paths.filter { selection.wrappedValue.contains($0) }.count
        let state = paths.isEmpty || chosen == 0 ? 0
            : chosen == paths.count ? 2 : 1
        return checkBox(state: state, disabled: model.operationBusy || paths.isEmpty) {
            if chosen == paths.count { selection.wrappedValue.subtract(paths) }
            else { selection.wrappedValue.formUnion(paths) }
        }
        .help(L(chosen == paths.count && !paths.isEmpty ? "取消全选" : "全选"))
    }

    func appList(items: [AppItem], selection: Binding<Set<String>>, migrated: Bool) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                selectAllBox(paths: items.map(\.path), selection: selection)
                Text(L("共 \(items.count) 个，已选 \(items.filter { selection.wrappedValue.contains($0.path) }.count) 个"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !migrated { sortPicker }
            }
            .padding(.horizontal, 8)
        List {
            if items.isEmpty {
                Text(L(migrated ? "还没有已迁移的应用。" : "没有可迁移的应用。"))
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { app in
                HStack(spacing: 10) {
                    checkBox(state: selection.wrappedValue.contains(app.path) ? 2 : 0,
                             disabled: model.operationBusy) {
                        if selection.wrappedValue.contains(app.path) {
                            selection.wrappedValue.remove(app.path)
                        } else { selection.wrappedValue.insert(app.path) }
                    }
                    Image(nsImage: NSWorkspace.shared.icon(forFile: migrated ? app.linkTarget : app.path))
                        .resizable().frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.name).font(.body).lineLimit(1)
                        Text(L(migrated
                             ? (app.extDiskName.isEmpty ? "→ \(app.linkTarget)"
                                : "「\(app.extDiskName)」→ \(app.linkTarget)")
                             : (app.bundleID.isEmpty ? app.path : app.bundleID)))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        if app.riskLevel == 2 { badge(L("不推荐迁移"), .red) }
                        else if app.riskLevel == 1 { badge(L("谨慎迁移"), .orange) }
                        if app.isAppStore { badge(L("App Store"), .blue) }
                    }
                    .frame(width: 150, alignment: .trailing)
                    Text(L(app.version.isEmpty ? "" : "v\(app.version)"))
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 66, alignment: .trailing)
                    sizeText(app.size)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !model.operationBusy else { return }
                    if selection.wrappedValue.contains(app.path) { selection.wrappedValue.remove(app.path) }
                    else { selection.wrappedValue.insert(app.path) }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
        .frame(minHeight: migrated ? 0 : 200)
        }
    }

    /// 「盘名」→ 当前路径, same form as migrated app rows.
    func migratedLocationText(_ target: String) -> String {
        let profile = model.diskProfiles
            .filter { target.hasPrefix($0.dataFolder + "/")
                || target.hasPrefix($0.appFolder + "/") }
            .max { max($0.dataFolder.count, $0.appFolder.count)
                < max($1.dataFolder.count, $1.appFolder.count) }
        return profile.map { "「\($0.name)」→ \(target)" } ?? "→ \(target)"
    }

    func dataRow(_ d: DataItem, selection: Binding<Set<String>>) -> some View {
        HStack(spacing: 10) {
            checkBox(state: selection.wrappedValue.contains(d.path) ? 2 : 0,
                     disabled: model.operationBusy) {
                if selection.wrappedValue.contains(d.path) {
                    selection.wrappedValue.remove(d.path)
                } else { selection.wrappedValue.insert(d.path) }
            }
            ZStack(alignment: .bottomTrailing) {
                if !d.appPath.isEmpty {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: d.appPath))
                        .resizable().frame(width: 28, height: 28)
                } else {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(d.isSystem ? .gray : .blue)
                        .frame(width: 28, height: 28)
                }
                if d.migrated {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                        .background(Circle().fill(.background))
                }
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(L(d.appName == d.name ? d.appName : "\(d.appName) · \(d.name)"))
                    .lineLimit(1)
                Text(L(d.migrated
                     ? "\(d.kind) \(migratedLocationText(d.linkTarget))"
                     : "\(d.kind)\(d.bundleID.isEmpty ? "" : " · \(d.bundleID)") · \(d.matchReason)"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            confidenceBadge(d)
            statusBadge(d)
            sizeText(d.size)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            NSWorkspace.shared.open(URL(fileURLWithPath:
                d.migrated && !d.linkTarget.isEmpty ? d.linkTarget : d.path))
        }
        .onTapGesture {
            guard !model.operationBusy else { return }
            if selection.wrappedValue.contains(d.path) { selection.wrappedValue.remove(d.path) }
            else { selection.wrappedValue.insert(d.path) }
        }
        .contextMenu {
            Button(L("在访达打开数据文件夹")) {
                NSWorkspace.shared.open(URL(fileURLWithPath:
                    d.migrated && !d.linkTarget.isEmpty ? d.linkTarget : d.path))
            }
            Button(L("在访达显示原位置")) {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: d.path)])
            }
        }
        .help(L("双击在访达打开数据文件夹"))
    }

    /// One program row on the 数据迁移 page. Checkbox/tap toggles the
    /// WHOLE group （数据/缓存/日志/网页缓存/网站存储/窗口状态）; there is no per-folder selection.
    func dataGroupRow(_ g: DataGroup, selection: Binding<Set<String>>) -> some View {
        let paths = g.items.map(\.path)
        let chosen = paths.filter { selection.wrappedValue.contains($0) }.count
        let state = chosen == 0 ? 0 : (chosen == paths.count ? 2 : 1)
        func toggle() {
            guard !model.operationBusy else { return }
            if state == 2 {
                for path in paths { selection.wrappedValue.remove(path) }
            } else {
                for path in paths { selection.wrappedValue.insert(path) }
            }
        }
        return HStack(spacing: 10) {
            checkBox(state: state, disabled: model.operationBusy) { toggle() }
            ZStack(alignment: .bottomTrailing) {
                if !g.appPath.isEmpty {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: g.appPath))
                        .resizable().frame(width: 28, height: 28)
                } else {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(g.items.contains(where: \.isSystem) ? .gray : .blue)
                        .frame(width: 28, height: 28)
                }
                if g.items.contains(where: \.migrated) {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                        .background(Circle().fill(.background))
                }
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(L(g.title)).lineLimit(1)
                Text(L(g.breakdown))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if (g.items.contains(where: \.isOrphan)
                    || g.items.contains(where: \.isSuspectedOrphan)), g.mtime > 0 {
                    Text(L("最后变动 \(Date(timeIntervalSince1970: g.mtime).formatted(.dateTime.year().month().day()))（\(Int((Date().timeIntervalSince1970 - g.mtime) / 86400))天未变动）"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                // 已迁移数据行显示当前路径，像已迁移应用一样：
                // 「盘名」→ 外置路径（一个程序一个文件夹，分盘时
                // 每个位置一行，一眼看出在哪块盘）。
                ForEach(migratedGroupLocations(g), id: \.self) { loc in
                    Text(L(loc))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            if g.items.allSatisfy({ $0.confidence == "confirmed" }) {
                badge(L("确证"), .green).frame(width: 46, alignment: .center)
            } else if g.items.contains(where: { $0.confidence == "unknown" }) {
                badge(L("未知"), .gray).frame(width: 46, alignment: .center)
            } else {
                badge(L("推测"), .orange).frame(width: 46, alignment: .center)
            }
            if g.items.contains(where: \.isOrphan) {
                badge(L("孤儿数据·本体已删"), .red).frame(width: 124, alignment: .center)
            } else if g.items.contains(where: \.isSuspectedOrphan) {
                badge(L("疑似孤儿"), .orange).frame(width: 124, alignment: .center)
            } else if g.items.contains(where: \.isSystem) {
                badge(L("系统"), .gray).frame(width: 124, alignment: .center)
            } else if g.items.contains(where: \.migrated) {
                badge(L("已迁移"), .blue).frame(width: 124, alignment: .center)
            } else {
                Color.clear.frame(width: 124, height: 1)
            }
            sizeText(g.computing ? -1 : g.total)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if let d = g.items.first {
                NSWorkspace.shared.open(URL(fileURLWithPath:
                    d.migrated && !d.linkTarget.isEmpty ? d.linkTarget : d.path))
            }
        }
        .onTapGesture { toggle() }
        .contextMenu {
            ForEach(g.items) { d in
                Button(L("在访达打开\(Model.kindLabel(d.kind))：\(d.name)")) {
                    NSWorkspace.shared.open(URL(fileURLWithPath:
                        d.migrated && !d.linkTarget.isEmpty ? d.linkTarget : d.path))
                }
            }
        }
        .help(L("整组选择：数据/缓存/日志/网页缓存/网站存储/窗口状态一起迁移，不可单选。双击在访达打开"))
    }

    /// Distinct current locations of a group's migrated items:
    /// parent folder per item （一个程序一个文件夹）, disk-named.
    func migratedGroupLocations(_ g: DataGroup) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for d in g.items where d.migrated && !d.linkTarget.isEmpty {
            let parent = (d.linkTarget as NSString)
                .deletingLastPathComponent
            if seen.insert(parent).inserted {
                out.append(migratedLocationText(parent))
            }
        }
        return out
    }

    var dataList: some View {
        let groups = groupData(sortedData)
        let migratedGroups = groupData(migratedDataItems)
        return VStack(spacing: 6) {
            TextField(L("搜索应用或数据文件夹…"), text: $dataSearch)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                selectAllBox(paths: sortedData.map(\.path), selection: $model.selectedData)
                Text(L("当前分类 \(groups.count) 个程序，已选 \(groups.filter { g in g.items.allSatisfy { model.selectedData.contains($0.path) } }.count) 个程序（数据/缓存/日志/网页缓存/网站存储/窗口状态整组）"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                sortPicker
            }
            .padding(.horizontal, 8)
            List {
                if groups.isEmpty {
                    Text(L(model.loading ? "正在加载…" : model.dataItems.isEmpty ? "没有找到数据文件夹。"
                         : "当前分类下没有数据。"))
                        .foregroundStyle(.secondary)
                }
                ForEach(groups) { g in
                    dataGroupRow(g, selection: $model.selectedData)
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 200)
            if !migratedGroups.isEmpty {
                HStack {
                    Button { showMigratedData.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showMigratedData ? "chevron.down" : "chevron.right")
                                .font(.caption.bold())
                            Text(L("已迁移数据（\(migratedGroups.count) 个程序）")).font(.headline)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Text(L("选中后点「数据迁回本机」整组迁回（数据/缓存/日志/网页缓存/网站存储/窗口状态）"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if showMigratedData {
                    VStack(spacing: 4) {
                        HStack(spacing: 8) {
                            selectAllBox(paths: migratedDataItems.map(\.path),
                                         selection: $model.selectedMigratedData)
                            Text(L("共 \(migratedGroups.count) 个程序，已选 \(migratedGroups.filter { g in g.items.allSatisfy { model.selectedMigratedData.contains($0.path) } }.count) 个程序"))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        List {
                            ForEach(migratedGroups) { g in
                                dataGroupRow(g, selection: $model.selectedMigratedData)
                            }
                        }
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
                    }
                    .frame(height: 150)
                }
            }
        }
    }

    func updateStatusBadge(_ status: String) -> some View {
        switch status {
        case "running": return badge(L("运行中，未处理"), .orange)
        case "olderInternal": return badge(L("内置是旧版"), .orange)
        case "failed": return badge(L("处理失败"), .red)
        case "manualDuplicate": return badge(L("双份待确认"), .orange)
        default: return badge(L("待迁移"), .red)
        }
    }


    /// Split a notice/detail blob into one item per line.
    /// status: 0 = done (green check), 1 = needs attention, 2 = failed.
    /// Old records stored items joined with spaces and ✓/⚠/✗ markers;
    /// splitting on the markers recovers the lines either way.
    func noticeItems(_ text: String) -> [(text: String, status: Int)] {
        let marked = text
            .replacingOccurrences(of: "✓", with: "\n✓")
            .replacingOccurrences(of: "⚠", with: "\n⚠")
            .replacingOccurrences(of: "✗", with: "\n✗")
        var out: [(String, Int)] = []
        for raw in marked.components(separatedBy: "\n") {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            var status = 0
            if line.hasPrefix("✗") || line.contains("失败") {
                status = 2
            } else if line.hasPrefix("⚠")
                        || line.contains("未处理") || line.contains("未自动")
                        || line.contains("正在运行") || line.contains("没接上")
                        || line.contains("断了") || line.contains("不可用")
                        || line.contains("找不到") || line.contains("双份仍在")
                        || line.contains("未丢数据") {
                status = 1
            }
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: "✓⚠✗ "))
            if line.hasSuffix("。") { line = String(line.dropLast()) }
            if !line.isEmpty { out.append((line, status)) }
        }
        return out
    }

    func noticeStatusIcon(_ status: Int) -> some View {
        Image(systemName: status == 0 ? "checkmark.circle.fill"
              : status == 1 ? "exclamationmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(status == 0 ? Color.green
                             : status == 1 ? Color.orange : Color.red)
    }

    /// 一键修复结果按应用分组: 图标+名称一行，下面逐条写修复了什么，
    /// 行尾绿勾/橙感叹号。不属于某个应用的（外置盘没接上等）归「其他」。
    func repairGroups(_ items: [RepairResultItem])
        -> [(name: String, iconPath: String, rows: [RepairResultItem])] {
        var order: [String] = []
        var byName: [String: (iconPath: String, rows: [RepairResultItem])] = [:]
        for item in items {
            if byName[item.appName] == nil {
                order.append(item.appName)
                byName[item.appName] = (item.iconPath, [])
            }
            if byName[item.appName]!.iconPath.isEmpty {
                byName[item.appName]!.iconPath = item.iconPath
            }
            byName[item.appName]!.rows.append(item)
        }
        // App groups first, 「其他」 last.
        order.sort { ($0.isEmpty ? 1 : 0) < ($1.isEmpty ? 1 : 0) }
        return order.map { (name: $0, iconPath: byName[$0]!.iconPath,
                            rows: byName[$0]!.rows) }
    }


    /// 一键修复说明弹窗:先讲清修什么、什么不碰，再点开始修复。
    var repairIntroSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.title3).foregroundStyle(.blue)
                Text(L("一键修复")).font(.title3.bold())
            }
            Text(L("检查所有已迁移应用和数据，确证有问题才修："))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 9) {
                Label(L("链接断了、被删、指向旧位置：重建链接，图标指回外置本体"), systemImage: "link")
                Label(L("启动台里没有图标：补启动台入口；Dock 已有图标指向失效才修，不擅自添加"), systemImage: "square.grid.3x3")
                Label(L("已删除应用的损坏图标：清 Dock 失效图标与启动台/Spotlight 空白登记，安装/恢复临时包移入废纸篓（废纸篓文件不动）"), systemImage: "trash.slash")
                Label(L("你选择的外置应用文件夹里的应用（如手动拷过去的）：识别并纳入已迁移管理"), systemImage: "externaldrive")
                Label(L("散放的旧记号文件：收进记号文件夹（应用记号在外置应用文件夹里的 .papack-markers，数据记号在外置数据文件夹里的 .papack-markers）"), systemImage: "tag")
                Label(L("更新后装回内置盘的双份：按「更新后自动迁移」设置处理"), systemImage: "arrow.2.circlepath")
                Label(L("严格按迁移范围：只迁应用的绝不动它的数据；应用+数据一起迁的，数据被拉回内置盘会自动迁回外置盘"), systemImage: "scope")
            }
            .font(.callout)
            Text(L("盘没接上时只提示、不乱修；两边都有数据时完整合并成一份迁回外置盘（独有的都保留，同名选较新的，本地不留）；运行中的应用绝不擅自关闭。没问题时只报「一切正常」，不会重复刷登记。"))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("取消")) { showRepairIntro = false }
                    .keyboardShortcut(.cancelAction)
                Button(L("开始修复")) {
                    showRepairIntro = false
                    model.oneClickRepair(auto: false, reason: "手动一键修复")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    /// 处理完成弹窗: one item per line, green check at the end of each
    /// finished line, 知道了 at the bottom. No paragraph blobs.
    /// 一键修复走 repairResult，按应用分组显示图标+名称+修复内容。
    var updateNoticeSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L(model.repairResult != nil ? model.repairResultTitle
                 : (model.updateNotice ?? "").contains("完全磁盘访问")
                    ? "需要完全磁盘访问" : "处理结果"))
                .font(.title3.bold())
            if (model.updateNotice ?? "").contains("正在运行")
                || (model.updateNotice ?? "").contains("关闭应用重试") {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                    Text(L("程序正在运行，请关闭后重试"))
                        .font(.title2.bold())
                }
                .foregroundStyle(.red)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 10))
            }
            if let result = model.repairResult {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(repairGroups(result), id: \.name) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 7) {
                                    if group.name.isEmpty {
                                        Image(systemName: "wrench.and.screwdriver")
                                            .frame(width: 22, height: 22)
                                            .foregroundStyle(.secondary)
                                        Text(L("其他")).font(.body.bold())
                                    } else {
                                        Image(nsImage: NSWorkspace.shared
                                            .icon(forFile: group.iconPath))
                                            .resizable().frame(width: 22, height: 22)
                                        Text(L(group.name)).font(.body.bold())
                                    }
                                }
                                ForEach(group.rows) { row in
                                    HStack(alignment: .firstTextBaseline,
                                           spacing: 10) {
                                        Text(L(row.text))
                                            .fixedSize(horizontal: false,
                                                       vertical: true)
                                        Spacer(minLength: 16)
                                        noticeStatusIcon(row.status)
                                    }
                                    .padding(.leading, 29)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 420)
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(noticeItems(model.updateNotice ?? "").enumerated()),
                            id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(L(item.text))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 16)
                            noticeStatusIcon(item.status)
                        }
                    }
                }
            }
            HStack {
                if (model.updateNotice ?? "").contains("完全磁盘访问") {
                    Button(L("打开系统设置")) {
                        FS.openFullDiskAccessSettings()
                    }
                }
                Spacer()
                Button(L("知道了")) {
                    model.updateNotice = nil
                    model.repairResult = nil
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 470)
    }

    var updateList: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Toggle(L("更新后自动迁移（默认勾选）"), isOn: $model.autoFixUpdates)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13, weight: .medium))
                    .help(L("默认勾选：已迁移应用更新后装回内置盘变双份时，打开 Papack 自动把新版迁回它原来那块外置盘并恢复链接，旧版进废纸篓。数据按原来的迁移选择处理：之前应用+数据一起迁的，本地数据与外置数据完整合并成一份（独有的都保留，同名文件选较新的，本地不留），合并后数据全在外置盘；之前只迁应用的，数据不碰。不勾选则只提示不处理，在这里手动迁移。运行中的应用只提醒，绝不擅自关闭。"))
                    .onChange(of: model.autoFixUpdates) { _, on in
                        if on { model.autoUpdateCheckArmed = true; model.refresh() }
                    }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.blue.opacity(0.25), lineWidth: 1))
            HStack(spacing: 6) {
                Image(systemName: model.autoFixUpdates
                      ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(model.autoFixUpdates ? .green : .orange)
                Text(L(model.autoFixUpdates
                     ? "「更新后自动迁移」已勾选（默认）：打开 Papack 自动处理双份，本地与外置数据合并成一份迁回外置盘，处理完记入「迁移记录」。运行中的应用只提醒，绝不擅自关闭。"
                     : "「更新后自动迁移」未勾选：只提示不处理。点每行「立即迁移」手动处理，或勾选自动迁移。"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            List {
                Section(L("待处理（\(model.pendingUpdates.count)）")) {
                    if model.pendingUpdates.isEmpty {
                        Text(L("没有待处理的更新双份。已迁移应用更新后若装回内置盘，会出现在这里。"))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.pendingUpdates) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: item.sourcePath))
                                .resizable().frame(width: 30, height: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.name).font(.body.bold())
                                    updateStatusBadge(item.status)
                                }
                                Text(L("内置盘 v\(item.internalVersion)  ·  外置盘 v\(item.externalVersion)"))
                                    .font(.callout).monospacedDigit()
                                Text(L("\(item.sourcePath)  ⇄  \(item.targetPath)"))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(L(item.detail))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if item.isRunning {
                                Button(L("运行中，先退出")) {}
                                    .disabled(true)
                                    .help(L("应用正在运行，Papack 不会擅自关闭它。退出后点「立即迁移」。"))
                            } else {
                                Button(L(item.status == "olderInternal" ? "删内置旧版…" : (item.status == "manualDuplicate" ? "处理双份…" : "立即迁移…"))) {
                                    updateToMigrate = item
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.operationBusy)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
            .frame(minHeight: 240)
        }
    }

    /// One row in 迁移记录: migration records and update-handling
    /// history share one list, newest first. Update rows carry a green
    /// 「更新」 badge in front, migration rows 应用/数据.
    enum RecordRow: Identifiable {
        case migration(MigrationRecord)
        case update(UpdateHistoryEntry)
        case move(MoveHistoryEntry)
        var id: String {
            switch self {
            case .migration(let r): return "mig|" + r.id
            case .update(let e): return "upd|" + e.id
            case .move(let e): return "mov|" + e.id
            }
        }
        var date: Double {
            switch self {
            case .migration(let r): return r.date
            case .update(let e): return e.date
            case .move(let e): return e.date
            }
        }
    }
    var mergedRecordRows: [RecordRow] {
        (model.records.map(RecordRow.migration)
            + model.updateHistory.map(RecordRow.update)
            + model.moveHistory.map(RecordRow.move))
            .sorted { $0.date > $1.date }
    }
    func recordBadge(_ text: String, _ color: Color) -> some View {
        Text(L(text))
            .font(.caption.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
            .frame(width: 52, alignment: .center)
    }

    func recordIconPath(bundleID: String, name: String,
                        sourcePath: String, targetPath: String) -> String {
        if targetPath.hasSuffix(".app"), FileManager.default.fileExists(atPath: targetPath) {
            return targetPath
        }
        if let r = model.records.first(where: {
            $0.kind == "应用" && !$0.bundleID.isEmpty
                && $0.bundleID.lowercased() == bundleID.lowercased()
        }), FileManager.default.fileExists(atPath: r.targetPath) {
            return r.targetPath
        }
        let guess = "/Applications/" + name + ".app"
        if FileManager.default.fileExists(atPath: guess) { return guess }
        return sourcePath
    }
    func recordFolderButton(_ path: String) -> some View {
        Button {
            let fm = FileManager.default
            if fm.fileExists(atPath: path) {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: path)])
            } else {
                NSWorkspace.shared.open(URL(fileURLWithPath:
                    (path as NSString).deletingLastPathComponent))
            }
        } label: {
            Image(systemName: "folder")
        }
        .help(L("在访达打开所在文件夹：\(path)"))
    }

    /// 迁移记录 rows: fixed line order, one fact per line —
    /// name (+ green check), paths / versions, detail lines each with
    /// their own green check at the end, date last. No paragraph blobs.
    var recordsList: some View {
        List {
            if mergedRecordRows.isEmpty {
                Text(L("还没有迁移记录。")).foregroundStyle(.secondary)
            }
            ForEach(mergedRecordRows) { row in
                switch row {
                case .migration(let r):
                    HStack(alignment: .top, spacing: 10) {
                        recordBadge(L(r.kind), r.kind == "应用" ? .blue : .orange)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile:
                                    recordIconPath(bundleID: r.bundleID, name: r.name,
                                                   sourcePath: r.sourcePath,
                                                   targetPath: r.targetPath)))
                                    .resizable().frame(width: 22, height: 22)
                                Text(L(r.name)).font(.body.bold())
                                badge(L("迁到外置"), .blue)
                                Spacer(minLength: 12)
                                if r.size > 0 { sizeText(r.size) }
                                noticeStatusIcon(0)
                            }
                            Text(L("原位置：\(r.sourcePath)"))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Text(L("外置位置：\(r.targetPath)"))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            HStack(spacing: 6) {
                                Text(Date(timeIntervalSince1970: r.date),
                                     format: .dateTime.year().month().day().hour().minute())
                                if !r.bundleID.isEmpty {
                                    Text(L("·")).foregroundStyle(.secondary)
                                    Text(L(r.bundleID))
                                }
                            }
                            .font(.caption2).foregroundStyle(.secondary)
                        }
                        recordFolderButton(r.targetPath)
                        Button(role: .destructive) { recordToDelete = r } label: {
                            Image(systemName: "trash")
                        }
                        .help(L("只删记录，不动文件；记号文件还在，仍可识别"))
                        .disabled(model.operationBusy)
                    }
                    .padding(.vertical, 3)
                case .update(let e):
                    HStack(alignment: .top, spacing: 10) {
                        recordBadge(L("更新"), .green)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile:
                                    recordIconPath(bundleID: e.bundleID, name: e.name,
                                                   sourcePath: "/Applications/" + e.name + ".app",
                                                   targetPath: "")))
                                    .resizable().frame(width: 22, height: 22)
                                Text(L(e.name)).font(.body.bold())
                                badge(L(e.status), e.status == "处理失败" ? .red : .green)
                                if e.status != "处理失败" { badge(L("迁到外置"), .blue) }
                                Spacer(minLength: 12)
                                noticeStatusIcon(e.status == "处理失败" ? 2 : 0)
                            }
                            Text(L("内置 v\(e.internalVersion) → 外置 v\(e.externalVersion)"))
                                .font(.caption).foregroundStyle(.secondary)
                                .monospacedDigit()
                            ForEach(Array(noticeItems(e.detail).enumerated()),
                                    id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(L(item.text))
                                        .font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 12)
                                    noticeStatusIcon(item.status)
                                        .font(.caption)
                                }
                            }
                            HStack(spacing: 6) {
                                Text(Date(timeIntervalSince1970: e.date),
                                     format: .dateTime.year().month().day().hour().minute())
                                if !e.bundleID.isEmpty {
                                    Text(L("·")).foregroundStyle(.secondary)
                                    Text(L(e.bundleID))
                                }
                            }
                            .font(.caption2).foregroundStyle(.secondary)
                        }
                        recordFolderButton(recordIconPath(
                            bundleID: e.bundleID, name: e.name,
                            sourcePath: "/Applications/" + e.name + ".app",
                            targetPath: ""))
                        Button(role: .destructive) { updateRecordToDelete = e } label: {
                            Image(systemName: "trash")
                        }
                        .help(L("只删这条更新处理记录，不动文件"))
                        .disabled(model.operationBusy)
                    }
                    .padding(.vertical, 3)
                case .move(let e):
                    HStack(alignment: .top, spacing: 10) {
                        recordBadge(L(e.kind), e.kind == "应用" ? .blue : .orange)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile:
                                    recordIconPath(bundleID: e.bundleID, name: e.name,
                                                   sourcePath: e.sourcePath,
                                                   targetPath: e.targetPath)))
                                    .resizable().frame(width: 22, height: 22)
                                Text(L(e.name)).font(.body.bold())
                                badge(L(e.direction), .green)
                                Spacer(minLength: 12)
                                if e.size > 0 { sizeText(e.size) }
                                noticeStatusIcon(0)
                            }
                            if let detail = e.detail, detail != e.name {
                                Text(L("数据文件夹：\(detail)"))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Text(L("本机位置：\(e.sourcePath)"))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Text(L("外置原位置：\(e.targetPath)"))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            HStack(spacing: 6) {
                                Text(Date(timeIntervalSince1970: e.date),
                                     format: .dateTime.year().month().day().hour().minute())
                                if !e.bundleID.isEmpty {
                                    Text(L("·")).foregroundStyle(.secondary)
                                    Text(L(e.bundleID))
                                }
                            }
                            .font(.caption2).foregroundStyle(.secondary)
                        }
                        recordFolderButton(e.sourcePath)
                        Button(role: .destructive) { moveRecordToDelete = e } label: {
                            Image(systemName: "trash")
                        }
                        .help(L("只删这条迁回记录，不动文件"))
                        .disabled(model.operationBusy)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.55), lineWidth: 1))
        .frame(minHeight: 200)
    }

    /// Log filter: 全部 / 成功 / 失败 / 迁移 / 数据迁移 / 应用迁移 + search.
    var filteredLog: [String] {
        let q = logSearch.trimmingCharacters(in: .whitespaces).lowercased()
        return model.log.filter { line in
            let ok: Bool
            switch logFilter {
            case "成功": ok = line.contains("成功") || line.contains("✓")
            case "失败": ok = line.contains("失败") || line.contains("✗")
            case "迁移": ok = line.contains("迁移") || line.contains("迁回") || line.contains("迁到")
            case "数据迁移":
                ok = (line.contains("数据") && (line.contains("迁移") || line.contains("迁回")))
                    || line.contains("单独迁移") || line.contains("单独迁回")
            case "应用迁移":
                ok = (line.contains("应用") && (line.contains("迁移") || line.contains("迁回")))
                    || line.contains("个应用 →") || line.contains("个应用到本机")
            default: ok = true
            }
            return ok && (q.isEmpty || line.lowercased().contains(q))
        }
    }
    func logLineColor(_ line: String) -> Color {
        if line.contains("失败") || line.contains("✗") { return .red }
        if line.contains("成功") || line.contains("✓") { return .green }
        return .primary
    }
    var logFilterPicker: some View {
        Picker(L(""), selection: $logFilter) {
            ForEach(["全部", "成功", "失败", "迁移", "数据迁移", "应用迁移"], id: \.self) {
                Text(L($0)).tag($0)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    func copyLog(_ lines: [String]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lines.joined(separator: "\n"), forType: .string)
        logActionMsg = "已复制 \(lines.count) 条日志"
    }
    func exportLog(_ lines: [String]) {
        let panel = NSSavePanel()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "Papack日志-\(fmt.string(from: Date())).txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try lines.joined(separator: "\n").write(
                    to: url, atomically: true, encoding: .utf8)
                logActionMsg = "已导出 \(lines.count) 条日志"
            } catch {
                logActionMsg = "导出失败：\(error.localizedDescription)"
            }
        }
    }


    /// 清理记录：只看历次一键清理的扫描/清理结果，点按钮才打开，
    /// 清理页外面不堆日志。记录来自持久化日志，重启仍在。
    var cleanupRecordsSheet: some View {
        let lines = model.log.filter { $0.contains("一键清理") }.reversed()
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("清理记录")).font(.title3.bold())
                Text(L("共 \(lines.count) 条")).foregroundStyle(.secondary)
                Spacer()
                Button(L("关闭")) { showCleanupRecords = false }
            }
            LogTextView(lines: lines.isEmpty
                ? [L("暂无清理记录。扫描或清理后，这里显示结果。")]
                : Array(lines), autoScroll: false)
            .background(Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.gray.opacity(0.25), lineWidth: 1))
        }
        .padding(16)
        .frame(width: 680, height: 460)
    }

    var logView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(L("日志")).font(.subheadline.bold()).foregroundStyle(.secondary)
                Text(L("共 \(model.log.count) 条 · 保留 \(model.logRetentionDays) 天"))
                    .font(.caption).foregroundStyle(.secondary)
                if !logActionMsg.isEmpty {
                    Text(L(logActionMsg)).font(.caption).foregroundStyle(.green)
                }
                Spacer()
                Menu {
                    Button(L("复制日志")) { copyLog(model.log) }
                        .disabled(model.log.isEmpty)
                    Button(L("导出日志")) { exportLog(model.log) }
                        .disabled(model.log.isEmpty)
                    Button(L("展开查看全部")) { showLogSheet = true }
                } label: {
                    Label(L("日志"), systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            // Real text view: drag to select multiple lines, Cmd-C copies.
            LogTextView(lines: model.log.isEmpty
                ? ["暂无日志。选择应用或数据后点迁移，这里显示进度。"]
                : Array(model.log.suffix(300)), autoScroll: true)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.55), lineWidth: 1))
                .frame(height: 84)
        }
    }

    /// Full log sheet: search, status filter, retention days, clear all.
    var logSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("全部日志")).font(.title3.bold())
                Text(L("共 \(model.log.count) 条，筛选后 \(filteredLog.count) 条" + (filteredLog.count > 1000 ? "（显示最近 1000 条，复制/导出为全部）" : "")))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("关闭")) { showLogSheet = false }
            }
            HStack(spacing: 10) {
                TextField(L("搜索日志…"), text: $logSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                logFilterPicker
            }
            HStack(spacing: 10) {
                Stepper("保留 \(model.logRetentionDays) 天（默认 30 天，超期自动清除）",
                        value: $model.logRetentionDays, in: 1...365)
                    .onChange(of: model.logRetentionDays) { _, _ in
                        model.pruneLogNow()
                    }
                if !logActionMsg.isEmpty {
                    Text(L(logActionMsg)).foregroundStyle(.green)
                }
                Spacer()
                Button(L("复制日志")) { copyLog(filteredLog) }
                    .disabled(filteredLog.isEmpty)
                Button(L("导出日志")) { exportLog(filteredLog) }
                    .disabled(filteredLog.isEmpty)
                Button(L("清空全部日志"), role: .destructive) {
                    confirmClearLogs = true
                }
                .disabled(model.log.isEmpty)
            }
            .font(.callout)
            // Real text view: drag across lines to multi-select,
            // Cmd-C / right-click copy, Cmd-A select all.
            // Render cap like the bottom pane: 5000 lines in one
            // NSTextView lays out lazily and can show a blank pane;
            // copy/export still use the full filtered log.
            LogTextView(lines: filteredLog.isEmpty
                ? [model.log.isEmpty ? "暂无日志。" : "没有符合筛选/搜索的日志。"]
                : Array(filteredLog.suffix(1000)), autoScroll: false)
            .background(Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.gray.opacity(0.25), lineWidth: 1))
        }
        .padding(16)
        .frame(width: 760, height: 600)
        .confirmationDialog(Text(verbatim: L("清空全部日志？")), isPresented: $confirmClearLogs) {
            Button(L("清空全部日志"), role: .destructive) { model.clearAllLogs() }
            Button(L("取消"), role: .cancel) {}
        } message: {
            Text(L("内存和日志文件一起清空，不可恢复。应用和数据文件不动。"))
        }
    }

}

/// Selectable multi-line log text (NSTextView): drag to select any
/// number of lines, Cmd-C copies, Cmd-A selects all. SwiftUI Text
/// rows cannot be selected across lines, which made logs uncopyable.
struct LogTextView: NSViewRepresentable {
    let lines: [String]
    var autoScroll: Bool = false

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = true
        tv.allowsUndo = false
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.backgroundColor = .clear
        tv.drawsBackground = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        tv.textContainer?.widthTracksTextView = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        apply(to: tv)
        if autoScroll { scrollToBottom(tv) }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        let joined = lines.joined(separator: "\n")
        if tv.string == joined { return }  // keep user's selection/scroll
        apply(to: tv)
        if autoScroll { scrollToBottom(tv) }
    }
    /// Scroll after layout: scrollToEndOfDocument right after replacing
    /// the text storage can land past the laid-out text (blank pane,
    /// scrollbar at the very bottom) because TextKit lays out lazily.
    private func scrollToBottom(_ tv: NSTextView) {
        DispatchQueue.main.async {
            guard let lm = tv.layoutManager, let tc = tv.textContainer
            else { return }
            lm.ensureLayout(for: tc)
            let len = (tv.string as NSString).length
            if len > 0 {
                tv.scrollRangeToVisible(NSRange(location: len - 1, length: 1))
            }
        }
    }
    private func apply(to tv: NSTextView) {
        let attr = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for (i, line) in lines.enumerated() {
            let color: NSColor = (line.contains("失败") || line.contains("✗"))
                ? .systemRed
                : (line.contains("成功") || line.contains("✓"))
                    ? .systemGreen : .labelColor
            attr.append(NSAttributedString(
                string: line + (i < lines.count - 1 ? "\n" : ""),
                attributes: [.font: font, .foregroundColor: color]))
        }
        tv.textStorage?.setAttributedString(attr)
    }
}

