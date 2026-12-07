import AppKit
import SwiftUI
import QuickLook

@MainActor
final class CareOrganizer: ObservableObject {
    @Published var catalog: CareCatalog?
    @Published var selected: Set<URL> = []
    @Published var scanning = false
    @Published var moving = false
    @Published var notice: String?
    @Published var root: URL?
    private var work: Task<Void, Never>?
    private var sequence = UUID()

    func scan(_ directory: URL, keepNotice: Bool = false, thorough: Bool = false) {
        work?.cancel()
        let request = UUID()
        sequence = request
        root = directory
        selected.removeAll()
        catalog = nil
        if !keepNotice { notice = nil }
        scanning = true
        work = Task {
            let worker = Task.detached(priority:.utility) {
                try CareFiles.scan(directory,maxFiles:thorough ? Int.max : CareFiles.fileLimit,
                                   hashBudget:thorough ? Int64.max : CareFiles.comparisonBudget, includeDownloads: true)
            }
            do {
                let result = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                guard sequence == request else { return }
                catalog = result
            } catch is CancellationError { }
            catch {
                guard sequence == request else { return }
                notice = error.localizedDescription
            }
            if sequence == request { scanning = false }
        }
    }

    func cancel() {
        sequence = UUID()
        work?.cancel(); work = nil
        selected.removeAll(); scanning = false
        notice = "扫描已取消。"
    }

    func move(_ candidates: [CareFile], keepers: [URL:CareFile]) {
        guard let catalog, !moving, !candidates.isEmpty else { return }
        moving = true
        Task {
            let result = await Task.detached(priority:.userInitiated) {
                CareFiles.trash(catalog:catalog,selected:candidates,preserve:keepers)
            }.value
            moving = false
            var message = "已将 " + String(result.moved) + " 个文件移至废纸篓。"
            if !result.errors.isEmpty {
                message += " " + String(result.errors.count) + " 项未移动。 " + (result.errors.first ?? "")
            }
            notice = message
            scan(catalog.root,keepNotice:true)
        }
    }

    deinit { work?.cancel() }
}

private enum CareSegment: String, CaseIterable { case files = "文件整理", apps = "应用管理" }
private enum CareFilter: String, CaseIterable { case duplicates = "重复文件", large = "大文件", old = "旧文件", downloads = "下载与安装包"
    var hint: String {
        switch self {
        case .duplicates: return "内容逐字节相同，每组保留一份"
        case .large: return "单个文件达到 100 MB"
        case .old: return "最近 180 天没有修改"
        case .downloads: return "按下载来源标记和安装包扩展名识别"
        }
    }
}

