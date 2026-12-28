import Foundation
import IOKit
import IOUSBHost

/// The HX Effects on USB: interface 0, bulk endpoints 0x01 and 0x81. The unit's audio, MIDI and HID interfaces are not
/// touched, so it keeps working as a sound card.
///
/// One read is always pending, from opening to closing. A cancelled read can lose a packet, and the unit then waits for
/// its acknowledgement and stops answering until it's plugged in again (docs/hxedit-preset-format.md).
final class USBDevice: USBLink, @unchecked Sendable {      // packets, end and closing are guarded by `lock`
    static let vendor = 0x0E41, product = 0x4245, runningClass = 0xEF
    private static let packetSize = 512, writeTimeout = 5.0

    private let interface: IOUSBHostInterface, input: IOUSBHostPipe, output: IOUSBHostPipe
    private let buffer: NSMutableData
    private let lock = NSCondition()
    private var packets: [[UInt8]] = [], end: USBError?, closing = false

    /// What a device says of itself.
    struct Identity: Equatable { var vendor: Int, product: Int, deviceClass: Int, name = "" }
    /// Which of these is an HX Effects running its normal firmware. Only that model is ever opened: its siblings speak the
    /// same language, but their presets are different, and one of ours could lock them up.
    static func pick(_ all: [Identity]) throws -> Int {
        guard let i = all.firstIndex(where: { $0.vendor == vendor && $0.product == product }) else {
            if let other = all.first(where: { $0.vendor == vendor }) { throw USBError.otherModel(other.name.isEmpty ? "other Line 6 device" : other.name) }
            throw USBError.notConnected
        }
        guard all[i].deviceClass == runningClass else { throw USBError.updateMode }
        return i
    }

    /// The HX Effects, if it's there and running its normal firmware.
    static func find() throws -> io_service_t {
        let devices = all()
        defer { devices.forEach { IOObjectRelease($0) } }
        let i = try pick(devices.map(identity))
        IOObjectRetain(devices[i])
        return devices[i]
    }
    /// Everything on USB. (macOS finds nothing when asked for a vendor without a product.)
    static func all() -> [io_service_t] {
        var found: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &found) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(found) }
        var devices: [io_service_t] = []
        while case let d = IOIteratorNext(found), d != 0 { devices.append(d) }
        return devices
    }
    static func identity(_ d: io_service_t) -> Identity {
        func number(_ k: String) -> Int { property(k, of: d) as? Int ?? -1 }
        return Identity(vendor: number("idVendor"), product: number("idProduct"), deviceClass: number("bDeviceClass"), name: text("USB Product Name", of: d))
    }
    /// The serial number of the HX Effects that is there, empty if it has none.
    static func serial() throws -> String {
        let device = try find()
        defer { IOObjectRelease(device) }
        return text("USB Serial Number", of: device)
    }
    private static func property(_ key: String, of d: io_service_t) -> Any? { IORegistryEntryCreateCFProperty(d, key as CFString, nil, 0)?.takeRetainedValue() }
    private static func text(_ key: String, of d: io_service_t) -> String { (property(key, of: d) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func dataInterface(of device: io_service_t) throws -> io_service_t {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { throw USBError.notConnected }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            let number = IORegistryEntryCreateCFProperty(child, "bInterfaceNumber" as CFString, nil, 0)?.takeRetainedValue() as? Int
            if number == 0, IOObjectConformsTo(child, "IOUSBHostInterface") != 0 { return child }
            IOObjectRelease(child)
        }
        throw USBError.unexpected("The HX Effects has no data interface on USB.")
    }

    init() throws {
        let device = try Self.find()
        defer { IOObjectRelease(device) }
        let service = try Self.dataInterface(of: device)
        defer { IOObjectRelease(service) }
        do {
            interface = try IOUSBHostInterface(__ioService: service, options: [], queue: DispatchQueue(label: "hx.usb.io"),
                                               interestHandler: nil)
        } catch { throw Self.explain(error) }
        do {
            input = try interface.copyPipe(withAddress: 0x81)
            output = try interface.copyPipe(withAddress: 0x01)
            buffer = try interface.ioData(withCapacity: Self.packetSize)
        } catch { interface.destroy(); throw Self.explain(error) }
        do { try readNext() } catch { interface.destroy(); throw Self.explain(error) }
    }

    private static func explain(_ error: Error) -> USBError {
        let code = IOReturn(truncatingIfNeeded: (error as NSError).code)
        switch code {
        case kIOReturnExclusiveAccess, kIOReturnBusy: return .busy
        case kIOReturnNoDevice, kIOReturnNotAttached, kIOReturnAborted, kIOReturnNotResponding: return .unplugged
        default: return .unexpected("USB error: \(error.localizedDescription) (0x\(String(UInt32(bitPattern: code), radix: 16)))")
        }
    }

    private func readNext() throws {
        try input.enqueueIORequest(with: buffer, completionTimeout: 0) { [weak self] status, count in
            self?.finished(status, count)
        }
    }
    private func finished(_ status: IOReturn, _ count: Int) {
        lock.lock()
        defer { lock.broadcast(); lock.unlock() }
        guard !closing else { return }
        guard status == kIOReturnSuccess else {
            end = Self.explain(NSError(domain: NSMachErrorDomain, code: Int(status)))
            return
        }
        if count > 0 { packets.append(Array(Data(bytes: buffer.bytes, count: count))) }
        do { try readNext() } catch { end = Self.explain(error) }
    }

    func read(within seconds: TimeInterval) throws -> [UInt8]? {
        let deadline = Date(timeIntervalSinceNow: seconds)
        lock.lock()
        defer { lock.unlock() }
        while packets.isEmpty {
            if let end { throw end }
            if !lock.wait(until: deadline) { break }
        }
        return packets.isEmpty ? nil : packets.removeFirst()
    }

    func write(_ packet: [UInt8]) throws {
        var sent = 0
        do {
            try output.__sendIORequest(with: NSMutableData(data: Data(packet)), bytesTransferred: &sent, completionTimeout: Self.writeTimeout)
        } catch {
            if IOReturn(truncatingIfNeeded: (error as NSError).code) == kIOReturnTimeout { throw USBError.silent("The unit doesn't take data") }
            throw Self.explain(error)
        }
        guard sent == packet.count else { throw USBError.unexpected("USB write: \(sent) of \(packet.count) bytes") }
    }

    func close() {
        lock.lock()
        closing = true
        lock.unlock()
        interface.destroy()
    }
}
