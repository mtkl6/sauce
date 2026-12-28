import Foundation
import IOKit
import IOKit.ps

enum Metric: String, CaseIterable, Identifiable {
    case cpu, gpu, memory, disk, network, battery, power
    var id: String { rawValue }
    var name: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "Memory"
        case .disk: return "Disk"
        case .network: return "Network"
        case .battery: return "Battery"
        case .power: return "Power"
        }
    }
    var label: String {
        switch self {
        case .memory: return "RAM"
        case .disk: return "SSD"
        case .network: return "NET"
        case .battery: return "BAT"
        case .power: return "PWR"
        default: return name
        }
    }
}

struct Reading {
    struct Field {
        let name: String
        let text: String
        init(_ name: String, _ text: String) { self.name = name; self.text = text }
    }
    // Percent for utilization, watts for power, bytes per second for network.
    let value: Double
    var incoming: Double?
    var outgoing: Double?
    var charging = false
    var summary: [Field] = []
    var details: [Field] = []
    var cores: [Double] = []
    var portions: [Double] = []
    var processes: [Field] = []

    static func bytes(_ value: Double, base: Double = 1024, compact: Bool = false) -> String {
        var number = value
        var unit = 0
        while number >= base && unit < 4 { number /= base; unit += 1 }
        let suffix = (compact ? ["B","K","M","G","T"] : [" B"," KB"," MB"," GB"," TB"])[unit]
        return String(format: unit == 0 || number >= 100 || (compact && number >= 10) ? "%.0f" : "%.1f", number) + suffix
    }

    static func rate(_ number: Double) -> String { bytes(number, base: 1000) + "/s" }
    static func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }

    func display(_ metric: Metric) -> String {
        switch metric {
        case .network: return Self.bytes(value, base: 1000, compact: true)
        case .power: return String(format: "%.1fW", value)
        default: return Self.percent(value)
        }
    }
}

struct Totals {
    let time: Double
    let received: UInt64
    let sent: UInt64
    func rates(since previous: Totals?) -> (Double, Double)? {
        guard let previous, time > previous.time, received >= previous.received, sent >= previous.sent else { return nil }
        return (Double(received - previous.received) / (time - previous.time),
                Double(sent - previous.sent) / (time - previous.time))
    }
}

