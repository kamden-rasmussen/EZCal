import Foundation

/// Which calendars count as "mine" for default picks (J, the menu bar, next meeting, initial keyboard focus,
/// meeting notifications). Automatic uses `Source.isOwned`; custom uses an explicit set of source ids.
enum MyCalendarsMode: String, Codable, CaseIterable, Sendable {
    case automatic, custom

    var title: String {
        switch self {
        case .automatic: return "Automatic (calendars I own)"
        case .custom: return "Choose calendars"
        }
    }
}

struct MyCalendarsSettings: Codable, Equatable, Sendable {
    var mode: MyCalendarsMode = .automatic
    /// `Source.id`s picked in custom mode. May contain ids of calendars that no longer exist; those are
    /// simply never matched, so stale entries are harmless.
    var sourceIds: Set<String> = []

    static let defaultsKey = "myCalendarsSettings"

    // JSON-in-a-string so it works with @AppStorage and UserDefaults alike.
    var rawValue: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    init() {}
    init(rawValue: String) {
        self = rawValue.data(using: .utf8).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    static func load(_ defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: defaultsKey) ?? "")
    }
    func save(_ defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.defaultsKey) }

    /// Calendars that can be ticked in custom mode: real calendars, not coworker overlays or .ics subscriptions.
    static func isSelectable(_ s: Source) -> Bool { s.kind == .calendar && !s.isICS }

    /// Whether a calendar counts as the user's. `automatic` is what the source reported when events were
    /// stamped (`Source.isOwned`); custom ignores the account role and uses the picked set.
    func isOwnCalendar(sourceId: String, automatic: Bool) -> Bool {
        switch mode {
        case .automatic: return automatic
        case .custom: return sourceIds.contains(sourceId) && !sourceId.hasPrefix("ics|") && !sourceId.hasPrefix("person|")
        }
    }

    /// The source ids automatic mode would pick, used to seed the checklist when switching to custom.
    static func automaticIds(in sources: [Source]) -> Set<String> {
        Set(sources.filter(\.isOwned).map(\.id))
    }

    func apply(to events: [CalEvent]) -> [CalEvent] {
        guard mode == .custom else { return events }
        return events.map { e in
            var e = e
            e.isOwnCalendar = isOwnCalendar(sourceId: e.sourceId, automatic: e.isOwnCalendar)
            return e
        }
    }
}

/// Pure pieces of `CalendarStore.refreshUpcoming`.
enum UpcomingPlanner {
    /// Upcoming timed, non-declined events, one per invite (uid + start), soonest first. When the same invite sits
    /// on several calendars the copy kept is, in order: own calendar that is `preferredSourceId` (the default
    /// calendar), any other own calendar, then followed calendars.
    static func upcoming(from events: [CalEvent], now: Date, preferredSourceId: String?) -> [CalEvent] {
        func tier(_ e: CalEvent) -> Int { e.isOwn ? (e.sourceId == preferredSourceId ? 0 : 1) : 2 }
        var seen = Set<String>()
        return events.enumerated()
            .sorted { (tier($0.element), $0.offset) < (tier($1.element), $1.offset) }
            .map(\.element)
            .filter { !$0.isAllDay && !$0.isDeclined && $0.end > now && seen.insert($0.uid + "\($0.start.timeIntervalSince1970)").inserted }
            .sorted { $0.start < $1.start }
    }
}
