import Foundation
import SwiftUI
import Observation
import EventKit

struct FetchResult: Sendable {
    var sourceId: String
    var events: [CalEvent] = []
    var access: PersonAccess?
    var error: String?
}

@MainActor @Observable
final class CalendarStore {
    // Persisted
    var accounts: [Account] = []
    var people: [Source] = []
    /// Ids (within `people`) added via a plain "p" — shown as a live overlay for this session only,
    /// never written to `UserDefaults`, so they vanish next launch instead of cluttering the sidebar
    /// permanently. `⇧P` skips this and adds straight to `people` for good.
    private(set) var temporaryPeople: Set<String> = []
    /// `temporaryPeople` ids in the order they were peeked at, most recent first — drives the attendee
    /// suggestions in the new-event editor.
    private var peekOrder: [String] = []
    var icsSubscriptions: [ICSSubscription] = []
    private(set) var hidden: Set<String> = []
    /// Per-calendar colors the user has manually chosen, keyed by `Source.id` — takes precedence over
    /// whatever color Google/Apple/an .ics feed reports, and is re-applied every `loadCalendars()`
    /// reload since `calendars` itself isn't persisted.
    private(set) var colorOverrides: [String: String] = [:]
    /// The color each source reports on its own (Google/Apple/.ics feed, or the one a coworker overlay
    /// was added with), before any override — what "Reset Color" goes back to. In memory only: rebuilt
    /// by `loadCalendars()` and at init, and used by `persist()` so overlays are saved with their base.
    @ObservationIgnored private var baseColors: [String: String] = [:]
    private var knownCalendars: Set<String> = []
    /// User's drag-to-reorder ranking for sidebar rows (calendars, people), by `Source.id`. Sparse —
    /// only ever contains ids someone has actually dragged; anything missing sorts after by its
    /// natural (server/EventKit) order. Shared across every sidebar group since `ordered(_:)` only
    /// ever compares ids within whatever group it's handed.
    private(set) var sourceOrder: [String] = []

    // Loaded
    var calendars: [Source] = []
    var eventsBySource: [String: [CalEvent]] = [:]
    private(set) var displayEvents: [CalEvent] = [] { didSet { dayIndexCache = nil } }
    /// Per-day buckets of `displayEvents`, built lazily on first read after a change.
    @ObservationIgnored private var dayIndexCache: DayEventIndex?
    var upcoming: [CalEvent] = []
    var personAccess: [String: PersonAccess] = [:]
    /// Latest per-source fetch error, keyed by `Source.id`. Currently only populated for .ics
    /// subscriptions (Google/EventKit surface failures through `errorMessage` instead); a subscription
    /// with an entry here shows a warning in the sidebar and Settings without blocking other calendars.
    var sourceErrors: [String: String] = [:]
    /// Reminders/tasks (EventKit). Kept in its own observable object — see `Store/TasksStore.swift`.
    let tasks = TasksState()

    // UI state
    var mode: ViewMode
    var anchor = Date()
    var isLoading = false
    var isSigningIn = false
    var errorMessage: String?
    var sheet: ActiveSheet?
    var zoomConnected = ZoomAPI.isConnected
    /// True only when a Zoom call just failed because the token was expired/revoked — distinct from
    /// `!zoomConnected` so the error banner doesn't offer "Reconnect" for someone who never connected Zoom.
    var zoomNeedsReconnect = false
    /// True when a Google account's token was rejected and refreshing can't fix it — the banner then offers "Sign in".
    var googleNeedsSignIn = false
    var eventKitEnabled = false
    /// `EZCAL_DEMO=1`: fake calendars and events, nothing read from or written to your accounts.
    let isDemo = ProcessInfo.processInfo.environment["EZCAL_DEMO"] != nil
    /// Demo data is seeded once so in-memory creates/edits/deletes (see Demo.swift) survive reloads.
    var demoSeeded = false

    // Keyboard-driven state
    var focusedEventID: String?
    /// Bumped by sidebar controls (the mini calendar) to ask `ContentView` to take keyboard focus back, so arrows and
    /// the single-key shortcuts keep working after a click there.
    var gridFocusRequest = 0
    var deleteRequest: CalEvent?
    /// Set when "J" targets an event that isn't currently in progress — asks for confirmation
    /// instead of joining immediately. See `Store/IdleDeselect.swift`'s neighbor, `joinMeeting()`.
    var joinRequest: CalEvent?
    /// Set when "J" finds several video meetings starting together: the person picks which one to join.
    var joinChoices: [CalEvent]?
    /// Last time any keyboard/mouse activity was seen anywhere in the app; drives the idle
    /// auto-deselect in `Store/IdleDeselect.swift`.
    var lastInteractionAt = Date()
    var activityMonitor: Any?
    var showAddPerson = false
    /// Whether the currently-open add-coworker popover will add temporarily (plain "p") or for good (⇧P).
    var addPersonTemporary = false
    var columnVisibility: NavigationSplitViewVisibility = .all
    var paletteQuery = ""

    // Drag-to-move/resize (see Store/EventDrag.swift). Transient, never persisted.
    var dragPreview: EventDragPreview?
    var dragCancelled = false

    /// Text shown next to the menu-bar icon, e.g. "Standup · 12m". Kept as plain state (updated by a timer)
    /// because a self-updating view inside a MenuBarExtra label makes SwiftUI spin at 100% CPU.
    var menuBarText = ""

    var hasAnyAccount: Bool { !accounts.isEmpty || eventKitEnabled || !icsSubscriptions.isEmpty }

    private var generation = 0
    /// Range covered by the last completed `reload()`; lets the scrolling Week grid decide when to refetch.
    @ObservationIgnored var loadedRange: Range<Date>?
    private let defaults = UserDefaults.standard

