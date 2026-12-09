import Foundation

/// A video-call link found in a calendar event.
public struct MeetingLink: Equatable {
    public let service: MeetingService
    public let url: URL

    public init(service: MeetingService, url: URL) {
        self.service = service
        self.url = url
    }
}

public enum MeetingService: String, CaseIterable {
    case zoom, googleMeet, teams, webex, facetime, slack, whereby, around, jitsi, chime, gotomeeting, bluejeans, discord, other

    public var displayName: String {
        switch self {
        case .zoom: return "Zoom"
        case .googleMeet: return "Google Meet"
        case .teams: return "Microsoft Teams"
        case .webex: return "Webex"
        case .facetime: return "FaceTime"
        case .slack: return "Slack Huddle"
        case .whereby: return "Whereby"
        case .around: return "Around"
        case .jitsi: return "Jitsi"
        case .chime: return "Amazon Chime"
        case .gotomeeting: return "GoTo Meeting"
        case .bluejeans: return "BlueJeans"
        case .discord: return "Discord"
        case .other: return "Meeting"
        }
    }
}

public enum MeetingLinkDetector {
    private static let patterns: [(MeetingService, String)] = [
        (.zoom, #"(?:https?://)?(?:[a-z0-9-]+\.)?zoom\.(?:us|com)/(?:j|my|w|s|wc/join)/[^\s<>"')\]]+"#),
        (.zoom, #"zoommtg://[^\s<>"')\]]+"#),
        (.googleMeet, #"(?:https?://)?meet\.google\.com/[a-z]{3,4}-[a-z]{4}-[a-z]{3,4}(?:\?[^\s<>"')\]]*)?"#),
        (.teams, #"https?://teams\.(?:microsoft|live)\.com/(?:l/meetup-join|meet)/[^\s<>"')\]]+"#),
        (.webex, #"https?://(?:[a-z0-9-]+\.)?webex\.com/(?:[a-z0-9-]+/)?(?:j\.php|meet|join|wbxmjs)[^\s<>"')\]]*"#),
        (.facetime, #"https?://facetime\.apple\.com/join[^\s<>"')\]]+"#),
        (.slack, #"https?://app\.slack\.com/huddle/[^\s<>"')\]]+"#),
        (.whereby, #"https?://(?:[a-z0-9-]+\.)?whereby\.com/[^\s<>"')\]]+"#),
        (.around, #"https?://(?:meet\.)?around\.co/r/[^\s<>"')\]]+"#),
        (.jitsi, #"https?://meet\.jit\.si/[^\s<>"')\]]+"#),
        (.chime, #"https?://(?:app\.)?chime\.aws/[^\s<>"')\]]+"#),
        (.gotomeeting, #"https?://(?:global\.gotomeeting\.com/join|meet\.goto\.com)/[^\s<>"')\]]+"#),
        (.bluejeans, #"https?://(?:[a-z0-9-]+\.)?bluejeans\.com/[0-9][^\s<>"')\]]*"#),
        (.discord, #"https?://discord\.(?:gg|com/channels)/[^\s<>"')\]]+"#),
    ]

    private static let compiled: [(MeetingService, NSRegularExpression)] = patterns.compactMap { service, pattern in
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        return (service, regex)
    }

    /// Finds the first meeting link in the given texts, searched in order (event URL, location, notes).
    public static func detect(in texts: [String?]) -> MeetingLink? {
        for case let text? in texts where !text.isEmpty {
            if let link = detect(in: text) { return link }
        }
        return nil
    }

    public static func detect(in text: String) -> MeetingLink? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var best: (location: Int, link: MeetingLink)?
        for (service, regex) in compiled {
            guard let match = regex.firstMatch(in: text, options: [], range: range),
                  let r = Range(match.range, in: text) else { continue }
            var raw = String(text[r])
            while let last = raw.last, ".,;:".contains(last) { raw.removeLast() }
            if !raw.lowercased().hasPrefix("http") && !raw.contains("://") { raw = "https://" + raw }
            guard let url = URL(string: raw) else { continue }
            if best == nil || match.range.location < best!.location {
                best = (match.range.location, MeetingLink(service: service, url: url))
            }
        }
        return best?.link
    }
}