struct CareCenterView: View {
    @StateObject private var organizer = CareOrganizer()
    @State private var segment: CareSegment = .files
    @State private var filter: CareFilter = .duplicates
    @State private var limit = 24
    @State private var trashReview: [CareFile]?
    @State private var availableApps: [CareInstalledApp] = []
    @State private var loadingApps = false
    @State private var hasReadApps = false
    @State private var query = ""
    @State private var activeApp: CareInstalledApp?
    @State private var appDetail: CareAppDetail?
    @State private var appNotice: String?
    @State private var trashApp: CareInstalledApp?
    @State private var appLimit = 24
    @State private var downloadQuery = ""
    @State private var source = ""
    @State private var ordering = DownloadOrder.newest
    @State private var ascending = false
    @State private var quickLook: URL?
    @AppStorage("care.ignoredDownloadPaths") private var ignoredData = Data()
    @State private var showIgnored = false
    @State private var onlyUnused = false
    private var ignored: Set<String> { (try? JSONDecoder().decode(Set<String>.self, from: ignoredData)) ?? [] }
    private func setIgnored(_ paths: Set<String>) { if let data = try? JSONEncoder().encode(paths) { ignoredData = data } }
    @State private var appWorker: Task<Void,Never>?

    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Picker("整理工具",selection:$segment) {
                    ForEach(CareSegment.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width:240)
                Spacer()
            }
            if segment == .files { filesView } else { appsView }
        }
        .sheet(isPresented:Binding(get:{ trashReview != nil },set:{ if !$0 { trashReview = nil } })) {
            if let files = trashReview {
                CareMoveSheet(title:"将所选文件移至废纸篓？",subtitle:"移走后可以从 Finder 的废纸篓中还原。",paths:files.map(\.url),cancel:{ trashReview = nil }) {
                    let keepers = filter == .duplicates ? duplicateKeepers : [:]
                    trashReview = nil
                    organizer.move(files,keepers:keepers)
                }
            }
        }
        .sheet(item:$trashApp) { app in
            CareMoveSheet(title:"将「" + app.name + "」移至废纸篓？",subtitle:"仅移动应用包，偏好设置和个人数据会保留。",paths:[app.url],cancel:{trashApp = nil}) {
                trashApp = nil
                let ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                do {
                    try CareApps.trash(app,runningIDs:ids)
                    appNotice = "已将「" + app.name + "」移至废纸篓。"
                    activeApp = nil
                    reloadApps()
                } catch { appNotice = error.localizedDescription }
            }
        }
        .onChange(of: segment) { _, newValue in
            if newValue == .apps && !hasReadApps { reloadApps() }
        }
        .onChange(of:filter) { _,_ in organizer.selected.removeAll(); limit = 24 }
        .quickLookPreview($quickLook)
        .onChange(of:source) { _,_ in organizer.selected.removeAll(); limit = 24 }
        .onChange(of:downloadQuery) { _,_ in organizer.selected.removeAll(); limit = 24 }
        .onChange(of:showIgnored) { _,_ in organizer.selected.removeAll(); limit = 24 }
        .onChange(of:onlyUnused) { _,_ in appLimit = 24 }
        .onChange(of:query) { _,_ in appLimit = 24 }
        .onDisappear { appWorker?.cancel() }
    }

    private var filesView: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack(alignment:.center,spacing:14) {
                CareGlyph(icon:"doc.on.doc",color:LumaTheme.lavender)
                VStack(alignment:.leading,spacing:5) {
                    Text("整理文件夹").font(.title3.bold())
                    Text(organizer.root?.path ?? "选一个文件夹，核对相同内容的副本，或按大小和时间整理。")
                        .font(.callout).foregroundStyle(LumaTheme.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer()
                if organizer.scanning {
                    ProgressView().controlSize(.small)
                    Button("取消") { organizer.cancel() }.buttonStyle(LumaButton())
                } else {
                    Button(organizer.root == nil ? "选择文件夹" : "更换文件夹",action:chooseFolder).buttonStyle(LumaButton(primary:true)).disabled(organizer.moving)
                    if let downloads = CareFiles.downloadsFolder, organizer.root != downloads {
                        Button("下载目录") { filter = .downloads; source = ""; downloadQuery = ""; organizer.scan(downloads) }
                            .buttonStyle(LumaButton()).disabled(organizer.moving)
                    }
                    if let root = organizer.root {
                        Button { organizer.scan(root) } label:{ Image(systemName:"arrow.clockwise") }
                            .buttonStyle(.plain).disabled(organizer.moving).help("重新扫描")
                    }
                }
            }.careBox()
            if let message = organizer.notice { Text(message).font(.callout).foregroundStyle(LumaTheme.mint).textSelection(.enabled) }
            if let report = organizer.catalog {
                HStack {
                    Picker("文件类型",selection:$filter) {
                        ForEach(CareFilter.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:405)
                    Spacer()
                    Text("已检查 " + String(report.filesChecked) + " 个文件").font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                if report.cloudLocations > 0 {
                    Text("已跳过同步文件和文件夹。请在工具库的「云盘本地副本」中管理。")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                if report.limited || report.comparisonLimited || report.skipped > 0 {
                    Text([report.limited ? "已达单次遍历上限" : nil, report.comparisonLimited ? "已达内容比对读取上限" : nil,
                          report.skipped > 0 ? String(report.skipped) + " 个位置读取不完整或无法确认在本地" : nil].compactMap{$0}.joined(separator:" · "))
                        .font(.caption).foregroundStyle(LumaTheme.warm)
                }
                if report.limited || report.comparisonLimited {
                    Button("深度扫描此文件夹") { organizer.scan(report.root,thorough:true) }
                        .buttonStyle(.link).help("重新遍历完整目录并比较全部相同大小的候选文件，可随时取消。")
                }
                fileResults(report)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.resolvesAliases = true
        panel.prompt = "扫描此文件夹"
        if panel.runModal() == .OK, let root = panel.url {
            limit = 24
            organizer.scan(root)
        }
    }

    private var duplicateKeepers: [URL:CareFile] {
        var keys = [URL:CareFile]()
        for group in organizer.catalog?.duplicates ?? [] {
            for file in group.copies { keys[file.url] = group.keeper }
        }
        return keys
    }

    @ViewBuilder
    private func fileResults(_ report: CareCatalog) -> some View {
        let files: [CareFile] = switch filter {
        case .large: report.large
        case .old: report.old
        case .downloads: ordering.filter(report.downloads, query: downloadQuery, source: source, ascending: ascending, ignored: ignored, showIgnored: showIgnored)
        case .duplicates: report.duplicates.flatMap(\.copies)
        }
        let selected = files.filter { organizer.selected.contains($0.url) }
        if filter == .downloads {
            HStack {
                TextField("搜索下载名称", text: $downloadQuery).textFieldStyle(.roundedBorder)
                Picker("来源", selection: $source) {
                    Text("所有来源").tag("")
                    ForEach(Set(report.downloads.compactMap(\.downloadSource)).sorted(), id: \.self) { Text($0).tag($0) }
                }.fixedSize()
                Picker("排序", selection: $ordering) {
                    ForEach(DownloadOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Button { ascending.toggle() } label: { Image(systemName: ascending ? "arrow.up" : "arrow.down") }
                    .accessibilityLabel(ascending ? "升序，点击切换" : "降序，点击切换")
            }
            HStack {
                Button("选择全部匹配（" + String(files.count) + "）") { organizer.selected = Set(files.map(\.url)) }
                    .disabled(files.isEmpty || showIgnored)
                Button("取消选择") { organizer.selected.removeAll() }.disabled(organizer.selected.isEmpty)
                Spacer()
                Toggle("查看已忽略", isOn: $showIgnored).toggleStyle(.checkbox)
            }.font(.caption).disabled(organizer.moving)
        }
        HStack {
            Text(filter.hint)
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            Spacer()
            Button(organizer.moving ? "移动中…" : "移至废纸篓（" + String(selected.count) + "）") { trashReview = selected }
                .buttonStyle(LumaButton()).disabled(organizer.moving || selected.isEmpty || (filter == .downloads && showIgnored))
        }
        if files.isEmpty {
            Text("没有找到符合条件的文件。").font(.callout).foregroundStyle(LumaTheme.secondary).careBox()
        } else if filter == .duplicates {
            LazyVStack(spacing:10) {
                ForEach(report.duplicates.prefix(limit)) { group in
                    CareDuplicateRow(group:group, selected:$organizer.selected).disabled(organizer.moving)
                }
            }
            if report.duplicates.count > limit { moreFiles }
        } else {
            LazyVStack(spacing:6) {
                ForEach(files.prefix(limit)) { file in
                    if filter == .downloads {
                        HStack {
                            CareFileRow(file: file, selected: $organizer.selected, showDate: true)
                            Menu {
                                Button("快速查看") { quickLook = file.url }
                                Button(showIgnored ? "恢复显示" : "忽略此路径") {
                                    var paths = ignored
                                    if showIgnored { paths.remove(file.url.path) } else { paths.insert(file.url.path) }
                                    setIgnored(paths); organizer.selected.remove(file.url)
                                }
                            } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                        }.careBox(10)
                    } else {
                        CareFileRow(file:file, selected:$organizer.selected, showDate:filter == .old).careBox(10)
                    }
                }
            }.disabled(organizer.moving)
            if files.count > limit { moreFiles }
        }
    }

    private var moreFiles: some View { Button("显示更多") { limit += 24 }.buttonStyle(LumaButton()) }

    private var appsView: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                CareGlyph(icon:"square.grid.2x2",color:LumaTheme.mint)
                VStack(alignment:.leading,spacing:5) {
                    Text("本机应用").font(.title3.bold())
                    Text("查看应用体积、版本和按标识符匹配的关联文件。").font(.callout).foregroundStyle(LumaTheme.secondary)
                }
                Spacer()
                if loadingApps { ProgressView().controlSize(.small) }
                Button("刷新",action:reloadApps).buttonStyle(LumaButton()).disabled(loadingApps)
            }.careBox()
            if let appNotice { Text(appNotice).font(.callout).foregroundStyle(LumaTheme.mint) }
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(LumaTheme.secondary)
                TextField("搜索名称或标识符",text:$query).textFieldStyle(.plain)
            }.careBox(11)
            Toggle("只看超过六个月未使用的应用", isOn: $onlyUnused).toggleStyle(.checkbox)
            if onlyUnused { Text("依据 Spotlight 的上次使用记录；缺少记录的应用不参与筛选。").font(.caption).foregroundStyle(.secondary) }
            let filtered = availableApps.filter {
                (!onlyUnused || $0.unused()) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || ($0.bundleID ?? "").localizedCaseInsensitiveContains(query))
            }
            Text(String(filtered.count) + " 个应用").font(.caption).foregroundStyle(LumaTheme.secondary)
            LazyVStack(spacing:7) {
                ForEach(filtered.prefix(appLimit)) { app in
                    VStack(alignment:.leading,spacing:10) {
                        Button { expand(app) } label:{
                            HStack(spacing:10) {
                                Image(nsImage:NSWorkspace.shared.icon(forFile:app.url.path)).resizable().frame(width:29,height:29)
                                VStack(alignment:.leading,spacing:2) {
                                    Text(app.name).font(.system(size:14,weight:.semibold))
                                    Text(app.bundleID ?? app.url.path).font(.caption).foregroundStyle(LumaTheme.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(app.version).font(.callout).foregroundStyle(LumaTheme.secondary)
                                Image(systemName:activeApp?.id == app.id ? "chevron.up" : "chevron.down").font(.caption)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if activeApp?.id == app.id { expandedApp(app) }
                    }.careBox(12)
                }
            }
            if filtered.count > appLimit { Button("显示更多应用"){appLimit += 24}.buttonStyle(LumaButton()) }
        }
    }

    @ViewBuilder private func expandedApp(_ app: CareInstalledApp) -> some View {
        Divider()
        if let details = appDetail {
            HStack {
                Text("应用占用 " + (details.partial ? "至少 " : "") + lumaBytes(details.bytes)).font(.callout.bold())
                Spacer()
                Button("在 Finder 中查看"){NSWorkspace.shared.activateFileViewerSelecting([app.url])}.buttonStyle(.link)
                if app.canRemove {
                    Button("卸载应用"){trashApp = app}.buttonStyle(.link).foregroundStyle(LumaTheme.warm)
                }
            }
            Text(app.lastUsed.map { "上次使用 " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "Spotlight 未记录上次使用时间")
                .font(.caption).foregroundStyle(.secondary)
            Text(app.url.path).font(.caption).textSelection(.enabled).foregroundStyle(LumaTheme.secondary)
            if app.canRemove { AppPreferenceResetView(app: app) }
            if details.matches.isEmpty {
                Text("未找到按此标识符命名的关联文件。").font(.caption).foregroundStyle(LumaTheme.secondary)
            } else {
                ForEach(details.matches,id:\.self) { path in
                    Button { NSWorkspace.shared.activateFileViewerSelecting([path]) } label:{
                        Label(path.path.replacingOccurrences(of:NSHomeDirectory(),with:"~"),systemImage:"folder").font(.caption).lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.link)
                }
            }
        } else { ProgressView("正在计算占用…").controlSize(.small) }
    }

    private func reloadApps() {
        guard !loadingApps else { return }
        loadingApps = true; hasReadApps = true
        activeApp = nil; appWorker?.cancel(); appDetail = nil
        Task {
            availableApps = await Task.detached(priority:.utility) { CareApps.inventory() }.value
            loadingApps = false
        }
    }

    private func expand(_ app: CareInstalledApp) {
        appWorker?.cancel(); appDetail = nil
        if activeApp?.id == app.id { activeApp = nil; return }
        activeApp = app
        appWorker = Task {
            let job = Task.detached(priority:.utility) { CareApps.details(app) }
            let details = await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
            if !Task.isCancelled && activeApp?.id == app.id { appDetail = details }
        }
    }
}

private extension View {
    func careBox(_ padding:CGFloat = 16) -> some View {
        self.padding(padding).frame(maxWidth:.infinity,alignment:.leading)
            .background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:14,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:14,style:.continuous).strokeBorder(LumaTheme.line,lineWidth:0.8))
    }
}

private struct CareGlyph: View {
    let icon: String
    let color: Color
    var body: some View {
        Image(systemName:icon).font(.system(size:19,weight:.medium)).foregroundStyle(color).frame(width:39,height:39)
            .background(color.opacity(0.09),in:RoundedRectangle(cornerRadius:12))
    }
}

private struct CareFileRow: View {
    let file: CareFile
    @Binding var selected: Set<URL>
    let showDate: Bool
    var body: some View {
        HStack(spacing:10) {
            Toggle(file.url.lastPathComponent,isOn:Binding(get:{ selected.contains(file.url) },set:{ on in
                if on { selected.insert(file.url) } else { selected.remove(file.url) }
            })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("选择 " + file.url.path)
            VStack(alignment:.leading,spacing:3) {
                Text(file.url.lastPathComponent).font(.callout.bold()).lineLimit(1).truncationMode(.middle)
                Text(file.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(LumaTheme.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let source = file.downloadSource { Text(source).font(.caption2).foregroundStyle(LumaTheme.mint) }
            if showDate { Text(file.modified.formatted(date:.numeric,time:.omitted)).font(.caption).foregroundStyle(LumaTheme.secondary) }
            Text(lumaBytes(file.stamp.size)).font(.caption.monospacedDigit())
            Button {NSWorkspace.shared.activateFileViewerSelecting([file.url])} label:{Image(systemName:"arrow.up.right.square")}.buttonStyle(.plain).help("在 Finder 中查看")
        }
    }
}

private struct CareDuplicateRow: View {
    let group: CareDuplicate
    @Binding var selected: Set<URL>
    @State private var count = 8
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Label("保留",systemImage:"checkmark.circle").font(.caption.bold()).foregroundStyle(LumaTheme.mint)
                Text(group.keeper.url.path).lineLimit(1).truncationMode(.middle).font(.caption).textSelection(.enabled)
                Spacer()
                Button { NSWorkspace.shared.activateFileViewerSelecting([group.keeper.url]) } label:{ Image(systemName:"arrow.up.right.square") }.buttonStyle(.plain).help("定位保留文件")
            }
            ForEach(group.copies.prefix(count)) { file in
                Divider()
                CareFileRow(file:file,selected:$selected,showDate:false)
            }
            if group.copies.count > count { Button("更多副本"){count += 16}.buttonStyle(.link) }
        }.careBox(12)
    }
}

private struct CareMoveSheet: View {
    let title: String
    let subtitle: String
    let paths: [URL]
    let cancel: () -> Void
    let confirm: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text(title).font(.title3.bold())
            Text(subtitle).foregroundStyle(LumaTheme.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:6) {
                    ForEach(paths,id:\.self){ Text($0.path).font(.caption).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                }
            }.frame(maxHeight:160)
            HStack { Spacer(); Button("取消",action:cancel).buttonStyle(LumaButton()).keyboardShortcut(.cancelAction)
                Button("确认移至废纸篓",role:.destructive,action:confirm).buttonStyle(LumaButton(primary:true)) }
        }.padding(24).frame(width:480).preferredColorScheme(.dark)
    }
}
