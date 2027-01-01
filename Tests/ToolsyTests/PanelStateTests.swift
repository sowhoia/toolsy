import Testing
@testable import Toolsy

@MainActor
struct PanelStateTests {
    private let panel = PanelState(announce: { _ in })

    @Test func everyTabOpensOnItsPage() {
        panel.setExpanded(true)
        for tab in PanelTab.allCases {
            #expect(tab.page.tab == tab)
            panel.select(tab)
            #expect(panel.currentPage == tab.page && panel.path.isEmpty)
        }
    }

    @Test func aPageOfATabOpensInItsTabAndTheOthersOnTop() {
        panel.push(.settings)
        #expect(panel.path == [.settings] && panel.tabPage == .root && panel.navigation == .forward)
        panel.push(.processes(by: .memory))
        #expect(panel.path.isEmpty && panel.currentPage == .processes(by: .memory) && panel.navigation == .across)
        panel.push(.mod("timer"))
        panel.push(.modAppearance("timer"))
        panel.pop()
        #expect(panel.currentPage == .mod("timer") && panel.navigation == .back)
    }

    @Test func aToolLiesOnTopOfThePanelAndHasATabInTheWindow() {
        panel.push(.optimize)
        panel.push(.clipboard)
        #expect(panel.path == [.clipboard] && panel.tabPage == .optimize && panel.navigation == .forward)
        panel.push(.settings)
        panel.setExpanded(true)
        #expect(panel.tabPage == .clipboard && panel.path == [.settings])
        panel.select(.shelf)
        #expect(panel.tabPage == .shelf && panel.path.isEmpty && panel.workspaceTitle == PanelTab.shelf.label)
        panel.setExpanded(false)
        #expect(panel.tabPage == .root && panel.path == [.shelf])
        panel.show(.notes)
        #expect(panel.tabPage == .root && panel.path == [.notes])
    }

    @Test func aPageOnlyTheWindowHasOpensThere() {
        var expansions = 0
        panel.expand = { expansions += 1 }
        for page in [PanelPage.cleanUp, .shelf, .settings, .largeFiles] { panel.push(page) }
        #expect(expansions == 0)
        panel.push(.protection)
        #expect(expansions == 1 && panel.currentPage == .protection)
    }

    @Test func thePartsOfCleanUpAreOneTab() {
        panel.push(.apps)
        #expect(panel.tabPage == .apps && panel.tabPage.tab == .cleanUp && panel.path.isEmpty)
        panel.push(.largeFiles)
        #expect(panel.currentPage == .largeFiles && panel.navigation == .across)
        panel.select(.cleanUp)
        #expect(panel.currentPage == .cleanUp)
    }

    @Test func theOpenTabLeadsBackToItsPage() {
        panel.push(.processes(by: .memory))
        panel.select(.processes)
        #expect(panel.currentPage == .processes(by: .memory), "nothing is ranked anew")
        panel.push(.settings)
        panel.select(.processes)
        #expect(panel.currentPage == .processes(by: .memory) && panel.navigation == .back)
        panel.pop()
        #expect(panel.currentPage == .processes(by: .memory), "there is nothing to go back to")
    }

    @Test func aPageShownAtOnceForgetsWhatWasOpen() {
        panel.push(.cleanUp)
        panel.push(.settings)
        panel.show(.mod("timer"))
        #expect(panel.tabPage == .root && panel.path == [.mod("timer")])
        panel.show(.optimize)
        #expect(panel.tabPage == .optimize && panel.path.isEmpty)
    }

    @Test func repeatedSearchAndNotificationTargetsRefocusWithoutChangingSidebarNavigation() {
        let day = PanelPage.payment(BillingDay(rawValue: "2026-12-31")!)
        for target in [day, .processes(showing: "editor"), .processes(by: .memory)] {
            panel.show(target)
            let original = panel.targetRequest
            panel.push(target)
            #expect(panel.targetRequest != original && panel.currentPage == target)
            let next = panel.targetRequest
            panel.show(target)
            #expect(panel.targetRequest != next && panel.path.isEmpty)
        }
        let last = panel.targetRequest
        panel.select(.processes)
        panel.show(.root)
        panel.push(.root)
        #expect(panel.targetRequest == last)
    }

