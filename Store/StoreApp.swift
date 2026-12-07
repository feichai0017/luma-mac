import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct LumaStoreApp: App {
    @NSApplicationDelegateAdaptor(StoreLifecycle.self) private var lifecycle
    @StateObject private var session = FolderSession()
    @AppStorage("store.showMenu") private var showMenu = false

    init() {
        #if STORE_SMOKE
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--sandbox-smoke" {
            exit(StoreSmoke.run(outside: URL(fileURLWithPath: CommandLine.arguments[2])))
        }
        #endif
    }

    var body: some Scene {
        Window("栖光", id: "workspace") {
            TabView {
                FolderView(session: session, showMenu: $showMenu)
                    .tabItem { Label("文件空间", systemImage: "internaldrive") }
                ScrollView { AccountsHubView().padding(20) }
                    .tabItem { Label("账户与配额", systemImage: "person.crop.circle") }
                ScrollView { CloudTrashView().padding(20) }
                    .tabItem { Label("云端回收", systemImage: "icloud") }
            }
            .preferredColorScheme(.dark)
            .onAppear { AccountMonitor.shared.start() }
        }
        .defaultSize(width: 880, height: 680)

        MenuBarExtra("栖光 · 空间", systemImage: "sparkle", isInserted: $showMenu) {
            StoreMenu(session: session)
        }
        .menuBarExtraStyle(.window)
    }
}

private final class StoreLifecycle: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: "store.showMenu")
    }
}

@MainActor
private final class FolderSession: ObservableObject {
    @Published private(set) var catalog: CareCatalog?
    @Published private(set) var working = false
    @Published private(set) var failure: String?
    @Published private(set) var available: Int64?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    func updateDisk() {
        let values = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        available = values?.volumeAvailableCapacity.map(Int64.init)
    }

    func start(folder: URL) {
        cancel()
        let run = UUID()
        generation = run
        working = true
        catalog = nil
        failure = nil
        task = Task {
            let worker = Task.detached(priority: .userInitiated) {
                let granted = folder.startAccessingSecurityScopedResource()
                defer { if granted { folder.stopAccessingSecurityScopedResource() } }
                // FileProvider roots can be outside the sandbox container's home.
                let locality = CareLocality(readFlag: { file in
                    let components = file.pathComponents.map { $0.lowercased() }
                    if zip(components, components.dropFirst()).contains(where: {
                        $0.0 == "library" && ["cloudstorage", "mobile documents"].contains($0.1)
                    }) { return true }
                    return try CareLocality.readSystemFlag(file)
                })
                return try CareFiles.scan(folder, locality: locality)
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard generation == run else { return }
                catalog = result
            } catch {
                guard generation == run else { return }
                failure = error.localizedDescription
            }
            working = false
            task = nil
        }
    }

    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
        working = false
    }

    func show(_ error: Error) {
        if (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription }
    }
}

private func bytes(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

private struct StoreMenu: View {
    @ObservedObject var session: FolderSession
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("栖光", systemImage: "sparkle").font(.headline)
            Text(session.available.map(bytes) ?? "—").font(.system(size: 28, weight: .semibold, design: .rounded))
            Text("本地磁盘可用空间").foregroundStyle(.secondary)
            if session.working { ProgressView("正在分析所选文件夹") }
            if let result = session.catalog {
                Text("最近分析 · " + result.root.lastPathComponent)
                Text("\(result.filesChecked) 个文件 · \(result.duplicates.count) 组重复项").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("打开栖光") { NSApp.activate(ignoringOtherApps: true); openWindow(id: "workspace") }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }
        }.padding(18).frame(width: 308).onAppear { session.updateDisk() }
    }
}

private enum Section: String, CaseIterable {
    case large = "大文件", old = "旧文件", duplicates = "重复文件"
}

