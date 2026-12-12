import Foundation
import Darwin

enum MemoryLevel:String,Codable {
    case normal = "Normal", warning = "Elevated", critical = "Critical", unknown = "Unavailable"
    static func read() -> MemoryLevel {
        var value:Int32 = 0
        var length = MemoryLayout.size(ofValue:value)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level",&value,&length,nil,0) == 0 else { return .unknown }
        switch value {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return .unknown
        }
    }
}

struct MemoryReading:Identifiable {
    let id = Date()
    let level:MemoryLevel
    let total = ProcessInfo.processInfo.physicalMemory
    var used:UInt64?
    var swap:UInt64?
    var swapOut:UInt64?
    init() {
        level = .read()
        var stats = vm_statistics64()
        let count = MemoryLayout.size(ofValue:stats)/MemoryLayout<integer_t>.size
        var length = mach_msg_type_number_t(count)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_,host) }
        let result = withUnsafeMutablePointer(to:&stats) {
            $0.withMemoryRebound(to:integer_t.self,capacity:count) {
                host_statistics64(host,HOST_VM_INFO64,$0,&length)
            }
        }
        if result == KERN_SUCCESS {
            let pages = UInt64(stats.internal_page_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
            used = min(total,(pages - min(pages,UInt64(stats.purgeable_count))) * UInt64(vm_kernel_page_size))
            swapOut = stats.swapouts * UInt64(vm_kernel_page_size)
        }
        var usage = xsw_usage()
        var bytes = MemoryLayout.size(ofValue:usage)
        if sysctlbyname("vm.swapusage",&usage,&bytes,nil,0) == 0 { swap = usage.xsu_used }
    }
    static func resident(_ pid:pid_t) -> UInt64? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout.size(ofValue:info))
        guard proc_pidinfo(pid,PROC_PIDTASKINFO,0,&info,size) == size else { return nil }
        return info.pti_resident_size
    }
}

struct MemoryGuard {
    var since:Double?
    mutating func apply(_ level:MemoryLevel,now:Double, policy:Policy, snapshot:inout Snapshot) {
        guard policy.memoryGuard == true, policy.mode != .off, level == .warning || level == .critical else {
            since = nil
            return
        }
        if since == nil { since = now }
        guard now - (since ?? now) >= 5 else { return }
        let ceiling = level == .critical ? 35 : 70
        for app in policy.apps where app.protect != true && snapshot.clients.contains(app.id) {
            if let value = snapshot.targets[app.id], value > ceiling {
                snapshot.targets[app.id] = ceiling
                snapshot.memoryLimited = (snapshot.memoryLimited ?? []) + [app.id]
            }
        }
    }
}
