import SwiftUI

/// The three ways to make room that Clean Up has: what programs make again by themselves, whole apps, and large files. They
/// are pages of one tab, side by side.
enum CleanUpPart: CaseIterable {
    case caches, apps, files

    var page: PanelPage {
        switch self {
        case .caches: .cleanUp
        case .apps: .apps
        case .files: .largeFiles
        }
    }

    var label: String {
        switch self {
        case .caches: String(localized: "Caches")
        case .apps: String(localized: "Apps")
        case .files: String(localized: "Large Files")
        }
    }

    struct Picker: View {
        let selection: CleanUpPart
        @Environment(PanelState.self) private var panel
        @Environment(CleanUpModel.self) private var caches
        @Environment(AppsModel.self) private var apps
        @Environment(LargeFilesModel.self) private var files

        var body: some View {
            VStack(spacing: 5) {
                SegmentedPicker(selection: Binding(get: { selection }, set: { panel.push($0.page) }),
                                options: CleanUpPart.allCases.map { PickerOption(value: $0, label: $0.label) },
                                label: String(localized: "What to clean up"))
                    .debugAnchor("cleanup-part")
                HStack(spacing: 0) {
                    amount(.caches, caches.recentEstimate()?.total, caches.isScanning)
                    amount(.apps, apps.estimate, apps.scanning)
                    amount(.files, files.estimate, files.scanning)
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: panel.isExpanded ? 520 : .infinity)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func amount(_ part: CleanUpPart, _ bytes: Int64?, _ busy: Bool) -> some View {
            let value = bytes.map(Format.briefStorage) ?? (busy ? String(localized: "Scanning…") : String(localized: "Not scanned"))
            return Text(value)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(part.label)
                .accessibilityValue(value)
        }
    }
}
