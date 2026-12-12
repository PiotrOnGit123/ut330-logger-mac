import Foundation
import IOKit
import IOKit.usb
import IOUSBHost

/// A request/response channel to the logger.
public protocol LoggerTransport: AnyObject {
    /// Sends one framed command and returns the body of the framed answer.
    func exchange(_ body: [UInt8], timeout: TimeInterval) throws -> [UInt8]
    /// Sends one framed command and returns the raw answer bytes (used for unframed data pages).
    func exchangeRaw(_ body: [UInt8], maxLength: Int, timeout: TimeInterval) throws -> [UInt8]
    func close()
}

public enum USBIdentifiers {
    public static let vendorID = 0x5656
    public static let productID = 0x4608
}

// MARK: - IOKit helpers

enum IORegistry {
    static func intProperty(_ s: io_service_t, _ key: String, parents: Bool = false) -> Int? {
        let opts: IOOptionBits = parents ? IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively) : 0
        return IORegistryEntrySearchCFProperty(s, kIOServicePlane, key as CFString, kCFAllocatorDefault, opts) as? Int
    }

    static func stringProperty(_ s: io_service_t, _ key: String, parents: Bool = false) -> String? {
        let opts: IOOptionBits = parents ? IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively) : 0
        return IORegistryEntrySearchCFProperty(s, kIOServicePlane, key as CFString, kCFAllocatorDefault, opts) as? String
    }

    /// Finds the vendor specific interface (class 0xFF) of the logger.
    static func findVendorInterface() -> io_service_t? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            if intProperty(s, "bInterfaceClass") == 0xFF,
               intProperty(s, "idVendor", parents: true) == USBIdentifiers.vendorID,
               intProperty(s, "idProduct", parents: true) == USBIdentifiers.productID {
                return s
            }
            IOObjectRelease(s)
        }
        return nil
    }

    /// Describes the attached logger(s) (USB level), without opening them.
    static func attachedDevices() -> [(product: String, serial: String)] {
        var it: io_iterator_t = 0
        let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        m["idVendor"] = USBIdentifiers.vendorID
        m["idProduct"] = USBIdentifiers.productID
        guard IOServiceGetMatchingServices(kIOMainPortDefault, m, &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [(String, String)] = []
        while case let s = IOIteratorNext(it), s != 0 {
            out.append((stringProperty(s, "USB Product Name") ?? "UT330", stringProperty(s, "USB Serial Number") ?? ""))
            IOObjectRelease(s)
        }
        return out
    }

    /// Path of the CDC serial port (/dev/cu.usbmodem…) belonging to the logger.
    static func serialPortPath() -> String? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            if intProperty(s, "idVendor", parents: true) == USBIdentifiers.vendorID,
               intProperty(s, "idProduct", parents: true) == USBIdentifiers.productID,
               let path = stringProperty(s, "IOCalloutDevice") {
                return path
            }
        }
        return nil
    }
}

// MARK: - Vendor interface transport (IOUSBHost, bulk endpoints)

public final class USBVendorTransport: LoggerTransport {
    private let interface: IOUSBHostInterface
    private let inPipe: IOUSBHostPipe
    private let outPipe: IOUSBHostPipe
    private let maxPacket: Int
    private var closed = false

    public static func isDevicePresent() -> Bool { !IORegistry.attachedDevices().isEmpty }
    public static func attachedDevices() -> [(product: String, serial: String)] { IORegistry.attachedDevices() }

    public init() throws {
        guard let service = IORegistry.findVendorInterface() else { throw LoggerError.notConnected }
        defer { IOObjectRelease(service) }
        let iface: IOUSBHostInterface
        do {
            iface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
        } catch {
            let ns = error as NSError
            if ns.code == Int(kIOReturnExclusiveAccess) || ns.code == Int(kIOReturnNotPermitted) {
                throw LoggerError.busy("Close other logger software and try again.")
            }
            throw LoggerError.io("cannot open USB interface (\(ns.localizedDescription))")
        }
        var inP: IOUSBHostPipe?
        var outP: IOUSBHostPipe?
        var mps = 64
        let cfg = iface.configurationDescriptor
        let ifd = iface.interfaceDescriptor
        var ep = IOUSBGetNextEndpointDescriptor(cfg, ifd, nil)
        while let e = ep {
            let addr = e.pointee.bEndpointAddress
            if e.pointee.bmAttributes & 0x3 == 0x2 {
                let pipe = try? iface.copyPipe(withAddress: Int(addr))
                if addr & 0x80 != 0 { inP = pipe; mps = max(64, Int(e.pointee.wMaxPacketSize)) } else { outP = pipe }
            }
            ep = IOUSBGetNextEndpointDescriptor(cfg, ifd, UnsafePointer(OpaquePointer(e)))
        }
        guard let i = inP, let o = outP else {
            iface.destroy()
            throw LoggerError.io("bulk endpoints not found")
        }
        interface = iface
        inPipe = i
        outPipe = o
        maxPacket = mps
    }

    deinit { close() }

    public func close() {
        guard !closed else { return }
        closed = true
        interface.destroy()
    }

    private func send(_ body: [UInt8], timeout: TimeInterval) throws {
        var frame = Frame.encode(body)
        let data = NSMutableData(bytes: &frame, length: frame.count)
        var sent = 0
        do {
            try outPipe.__sendIORequest(with: data, bytesTransferred: &sent, completionTimeout: timeout)
        } catch {
            throw mapError(error, "send")
        }
    }

