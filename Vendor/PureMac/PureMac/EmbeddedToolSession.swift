#if SWIFT_PACKAGE
import SwiftUI

/// SwiftUI resolves its labels with the host view's locale. Foundation's dynamic
/// strings (scan results, confirmations and picker prompts) need the same table.
enum ToolboxLanguage {
    static let key = "luma.toolbox.language"
    static func localization(for setting: String) -> String {
        let languages = AppLanguage.allCases.filter { $0 != .system }.map(\.rawValue)
        if setting == AppLanguage.system.rawValue {
            return Bundle.preferredLocalizations(from: languages, forPreferences: Locale.preferredLanguages).first ?? "en"
        }
        return languages.contains(setting) ? setting : "zh-Hans"
    }
    static let bundles: [String: Bundle] = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.compactMap { language in
        guard let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return nil }
        return (language.rawValue, bundle)
    })
}

extension String {
    init(localized key: String.LocalizationValue) {
        let language = ToolboxLanguage.localization(for: UserDefaults.standard.string(forKey: ToolboxLanguage.key) ?? "zh-Hans")
        self.init(localized: key, table: nil, bundle: ToolboxLanguage.bundles[language] ?? .main,
                  locale: Locale(identifier: language), comment: nil)
    }
}

/// Owns the shared models while users switch tools or return to Luma's dashboard.
@MainActor
public final class PureMacToolSession {
    public static let shared = PureMacToolSession()
    public static var routes: [String] { MainWindow.workbenchSections.keys.sorted() }
    public static func supports(_ route: String) -> Bool { MainWindow.workbenchSections[route] != nil }

    lazy var appState = AppState(performStartupTasks: false)
    lazy var dashboardFilters = DashboardResultsFilters()
    lazy var spaceExplorer = SpaceExplorerViewModel()
    lazy var duplicateFinder = DuplicateFinderViewModel()
    lazy var similarPhotos = SimilarPhotosViewModel()
    private var loadedDiskInfo = false
    private var checkedDiskAccess = false
    private var loadedApps = false

    /// A disabled schedule does not start the scanners or inventory installed apps.
    private var isPreviewOrRouteCheck: Bool {
        !Set(CommandLine.arguments.dropFirst()).isDisjoint(with: ["--check-tool-route", "--render-preview"])
    }

    public func startScheduledWorkIfEnabled() {
        guard !isPreviewOrRouteCheck else { return }
        if appState.scheduler.config.isEnabled { appState.prepareScheduling() }
    }

    func enter(_ route: String) {
        guard !isPreviewOrRouteCheck else { return }
        appState.prepareScheduling()
        if !loadedDiskInfo {
            loadedDiskInfo = true
            appState.loadDiskInfo()
        }
        if !checkedDiskAccess && MainWindow.needsDiskAccessStatus(route) {
            checkedDiskAccess = true
            appState.checkFullDiskAccess()
        }
        if !loadedApps, ["apps", "orphans", "overview"].contains(route) {
            loadedApps = true
            appState.loadInstalledApps()
        }
    }

    /// Opens the existing related-files review flow for a Finder-selected app.
    public func reviewUninstall(_ app: URL) {
        guard app.isFileURL, app.pathExtension.lowercased() == "app" else { return }
        appState.presentExternalUninstall(appPath: app.path)
    }
}

@MainActor
public struct PureMacToolView: View {
    @AppStorage(ToolboxLanguage.key) private var language = "zh-Hans"
    @AppStorage("luma.toolbox.appearance") private var appearance = "dark"
    private let route: String
    private let onNavigate: (String) -> Void

    public init(route: String, onNavigate: @escaping (String) -> Void) {
        self.route = route
        self.onNavigate = onNavigate
    }

    public var body: some View {
        let session = PureMacToolSession.shared
        let lang = ToolboxLanguage.localization(for: language)
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        MainWindow(session: session, route: route, onNavigate: onNavigate)
            .environmentObject(session.appState)
            .environmentObject(ThemeManager.shared)
            .environment(\.locale, Locale(identifier: lang))
            .environment(\.layoutDirection, ["ar", "fa"].contains(lang) ? .rightToLeft : .leftToRight)
            .environment(\.colorScheme, scheme)
            .foregroundStyle(scheme == .light ? Color.black.opacity(0.88) : Color.white.opacity(0.96))
            .background(scheme == .light ? Color(white: 0.97) : Tint.toolBackground)
            .modifier(InterfaceMotion())
            .tint(Tint.accent)
            .onAppear { session.enter(route) }
            .onChange(of: route) { _, route in session.enter(route) }
    }
}
#endif
