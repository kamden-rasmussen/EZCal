import XCTest
@testable import EZCal

final class NotesEditTests: XCTestCase {
    private func event(_ role: String, organizer: String = "") throws -> CalEvent {
        let src = Source(id: "cal|a@x.com|a@x.com", accountId: "a@x.com", calendarId: "a@x.com", name: "Me",
                         colorHex: "#FF0000", kind: .calendar, accessRole: role)
        let json = """
        {"id":"e1","status":"confirmed","summary":"Sync","iCalUID":"e1@google.com",
         "start":{"dateTime":"2030-01-01T10:00:00Z"},"end":{"dateTime":"2030-01-01T11:00:00Z"}\(organizer)}
        """
        return try XCTUnwrap(EventMapper.map(try JSONDecoder().decode(GEvent.self, from: Data(json.utf8)), source: src))
    }

    func testOwnEventNotesAreEditable() throws {
        XCTAssertTrue(CalendarStore.canEditNotes(try event("owner")))
    }

    func testReadOnlyCalendarNotesAreNot() throws {
        XCTAssertFalse(CalendarStore.canEditNotes(try event("reader")))
    }

    func testOthersEventWithoutGuestEditRightsIsNot() throws {
        XCTAssertFalse(CalendarStore.canEditNotes(try event("writer", organizer: ",\"organizer\":{\"email\":\"b@x.com\"}")))
    }

    func testOverlayAndBusyOnlyAreNot() throws {
        var e = try event("owner")
        e.isOverlay = true
        XCTAssertFalse(CalendarStore.canEditNotes(e))
        e.isOverlay = false; e.isBusyOnly = true
        XCTAssertFalse(CalendarStore.canEditNotes(e))
    }
}
