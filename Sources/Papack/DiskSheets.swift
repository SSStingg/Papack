import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

// MARK: - Disk profile editor / info sheets

/// Add or edit one external-disk profile. App folder + data folder must
/// be on the SAME volume; validation is live and saving is blocked
/// otherwise (with the reason shown, never silently accepted).
struct DiskProfileEditor: View {
    @ObservedObject var model: Model
    let editing: DiskProfile?
    @Environment(\.dismiss) var dismiss
    @State var name = ""
    @State var appFolder = ""
    @State var dataFolder = ""
    @State var error: String? = nil
    // Existence/validation results are computed ONCE per input
    // change (debounced, stat probed off the main thread) and
    // cached in state. Body rendering must never stat: it used to
    // call FS.exists 3x per field plus validateProfile (which
    // stats both folders) on every render/keystroke, so a
    // disconnected NAS froze the sheet on the main thread.
    @State var appFolderExists: Bool? = nil
    @State var dataFolderExists: Bool? = nil
    @State var validationMsg: String? = nil
    @State var validationCheckedKey: String? = nil
    var probeKey: String {
        name + "\u{1}" + appFolder + "\u{1}" + dataFolder
            + "\u{1}" + (editing?.id ?? "")
    }
    @MainActor func probeInputs() async {
        let key = probeKey
        let nm = name, app = appFolder, data = dataFolder
        // Never show the previous path's existence for a new path.
        appFolderExists = nil
        dataFolderExists = nil
        // Debounce typing; a superseded probe is cancelled before
        // it ever stats.
        try? await Task.sleep(nanoseconds: 300_000_000)
        if Task.isCancelled || key != probeKey { return }
        error = nil
        // Off-main stat probe: a hung NAS mount blocks this
        // detached task, never the UI. Until it returns, save
        // stays disabled (validationCheckedKey != probeKey).
        let probe = await Task.detached(priority: .userInitiated) {
            () -> (Bool?, Bool?) in
            (app.isEmpty ? nil : FS.exists(app),
             data.isEmpty ? nil : FS.exists(data))
        }.value
        if Task.isCancelled || key != probeKey { return }
        appFolderExists = probe.0
        dataFolderExists = probe.1
        if nm.trimmingCharacters(in: .whitespaces).isEmpty
            && app.isEmpty && data.isEmpty {
            validationMsg = nil
        } else if nm.trimmingCharacters(in: .whitespaces).isEmpty {
            validationMsg = "先给这个外置盘起个名字（如 Disk、NAS）。"
        } else if app.isEmpty || data.isEmpty {
            validationMsg = nil   // save disabled by the empty field
        } else {
            // Same-volume stat off-main first: only when the
            // volume answers do we call validateProfile (which
            // stats again, now warm) on the main actor.
            _ = await Task.detached(priority: .userInitiated) {
                FS.sameVolume(app, data)
            }.value
            if Task.isCancelled || key != probeKey { return }
            validationMsg = model.validateProfile(
                name: nm, appFolder: app, dataFolder: data,
                excludingID: editing?.id)
        }
        validationCheckedKey = key
    }
    func pick(_ current: String, _ set: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        if !current.isEmpty { panel.directoryURL = URL(fileURLWithPath: current) }
        if panel.runModal() == .OK, let url = panel.url { set(url.path) }
    }
    func folderField(_ label: String, _ value: Binding<String>,
                     exists: Bool?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L(label)).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField(L("/Volumes/…"), text: value)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                Button(L("选择…")) { pick(value.wrappedValue) { value.wrappedValue = $0 } }
                // Cached probe result only -- no stat in body.
                Image(systemName: exists == true ? "checkmark.circle.fill"
                      : exists == false ? "exclamationmark.triangle.fill"
                      : "ellipsis.circle")
                    .foregroundStyle(exists == true ? .green
                                     : exists == false ? .orange : .secondary)
                    .help(L(exists == true ? "文件夹存在"
                          : exists == false
                            ? "文件夹不存在（迁移时会自动创建；盘没挂载则无法确认同一块盘）"
                            : "正在确认文件夹是否存在…"))
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L(editing == nil ? "添加外置盘" : "编辑外置盘「\(editing!.name)」"))
                .font(.title3.bold())
            Text(L("一块盘一个配置：起个名字（如 Disk、NAS），选这块盘里的应用文件夹和数据文件夹。两个文件夹必须在同一块硬盘上。添加后设为当前盘，之后可在左侧点选切换。"))
                .font(.callout).foregroundStyle(.secondary)
            if editing == nil {
                Label(L("建议外接硬盘使用 APFS 格式（不是必须）：APFS 与内置盘一致，应用本体和数据放上去最稳；NAS/SMB 也可以加，但个别应用本体不能放网络盘，会被拦截提示，数据可以放。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.bold()).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("名称")).font(.caption).foregroundStyle(.secondary)
                TextField(L("如 Disk、NAS"), text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            folderField("应用文件夹", $appFolder, exists: appFolderExists)
            folderField("数据文件夹", $dataFolder, exists: dataFolderExists)
            if let msg = error ?? validationMsg {
                Label(L(msg), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            } else if !appFolder.isEmpty && !dataFolder.isEmpty
                        && validationCheckedKey == probeKey {
                Label(L("两个文件夹在同一块盘上，可以保存。"),
                      systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.green)
            }
            HStack {
                Spacer()
                Button(L("取消")) { dismiss() }
                Button(L(editing == nil ? "添加并设为当前" : "保存")) {
                    let result: String?
                    if let editing {
                        result = model.updateDiskProfile(DiskProfile(
                            id: editing.id,
                            name: name.trimmingCharacters(in: .whitespaces),
                            appFolder: appFolder, dataFolder: dataFolder))
                    } else {
                        result = model.addDiskProfile(name: name,
                                                      appFolder: appFolder,
                                                      dataFolder: dataFolder)
                    }
                    if let result { error = result } else { dismiss() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(validationMsg != nil
                          || validationCheckedKey != probeKey
                          || name.isEmpty
                          || appFolder.isEmpty || dataFolder.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            if let editing {
                name = editing.name
                appFolder = editing.appFolder
                dataFolder = editing.dataFolder
            }
        }
        .task(id: probeKey) { await probeInputs() }
        .onChange(of: appFolder) { _, v in
            // Convenience: suggest a name from the volume once.
            if name.isEmpty {
                name = Model.defaultProfileName(appFolder: v, dataFolder: dataFolder)
                if name == "外置盘" { name = "" }
            }
        }
    }
}

/// Full disk information: volume, format, capacity, writability, and
/// hardware facts from diskutil including SMART health when readable.
struct DiskInfoView: View {
    let profile: DiskProfile
    let canDelete: Bool
    let onDelete: () -> Void
    @Environment(\.dismiss) var dismiss
    @State var info: VolumeInfo? = nil
    @State var loaded = false
    @State var confirmDelete = false

    func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(L(label)).foregroundStyle(.secondary)
                .frame(width: 110, alignment: .trailing)
            Text(L(value)).textSelection(.enabled)
            Spacer()
        }
        .font(.callout)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive.fill")
                    .font(.title2).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("外置盘「\(profile.name)」")).font(.title3.bold())
                    Text(L("应用 \(profile.appFolder) · 数据 \(profile.dataFolder)"))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
            }
            if !loaded {
                HStack { ProgressView().controlSize(.small); Text(L("正在读取硬盘信息…")) }
                    .foregroundStyle(.secondary)
            } else if let info {
                if info.total > 0 {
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
                    .frame(height: 8)
                    Text(L("总容量 \(FS.fmtSize(info.total)) · 已用 \(info.used.map(FS.fmtSize) ?? "未知")\(frac.map { "（\(Int($0 * 100))%）" } ?? "") · 剩余 \(info.available.map(FS.fmtSize) ?? "未知")"))
                        .font(.callout).monospacedDigit()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        row("卷名", info.name)
                        row("挂载点", info.mountPoint)
                        if !info.format.isEmpty { row("格式", info.format) }
                        row("可写", info.writable ? "是" : "否（只读）")
                        row("类型", info.isInternal ? "内置盘"
                            : info.isLocal ? "外置盘" : "网络卷（NAS）")
                        if !info.connection.isEmpty {
                            row("连接方式", info.connection)
                        }
                        if info.isEjectable { row("可推出", "是") }
                        if !info.uuid.isEmpty { row("卷 UUID", info.uuid) }
                        ForEach(Array(info.rows.enumerated()), id: \.offset) { _, r in
                            row(r.0, r.1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Label(L("读不到这块盘的信息（盘没挂载？接上盘再看）。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            HStack {
                Button(L("删除这个盘"), role: .destructive) { confirmDelete = true }
                    .disabled(!canDelete)
                    .help(L(canDelete ? "只删配置，盘上文件不动" : "至少保留一个外置盘配置"))
                if !canDelete {
                    Text(L("至少保留一个")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("关闭")) { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 540, height: 460)
        .alert(Text(verbatim: L("删除外置盘配置「\(profile.name)」？")), isPresented: $confirmDelete) {
            Button(L("取消"), role: .cancel) {}
            Button(L("删除配置"), role: .destructive) { onDelete(); dismiss() }
        } message: {
            Text(L("只删配置，盘上的应用和数据文件不动。已迁移到这块盘的应用/数据仍按迁移记录和记号文件识别，更新时仍回这块盘。若这是当前盘，会自动切换到另一个盘。"))
        }
        .task {
            let path = profile.appFolder
            info = await Task.detached(priority: .userInitiated) {
                FS.volumeInfo(forPath: path)
            }.value
            loaded = true
        }
    }
}

