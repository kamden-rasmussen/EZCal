import XCTest
@testable import EZCal

@MainActor
final class KeyboardTests: XCTestCase {
    func testNaturalLanguageDates() {
        XCTAssertNotNil(CalendarStore.parseDate("tomorrow"))
        XCTAssertNotNil(CalendarStore.parseDate("next friday"))
        XCTAssertNil(CalendarStore.parseDate("zzzz"))
    }

    func testPaletteDefaultsAndFiltering() {
        let store = CalendarStore()
        let defaults = store.paletteItems(for: "").map(\.id)
        XCTAssertTrue(defaults.contains("new"))
        XCTAssertTrue(defaults.contains("week"))

        let filtered = store.paletteItems(for: "month").map(\.id)
        XCTAssertTrue(filtered.contains("month"))
        XCTAssertFalse(filtered.contains("today"))

        // "go to <date>" yields a jump-to-date command first.
        XCTAssertEqual(store.paletteItems(for: "go to tomorrow").first?.id, "date")
    }

    func testEmptyStoreFocusMovesAreSafe() {
        let store = CalendarStore()
        store.moveFocus(1); store.moveFocus(-1); store.moveFocusDay(1)
        XCTAssertNil(store.focusedEventID)
    }

    func testArrowNavigatesDayWhenNothingFocused() {
        let store = CalendarStore()
        store.mode = .day
        store.focusedEventID = nil
        let start = store.anchor
        store.arrowNavigate(1)
        XCTAssertEqual(store.cal.dateComponents([.day], from: start, to: store.anchor).day, 1)
        store.arrowNavigate(-1); store.arrowNavigate(-1)
        XCTAssertEqual(store.cal.dateComponents([.day], from: start, to: store.anchor).day, -1)
        XCTAssertNil(store.focusedEventID, "day navigation must not focus an event")
    }

    func testArrowStepsAWeekInWeekMode() {
        let store = CalendarStore()
        store.mode = .week
        let start = store.anchor
        store.arrowNavigate(1)
        XCTAssertEqual(store.cal.dateComponents([.day], from: start, to: store.anchor).day, 7)
    }

    func testArrowStepsWhenFocusedEventIsNotDisplayed() {
        let store = CalendarStore()
        store.mode = .day
        store.focusedEventID = "gone"   // stale focus (event no longer loaded) counts as nothing focused
        let start = store.anchor
        store.arrowNavigate(-1)
        XCTAssertEqual(store.cal.dateComponents([.day], from: start, to: store.anchor).day, -1)
    }

    func testDetailPanelDoesNotBlockGridShortcuts() {
        XCTAssertFalse(ActiveSheet.detail(sampleEvent()).blocksGridShortcuts)
        XCTAssertTrue(ActiveSheet.palette.blocksGridShortcuts)
        XCTAssertTrue(ActiveSheet.shortcuts.blocksGridShortcuts)
    }

    // MARK: Drag to move / resize (issue #1)

    func testNudgeFocusedIsSafeWithNoFocusedEvent() {
        let store = CalendarStore()
        store.nudgeFocused(minutes: 15, resize: false)
        store.nudgeFocused(minutes: -15, resize: true)
        XCTAssertNil(store.dragPreview)
    }

    func testCancelDragClearsPreviewAndSetsFlag() {
        let store = CalendarStore()
        store.dragPreview = EventDragPreview(kind: .move, event: sampleEvent(), day: Date(), start: Date(), end: Date())
        store.cancelDrag()
        XCTAssertNil(store.dragPreview)
        XCTAssertTrue(store.dragCancelled)
    }

    private func sampleEvent() -> CalEvent {
        CalEvent(id: "e", eventId: "e", sourceId: "s", calendarId: "c", accountId: "a", uid: "e", title: "Sample",
                 start: Date(), end: Date().addingTimeInterval(1800), isAllDay: false, location: "", notes: "",
                 attendees: [], htmlLink: nil, meetingURL: nil, colorHex: "#fff", sourceName: "",
                 ownerName: nil, isOverlay: false, canEdit: true, isBusyOnly: false, isRecurring: false,
                 zoomMeetingID: nil, isTentative: false, isDeclined: false)
    }