    @Test func escapeClearsTheQueryBeforeDismissingSearchInEitherPresentation() {
        for expanded in [false, true] {
            panel.setExpanded(expanded)
            panel.push(.settings)
            panel.isSearching = true
            panel.searchQuery = "memory"
            panel.escapeSearch()
            #expect(panel.isSearching && panel.searchQuery.isEmpty)
            panel.escapeSearch()
            #expect(!panel.isSearching && panel.currentPage == .settings)
            panel.isSearching = true
            panel.searchQuery = "secret"
            panel.show(.root)
            #expect(panel.searchQuery.isEmpty && !panel.isSearching)
        }
    }

    @Test func searchCannotCoverAConfirmationOrFollowTheUserBackToThePanel() {
        panel.setExpanded(true)
        panel.isDropTargeted = true
        panel.isSearching = true
        #expect(!panel.isDropTargeted)
        panel.confirm(ConfirmationRequest(title: "Test", confirmTitle: "OK"))
        #expect(!panel.isSearching && panel.dialog != nil)
        panel.dismissDialog(confirmed: false)
        panel.isSearching = true
        panel.show(.root)
        #expect(!panel.isSearching)
        panel.isSearching = true
        panel.setExpanded(false)
        #expect(!panel.isSearching)
    }

    @Test func returningToThePanelPreservesSharedPagesOnly() {
        panel.show(.processes(by: .memory, showing: "editor"))
        panel.scrollTarget = "old row"
        panel.revealTarget = "old detail"
        panel.setExpanded(true)
        #expect(panel.isExpanded && panel.scrollTarget == nil && panel.revealTarget == nil)
        #expect(panel.currentPage == .processes(by: .memory, showing: "editor"))
        panel.setExpanded(false)
        #expect(panel.currentPage == .processes(by: .memory, showing: "editor"))
        for tab in [PanelTab.protection, .subscriptions, .widgets] {
            panel.setExpanded(true)
            panel.select(tab)
            #expect(panel.workspaceTitle == tab.label)
            panel.setExpanded(false)
            #expect(panel.currentPage == .root)
        }
    }

    @Test func aModOpenedFromWidgetsCanReturnToTheCompactDashboard() {
        panel.setExpanded(true)
        panel.show(.widgets)
        panel.push(.mod("timer"))
        panel.setExpanded(false)
        #expect(panel.currentPage == .mod("timer"))
        panel.pop()
        #expect(panel.currentPage == .root)
    }

    @Test func coveringTheDashboardPausesSamplingWithoutDismissingIt() {
        var visibility: [Bool] = [], sampling: [Bool] = []
        panel.addVisibilityHandler { visibility.append($0) }
        panel.addSamplingHandler { sampling.append($0) }
        panel.setExpanded(true)
        panel.setVisible(true)
        panel.select(.subscriptions)
        panel.setOccluded(true)
        panel.setOccluded(true)
        #expect(visibility == [true] && sampling == [true, false])
        #expect(panel.isVisible && panel.currentPage == .subscriptions)
        panel.setOccluded(false)
        panel.setVisible(false)
        #expect(visibility == [true, false] && sampling == [true, false, true, false])
    }

    @Test func everyTabHasADistinctLaunchName() {
        #expect(Set(PanelTab.allCases.map(\.name)).count == PanelTab.allCases.count)
        #expect(PanelTab.compact == [.home, .mac, .processes, .cleanUp])
        for tab in PanelTab.allCases {
            let options = LaunchOptions(arguments: ["Toolsy", "--page", tab.name])
            #expect(options.startPage == tab.page)
        }
    }

    @Test func dashboardSearchOpensEachPageWithItsSidebarShortcut() {
        let matches = WorkspaceMatch.pages(canAdd: true)
        #expect(Set(matches.map(\.id)).count == matches.count)
        for (index, tab) in PanelTab.allCases.enumerated() {
            #expect(matches[index].id == .page(tab.page))
            #expect(matches[index].shortcut == (index < 9 ? "⌘\(index + 1)" : nil), "there are nine digits")
            #expect(matches[index].section == matches[0].section)
        }
        #expect(WorkspaceMatch.find(" cLaMaV ", in: matches).map(\.id) == [.page(.protection)])
        #expect(WorkspaceMatch.find("ram", in: matches).first?.id == .page(.processes(by: .memory)))
        #expect(WorkspaceMatch.find(String(localized: "Calendar"), in: matches).first?.id == .page(.subscriptions))
        #expect(WorkspaceMatch.find(String(localized: "Payment forecast"), in: matches).first?.id == .page(.subscriptions))
        #expect(WorkspaceMatch.find(String(localized: "macOS protections"), in: matches).first?.id == .page(.protection))
        #expect(WorkspaceMatch.find(" \t ", in: matches).map(\.id) == matches.map(\.id))
        #expect(matches.contains { $0.id == .addSubscription })
        #expect(!WorkspaceMatch.pages(canAdd: false).contains { $0.id == .addSubscription })
    }

