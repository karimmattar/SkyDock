import AppKit
import Combine
import EventKit
import SwiftUI
import SkyDockKit

struct CalendarEvent: Identifiable, Equatable {
    /// Unique per occurrence: every occurrence of a recurring event shares one EventKit
    /// identifier, so this adds the start time.
    let id: String
    /// EventKit's identifier, used to show the event in Calendar.
    var calendarID: String? = nil
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let color: Color
    let location: String?
    let meeting: MeetingLink?

    func isHappening(at now: Date = Date()) -> Bool { start <= now && end > now }
}

struct ReminderItem: Identifiable, Equatable {
    let id: String
    let title: String
    let due: Date?
    /// False for reminders due on a day with no time ("today"), which aren't late until the day ends.
    var dueHasTime = true
    let color: Color

    /// Late only once the due time has passed — or, for a date without a time, once that day is over.
    func isOverdue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let due else { return false }
        return dueHasTime ? due < now : due < calendar.startOfDay(for: now)
    }
}

/// Today's agenda, meeting links and due reminders from EventKit (iCloud, Google,
/// Exchange — whatever the user added to macOS Calendar).
final class CalendarService: ObservableObject {
    /// Set by `loadDemo()` for snapshot rendering, where live updates would replace the demo
    /// data with this Mac's own (its processes, disk, battery, meetings).
    var isShowingDemo = false
    @Published private(set) var events: [CalendarEvent] = []
    @Published private(set) var reminders: [ReminderItem] = []
    @Published private(set) var calendarAccess: Bool = false
    @Published private(set) var remindersAccess: Bool = false
    @Published private(set) var calendarStatusKnown = false