    // MARK: Join confirmation / idle deselect (issue #30)

    private func event(id: String, start: Date, minutes: Int, meetingURL: URL? = URL(string: "https://zoom.us/j/1")) -> CalEvent {
        CalEvent(id: id, eventId: id, sourceId: "s", calendarId: "c", accountId: "a", uid: id, title: id,
                 start: start, end: start.addingTimeInterval(Double(minutes) * 60), isAllDay: false, location: "",
                 notes: "", attendees: [], htmlLink: nil, meetingURL: meetingURL, colorHex: "#fff", sourceName: "",
                 ownerName: nil, isOverlay: false, canEdit: true, isBusyOnly: false, isRecurring: false,
                 zoomMeetingID: nil, isTentative: false, isDeclined: false)
    }

    func testCalEventIsInProgress() {
        let now = Date()
        let e = event(id: "e", start: now.addingTimeInterval(-600), minutes: 30)
        XCTAssertTrue(e.isInProgress(at: now))
        XCTAssertFalse(e.isInProgress(at: now.addingTimeInterval(-700)))   // before it starts
        XCTAssertFalse(e.isInProgress(at: now.addingTimeInterval(1800)))  // after it ends
    }

    func testJoinMeetingAsksToConfirmForFocusedPastEvent() {
        let store = CalendarStore()
        let past = event(id: "past", start: Date().addingTimeInterval(-3600), minutes: 30)
        store.calendars = [Source(id: "s", accountId: "a", calendarId: "c", name: "Cal", colorHex: "#fff", kind: .calendar)]
        store.eventsBySource["s"] = [past]
        store.rebuildDisplay()
        store.focusedEventID = past.id

        store.joinMeeting()
        XCTAssertEqual(store.joinRequest?.id, "past")
        XCTAssertNil(store.errorMessage)
    }

    func testMenuKeysActOnTheOpenPanelEvenWithoutFocus() {
        let store = CalendarStore()
        let open = event(id: "open", start: Date().addingTimeInterval(-300), minutes: 30)
        let other = event(id: "other", start: Date().addingTimeInterval(-300), minutes: 30)
        store.calendars = [Source(id: "s", accountId: "a", calendarId: "c", name: "Cal", colorHex: "#fff", kind: .calendar)]
        store.eventsBySource["s"] = [open, other]
        store.rebuildDisplay()
        store.focusedEventID = other.id
        store.sheet = .detail(open)
        XCTAssertEqual(store.commandTarget?.id, open.id)
        XCTAssertEqual(store.joinMeetingDecision(), .open(open.meetingURL!))

        store.focusedEventID = nil
        XCTAssertEqual(store.commandTarget?.id, open.id)
        store.deleteFocused()
        XCTAssertEqual(store.deleteRequest?.id, open.id)
    }

    func testJoinMeetingOpensDirectlyWhenFocusedEventIsInProgress() {
        // Checks the decision only (never `joinMeeting()` itself here) so this doesn't actually
        // shell out to NSWorkspace and launch a real app during the test run.
        let store = CalendarStore()
        let now = event(id: "now", start: Date().addingTimeInterval(-300), minutes: 30)
        store.calendars = [Source(id: "s", accountId: "a", calendarId: "c", name: "Cal", colorHex: "#fff", kind: .calendar)]
        store.eventsBySource["s"] = [now]
        store.rebuildDisplay()
        store.focusedEventID = now.id

        XCTAssertEqual(store.joinMeetingDecision(), .open(now.meetingURL!))
    }

    func testJoinMeetingOpensDirectlyWithinTenMinutesBeforeStart() {
        let store = CalendarStore()
        let soon = event(id: "soon", start: Date().addingTimeInterval(300), minutes: 30)
        store.calendars = [Source(id: "s", accountId: "a", calendarId: "c", name: "Cal", colorHex: "#fff", kind: .calendar)]
        store.eventsBySource["s"] = [soon]
        store.rebuildDisplay()
        store.focusedEventID = soon.id

        XCTAssertEqual(store.joinMeetingDecision(), .open(soon.meetingURL!))
    }

