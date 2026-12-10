import SwiftUI

/// Form rows for Settings → "My calendars" (automatic or an explicit checklist). Shared by the macOS
/// SettingsView and the iOS SettingsSheet; drop it inside a `Form`/`Section`.
struct MyCalendarsSettingsRows: View {
    @Environment(CalendarStore.self) private var store
    @AppStorage(MyCalendarsSettings.defaultsKey) private var raw = ""

    private var selectable: [Source] { store.calendars.filter(MyCalendarsSettings.isSelectable) }

    private var settings: Binding<MyCalendarsSettings> {
        Binding(get: { MyCalendarsSettings(rawValue: raw) }, set: { raw = $0.rawValue })
    }

    var body: some View {
        let s = settings
        Picker("Which calendars are mine", selection: Binding(
            get: { s.wrappedValue.mode },
            set: { mode in
                var v = s.wrappedValue
                // Start the checklist from what automatic would pick, so switching doesn't empty everything.
                if mode == .custom, v.sourceIds.isEmpty { v.sourceIds = MyCalendarsSettings.automaticIds(in: selectable) }
                v.mode = mode
                s.wrappedValue = v
            })) {
            ForEach(MyCalendarsMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if s.wrappedValue.mode == .custom {
            ForEach(groups, id: \.title) { group in
                Text(group.title).font(.caption).foregroundStyle(.secondary)
                ForEach(group.sources) { src in
                    Toggle(src.name, isOn: Binding(
                        get: { s.wrappedValue.sourceIds.contains(src.id) },
                        set: { on in
                            if on { s.wrappedValue.sourceIds.insert(src.id) } else { s.wrappedValue.sourceIds.remove(src.id) }
                        }))
                }
            }
        }
        Text("J, the menu bar and next-meeting picks only consider these calendars.")
            .font(.caption).foregroundStyle(.secondary)
            .onChange(of: raw) { _, _ in store.myCalendarsChanged() }
    }

    private var groups: [(title: String, sources: [Source])] {
        var order: [String] = []
        var by: [String: [Source]] = [:]
        for src in selectable {
            if by[src.groupTitle] == nil { order.append(src.groupTitle) }
            by[src.groupTitle, default: []].append(src)
        }
        return order.map { ($0, by[$0] ?? []) }
    }
}
