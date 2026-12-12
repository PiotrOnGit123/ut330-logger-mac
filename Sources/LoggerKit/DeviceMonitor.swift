import Foundation
import IOKit
import IOKit.usb

/// Watches for the logger being plugged in or removed (IOKit notifications).
public final class DeviceMonitor {
    private var port: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    private let onChange: (Bool) -> Void

    /// `onChange(isPresent)` is called on the main queue.
    public init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
    }

    deinit { stop() }

    public func start() {
        guard port == nil else { return }
        port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        func matching() -> CFMutableDictionary {
            let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
            m["idVendor"] = USBIdentifiers.vendorID
            m["idProduct"] = USBIdentifiers.productID
            return m
        }
        let cb: IOServiceMatchingCallback = { refcon, iterator in
            guard let refcon else { return }
            let me = Unmanaged<DeviceMonitor>.fromOpaque(refcon).takeUnretainedValue()
            var any = false
            while case let s = IOIteratorNext(iterator), s != 0 { any = true; IOObjectRelease(s) }
            if any { me.notify() }
        }
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matching(), cb, ctx, &addedIterator)
        IOServiceAddMatchingNotification(port, kIOTerminatedNotification, matching(), cb, ctx, &removedIterator)
        // Arm the iterators.
        while case let s = IOIteratorNext(addedIterator), s != 0 { IOObjectRelease(s) }
        while case let s = IOIteratorNext(removedIterator), s != 0 { IOObjectRelease(s) }
        notify()
    }

    private func notify() {
        // Give the interfaces and the serial driver a moment to appear.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.onChange(USBVendorTransport.isDevicePresent())
        }
    }

    public func stop() {
        if addedIterator != 0 { IOObjectRelease(addedIterator); addedIterator = 0 }
        if removedIterator != 0 { IOObjectRelease(removedIterator); removedIterator = 0 }
        if let p = port { IONotificationPortDestroy(p); port = nil }
    }
}
