import XCTest
@testable import EZCal

final class MyCalendarsTests: XCTestCase {
    private let now = Date()

    private func event(_ id: String, source: String = "s", uid: String? = nil, startsIn m: Double = 30,
                       own: Bool = true, overlay: Bool = false) -> CalEvent {
        let start = now.addingTimeInterval(m * 60)
        return CalEvent(id: id, eventId: id, sourceId: source, calendarId: "c", accountId: "a", uid: uid ?? id, title: id,
                        start: start, end: start.addingTimeInterval(1800), isAllDay: false, location: "",
                        notes: "", attendees: [], htmlLink: nil, meetingURL: URL(string: "https://zoom.us/j/1"),
                        colorHex: "#fff", sourceName: "", ownerName: nil, isOverlay: overlay, canEdit: true,
                        isBusyOnly: false, isRecurring: false, zoomMeetingID: nil, isTentative: false,
                        isDeclined: false, isOwnCalendar: own)
    }

    func testAutomaticKeepsStampedValue() {
        let s = MyCalendarsSettings()
        XCTAssertTrue(s.isOwnCalendar(sourceId: "x", automatic: true))
        XCTAssertFalse(s.isOwnCalendar(sourceId: "x", automatic: false))
    }

    func testCustomUsesPickedSetAndIgnoresStamp() {
        var s = MyCalendarsSettings()
        s.mode = .custom
        s.sourceIds = ["ek|a", "ghost"]
        XCTAssertTrue(s.isOwnCalendar(sourceId: "ek|a", automatic: false))
        XCTAssertFalse(s.isOwnCalendar(sourceId: "ek|b", automatic: true))
    }

    func testCustomNeverCountsICSOrPeople() {
        var s = MyCalendarsSettings()
        s.mode = .custom
        s.sourceIds = ["ics|1", "person|a|b"]
        XCTAssertFalse(s.isOwnCalendar(sourceId: "ics|1", automatic: true))
        XCTAssertFalse(s.isOwnCalendar(sourceId: "person|a|b", automatic: true))
    }

    func testStaleIdsAreHarmlessAndEmptyCustomMeansNoneOwn() {
        var s = MyCalendarsSettings()
        s.mode = .custom
        s.sourceIds = ["gone"]
        let out = s.apply(to: [event("a", source: "ek|a"), event("b", source: "ek|b")])
        XCTAssertEqual(out.map(\.isOwn), [false, false])
    }

    func testApplyRestampsEvents() {
        var s = MyCalendarsSettings()
        s.mode = .custom
        s.sourceIds = ["shared"]
        let out = s.apply(to: [event("a", source: "shared", own: false), event("b", source: "mine", own: true)])
        XCTAssertEqual(out.map(\.isOwn), [true, false])
        // Automatic leaves events untouched.
        XCTAssertEqual(MyCalendarsSettings().apply(to: [event("c", own: false)]).map(\.isOwn), [false])
    }

    func testRawValueRoundTripAndGarbage() {
        var s = MyCalendarsSettings()
        s.mode = .custom
        s.sourceIds = ["a", "b"]
        XCTAssertEqual(MyCalendarsSettings(rawValue: s.rawValue), s)
        XCTAssertEqual(MyCalendarsSettings(rawValue: "not json"), MyCalendarsSettings())
        XCTAssertEqual(MyCalendarsSettings(rawValue: ""), MyCalendarsSettings())
    }

    func testAutomaticIdsOnlyOwned() {
        func src(_ id: String, _ role: String, _ kind: Source.Kind = .calendar) -> Source {
            Source(id: id, accountId: "a", calendarId: id, name: id, colorHex: "#fff", kind: kind, accessRole: role)
        }
        XCTAssertEqual(MyCalendarsSettings.automaticIds(in: [src("a", "owner"), src("b", "reader"), src("ics|c", "owner")]), ["a"])
    }

    // MARK: tiebreak

    func testDedupeKeepsDefaultCalendarCopy() {
        let a = event("a", source: "work", uid: "inv"), b = event("b", source: "home", uid: "inv")
        XCTAssertEqual(UpcomingPlanner.upcoming(from: [a, b], now: now, preferredSourceId: "home").map(\.id), ["b"])
        XCTAssertEqual(UpcomingPlanner.upcoming(from: [a, b], now: now, preferredSourceId: "work").map(\.id), ["a"])
    }

    func testDedupeWithoutPreferenceKeepsFirstOwnAndOwnBeatsFollowed() {
        let a = event("a", source: "work", uid: "inv"), b = event("b", source: "home", uid: "inv")
        XCTAssertEqual(UpcomingPlanner.upcoming(from: [a, b], now: now, preferredSourceId: nil).map(\.id), ["a"])
        let f = event("f", source: "fol", uid: "inv", own: false)
        XCTAssertEqual(UpcomingPlanner.upcoming(from: [f, a], now: now, preferredSourceId: "fol").map(\.id), ["a"])
    }

    // MARK: notifications

    func testNotificationsSkipFollowedCalendars() {
        let mine = event("m", startsIn: 30), followed = event("f", startsIn: 30, own: false)
        let plan = NotificationPlanner.plan(events: [mine, followed], now: now, leadMinutes: 5, videoOnly: false)
        XCTAssertEqual(plan.map(\.eventID), ["m"])
    }
}
