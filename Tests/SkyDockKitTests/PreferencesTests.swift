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

    @Test func accentChoices() {
        #expect(Preferences().accent == .sky)
        #expect(AccentChoice.allCases.first == .system)
        #expect(AccentChoice.system.title == "System")
        #expect(Preferences.decode(Data(#"{"accent":"system"}"#.utf8)).accent == .system)
        #expect(Preferences.decode(Data(#"{"accent":"mint"}"#.utf8)).accent == .mint)
    }

    @Test func islandMaterial() {
        // Settings saved before the option existed get the new glass look; a choice sticks.
        #expect(Preferences().islandMaterial == .glass)
        #expect(Preferences.decode(Data(#"{"hoverDelay":0.4}"#.utf8)).islandMaterial == .glass)
        #expect(Preferences.decode(Data(#"{"islandMaterial":"black"}"#.utf8)).islandMaterial == .black)
        #expect(Preferences.decode(Data(#"{"islandMaterial":"chrome"}"#.utf8)).islandMaterial == .glass)
        #expect(IslandMaterial.glass.title == "Liquid Glass")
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
