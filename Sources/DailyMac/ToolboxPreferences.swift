import Foundation

enum ToolboxPreferences {
    static let legacyDomain = "org.lumaworkbench.DailyMac.Tools"
    private static let marker = "toolbox.importedPreferences.v1"

    static func migrate(defaults:UserDefaults = .standard, from legacy:String = legacyDomain) {
        guard !defaults.bool(forKey:marker) else { return }
        let old = defaults.persistentDomain(forName:legacy) ?? [:]
        let options = [
            "PureMac.SoundEffects", "settings.general.animateInterface", "settings.general.searchSensitivity",
            "settings.cleaning.skipHiddenFiles", "settings.cleaning.largeFileThreshold", "settings.cleaning.oldFileMonths"
        ]
        for key in options where defaults.object(forKey:key) == nil {
            if let value = old[key] { defaults.set(value,forKey:key) }
        }
        for key in ["settings.cleaning.excludedPaths","settings.cleaning.largeFileExcludedFolders","settings.orphans.ignored"] {
            guard let imported = old[key] as? [String] else { continue }
            let current = defaults.stringArray(forKey:key) ?? []
            defaults.set(Array(Set(current + imported)).sorted(),forKey:key)
        }
        // Transfer the schedule and its consent together. Older versions could infer
        // permission from onboarding, before the toolbox shared Luma's menu-bar lifetime.
        if defaults.object(forKey:"PureMac.ScheduleConfig") == nil,
           defaults.object(forKey:"PureMac.ScheduleEnabledByUser") == nil,
           let schedule = old["PureMac.ScheduleConfig"] as? Data {
            defaults.set(old["PureMac.ScheduleEnabledByUser"] as? Bool ?? false,forKey:"PureMac.ScheduleEnabledByUser")
            defaults.set(schedule,forKey:"PureMac.ScheduleConfig")
        }
        defaults.set(true,forKey:marker)
    }
}
