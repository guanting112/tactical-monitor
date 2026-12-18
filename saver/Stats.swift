import Darwin
import Foundation
import IOKit.ps

// System telemetry shown on the dashboard: per-core CPU load, memory breakdown, swap, memory
// pressure, load average, thermal state, uptime, the power source and network throughput. Everything is read with
// unprivileged host / sysctl calls; a value that cannot be read stays at its "unknown" default.

enum Level: Int, Comparable {
    case nominal = 0, caution, critical
    static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
}

struct Telemetry {
    /// False until two CPU samples exist (load is a difference of tick counters).
    var valid = false
    var chip = "MAC"
    var cores: [Double] = []                 // 0...1 per logical core
    var user = 0.0, system = 0.0             // fractions of all cores
    var load = [0.0, 0.0, 0.0]               // 1, 5, 15 minute load average
    var memTotal = 0.0                       // bytes
    var app = 0.0, wired = 0.0, compressed = 0.0, cached = 0.0
    var swapUsed = 0.0, swapTotal = 0.0
    var pressure = 0                         // 0 unknown, 1 normal, 2 warning, 4 critical
    var thermal = 0                          // 0 nominal, 1 fair, 2 serious, 3 critical
    var boot = 0.0                           // unix time of the last boot, 0 unknown
    var hasBattery = false
    var onBattery = false
    var charging = false
    var battery = 0.0                        // 0...1
    var minutesLeft: Int?
    var netIface = "OFFLINE"                 // the wired / Wi-Fi interface that is up, upper case
    var netDown = 0.0, netUp = 0.0           // bytes per second over all en* interfaces
    var netRx = 0.0, netTx = 0.0             // bytes since the saver started
    var netDownHist: [Double] = [], netUpHist: [Double] = []
    /// One entry per sample, newest last.
    var cpuHist: [Double] = [], sysHist: [Double] = [], memHist: [Double] = []
    /// Media time of the newest sample (for smooth chart scrolling).
    var sampleTime = 0.0

    var cpu: Double { user + system }
    /// What Activity Monitor calls "Memory Used".
    var memUsed: Double { app + wired + compressed }
    var memFrac: Double { memTotal > 0 ? memUsed / memTotal : 0 }

    var cpuLevel: Level {
        let recent = cpuHist.suffix(3)
        let m = recent.isEmpty ? cpu : recent.reduce(0, +) / Double(recent.count)
        return m >= 0.85 ? .critical : m >= 0.6 ? .caution : .nominal
    }
    var memLevel: Level {
        switch pressure {
        case 4: return .critical
        case 2: return .caution
        case 1: return .nominal
        default: return memFrac >= 0.95 ? .critical : memFrac >= 0.85 ? .caution : .nominal
        }
    }
    var thermalLevel: Level { thermal >= 3 ? .critical : thermal == 2 ? .caution : .nominal }
    var level: Level { max(cpuLevel, max(memLevel, thermalLevel)) }
    /// Every reading is critical: the triad rejects 0/3.
    var allCritical: Bool { min(cpuLevel, min(memLevel, thermalLevel)) == .critical }

    static let historyCount = 120
}

final class Sampler {
    private(set) var tel = Telemetry()
    private let host = mach_host_self()
    private var prevTicks: [[UInt32]] = []
    private var pageSize = 16384.0
    private var lastPower = -100.0
    private var prevNet: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var prevNetTime = 0.0

