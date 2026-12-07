import Foundation

@main struct SystemHealthSmoke {
    static func main() throws {
        let initial = SystemHealthProbe.PowerSample(percentage: 80, at: 100)
        precondition(SystemHealthProbe.fastDischarge(since: initial, now: .init(percentage: 74, at: 700)))
        precondition(!SystemHealthProbe.fastDischarge(since: initial, now: .init(percentage: 79, at: 700)))
        precondition(!SystemHealthProbe.fastDischarge(since: initial, now: .init(percentage: 40, at: 7000)))
        let samples = #"{"SPBluetoothDataType":[{"device_connected":[{"Pods":{"device_batteryLevelLeft":"19%","device_batteryLevelRight":"0%","device_batteryLevelCase":"110%"}},{"Keyboard":{"device_batteryLevelMain":"62%"}}],"device_not_connected":[{"Forgotten":{"device_batteryLevelMain":"7%"}}]}]}"#
        let devices = SystemHealthProbe.devices(Data(samples.utf8))!
        precondition(devices.count == 3 && Set(devices.map(\.percentage)) == [0,19,62])
        precondition(SystemHealthProbe.devices(Data("{}".utf8)) == nil)
        precondition(SystemHealthProbe.devices(Data(#"{"SPBluetoothDataType":[]}"#.utf8))?.isEmpty == true)
        precondition(BrowserHistoryDialog.safari.opensDialog("Clear History…") && BrowserHistoryDialog.safari.opensDialog("清除历史记录...") && !BrowserHistoryDialog.safari.opensDialog("Clear History"))
        precondition(BrowserHistoryDialog.firefox.opensDialog("Clear Recent History…") && !BrowserHistoryDialog.firefox.opensDialog("Delete"))
        let stable = #"{"draft":false,"prerelease":false,"tag_name":"v1.2.3","html_url":"https://github.com/feichai0017/luma-mac/releases/tag/v1.2.3"}"#
        let release = try SystemRelease.parse(Data(stable.utf8)); precondition(release.version == "1.2.3")
        for invalid in [stable.replacingOccurrences(of:"github.com",with:"example.com"), stable.replacingOccurrences(of:"false",with:"true"), stable.replacingOccurrences(of:"v1.2.3",with:"cli-v1.2.3")] {
            precondition((try? SystemRelease.parse(Data(invalid.utf8))) == nil)
        }
        print("PASS: Bluetooth component thresholds and disconnected-device exclusion, dialog-only native menu matching, stable Luma release identity")
    }
}