    @Test func dashboardSearchRanksNamesBeforeAliasesAndRequiresEveryWord() {
        func entry(_ name: String, _ alias: String = "") -> WorkspaceMatch {
            WorkspaceMatch(id: .page(.mod(name)), title: name, symbol: "", keywords: alias)
        }
        let items = [entry("Timer", "Cafe"), entry("My Café"), entry("Cafeteria"), entry("Café"), entry("Таймер", "Clock")]
        #expect(WorkspaceMatch.find("cafe", in: items).map(\.title) == ["Café", "Cafeteria", "My Café", "Timer"])
        #expect(WorkspaceMatch.find("CLOCK   тай", in: items).map(\.title) == ["Таймер"])
        #expect(WorkspaceMatch.find("таймер café", in: items).isEmpty)
        #expect(WorkspaceMatch.find("café my", in: items).map(\.title) == ["My Café"])
    }

    @Test func dashboardSearchKeepsDistinctPlansOnTheSameDayAndShowsOnlyTheNextUnpaidDate() {
        let today = BillingDay(rawValue: "2028-01-31")!
        var cloud = Subscription(name: "Cloud", amount: 20, currency: "EUR", firstPayment: today)
        let other = Subscription(name: "Cloud", amount: 10, currency: "GBP", firstPayment: today)
        let matches = [cloud, other].map { WorkspaceMatch.subscription($0, today: today) }
        #expect(matches[0].id != matches[1].id)
        #expect(WorkspaceMatch.find("Cloud gbp", in: matches).map(\.id) == [.subscription(other.id)])
        cloud.charges = [.init(day: today, name: cloud.name, amount: cloud.amount, currency: cloud.currency)]
        let next = BillingDay(rawValue: "2028-02-29")!
        #expect(WorkspaceMatch.subscription(cloud, today: today).detail.contains(next.label(relativeTo: today)))
        cloud.isPaused = true
        #expect(!WorkspaceMatch.subscription(cloud, today: today).detail.contains(next.label(relativeTo: today)))
    }

    @Test func dashboardSearchKeepsSameNameProgramsInOrderWhenTheirSampleOrderChanges() {
        let first = ProcessGroup(id: "/a", name: "Studio", icon: nil, cpu: 1, processCount: 1, canQuit: false)
        let other = ProcessGroup(id: "/b", name: first.name, icon: nil, cpu: 10, processCount: 2, canQuit: false)
        let page = WorkspaceMatch(id: .page(.root), title: "Studio", symbol: "")
        let programs = [first, other].map(WorkspaceMatch.process)
        let expected: [WorkspaceMatch.Destination] = [page.id, programs[0].id, programs[1].id]
        #expect(WorkspaceMatch.find("stu", in: [page] + programs).map(\.id) == expected)
        #expect(WorkspaceMatch.find("stu", in: [page] + programs.reversed()).map(\.id) == expected)
    }

    @Test func aTiledWindowGivesBothColumnsRoomAndAnUltrawideOneLimitsLineLength() {
        let small = WorkspaceLayout(width: 840)
        #expect(!small.showsLabels && small.contentWidth == 730)
        let large = WorkspaceLayout(width: 1020)
        #expect(large.showsLabels && large.contentWidth >= small.contentWidth)
        #expect(WorkspaceLayout(width: 3840).contentWidth == 1480)
    }

    @Test func plotMapsThePointerToAnAvailableSample() {
        #expect(ActivityMetric.sample(at: 0.5, count: 0) == nil)
        #expect(ActivityMetric.sample(at: nil, count: 5) == nil)
        #expect(ActivityMetric.sample(at: .nan, count: 5) == nil)
        #expect(ActivityMetric.sample(at: 1, count: 1) == 0)
        #expect(ActivityMetric.sample(at: 0.4, count: 6) == 2)
        #expect(ActivityMetric.sample(at: -0.1, count: 60) == 0)
        #expect(ActivityMetric.sample(at: 1.1, count: 60) == 59)
        #expect(ActivityMetric.cpu.ceiling(for: 27) == 50)
        #expect(ActivityMetric.gpu.ceiling(for: 99) == 100)
        #expect(ActivityMetric.network.ceiling(for: 0) > 0)
        #expect(ActivityMetric.disk.ceiling(for: 34_020) == 40_000)
    }
}