    init() {
        tel.chip = Sampler.chipName()
        tel.memTotal = Double(Sampler.sysctlInt("hw.memsize") ?? 0)
        tel.cores = .init(repeating: 0, count: max(1, Int(Sampler.sysctlInt("hw.logicalcpu") ?? 1)))
        pageSize = Double(Sampler.sysctlInt("hw.pagesize") ?? 16384)
        var tv = timeval()
        var sz = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &tv, &sz, nil, 0) == 0 { tel.boot = Double(tv.tv_sec) }
        sample(at: 0)
    }

    // MARK: sysctl

    static func sysctlInt(_ name: String) -> Int64? {
        var v: Int64 = 0
        var sz = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &v, &sz, nil, 0) == 0 else { return nil }
        return sz == 4 ? Int64(Int32(truncatingIfNeeded: v)) : v
    }

    static func sysctlString(_ name: String) -> String? {
        var sz = 0
        guard sysctlbyname(name, nil, &sz, nil, 0) == 0, sz > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: sz)
        guard sysctlbyname(name, &buf, &sz, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    /// "Apple M4 Max" -> "M4 MAX"; "Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz" -> "INTEL CORE I7-9750H".
    static func chipName() -> String {
        guard var s = sysctlString("machdep.cpu.brand_string") else { return "MAC" }
        for junk in ["(R)", "(TM)", "(r)", "(tm)"] { s = s.replacingOccurrences(of: junk, with: "") }
        if let r = s.range(of: " CPU") { s = String(s[..<r.lowerBound]) }
        if let r = s.range(of: " @") { s = String(s[..<r.lowerBound]) }
        s = s.uppercased().trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("APPLE ") { s = String(s.dropFirst(6)) }
        return s.isEmpty ? "MAC" : String(s.prefix(22))
    }

    // MARK: sampling

    /// Takes one sample; call about once a second. `t` is the caller's clock (media time).
    func sample(at t: Double) {
        sampleCPU()
        sampleMemory()
        sampleNetwork()
        var la = [0.0, 0.0, 0.0]
        if getloadavg(&la, 3) == 3 { tel.load = la }
        tel.thermal = ProcessInfo.processInfo.thermalState.rawValue
        if t - lastPower >= 10 {
            lastPower = t
            samplePower()
        }
        tel.sampleTime = t
        guard tel.valid else { return }
        tel.cpuHist.append(tel.cpu)
        tel.sysHist.append(tel.system)
        tel.memHist.append(tel.memFrac)
        tel.netDownHist.append(tel.netDown)
        tel.netUpHist.append(tel.netUp)
        let extra = tel.cpuHist.count - Telemetry.historyCount
        if extra > 0 {
            tel.cpuHist.removeFirst(extra)
            tel.sysHist.removeFirst(extra)
            tel.memHist.removeFirst(extra)
            tel.netDownHist.removeFirst(extra)
            tel.netUpHist.removeFirst(extra)
        }
    }

    private func readTicks() -> [[UInt32]]? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        return (0..<Int(count)).map { cpu in
            (0..<states).map { UInt32(bitPattern: info[cpu * states + $0]) }
        }
    }

    private func sampleCPU() {
        guard let ticks = readTicks(), !ticks.isEmpty else { return }
        defer { prevTicks = ticks }
        guard prevTicks.count == ticks.count else { return }
        var cores = [Double](repeating: 0, count: ticks.count)
        var user = 0.0, system = 0.0, total = 0.0
        for (i, now) in ticks.enumerated() {
            let old = prevTicks[i]
            let u = Double(now[Int(CPU_STATE_USER)] &- old[Int(CPU_STATE_USER)])
                + Double(now[Int(CPU_STATE_NICE)] &- old[Int(CPU_STATE_NICE)])
            let s = Double(now[Int(CPU_STATE_SYSTEM)] &- old[Int(CPU_STATE_SYSTEM)])
            let idle = Double(now[Int(CPU_STATE_IDLE)] &- old[Int(CPU_STATE_IDLE)])
            let all = u + s + idle
            cores[i] = all > 0 ? (u + s) / all : 0
            user += u; system += s; total += all
        }
        guard total > 0 else { return }       // no ticks elapsed since the previous sample
        tel.cores = cores
        tel.user = user / total
        tel.system = system / total
        tel.valid = true
    }

    private func sampleMemory() {
        var vm = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        if kr == KERN_SUCCESS {
            // the same split as Activity Monitor: app = anonymous pages that cannot simply be dropped
            let purgeable = Double(vm.purgeable_count)
            tel.app = max(0, Double(vm.internal_page_count) - purgeable) * pageSize
            tel.wired = Double(vm.wire_count) * pageSize
            tel.compressed = Double(vm.compressor_page_count) * pageSize
            tel.cached = (Double(vm.external_page_count) + purgeable) * pageSize
        }
        var xsw = xsw_usage()
        var sz = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &xsw, &sz, nil, 0) == 0 {
            tel.swapUsed = Double(xsw.xsu_used)
            tel.swapTotal = Double(xsw.xsu_total)
        }
        tel.pressure = Int(Sampler.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 0)
    }

    /// Throughput of the Ethernet / Wi-Fi interfaces (en*), from the kernel's per-interface byte
    /// counters. Tunnels (utun) are left out: their traffic already passes through an en interface.
    private func sampleNetwork() {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return }
        defer { freeifaddrs(head) }
        var now: [String: (rx: UInt32, tx: UInt32)] = [:]
        var active: [String] = []
        var p = head
        while let ifa = p {
            p = ifa.pointee.ifa_next
            let name = String(cString: ifa.pointee.ifa_name)
            let flags = Int32(ifa.pointee.ifa_flags)
            guard name.hasPrefix("en"), flags & IFF_UP != 0, let addr = ifa.pointee.ifa_addr else { continue }
            switch Int32(addr.pointee.sa_family) {
            case AF_LINK:
                if let data = ifa.pointee.ifa_data {
                    let d = data.assumingMemoryBound(to: if_data.self).pointee
                    now[name] = (d.ifi_ibytes, d.ifi_obytes)
                }
            case AF_INET:
                if flags & IFF_RUNNING != 0 { active.append(name) }
            default:
                break
            }
        }
        let time = ProcessInfo.processInfo.systemUptime
        let dt = time - prevNetTime
        if !prevNet.isEmpty, dt > 0.2 {
            // the counters are 32-bit and wrap; a wrapping difference is still the bytes since last time
            var rx = 0.0, tx = 0.0
            for (name, cur) in now {
                guard let old = prevNet[name] else { continue }
                rx += Double(cur.rx &- old.rx)
                tx += Double(cur.tx &- old.tx)
            }
            tel.netDown = rx / dt
            tel.netUp = tx / dt
            tel.netRx += rx
            tel.netTx += tx
        }
        prevNet = now
        prevNetTime = time
        tel.netIface = active.min()?.uppercased() ?? "OFFLINE"
    }

    private func samplePower() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        var found = false
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            found = true
            tel.onBattery = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue
            tel.charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            if let cur = d[kIOPSCurrentCapacityKey] as? Double, let cap = d[kIOPSMaxCapacityKey] as? Double, cap > 0 {
                tel.battery = clamp(cur / cap, 0, 1)
            }
            let mins = (d[kIOPSTimeToEmptyKey] as? Int) ?? -1
            tel.minutesLeft = tel.onBattery && mins > 0 ? mins : nil
        }
        tel.hasBattery = found
        if !found { tel.onBattery = false }
    }
}

