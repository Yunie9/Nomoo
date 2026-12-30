import Darwin
import Foundation

private func readHostVMInfo() -> (vm: task_vm_info_data_t, count: mach_msg_type_number_t)? {
    var vm = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? (vm, count) : nil
}

struct HostSample {
    let time = ProcessInfo.processInfo.systemUptime
    let bytes: UInt64?
    let cpuSeconds: Double

    init() {
        bytes = readHostVMInfo()?.vm.phys_footprint
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        cpuSeconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    func cpuPercent(since before: HostSample) -> Double {
        100 * (cpuSeconds - before.cpuSeconds) / (time - before.time)
    }
}

struct HostMemoryDetails {
    private let vm: task_vm_info_data_t
    private let malloc: malloc_statistics_t

    init?() {
        guard let (vm, count) = readHostVMInfo(),
              let lastOffset = MemoryLayout<task_vm_info_data_t>.offset(of: \.ledger_tag_graphics_footprint_compressed),
              Int(count) * MemoryLayout<integer_t>.stride >= lastOffset + MemoryLayout<Int64>.size else { return nil }
        self.vm = vm
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        malloc = statistics
    }

    var reportFields: String {
        [
            "host_phys_bytes=\(vm.phys_footprint)",
            "vm_resident_bytes=\(vm.resident_size)",
            "vm_internal_bytes=\(vm.internal)",
            "vm_device_bytes=\(vm.device)",
            "vm_compressed_bytes=\(vm.compressed)",
            "vm_reusable_bytes=\(vm.reusable)",
            "vm_purgeable_volatile_resident_bytes=\(vm.purgeable_volatile_resident)",
            "vm_graphics_footprint_bytes=\(vm.ledger_tag_graphics_footprint)",
            "vm_graphics_footprint_compressed_bytes=\(vm.ledger_tag_graphics_footprint_compressed)",
            "malloc_blocks_in_use=\(malloc.blocks_in_use)",
            "malloc_bytes_in_use=\(malloc.size_in_use)",
            "malloc_bytes_reserved=\(malloc.size_allocated)",
        ].joined(separator: " ")
    }
}

struct BenchmarkProcessSample: Encodable {
    let pid: pid_t
    let shell: Bool
    let name: String?
    let bytes: UInt64?
    let cpuNanoseconds: UInt64?
    let start: UInt64?
    let usageError: Int32?

    static func descendants(of pid: pid_t, shells: Set<pid_t>) -> [Self]? {
        var queue = [pid]
        var seen: Set<pid_t> = [pid]
        var samples: [Self] = []
        while let parent = queue.popLast() {
            guard let children = children(of: parent) else { return nil }
            for child in children where seen.insert(child).inserted {
                guard seen.count <= 4096 else { return nil }
                let (info, error) = usage(of: child)
                samples.append(Self(pid: child, shell: shells.contains(child), name: processName(of: child),
                                    bytes: info?.ri_phys_footprint,
                                    cpuNanoseconds: info.map { $0.ri_user_time + $0.ri_system_time },
                                    start: info?.ri_proc_start_abstime, usageError: error))
                queue.append(child)
            }
        }
        return samples.sorted { $0.pid < $1.pid }
    }

    private static func children(of pid: pid_t) -> [pid_t]? {
        var capacity = 32
        while capacity <= 4096 {
            var children = Array(repeating: pid_t(0), count: capacity)
            let count = children.withUnsafeMutableBytes {
                proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
            }
            guard count >= 0 else { return nil }
            if count < capacity { return children.prefix(Int(count)).filter { $0 > 0 } }
            capacity *= 2
        }
        return nil
    }

    static func processName(of pid: pid_t) -> String? {
        var buffer = Array(repeating: CChar(0), count: 64)
        let length = buffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        return length > 0 ? String(cString: buffer) : nil
    }

    static func processStart(of pid: pid_t) -> UInt64? {
        usage(of: pid).0?.ri_proc_start_abstime
    }

    private static func usage(of pid: pid_t) -> (rusage_info_v0?, Int32?) {
        var usage = rusage_info_v0()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        return status == 0 ? (usage, nil) : (nil, errno)
    }
}
