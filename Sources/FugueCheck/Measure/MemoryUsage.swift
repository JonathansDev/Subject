import Darwin.Mach

/// Isolated low-level Mach interface for reading the current process's physical memory footprint.
enum MemoryUsage {
    static func currentFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let capacity = Int(count)
        let status: kern_return_t = unsafe withUnsafeMutablePointer(to: &info) { pointer in
            unsafe pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { rebound in
                unsafe task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return info.phys_footprint
    }
}