// MARK: - Demo data

extension Telemetry {
    /// Synthetic telemetry for the offscreen renderer and `MONITOR_DEMO` (0 idle ... 1 overloaded).
    /// Above 1 the readings stay at their limit and the thermal state turns critical as well, so
    /// all three triad nodes reject.
    static func demo(stress: Double, t: Double, cores n: Int = 16) -> Telemetry {
        demo(stressAt: { _ in stress }, t: t, cores: n)
    }

    /// The same with a stress that changes over time, so the history charts show the change.
    static func demo(stressAt rawStress: @escaping (Double) -> Double, t: Double, cores n: Int = 16) -> Telemetry {
        let stressAt = { (time: Double) -> Double in min(1, rawStress(time)) }
        let stress = stressAt(t)
        var tel = Telemetry()
        tel.valid = true
        tel.chip = "M4 MAX"
        let wave = { (i: Int, time: Double) -> Double in
            let stress = stressAt(time)
            let base = stress * 0.92 + 0.05
            let n1 = sin(time * 0.7 + Double(i) * 1.9) * 0.5 + sin(time * 0.23 + Double(i) * 0.6) * 0.5
            return clamp(base + n1 * (0.1 + 0.25 * (1 - stress)) * (h01(i, 7) + 0.3), 0.01, 1)
        }
        tel.cores = (0..<n).map { wave($0, t) }
        let total = { (time: Double) -> Double in (0..<n).reduce(0) { $0 + wave($1, time) } / Double(n) }
        let now = total(t)
        tel.system = now * 0.3
        tel.user = now * 0.7
        tel.load = [now * Double(n) * 0.9, now * Double(n) * 0.8, now * Double(n) * 0.7]
        tel.memTotal = 64 * 1_073_741_824
        let gb = 1_073_741_824.0
        tel.app = (14 + 26 * stress) * gb
        tel.wired = (4.2 + 3 * stress) * gb
        tel.compressed = (1.1 + 9 * stress * stress) * gb
        tel.cached = (16 - 12 * stress) * gb
        tel.swapUsed = stress > 0.7 ? (stress - 0.7) * 20 * gb : 0
        tel.swapTotal = stress > 0.7 ? 8 * gb : 0
        tel.pressure = stress > 0.9 ? 4 : stress > 0.7 ? 2 : 1
        tel.thermal = rawStress(t) > 1 ? 3 : stress > 0.9 ? 2 : stress > 0.6 ? 1 : 0
        tel.boot = Date().timeIntervalSince1970 - 273_000 - t
        tel.hasBattery = true
        tel.onBattery = stress > 0.5
        tel.battery = 0.82
        tel.minutesLeft = stress > 0.5 ? 187 : nil
        let mb = 1_048_576.0
        let down = { (time: Double) -> Double in
            let burst = max(0, sin(time * 0.19 + 1.3)) * max(0, sin(time * 0.043))
            return (1.2 + 9 * burst * burst + 0.8 * sin(time * 0.9) * sin(time * 0.31) + 0.9) * mb * (0.5 + stressAt(time))
        }
        let up = { (time: Double) -> Double in
            (0.35 + 0.25 * sin(time * 0.27 + 2) + 1.6 * pow(max(0, sin(time * 0.071 + 0.6)), 6)) * mb * (0.5 + stressAt(time))
        }
        let memFrac = { (time: Double) -> Double in
            let s = stressAt(time)
            return (14 + 26 * s + 4.2 + 3 * s + 1.1 + 9 * s * s) / 64
        }
        tel.netIface = "EN0"
        tel.netDown = down(t)
        tel.netUp = up(t)
        tel.netRx = 1.82 * 1_073_741_824
        tel.netTx = 214 * mb
        for i in stride(from: historyCount - 1, through: 0, by: -1) {
            tel.netDownHist.append(down(t - Double(i)))
            tel.netUpHist.append(up(t - Double(i)))
            let v = total(t - Double(i))
            tel.cpuHist.append(v)
            tel.sysHist.append(v * 0.3)
            tel.memHist.append(clamp(memFrac(t - Double(i)) + sin((t - Double(i)) * 0.05) * 0.015, 0, 1))
        }
        tel.sampleTime = t
        return tel
    }
}
