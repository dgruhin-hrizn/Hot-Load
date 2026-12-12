import Foundation
import Darwin

struct ProcessSample: Identifiable {
    let id:pid_t
    let name:String
    let start:UInt64
    let uptime:Double
    let footprint:UInt64
    let ticks:UInt64
    let nanojoules:UInt64
    var percent:Double?
    var watts:Double?

    static func read(_ pid:pid_t, name:String) -> ProcessSample? {
        var info = rusage_info_v6()
        let ok = withUnsafeMutablePointer(to:&info) {
            $0.withMemoryRebound(to:rusage_info_t?.self,capacity:1) {
                proc_pid_rusage(pid,RUSAGE_INFO_V6,$0)
            }
        }
        guard ok == 0 else { return nil }
        return ProcessSample(id:pid,name:name,start:info.ri_proc_start_abstime,
            uptime:ProcessInfo.processInfo.systemUptime,footprint:info.ri_phys_footprint,
            ticks:info.ri_user_time &+ info.ri_system_time,nanojoules:info.ri_energy_nj)
    }

    mutating func compare(_ last:ProcessSample?) {
        percent = nil
        watts = nil
        guard let last, last.id == id, last.start == start, ticks >= last.ticks else { return }
        let elapsed = uptime - last.uptime
        guard (0.8...12).contains(elapsed) else { return }
        var info = mach_timebase_info_data_t()
        if mach_timebase_info(&info) == KERN_SUCCESS && info.denom > 0 {
            let seconds = Double(ticks-last.ticks)*Double(info.numer)/Double(info.denom)*1e-9
            percent = seconds/elapsed*100
        }
        if nanojoules >= last.nanojoules && last.nanojoules > 0 {
            watts = Double(nanojoules-last.nanojoules)*1e-9/elapsed
        }
    }
}
