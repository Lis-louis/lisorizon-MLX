import Foundation
import IOKit.ps
import ProtectionCore

/// Mac の様子を読む（読むだけ。管理者の権限は要らない）
public final class MacSensorReader: @unchecked Sendable {
    private let chip = ChipTemperature()
    private let lock = NSLock()
    private var memory = MemoryLevel.normal
    private let source: DispatchSourceMemoryPressure

    public init() {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .global())
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = self.source.data
            self.lock.withLock { self.memory = event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal }
        }
        source.resume()
        // 通知は変わったときだけ来るので、起動時の値は自分で読む
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            lock.withLock { memory = level >= 4 ? .critical : level >= 2 ? .warning : .normal }
        }
    }
    deinit { source.cancel() }

    public func read() -> Reading {
        let thermal: ThermalLevel = switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .serious
        }
        let power = Self.power()
        let vm = Self.memory()
        return Reading(chipC: chip.hottest(), thermal: thermal, memory: lock.withLock { memory },
                       swapGB: Self.swapGB(), onBattery: power.onBattery, batteryPercent: power.percent,
                       availableGB: vm?.availableGB, swappedOutGB: vm?.swappedOutGB)
    }

    /// メモリの空きと、スワップへ書き出した合計。
    /// 空き = 全体 −（アプリのメモリ + 固定のメモリ + 圧縮したメモリ）。アクティビティモニタと同じ数え方
    public static func memory() -> (availableGB: Double, swappedOutGB: Double)? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = Double(getpagesize()), gb = 1_073_741_824.0
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        let used = (max(0, app) + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
        return (max(0, total - used) / gb, Double(stats.swapouts) * page / gb)
    }

    static func swapGB() -> Double? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return Double(usage.xsu_used) / 1_073_741_824
    }

    static func power() -> (onBattery: Bool, percent: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (false, nil) }
        for item in list {
            guard let d = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let current = d[kIOPSCurrentCapacityKey] as? Int, full = d[kIOPSMaxCapacityKey] as? Int
            let percent = current.flatMap { c in full.flatMap { $0 > 0 ? c * 100 / $0 : nil } }
            return (d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue, percent)
        }
        return (false, nil)
    }
}

/// チップの温度。Apple が公開していない関数を使うため、実行時に探す。
/// 見つからなければ nil を返し、アプリは起動できる（保護は macOS の 4 段階で続ける）。
final class ChipTemperature: @unchecked Sendable {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatching = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloat = @convention(c) (CFTypeRef, Int32) -> Double

    private let lock = NSLock()
    private var client: CFTypeRef?
    private var services: [CFTypeRef] = []
    private var copyEvent: CopyEvent?
    private var getFloat: GetFloat?

    init() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return }
        func find<T>(_ name: String, _ type: T.Type) -> T? { dlsym(handle, name).map { unsafeBitCast($0, to: type) } }
        guard let create = find("IOHIDEventSystemClientCreate", Create.self),
              let setMatching = find("IOHIDEventSystemClientSetMatching", SetMatching.self),
              let copyServices = find("IOHIDEventSystemClientCopyServices", CopyServices.self),
              let copyProperty = find("IOHIDServiceClientCopyProperty", CopyProperty.self),
              let copyEvent = find("IOHIDServiceClientCopyEvent", CopyEvent.self),
              let getFloat = find("IOHIDEventGetFloatValue", GetFloat.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let all = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        services = all.filter {
            let name = copyProperty($0, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
            return name.hasPrefix("PMU") && name.contains("tdie")
        }
        self.client = client; self.copyEvent = copyEvent; self.getFloat = getFloat
    }

    func hottest() -> Double? {
        lock.withLock {
            guard let copyEvent, let getFloat else { return nil }
            return services.compactMap { service in
                guard let event = copyEvent(service, 15, 0, 0)?.takeRetainedValue() else { return nil }
                let value = getFloat(event, 15 << 16)
                return value > 0 && value < 150 ? value : nil
            }.max()
        }
    }
}
