import SwiftUI

struct SubscriptionEditor: View {
    @Environment(SubscriptionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    private enum Field { case name, amount }
    @FocusState private var focused: Field?
    @State private var hovered: Field?
    @State private var draft: Subscription
    @State private var amount: String
    @State private var writeError: String?
    private let isNew: Bool
    private let onSave: (Subscription) -> Void

    init(item: Subscription, onSave: @escaping (Subscription) -> Void) {
        _draft = State(initialValue: item)
        isNew = item.name.isEmpty
        let formatted = item.amount.formatted(.number.grouping(.never).precision(.fractionLength(0...4)))
        _amount = State(initialValue: isNew ? "" : formatted)
        self.onSave = onSave
    }

    private var currencies: [String] {
        let common = [Locale.current.currency?.identifier, "USD", "EUR", "RUB", "GBP"].compactMap { $0 }
        var seen = Set<String>()
        return (common + Locale.commonISOCurrencyCodes.sorted() + [draft.currency]).filter { seen.insert($0).inserted }
    }

    private var validated: Subscription? {
        guard let parsed = Subscription.parseAmount(amount) else { return nil }
        var item = draft
        item.amount = parsed
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return item.isValid ? item : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? String(localized: "Add Subscription") : String(localized: "Edit Subscription"))
                .font(.pageTitle)
                .tracking(-0.5)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                input(.name, title: String(localized: "Name"), text: $draft.name)
                    .debugAnchor("subscription-name")
                HStack(alignment: .bottom, spacing: 10) {
                    input(.amount, title: String(localized: "Amount"), text: $amount)
                        .debugAnchor("subscription-amount")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Currency").font(.tileTitle).foregroundStyle(.secondary)
                        MenuPicker(selection: $draft.currency,
                                   options: currencies.map { PickerOption(value: $0, label: $0) },
                                   label: String(localized: "Currency"), fillsWidth: true)
                            .frame(width: 96, height: 34)
                            .debugAnchor("subscription-currency")
                    }
                }
                if !amount.isEmpty && Subscription.parseAmount(amount) == nil {
                    Text("Enter a positive amount with up to 12 digits before the decimal separator and 4 after it.")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Hairline()
            VStack(spacing: 10) {
                HStack {
                    Text("First payment")
                    Spacer()
                    DatePicker(String(localized: "First payment"), selection: Binding(
                        get: { draft.firstPayment.date }, set: { draft.firstPayment = BillingDay(pickerDate: $0) }
                    ), in: BillingDay.bounds, displayedComponents: .date)
                    .environment(\.calendar, BillingDay.calendar)
                    .environment(\.timeZone, .gmt)
                    .labelsHidden()
                    .debugAnchor("subscription-date")
                }
                HStack {
                    Text("Repeat")
                    Spacer()
                    MenuPicker(selection: $draft.interval, options: Subscription.Interval.allCases.map {
                        PickerOption(value: $0, label: $0.title)
                    }, label: String(localized: "Repeat"))
                    .debugAnchor("subscription-interval")
                }
                HStack {
                    Text("Reminder")
                    Spacer()
                    MenuPicker(selection: $draft.reminder, options: Subscription.Reminder.allCases.map {
                        PickerOption(value: $0, label: $0.title)
                    }, label: String(localized: "Reminder"))
                    .debugAnchor("subscription-reminder")
                }
            }
            .font(.rowLabel)
            VStack(alignment: .leading, spacing: 4) {
                if draft.isPaused {
                    Text("Paused in Toolsy. Resume to include payments and reminders.")
                } else if let next = draft.nextPayment(from: store.today) {
                    Text("Next payment on \(next.title)")
                    if draft.reminder != .off && !store.canSchedule {
                        Text("Payment reminders are disabled in this session.")
                    } else if let start = SubscriptionReminder.firstDay(after: .now),
                              let reminder = SubscriptionReminder(draft, from: start) {
                        Text("Next reminder on \(reminder.day.title) at 09:00 local time")
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if let writeError {
                InlineBanner(writeError)
            }
            HStack {
                Spacer()
                GlassButton(String(localized: "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .debugAnchor("subscription-cancel")
                GlassButton(String(localized: "Save"), kind: .prominent, action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validated == nil || store.readError != nil)
                    .debugAnchor("subscription-save")
            }
        }
        .padding(24)
        .frame(width: 452)
        .tint(.ink)
        .onSubmit {
            if validated != nil && store.readError == nil { save() }
        }
        .onAppear { focused = .name }
    }

    private func input(_ field: Field, title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.tileTitle).foregroundStyle(.secondary)
            TextField(title, text: text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .medium).monospacedDigit())
                .focused($focused, equals: field)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Metrics.innerRadius)
                    shape.fill(Color.ink.opacity(hovered == field ? 0.09 : 0.055))
                    shape.strokeBorder(Color.ink.opacity(focused == field ? 0.8 : 0.12), lineWidth: 1.5)
                }
                .onHover { hovered = $0 ? field : nil }
                .animation(Motion.fade, value: hovered)
                .animation(Motion.fade, value: focused)
        }
    }

    private func save() {
        guard let item = validated else { return }
        do {
            try store.save(item)
            onSave(item)
            dismiss()
        } catch {
            writeError = store.readError ?? String(localized: "Couldn’t save this subscription. \(error.localizedDescription)")
        }
    }
}
