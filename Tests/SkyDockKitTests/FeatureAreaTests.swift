import Testing
@testable import SkyDockKit

@Suite struct FeatureAreaTests {
    @Test func aNewInstallHasEverythingOn() {
        let prefs = Preferences()
        #expect(FeatureArea.enabled(in: prefs) == Set(FeatureArea.allCases))
        #expect(FeaturePreset.matching(prefs) == .everything)
    }

    @Test func switchingAnAreaOffStopsTheWorkBehindIt() {
        var prefs = Preferences()
        FeatureArea.clipboard.set(false, in: &prefs)
        #expect(!prefs.clipboardEnabled)
        #expect(!prefs.clipboardHotkeyEnabled)
        #expect(prefs.hiddenTabs.contains(.clipboard))

        FeatureArea.dev.set(false, in: &prefs)
        // The background port scan only runs while dev-server alerts are on.
        #expect(!prefs.isActivityEnabled(.devServer))

        FeatureArea.agents.set(false, in: &prefs)
        #expect(!prefs.agentUsageEnabled)
        #expect(!prefs.isActivityEnabled(.agent))

        FeatureArea.shelf.set(false, in: &prefs)
        #expect(!prefs.watchDownloads)

        FeatureArea.system.set(false, in: &prefs)
        #expect(!prefs.systemAlerts)

        prefs.replaceSystemHUD = true
        FeatureArea.levels.set(false, in: &prefs)
        #expect(!prefs.showVolumeHUD && !prefs.showBrightnessHUD && !prefs.isActivityEnabled(.hud))
        // No key interception either.
        #expect(!prefs.replaceSystemHUD)
        #expect(!FeatureArea.levels.isOn(in: prefs))
    }

    @Test func switchingAnAreaBackOnRestoresIt() {
        var prefs = Preferences()
        for area in FeatureArea.allCases where area != .home { area.set(false, in: &prefs) }
        for area in FeatureArea.allCases { area.set(true, in: &prefs) }
        #expect(prefs.hiddenTabs.isEmpty)
        #expect(prefs.disabledActivities.isEmpty)
        #expect(prefs == Preferences())
        // Doing it twice changes nothing.
        FeatureArea.clipboard.set(true, in: &prefs)
        #expect(prefs.hiddenTabs.isEmpty)
    }

    @Test func theLastTabStaysOn() {
        var prefs = Preferences()
        let tabAreas = FeatureArea.allCases.filter { $0.tab != nil }
        for area in tabAreas.dropLast() { area.set(false, in: &prefs) }
        let last = tabAreas.last!
        #expect(!last.canTurnOff(in: prefs))
        last.set(false, in: &prefs)
        #expect(last.isOn(in: prefs))
        #expect(prefs.visibleTabs == [last.tab!])
        // Areas without a tab can always go.
        #expect(FeatureArea.battery.canTurnOff(in: prefs))
    }

    @Test func presetsApplyAndAreRecognized() {
        for preset in FeaturePreset.allCases {
            var prefs = Preferences()
            preset.apply(to: &prefs)
            #expect(FeatureArea.enabled(in: prefs) == preset.areas, "\(preset)")
            #expect(FeaturePreset.matching(prefs) == preset)
        }
        // Light keeps nothing that watches in the background.
        var light = Preferences()
        FeaturePreset.light.apply(to: &light)
        #expect(!light.clipboardEnabled && !light.agentUsageEnabled && !light.systemAlerts)
        #expect(!light.isActivityEnabled(.devServer))
        #expect(light.visibleTabs.contains(.home))

        // Going back from Light to Everything restores every default.
        FeaturePreset.everything.apply(to: &light)
        #expect(light == Preferences())

        // One change after a preset makes it a custom choice.
        var custom = Preferences()
        FeaturePreset.developer.apply(to: &custom)
        FeatureArea.mirror.set(true, in: &custom)
        #expect(FeaturePreset.matching(custom) == nil)
    }

    @Test func aHiddenTabThatStillWorksCountsAsOn() {
        // Settings → Tabs hides tabs but keeps their work running in the background.
        var prefs = Preferences()
        prefs.hiddenTabs = [.clipboard, .dev, .agents, .system, .notes, .mirror]
        #expect(FeatureArea.clipboard.isOn(in: prefs))
        #expect(FeatureArea.dev.isOn(in: prefs))
        #expect(FeatureArea.agents.isOn(in: prefs))
        #expect(FeatureArea.system.isOn(in: prefs))
        // So these choices aren't mistaken for Light, which watches nothing in the background.
        #expect(FeaturePreset.matching(prefs) != .light)

        // Off once nothing of it is left running.
        prefs.clipboardEnabled = false
        #expect(!FeatureArea.clipboard.isOn(in: prefs))
        prefs.disabledActivities = [.devServer]
        #expect(!FeatureArea.dev.isOn(in: prefs))
        // A hidden tab never counts as the last one showing.
        #expect(FeatureArea.notes.canTurnOff(in: prefs))
    }
}
