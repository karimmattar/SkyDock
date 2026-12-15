import Foundation
import Testing
@testable import SkyDockKit

@Suite struct PreferencesTests {
    @Test func roundTrip() throws {
        var p = Preferences()
        p.hoverDelay = 0.5
        p.hiddenTabs = [.mirror, .notes]
        p.toggleHotkeyEnabled = false
        p.quickActions.append(QuickAction(title: "Deploy", symbol: "paperplane", kind: .shell, value: "make deploy"))
        let decoded = Preferences.decode(try p.encoded())
        #expect(decoded == p)
    }

    /// From 1.2 every part's color is built in. Settings saved with 1.1's accent color and
    /// artwork tint still load and keep everything else; the two old keys are dropped.
    @Test func settingsWithTheRemovedColorChoicesStillLoad() throws {
        let stored = #"{"accent":"mint","tintFromArtwork":false,"hoverDelay":0.8}"#
        let p = Preferences.decode(Data(stored.utf8))
        #expect(p.hoverDelay == 0.8)
        let saved = String(decoding: try p.encoded(), as: UTF8.self)
        #expect(!saved.contains("\"accent\""))
        #expect(!saved.contains("tintFromArtwork"))
    }

    @Test func missingKeysUseDefaults() {
        let stored = #"{"hoverDelay":0.9,"pomodoro":{"focusMinutes":50}}"#
        let p = Preferences.decode(Data(stored.utf8))
        #expect(p.hoverDelay == 0.9)
        #expect(p.pomodoro.focusMinutes == 50)
        #expect(p.pomodoro.shortBreakMinutes == 5)
        #expect(p.islandSize == .regular)
        #expect(p.quickActions == QuickAction.defaults)
    }

    /// Settings saved by 1.0 have none of 1.1's keys: they keep their Quick Actions (including
    /// ones 1.1 no longer ships) and pick up the new defaults.
    @Test func settingsFromAnOlderVersionKeepTheirActions() throws {
        var old = Preferences()
        old.quickActions = [QuickAction(title: "Sleep Display", symbol: "moon", kind: .shell, value: "pmset displaysleepnow")]
        old.hoverDelay = 0.7
        let newKeys: Set<String> = ["agentUsageEnabled", "agentLimitWarnings", "clipboardCleanLinks",
                                    "clipboardAutoClearMinutes", "clipboardClearOnLock", "systemAlerts",
                                    "commandBarHotkey", "commandBarHotkeyEnabled", "plainPasteHotkey",
                                    "plainPasteHotkeyEnabled"]
        let json = try #require(try JSONSerialization.jsonObject(with: old.encoded()) as? [String: Any])
        #expect(newKeys.isSubset(of: Set(json.keys)))
        let stored = try JSONSerialization.data(withJSONObject: json.filter { !newKeys.contains($0.key) })

        let p = Preferences.decode(stored)
        #expect(p.quickActions.map(\.title) == ["Sleep Display"])
        #expect(p.hoverDelay == 0.7)
        #expect(p.commandBarHotkeyEnabled && p.agentUsageEnabled && p.systemAlerts)
        #expect(!p.clipboardCleanLinks && !p.plainPasteHotkeyEnabled && p.clipboardAutoClearMinutes == 0)
    }

    @Test func invalidValuesAreDroppedIndividually() {
        let stored = #"{"islandSize":"gigantic","hoverDelay":0.4,"tabOrder":["home","bogus"],"unknownKey":1}"#
        let p = Preferences.decode(Data(stored.utf8))
        #expect(p.islandSize == .regular)
        #expect(p.hoverDelay == 0.4)
        #expect(p.tabOrder == DockTab.defaultOrder)
    }

    @Test func disabledHotkeySurvivesMigration() throws {
        var p = Preferences()
        p.toggleHotkeyEnabled = false
        // Simulate an older file that lacks a newer key.
        let json = String(decoding: try! p.encoded(), as: UTF8.self)
            .replacingOccurrences(of: ",\"watchDownloads\":true", with: "")
            .replacingOccurrences(of: "\"watchDownloads\":true,", with: "")
        #expect(!json.contains("watchDownloads"))
        #expect(!(Preferences.decode(Data(json.utf8)).toggleHotkeyEnabled))
    }

    @Test func garbageFallsBackToDefaults() {
        #expect(Preferences.decode(Data("nope".utf8)) == Preferences())
        #expect(Preferences.decode(Data()) == Preferences())
    }

    @Test func importRejectsFilesThatAreNotSkyDockSettings() {
        // Valid JSON, but nothing SkyDock knows: importing must not reset every setting.
        #expect(Preferences.decodeForImport(Data(#"{"name": "package", "version": "1.0.0"}"#.utf8)) == nil)
        #expect(Preferences.decodeForImport(Data("[1, 2, 3]".utf8)) == nil)
        #expect(Preferences.decodeForImport(Data("not json".utf8)) == nil)
        let imported = Preferences.decodeForImport(Data(#"{"hoverDelay": 0.5}"#.utf8))
        #expect(imported?.hoverDelay == 0.5)
    }

    @Test func visibleTabs() {
        var p = Preferences()
        p.tabOrder = [.dev, .home]
        p.hiddenTabs = [.mirror]
        #expect(Array(p.visibleTabs.prefix(2)) == [.dev, .home])
        #expect(!p.visibleTabs.contains(.mirror))
        #expect(Set(p.visibleTabs).count == (DockTab.allCases.count - 1))
        p.hiddenTabs = DockTab.allCases
        #expect(p.visibleTabs == [.home])
    }

    @Test func keyCombo() {
        let combo = KeyCombo(keyCode: 49, modifiers: KeyCombo.control | KeyCombo.option)
        #expect(combo.displayString == "⌃⌥Space")
        #expect(combo.isValid)
        #expect(!(KeyCombo(keyCode: 0, modifiers: KeyCombo.shift).isValid))
        #expect(KeyCombo(keyCode: 9, modifiers: KeyCombo.command | KeyCombo.shift).displayString == "⇧⌘V")
    }
}
