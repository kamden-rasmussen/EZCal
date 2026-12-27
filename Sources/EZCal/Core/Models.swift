import Foundation
import SwiftUI

struct Account: Codable, Identifiable, Hashable, Sendable {
    var id: String { email }
    var email: String
    var name: String?
}

/// Anything that produces events: one of your own Google calendars, or a coworker's calendar.
struct Source: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case calendar, person }

    var id: String
    var accountId: String
    var calendarId: String
    var name: String
    var colorHex: String
    var kind: Kind
    var accessRole: String = "reader"

    var canWrite: Bool { accessRole == "owner" || accessRole == "writer" }
    /// A calendar the user owns, as opposed to one they follow: a coworker overlay, a read-only/shared
    /// (reader, writer, freeBusyReader) calendar or an .ics subscription.
    var isOwned: Bool { kind == .calendar && !isICS && accessRole == "owner" }
    var color: Color { Color(hex: colorHex) }
    /// Calendars that come from macOS (iCloud etc.) via EventKit rather than the Google API.
    var isEventKit: Bool { id.hasPrefix("ek|") }
    /// Read-only .ics URL subscriptions (see `ICSSubscription`).
    var isICS: Bool { id.hasPrefix("ics|") }
    var groupTitle: String { accountId.hasPrefix("ek:") ? String(accountId.dropFirst(3)) : accountId }

    var initials: String {
        let parts = name.split(separator: " ").prefix(2).compactMap { $0.first }
        let s = String(parts).uppercased()
        return s.isEmpty ? String(name.prefix(1)).uppercased() : s
    }

    static func calendarID(account: String, calendar: String) -> String { "cal|\(account)|\(calendar)" }
    static func personID(account: String, email: String) -> String { "person|\(account)|\(email.lowercased())" }
}

enum PersonAccess: Sendable {
    case unknown
    case full       // we can read event details
    case busyOnly   // only free/busy is visible
    case none       // nothing visible
}

enum RSVPStatus: Sendable {
    case none, accepted, needsAction, tentative, declined

    var label: String? {
        switch self {
        case .needsAction: return "Not responded"
        case .tentative: return "Maybe"
        case .declined: return "Declined"
        default: return nil
        }
    }
}

struct Attendee: Hashable, Sendable {
    var email: String
    var name: String?
    var response: String = "needsAction"   // needsAction, accepted, declined, tentative
    var isSelf = false
    var isOrganizer = false
    var isResource = false
    var isOptional = false

    var display: String { (name?.isEmpty == false ? name! : email) }
}

/// Google Calendar's per-event `visibility` field. `.private` hides an event's details from anyone
/// but the owner (others see only a "Busy" block). EventKit/iCloud has no equivalent.
enum EventVisibility: String, Codable, CaseIterable, Identifiable, Sendable {
    case `default`, `public`, `private`

    var id: String { rawValue }
    var label: String {
        switch self {
        case .default: return "Default visibility"
        case .public: return "Public"
        case .private: return "Private"
        }
    }

    /// Lenient decoding of the API's string: unknown values (e.g. `confidential`, which Google
    /// reserves for legacy imports) are treated as private so nothing leaks.
    init(apiValue: String?) {
        switch apiValue {
        case nil, "default"?: self = .default
        case "public"?: self = .public
        default: self = .private
        }
    }
}

struct CalEvent: Identifiable, Hashable, Sendable {
    var id: String
    var eventId: String
    var sourceId: String
    var calendarId: String
    var accountId: String
    var uid: String
    var title: String
    var start: Date
    var end: Date            // exclusive for all-day events
    var isAllDay: Bool
    var location: String
    var notes: String
    var attendees: [Attendee]
    var htmlLink: URL?
    var meetingURL: URL?
    var colorHex: String
    var sourceName: String
    var ownerName: String?   // set for coworker overlay events
    var isOverlay: Bool
    var canEdit: Bool
    var isBusyOnly: Bool
    var isRecurring: Bool
    /// Google's id for the recurring event's master/series (nil for a non-recurring event, or an
    /// EventKit one — EventKit doesn't distinguish instance vs. series ids the way Google does).
    var recurringEventId: String? = nil
    var visibility: EventVisibility = .default
    /// Google-only. False when someone else organized the event; then what we may change depends on
    /// the organizer's guest permissions below. Non-Google events keep the permissive defaults.
    var isOrganizer: Bool = true
    var guestsCanModify: Bool = false
    var guestsCanInviteOthers: Bool = true
    var zoomMeetingID: String?
    var isTentative: Bool
    var isDeclined: Bool
    /// Alerts as minutes before the start (issue #131). nil = the calendar's default alerts (Google
    /// `useDefault`), or unknown for sources that don't expose alerts.
    var alertMinutes: [Int]? = nil
    /// Position of this event's calendar in the sidebar order (0 = top). Stamped by `CalendarStore.rebuildDisplay()`;
    /// `EventGrouping` uses it to put the highest calendar's copy on the front of a stack.
    var sourceRank: Int = .max
    /// The event's calendar is one the user owns (`Source.isOwned`). False for followed calendars even when they
    /// aren't overlays (shared or read-only calendars). Use `isOwn` to decide defaults.
    var isOwnCalendar: Bool = true
    /// On the user's own calendar, not one they merely follow. What default picks (J, the menu bar, the initial
    /// keyboard focus) should prefer; an explicit selection ignores this.
    var isOwn: Bool { isOwnCalendar && !isOverlay && !isBusyOnly && !isICS }

