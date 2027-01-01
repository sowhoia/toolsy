import SwiftUI

struct PaymentForecastStrip: View {
    let forecast: SubscriptionForecast
    @Binding var currency: String?
    let select: (BillingDay) -> Void
    @FocusState private var hasFocus: Bool

    var body: some View {
        let currencies = forecast.currencies
        if let code = currencies.first(where: { $0 == currency }) ?? currencies.first {
            let totals = forecast.months.map { $0.totals[code, default: 0] }
            let paid = forecast.months.reduce(Decimal.zero) { $0 + $1.paid[code, default: 0] }
            let planned = totals.reduce(0, +) - paid
            let peak = totals.max() ?? 0
            VStack(spacing: 14) {
                HStack(spacing: 16) {
                    Text("Payment forecast")
                        .font(.system(size: 17, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if currencies.count > 1 {
                        currencyPicker(currencies, selected: code)
                            .debugAnchor("subscriptions-forecast-currency")
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        Circle().fill(Color.ink).frame(width: 7, height: 7)
                        Text("Planned: \(Subscription.money(planned, code))")
                    }
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Paid: \(Subscription.money(paid, code))")
                    }
                }
                .font(.rowValue)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                EqualColumns(spacing: 6) {
                    ForEach(forecast.months) { month in
                        monthButton(month, code: code, peak: peak)
                    }
                }
                .focusable(interactions: .edit)
                .focused($hasFocus)
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    guard press.modifiers.isEmpty,
                          let target = forecast.selected.id.adding(.month, press.key == .leftArrow ? -1 : 1),
                          forecast.months.contains(where: { $0.id == target }) else { return .ignored }
                    select(target)
                    return .handled
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .groupSurface(radius: 20)
            .debugAnchor("subscriptions-forecast")
        }
    }

    @ViewBuilder
    private func currencyPicker(_ codes: [String], selected: String) -> some View {
        if codes.count <= 3 {
            HStack(spacing: 4) {
                ForEach(codes, id: \.self) { code in
                    ChoiceCell(isSelected: code == selected, label: code) { currency = code } content: {
                        Text(code).font(.tileTitle).frame(height: Metrics.controlHeight)
                    }
                    .frame(width: 48)
                    .debugAnchor("subscriptions-forecast-currency:\(code)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Currency"))
        } else {
            MenuPicker(selection: Binding(get: { selected }, set: { currency = $0 }),
                       options: codes.map { PickerOption(value: $0, label: $0) }, label: String(localized: "Currency"))
        }
    }

    private func monthButton(_ month: SubscriptionForecast.Month, code: String, peak: Decimal) -> some View {
        let total = month.totals[code, default: 0]
        let paid = month.paid[code, default: 0]
        let selected = month.id == forecast.selected.id
        let plannedText = String(localized: "Planned: \(Subscription.money(total - paid, code))")
        let paidText = String(localized: "Paid: \(Subscription.money(paid, code))")
        let details = plannedText + "\n" + paidText
        return Button {
            select(month.id)
            hasFocus = true
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    Text(month.id.shortMonthTitle)
                        .foregroundStyle(selected ? .primary : .secondary)
                    if paid > 0 {
                        Image(systemName: paid == total ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                            .foregroundStyle(selected ? Color.primary : Color.green)
                    }
                }
                .font(.caption.weight(.medium))
                Text(total.formatted(.number.precision(.fractionLength(2...4))))
                    .font(.rowValue.weight(.semibold))
                GeometryReader { proxy in
                    let width = proxy.size.width
                    ZStack(alignment: .leading) {
                        Color.primary.opacity(0.08)
                        if peak > 0 {
                            Color.primary.frame(width: width * NSDecimalNumber(decimal: total / peak).doubleValue)
                            Color.green.frame(width: width * NSDecimalNumber(decimal: paid / peak).doubleValue)
                        }
                    }
                    .clipShape(.capsule)
                }
                .frame(height: 4)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(8)
        }
        .buttonStyle(WorkspaceRowStyle(selected: selected))
        .focusable(false)
        .help(month.id.monthTitle + "\n" + details)
        .accessibilityLabel(month.id.monthTitle)
        .accessibilityValue(details)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .debugAnchor("subscriptions-forecast:\(month.id.rawValue)")
    }
}

struct SubscriptionCalendar: View {
    let today: BillingDay
    let payments: [SubscriptionPayment]
    let spacious: Bool
    @Binding var displayedMonth: BillingDay?
    @Binding var selection: BillingDay?
    @Environment(\.calendar) private var calendar

    private var month: BillingDay { displayedMonth ?? today.month }
    private var firstColumn: Int {
        (BillingDay.calendar.component(.weekday, from: month.date) - calendar.firstWeekday + 7) % 7
    }

    var body: some View {
        let grouped = Dictionary(grouping: payments, by: \.day)
        let count = BillingDay.calendar.range(of: .day, in: .month, for: month.date)!.count
        let days = (0..<count).compactMap { month.adding(.day, $0) }
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 7)
        VStack(spacing: 16) {
            HStack(spacing: 6) {
                Text(month.monthTitle)
                    .font(.system(size: spacious ? 22 : 18, weight: .bold))
                    .tracking(-0.4)
                    .accessibilityAddTraits(.isHeader)
                    .minimumScaleFactor(0.75)
                    .lineLimit(1)
                Spacer(minLength: 0)
                GlassButton(String(localized: "Today")) {
                    displayedMonth = nil
                    selection = nil
                }
                .fixedSize()
                .keyboardShortcut("t", modifiers: .command)
                .debugAnchor("subscriptions-today")
                monthButton(-1)
                monthButton(1)
            }
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(0..<7, id: \.self) { index in
                    Text(calendar.shortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + index) % 7])
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 6)
                }
                ForEach(-firstColumn..<0, id: \.self) { _ in Color.clear.frame(height: 1) }
                ForEach(days, id: \.self) { day in
                    PaymentDay(day: day, payments: grouped[day] ?? [], isToday: day == today,
                               isSelected: selection == day, spacious: spacious) {
                        selection = selection == day ? nil : day
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Calendar"))
        }
    }

    private func monthButton(_ step: Int) -> some View {
        let target = month.adding(.month, step)
        let previous = step < 0
        return IconButton(previous ? "chevron.left" : "chevron.right",
                          label: previous ? String(localized: "Previous Month") : String(localized: "Next Month")) {
            displayedMonth = target == today.month ? nil : target
            selection = nil
        }
        .keyboardShortcut(previous ? .leftArrow : .rightArrow, modifiers: .command)
        .disabled(target == nil)
        .debugAnchor(previous ? "subscriptions-previous" : "subscriptions-next")
    }
}

private struct PaymentDay: View {
    let day: BillingDay
    let payments: [SubscriptionPayment]
    let isToday: Bool
    let isSelected: Bool
    let spacious: Bool
    let action: () -> Void

