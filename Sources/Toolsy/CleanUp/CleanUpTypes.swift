import Foundation

/// A part of the Clean Up page: the places of one kind.
nonisolated struct CleanUpSection: Identifiable, Equatable, Sendable {
    /// In the order of the page.
    enum Kind: CaseIterable, Sendable {
        case xcode, packages, models, apps, logs

        var title: String {
            switch self {
            case .xcode: "Xcode"
            case .packages: String(localized: "Packages and builds")
            case .models: String(localized: "Test browsers and models")
            case .apps: String(localized: "Apps")
            case .logs: String(localized: "Logs")
            }
        }
    }

    let id: Kind
    var places: [CleanUpPlace]

    var title: String { id.title }
    var size: Int64 { places.reduce(0) { $0 + $1.size } }
}

/// A well-known place on the disk, or a kind of place. It has at least one item.
nonisolated struct CleanUpPlace: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// What the user pays for the space, in a sentence.
    let cost: String
    /// The biggest first.
    var items: [CleanUpItem]

    var size: Int64 { items.reduce(0) { $0 + $1.size } }
}

/// One thing that can be removed as a whole, as the last scan found it.
nonisolated struct CleanUpItem: Identifiable, Equatable, Sendable {
    /// The place's id and where the item is below the home folder.
    struct ID: Hashable, Sendable {
        let place: String
        let path: CleanUpPath
    }

    let id: ID
    let title: String
    /// What tells it from others of the same title: where a project is, the folder's name.
    let detail: String?
    /// What removing it costs: the same as for the place, unless this one is different.
    let cost: String
    /// What deleting it gives back to the disk, in bytes.
    var size: Int64
    /// Parts could not be read, so it is at least that much.
    var isAtLeast: Bool
    var activity: CleanUpActivity?
    /// Whether a scan chooses it by itself.
    let isPreselected: Bool
    /// The programs that are using it, by name. While there are any, it cannot be chosen.
    var users: [String]
    /// The app it belongs to, if that is installed: its icon stands for the item.
    let appPath: String?

    var isInUse: Bool { !users.isEmpty }
}

/// When something was last of use.
nonisolated enum CleanUpActivity: Equatable, Sendable {
    /// The program it belongs to says so.
    case used(Date)
    /// The newest change in it: nobody says when it was used, or something has worked in it since.
    case changed(Date)

    /// The later of the two: builds from the command line leave no word with Xcode.
    init?(used: Date?, changed: Date?) {
        if let used, used >= changed ?? used {
            self = .used(used)
        } else if let changed {
            self = .changed(changed)
        } else {
            return nil
        }
    }

    var date: Date {
        switch self {
        case .used(let date), .changed(let date): date
        }
    }
}

/// How far a scan is.
nonisolated struct CleanUpScanProgress: Equatable, Sendable {
    /// Out of `total` things to look into. Zero of zero while they are still being found.
    var done = 0
    var total = 0
    /// The title of the place it is at.
    var place: String?

    var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
}

/// How far a removal is.
nonisolated struct CleanUpRemovalProgress: Equatable, Sendable {
    /// Items that had their turn, out of `total`.
    var done = 0
    let total: Int
    /// The title of the item it is at. Nil at the end, for the seconds it takes to see what the disk has gained.
    var item: String?
    /// What has been given back to the disk so far.
    var bytes: Int64 = 0
    /// From 0 to 1, by the sizes of the items: one of them may be as big as all the others.
    var fraction = 0.0
    /// The user has stopped it: it ends after the current item.
    var isStopping = false
}

/// What a removal has achieved, measured and not assumed.
nonisolated struct CleanUpResult: Equatable, Sendable {
    /// An item that is still there, or partly.
    struct Skipped: Identifiable, Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            /// These programs started to use it since the scan.
            case inUse([String])
            /// It is not what the scan had found: gone, replaced, or a link now.
            case changed
            /// Removed but for so many files, which are in use, locked or somebody else's.
            case filesLeft(Int)
            /// The system refused.
            case refused
        }

        let id: CleanUpItem.ID
        let title: String
        let reason: Reason
    }

    /// The space of what was deleted.
    var removedBytes: Int64 = 0
    /// The items that are gone entirely.
    var removedItems = 0
    var skipped: [Skipped] = []
    /// The user stopped it before all items had their turn.
    var wasStopped = false
    /// What the disk had free before and a moment after, whatever else happened on it meanwhile. Nil when it could not be read.
    var freeBefore: Int64?
    var freeAfter: Int64?
    /// Local snapshots on the disk, which hold on to deleted blocks. Nil when unknown.
    var snapshots: Int?

    /// How much more free space there is; negative when others have used up more than was removed.
    var gained: Int64? {
        guard let freeBefore, let freeAfter else { return nil }
        return freeAfter - freeBefore
    }

    /// Why the disk has not gained what was removed, when the two differ so much that the user would wonder.
    var explanation: String? {
        guard removedBytes > 0, let gained, abs(removedBytes - gained) > max(removedBytes / 10, 200_000_000) else { return nil }
        if gained > removedBytes { return String(localized: "Other programs have freed space at the same time.") }
        if let snapshots, snapshots > 0 {
            return String(localized: "Snapshots on this Mac still hold the removed files (snapshots: \(Int64(snapshots))). macOS deletes them within a day, or earlier when it needs the space.")
        }
        return String(localized: "Other programs have used some of the space since, or macOS needs a while to give it back.")
    }
}

/// What the advice page may say about cleaning up, from a scan that was made anyway.
nonisolated struct CleanUpEstimate: Equatable, Sendable {
    /// What removing everything a scan chooses by itself would free now.
    var recommended: Int64
    /// What removing everything that is not in use would free.
    var total: Int64
    var scanned: Date
}
