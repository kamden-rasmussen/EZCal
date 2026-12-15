import XCTest
@testable import EZCal

final class AttendeeRSVPTests: XCTestCase {
    private let list = [
        Attendee(email: "me@x.com", name: "Me", response: "needsAction", isSelf: true),
        Attendee(email: "a@x.com", name: "A", response: "accepted", isOrganizer: true),
        Attendee(email: "b@x.com", name: "B", response: "declined")]

    func testRSVPChangesOnlySelf() {
        let out = CalendarStore.attendeesSettingSelfResponse(list, to: "tentative")
        XCTAssertEqual(out.map(\.response), ["tentative", "accepted", "declined"])
        XCTAssertEqual(out.map(\.email), list.map(\.email))
    }

    func testDemoDirectoryMatchesNameOrEmailCaseInsensitively() {
        XCTAssertEqual(CalendarStore.demoDirectory(matching: "ALEX").map(\.email), ["alex@example.com"])
        XCTAssertEqual(CalendarStore.demoDirectory(matching: "jordan@").map(\.name), ["Jordan Kim"])
        XCTAssertTrue(CalendarStore.demoDirectory(matching: "a").isEmpty, "needs two characters")
        XCTAssertTrue(CalendarStore.demoDirectory(matching: "zzzz").isEmpty)
    }
}

final class RSVPStatusTests: XCTestCase {
    private func event(_ response: String?, overlay: Bool = false) -> CalEvent {
        CalEvent(id: "1", eventId: "1", sourceId: "s", calendarId: "c", accountId: "a", uid: "1",
                 title: "T", start: Date(), end: Date().addingTimeInterval(3600), isAllDay: false,
                 location: "", notes: "",
                 attendees: response.map { [Attendee(email: "me@x.com", response: $0, isSelf: true)] } ?? [],
                 htmlLink: nil, meetingURL: nil, colorHex: "#fff", sourceName: "", ownerName: nil,
                 isOverlay: overlay, canEdit: true, isBusyOnly: false, isRecurring: false,
                 isTentative: false, isDeclined: false)
    }

    func testMapsResponseToStatus() {
        XCTAssertEqual(event("needsAction").rsvp, .needsAction)
        XCTAssertEqual(event("tentative").rsvp, .tentative)
        XCTAssertEqual(event("declined").rsvp, .declined)
        XCTAssertEqual(event("accepted").rsvp, .accepted)
    }

    func testNoInvitationOrOverlayHasNoStatus() {
        XCTAssertEqual(event(nil).rsvp, .none)
        XCTAssertEqual(event("needsAction", overlay: true).rsvp, .none)
    }
}
