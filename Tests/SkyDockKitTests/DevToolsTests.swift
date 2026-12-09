import Foundation
import Testing
@testable import SkyDockKit

@Suite struct LsofParserTests {
    @Test func parsesListeningSockets() {
        let output = """
        p812
        cControlCenter
        Lkarim
        f9
        n*:7000
        f10
        n*:5000
        p4242
        cnode
        Lkarim
        f23
        n127.0.0.1:5173
        f24
        n[::1]:5173
        p999
        cpostgres
        Lkarim
        f7
        n*:5432
        f8
        n127.0.0.1:5432->127.0.0.1:60000
        """
        let ports = LsofParser.parse(output)
        #expect(ports.map(\.port) == [5000, 5173, 5432, 7000])
        let vite = ports.first { $0.port == 5173 }!
        #expect(vite.pid == 4242)
        #expect(vite.command == "node")
        #expect(!vite.isExposed)
        #expect(vite.serviceHint == "Node.js")
        #expect(vite.localURL?.absoluteString == "http://localhost:5173")
        let pg = ports.first { $0.port == 5432 }!
        #expect(pg.isExposed)
        #expect(pg.serviceHint == "PostgreSQL")
        #expect(ports.first { $0.port == 7000 }!.isSystemService)
    }

    @Test func ignoresGarbage() {
        #expect(LsofParser.parse("").count == 0)
        #expect(LsofParser.parse("p1\ncfoo\nnlocalhost:notaport\nn*:0\n").count == 0)
    }
}

@Suite struct SSHConfigTests {
    @Test func parsesHostsAndIncludes() {
        let config = """
        # comment
        Host *
          ServerAliveInterval 60
        Host prod prod-alias
          HostName 10.0.0.5
          User deploy
          Port 2222
        Host gh
          HostName=github.com
          User git
        Host !blocked *.internal
          User nobody
        Include config.d/*
        """
        let hosts = SSHConfigParser.parse(config) { pattern in
            pattern == "config.d/*" ? ["Host box\n  HostName box.local"] : []
        }
        #expect(hosts.map(\.alias) == ["prod", "prod-alias", "gh", "box"])
        #expect(hosts[0].detail == "deploy@10.0.0.5:2222")
        #expect(hosts[1].detail == "deploy@10.0.0.5:2222")
        #expect(hosts[2].detail == "git@github.com")
        #expect(hosts[3].detail == "box.local")
    }

    @Test func firstValueWins() {
        let hosts = SSHConfigParser.parse("Host a\n User one\n User two\n")
        #expect(hosts.first?.user == "one")
    }
}

@Suite struct MeetingLinkTests {
    @Test func detectsServices() {
        let cases: [(String, MeetingService)] = [
            ("Join: https://us02web.zoom.us/j/123456789?pwd=abc.", .zoom),
            ("meet.google.com/abc-defg-hij", .googleMeet),
            ("<https://teams.microsoft.com/l/meetup-join/19%3ameeting_x/0?context=y>", .teams),
            ("https://acme.webex.com/acme/j.php?MTID=m123", .webex),
            ("https://facetime.apple.com/join#v=1&p=abc", .facetime),
            ("https://meet.jit.si/SkyDockStandup", .jitsi),
            ("https://app.slack.com/huddle/T123/C456", .slack),
        ]
        for (text, service) in cases {
            #expect(MeetingLinkDetector.detect(in: text)?.service == service, "\(text)")
        }
    }

    @Test func prefersEarliestAndCleansPunctuation() {
        let text = "Backup: https://meet.google.com/aaa-bbbb-ccc, main https://zoom.us/j/1"
        let link = MeetingLinkDetector.detect(in: text)
        #expect(link?.service == .googleMeet)
        #expect(link?.url.absoluteString == "https://meet.google.com/aaa-bbbb-ccc")
    }

    @Test func searchesInOrderAndReturnsNilWhenAbsent() {
        #expect(MeetingLinkDetector.detect(in: "Room 4B, bring snacks") == nil)
        let link = MeetingLinkDetector.detect(in: [nil, "Room 4B", "notes https://zoom.us/my/karim"])
        #expect(link?.service == .zoom)
    }
}

@Suite struct TimerTests {
    @Test func durationParsing() {
        #expect(DurationParser.seconds(from: "25m") == 1500)
        #expect(DurationParser.seconds(from: "1h30m") == 5400)
        #expect(DurationParser.seconds(from: "1h 30m 15s") == 5415)
        #expect(DurationParser.seconds(from: "90s") == 90)
        #expect(DurationParser.seconds(from: "1.5h") == 5400)
        #expect(DurationParser.seconds(from: "5:00") == 300)
        #expect(DurationParser.seconds(from: "1:02:03") == 3723)
        #expect(DurationParser.seconds(from: "10") == 600)
        #expect(DurationParser.seconds(from: "2 minutes") == 120)
        #expect(DurationParser.seconds(from: "") == nil)
        #expect(DurationParser.seconds(from: "0") == nil)
        #expect(DurationParser.seconds(from: "soon") == nil)
        #expect(DurationParser.seconds(from: "5x") == nil)
        #expect(DurationParser.seconds(from: "5m3") == nil)
    }