    var body: some View {
        let details = payments.map { payment in
            let prefix = payment.charge == nil ? "" : String(localized: "Paid") + " · "
            return prefix + payment.name + "  " + payment.price
        }.joined(separator: "\n")
        let paid = payments.filter { $0.charge != nil }.count
        let due = payments.count - paid
        Button(action: action) {
            VStack(spacing: 1) {
                Text(verbatim: String(day.number))
                    .font(.system(size: spacious ? 15 : 13, weight: isToday || !payments.isEmpty ? .bold : .medium))
                    .monospacedDigit()
                    .frame(width: 26, height: 26)
                    .overlay { if isToday { Circle().strokeBorder(Color.primary, lineWidth: 1.5) } }
                HStack(spacing: 3) {
                    if paid > 0 {
                        Image(systemName: "checkmark")
                            .foregroundStyle(isSelected ? Color.primary : Color.green)
                            .font(.system(size: 10, weight: .bold))
                        if payments.count > 1 { Text(verbatim: String(paid)) }
                    }
                    if due > 0 {
                        Circle().fill(Color.primary).frame(width: 5, height: 5)
                        if payments.count > 1 { Text(verbatim: String(due)) }
                    }
                    if spacious, payments.count == 1, let first = payments.first {
                        ViewThatFits(in: .horizontal) {
                            Text(first.name).lineLimit(1).fixedSize()
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(height: 13)
            }
            .frame(maxWidth: .infinity)
            .frame(height: spacious ? 55 : 44)
        }
        .buttonStyle(WorkspaceRowStyle(selected: isSelected))
        .background(alignment: .top) {
            if !isSelected { Hairline().opacity(0.65) }
        }
        .help(details.isEmpty ? day.title : details)
        .accessibilityLabel(isToday ? String(localized: "Today, \(day.title)") : day.title)
        .accessibilityValue(details)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .debugAnchor("subscriptions-day:\(day.rawValue)")
    }
}