    init() {
        mode = ViewMode(rawValue: defaults.string(forKey: "viewMode") ?? "") ?? .week
        accounts = Self.load("accounts", [Account].self) ?? []
        people = Self.load("people", [Source].self) ?? []
        icsSubscriptions = Self.load("icsSubscriptions", [ICSSubscription].self) ?? []
        colorOverrides = Self.load("colorOverrides", [String: String].self) ?? [:]
        for i in people.indices { people[i] = applyingOverride(people[i]) }
        hidden = Set(Self.load("hidden", [String].self) ?? [])
        knownCalendars = Set(Self.load("knownCalendars", [String].self) ?? [])
        sourceOrder = Self.load("sourceOrder", [String].self) ?? []
        eventKitEnabled = (defaults.bool(forKey: "eventKitEnabled") && EventKitService.shared.isAuthorized) || isDemo
        if let m = ProcessInfo.processInfo.environment["EZCAL_MODE"], let mm = ViewMode(rawValue: m) { mode = mm }

        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                self?.updateMenuBarText()
            }
        }

        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: EventKitService.shared.store, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.eventKitEnabled else { return }
                await self.loadCalendars()
                await self.reload()
                await self.refreshUpcoming()
                if self.tasks.enabled { await self.loadTaskLists(); await self.reloadTasks() }
            }
        }
    }

    // MARK: - Apple Calendar (EventKit)

    func enableEventKit() async {
        do {
            guard try await EventKitService.shared.requestAccess() else {
                errorMessage = "Calendar access was denied. Enable EZCal in System Settings → Privacy & Security → Calendars."
                return
            }
            eventKitEnabled = true
            defaults.set(true, forKey: "eventKitEnabled")
            errorMessage = nil
            await refreshAll()
        } catch { errorMessage = error.localizedDescription }
    }

    func disableEventKit() {
        eventKitEnabled = false
        defaults.set(false, forKey: "eventKitEnabled")
        calendars.removeAll { $0.isEventKit }
        eventsBySource = eventsBySource.filter { !$0.key.hasPrefix("ek|") }
        rebuildDisplay()
    }

    // MARK: - Persistence

    private static func load<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    private func save<T: Encodable>(_ v: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(v), forKey: key)
    }
    private func persist() {
        save(accounts, "accounts")
        save(people.filter { !temporaryPeople.contains($0.id) }.map { p -> Source in
            var p = p; if let base = baseColors[p.id] { p.colorHex = base }; return p
        }, "people")
        save(icsSubscriptions, "icsSubscriptions")
        save(colorOverrides, "colorOverrides")
        save(Array(hidden), "hidden"); save(Array(knownCalendars), "knownCalendars")
        save(sourceOrder, "sourceOrder")
    }

    // MARK: - Calendar math

    var cal: Calendar {
        var c = Calendar.current
        let fw = AppSettings.firstWeekday
        if fw > 0 { c.firstWeekday = fw }
        return c
    }

    /// Monday of the Monday-to-Sunday week containing `d`, regardless of the week-start setting.
    func mondayStart(_ d: Date) -> Date {
        var c = Calendar.current
        c.firstWeekday = 2
        return c.date(from: c.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)) ?? c.startOfDay(for: d)
    }

    func weekStart(_ d: Date) -> Date {
        let c = cal
        return c.date(from: c.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)) ?? c.startOfDay(for: d)
    }

    var visibleDays: [Date] {
        let c = cal
        switch mode {
        case .day, .threeDay, .eightDay, .tenDay:
            // Day / 3, 8, 10 Day: `anchor` is the leftmost day, followed by consecutive days.
            let start = c.startOfDay(for: anchor)
            return (0..<(mode.consecutiveDayCount ?? 1)).map { c.date(byAdding: .day, value: $0, to: start)! }
        case .workWeek where Self.continuousWeekScroll, .week where Self.continuousWeekScroll:
            // macOS Week / Work Week scroll continuously (Views/WeekScrollView.swift): `anchor` is the leftmost
            // visible day and the visible days are the next N column days from there (weekends skipped when hidden).
            let r = weekColumns
            return WeekScrollMath.columnDays(from: anchor, count: r.count, rule: r.rule, cal: c)
        case .workWeek:
            let start = mondayStart(anchor)
            return (0..<5).map { c.date(byAdding: .day, value: $0, to: start)! }
        case .week:
            let start = weekStart(anchor)
            let all = (0..<7).map { c.date(byAdding: .day, value: $0, to: start)! }
            return AppSettings.showWeekends ? all : all.filter { !c.isDateInWeekend($0) }
        case .month:
            let first = c.date(from: c.dateComponents([.year, .month], from: anchor))!
            let start = weekStart(first)
            return (0..<42).map { c.date(byAdding: .day, value: $0, to: start)! }
        }
    }

    /// iOS grid extras: more days than the mode implies (3-day view) and neighbouring pages to preload for
    /// swiping. Both default to 0, so macOS is unaffected.
    @ObservationIgnored var extraFetchDays = 0
    /// Whether Today / jump-to-date snap `anchor` to the start of the week in Week / Work Week. Always on for macOS; on iOS
    /// the Day/Agenda tabs share the store's mode without showing a week, so the Week grid switches it on while it is up.
    #if os(macOS)
    @ObservationIgnored var alignsLeadingToWeek = true
    #else
    @ObservationIgnored var alignsLeadingToWeek = false
    #endif
    @ObservationIgnored var fetchPadDays = 0

    /// Range we ask Google for. Always includes every visible day (weekends included).
    var fetchRange: Range<Date> {
        let r = baseFetchRange
        guard extraFetchDays > 0 || fetchPadDays > 0 else { return r }
        let c = cal
        return c.date(byAdding: .day, value: -fetchPadDays, to: r.lowerBound)!
            ..< c.date(byAdding: .day, value: extraFetchDays + fetchPadDays, to: r.upperBound)!
    }

    private var baseFetchRange: Range<Date> {
        let c = cal
        switch mode {
        case .day, .threeDay, .eightDay, .tenDay:
            let n = mode.consecutiveDayCount ?? 1
            return c.startOfDay(for: anchor)..<c.date(byAdding: .day, value: n, to: c.startOfDay(for: anchor))!
        case .workWeek where Self.continuousWeekScroll, .week where Self.continuousWeekScroll:
            // Visible days plus a two-week buffer either side, so scrolling doesn't refetch per day.
            return WeekScrollMath.fetchRange(visible: visibleDays, bufferDays: 14, cal: c)
        case .workWeek:
            let s = mondayStart(anchor)
            return s..<c.date(byAdding: .day, value: 5, to: s)!
        case .week:
            let s = weekStart(anchor)
            return s..<c.date(byAdding: .day, value: 7, to: s)!
        case .month:
            // The scrolling month view shows more than one month at a time; fetch a buffer around it.
            let g = MonthGrid(cal: c)
            return g.fetchRange(aroundMonth: g.monthKey(of: anchor))
        }
    }

    /// Range text and year, shown in two weights in the top bar ("September 21 – 27" + "2026").
    var titleParts: (main: String, year: String) {
        let days = visibleDays
        let year = anchor.formatted(.dateTime.year())
        switch mode {
        case .day: return (anchor.formatted(.dateTime.weekday(.wide).month(.wide).day()), year)
        case .month: return (anchor.formatted(.dateTime.month(.wide)), year)
        case .week, .workWeek, .threeDay, .eightDay, .tenDay:
            guard let f = days.first, let l = days.last else { return ("", year) }
            let sameMonth = cal.isDate(f, equalTo: l, toGranularity: .month)
            let main = sameMonth
                ? "\(f.formatted(.dateTime.month(.wide).day())) – \(l.formatted(.dateTime.day()))"
                : "\(f.formatted(.dateTime.month(.abbreviated).day())) – \(l.formatted(.dateTime.month(.abbreviated).day()))"
            let fy = f.formatted(.dateTime.year()), ly = l.formatted(.dateTime.year())
            return (main, fy == ly ? fy : "\(fy) – \(ly)")
        }
    }

    var title: String {
        let p = titleParts
        return mode == .month ? "\(p.main) \(p.year)" : "\(p.main), \(p.year)"
    }

    func step(_ n: Int) {
        let c = cal
        switch mode {
        case .day, .threeDay, .eightDay, .tenDay: anchor = c.date(byAdding: .day, value: n * (mode.consecutiveDayCount ?? 1), to: anchor)!
        case .week, .workWeek: anchor = c.date(byAdding: .weekOfYear, value: n, to: anchor)!
        case .month: anchor = c.date(byAdding: .month, value: n, to: anchor)!
        }
        scheduleReload()
    }

    /// Moves the anchor by exactly one calendar day, regardless of view mode — used by swipe/scroll
    /// navigation, which should feel like gliding day by day rather than jumping a whole week or month.
    func stepDay(_ n: Int) {
        anchor = cal.date(byAdding: .day, value: n, to: anchor)!
        scheduleReload()
    }

    func goToday() { anchor = alignedLeading(for: Date()); scheduleReload() }
    func goTo(_ d: Date) { anchor = alignedLeading(for: d); scheduleReload() }
    func setMode(_ m: ViewMode) {
        mode = m
        defaults.set(m.rawValue, forKey: "viewMode")
        scheduleReload()
    }

    private var pendingReload: Task<Void, Never>?
    /// Coalesces bursts (rapid paging, swipe steps) into one fetch: each call restarts a short
    /// debounce and only the last one fetches. Once a fetch has started it is left alone (cancelling
    /// URLSession requests would surface as spurious per-source errors).
    func scheduleReload() {
        pendingReload?.cancel()
        pendingReload = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self else { return }
            Task { await self.reload() }
        }
    }

    // MARK: - Sources

    var allSources: [Source] { calendars + people }
    func isVisible(_ s: Source) -> Bool { !hidden.contains(s.id) }

    /// Sorts `items` by the saved drag order, leaving any id that's never been dragged (new calendars,
    /// or on first launch before anyone's dragged anything) in its incoming relative order at the end.
    func ordered(_ items: [Source]) -> [Source] {
        guard !sourceOrder.isEmpty else { return items }
        let rank = Dictionary(uniqueKeysWithValues: sourceOrder.enumerated().map { ($1, $0) })
        return items.enumerated().sorted { a, b in
            switch (rank[a.element.id], rank[b.element.id]) {
            case let (ra?, rb?): return ra < rb
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Every source in the order the sidebar shows them — Google accounts (in account order), Apple groups,
    /// subscriptions, then coworkers — each group in its own drag order. Drives stack fronts and the left-to-right
    /// order of different events at the same time.
    var sidebarOrderedSources: [Source] {
        var result: [Source] = []
        for acct in accounts { result += ordered(calendars.filter { $0.accountId == acct.id && !$0.isEventKit && !$0.isICS }) }
        let apple = Dictionary(grouping: calendars.filter(\.isEventKit), by: \.accountId)
        for key in apple.keys.sorted() { result += ordered(apple[key] ?? []) }
        result += ordered(calendars.filter(\.isICS))
        result += ordered(people)
        let seen = Set(result.map(\.id))
        return result + allSources.filter { !seen.contains($0.id) }
    }

    /// Moves a Google account up (`delta` -1) or down (+1) in the sidebar.
    func moveAccount(_ id: String, by delta: Int) {
        guard let from = accounts.firstIndex(where: { $0.id == id }) else { return }
        moveAccount(id, toIndex: from + delta)
    }

    /// Moves a Google account to `newIndex` (its final position among all accounts).
    func moveAccount(_ id: String, toIndex newIndex: Int) {
        guard let from = accounts.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(newIndex, 0), accounts.count - 1)
        guard to != from else { return }
        accounts.insert(accounts.remove(at: from), at: to)
        persist()
        rebuildDisplay()
    }

    /// Moves `id` to `newIndex` within `group` (the group's current on-screen order — i.e. already
    /// `store.ordered(...)`), called once when a sidebar drag ends (see `ReorderableSourceList`).
    /// `sourceOrder` is a single flat ranking shared by every group, so this works out the group's new
    /// relative order locally, then splices it back into `sourceOrder` in place of the group's old
    /// positions — leaving every other group's relative order (interleaved throughout the same array)
    /// untouched, and placing any of the group's ids `sourceOrder` didn't know about yet (a calendar
    /// nobody's ever dragged) alongside the rest of their group instead of at the very end.
    func moveCalendar(_ id: String, toIndex newIndex: Int, within group: [Source]) {
        var ids = group.map(\.id)
        guard let from = ids.firstIndex(of: id) else { return }
        let to = min(max(newIndex, 0), ids.count - 1)
        guard to != from else { return }
        ids.remove(at: from)
        ids.insert(id, at: to)

        let groupSet = Set(ids)
        var result: [String] = []
        var spliced = false
        for existing in sourceOrder {
            guard groupSet.contains(existing) else { result.append(existing); continue }
            if !spliced { result.append(contentsOf: ids); spliced = true }
        }
        if !spliced { result.append(contentsOf: ids) }
        sourceOrder = result
        persist()
        rebuildDisplay()   // stack fronts follow the sidebar order
    }

    func toggle(_ s: Source) {
        if hidden.contains(s.id) {
            // Turning a calendar on counts as "selecting" it for the follow-sidebar default.
            if s.canWrite { UserDefaults.standard.set(s.id, forKey: DefaultCalendarSettings.lastSelectedKey) }
            hidden.remove(s.id)
            persist()
            if eventsBySource[s.id] == nil { scheduleReload() } else { rebuildDisplay() }
        } else {
            hidden.insert(s.id)
            persist()
            rebuildDisplay()
        }
    }

    func setPeopleVisible(_ visible: Bool) {
        for p in people { if visible { hidden.remove(p.id) } else { hidden.insert(p.id) } }
        persist()
        if visible { scheduleReload() } else { rebuildDisplay() }
    }

    /// `temporary: true` (plain "p") overlays the person's calendar for this session only, without
    /// persisting them to the sidebar; `temporary: false` (⇧P) adds them for good.
    func addPerson(_ p: DirectoryPerson, temporary: Bool = false) {
        guard let acct = accounts.first else { return }
        addPerson(name: p.name, email: p.email, accountId: acct.id, temporary: temporary)
    }

    func addPerson(name: String, email: String, accountId: String? = nil, temporary: Bool = false) {
        guard let acct = accountId ?? accounts.first?.id else { return }
        let email = email.lowercased().trimmingCharacters(in: .whitespaces)
        let id = Source.personID(account: acct, email: email)
        if people.contains(where: { $0.id == id }) {
            hidden.remove(id)
            if !temporary { temporaryPeople.remove(id) }   // ⇧P on an existing overlay makes it stick
            else if temporaryPeople.contains(id) { notePeek(id) }
            persist()
            scheduleReload()
            return
        }
        let color = nextPersonColor()
        people.append(applyingOverride(Source(id: id, accountId: acct, calendarId: email,
                             name: name.isEmpty ? email : name, colorHex: color, kind: .person)))
        hidden.remove(id)
        if temporary { temporaryPeople.insert(id); notePeek(id) } else { temporaryPeople.remove(id) }
        persist()
        scheduleReload()
    }

    private func notePeek(_ id: String) {
        peekOrder.removeAll { $0 == id }
        peekOrder.insert(id, at: 0)
    }

    /// Coworkers peeked at with plain "p" this session (not ⇧P ones), most recent first, offered as
    /// attendee suggestions when creating an event.
    var peekedPeople: [DirectoryPerson] {
        peekOrder.compactMap { id in
            guard temporaryPeople.contains(id), let s = people.first(where: { $0.id == id }) else { return nil }
            return DirectoryPerson(name: s.name, email: s.calendarId)
        }
    }

    /// First palette color no visible source (calendar, coworker, subscription) is already using, so a
    /// new overlay is distinguishable; once the palette is exhausted, reuses the least-used color.
    func nextPersonColor() -> String {
        let used = (calendars + people + icsSubscriptions.map(\.source)).map { $0.colorHex.uppercased() }
        if let free = Palette.people.first(where: { !used.contains($0.uppercased()) }) { return free }
        return Palette.people.min { a, b in
            used.filter { $0 == a.uppercased() }.count < used.filter { $0 == b.uppercased() }.count
        } ?? Palette.people[0]
    }

    /// Keeps a temporary overlay (added via plain "p") in the sidebar for good.
    func makePersonPermanent(_ s: Source) {
        guard temporaryPeople.remove(s.id) != nil else { return }
        persist()
    }

    var hasTemporaryPeople: Bool { !temporaryPeople.isEmpty }

    /// Drops every temporary overlay (Esc on the main view).
    func clearTemporaryPeople() {
        let ids = temporaryPeople
        guard !ids.isEmpty else { return }
        people.removeAll { ids.contains($0.id) }
        for id in ids { eventsBySource[id] = nil; hidden.remove(id); personAccess[id] = nil }
        temporaryPeople = []
        peekOrder = []
        persist()
        rebuildDisplay()
    }

    func removePerson(_ s: Source) {
        people.removeAll { $0.id == s.id }
        colorOverrides[s.id] = nil; baseColors[s.id] = nil
        eventsBySource[s.id] = nil
        hidden.remove(s.id)
        personAccess[s.id] = nil
        temporaryPeople.remove(s.id)
        persist()
        rebuildDisplay()
    }

    /// Records `s`'s own color as its base and returns it with any manual override applied. Every place
    /// that builds a `Source` from outside data (loadCalendars, people at init/add) goes through this,
    /// so an override always wins over what the provider reports.
    private func applyingOverride(_ s: Source) -> Source {
        baseColors[s.id] = s.colorHex
        guard let o = colorOverrides[s.id] else { return s }
        var s = s; s.colorHex = o; return s
    }

    /// The color `source` would have with no override.
    func defaultColor(for source: Source) -> String { baseColors[source.id] ?? source.colorHex }
    func hasColorOverride(_ source: Source) -> Bool { colorOverrides[source.id] != nil }

    /// Manually overrides `source`'s color, replacing whatever Google/Apple/an .ics feed reports for it.
    /// Persists across relaunches and `loadCalendars()` reloads. Also recolors that source's already
    /// fetched events in place — they carry their own `colorHex` baked in at fetch time (see
    /// `Self.fetch`), so without this the sidebar swatch would update but the grid wouldn't until the
    /// next reload.
    func setColor(_ hex: String, for source: Source) {
        if baseColors[source.id] == nil { baseColors[source.id] = source.colorHex }
        colorOverrides[source.id] = hex
        recolor(source.id, to: hex)
    }

    /// Drops `source`'s manual color, going back to whatever its provider reports.
    func resetColor(for source: Source) {
        guard colorOverrides.removeValue(forKey: source.id) != nil else { return }
        recolor(source.id, to: baseColors[source.id] ?? source.colorHex)
    }

    private func recolor(_ id: String, to hex: String) {
        if let i = calendars.firstIndex(where: { $0.id == id }) { calendars[i].colorHex = hex }
        if let i = people.firstIndex(where: { $0.id == id }) { people[i].colorHex = hex }
        eventsBySource[id] = eventsBySource[id]?.map { e in var e = e; e.colorHex = hex; return e }
        upcoming = upcoming.map { e in
            guard e.sourceId == id else { return e }
            var e = e; e.colorHex = hex; return e
        }
        persist()
        rebuildDisplay()   // sets displayEvents, which invalidates the per-day index cache
    }

    // MARK: - .ics subscriptions

    /// Adds (or, for a URL already subscribed to, updates the name/color of) a read-only .ics feed.
    /// `raw` accepts `webcal://` or `https://`/`http://`; validation failures are thrown so the caller
    /// (a form) can show them inline rather than through the global error banner.
    func addICSSubscription(urlString raw: String, name: String, colorHex: String) throws {
        guard let url = ICSService.normalizeURL(raw) else {
            throw APIError.invalid("That doesn't look like a webcal:// or https:// calendar link.")
        }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let sub = ICSSubscription(url: url, name: trimmedName.isEmpty ? url.host ?? "Calendar" : trimmedName, colorHex: colorHex)
        icsSubscriptions.removeAll { $0.id == sub.id }
        icsSubscriptions.append(sub)
        hidden.remove(sub.source.id)
        persist()
        scheduleReload()
    }

    func removeICSSubscription(_ sub: ICSSubscription) {
        icsSubscriptions.removeAll { $0.id == sub.id }
        let sourceId = sub.source.id
        calendars.removeAll { $0.id == sourceId }
        colorOverrides[sourceId] = nil; baseColors[sourceId] = nil
        eventsBySource[sourceId] = nil
        hidden.remove(sourceId)
        sourceErrors[sourceId] = nil
        knownCalendars.remove(sourceId)
        ICSService.shared.forget(sub)
        persist()
        rebuildDisplay()
    }

    // MARK: - Accounts

    func signIn() async {
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            let token = try await OAuth.authorize(try OAuthConfig.google())
            let acct = try await GoogleAPI.userInfo(accessToken: token.accessToken)
            TokenStore.save(token, for: .google(acct.email))
            if !accounts.contains(where: { $0.id == acct.id }) { accounts.append(acct) }
            persist()
            errorMessage = nil
            await refreshAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func updateGoogleSignInState() async {
        var needs = false
        for a in accounts where await TokenManager.shared.needsSignIn(.google(a.email)) { needs = true }
        googleNeedsSignIn = needs
    }

    func signOut(_ a: Account) {
        TokenStore.remove(.google(a.email))
        accounts.removeAll { $0.id == a.id }
        calendars.removeAll { $0.accountId == a.id }
        people.removeAll { $0.accountId == a.id }
        eventsBySource = eventsBySource.filter { !$0.key.contains("|\(a.id)|") }
        persist()
        rebuildDisplay()
    }

    func connectZoom() async {
        do { try await ZoomAPI.connect(); zoomConnected = true; zoomNeedsReconnect = false; errorMessage = nil }
        catch { errorMessage = error.localizedDescription }
    }

    func disconnectZoom() { ZoomAPI.disconnect(); zoomConnected = false; zoomNeedsReconnect = false }

    // MARK: - Loading

    func bootstrap() async {
        startIdleDeselectWatcher()
        await refreshAll()
    }

    func refreshAll() async {
        if isDemo { loadDemo(); return }
        await loadCalendars()
        await reload()
        await refreshUpcoming()
        await loadTaskLists()
        await reloadTasks()
    }

    func loadCalendars() async {
        var result: [Source] = []
        var firstError: String?
        for acct in accounts {
            do {
                let items = try await GoogleAPI(accountId: acct.id).calendarList()
                for i in items {
                    let id = Source.calendarID(account: acct.id, calendar: i.id)
                    if !knownCalendars.contains(id) {
                        knownCalendars.insert(id)
                        if i.selected != true && i.primary != true { hidden.insert(id) }
                    }
                    result.append(applyingOverride(Source(id: id, accountId: acct.id, calendarId: i.id,
                                         name: i.summaryOverride ?? i.summary ?? i.id,
                                         colorHex: i.backgroundColor ?? "#4285F4",
                                         kind: .calendar, accessRole: i.accessRole ?? "reader")))
                }
            } catch {
                firstError = firstError ?? "\(acct.email): \(error.localizedDescription)"
            }
        }
        if !accounts.isEmpty && result.isEmpty && firstError != nil {
            errorMessage = firstError
            result = calendars.filter { !$0.isEventKit }   // keep what we had
        }
        await updateGoogleSignInState()
        if eventKitEnabled {
            for s in EventKitService.shared.sources() {
                if !knownCalendars.contains(s.id) {
                    knownCalendars.insert(s.id)
                    if EventKitService.shared.isBirthdayCalendar(s.calendarId) { hidden.insert(s.id) }
                }
                result.append(applyingOverride(s))
            }
        }
        for sub in icsSubscriptions {
            let s = sub.source
            knownCalendars.insert(s.id)
            result.append(applyingOverride(s))
        }
        if !result.isEmpty || accounts.isEmpty { calendars = result }
        persist()
    }

    func reload() async {
        if isDemo { loadDemo(); loadedRange = fetchRange; return }
        generation += 1
        let gen = generation
        guard hasAnyAccount else {
            eventsBySource = [:]; rebuildDisplay(); return
        }
        let range = fetchRange
        let sources = allSources.filter(isVisible)
        isLoading = true

        var fresh: [String: [CalEvent]] = [:]
        var access: [String: PersonAccess] = [:]
        var firstError: String?
        await withTaskGroup(of: FetchResult.self) { group in
            for s in sources { group.addTask { await Self.fetch(s, range) } }
            for await r in group {
                fresh[r.sourceId] = r.events
                if let a = r.access { access[r.sourceId] = a }
                if let e = r.error {
                    if firstError == nil { firstError = e }
                    sourceErrors[r.sourceId] = e
                } else {
                    sourceErrors.removeValue(forKey: r.sourceId)
                }
            }
        }
        guard gen == generation else { return }
        // Keep cached events for hidden sources, replace the ones we just fetched.
        for (k, v) in fresh { eventsBySource[k] = v }
        for (k, v) in access { personAccess[k] = v }
        // With no visible sources to fetch (e.g. loadCalendars() just failed, leaving `calendars`
        // empty), there's nothing here to report success or failure on — don't clobber whatever
        // error loadCalendars() set with a false-positive "all clear".
        if !sources.isEmpty { errorMessage = firstError }
        await updateGoogleSignInState()
        isLoading = false
        loadedRange = range
        rebuildDisplay()
    }

    func refreshUpcoming() async {
        let now = Date()
        let range = now.addingTimeInterval(-3600)..<now.addingTimeInterval(36 * 3600)
        let sources = calendars.filter(isVisible)
        var out: [CalEvent] = []
        await withTaskGroup(of: FetchResult.self) { group in
            for s in sources { group.addTask { await Self.fetch(s, range) } }
            for await r in group { out += r.events }
        }
        // Own calendars win dedupe (the default calendar's copy first), so a shared invite shows once on the right one.
        upcoming = UpcomingPlanner.upcoming(from: MyCalendarsSettings.load().apply(to: out), now: now,
                                            preferredSourceId: defaultSource?.id)
        updateMenuBarText()
        await rescheduleNotifications()
    }

    /// The "My calendars" setting changed: re-resolve which events are the user's and redo the picks built from them.
    func myCalendarsChanged() {
        rebuildDisplay()
        Task { await refreshUpcoming() }
    }

    // MARK: - Meeting notifications

    /// Recomputes which meeting reminders should be pending (NotificationPlanner.plan) and hands them to
    /// NotificationService, which diffs against what's already scheduled. Called after every refresh, edit
    /// and external EventKit change via `refreshUpcoming`, so reminders reschedule automatically and drop
    /// for deleted/declined events; a no-op if the user has notifications turned off.
    func rescheduleNotifications() async {
        guard !isDemo else { return } // demo data shouldn't queue real system notifications; see sendTestNotification
        let planned = AppSettings.notificationsEnabled
            ? NotificationPlanner.plan(events: upcoming.filter(\.isOwn), now: Date(),
                                        leadMinutes: AppSettings.notificationLeadMinutes,
                                        videoOnly: AppSettings.notificationVideoOnly)
            : []
        await NotificationService.shared.reschedule(planned)
    }

    /// Settings → General "Send test notification". Returns false if notification permission is denied.
    func sendTestNotification() async -> Bool {
        await NotificationService.shared.sendTest()
    }

    /// A meeting notification's "Open" action (or a plain click) asks to focus this event; it may have
    /// scrolled out of `upcoming` by now, so also check the currently displayed events.
    func focusEvent(_ id: String) {
        if let e = (upcoming + displayEvents).first(where: { $0.id == id }) { sheet = .detail(e) }
    }

    func updateMenuBarText(now: Date = Date()) {
        var text = ""
        if let e = nextMeeting {
            let mins = Int(e.start.timeIntervalSince(now) / 60)
            let title = e.title.count > 22 ? String(e.title.prefix(21)) + "…" : e.title
            if mins <= 0 { text = "\(title) · now" }
            else if mins < 60 { text = "\(title) · \(mins)m" }
        }
        if text != menuBarText { menuBarText = text }
    }

    nonisolated static func fetch(_ s: Source, _ range: Range<Date>) async -> FetchResult {
        if s.isEventKit {
            return FetchResult(sourceId: s.id, events: EventKitService.shared.events(for: s, range: range))
        }
        if s.isICS {
            let (events, error) = await ICSService.shared.fetchAndParse(s, range: range)
            return FetchResult(sourceId: s.id, events: events, error: error)
        }
        let api = GoogleAPI(accountId: s.accountId)
        switch s.kind {
        case .calendar:
            do {
                let items = try await api.events(calendarId: s.calendarId, range: range)
                return FetchResult(sourceId: s.id, events: items.compactMap { EventMapper.map($0, source: s) })
            } catch {
                return FetchResult(sourceId: s.id, error: "\(s.name): \(error.localizedDescription)")
            }
        case .person:
            let first = s.name.split(separator: " ").first.map(String.init) ?? s.name
            do {
                let items = try await api.events(calendarId: s.calendarId, range: range)
                let events = items.compactMap { EventMapper.map($0, source: s, ownerName: first, ownerEmail: s.calendarId) }
                return FetchResult(sourceId: s.id, events: events, access: .full)
            } catch APIError.http(let code, _) where code == 403 || code == 404 {
                // Details aren't shared with us; fall back to free/busy blocks.
                do {
                    let fb = try await api.freeBusy(ids: [s.calendarId], range: range)
                    guard case .some(.some(let slots)) = fb[s.calendarId] else {
                        return FetchResult(sourceId: s.id, access: PersonAccess.none)
                    }
                    return FetchResult(sourceId: s.id,
                                       events: slots.map { EventMapper.busyEvent($0, source: s, ownerName: first) },
                                       access: .busyOnly)
                } catch {
                    return FetchResult(sourceId: s.id, access: PersonAccess.none)
                }
            } catch {
                return FetchResult(sourceId: s.id, error: "\(s.name): \(error.localizedDescription)")
            }
        }
    }

    /// Flattens visible sources into one list, merging the same meeting seen on several calendars.
    func rebuildDisplay() {
        // Google gives one event the same iCalUID on every calendar it's on. Copies on my own calendars must
        // survive to `EventGrouping` so they stack like the iCloud ones, so those dedupe per calendar; a
        // coworker overlay of an event I already have is still dropped outright.
        var seenInCalendar = Set<String>()
        var seenAnywhere = Set<String>()
        var real: [CalEvent] = []
        var busy: [CalEvent] = []
        let rank = Dictionary(sidebarOrderedSources.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mine = MyCalendarsSettings.load()
        for s in allSources where isVisible(s) {
            for var e in eventsBySource[s.id] ?? [] {
                e.isOwnCalendar = mine.isOwnCalendar(sourceId: e.sourceId, automatic: e.isOwnCalendar)
                e.sourceRank = rank[s.id] ?? .max
                if e.isBusyOnly { busy.append(e); continue }
                let slot = "\(e.uid)|\(e.start.timeIntervalSince1970)"
                if e.isOverlay {
                    guard !seenAnywhere.contains(slot) else { continue }
                } else {
                    guard seenInCalendar.insert("\(slot)|\(e.sourceId)").inserted else { continue }
                }
                seenAnywhere.insert(slot)
                real.append(e)
            }
        }
        // A "Busy" block that exactly matches a real event is just that event.
        let realSlots = Set(real.map { "\($0.start.timeIntervalSince1970)|\($0.end.timeIntervalSince1970)" })
        busy.removeAll { realSlots.contains("\($0.start.timeIntervalSince1970)|\($0.end.timeIntervalSince1970)") }
        displayEvents = real + busy
    }

    // MARK: - Queries for views

    func events(on day: Date) -> (allDay: [CalEvent], timed: [CalEvent]) {
        _ = displayEvents   // register observation; the index itself is a cache
        let index: DayEventIndex
        if let cached = dayIndexCache { index = cached } else {
            index = DayEventIndex(events: displayEvents, cal: cal)
            dayIndexCache = index
        }
        return index.events(on: day)
    }

    /// Optimistically patches one displayed event's time while a drag/save is in flight (`Store/EventDrag.swift`
    /// rolls it back on failure). `displayEvents` is otherwise only ever rebuilt wholesale by `rebuildDisplay()`.
    func setDisplayedTime(eventID: String, start: Date, end: Date) {
        guard let i = displayEvents.firstIndex(where: { $0.id == eventID }) else { return }
        displayEvents[i].start = start
        displayEvents[i].end = end
    }

    var nextMeeting: CalEvent? {
        CalEvent.nextMeeting(in: upcoming)
    }

    // MARK: - Creating / editing

    /// Calendar new events start on: the user's "Default calendar" setting (see `DefaultCalendarResolver`),
    /// falling back to the account's primary calendar when that yields nothing usable.
    var defaultSource: Source? {
        let all = calendars.filter(\.canWrite)
        if let id = DefaultCalendarResolver.resolve(
                DefaultCalendarSettings.load(), writable: Set(all.map(\.id)),
                lastSelected: UserDefaults.standard.string(forKey: DefaultCalendarSettings.lastSelectedKey)),
           let s = all.first(where: { $0.id == id }) { return s }
        let writable = calendars.filter { $0.canWrite && isVisible($0) }
        return writable.first { $0.calendarId == $0.accountId } ?? writable.first ?? calendars.first { $0.canWrite }
    }

    func newDraft(start: Date? = nil, end: Date? = nil, allDay: Bool = false) {
        guard let src = defaultSource else {
            errorMessage = "No writable calendar available yet."
            return
        }
        let c = cal
        let s: Date
        if let start { s = start } else {
            let now = Date()
            let m = c.component(.minute, from: now)
            s = c.date(bySettingHour: c.component(.hour, from: now), minute: m < 30 ? 30 : 0, second: 0, of: now)!
                .addingTimeInterval(m < 30 ? 0 : 3600)
        }
        let e = end ?? s.addingTimeInterval(Double(AppSettings.defaultDuration) * 60)
        var d = EventDraft(start: s, end: e, isAllDay: allDay, sourceId: src.id)
        d.alerts = AppSettings.defaultAlerts
        switch AppSettings.defaultVideo {
        case "zoom": d.video = .zoom
        case "meet": d.video = .meet
        default: break
        }
        sheet = .editor(d)
    }

    /// `scope` is which occurrences the edit applies to when `e` is recurring (chosen via RecurrenceScopeView
    /// beforehand); it's ignored for a non-recurring event.
    func editDraft(_ e: CalEvent, scope: RecurrenceScope = .thisEvent) {
        var end = e.end
        if e.isAllDay { end = cal.date(byAdding: .day, value: -1, to: e.end) ?? e.end }
        var d = EventDraft(existing: e, title: e.title, start: e.start, end: end, isAllDay: e.isAllDay,
                           sourceId: e.sourceId, location: e.location, notes: e.notes.strippingHTML,
                           attendees: e.attendees)
        d.visibility = e.visibility
        d.alerts = e.alertMinutes
        d.video = .none
        d.recurrenceScope = scope
        sheet = .editor(d)
    }

    nonisolated static func attendeeBody(_ attendees: [Attendee], existing: Bool) -> [[String: Any]] {
        attendees.map { a -> [String: Any] in
            var x: [String: Any] = ["email": a.email]
            if existing || a.isSelf { x["responseStatus"] = a.response }
            if a.isOptional { x["optional"] = true }
            if a.isResource { x["resource"] = true }
            if let n = a.name, !n.isEmpty { x["displayName"] = n }
            return x
        }
    }

    /// Google doesn't add the organizer to a supplied guest list, so a new event with guests would leave the
    /// creator off it (no RSVP). Prepend the owning account as accepted unless declined or already listed.
    nonisolated static func attendeesIncludingMe(_ guests: [Attendee], me: String, include: Bool) -> [Attendee] {
        guard include, !guests.isEmpty, !guests.contains(where: { $0.email.lowercased() == me.lowercased() }) else { return guests }
        return [Attendee(email: me, response: "accepted", isSelf: true)] + guests
    }

    func save(_ d: EventDraft) async throws { try await save(d, carriedZoomId: nil) }

    /// `carriedZoomId` re-attaches an existing Zoom meeting when an event is re-created on another calendar.
    private func save(_ d: EventDraft, carriedZoomId: String?) async throws {
        let title = d.title.trimmingCharacters(in: .whitespaces)
        let existing = d.existing
        var destination: Source?
        if let old = existing, !isDemo, let dest = calendars.first(where: { $0.id == d.sourceId }) {
            switch EventMove.plan(from: old, to: dest) {
            case .none: break
            case .unsupported: throw APIError.invalid("This event can't be moved to that calendar.")
            case .eventKit: destination = dest
            case .googleMove:
                try await GoogleAPI(accountId: old.accountId).moveEvent(calendarId: old.calendarId, eventId: old.eventId,
                                                                        destination: dest.calendarId)
                destination = dest
            case .recreate:
                // Create first so a failure never loses the event, then remove the original (keeping its Zoom meeting).
                var nd = d
                nd.existing = nil
                nd.recurrence = .none
                nd.video = .none
                try await save(nd, carriedZoomId: old.zoomMeetingID)
                do {
                    if old.isEventKit { try EventKitService.shared.delete(old) }
                    else { try await GoogleAPI(accountId: old.accountId).deleteEvent(calendarId: old.calendarId, eventId: old.eventId) }
                } catch {
                    throw APIError.invalid("The event was copied to \(dest.name), but the original couldn't be deleted: \(error.localizedDescription)")
                }
                await reload()
                await refreshUpcoming()
                return
            }
        }
        let calendarId: String, accountId: String
        if let destination { calendarId = destination.calendarId; accountId = destination.accountId }
        else if let existing { calendarId = existing.calendarId; accountId = existing.accountId }
        else if let src = calendars.first(where: { $0.id == d.sourceId }) { calendarId = src.calendarId; accountId = src.accountId }
        else { throw APIError.invalid("Pick a calendar.") }
        let api = GoogleAPI(accountId: accountId)
        let c = cal

        var start = d.start, end = d.end
        if d.isAllDay {
            start = c.startOfDay(for: d.start)
            end = c.date(byAdding: .day, value: 1, to: c.startOfDay(for: max(d.start, d.end)))!
        } else if end <= start {
            throw APIError.invalid("The event must end after it starts.")
        }
        let displayTitle = title.isEmpty ? "(No title)" : title
        if isDemo { saveDemo(d, title: displayTitle, start: start, end: end); return }

        let isEK = existing?.isEventKit ?? (calendars.first { $0.id == d.sourceId }?.isEventKit ?? false)
        var location = d.location
        var notes = d.notes
        var notesChanged = existing == nil || d.notes != existing!.notes.strippingHTML
        var rawNotes = notesChanged ? d.notes : (existing?.notes ?? "")
        var zoomId = existing?.zoomMeetingID ?? carriedZoomId
        var extProps: [String: Any]?
        var wantsMeet = false

        if d.video == .zoom, existing?.meetingURL == nil {
            let m = try await ZoomAPI.createMeeting(topic: displayTitle, start: start, end: end, agenda: "", options: d.zoomOptions)
            let html = !isEK && rawNotes.contains("<")
            rawNotes = ZoomNotes.appending(ZoomNotes.block(for: m, html: html), to: rawNotes, html: html)
            notesChanged = true
            if location.isEmpty { location = m.joinURL }
            zoomId = String(m.id)
            extProps = ["private": ["zoomMeetingId": String(m.id)]]
        } else if existing == nil, let zid = carriedZoomId {
            extProps = ["private": ["zoomMeetingId": zid]]
        } else if d.video == .meet, existing?.meetingURL == nil, !isEK {
            wantsMeet = true
        }
        _ = notes; notes = rawNotes

        if isEK {
            // The visible notes never contain the marker; re-embed it here so it survives the round trip.
            let ekNotes = notesChanged ? ZoomNotes.applyingMarker(id: zoomId, to: notes) : nil
            try EventKitService.shared.save(existing: existing, calendarId: calendarId, title: displayTitle,
                                            start: start, end: d.isAllDay ? c.startOfDay(for: max(d.start, d.end)) : end,
                                            allDay: d.isAllDay, location: location,
                                            notes: ekNotes,
                                            span: existing?.isRecurring == true ? d.recurrenceScope.ekSpan : .thisEvent,
                                            recurrenceRule: existing == nil ? d.recurrence.ekRule : nil,
                                            alertMinutes: EventAlert.changes(draft: d.alerts, existing: existing?.alertMinutes, isNew: existing == nil))
            if let zid = zoomId, let existing, existing.zoomMeetingID != nil,
               (existing.start != start || existing.end != end || existing.title != title) {
                await ZoomAPI.updateMeeting(id: zid, topic: displayTitle, start: start, end: end)
            }
            sheet = nil
            await reload()
            await refreshUpcoming()
            return
        }

        // A guest on someone else's event may only add people; Google rejects any other field change.
        if let existing, existing.isGuestInviteOnly {
            if existing.isRecurring, d.recurrenceScope == .thisAndFollowing {
                throw APIError.invalid("You can only add guests to this event or to the whole series.")
            }
            let guestBody: [String: Any] = ["attendees": Self.attendeeBody(d.attendees, existing: true)]
            if existing.isRecurring {
                try await patchGoogleRecurring(existing: existing, body: guestBody, calendarId: calendarId,
                                               withMeet: false, scope: d.recurrenceScope)
            } else {
                try await api.patchEvent(calendarId: calendarId, eventId: existing.eventId, body: guestBody)
            }
            sheet = nil
            await reload()
            await refreshUpcoming()
            return
        }

        func timeDict(_ date: Date) -> [String: Any] {
            d.isAllDay ? ["date": RFC3339.dayString(date)]
                       : ["dateTime": RFC3339.string(date), "timeZone": TimeZone.current.identifier]
        }
        var body: [String: Any] = [
            "summary": title,
            "location": location,
            "start": timeDict(start),
            "end": timeDict(end),
        ]
        if notesChanged { body["description"] = notes }
        // Always sent on edit so changing back to "default" clears it; a new default event omits it.
        if existing != nil || d.visibility != .default { body["visibility"] = d.visibility.rawValue }
        if let extProps { body["extendedProperties"] = extProps }
        if let alerts = EventAlert.changes(draft: d.alerts, existing: existing?.alertMinutes, isNew: existing == nil) {
            body["reminders"] = EventAlert.googleReminders(alerts)
        }
        if existing != nil || !d.attendees.isEmpty {
            let list = existing == nil ? Self.attendeesIncludingMe(d.attendees, me: accountId, include: d.includeMe) : d.attendees
            body["attendees"] = Self.attendeeBody(list, existing: existing != nil)
        }
        if wantsMeet {
            body["conferenceData"] = ["createRequest": [
                "requestId": UUID().uuidString,
                "conferenceSolutionKey": ["type": "hangoutsMeet"],
            ]]
        }

        if let existing {
            if existing.isRecurring {
                try await patchGoogleRecurring(existing: existing, body: body, calendarId: calendarId,
                                               withMeet: wantsMeet, scope: d.recurrenceScope)
            } else {
                try await api.patchEvent(calendarId: calendarId, eventId: existing.eventId, body: body, withMeet: wantsMeet)
            }
            if let zid = zoomId, existing.zoomMeetingID != nil, (existing.start != start || existing.end != end || existing.title != title) {
                await ZoomAPI.updateMeeting(id: zid, topic: displayTitle, start: start, end: end)
            }
        } else {
            if let rule = d.recurrence.rrule { body["recurrence"] = [rule] }
            try await api.insertEvent(calendarId: calendarId, body: body, withMeet: wantsMeet)
        }
        sheet = nil
        await reload()
        await refreshUpcoming()
    }

    /// `scope` is which occurrences to delete when `e` is recurring; ignored otherwise.
    func delete(_ e: CalEvent, scope: RecurrenceScope = .thisEvent) async {
        if isDemo { deleteDemo(e, scope: scope); return }
        do {
            if e.isEventKit { try EventKitService.shared.delete(e, span: e.isRecurring ? scope.ekSpan : .thisEvent) }
            else if e.isRecurring { try await deleteGoogleRecurring(e, scope: scope) }
            else { try await GoogleAPI(accountId: e.accountId).deleteEvent(calendarId: e.calendarId, eventId: e.eventId) }
            // Zoom meetings are only actually detached when the whole series (or the only occurrence) goes away.
            if let z = e.zoomMeetingID, !e.isRecurring || scope == .all { await ZoomAPI.deleteMeeting(id: z) }
            sheet = nil
            await reload()
            await refreshUpcoming()
        } catch { reportZoomError(error) }
    }

    /// One-click "add Zoom" for an event that already exists.
    func attachZoom(to e: CalEvent) async {
        do {
            let end = e.end > e.start ? e.end : e.start.addingTimeInterval(1800)
            let m = try await ZoomAPI.createMeeting(topic: e.title, start: e.start, end: end, options: .defaults)
            if e.isEventKit {
                let notes = ZoomNotes.applyingMarker(id: String(m.id),
                    to: ZoomNotes.appending(ZoomNotes.block(for: m, html: false), to: e.notes, html: false))
                try EventKitService.shared.save(existing: e, calendarId: e.calendarId, title: e.title,
                                                start: e.start, end: e.end, allDay: e.isAllDay,
                                                location: e.location.isEmpty ? m.joinURL : e.location,
                                                notes: notes)
                sheet = nil
                await reload()
                await refreshUpcoming()
                return
            }
            let html = e.notes.contains("<")
            var body: [String: Any] = [
                "description": ZoomNotes.appending(ZoomNotes.block(for: m, html: html), to: e.notes, html: html),
                "extendedProperties": ["private": ["zoomMeetingId": String(m.id)]],
            ]
            if e.location.isEmpty { body["location"] = m.joinURL }
            try await GoogleAPI(accountId: e.accountId).patchEvent(calendarId: e.calendarId, eventId: e.eventId, body: body)
            sheet = nil
            await reload()
            await refreshUpcoming()
        } catch { reportZoomError(error) }
    }

    /// "Remove Zoom link": deletes the meeting on Zoom's side (if we created it) and strips the block
    /// and hidden marker from the event's location/notes. Leaves other meeting links (Meet, a pasted
    /// Teams/Webex URL) untouched.
    func removeZoom(from e: CalEvent) async {
        guard e.meetingProvider == .zoom else { return }
        do {
            if let z = e.zoomMeetingID { await ZoomAPI.deleteMeeting(id: z) }
            let newLocation = e.location == e.meetingURL?.absoluteString ? "" : e.location
            let newNotes = ZoomNotes.removingZoomBlock(from: e.notes)
            if e.isEventKit {
                try EventKitService.shared.save(existing: e, calendarId: e.calendarId, title: e.title,
                                                start: e.start, end: e.end, allDay: e.isAllDay,
                                                location: newLocation,
                                                notes: ZoomNotes.applyingMarker(id: nil, to: newNotes))
            } else {
                var body: [String: Any] = ["location": newLocation, "description": newNotes]
                if e.zoomMeetingID != nil { body["extendedProperties"] = ["private": ["zoomMeetingId": NSNull()]] }
                try await GoogleAPI(accountId: e.accountId).patchEvent(calendarId: e.calendarId, eventId: e.eventId, body: body)
            }
            sheet = nil
            await reload()
            await refreshUpcoming()
        } catch { reportZoomError(error) }
    }

    /// Records the error for the banner and, when it's Zoom rejecting our token, flips `zoomConnected`
    /// so every "Connect Zoom" button in the app becomes a one-click reconnect.
    private func reportZoomError(_ error: Error) {
        errorMessage = error.localizedDescription
        if case APIError.zoomReconnectNeeded = error { zoomConnected = false; zoomNeedsReconnect = true }
    }

    /// `attendees` with only your own response changed (Google PATCHes the whole list).
    nonisolated static func attendeesSettingSelfResponse(_ attendees: [Attendee], to response: String) -> [Attendee] {
        attendees.map { a in
            guard a.isSelf else { return a }
            var n = a; n.response = response; return n
        }
    }

    /// `keepSheetOpen` is for touch UIs, where the detail sheet stays up and shows the new response; the
    /// desktop panel closes instead.
    func rsvp(_ e: CalEvent, _ response: String, keepSheetOpen: Bool = false) async {
        do {
            if isDemo {
                eventsBySource[e.sourceId] = (eventsBySource[e.sourceId] ?? []).map { ev in
                    guard ev.id == e.id else { return ev }
                    var n = ev; n.attendees = Self.attendeesSettingSelfResponse(ev.attendees, to: response); return n
                }
                rebuildDisplay()
            } else if e.isEventKit {
                try EventKitService.shared.setResponse(e, to: response)
                await reload()
            } else {
                let list = e.attendees.map { a -> [String: Any] in
                    var x: [String: Any] = ["email": a.email, "responseStatus": a.isSelf ? response : a.response]
                    if a.isOptional { x["optional"] = true }
                    if a.isResource { x["resource"] = true }
                    return x
                }
                try await GoogleAPI(accountId: e.accountId).patchEvent(calendarId: e.calendarId, eventId: e.eventId, body: ["attendees": list])
                if !keepSheetOpen { sheet = nil }
                await reload()
            }
            if keepSheetOpen, case .detail(let cur) = sheet, let updated = displayEvents.first(where: { $0.id == cur.id }) {
                sheet = .detail(updated)
            } else if isDemo && !keepSheetOpen {
                sheet = nil
            }
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: - Directory & availability

    /// Offline directory for demo mode (and tests): case-insensitive match on name or email.
    nonisolated static func demoDirectory(matching q: String) -> [DirectoryPerson] {
        let q = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard q.count >= 2 else { return [] }
        let all = [("Alex Rivera", "alex@example.com"), ("Jordan Kim", "jordan@example.com"),
                   ("Taylor Brooks", "taylor@example.com"), ("Riley Chen", "riley@example.com")]
        return all.filter { $0.0.lowercased().contains(q) || $0.1.contains(q) }.map { DirectoryPerson(name: $0.0, email: $0.1) }
    }

    func searchDirectory(_ q: String) async -> [DirectoryPerson] {
        let q = q.trimmingCharacters(in: .whitespaces)
        if isDemo { return Self.demoDirectory(matching: q) }
        guard q.count >= 2, let acct = accounts.first else { return [] }
        return (try? await GoogleAPI(accountId: acct.id).searchDirectory(q)) ?? []
    }

    /// Busy intervals per email within `window`; a nil entry means that person's availability isn't visible to us.
    func busyRanges(emails: [String], window: Range<Date>, accountId: String?) async -> [String: [Range<Date>]?] {
        guard !emails.isEmpty, let acct = accountId ?? accounts.first?.id else { return [:] }
        return (try? await GoogleAPI(accountId: acct).freeBusy(ids: emails, range: window)) ?? [:]
    }

    /// Your own visible events inside `window`, ignoring one event (the one being edited).
    func myBusy(in window: Range<Date>, excluding eventId: String?) -> [Range<Date>] {
        displayEvents
            .filter { !$0.isOverlay && !$0.isAllDay && !$0.isDeclined && $0.eventId != eventId }
            .compactMap { e -> Range<Date>? in
                let lo = max(e.start, window.lowerBound), hi = min(e.end, window.upperBound)
                return lo < hi ? lo..<hi : nil
            }
    }
}