    private let store = EKEventStore()
    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var changeObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var meetingTimer: Timer?
    private var announcedMeetings = Set<String>()
    /// Events kept from one fetch (today and tomorrow).
    private static let maxEvents = 30

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
    }

    func start() {
        refreshAuthorization()
        changeObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.reload()
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
        // Timers count time awake, so one set before sleep fires late; check again on wake.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                         object: nil, queue: .main) { [weak self] _ in
            self?.scheduleMeetingCheck()
        }
        reload()
    }

    // MARK: Authorization

    static func isAuthorized(_ status: EKAuthorizationStatus) -> Bool {
        if #available(macOS 14.0, *) {
            return status == .fullAccess || status == .authorized
        }
        return status == .authorized
    }

    /// Calendar access was turned down: macOS won't ask again, only System Settings can change it.
    var calendarDenied: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .denied || status == .restricted
    }

    func refreshAuthorization() {
        calendarAccess = Self.isAuthorized(EKEventStore.authorizationStatus(for: .event))
        remindersAccess = Self.isAuthorized(EKEventStore.authorizationStatus(for: .reminder))
        calendarStatusKnown = EKEventStore.authorizationStatus(for: .event) != .notDetermined
    }

    /// `completion` runs on the main thread once the person has answered.
    func requestCalendarAccess(completion: (() -> Void)? = nil) {
        let done: (Bool, Error?) -> Void = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshAuthorization()
                self?.reload()
                completion?()
            }
        }
        if #available(macOS 14.0, *) {
            store.requestFullAccessToEvents(completion: done)
        } else {
            store.requestAccess(to: .event, completion: done)
        }
    }

    /// `completion` runs on the main thread once the person has answered.
    func requestRemindersAccess(completion: (() -> Void)? = nil) {
        let done: (Bool, Error?) -> Void = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshAuthorization()
                self?.reload()
                completion?()
            }
        }
        if #available(macOS 14.0, *) {
            store.requestFullAccessToReminders(completion: done)
        } else {
            store.requestAccess(to: .reminder, completion: done)
        }
    }

    // MARK: Loading

    func reload() {
        guard !isShowingDemo else { return }
        refreshAuthorization()
        if calendarAccess { loadEvents() } else { events = [] }
        if remindersAccess { loadReminders() } else { reminders = [] }
        scheduleMeetingCheck()
    }

    private func loadEvents() {
        let now = Date()
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 2, to: startOfDay) ?? now.addingTimeInterval(172_800)
        let predicate = store.predicateForEvents(withStart: startOfDay, end: end, calendars: nil)
        let fetched = store.events(matching: predicate)
            .filter { $0.status != .canceled && $0.endDate > now }
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .prefix(Self.maxEvents)
        events = fetched.map { event in
            let notes = event.notes.map { String($0.prefix(5000)) }
            let meeting = MeetingLinkDetector.detect(in: [event.url?.absoluteString, event.location, notes])
            let calendarID = event.eventIdentifier ?? event.calendarItemIdentifier
            return CalendarEvent(
                id: "\(calendarID)@\(Int(event.startDate.timeIntervalSince1970))",
                calendarID: calendarID,
                title: event.title ?? "Untitled",
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                color: Color(nsColor: event.calendar?.color ?? .systemBlue),
                location: event.location,
                meeting: meeting
            )
        }
    }

    private func loadReminders() {
        let calendar = Calendar.current
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: endOfToday, calendars: nil)
        store.fetchReminders(matching: predicate) { [weak self] result in
            let items = (result ?? [])
                .sorted { ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture) }
                .prefix(20)
                .map { reminder in
                    ReminderItem(id: reminder.calendarItemIdentifier, title: reminder.title ?? "Reminder",
                                 due: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
                                 dueHasTime: reminder.dueDateComponents?.hour != nil,
                                 color: Color(nsColor: reminder.calendar?.color ?? .systemOrange))
                }
            DispatchQueue.main.async { self?.reminders = Array(items) }
        }
    }

    func complete(_ reminder: ReminderItem) {
        guard let item = store.calendarItem(withIdentifier: reminder.id) as? EKReminder else { return }
        item.isCompleted = true
        do {
            try store.save(item, commit: true)
            reminders.removeAll { $0.id == reminder.id }
        } catch {
            Log.services.error("Could not complete reminder: \(error.localizedDescription)")
        }
    }

    func open(_ event: CalendarEvent) {
        // Opens Calendar.app at the event's day.
        let identifier = event.calendarID ?? event.id
        let encoded = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? identifier
        if let url = URL(string: "ical://ekevent/\(encoded)?method=show&options=more"), NSWorkspace.shared.open(url) { return }
        if let calendarApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: calendarApp, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func join(_ event: CalendarEvent) {
        guard let url = event.meeting?.url else { return }
        NSWorkspace.shared.open(url)
    }

    var upcoming: [CalendarEvent] {
        let now = Date()
        return events.filter { !$0.isAllDay && $0.end > now }
    }

    var nextEvent: CalendarEvent? { upcoming.first }

    // MARK: Meeting activities

    /// Updates the meeting heads-up and sets a timer for the next moment it changes. The timer
    /// never fetches from EventKit: events are reloaded when the calendar changes
    /// (`EKEventStoreChanged`) or the day does.
    private func scheduleMeetingCheck() {
        meetingTimer?.invalidate()
        meetingTimer = nil
        let showingCountdown = updateMeetingActivity()
        let now = Date()
        let lead = TimeInterval(max(0, settings.prefs.meetingLeadMinutes) * 60)
        // Wake exactly when something changes: lead time, start, or end of the next event.
        // Calendar edits arrive through EKEventStoreChanged and a new day through
        // NSCalendarDayChanged, so nothing else needs polling.
        let candidates = upcoming.prefix(3).flatMap { [$0.start.addingTimeInterval(-lead), $0.start, $0.end] }
            .filter { $0 > now }
        guard let next = candidates.min() else { return }
        // Only while the countdown ("in 4m") shows does its text need refreshing every minute.
        let fireDate = showingCountdown ? min(next, now.addingTimeInterval(60)) : next
        let timer = Timer(fire: fireDate.addingTimeInterval(0.5), interval: 0, repeats: false) { [weak self] _ in
            guard let self else { return }
            // A full list (see `loadEvents`) may hide later events until earlier ones are gone.
            if self.events.count >= Self.maxEvents { self.reload() } else { self.scheduleMeetingCheck() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meetingTimer = timer
    }

    /// Shows or removes the meeting heads-up. Returns whether one is showing.
    @discardableResult
    private func updateMeetingActivity() -> Bool {
        let now = Date()
        let lead = TimeInterval(max(0, settings.prefs.meetingLeadMinutes) * 60)
        // Forget announcements of meetings that are over, so the set can't grow forever.
        announcedMeetings.formIntersection(upcoming.map(\.id))
        guard let event = upcoming.first(where: { $0.start.addingTimeInterval(-lead) <= now && $0.start.addingTimeInterval(300) > now }) else {
            activities.removeAll(kind: .meeting)
            return false
        }
        let startsIn = event.start.timeIntervalSince(now)
        let text = startsIn > 30 ? "in \(Int((startsIn / 60).rounded(.up)))m" : "now"
        activities.set(LiveActivity(id: "meeting", kind: .meeting,
                                    leading: .symbol(event.meeting == nil ? "calendar" : "video.fill", event.color),
                                    trailing: .text(text, event.color), title: event.title,
                                    subtitle: event.meeting?.service.displayName, tab: .home))
        if startsIn <= 60, !announcedMeetings.contains(event.id), settings.prefs.isActivityEnabled(.meeting) {
            announcedMeetings.insert(event.id)
            activities.post(Banner(key: "meeting", leading: .symbol("video.fill", event.color), title: event.title,
                                   body: event.meeting.map { "Starting now · \($0.service.displayName)" } ?? "Starting now",
                                   duration: 12, actionTitle: event.meeting == nil ? nil : "Join",
                                   action: event.meeting.map { .openURL($0.url) }))
            Feedback.sound("Glass", enabled: settings.prefs.soundEffects)
        }
        return true
    }
}

// MARK: - Demo data (snapshot rendering only)

extension CalendarService {
    /// Shows the meeting heads-up for a demo meeting starting in `seconds` (a banner with Join
    /// when it's a minute away or less).
    func demoMeeting(startingIn seconds: TimeInterval) {
        let start = Date().addingTimeInterval(seconds)
        events = [CalendarEvent(id: "demo-\(Int(seconds))", title: "Design review", start: start,
                                end: start.addingTimeInterval(1800), isAllDay: false, color: .purple, location: nil,
                                meeting: MeetingLink(service: .zoom, url: URL(string: "https://zoom.us/j/123456789")!))]
        updateMeetingActivity()
    }

    func loadDemo() {
        isShowingDemo = true
        let now = Date()
        calendarAccess = true
        remindersAccess = true
        calendarStatusKnown = true
        events = [
            CalendarEvent(id: "1", title: "Design review", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(1200),
                          isAllDay: false, color: .purple, location: nil,
                          meeting: MeetingLink(service: .googleMeet, url: URL(string: "https://meet.google.com/abc-defg-hij")!)),
            CalendarEvent(id: "2", title: "1:1 with Sam", start: now.addingTimeInterval(3600), end: now.addingTimeInterval(5400),
                          isAllDay: false, color: .blue, location: nil,
                          meeting: MeetingLink(service: .zoom, url: URL(string: "https://zoom.us/j/123456789")!)),
        ]
        reminders = [ReminderItem(id: "r1", title: "Ship SkyDock release notes", due: now.addingTimeInterval(3 * 3600), color: .orange)]
    }
}
