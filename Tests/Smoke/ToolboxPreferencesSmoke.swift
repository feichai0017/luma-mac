import Foundation

@main struct ToolboxPreferencesSmoke {
    static func main() throws {
        let oldDomain = "luma-legacy-test-"+UUID().uuidString, targetDomain = "luma-integrated-test-"+UUID().uuidString
        let old = UserDefaults(suiteName:oldDomain)!, current = UserDefaults(suiteName:targetDomain)!
        defer { old.removePersistentDomain(forName:oldDomain); current.removePersistentDomain(forName:targetDomain) }
        let config = Data(#"{"isEnabled":true,"autoClean":true}"#.utf8)
        old.setPersistentDomain(["PureMac.ScheduleConfig":config,"PureMac.OnboardingComplete":true,
                                 "settings.cleaning.excludedPaths":["/example/a"],"settings.cleaning.oldFileMonths":20,
                                 "AppleLanguages":["it"],"accountBook.v1":Data([23])], forName:oldDomain)
        current.set(["/example/b"],forKey:"settings.cleaning.excludedPaths")
        current.set(7,forKey:"settings.cleaning.oldFileMonths")
        ToolboxPreferences.migrate(defaults:current,from:oldDomain)
        precondition(current.stringArray(forKey:"settings.cleaning.excludedPaths") == ["/example/a","/example/b"])
        precondition(current.integer(forKey:"settings.cleaning.oldFileMonths") == 7)
        precondition(current.object(forKey:"accountBook.v1") == nil && current.data(forKey:"PureMac.ScheduleConfig") == config)
        precondition(current.object(forKey:"PureMac.ScheduleEnabledByUser") as? Bool == false)
        current.removeObject(forKey:"settings.cleaning.excludedPaths")
        ToolboxPreferences.migrate(defaults:current,from:oldDomain)
        precondition(current.object(forKey:"settings.cleaning.excludedPaths") == nil)
        current.removePersistentDomain(forName:targetDomain)
        old.set(true,forKey:"PureMac.ScheduleEnabledByUser")
        ToolboxPreferences.migrate(defaults:current,from:oldDomain)
        precondition(current.bool(forKey:"PureMac.ScheduleEnabledByUser"))
        current.removePersistentDomain(forName:targetDomain)
        current.set(true,forKey:"PureMac.ScheduleEnabledByUser")
        ToolboxPreferences.migrate(defaults:current,from:oldDomain)
        precondition(current.object(forKey:"PureMac.ScheduleConfig") == nil)
        print("PASS toolbox exclusions, existing host values, explicit schedule consent and one-time migration")
    }
}