    func testJoinMeetingConfirmsWhenFocusedEventIsMoreThanTenMinutesAway() {
        let store = CalendarStore()
        let later = event(id: "later", start: Date().addingTimeInterval(1800), minutes: 30)
        store.calendars = [Source(id: "s", accountId: "a", calendarId: "c", name: "Cal", colorHex: "#fff", kind: .calendar)]
        store.eventsBySource["s"] = [later]
        store.rebuildDisplay()
        store.focusedEventID = later.id

        var ranked = later; ranked.sourceRank = 0   // rebuildDisplay stamps the sidebar position
        XCTAssertEqual(store.joinMeetingDecision(), .confirm(ranked))
    }

    func testJoinAsksWhichMeetingWhenTwoStartTogether() {
        let store = CalendarStore()
        let start = Date().addingTimeInterval(-300)
        let a = event(id: "a", start: start, minutes: 30)
        let b = event(id: "b", start: start, minutes: 30, meetingURL: URL(string: "https://meet.google.com/xyz"))
        store.upcoming = [a, b]
        guard case .choose(let list) = store.joinMeetingDecision() else { return XCTFail("expected a choice") }
        XCTAssertEqual(Set(list.map(\.id)), ["a", "b"])
    }

    func testJoinFindsTheMeetingUnderWayPastACallLessEvent() {
        let store = CalendarStore()
        let block = event(id: "block", start: Date().addingTimeInterval(-3600), minutes: 120, meetingURL: nil)
        let call = event(id: "call", start: Date().addingTimeInterval(-300), minutes: 30)
        store.upcoming = [block, call]
        XCTAssertEqual(store.joinMeetingDecision(), .open(call.meetingURL!))
    }

    // MARK: Default picks prefer the user's own calendars (issue #225)

    private func followed(_ e: CalEvent, overlay: Bool = false, ownCalendar: Bool = true, ics: Bool = false) -> CalEvent {
        var f = e
        f.isOverlay = overlay
        f.isOwnCalendar = ownCalendar
        if ics { f.sourceId = "ics|x" }
        return f
    }

    func testJoinIgnoresFollowedCalendarsEvenIfEarlier() {
        let store = CalendarStore()
        let start = Date().addingTimeInterval(-300)
        let theirs = followed(event(id: "theirs", start: start.addingTimeInterval(-300), minutes: 30), overlay: true)
        let shared = followed(event(id: "shared", start: start.addingTimeInterval(-200), minutes: 30), ownCalendar: false)
        let sub = followed(event(id: "sub", start: start.addingTimeInterval(-100), minutes: 30), ics: true)
        let mine = event(id: "mine", start: start, minutes: 30, meetingURL: URL(string: "https://meet.google.com/mine"))
        store.upcoming = [theirs, shared, sub, mine]
        XCTAssertEqual(store.joinMeetingDecision(), .open(mine.meetingURL!))
        XCTAssertEqual(store.nextMeeting?.id, "mine")
    }

    func testJoinWithOnlyFollowedCalendarsFindsNothing() {
        let store = CalendarStore()
        store.upcoming = [followed(event(id: "theirs", start: Date().addingTimeInterval(-300), minutes: 30), overlay: true)]
        XCTAssertEqual(store.joinMeetingDecision(), .error("No upcoming meeting with a video link."))
    }

    func testExplicitlyFocusedFollowedEventStillJoins() {
        let store = CalendarStore()
        let theirs = followed(event(id: "theirs", start: Date().addingTimeInterval(-300), minutes: 30), overlay: true)
        store.calendars = [Source(id: "s", accountId: "a", calendarId: "c", name: "Cal", colorHex: "#fff", kind: .calendar)]
        store.eventsBySource["s"] = [theirs]
        store.rebuildDisplay()
        store.focusedEventID = "theirs"
        XCTAssertEqual(store.joinMeetingDecision(), .open(theirs.meetingURL!))
    }

