import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

struct PaletteItem: Identifiable {
    let id: String
    var group: String
    var title: String
    var subtitle = ""
    var icon = "•"
    var key = ""
    var tint: Color?
    var run: @MainActor () -> Void
}

/// Keyboard navigation and the command palette.
extension CalendarStore {
    // MARK: - Event focus

    var focusedEvent: CalEvent? { focusedEventID.flatMap { id in displayEvents.first { $0.id == id } } }

    /// The event the Event-menu keys act on: the one open in the detail panel, else the keyboard-focused one.
    /// The panel binds the same bare keys itself, so which handler receives a key press varies; both must agree.
    var commandTarget: CalEvent? {
        if case .detail(let e) = sheet { return e }
        return focusedEvent
    }

    /// Whether the docked event-detail panel (`ContentView`'s right-hand column) is currently open.
    var isShowingDetail: Bool { if case .detail = sheet { return true }; return false }

    var navigableEvents: [CalEvent] {
        let days = visibleDays
        guard let first = days.first, let last = days.last else { return [] }
        let lo = cal.startOfDay(for: first), hi = cal.endOfDay(last)
        return displayEvents
            .filter { $0.start < hi && $0.end > lo }
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.title < $1.title }
    }

    /// Up/down: previous/next event in time order.
    func moveFocus(_ delta: Int) {
        let list = navigableEvents
        guard !list.isEmpty else { return }
        if let id = focusedEventID, let i = list.firstIndex(where: { $0.id == id }) {
            focusedEventID = list[min(max(i + delta, 0), list.count - 1)].id
        } else {
            let now = Date()
            // Nothing focused yet: default to the user's own calendars; followed calendars only as a fallback.
            let own = list.filter(\.isOwn)
            let next = nextMeeting.flatMap { n in list.first { $0.id == n.id } }
            let pick = delta > 0
                ? (next ?? own.first { $0.end >= now } ?? list.first { $0.end >= now } ?? list.first)
                : (own.last ?? list.last)
            focusedEventID = pick?.id
        }
    }

    /// Left/right arrow: with an event focused, focus the event closest to the same time on the neighbouring
    /// day (like up/down, this moves the focus and the date follows it). With nothing focused, move the
    /// calendar itself one step back/forward, same as `[` / `]` (a day, or a week/month in those views).
    func arrowNavigate(_ delta: Int) {
        if focusedEvent != nil { moveFocusDay(delta) } else { step(delta) }
    }

    /// The event closest to the same time on the neighbouring day.
    func moveFocusDay(_ delta: Int) {
        guard let cur = focusedEvent else { return }
        let c = cal
        let tod = cur.start.timeIntervalSince(c.startOfDay(for: cur.start))
        Task { @MainActor in
            var day = c.date(byAdding: .day, value: delta, to: cur.start)!
            for _ in 0..<7 {
                if !visibleDays.contains(where: { c.isDate($0, inSameDayAs: day) }) {
                    anchor = day
                    await reload()
                }
                let (allDay, timed) = events(on: day)
                let pool = timed + allDay
                if let best = pool.min(by: { abs($0.start.timeIntervalSince(c.startOfDay(for: day)) - tod) < abs($1.start.timeIntervalSince(c.startOfDay(for: day)) - tod) }) {
                    focusedEventID = best.id
                    return
                }
                if mode == .day || !visibleDays.contains(where: { c.isDate($0, inSameDayAs: c.date(byAdding: .day, value: delta, to: day)!) }) { break }
                day = c.date(byAdding: .day, value: delta, to: day)!
            }
        }
    }

    // MARK: - Actions

    enum JoinDecision: Equatable { case open(URL), confirm(CalEvent), choose([CalEvent]), error(String) }

    /// Focused event's call (any calendar), else the next upcoming one on one of the user's own calendars. Joins directly only within 10 minutes before
    /// the start through the end; any other meeting asks for confirmation first rather than silently
    /// opening it — see issue #30.
    /// Pulled out from `joinMeeting()` so tests can check the branching without actually opening a URL.
    func joinMeetingDecision() -> JoinDecision {
        if let e = commandTarget {
            guard let url = e.meetingURL else { return .error("That event has no video link.") }
            return e.isJoinable() ? .open(url) : .confirm(e)
        }
        let candidates = CalEvent.joinCandidates(in: upcoming)
        guard let e = candidates.first, let url = e.meetingURL else {
            return .error("No upcoming meeting with a video link.")
        }
        if candidates.count > 1 { return .choose(candidates) }
        return e.isJoinable() ? .open(url) : .confirm(e)
    }

    func joinMeeting() {
        switch joinMeetingDecision() {
        case .open(let url): Platform.open(url)
        case .confirm(let e): joinRequest = e
        case .choose(let list): joinChoices = list
        case .error(let msg): errorMessage = msg
        }
    }

    /// The person picked one of several simultaneous meetings: join it, or confirm first if it is still far off.
    func chooseJoin(_ e: CalEvent) {
        joinChoices = nil
        guard let url = e.meetingURL else { return }
        if e.isJoinable() { Platform.open(url) } else { joinRequest = e }
    }

    /// Confirms joining `joinRequest`, e.g. from the "Join anyway?" dialog.
    func confirmJoin() {
        guard let url = joinRequest?.meetingURL else { return }
        Platform.open(url)
    }

    func openFocused() { if sheet == nil, let e = focusedEvent { sheet = .detail(e) } }
    func editFocused() { if sheet == nil || isShowingDetail, let e = commandTarget, e.canModify || e.isGuestInviteOnly { requestEdit(e) } }
    func deleteFocused() { if sheet == nil || isShowingDetail, let e = commandTarget, e.canEdit { requestDelete(e) } }

    func toggleSidebar() { columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly }

    /// `temporary: true` (plain "p") overlays whoever's picked for this session only; `false` (⇧P)
    /// adds them to the sidebar for good.
    func requestAddPerson(temporary: Bool = false) {
        guard !accounts.isEmpty else { errorMessage = "Connect Google to overlay coworkers."; return }
        addPersonTemporary = temporary
        showAddPerson = true
    }

    func openPalette(_ query: String = "") { paletteQuery = query; sheet = .palette }
    func openShortcuts() { sheet = .shortcuts }
    func openFindTime() {
        guard !accounts.isEmpty else { errorMessage = "Connect Google to check attendees' availability."; return }
        sheet = .findTime
    }
    func openAddSubscription() { sheet = .addSubscription }

    func toggleWeekends() {
        UserDefaults.standard.set(!AppSettings.showWeekends, forKey: "showWeekends")
        scheduleReload()
    }

    func openSettings() {
        #if os(macOS)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        #else
        NotificationCenter.default.post(name: .ezcalOpenSettings, object: nil)
        #endif
    }

    // MARK: - Palette

    func paletteItems(for raw: String) -> [PaletteItem] {
        let q = raw.trimmingCharacters(in: .whitespaces).lowercased()

        // Quick-add: "task: call dentist tomorrow 3pm" creates an Apple Reminders task via EventKit.
        if let parsed = TaskQuickAdd.parse(raw) {
            let title = parsed.title.isEmpty ? "New task" : parsed.title
            let sub = parsed.due.map { "Due " + $0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()) }
                ?? "No due date — add one like “tomorrow 3pm”"
            return [PaletteItem(id: "quicktask", group: "Tasks", title: "Create task “\(title)”", subtitle: sub, icon: "☐", key: "↩",
                                run: { self.quickAddTask(title: title, due: parsed.due, hasDueTime: parsed.hasTime) })]
        }

        var items: [PaletteItem] = []

        func add(_ id: String, _ group: String, _ title: String, icon: String, key: String = "", sub: String = "",
                 tint: Color? = nil, run: @escaping @MainActor () -> Void) {
            items.append(PaletteItem(id: id, group: group, title: title, subtitle: sub, icon: icon, key: key, tint: tint, run: run))
        }

        add("new", "Actions", "New event", icon: "+", key: "N") { self.newDraft() }
        add("join", "Actions", "Join next meeting", icon: "▶", key: "J") { self.joinMeeting() }
        add("findtime", "Actions", "Find a time for coworkers", icon: "⏱", sub: "Best slot across everyone's calendar") { self.openFindTime() }
        add("today", "Go to", "Today", icon: "T", key: "T") { self.goToday() }
        add("next", "Go to", "Next \(mode.title.lowercased())", icon: "→", key: "]") { self.step(1) }
        add("prev", "Go to", "Previous \(mode.title.lowercased())", icon: "←", key: "[") { self.step(-1) }
        add("threeday", "Views", "3 day view", icon: "3", key: "3") { self.setMode(.threeDay) }
        add("eightday", "Views", "8 day view", icon: "8", key: "8") { self.setMode(.eightDay) }
        add("tenday", "Views", "10 day view", icon: "10", key: "0") { self.setMode(.tenDay) }
        add("workweek", "Views", "Work week view (Mon–Fri)", icon: "5", key: "5") { self.setMode(.workWeek) }
        add("week", "Views", "Week view", icon: "W", key: "W") { self.setMode(.week) }
        add("day", "Views", "Day view", icon: "D", key: "D") { self.setMode(.day) }
        add("month", "Views", "Month view", icon: "M", key: "M") { self.setMode(.month) }
        add("weekends", "Views", AppSettings.showWeekends ? "Hide weekends" : "Show weekends", icon: "◫", key: "⌘⇧W") { self.toggleWeekends() }
        add("tz", "Views", secondaryZoneShown ? "Hide time zone" : "Show time zone", icon: "◔") { self.toggleSecondaryZone() }
        add("sidebar", "Views", "Toggle sidebar", icon: "▤", key: "⌘\\") { self.toggleSidebar() }
        add("refresh", "Actions", "Refresh calendars", icon: "↻", key: "⌘R") { Task { await self.refreshAll() } }
        add("addperson", "Coworkers", "Add coworker…", icon: "+", key: "⇧P") { self.requestAddPerson() }
        add("peekperson", "Coworkers", "Peek at a coworker…", icon: "◔", key: "P", sub: "Overlays their calendar for this session only") { self.requestAddPerson(temporary: true) }
        add("addsubscription", "Calendars", "Add calendar by URL…", icon: "+") { self.openAddSubscription() }
        add("shortcuts", "Help", "Keyboard shortcuts", icon: "?", key: "?") { self.openShortcuts() }
        add("settings", "Help", "Settings", icon: "⚙", key: "⌘,") { self.openSettings() }

        for p in people {
            let on = isVisible(p)
            add("person-\(p.id)", "Coworkers", "\(on ? "Hide" : "Show") \(p.name)", icon: p.initials, tint: p.color) { self.toggle(p) }
        }
        for s in calendars {
            let on = isVisible(s)
            let sub = s.isEventKit ? s.groupTitle : (s.isICS ? "Subscribed" : s.accountId)
            add("cal-\(s.id)", "Calendars", "\(on ? "Hide" : "Show") \(s.name)", icon: "●", sub: sub, tint: s.color) { self.toggle(s) }
        }
        for l in tasks.lists {
            let on = tasks.isVisible(l)
            add("tasklist-\(l.id)", "Tasks", "\(on ? "Hide" : "Show") \(l.name)", icon: "☐", tint: l.color) { self.tasks.toggle(l) }
        }

        guard !q.isEmpty else {
            let order = ["Actions", "Go to", "Views", "Coworkers", "Calendars", "Help"]
            return items.filter { ["new", "join", "findtime", "today", "workweek", "week", "day", "month", "peekperson", "addperson", "addsubscription", "shortcuts", "tz"].contains($0.id) || $0.id.hasPrefix("person-") }
                .sorted { (order.firstIndex(of: $0.group) ?? 9) < (order.firstIndex(of: $1.group) ?? 9) }
        }

        let words = q.split(separator: " ").map(String.init)
        var out = items.filter { it in
            let hay = (it.title + " " + it.subtitle + " " + it.group).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }

        // Natural-language date, e.g. "next friday", "sep 30", "go to tomorrow".
        let dateText = q.replacingOccurrences(of: "^(go to|goto|jump to)\\s+", with: "", options: .regularExpression)
        if dateText.count >= 3, let d = Self.parseDate(dateText) {
            out.insert(PaletteItem(id: "date", group: "Go to", title: "Go to \(d.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))",
                                   icon: "→", run: { self.goTo(d) }), at: 0)
        }

        // Add Zoom to the focused event.
        if "add zoom".hasPrefix(q) || q.contains("zoom") {
            if let e = focusedEvent, e.canModify, e.meetingURL == nil, zoomConnected {
                out.append(PaletteItem(id: "zoom", group: "Actions", title: "Add Zoom to “\(e.title)”", icon: "Z",
                                       run: { Task { await self.attachZoom(to: e) } }))
            }
        }

        let hits = displayEvents.filter { !$0.isBusyOnly && $0.title.lowercased().contains(q) }
            .sorted { $0.start < $1.start }.prefix(6)
        for e in hits {
            out.append(PaletteItem(id: "event-\(e.id)", group: "Events", title: e.title,
                                   subtitle: e.start.formatted(.dateTime.weekday(.abbreviated).hour().minute()),
                                   icon: "●", tint: e.color, run: { self.focusedEventID = e.id; self.sheet = .detail(e) }))
        }
        return out
    }

    static func parseDate(_ s: String) -> Date? {
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        return det.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))?.date
    }
}
