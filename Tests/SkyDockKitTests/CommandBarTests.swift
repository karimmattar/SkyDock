import Foundation
import Testing
@testable import SkyDockKit

/// The Command Bar's calculator, unit conversion and ranking.
@Suite struct CommandBarTests {
    @Test func evaluatesArithmetic() {
        #expect(Calculator.evaluate("2+3*4") == 14)
        #expect(Calculator.evaluate("(2+3)*4") == 20)
        #expect(Calculator.evaluate("2^3^2") == 512)
        #expect(Calculator.evaluate("-2^2") == -4)
        #expect(Calculator.evaluate("10 % 4") == 2)
        #expect(Calculator.evaluate("7 ÷ 2") == 3.5)
        #expect(Calculator.evaluate("3 × 4") == 12)
        #expect(Calculator.evaluate("2(3+4)") == 14)
        #expect(Calculator.evaluate("sqrt(16) + abs(-2)") == 6)
        #expect(Calculator.evaluate("1_000 * 3") == 3000)
        #expect(Calculator.evaluate("1.5e3 / 3") == 500)
        #expect(Calculator.evaluate("= 1 + 1") == 2)
        #expect(abs(Calculator.evaluate("2pi")! - 2 * Double.pi) < 1e-12)
    }

    @Test func refusesWhatIsNotArithmetic() {
        #expect(Calculator.evaluate("42") == nil)          // a bare number is a search, not a sum
        #expect(Calculator.evaluate("safari") == nil)
        #expect(Calculator.evaluate("1/0") == nil)
        #expect(Calculator.evaluate("2 +") == nil)
        #expect(Calculator.evaluate("(1+2") == nil)
        #expect(Calculator.evaluate("rm -rf") == nil)
        #expect(Calculator.evaluate(String(repeating: "(", count: 500) + "1" + String(repeating: ")", count: 500)) == nil)
        #expect(Calculator.evaluate(String(repeating: "-", count: 150) + "1") == nil)
        #expect(Calculator.evaluate("sqrt(-1)") == nil)
    }

    @Test func formatsResults() {
        #expect(Calculator.format(14) == "14")
        #expect(Calculator.format(3.5) == "3.5")
        #expect(Calculator.format(1.0 / 3.0) == "0.3333333333")
        #expect(Calculator.format(-0.25) == "-0.25")
        #expect(Calculator.format(2e21) == "2e+21")
    }

    @Test func convertsUnits() throws {
        #expect(UnitConversion.convert("10 km to mi")?.text == "6.2137 mi")
        #expect(UnitConversion.convert("72f in c")?.text == "22.2222 °C")
        #expect(UnitConversion.convert("-40 °C to F")?.text == "-40 °F")
        #expect(UnitConversion.convert("1.5 GB to MB")?.text == "1500 MB")
        #expect(UnitConversion.convert("1 GiB to MB")?.text == "1073.7418 MB")
        #expect(UnitConversion.convert("90 min to h")?.text == "1.5 h")
        #expect(UnitConversion.convert("10 cm in in")?.text == "3.937 in")
        #expect(UnitConversion.convert("100 km/h to mph")?.text == "62.1371 mph")
        #expect(UnitConversion.convert("1,000 g as lb")?.text == "2.2046 lb")
        #expect(try #require(UnitConversion.convert("0 k to c")).value == -273.15)
    }

    @Test func refusesMismatchedOrUnknownUnits() {
        #expect(UnitConversion.convert("10 km to kg") == nil)
        #expect(UnitConversion.convert("10 parsecs to km") == nil)
        #expect(UnitConversion.convert("km to mi") == nil)
        #expect(UnitConversion.convert("open safari") == nil)
        #expect(UnitConversion.convert("go to work") == nil)
    }

    @Test func ranksPrefixAboveWordAboveFuzzy() throws {
        let exact = try #require(CommandBarRanking.score(query: "notes", title: "Notes"))
        let prefix = try #require(CommandBarRanking.score(query: "not", title: "Notes"))
        let word = try #require(CommandBarRanking.score(query: "not", title: "Open Notes"))
        let fuzzy = try #require(CommandBarRanking.score(query: "nts", title: "Notes"))
        #expect(exact > prefix)
        #expect(prefix > word)
        #expect(word > fuzzy)
        #expect(CommandBarRanking.score(query: "xyz", title: "Notes") == nil)
        #expect(CommandBarRanking.score(query: "no", title: "Open Home") == nil)   // too short to match scattered letters
        #expect(CommandBarRanking.score(query: "dark", title: "Appearance", keywords: ["dark mode"]) != nil)
        #expect(CommandBarRanking.score(query: "", title: "Anything") == 0)
    }
}

/// Removing tracking parameters from links.
@Suite struct LinkCleanerTests {
    @Test func removesOnlyTrackers() {
        #expect(LinkCleaner.clean("https://example.com/a?utm_source=x&id=42&fbclid=abc#top") == "https://example.com/a?id=42#top")
        #expect(LinkCleaner.clean("https://shop.example/p?gclid=1&UTM_Campaign=2") == "https://shop.example/p")
        #expect(LinkCleaner.clean("https://open.spotify.com/track/1?si=abc") == "https://open.spotify.com/track/1")
    }

    @Test func leavesCleanAndNonWebLinksAlone() {
        #expect(LinkCleaner.clean("https://example.com/search?q=swift&page=2") == nil)
        #expect(LinkCleaner.clean("https://example.com/") == nil)
        #expect(LinkCleaner.clean("ftp://example.com/file?utm_source=x") == nil)
        #expect(LinkCleaner.clean("not a link") == nil)
    }

    @Test func transformReportsNonLinks() throws {
        #expect(try TextTransform.cleanURL.apply(" https://a.example/?utm_medium=mail&x=1 ") == "https://a.example/?x=1")
        #expect(throws: TransformError.self) { try TextTransform.cleanURL.apply("hello") }
    }
}
