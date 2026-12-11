// Moves the pointer back and forth across the middle of the main display for a number of
// seconds (default 10), like a person crossing the screen with a trackpad, by posting
// mouse-moved events at about 120 per second. Used by scripts/measure-performance.sh to
// measure what pointer tracking costs SkyDock.
//
// Prints "moved" when the events reached the system, or "blocked" when this process may not
// post events (macOS asks for Accessibility permission for that).
//
//   swiftc -O scripts/perf/pointer-sweep.swift -o pointer-sweep && ./pointer-sweep 10
import CoreGraphics
import Foundation

let seconds = CommandLine.arguments.dropFirst().first.flatMap(Double.init) ?? 10
let bounds = CGDisplayBounds(CGMainDisplayID())
let y = bounds.midY
let source = CGEventSource(stateID: .hidSystemState)
var x = bounds.minX + 60
var step: CGFloat = 14
var last = CGPoint(x: x, y: y)
let start = Date()
while Date().timeIntervalSince(start) < seconds {
    x += step
    if x > bounds.maxX - 60 || x < bounds.minX + 60 { step = -step }
    last = CGPoint(x: x, y: y)
    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: last, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    usleep(8_000)
}
usleep(100_000)
let now = CGEvent(source: nil)?.location ?? .zero
print(abs(now.x - last.x) < 2 && abs(now.y - last.y) < 2 ? "moved" : "blocked")