    func testOwnershipRules() {
        let e = event(id: "e", start: Date(), minutes: 30)
        XCTAssertTrue(e.isOwn)
        XCTAssertFalse(followed(e, overlay: true).isOwn)
        XCTAssertFalse(followed(e, ownCalendar: false).isOwn)
        XCTAssertFalse(followed(e, ics: true).isOwn)
        func src(_ role: String, _ kind: Source.Kind = .calendar, id: String = "cal|a|b") -> Source {
            Source(id: id, accountId: "a", calendarId: "b", name: "n", colorHex: "#fff", kind: kind, accessRole: role)
        }
        XCTAssertTrue(src("owner").isOwned)
        XCTAssertFalse(src("writer").isOwned)
        XCTAssertFalse(src("reader").isOwned)
        XCTAssertFalse(src("owner", .person).isOwned)
        XCTAssertFalse(src("owner", id: "ics|x").isOwned)
    }

    func testInitialFocusPrefersOwnCalendarEvents() {
        let store = CalendarStore()
        let now = Date()
        let theirs = followed(event(id: "a-theirs", start: now.addingTimeInterval(-60), minutes: 60, meetingURL: nil), overlay: true)
        let mine = event(id: "b-mine", start: now.addingTimeInterval(600), minutes: 30, meetingURL: nil)
        store.calendars = [Source(id: "s", accountId: "a", calendarId: "c", name: "Cal", colorHex: "#fff", kind: .calendar)]
        store.eventsBySource["s"] = [theirs, mine]
        store.rebuildDisplay()
        store.focusedEventID = nil
        store.moveFocus(1)
        XCTAssertEqual(store.focusedEventID, "b-mine")
        // Once focused, arrow keys still travel through every event.
        store.moveFocus(-1)
        XCTAssertEqual(store.focusedEventID, "a-theirs")
    }

    func testJoinMeetingWithNoFocusAndNoUpcomingShowsError() {
        let store = CalendarStore()
        store.joinMeeting()
        XCTAssertNil(store.joinRequest)
        XCTAssertEqual(store.errorMessage, "No upcoming meeting with a video link.")
    }

    func testJoinMeetingOnFocusedEventWithNoLinkShowsError() {
        let store = CalendarStore()
        let noLink = event(id: "nolink", start: Date().addingTimeInterval(-300), minutes: 30, meetingURL: nil)
        store.calendars = [Source(id: "s", accountId: "a", calendarId: "c", name: "Cal", colorHex: "#fff", kind: .calendar)]
        store.eventsBySource["s"] = [noLink]
        store.rebuildDisplay()
        store.focusedEventID = noLink.id

        store.joinMeeting()
        XCTAssertNil(store.joinRequest)
        XCTAssertEqual(store.errorMessage, "That event has no video link.")
    }

    func testIdleExceeded() {
        let now = Date()
        XCTAssertFalse(CalendarStore.idleExceeded(lastInteraction: now.addingTimeInterval(-119), now: now))
        XCTAssertTrue(CalendarStore.idleExceeded(lastInteraction: now.addingTimeInterval(-120), now: now))
    }

    func testDeselectIfIdleClearsFocusAndMatchingDetailPanel() {
        let store = CalendarStore()
        let e = sampleEvent()
        store.focusedEventID = e.id
        store.sheet = .detail(e)
        store.lastInteractionAt = Date().addingTimeInterval(-121)

        store.deselectIfIdle()
        XCTAssertNil(store.focusedEventID)
        XCTAssertNil(store.sheet)
    }

    func testDeselectIfIdleLeavesUnrelatedSheetAlone() {
        let store = CalendarStore()
        store.focusedEventID = "e"
        store.sheet = .palette
        store.lastInteractionAt = Date().addingTimeInterval(-121)

        store.deselectIfIdle()
        XCTAssertNil(store.focusedEventID)
        XCTAssertEqual(store.sheet?.id, "palette")
    }

    func testDeselectIfIdleDoesNothingBeforeTimeout() {
        let store = CalendarStore()
        store.focusedEventID = "e"
        store.lastInteractionAt = Date().addingTimeInterval(-10)

        store.deselectIfIdle()
        XCTAssertEqual(store.focusedEventID, "e")
    }
}
