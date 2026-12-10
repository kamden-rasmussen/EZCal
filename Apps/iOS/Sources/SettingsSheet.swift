import SwiftUI
import WidgetKit

struct SettingsSheet: View {
    @Environment(CalendarStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("defaultDuration") private var duration = 60
    @AppStorage("notificationsEnabled") private var notificationsEnabled = false
    @AppStorage("notificationLeadMinutes") private var notificationLeadMinutes = 5
    @AppStorage("notificationVideoOnly") private var notificationVideoOnly = false
    @AppStorage("showWeekends") private var showWeekends = true
    @AppStorage("firstWeekday") private var firstWeekday = 0
    @AppStorage("defaultVideo") private var defaultVideo = "none"
    @AppStorage("hourHeight") private var hourHeight = 56.0
    @AppStorage("overlapLayoutMode") private var overlapLayoutMode = OverlapLayoutMode.sideBySide.rawValue
    @AppStorage(CalendarStore.refreshIntervalKey) private var refreshInterval = CalendarStore.defaultRefreshInterval
    @AppStorage(WidgetShared.refreshMinutesKey, store: WidgetShared.defaults) private var widgetRefreshMinutes = WidgetShared.defaultRefreshMinutes
    @AppStorage(HomeTab.showAgendaKey) private var showAgenda = true
    @AppStorage(CalendarStore.weekSwipeByDayKey) private var swipeByDay = true
    @AppStorage(CalendarStore.timeStepKey) private var timeStep = CalendarStore.defaultTimeStep
    @AppStorage("sameTimeOrder") private var sameTimeOrder = SameTimeOrder.startFirst.rawValue
    @AppStorage(AppearanceSetting.key) private var appearance = AppearanceSetting.system.rawValue
    @State private var permissionDeniedAlert = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Accounts") {
                    LabeledContent("Device calendars (iCloud etc.)", value: store.eventKitEnabled ? "Connected" : "Not connected")
                        .accessibilityIdentifier("settingsDevice")
                    LabeledContent("Zoom", value: "Not set up on iOS yet")
                }
                Section("Google Calendar") {
                    ForEach(store.accounts) { a in
                        HStack {
                            Text(a.email)
                            Spacer()
                            Button("Remove", role: .destructive) { store.signOut(a) }
                                .accessibilityIdentifier("removeGoogle-\(a.email)")
                        }
                    }
                    if store.googleNeedsSignIn {
                        Text("Your Google sign-in expired. Sign in again to keep Google events up to date.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    Button {
                        Task { await store.signIn() }
                    } label: {
                        Label(store.isSigningIn ? "Waiting for Google…" : (store.accounts.isEmpty ? "Sign in with Google" : "Add another Google account"),
                              systemImage: "person.badge.plus")
                    }
                    .disabled(store.isSigningIn || !AppSettings.hasGoogleCredentials)
                    .accessibilityIdentifier("googleSignInButton")
                    if let e = store.errorMessage, !store.accounts.isEmpty || !store.eventKitEnabled {
                        Text(e).font(.footnote).foregroundStyle(.red)
                    }
                }
                Section("Calendar view") {
                    Toggle("Show weekends", isOn: $showWeekends)
                        .accessibilityIdentifier("showWeekendsToggle")
                        .onChange(of: showWeekends) { _, _ in store.scheduleReload() }
                    Picker("Week starts on", selection: $firstWeekday) {
                        Text("System default").tag(0)
                        Text("Sunday").tag(1)
                        Text("Monday").tag(2)
                        Text("Saturday").tag(7)
                    }
                    .accessibilityIdentifier("weekStartPicker")
                    .onChange(of: firstWeekday) { _, _ in store.scheduleReload() }
                    LabeledContent("Hour height") {
                        Slider(value: $hourHeight, in: AppSettings.hourHeightRange).frame(width: 160)
                            .accessibilityIdentifier("hourHeightSlider")
                    }
                    Picker("Overlapping events", selection: $overlapLayoutMode) {
                        Text("Side by side").tag(OverlapLayoutMode.sideBySide.rawValue)
                        Text("Overlap (cascade)").tag(OverlapLayoutMode.cascade.rawValue)
                        Text("Auto").tag(OverlapLayoutMode.auto.rawValue)
                    }
                    .accessibilityIdentifier("overlapLayoutPicker")
                    Toggle("Swipe by day", isOn: $swipeByDay)
                    Picker("Time picker steps", selection: $timeStep) {
                        ForEach(CalendarStore.timeStepChoices, id: \.minutes) { Text($0.label).tag($0.minutes) }
                    }
                    .accessibilityIdentifier("timeStepPicker")
                    Toggle("Show Agenda", isOn: $showAgenda)
                        .accessibilityIdentifier("showAgendaToggle")
                    Picker("Check for changes", selection: $refreshInterval) {
                        ForEach(CalendarStore.refreshIntervalChoices, id: \.seconds) { Text($0.label).tag($0.seconds) }
                    }
                    Picker("Order overlapping events", selection: $sameTimeOrder) {
                        Text("By start time").tag(SameTimeOrder.startFirst.rawValue)
                        Text("By calendar order").tag(SameTimeOrder.calendarFirst.rawValue)
                    }
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppearanceSetting.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .accessibilityIdentifier("appearancePicker")
                }
                Section("Working hours") { WorkingHoursSettingsRows() }
                Section("New events") {
                    Picker("Default length", selection: $duration) {
                        ForEach([15, 30, 45, 60, 90, 120], id: \.self) { Text("\($0) min").tag($0) }
                    }
                    Picker("Add video to new events", selection: $defaultVideo) {
                        Text("Never").tag("none")
                        Text("Zoom").tag("zoom")
                        Text("Google Meet").tag("meet")
                    }
                    .accessibilityIdentifier("defaultVideoPicker")
                }
                Section("Default alerts for new events") { DefaultAlertsSettingsRows() }
                Section("Default calendar for new events") { DefaultCalendarSettingsRows() }
                Section("My calendars") { MyCalendarsSettingsRows() }
                Section("Widget") {
                    Picker("Refresh", selection: $widgetRefreshMinutes) {
                        ForEach(WidgetShared.refreshChoices, id: \.minutes) { Text($0.label).tag($0.minutes) }
                    }
                    .accessibilityIdentifier("widgetRefreshPicker")
                    .onChange(of: widgetRefreshMinutes) { _, _ in WidgetCenter.shared.reloadAllTimelines() }
                    Text("How often the widget asks iOS to update. iOS decides the real timing and may refresh less often.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Meeting reminders") {
                    Toggle("Notify me before meetings", isOn: $notificationsEnabled)
                        .accessibilityIdentifier("notificationsToggle")
                        .onChange(of: notificationsEnabled) { _, _ in Task { await store.rescheduleNotifications() } }
                    Picker("Remind me", selection: $notificationLeadMinutes) {
                        Text("1 minute before").tag(1)
                        Text("5 minutes before").tag(5)
                        Text("10 minutes before").tag(10)
                        Text("15 minutes before").tag(15)
                    }
                    .disabled(!notificationsEnabled)
                    .onChange(of: notificationLeadMinutes) { _, _ in Task { await store.rescheduleNotifications() } }
                    Toggle("Only for events with a video link", isOn: $notificationVideoOnly)
                        .disabled(!notificationsEnabled)
                        .onChange(of: notificationVideoOnly) { _, _ in Task { await store.rescheduleNotifications() } }
                    Button("Send test notification") {
                        Task {
                            let ok = await store.sendTestNotification()
                            if !ok { permissionDeniedAlert = true }
                        }
                    }
                    Text("A notification appears a few minutes before each upcoming meeting, with a Join button when it has a video link.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .sheetSurfaceBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("settingsDoneButton") } }
            .alert("Notifications permission denied", isPresented: $permissionDeniedAlert) {
                Button("OK", role: .cancel) {}
            } message: { Text("Enable EZCal in Settings → Notifications.") }
        }
        .presentationDetents([.medium, .large])
    }
}