    private func receive(maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
        // Bulk IN transfers must be a multiple of the max packet size.
        let mps = maxPacket
        let size = ((maxLength + mps - 1) / mps) * mps
        guard let data = NSMutableData(length: size) else { throw LoggerError.io("out of memory") }
        var got = 0
        do {
            try inPipe.__sendIORequest(with: data, bytesTransferred: &got, completionTimeout: timeout)
        } catch {
            throw mapError(error, "receive")
        }
        return Array(UnsafeBufferPointer(start: data.bytes.assumingMemoryBound(to: UInt8.self), count: got))
    }

    private func mapError(_ error: Error, _ what: String) -> LoggerError {
        let ns = error as NSError
        if ns.code == Int(kIOReturnTimeout) { return .timeout(what) }
        if ns.code == Int(kIOReturnNoDevice) || ns.code == Int(kIOReturnNotAttached) || ns.code == Int(kIOReturnNotOpen) || ns.code == Int(kIOReturnAborted) { return .notConnected }
        return .io("\(what): \(ns.localizedDescription) (\(String(format: "0x%08X", UInt32(truncatingIfNeeded: ns.code))))")
    }

    public func exchange(_ body: [UInt8], timeout: TimeInterval) throws -> [UInt8] {
        try send(body, timeout: timeout)
        var buffer: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            buffer += try receive(maxLength: 512, timeout: max(0.05, deadline.timeIntervalSinceNow))
            if var (b, _) = try Frame.decode(buffer) {
                guard b.first == body.first else {
                    throw LoggerError.badResponse("expected \(String(format: "%02X", body[0])), got \(Bytes.hex(Array(b.prefix(8))))")
                }
                // Firmware quirk: on this channel some answers (e.g. B4) insert the r/w byte without
                // increasing the length field, so the last value byte sits before the checksum.
                // A transfer always carries exactly one answer, so everything up to the
                // trailing 2 checksum bytes belongs to the body.
                if let start = Frame.firstHeader(in: buffer), buffer.count > start + 3 + b.count + 2 {
                    b = Array(buffer[(start + 3)..<(buffer.count - 2)])
                }
                return b
            }
            if Date() > deadline { throw LoggerError.timeout("command \(String(format: "%02X", body[0]))") }
        }
    }

    public func exchangeRaw(_ body: [UInt8], maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
        try send(body, timeout: timeout)
        return try receive(maxLength: maxLength, timeout: timeout)
    }

    /// Discards stale bytes left in the IN endpoint (e.g. after an aborted operation).
    public func drain() {
        _ = try? receive(maxLength: 8192, timeout: 0.05)
    }
}

// MARK: - CDC serial transport (protocol of the Windows software)

public final class SerialTransport: LoggerTransport {
    private var fd: Int32 = -1
    public let path: String

    public static func findPort() -> String? { IORegistry.serialPortPath() }

    public init(path: String? = nil) throws {
        guard let p = path ?? IORegistry.serialPortPath() else { throw LoggerError.notConnected }
        self.path = p
        fd = open(p, O_RDWR | O_NOCTTY | O_NONBLOCK)
        if fd < 0 {
            if errno == EBUSY { throw LoggerError.busy("Serial port \(p) is busy.") }
            throw LoggerError.io("cannot open \(p): \(String(cString: strerror(errno)))")
        }
        _ = ioctl(fd, TIOCEXCL)
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        t.c_cflag |= tcflag_t(CS8 | CREAD | CLOCAL)
        cfsetispeed(&t, speed_t(B115200))
        cfsetospeed(&t, speed_t(B115200))
        tcsetattr(fd, TCSANOW, &t)
        tcflush(fd, TCIOFLUSH)
    }

    deinit { close() }

    public func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    private func write(_ bytes: [UInt8]) throws {
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EAGAIN { usleep(1000); continue }
                throw LoggerError.io("serial write: \(String(cString: strerror(errno)))")
            }
            off += n
        }
    }

    private func readAvailable(timeout: TimeInterval) throws -> [UInt8] {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let r = poll(&pfd, 1, Int32(max(1, timeout * 1000)))
        if r < 0 { throw LoggerError.io("serial poll: \(String(cString: strerror(errno)))") }
        if r == 0 { return [] }
        if pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { throw LoggerError.notConnected }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(fd, &buf, buf.count)
        if n < 0 { if errno == EAGAIN { return [] }; throw LoggerError.io("serial read: \(String(cString: strerror(errno)))") }
        return Array(buf.prefix(n))
    }

    public func exchange(_ body: [UInt8], timeout: TimeInterval) throws -> [UInt8] {
        tcflush(fd, TCIFLUSH)
        try write(Frame.encode(body))
        var buffer: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            buffer += try readAvailable(timeout: max(0.01, deadline.timeIntervalSinceNow))
            if let (b, _) = try Frame.decode(buffer) {
                guard b.first == body.first else { throw LoggerError.badResponse("serial: expected \(String(format: "%02X", body[0])), got \(Bytes.hex(Array(b.prefix(8))))") }
                return b
            }
        }
        throw LoggerError.timeout("serial command \(String(format: "%02X", body[0]))")
    }

    public func exchangeRaw(_ body: [UInt8], maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
        try write(Frame.encode(body))
        var buffer: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, buffer.count < maxLength {
            let chunk = try readAvailable(timeout: 0.15)
            if chunk.isEmpty, !buffer.isEmpty { break }
            buffer += chunk
        }
        return buffer
    }
}
