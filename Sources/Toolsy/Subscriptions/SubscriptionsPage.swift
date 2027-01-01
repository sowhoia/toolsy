import SwiftUI

struct SubscriptionsPage: View {
    @Environment(SubscriptionStore.self) private var store
    @Environment(\.figureStyle) private var figures
    @State private var position = ScrollPosition()
    @State private var displayedMonth: BillingDay?
    @State private var forecastStart: BillingDay?
    @State private var forecastCurrency: String?
    @State private var selectedDay: BillingDay?
    @State private var showWholeMonth = false
    @State private var editing: Subscription?
    @State private var deleting: Subscription?
    @State private var writeError: String?

    init(showing day: BillingDay? = nil) {
        _selectedDay = State(initialValue: day)
        _displayedMonth = State(initialValue: day?.month)
    }

    private var month: BillingDay { displayedMonth ?? store.today.month }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let error = store.readError {
                        InlineBanner(error, action: .init(title: String(localized: "Try Again"), perform: store.retryLoading))
                    } else {
                        if let warning = store.reminderWarning {
                            InlineBanner(warning, kind: .warning, action: store.canSchedule
                                         ? .init(title: String(localized: "Try Again")) { store.refresh(asking: true) } : nil)
                        }
                        schedule(size: proxy.size)
                        if !store.subscriptions.isEmpty {
                            allSubscriptions(wide: proxy.size.width >= 860)
                        }
                    }
                }
            }
            .scrollPosition($position)
            .debugAnchor("scroll")
        }
        .debugAnchor("subscriptions-page")
        .onAppear { store.refresh() }
        .onChange(of: store.today) {
            if displayedMonth == nil, selectedDay?.month != month { selectedDay = nil }
            if displayedMonth == nil { forecastStart = nil }
        }
        .sheet(item: $editing) { item in
            SubscriptionEditor(item: item) { saved in
                if let next = saved.nextPayment(from: store.today) {
                    displayedMonth = next.month == store.today.month ? nil : next.month
                    selectedDay = nil
                }
            }
        }
        .alert(String(localized: "Delete Subscription?"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { item in
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Delete"), role: .destructive) {
                perform { try store.delete(item) }
            }
            .debugAnchor("subscription-confirm-delete")
        } message: { item in
            let name = String(item.name.prefix(80))
            Text("Remove “\(name)”, its recorded payments and reminders from Toolsy? This won’t cancel the subscription with the provider.")
        }
        .alert(String(localized: "Couldn’t Save Subscriptions"), isPresented: Binding(
            get: { writeError != nil }, set: { if !$0 { writeError = nil } }
        )) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(writeError ?? "")
        }
    }

    @ViewBuilder
    private func schedule(size: CGSize) -> some View {
        let forecast = SubscriptionForecast(showing: month, startingAt: forecastStart ?? store.today.month,
                                            subscriptions: store.subscriptions)
        let payments = forecast.selected.payments
        let spacious = size.width >= 940
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 18) {
                monthTotal(forecast.selected, spacious: spacious)
                Hairline()
                paymentList(payments)
            }
            .padding(.horizontal, Metrics.gridTilePadding)
            .padding(.vertical, 12)
            .frame(width: max(300, size.width * 0.38))
            WorkspaceCard {
                SubscriptionCalendar(today: store.today, payments: payments, spacious: spacious,
                                     displayedMonth: $displayedMonth, selection: $selectedDay)
            }
        }
        PaymentForecastStrip(forecast: forecast, currency: $forecastCurrency) { target in
            forecastStart = forecast.months.first?.id
            displayedMonth = target == store.today.month ? nil : target
            selectedDay = nil
            position.scrollTo(edge: .top)
        }
    }

    private func monthTotal(_ month: SubscriptionForecast.Month, spacious: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Month total")
                    .font(.tileTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                GlassButton(String(localized: "Add Subscription"), icon: "plus", kind: .prominent, action: newSubscription)
                    .keyboardShortcut("n", modifiers: .command)
                    .debugAnchor("subscription-add")
            }
            if month.totals.isEmpty {
                Text("No payments this month")
                    .font(.system(size: spacious ? 32 : 26, weight: .bold))
                    .tracking(-0.6)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let size: CGFloat = month.totals.count > 1 ? 34 : spacious ? 52 : 42
                ForEach(month.totals.keys.sorted(), id: \.self) { code in
                    if let amount = month.totals[code] {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Subscription.money(amount, code))
                                .font(figures.font(size, weight: .bold))
                                .tracking(figures.tracking(size))
                                .lineLimit(1)
                                .minimumScaleFactor(0.45)
                            if let recorded = month.paid[code] {
                                Text("Paid: \(Subscription.money(recorded, code))")
                                    .font(.rowValue)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func paymentList(_ payments: [SubscriptionPayment]) -> some View {
        let current = month == store.today.month
        let upcoming = current && !showWholeMonth
        let shown = selectedDay.map { day in payments.filter { $0.day == day } } ?? (upcoming ? store.upcoming(4) : payments)
        if current, selectedDay == nil, !store.subscriptions.isEmpty {
            HStack(spacing: 6) {
                paymentChoice(false, title: String(localized: "Upcoming payments"))
                paymentChoice(true, title: String(localized: "This month"))
            }
        } else {
            HStack {
                Text(selectedDay?.title ?? (upcoming ? String(localized: "Upcoming payments") : month.monthTitle))
                    .font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 4)
                if shown.count > 4 {
                    Text(shown.count.formatted()).font(.rowValue).foregroundStyle(.secondary)
                }
                if selectedDay != nil {
                    IconButton("xmark", label: upcoming ? String(localized: "Show Upcoming Payments") : month.monthTitle) {
                        selectedDay = nil
                    }
                    .debugAnchor("subscriptions-clear-day")
                }
            }
        }
        if shown.isEmpty {
            if selectedDay != nil {
                Text("No payments on this day. Add a subscription to start on this date.")
                    .foregroundStyle(.secondary)
            } else if !upcoming, !store.subscriptions.isEmpty {
                Text("Select a day to plan a payment.").foregroundStyle(.secondary)
            } else {
                SubscriptionEmptyState()
            }
        } else if shown.count > 4 {
            ScrollView {
                LazyVStack(spacing: 12) { paymentRows(shown) }
            }
            .frame(height: 4 * 34 + 3 * 12)
            .scrollIndicatorsFlash(onAppear: true)
            .id(selectedDay)
            .id(month)
        } else {
            paymentRows(shown)
        }
    }

    private func paymentChoice(_ wholeMonth: Bool, title: String) -> some View {
        ChoiceCell(isSelected: showWholeMonth == wholeMonth, label: title) {
            showWholeMonth = wholeMonth
        } content: {
            Text(title)
                .font(.tileTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 5)
                .frame(height: Metrics.controlHeight)
        }
        .debugAnchor(wholeMonth ? "subscriptions-month-list" : "subscriptions-upcoming")
    }

    private func paymentRows(_ payments: [SubscriptionPayment]) -> some View {
        let hasMarks = payments.contains { $0.day <= store.today || $0.charge != nil }
        return ForEach(payments) { payment in
            HStack(spacing: 12) {
                Button { editing = payment.subscription } label: {
                    PaymentLine(payment: payment)
                }
                .buttonStyle(RowButtonStyle())
                .debugAnchor("subscription-payment:\(payment.id)")
                if payment.day <= store.today || payment.charge != nil {
                    let paid = payment.charge != nil
                    IconButton(paid ? "checkmark.circle.fill" : "circle",
                               label: paid ? String(localized: "Undo Payment Mark") : String(localized: "Mark as Paid"),
                               isOn: paid) {
                        perform {
                            try store.setPaid(!paid, for: payment)
                            // An upcoming payment leaves the list once paid. Keep it on screen for Undo.
                            if selectedDay == nil, month == store.today.month, !showWholeMonth {
                                selectedDay = payment.day
                            }
                        }
                    }
                    .accessibilityValue(payment.name)
                    .debugAnchor("subscription-paid:\(payment.id)")
                } else if hasMarks {
                    Color.clear.frame(width: Metrics.iconButtonSize, height: 1)
                }
            }
            .frame(minHeight: 34)
        }
    }

    private func allSubscriptions(wide: Bool) -> some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("All subscriptions")
                    .font(.system(size: 18, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 16) {
                    Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Next payment").frame(width: 132, alignment: .leading)
                    if wide { Text("Reminder").frame(width: 160, alignment: .leading) }
                    Text("Amount").frame(width: 150, alignment: .trailing)
                    Color.clear.frame(width: 100, height: 1)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                ForEach(store.subscriptions) { item in
                    Hairline()
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                                .font(.rowLabel.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(item.name)
                            Text(item.interval.title).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(item.isPaused ? String(localized: "Paused") : item.nextPayment(from: store.today)?.label(relativeTo: store.today) ?? "–")
                            .foregroundStyle(item.isPaused ? .secondary : .primary)
                            .frame(width: 132, alignment: .leading)
                        if wide {
                            Text(item.reminder.title)
                                .foregroundStyle(.secondary)
                                .frame(width: 160, alignment: .leading)
                        }
                        Text(item.price)
                            .font(.rowValue.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(width: 150, alignment: .trailing)
                            .help(item.price)
                        HStack(spacing: 5) {
                            IconButton("pencil", label: String(localized: "Edit Subscription")) { editing = item }
                                .debugAnchor("subscription-edit:\(item.id)")
                            IconButton(item.isPaused ? "play.fill" : "pause.fill",
                                       label: item.isPaused ? String(localized: "Resume in Toolsy") : String(localized: "Pause in Toolsy")) {
                                var changed = item
                                changed.isPaused.toggle()
                                perform { try store.save(changed) }
                            }
                            .debugAnchor("subscription-pause:\(item.id)")
                            IconButton("trash", label: String(localized: "Delete")) { deleting = item }
                                .debugAnchor("subscription-delete:\(item.id)")
                        }
                    }
                }
            }
        }
    }

    private func newSubscription() {
        let date = selectedDay ?? (month == store.today.month ? store.today : month)
        editing = .draft(on: date)
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            writeError = store.readError ?? error.localizedDescription
        }
    }
}

/// Each row opens the corresponding calendar day, even across month boundaries.
struct SubscriptionsSummary: View {
    @Environment(SubscriptionStore.self) private var store
    @Environment(PanelState.self) private var panel
    let add: () -> Void

    var body: some View {
        let upcoming = store.upcoming(3)
        if store.readError != nil {
            Button { panel.select(.subscriptions) } label: {
                Text("Couldn’t load subscriptions.").foregroundStyle(.secondary)
            }
            .buttonStyle(RowButtonStyle())
        } else if store.subscriptions.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add a subscription to see upcoming payments and set a reminder.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                GlassButton(String(localized: "Add Subscription"), icon: "plus", action: add)
                    .keyboardShortcut("n", modifiers: .command)
                    .debugAnchor("overview-add-subscription")
            }
        } else if upcoming.isEmpty {
            SubscriptionEmptyState()
        } else {
            VStack(spacing: 8) {
                ForEach(upcoming) { payment in
                    Button { panel.push(.payment(payment.day)) } label: {
                        PaymentLine(payment: payment)
                    }
                    .buttonStyle(RowButtonStyle())
                    .debugAnchor("overview-payment:\(payment.id)")
                }
            }
        }
    }
}

private struct PaymentLine: View {
    @Environment(SubscriptionStore.self) private var store
    let payment: SubscriptionPayment

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(payment.name)
                    .font(.rowLabel.weight(.semibold))
                    .help(payment.name)
                    .lineLimit(1)
                let date = payment.day.label(relativeTo: store.today)
                let due = payment.day == store.today && payment.charge == nil
                HStack(spacing: 4) {
                    if due { Circle().fill(StatusLevel.warn.color).frame(width: 6, height: 6) }
                    Text(date)
                    if payment.charge != nil {
                        Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true)
                        Text("Paid")
                    }
                }
                .font(.caption.weight(due ? .semibold : .regular))
                .foregroundStyle(due ? .primary : .secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(payment.price)
                .font(.rowValue.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct SubscriptionEmptyState: View {
    @Environment(SubscriptionStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if store.subscriptions.isEmpty {
                Text("No subscriptions yet").font(.headline)
                Text("Add a subscription to see upcoming payments and set a reminder.")
                    .foregroundStyle(.secondary)
            } else {
                Text("No upcoming payments").foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
