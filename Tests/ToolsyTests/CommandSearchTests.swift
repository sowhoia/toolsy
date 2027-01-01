import Foundation
import Testing
@testable import Toolsy

@MainActor
struct CommandSearchTests {
    @Test func calculationUsesPrecedenceRightAssociativityAndBothDecimalSeparators() {
        for (expression, expected) in [
            ("12.5% of 80", 10.0), ("12,5 % от 80", 10), ("2^10", 1024), ("(3+4)*2", 14),
            ("2^3^2", 512), ("-2^2", -4), ("2^-2", 0.25), ("4 ÷ (1 + 1)", 2), ("50% × 20", 10)
        ] {
            #expect(CommandCalculator.evaluate(expression) == expected)
        }
        #expect(CommandCalculator.result("1/3")?.starts(with: "0") == true)
        #expect(CommandCalculator.result("2-2") == "0")
    }

    @Test func rejectsPartialInvalidAndUnboundedExpressions() {
        for expression in ["", "2", "12.", "3+", "(3+4", "1+1)", "1/0", "3,5.0+1", "2**3", "sqrt(2)",
                           "(-2)^0.5", "2^100000", String(repeating: "-", count: 100) + "2+1",
                           String(repeating: "1+", count: 512) + "2"] {
            #expect(CommandCalculator.evaluate(expression) == nil)
        }
    }

    @Test func prefixesInitialsAndPhysicalKeyboardLayouts() {
        let command = WorkspaceMatch.tool(Tool(kind: .screenText), on: nil)
        let clip = WorkspaceMatch(id: .page(.clipboard), title: "Clipboard History", symbol: "")
        let text = WorkspaceMatch(id: .note("1"), title: "Текст заметки", symbol: "")
        let items = [clip, text, command]
        for query in ["tc", "tс", "tfs", "ocr", "text scr"] {
            #expect(WorkspaceMatch.find(query, in: items).first?.id == command.id)
        }
        #expect(WorkspaceMatch.find("ntrcn", in: items).first?.id == text.id)
        #expect(WorkspaceMatch.find("сдшз", in: items).first?.id == clip.id)
        #expect(WorkspaceMatch.find("Ch", in: items).first?.id == clip.id)
        #expect(WorkspaceMatch.find("hist cli", in: items).first?.id == clip.id)
    }

    @Test func recentsAreBoundedAndDoNotPersistText() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        let settings = AppSettings(file: file)
        for id in [WorkspaceMatch.Destination.note("private"), .clip("private"), .result("private"),
                   .tool(Tool(kind: .launch, argument: "private"))] {
            #expect(WorkspaceMatch(id: id, title: "private", symbol: "").recentID == nil)
        }
        for tab in PanelTab.allCases { settings.remember(tab.name) }
        settings.remember(PanelTab.notes.name)
        let ids = AppSettings(file: file).recentCommands
        #expect(Set(ids).count == 8 && ids.count == 8 && ids.first == PanelTab.notes.name)
        let pages = WorkspaceMatch.pages(canAdd: true)
        let initial = WorkspaceMatch.initial(pages, recents: ids)
        #expect(initial.first?.id == .page(.notes) && initial.contains { $0.id == .customise })
        #expect(Set(initial.map(\.id)).count == initial.count)
        for content in ["broken", #"{"version":99}"#] {
            try Data(content.utf8).write(to: file)
            AppSettings(file: file).remember("clipboard")
            #expect(try String(contentsOf: file, encoding: .utf8) == content)
        }
    }

    @Test func quickControlsKeepTheirIndicesAndRespectBusyAndUnavailableChoices() {
        let entry = ModMenuEntry(id: "demo", name: "Studio", symbol: "clock", isOn: false, isBusy: false, quick: [
            .init(index: 1, label: "Play", symbol: nil, kind: .button, isEnabled: true),
            .init(index: 3, label: "Stop", symbol: nil, kind: .button, isEnabled: false),
            .init(index: 4, label: "Mode", symbol: nil, kind: .picker([
                .init(label: "Day", symbol: nil, isSelected: true), .init(label: "Night", symbol: nil, isSelected: false)
            ]), isEnabled: true)
        ])
        let commands = WorkspaceMatch.controls(entry)
        #expect(commands.map(\.id) == [.modSwitch("demo"), .quick("demo", 1, nil), .quick("demo", 4, 1)])
        #expect(WorkspaceMatch.find("Studio night", in: commands).first?.id == .quick("demo", 4, 1))
    }

    @Test func appIndexIsLazyDeduplicatedAndBuiltOnceWithoutReadingTheMac() async {
        let simulation = SimulatedActions()
        var calls = simulation.calls
        var count = 0
        calls.applications = {
            count += 1
            let item = ToolChoice(id: "file:///Applications/Studio.app", name: "Studio")
            return [item, item]
        }
        let catalogue = CommandApplications()
        #expect(catalogue.entries.isEmpty)
        await catalogue.load(using: calls)
        await catalogue.load(using: calls)
        #expect(count == 1 && catalogue.entries.map(\.title) == ["Studio"])
    }
}
