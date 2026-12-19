import Foundation
import Testing
@testable import SkyDockKit

@Suite struct FeatureAreaTests {
    @Test func savedSettingsWithoutTheseKeysHaveEverythingOn() {
        // Settings saved before Essentials decode to these defaults, so existing setups keep
        // every feature they had.
        let prefs = Preferences()
        #expect(FeatureArea.enabled(in: prefs) == Set(FeatureArea.allCases))
        #expect(FeaturePreset.matching(prefs) == .everything)
        #expect(Preferences.decode(Data("{}".utf8)) == prefs)
    }

    @Test func aNewInstallStartsWithEssentials() throws {
        let prefs = Preferences.newInstall
        #expect(FeaturePreset.matching(prefs) == .essentials)
        #expect(Set(prefs.visibleTabs) == [.home, .shelf, .clipboard, .timer, .agents])
        // The rest is off, work behind it included, and comes back with its switch.
        #expect(!prefs.isActivityEnabled(.devServer))
        #expect(!prefs.systemAlerts)
        #expect(prefs.clipboardEnabled && prefs.watchDownloads && prefs.agentUsageEnabled)
        #expect(prefs.isActivityEnabled(.hud) && prefs.isActivityEnabled(.charging))
        // Activities that belong to no feature stay on.
        #expect(prefs.isActivityEnabled(.notification) && prefs.isActivityEnabled(.task))
        // And it survives a save.
        #expect(try Preferences.decode(prefs.encoded()) == prefs)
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
        // Essentials leaves out the features that scan in the background.
        var essentials = Preferences()
        FeaturePreset.essentials.apply(to: &essentials)
        #expect(!essentials.systemAlerts && !essentials.isActivityEnabled(.devServer))
        #expect(essentials.visibleTabs.contains(.home))

        // Going back from Essentials to Everything restores every default.
        FeaturePreset.everything.apply(to: &essentials)
        #expect(essentials == Preferences())

        // One change after a preset makes it a custom choice.
        var custom = Preferences()
        FeaturePreset.developer.apply(to: &custom)
        FeatureArea.mirror.set(true, in: &custom)
        #expect(FeaturePreset.matching(custom) == nil)
    }

    @Test func aHiddenTabThatStillWorksCountsAsOn() {
        // A feature's options can hide its tab and keep its work running in the background.
        var prefs = Preferences()
        prefs.hiddenTabs = [.clipboard, .dev, .agents, .system, .notes, .mirror]
        #expect(FeatureArea.clipboard.isOn(in: prefs))
        #expect(FeatureArea.dev.isOn(in: prefs))
        #expect(FeatureArea.agents.isOn(in: prefs))
        #expect(FeatureArea.system.isOn(in: prefs))
        // So these choices read as Developer: only Notes and Mirror, which are nothing but
        // their tabs, went off.
        #expect(FeaturePreset.matching(prefs) == .developer)

        // Off once nothing of it is left running.
        prefs.clipboardEnabled = false
        #expect(!FeatureArea.clipboard.isOn(in: prefs))
        prefs.disabledActivities = [.devServer]
        #expect(!FeatureArea.dev.isOn(in: prefs))
        // A hidden tab never counts as the last one showing.
        #expect(FeatureArea.notes.canTurnOff(in: prefs))
    }
}
