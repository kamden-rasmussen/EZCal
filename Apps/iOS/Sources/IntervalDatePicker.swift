import SwiftUI
import UIKit

/// Compact `UIDatePicker` whose minute interval comes from the "Time picker steps" setting (1, 5 or 15;
/// SwiftUI's `DatePicker` has none; issue #217).
/// The binding is only written when the user changes the picker, so opening the editor on an event whose
/// time is not on an interval mark never rewrites it.
struct IntervalDatePicker: View {
    @AppStorage(CalendarStore.timeStepKey) private var minuteInterval = CalendarStore.defaultTimeStep
    let title: String
    @Binding var selection: Date
    var minimumDate: Date? = nil
    var allDay = false
    var identifier = ""

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            IntervalDatePickerRepresentable(selection: $selection, minimumDate: minimumDate,
                                            allDay: allDay, minuteInterval: [1, 5, 15].contains(minuteInterval) ? minuteInterval : 5,
                                            identifier: identifier)
                .fixedSize()
        }
    }
}

private struct IntervalDatePickerRepresentable: UIViewRepresentable {
    @Binding var selection: Date
    var minimumDate: Date?
    var allDay: Bool
    var minuteInterval: Int
    var identifier: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIDatePicker {
        let p = UIDatePicker()
        p.preferredDatePickerStyle = .compact
        p.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        p.setContentHuggingPriority(.required, for: .horizontal)
        p.accessibilityIdentifier = identifier
        configure(p)
        return p
    }

    /// Compact pickers hug their content; without this the representable can claim the whole row.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIDatePicker, context: Context) -> CGSize? {
        uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }

    func updateUIView(_ p: UIDatePicker, context: Context) {
        context.coordinator.parent = self
        configure(p)
    }

    private func configure(_ p: UIDatePicker) {
        let mode: UIDatePicker.Mode = allDay ? .date : .dateAndTime
        if p.datePickerMode != mode { p.datePickerMode = mode }
        if p.minuteInterval != minuteInterval { p.minuteInterval = minuteInterval }
        if p.minimumDate != minimumDate { p.minimumDate = minimumDate }
        if p.date != selection { p.setDate(selection, animated: false) }
    }

    final class Coordinator: NSObject {
        var parent: IntervalDatePickerRepresentable
        init(_ parent: IntervalDatePickerRepresentable) { self.parent = parent }
        @objc func changed(_ p: UIDatePicker) { parent.selection = p.date }
    }
}