// One reader per sampling session. Only the open popover requests detailed
// counters, and all deltas use monotonic elapsed time, including on slow ticks.
actor Measurements {
    private let hostPort: mach_port_t
    private let physicalMemory: Double
    private let pageSize: Double
    private let timebaseSeconds: Double
    private var batteryService: io_service_t = 0
    private var gpuService: io_service_t = 0
    private var networkBuffer: UnsafeMutableRawPointer?
    private var networkBufferCapacity = 0
    private var pidBuffer: [pid_t] = []
    private var procNameBuffer = [CChar](repeating: 0, count: 256)
    private var lastTicks: [UInt32] = []
    private var lastNetwork: [String: Totals] = [:]
    private var lastDisk: Totals?
    private var lastProcesses: [pid_t: (start: UInt64, counters: Totals)] = [:]
    private var leaders: [Field] = []
    private var rankedAt = -Double.infinity
    private var lastDetail: Metric?
    private var pluggedIn: Bool?
    private var lastPowerCheck = -Double.infinity
    private typealias Field = Reading.Field

    init() {
        self.hostPort = mach_host_self()
        self.physicalMemory = Double(ProcessInfo.processInfo.physicalMemory)
        self.pageSize = Double(vm_kernel_page_size)
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        self.timebaseSeconds = 1e-9 * Double(timebase.numer) / Double(timebase.denom)
    }

    deinit {
        if hostPort != 0 { mach_port_deallocate(mach_task_self_, hostPort) }
        if batteryService != 0 { IOObjectRelease(batteryService) }
        if gpuService != 0 { IOObjectRelease(gpuService) }
        networkBuffer?.deallocate()
    }

    private func cachedService(_ current: inout io_service_t, matching name: String) -> io_service_t {
        if current == 0 {
            current = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
        }
        return current
    }

    private func resetService(_ current: inout io_service_t, matching name: String) -> io_service_t {
        if current != 0 { IOObjectRelease(current) }
        current = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
        return current
    }

    struct Sample {
        var readings: [Metric: Reading] = [:]
        var onBattery = false
    }

    func read(_ metrics: Set<Metric>, detail: Metric?, knownOnBattery: Bool? = nil) -> Sample {
        let now = ProcessInfo.processInfo.systemUptime
        var result = Sample()
        guard !metrics.isEmpty else { return result }
        if detail != lastDetail {
            lastProcesses.removeAll()
            lastDisk = nil
            leaders = []
            rankedAt = -.infinity
            lastDetail = detail
        }
        let needsBatteryService = metrics.contains(.battery) || metrics.contains(.power)
        // Only a handle retained from an earlier sample can need a retry.
        // Battery and Power share one lookup, including on Macs without a battery.
        var canRetryBattery = batteryService != 0
        var battery: io_service_t = needsBatteryService ? cachedService(&batteryService, matching: "AppleSmartBattery") : 0
        if let knownOnBattery {
            pluggedIn = !knownOnBattery
            lastPowerCheck = now
        } else if battery != 0, let connected = number(battery, "ExternalConnected") {
            pluggedIn = connected != 0
            lastPowerCheck = now
        } else if pluggedIn == nil || now - lastPowerCheck > 25 {
            if let source = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
                pluggedIn = IOPSGetProvidingPowerSourceType(source)?.takeUnretainedValue() as String? == kIOPSACPowerValue
            }
            lastPowerCheck = now
        }
        result.onBattery = pluggedIn != true
        for metric in metrics {
            let full = detail == metric
            switch metric {
            case .cpu: result.readings[metric] = cpu(full)
            case .gpu: result.readings[metric] = gpu(full)
            case .memory: result.readings[metric] = memory(full)
            case .disk: result.readings[metric] = disk(now, full)
            case .network: result.readings[metric] = network(now, full)
            case .battery, .power:
                guard battery != 0 else { continue }
                func reading(_ service: io_service_t) -> Reading? {
                    metric == .battery ? charge(service, full) : power(service, full)
                }
                var value = reading(battery)
                if value == nil && canRetryBattery {
                    canRetryBattery = false
                    battery = resetService(&batteryService, matching: "AppleSmartBattery")
                    if battery != 0 { value = reading(battery) }
                }
                result.readings[metric] = value
            }
        }
        if let detail, [.cpu, .memory, .disk].contains(detail) {
            let interval = result.onBattery || ProcessInfo.processInfo.isLowPowerModeEnabled ? 6.0 : 3.0
            if now - rankedAt >= interval - 0.2 {
                leaders = topProcesses(detail, now)
                // CPU and I/O need a second point before the first ranking.
                rankedAt = !rankedAt.isFinite && detail != .memory ? now - interval + 1 : now
            }
            result.readings[detail]?.processes = leaders
        }
        return result
    }

    private func cpu(_ full: Bool) -> Reading? {
        var count: natural_t = 0
        var size: mach_msg_type_number_t = 0
        var pointer: processor_info_array_t?
        guard host_processor_info(hostPort, PROCESSOR_CPU_LOAD_INFO, &count, &pointer, &size) == KERN_SUCCESS,
              let pointer else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: pointer), vm_size_t(Int(size) * MemoryLayout<integer_t>.size)) }
        let strideCount = Int(CPU_STATE_MAX)
        let expected = Int(count) * strideCount
        guard Int(size) == expected else { return nil }
        if lastTicks.count != expected {
            lastTicks = [UInt32](repeating: 0, count: expected)
            for j in 0..<expected { lastTicks[j] = UInt32(bitPattern: pointer[j]) }
            return nil
        }
        var user = 0.0, system = 0.0, total = 0.0
        var cores: [Double] = []
        if full { cores.reserveCapacity(Int(count)) }
        for i in stride(from: 0, to: expected, by: strideCount) {
            func delta(_ state: Int32) -> Double {
                let j = i + Int(state)
                let cur = UInt32(bitPattern: pointer[j])
                let diff = Double(cur &- lastTicks[j])
                lastTicks[j] = cur
                return diff
            }
            let u = delta(CPU_STATE_USER) + delta(CPU_STATE_NICE)
            let s = delta(CPU_STATE_SYSTEM)
            let sum = u + s + delta(CPU_STATE_IDLE)
            user += u
            system += s
            total += sum
            if full { cores.append(100 * (u + s) / max(1, sum)) }
        }
        guard total > 0 else { return nil }
        var reading = Reading(value: 100 * (user + system) / total)
        if full {
            let minutes = Int(ProcessInfo.processInfo.systemUptime / 60)
            reading.cores = cores
            reading.portions = [100 * system / total, 100 * user / total]
            reading.summary = [Field("Logical cores", "\(count)"), Field("Uptime", "\(minutes / 1440)d \(minutes / 60 % 24)h \(minutes % 60)m")]
            reading.details = [Field("System", Reading.percent(100 * system / total)),
                               Field("User", Reading.percent(100 * user / total)),
                               Field("Idle", Reading.percent(100 - reading.value))]
            var load = [Double](repeating: 0, count: 3)
            if getloadavg(&load, 3) == 3 {
                reading.details.append(Field("Load · 1 / 5 / 15 min", load.map { String(format: "%.2f", $0) }.joined(separator: "   ")))
            }
            reading.details.append(Field("Thermal state", thermalState))
        }
        return reading
    }

    private func memory(_ full: Bool) -> Reading? {
        var info = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &size)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let total = physicalMemory
        let used = min(total, max(0, Double(Int(info.active_count) + Int(info.inactive_count) +
            Int(info.wire_count) + Int(info.compressor_page_count) - Int(info.purgeable_count) -
            Int(info.external_page_count)) * pageSize))
        var reading = Reading(value: 100 * used / total)
        if full {
            let wired = Double(info.wire_count) * pageSize
            let compressed = Double(info.compressor_page_count) * pageSize
            reading.portions = [max(0, used - wired - compressed), wired, compressed].map { 100 * $0 / total }
            reading.summary = [Field("Used", Reading.bytes(used)), Field("Physical", Reading.bytes(total))]
            reading.details = [Field("App memory", Reading.bytes(max(0, used - wired - compressed))),
                               Field("Wired", Reading.bytes(wired)), Field("Compressed", Reading.bytes(compressed)),
                               Field("Available", Reading.bytes(total - used))]
            var swap = xsw_usage()
            var length = MemoryLayout.size(ofValue: swap)
            if sysctlbyname("vm.swapusage", &swap, &length, nil, 0) == 0 {
                reading.details.append(Field("Swap used", Reading.bytes(Double(swap.xsu_used))))
            }
            var pressure: Int32 = 0
            length = MemoryLayout.size(ofValue: pressure)
            if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &length, nil, 0) == 0,
               let value = [1:"Normal", 2:"Warning", 4:"Critical"][Int(pressure)] {
                reading.details.append(Field("Memory pressure", value))
            }
        }
        return reading
    }

    private func property(_ service: io_service_t, _ name: String) -> Any? {
        guard service != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func number(_ service: io_service_t, _ name: String) -> Double? {
        (property(service, name) as? NSNumber)?.doubleValue
    }

    private func gpu(_ full: Bool) -> Reading? {
        var service = cachedService(&gpuService, matching: "IOAccelerator")
        guard service != 0 else { return nil }
        var data = property(service, "PerformanceStatistics") as? [String: Any]
        if data == nil {
            service = resetService(&gpuService, matching: "IOAccelerator")
            data = property(service, "PerformanceStatistics") as? [String: Any]
        }
        guard let data, let use = data["Device Utilization %"] as? Double else { return nil }
        var reading = Reading(value: use)
        if full {
            for (key, title) in [("Renderer Utilization %", "Renderer"), ("Tiler Utilization %", "Tiler")] {
                if let v = data[key] as? Double { reading.summary.append(Field(title, Reading.percent(v))) }
            }
            for (key, title) in [("In use system memory","Memory in use"), ("Alloc system memory","Allocated")] {
                if let v = data[key] as? Double { reading.details.append(Field(title, Reading.bytes(v))) }
            }
            reading.details.append(Field("Thermal state", thermalState))
        }
        return reading
    }

    private var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Normal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    private func charge(_ service: io_service_t, _ full: Bool) -> Reading? {
        guard let current = number(service, "CurrentCapacity"), let max = number(service, "MaxCapacity"), max > 0 else { return nil }
        let charging = number(service, "IsCharging") == 1
        var reading = Reading(value: 100 * current / max, charging: charging)
        if full {
            let ac = pluggedIn == true
            let status = charging ? "Charging" : (ac ? (current == max ? "Full" : "On hold") : "Discharging")
            reading.summary = [Field("Source", ac ? "Power adapter" : "Battery"), Field("Status", status)]
            if (charging || !ac), let time = number(service, charging ? "AvgTimeToFull" : "AvgTimeToEmpty"),
               time > 0 && time < 65535 {
                reading.details.append(Field(charging ? "Time to full" : "Time remaining", "\(Int(time) / 60)h \(Int(time) % 60)m"))
            }
            if let volts = number(service, "Voltage"), let current = property(service, "Amperage") as? NSNumber {
                let amps = Double(current.int32Value)
                reading.details += [Field("Battery power", String(format: "%.2f W", abs(amps * volts / 1e6))),
                                    Field("Current", String(format: "%+.0f mA", amps)),
                                    Field("Voltage", String(format: "%.2f V", volts / 1000))]
            }
            if let data = property(service, "BatteryData") as? [String: Any],
               let capacity = data["FullChargeCapacity"] as? Double, let design = data["DesignCapacity"] as? Double,
               design > 0 && capacity > 0 {
                reading.details += [Field("Full charge", "\(Int(capacity)) mAh"), Field("Design capacity", "\(Int(design)) mAh"),
                                    Field("Full vs. design", Reading.percent(100 * capacity / design))]
            }
            if let cycles = number(service, "CycleCount") { reading.details.append(Field("Cycles", "\(Int(cycles))")) }
            if let load = power(service, false) { reading.details.append(Field("System power", load.display(.power))) }
            reading.details.append(Field("Low Power Mode", ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off"))
        }
        return reading
    }

    private func power(_ service: io_service_t, _ full: Bool) -> Reading? {
        guard let values = property(service, "PowerTelemetryData") as? [String: Any],
              let load = values["SystemLoad"] as? Double, load >= 0, load < 1_000_000 else { return nil }
        var reading = Reading(value: load / 1000)
        if full {
            reading.summary = [Field("Source", pluggedIn == true ? "Power adapter" : "Battery"), Field("Thermal state", thermalState)]
            for (key, title, unit) in [("SystemPowerIn", "Power in", "W"), ("SystemVoltageIn", "Voltage in", "V"),
                                       ("SystemCurrentIn", "Current in", "A")] {
                if let value = values[key] as? NSNumber {
                    reading.details.append(Field(title, String(format: "%.2f ", Double(value.int32Value) / 1000) + unit))
                }
            }
            reading.details.append(Field("Low Power Mode", ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off"))
        }
        return reading
    }

    private func disk(_ now: Double, _ full: Bool) -> Reading? {
        var fs = statfs()
        guard statfs("/System/Volumes/Data", &fs) == 0, fs.f_blocks > 0 else { return nil }
        let total = Double(fs.f_blocks) * Double(fs.f_bsize)
        let free = Double(fs.f_bavail) * Double(fs.f_bsize)
        var reading = Reading(value: 100 * (1 - free / total))
        if full {
            func format(_ value: Double) -> String { Reading.bytes(value, base: 1000) }
            reading.summary = [Field("Free", format(free)), Field("Total", format(total))]
            reading.details = [Field("Startup volume used", format(total - free))]
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS
            else { return reading }
            defer { IOObjectRelease(iterator) }
            var read: UInt64 = 0, written: UInt64 = 0
            var found = false
            while true {
                let driver = IOIteratorNext(iterator)
                guard driver != 0 else { break }
                defer { IOObjectRelease(driver) }
                guard let stats = property(driver, "Statistics") as? [String: Any],
                      let r = stats["Bytes (Read)"] as? UInt64, let w = stats["Bytes (Write)"] as? UInt64 else { continue }
                found = true
                read += r
                written += w
            }
            if found {
                let counters = Totals(time: now, received: read, sent: written)
                if let (r, w) = counters.rates(since: lastDisk) {
                    reading.incoming = r
                    reading.outgoing = w
                    reading.details += [Field("Read · all disks", Reading.rate(r)), Field("Write · all disks", Reading.rate(w))]
                }
                lastDisk = counters
                reading.details += [Field("Total read", format(Double(read))), Field("Total written", format(Double(written)))]
            }
        }
        return reading
    }

    private func network(_ now: Double, _ full: Bool) -> Reading? {
        // Count physical interfaces only. Including utun and bridges as well
        // would count the same packets again on Macs running a VPN.
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        if length > networkBufferCapacity {
            networkBuffer?.deallocate()
            let capacity = length + 512
            networkBuffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<if_msghdr2>.alignment)
            networkBufferCapacity = capacity
        }
        guard let buffer = networkBuffer else { return nil }
        var actual = networkBufferCapacity
        guard sysctl(&mib, 6, buffer, &actual, nil, 0) == 0 else { return nil }
        length = actual
        var offset = 0, down = 0.0, up = 0.0, rx = 0.0, tx = 0.0
        var next: [String: Totals] = Dictionary(minimumCapacity: max(4, lastNetwork.count))
        var active: [String] = []
        let headerSize = MemoryLayout<if_msghdr2>.size
        let minSize = headerSize + MemoryLayout<sockaddr_dl>.size
        while offset + 4 <= length {
            let start = buffer.advanced(by: offset)
            let size = Int(start.loadUnaligned(as: UInt16.self))
            guard size >= 4, offset + size <= length else { return nil }
            offset += size
            guard size >= minSize else { continue }
            let message = start.loadUnaligned(as: if_msghdr2.self)
            guard message.ifm_type == RTM_IFINFO2, message.ifm_flags & IFF_UP != 0 else { continue }
            let link = start.loadUnaligned(fromByteOffset: headerSize, as: sockaddr_dl.self)
            let nlen = Int(link.sdl_nlen)
            guard link.sdl_family == AF_LINK, nlen >= 2, nlen < IFNAMSIZ else { continue }
            let id: String? = withUnsafeBytes(of: link.sdl_data) { raw in
                let isEn = raw[0] == 0x65 && raw[1] == 0x6E // "en"
                let isPdp = nlen >= 6 && raw[0] == 0x70 && raw[1] == 0x64 && raw[2] == 0x70
                    && raw[3] == 0x5F && raw[4] == 0x69 && raw[5] == 0x70 // "pdp_ip"
                guard isEn || isPdp else { return nil }
                return String(decoding: raw.prefix(nlen), as: UTF8.self)
            }
            guard let id else { continue }
            let counters = Totals(time: now, received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes)
            next[id] = counters
            if full && counters.received + counters.sent > 0 { active.append(id) }
            rx += Double(counters.received)
            tx += Double(counters.sent)
            if let (r, w) = counters.rates(since: lastNetwork[id]) { down += r; up += w }
        }
        defer { lastNetwork = next }
        guard !lastNetwork.isEmpty || next.isEmpty else { return nil }
        var reading = Reading(value: down, incoming: down, outgoing: up)
        if full {
            reading.details = [Field("Total download", Reading.bytes(rx, base: 1000)),
                               Field("Total upload", Reading.bytes(tx, base: 1000)),
                               Field("Interfaces", active.isEmpty ? "No traffic" : active.sorted().joined(separator: ", "))]
        }
        return reading
    }

    private func topProcesses(_ metric: Metric, _ now: Double) -> [Field] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        let needed = Int(count) + 32
        if pidBuffer.count < needed {
            pidBuffer = [pid_t](repeating: 0, count: needed)
        }
        let bytes = Int32(pidBuffer.count * MemoryLayout<pid_t>.stride)
        let end = proc_listallpids(&pidBuffer, bytes)
        guard end > 0 else { return [] }
        let seconds = timebaseSeconds
        var next: [pid_t: (start: UInt64, counters: Totals)] = metric == .memory ? [:] : Dictionary(minimumCapacity: Int(end))
        var top: [(pid_t, Double)] = []
        top.reserveCapacity(6)
        for pid in pidBuffer.prefix(Int(end)) where pid > 0 {
            var info = rusage_info_v4()
            let success = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard success == 0 else { continue }
            var value = Double(info.ri_phys_footprint)
            if metric != .memory {
                let counters = metric == .cpu
                    ? Totals(time: now, received: info.ri_user_time, sent: info.ri_system_time)
                    : Totals(time: now, received: info.ri_diskio_bytesread, sent: info.ri_diskio_byteswritten)
                next[pid] = (info.ri_proc_start_abstime, counters)
                guard let previous = lastProcesses[pid], previous.start == info.ri_proc_start_abstime,
                      let (first, second) = counters.rates(since: previous.counters) else { continue }
                value = (first + second) * (metric == .cpu ? seconds * 100 : 1)
            }
            guard value > 0 && (top.count < 5 || value > top.last!.1) else { continue }
            top.append((pid, value))
            top.sort { $0.1 > $1.1 }
            if top.count > 5 { top.removeLast() }
        }
        lastProcesses = next
        return top.compactMap { pid, value in
            procNameBuffer[0] = 0
            guard proc_name(pid, &procNameBuffer, UInt32(procNameBuffer.count)) > 0 else { return nil }
            let text = metric == .cpu ? String(format: "%.1f%%", value)
                : (metric == .disk ? Reading.rate(value) : Reading.bytes(value))
            return Field(String(cString: procNameBuffer), text)
        }
    }
}
