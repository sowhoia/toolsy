@testable import Toolsy

/// Whether the tests run in a virtual machine, as they do on a runner of the CI.
nonisolated let isVirtualMachine = Sysctl.value("kern.hv_vmm_present", as: Int32.self) == 1