    /// May change the event's own fields (title, time, ...), as opposed to only its guest list.
    var canModify: Bool { canEdit && (isOrganizer || guestsCanModify) }
    /// A guest on someone else's event who may add people but nothing else.
    var isGuestInviteOnly: Bool { canEdit && !canModify && guestsCanInviteOthers }
    /// Google events whose guest list we may add to (from the detail panel's quick-add field).
    var canAddGuests: Bool { !isEventKit && !isICS && !isOverlay && !isBusyOnly && (canModify || isGuestInviteOnly) }

    var color: Color { Color(hex: colorHex) }
    var isEventKit: Bool { sourceId.hasPrefix("ek|") }
    var isICS: Bool { sourceId.hasPrefix("ics|") }
    var meetingProvider: MeetingProvider? { meetingURL.map(MeetingProvider.init(url:)) }
    var selfAttendee: Attendee? { attendees.first { $0.isSelf } }
    /// Your RSVP, for styling. `.none` for events with no invitation to answer (your own, coworker overlays, busy blocks).
    var rsvp: RSVPStatus {
        guard !isOverlay, !isBusyOnly, let r = selfAttendee?.response else { return .none }
        switch r {
        case "needsAction": return .needsAction
        case "tentative": return .tentative
        case "declined": return .declined
        default: return .accepted
        }
    }
    /// Marked private, so others only see it as "Busy". Shown with a lock to the owner.
    var isPrivate: Bool { visibility == .private }

    /// How long before a meeting starts it counts as joinable, and takes over as "the" next meeting.
    static let joinLead: TimeInterval = 600

    /// The meeting the menu bar, J and the initial keyboard focus should point at. Normally the first event that
    /// hasn't ended; but once a video meeting is within `lead` of starting, it takes over from one already under
    /// way (back-to-backs), so J joins what's next rather than what you're leaving.
    static func nextMeeting(in allEvents: [CalEvent], now: Date = Date(), lead: TimeInterval = joinLead) -> CalEvent? {
        let events = allEvents.filter(\.isOwn)
        guard let current = events.first(where: { $0.end > now }) else { return nil }
        guard current.start <= now,
              let soon = events.first(where: { $0.start > now && $0.start <= now.addingTimeInterval(lead) && $0.meetingURL != nil })
        else { return current }
        return soon
    }

    /// What J should join (own calendars only; followed calendars never supply a default): the `nextMeeting` among events that actually have a video link (an all-day event or a
    /// call-less block that hasn't ended must not shadow a meeting that is under way, #212), plus any other video
    /// meeting that starts at the same time, so the caller can ask which one. Copies of one meeting that sit on several
    /// calendars share a link and count once. One entry means no ambiguity; empty means nothing to join.
    static func joinCandidates(in events: [CalEvent], now: Date = Date(), lead: TimeInterval = joinLead) -> [CalEvent] {
        let video = events.filter { $0.isOwn && $0.meetingURL != nil && $0.end > now && !$0.isAllDay }
        guard let pick = nextMeeting(in: video, now: now, lead: lead) else { return [] }
        var seen = Set<URL>()
        return video.filter { $0.id == pick.id || abs($0.start.timeIntervalSince(pick.start)) < 60 }
            .sorted { $0.id == pick.id && $1.id != pick.id }
            .filter { seen.insert($0.meetingURL!).inserted }
    }

    /// Whether `date` falls within the event's span — i.e. it's happening right now.
    func isInProgress(at date: Date = Date()) -> Bool { start <= date && date < end }
    /// True from `lead` seconds before the start until the end — the window where pressing J should
    /// just join, without asking.
    func isJoinable(at date: Date = Date(), lead: TimeInterval = CalEvent.joinLead) -> Bool {
        start.addingTimeInterval(-lead) <= date && date < end
    }
}

enum MeetingProvider: Sendable {
    case zoom, meet, teams, other

    init(url: URL) {
        let h = (url.host ?? "").lowercased()
        if h.contains("zoom.us") || h.contains("zoom.com") { self = .zoom }
        else if h.contains("meet.google.com") { self = .meet }
        else if h.contains("teams.microsoft.com") || h.contains("teams.live.com") { self = .teams }
        else { self = .other }
    }

