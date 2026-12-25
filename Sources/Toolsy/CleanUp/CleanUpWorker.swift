import Darwin
import Dispatch
import Synchronization

/// Where the file work of a clean-up is done: one thing after the other, on a queue of its own whose work gives way to
/// everybody else's, on the processor and on the disk.
///
/// The queue's quality of service does both: "utility" also puts the thread into a lower tier for disk access. A policy of
/// its own for the disk (`setiopolicy_np`) cannot be added: the kernel refuses it on a queue's thread and takes the quality
/// of service away from any other. It would not help either: the lowest tier waits 25 ms at every access as soon as
/// anybody else has used the disk, which makes half a minute of a scan that takes a second.
nonisolated final class CleanUpWorker: Sendable {
    /// Asked by long work between two folders: whether nobody waits for the result any more.
    typealias CancellationCheck = @Sendable () -> Bool

    private let queue = DispatchQueue(label: "clean-up", qos: .utility)

    /// Does `work` off the main thread. Cancelling the task that waits is passed on to it, and the wait goes on until it has
    /// stopped.
    func run<Result: Sendable>(_ work: @escaping @Sendable (_ isCancelled: CancellationCheck) -> Result) async -> Result {
        let flag = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: Self.leavingCloudFilesAlone { work { flag.isSet } })
                }
            }
        } onCancel: {
            flag.set()
        }
    }

    /// Looking at a file that is only in the cloud must not download it.
    private static func leavingCloudFilesAlone<Result>(_ work: () -> Result) -> Result {
        let kind = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let before = getiopolicy_np(kind, IOPOL_SCOPE_THREAD)
        setiopolicy_np(kind, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(kind, IOPOL_SCOPE_THREAD, before) }
        return work()
    }

    private final class Flag: Sendable {
        private let value = Atomic(false)

        var isSet: Bool { value.load(ordering: .relaxed) }

        func set() {
            value.store(true, ordering: .relaxed)
        }
    }
}
