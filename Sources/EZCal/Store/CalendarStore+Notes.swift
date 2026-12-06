import Foundation

extension CalendarStore {
    /// Whether the detail panel may edit this event's notes in place: the event's own fields must be changeable and
    /// it must not be a coworker/busy-only overlay or a read-only subscription.
    nonisolated static func canEditNotes(_ e: CalEvent) -> Bool {
        e.canModify && !e.isOverlay && !e.isBusyOnly && !e.isICS
    }

    /// Detail-panel notes edit: writes only the notes (this occurrence, for a recurring event), so no trip through the
    /// editor. Notes are plain text here, the same as in the editor, so rich formatting in a Google description is
    /// flattened once the notes are saved.
    func setNotes(_ text: String, for e: CalEvent) async throws {
        let notes = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard notes != e.notes.strippingHTML.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        if isDemo {
            eventsBySource[e.sourceId] = (eventsBySource[e.sourceId] ?? []).map { ev in
                guard ev.id == e.id else { return ev }
                var n = ev; n.notes = notes; return n
            }
            rebuildDisplay()
        } else if e.isEventKit {
            // The Zoom marker lives in the stored notes but never in the visible ones; put it back.
            try EventKitService.shared.setNotes(ZoomNotes.applyingMarker(id: e.zoomMeetingID, to: notes), for: e)
            await reload()
            await refreshUpcoming()
        } else {
            try await GoogleAPI(accountId: e.accountId).patchEvent(calendarId: e.calendarId, eventId: e.eventId,
                                                                   body: ["description": notes])
            await reload()
            await refreshUpcoming()
        }
        // The open panel holds a copy of the event; swap in the refreshed one so the new notes show.
        if case .detail(let cur) = sheet, let updated = displayEvents.first(where: { $0.id == cur.id }) {
            sheet = .detail(updated)
        }
    }
}