    var name: String {
        switch self {
        case .zoom: return "Zoom"
        case .meet: return "Google Meet"
        case .teams: return "Teams"
        case .other: return "meeting"
        }
    }
}

enum MeetingLink {
    private static let patterns = [
        #"https?://[\w.-]*zoom\.(?:us|com)/[^\s<>"')]+"#,
        #"https?://meet\.google\.com/[a-z0-9\-]+[^\s<>"')]*"#,
        #"https?://teams\.(?:microsoft|live)\.com/[^\s<>"')]+"#,
        #"https?://[\w.-]*webex\.com/[^\s<>"')]+"#,
    ]

    static func find(in texts: [String]) -> URL? {
        let joined = texts.joined(separator: "\n").replacingOccurrences(of: "&amp;", with: "&")
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: joined, range: NSRange(joined.startIndex..., in: joined)),
                  let r = Range(m.range, in: joined) else { continue }
            var s = String(joined[r])
            while let last = s.last, ".,;".contains(last) { s.removeLast() }
            if let url = URL(string: s) { return url }
        }
        return nil
    }
}

// MARK: - Draft used by the event editor

struct EventDraft: Identifiable {
    enum Video: String, CaseIterable, Identifiable {
        case none = "None", zoom = "Zoom", meet = "Google Meet"
        var id: String { rawValue }
    }

    let id = UUID()
    var existing: CalEvent?
    var title = ""
    var start: Date
    var end: Date            // for all-day drafts this is the *inclusive* last day
    var isAllDay = false
    var sourceId: String
    var location = ""
    var notes = ""
    var attendees: [Attendee] = []
    var video: Video = .none
    /// Only used when creating a new Zoom meeting; starts from Settings → Zoom's defaults.
    var zoomOptions: ZoomMeetingOptions = .defaults
    /// Which occurrences an edit to an existing recurring event applies to (chosen via RecurrenceScopeView).
    var recurrenceScope: RecurrenceScope = .thisEvent
    /// Recurrence to create a new event with; ignored when editing an existing event.
    var recurrence: RecurrenceOption = .none
    /// Google's `visibility`. Not offered (and never written) for EventKit calendars.
    var visibility: EventVisibility = .default
    /// New Google events with guests list the owning account as an accepted attendee unless turned off here.
    var includeMe = true
    /// Minutes before the start for each alert. nil = leave alone (new: calendar default; existing: unchanged).
    var alerts: [Int]? = nil
}

enum ViewMode: String, CaseIterable, Identifiable {
    case day, threeDay, eightDay, tenDay, workWeek, week, month
    var id: String { rawValue }
    /// Columns of a plain consecutive-day grid (Day / 3, 8, 10 Day); nil for the week-style and month modes.
    var consecutiveDayCount: Int? {
        switch self {
        case .day: return 1
        case .threeDay: return 3
        case .eightDay: return 8
        case .tenDay: return 10
        case .workWeek, .week, .month: return nil
        }
    }
    /// Label for the Mac view switcher, where all modes sit side by side.
    var shortTitle: String {
        switch self {
        case .threeDay: return "3D"
        case .eightDay: return "8D"
        case .tenDay: return "10D"
        case .workWeek: return "Work"
        case .day, .week, .month: return title
        }
    }
    var title: String {
        switch self {
        case .day: return "Day"
        case .threeDay: return "3 Day"
        case .eightDay: return "8 Day"
        case .tenDay: return "10 Day"
        case .workWeek: return "Work week"
        case .week: return "Week"
        case .month: return "Month"
        }
    }
}

enum ActiveSheet: Identifiable {
    case detail(CalEvent)
    case editor(EventDraft)
    case palette
    case shortcuts
    /// Standalone "Find a time" (opened from the ⌘K palette, not tied to an open editor).
    case findTime
    case addSubscription
    /// Shown before editing or deleting an occurrence of a recurring event.
    case recurrenceScope(CalEvent, RecurrenceAction)

    /// True for modal presentations that own the keyboard. The docked event panel (`.detail`) is not modal, so
    /// the grid's single-key shortcuts (T, D, W, M, ...) keep working while it is open.
    var blocksGridShortcuts: Bool {
        if case .detail = self { return false }
        return true
    }

    var id: String {
        switch self {
        case .palette: return "palette"
        case .shortcuts: return "shortcuts"
        case .findTime: return "findTime"
        case .addSubscription: return "addSubscription"
        case .detail(let e): return "detail-" + e.id
        case .editor(let d): return "editor-" + d.id.uuidString
        case .recurrenceScope(let e, let a): return "scope-\(a.rawValue)-" + e.id
        }
    }
}

struct DirectoryPerson: Identifiable, Hashable, Sendable {
    var id: String { email }
    var name: String
    var email: String
    var photoURL: URL?
}
