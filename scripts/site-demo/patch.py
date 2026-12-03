"""Applies demo-recording hooks to a COPY of the app sources. The real app is never modified.
Each replacement must match exactly once; if the app code changes, this fails loudly and needs updating."""
import pathlib, sys

root = pathlib.Path(sys.argv[1]) / "Sources/EZCal"


def sub(f, old, new):
    p = root / f
    s = p.read_text()
    if s.count(old) != 1:
        sys.exit(f"patch.py: expected one match in {f} for: {old!r} (found {s.count(old)})")
    p.write_text(s.replace(old, new))


sub("Views/PaletteView.swift", ".onChange(of: query) { _, _ in selected = 0 }",
    ".onChange(of: query) { _, _ in selected = 0 }\n"
    "        .onChange(of: DemoRemote.shared.query) { _, q in query = q }\n"
    "        .onChange(of: DemoRemote.shared.runTick) { _, _ in run(selected) }")
sub("Views/EventEditorView.swift", ".onAppear { titleFocused = true }",
    ".onAppear { titleFocused = true }\n"
    "        .onChange(of: DemoRemote.shared.title) { _, t in draft.title = t }\n"
    "        .onChange(of: DemoRemote.shared.saveTick) { _, _ in submit() }\n"
    "        .onChange(of: DemoRemote.shared.findTick) { _, _ in showFindTime = true }")
sub("EZCalApp.swift", "DebugSnapshot.scheduleIfRequested(store: s)",
    "DebugSnapshot.scheduleIfRequested(store: s)\n        DemoDirector.start(store: s)")
# grids open at 08:00 whatever time you record
for f, proxy in (("Views/WeekScrollView.swift", "vproxy"), ("Views/TimeGridView.swift", "proxy")):
    sub(f, proxy + '.scrollTo("hour-\\(min(max(now - 4, start), start + 2))", anchor: .top)', proxy + '.scrollTo("hour-8", anchor: .top)')
# fill the whole month view
sub("Store/Demo.swift", "for w in -1...1 {", "for w in -5...6 {")
# demo coworkers have availability
anchor = "        guard !emails.isEmpty, let acct = accountId ?? accounts.first?.id else { return [:] }\n"
sub("Store/CalendarStore.swift", anchor, """        if isDemo {
            var out: [String: [Range<Date>]?] = [:]
            for m in emails {
                guard let person = people.first(where: { $0.name.lowercased().hasPrefix(String(m.prefix(while: { $0 != "@" }))) }) else { continue }
                out[m] = .some((eventsBySource[person.id] ?? []).filter { !$0.isAllDay && $0.start < window.upperBound && $0.end > window.lowerBound }.map { $0.start..<$0.end })
            }
            return out
        }
""" + anchor)