private struct FolderView: View {
    private static let artwork = Bundle.main.url(forResource: "Art", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    @ObservedObject var session: FolderSession
    @Binding var showMenu: Bool
    @State private var picking = false
    @State private var section = Section.large
    @State private var limit = 40

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                HStack {
                    Label("栖光", systemImage: "sparkle").font(.system(size: 25, weight: .semibold, design: .rounded))
                    Spacer()
                    Toggle("显示在菜单栏", isOn: $showMenu).toggleStyle(.switch)
                }
                ZStack(alignment: .leading) {
                    LinearGradient(colors: [Color(red: 0.14, green: 0.11, blue: 0.23), .indigo.opacity(0.5)], startPoint: .leading, endPoint: .trailing)
                    GeometryReader { bounds in
                        if let image = Self.artwork {
                            Image(nsImage: image).resizable().scaledToFill()
                                .frame(width: bounds.size.width * 0.54, height: bounds.size.height)
                                .clipped().mask(LinearGradient(colors: [.clear, .white, .white], startPoint: .leading, endPoint: .trailing))
                                .frame(maxWidth: .infinity, alignment: .trailing).accessibilityHidden(true)
                        }
                    }
                    VStack(alignment: .leading, spacing: 13) {
                        Text("文件夹空间分析").font(.largeTitle.bold())
                        Text("选择一个本地文件夹，找出大文件、旧文件和内容相同的副本。")
                            .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: 390, alignment: .leading)
                        Button { picking = true } label: { Label("选择文件夹…", systemImage: "folder") }
                            .buttonStyle(.borderedProminent).tint(.indigo)
                    }.padding(24)
                }.frame(height: 182).clipShape(RoundedRectangle(cornerRadius: 19))

                if session.working {
                    HStack { ProgressView().controlSize(.small); Text("正在分析所选文件夹…"); Spacer(); Button("取消") { session.cancel() } }
                }
                if let failure = session.failure { Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
                if let result = session.catalog { resultSection(result) }
                if !session.working && session.catalog == nil {
                    Label(session.available.map { "本地磁盘可用 " + bytes($0) } ?? "本地磁盘", systemImage: "internaldrive")
                        .font(.headline)
                    Text("扫描只读。结果中的放大镜可在 Finder 中显示原文件。")
                        .foregroundStyle(.secondary)
                }
            }.padding(26).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity)
        }
        .frame(minWidth: 650, minHeight: 470)
        .preferredColorScheme(.dark)
        .onAppear { session.updateDisk() }
        .onChange(of: section) { _, _ in limit = 40 }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first { limit = 40; session.start(folder: url) }
            case .failure(let error): session.show(error)
            }
        }
    }

    @ViewBuilder private func resultSection(_ catalog: CareCatalog) -> some View {
        Text(catalog.root.lastPathComponent).font(.title2.bold()).textSelection(.enabled)
        Text("已检查 \(catalog.filesChecked) 个文件 · \(catalog.skipped) 项无法检查 · \(catalog.cloudLocations) 个云端位置已跳过")
            .foregroundStyle(.secondary)
        if catalog.limited || catalog.comparisonLimited {
            Text("已达到本次检查上限，当前结果覆盖部分文件。").foregroundStyle(.orange)
        }
        Picker("结果类型", selection: $section) {
            ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        switch section {
        case .large, .old:
            let files = section == .large ? catalog.large : catalog.old
            Text(section == .large ? "至少 100 MB，按大小排列" : "180 天内未修改，按修改日期排列").font(.caption).foregroundStyle(.secondary)
            if files.isEmpty { Text("没有符合条件的文件。") }
            ForEach(files.prefix(limit)) { file in row(file) }
            if files.count > limit { Button("显示更多") { limit += 40 } }
        case .duplicates:
            Text("内容相同的文件逐字节核验，硬链接只计一次。").font(.caption).foregroundStyle(.secondary)
            if catalog.duplicates.isEmpty { Text("没有发现内容相同的文件。") }
            ForEach(catalog.duplicates.prefix(limit)) { group in
                DisclosureGroup("\(group.copies.count + 1) 份 · \(group.keeper.url.lastPathComponent) · 每份 \(bytes(group.keeper.stamp.size))") {
                    row(group.keeper)
                    ForEach(group.copies) { file in row(file) }
                }
            }
            if catalog.duplicates.count > limit { Button("显示更多分组") { limit += 40 } }
        }
    }

    private func row(_ file: CareFile) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(file.url.lastPathComponent).lineLimit(1)
                Text(file.url.deletingLastPathComponent().path).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary).font(.caption)
            }
            Spacer()
            Text(section == .old ? file.modified.formatted(date: .abbreviated, time: .omitted) : bytes(file.stamp.size)).monospacedDigit()
            Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: { Image(systemName: "magnifyingglass") }
                .help("在 Finder 中显示").accessibilityLabel("在 Finder 中显示 " + file.url.lastPathComponent)
        }.padding(.vertical, 2)
    }
}