    @Test func countdownPauseResumeExtend() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var c = Countdown(label: "Tea", duration: 300, start: t0)
        #expect(c.remaining(at: t0.addingTimeInterval(100)) == 200)
        #expect(abs(c.progress(at: t0.addingTimeInterval(150)) - 0.5) < 0.0001)
        c.pause(at: t0.addingTimeInterval(100))
        #expect(c.isPaused)
        #expect(c.remaining(at: t0.addingTimeInterval(1000)) == 200)
        #expect(!c.isFinished(at: t0.addingTimeInterval(1000)))
        c.resume(at: t0.addingTimeInterval(1000))
        #expect(c.remaining(at: t0.addingTimeInterval(1100)) == 100)
        let extended = c.extended(by: 60, at: t0.addingTimeInterval(1100))
        #expect(extended.remaining(at: t0.addingTimeInterval(1100)) == 160)
        #expect(extended.id == c.id)
        #expect(c.isFinished(at: t0.addingTimeInterval(1300)))
    }

    @Test func pomodoroCycle() {
        var p = PomodoroState(config: PomodoroConfig(focusMinutes: 25, shortBreakMinutes: 5, longBreakMinutes: 15, sessionsBeforeLongBreak: 2))
        #expect(p.phase == .focus)
        #expect(p.currentDuration == 1500)
        #expect(p.advance() == .shortBreak)
        #expect(p.advance() == .focus)
        #expect(p.advance() == .longBreak)
        #expect(p.currentDuration == 900)
        #expect(p.advance() == .focus)
        #expect(p.completedFocusSessions == 0)
    }
}

@Suite struct GeometryTests {
    @Test func hardwareNotch() {
        // 14" MacBook Pro: 1512×982 points, notch ≈ 185×32.
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let g = NotchGeometry.make(screenFrame: frame, safeAreaTop: 32, auxiliaryLeftWidth: 663.5,
                                   auxiliaryRightWidth: 663.5, menuBarHeight: 32)
        #expect(g.hasHardwareNotch)
        #expect(g.notchRect.width == 185)
        #expect(g.notchRect.minY == 950)
        #expect(g.notchRect.midX == 756)
        let window = g.windowFrame(for: CGSize(width: 600, height: 220))
        #expect(window.midX == 756)
        #expect(window.maxY == 982)
    }

    @Test func virtualNotchOnExternalDisplay() {
        let frame = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        let g = NotchGeometry.make(screenFrame: frame, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                   auxiliaryRightWidth: nil, menuBarHeight: 25)
        #expect(!g.hasHardwareNotch)
        #expect(g.notchRect.midX == frame.midX)
        #expect(g.notchRect.maxY == frame.maxY)
        #expect(g.notchRect.height == 25)
    }

    @Test func windowStaysOnScreen() {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let g = NotchGeometry.make(screenFrame: frame, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                   auxiliaryRightWidth: nil, menuBarHeight: 24)
        let window = g.windowFrame(for: CGSize(width: 600, height: 100))
        #expect(window.minX == 0)
        #expect(notchContains(g.hoverRect(for: CGSize(width: 100, height: 24)), CGPoint(x: 200, y: 300)))
    }
}

@Suite struct FormattingTests {
    @Test func formats() {
        #expect(Format.bytes(512) == "512 B")
        #expect(Format.bytes(1_234_000) == "1.2 MB")
        #expect(Format.bytes(512_000_000_000) == "512 GB")
        #expect(Format.rate(2_500) == "2.5 KB/s")
        #expect(Format.clock(65) == "1:05")
        #expect(Format.clock(3723) == "1:02:03")
        #expect(Format.clock(0.2) == "0:01")
        #expect(Format.duration(42) == "42s")
        #expect(Format.duration(185) == "3m 05s")
        #expect(Format.duration(7800) == "2h 10m")
        let now = Date(timeIntervalSince1970: 0)
        #expect(Format.relative(from: now, to: now.addingTimeInterval(300)) == "in 5 min")
        #expect(Format.relative(from: now, to: now.addingTimeInterval(-4800)) == "1 h 20 min ago")
        #expect(Format.relative(from: now, to: now.addingTimeInterval(10)) == "now")
        #expect(Format.percent(0.426) == "43%")
    }

    @Test func fuzzyMatching() {
        #expect(FuzzyMatcher.score("gco", in: "git checkout") != nil)
        #expect(FuzzyMatcher.score("xyz", in: "git checkout") == nil)
        #expect(FuzzyMatcher.score("check", in: "git checkout")! > FuzzyMatcher.score("gcht", in: "git checkout")!)
        #expect(FuzzyMatcher.score("", in: "anything") == 0)
    }

    @Test func semanticVersions() {
        #expect(SemanticVersion("1.0.0")! < SemanticVersion("v1.0.1")!)
        #expect(SemanticVersion("1.9")! < SemanticVersion("1.10")!)
        #expect(SemanticVersion("2.0.0-beta.2")! < SemanticVersion("2.0.0-beta.10")!)
        #expect(SemanticVersion("2.0.0-rc.1")! < SemanticVersion("2.0.0")!)
        #expect(SemanticVersion("v3") == SemanticVersion("3.0.0"))
        #expect(SemanticVersion("latest") == nil)
    }
}
