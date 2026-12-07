import Foundation

struct AppPrivacyCategory: Identifiable {
    let id: String
    let name: String
    let icon: String
    let keys: [String]

    init(_ id: String, _ name: String, _ icon: String, _ keys: [String] = []) {
        self.id = id
        self.name = name
        self.icon = icon
        self.keys = keys
    }

    static let rootURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!
    var settingsURL: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + id)! }
    func declarations(for app: CareInstalledApp) -> [(String, String)] {
        keys.compactMap { key in app.usageDescriptions[key].map { (key, $0) } }
    }

    static let all: [Self] = [
        .init("Camera", "摄像头", "camera", ["NSCameraUsageDescription"]),
        .init("Microphone", "麦克风", "mic", ["NSMicrophoneUsageDescription"]),
        .init("Photos", "照片", "photo", ["NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription"]),
        .init("Contacts", "通讯录", "person.crop.rectangle", ["NSContactsUsageDescription"]),
        .init("Calendars", "日历", "calendar", ["NSCalendarsFullAccessUsageDescription", "NSCalendarsWriteOnlyAccessUsageDescription", "NSCalendarsUsageDescription"]),
        .init("Reminders", "提醒事项", "list.bullet", ["NSRemindersFullAccessUsageDescription", "NSRemindersUsageDescription"]),
        .init("LocationServices", "定位服务", "location", ["NSLocationUsageDescription", "NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription"]),
        .init("Bluetooth", "蓝牙", "antenna.radiowaves.left.and.right", ["NSBluetoothAlwaysUsageDescription", "NSBluetoothPeripheralUsageDescription"]),
        .init("SpeechRecognition", "语音识别", "waveform", ["NSSpeechRecognitionUsageDescription"]),
        .init("FilesAndFolders", "文件与文件夹", "folder", ["NSDesktopFolderUsageDescription", "NSDocumentsFolderUsageDescription",
              "NSDownloadsFolderUsageDescription", "NSNetworkVolumesUsageDescription", "NSRemovableVolumesUsageDescription"]),
        .init("Automation", "自动化", "gearshape.2", ["NSAppleEventsUsageDescription"]),
        .init("Accessibility", "辅助功能", "accessibility"),
        .init("ListenEvent", "输入监控", "keyboard"),
        .init("ScreenCapture", "屏幕与系统音频录制", "rectangle.inset.filled.and.person.filled"),
        .init("AllFiles", "完全磁盘访问权限", "internaldrive")
    ]
}
