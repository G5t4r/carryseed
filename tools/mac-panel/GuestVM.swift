// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Virtualization

private func systemError() -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
}

// The service's TCP ports in the VM (panel, audio, web, volume, camera) reach the app as local
// TCP ports on 127.0.0.1. Each accepted connection opens a vsock connection to the same port in
// the guest, where vm/vsock-relay connects it on to the service. Each direction copies on a
// thread of its own with blocking I/O, so the screen's stream never holds up touches and keys.
private func blocking(_ fd: Int32) {
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
}

private func copy(from source: Int32, to destination: Int32) {
    var buffer = [UInt8](repeating: 0, count: 1 << 16)
    outer: while true {
        let n = read(source, &buffer, buffer.count)
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { break }
        var offset = 0
        while offset < n {
            let w = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + offset, n - offset) }
            if w < 0 && errno == EINTR { continue }
            if w <= 0 { break outer }
            offset += w
        }
    }
    shutdown(destination, SHUT_WR)
    shutdown(source, SHUT_RD)
}

final class PortBridge: @unchecked Sendable {
    let guestPort: UInt32
    private(set) var port: UInt16 = 0
    private let listener: Int32
    private let lock = NSLock()
    private var _device: VZVirtioSocketDevice?
    @MainActor var device: VZVirtioSocketDevice? {
        get { lock.withLock { _device } }
        set { lock.withLock { _device = newValue } }
    }

    init(guestPort: UInt32) throws {
        self.guestPort = guestPort
        listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard listener >= 0 else { throw systemError() }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 16) == 0 &&
                    getsockname(listener, $0, &length) == 0
            }
        }
        guard bound else { let error = systemError(); close(listener); throw error }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in accepting() }
    }

    private func accepting() {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { if errno == EINTR || errno == ECONNABORTED { continue }; return }
            var one: Int32 = 1
            _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.main.async { [self] in
                guard let device else { close(client); return }
                device.connect(toPort: guestPort) { result in
                    guard case .success(let connection) = result else { close(client); return }
                    let guest = dup(connection.fileDescriptor)
                    connection.close()
                    guard guest >= 0 else { close(client); return }
                    blocking(guest)
                    blocking(client)
                    var one: Int32 = 1
                    _ = setsockopt(guest, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                    let done = DispatchGroup()
                    for (source, destination) in [(client, guest), (guest, client)] {
                        done.enter()
                        Thread.detachNewThread { copy(from: source, to: destination); done.leave() }
                    }
                    done.notify(queue: .global()) { close(client); close(guest) }
                }
            }
        }
    }
}

@MainActor
final class GuestVM: NSObject, @MainActor VZVirtualMachineDelegate {
    static let shared = GuestVM()
    private let files = FileManager.default
    private let resources = Bundle.main.resourceURL?.appendingPathComponent("vm")
    let disk = URL.applicationSupportDirectory.appendingPathComponent("Carryseed/data.img")
    let log = URL.homeDirectory.appendingPathComponent("Library/Logs/Carryseed/vm.log")
    let forcedExternal = ProcessInfo.processInfo.environment["CARRYSEED_EXTERNAL_SERVICE"] == "1"
    var bundled: Bool {
        guard let resources else { return false }
        return ["Image", "rootfs.img"].allSatisfy {
            files.fileExists(atPath: resources.appendingPathComponent($0).path)
        }
    }
    lazy var enabled = bundled && !forcedExternal && !UserDefaults.standard.bool(forKey: "externalService")
    private var machine: VZVirtualMachine?
    private var bridges = [PortBridge]()
    private var diskLock: FileHandle?
    private var stopping: ((Bool) -> Void)?
    var changed: (() -> Void)?
    private(set) var state = "Pending"
    private(set) var failure: String?
    var running: Bool { machine?.state == .running && stopping == nil && failure == nil }
    var ports: [UInt16] { bridges.map(\.port) }
    var active: Bool { machine != nil }
    static let mib: UInt64 = 1 << 20
    static let cpuRange = VZVirtualMachineConfiguration.minimumAllowedCPUCount...VZVirtualMachineConfiguration.maximumAllowedCPUCount
    static let memoryRange: ClosedRange<Int> = {
        let lower = Int((VZVirtualMachineConfiguration.minimumAllowedMemorySize + mib - 1) / mib)
        let upper = Int(VZVirtualMachineConfiguration.maximumAllowedMemorySize / mib)
        return min(upper, max(4096, lower))...upper
    }()
    static var defaultCPU: Int { min(max(2, ProcessInfo.processInfo.activeProcessorCount - 2), 8) }
    static var defaultMemory: Int { min(8192, max(4096, Int(ProcessInfo.processInfo.physicalMemory / mib / 2))) }
    private(set) var cpu = 0
    private(set) var memory = 0

    static func setting(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        let value = UserDefaults.standard.integer(forKey: key)
        return min(range.upperBound, max(range.lowerBound, value == 0 ? fallback : value))
    }

    private func report(_ status: String, _ error: String? = nil) {
        state = status
        failure = error
        changed?()
    }

    private func prepareDisk(reset: Bool) throws {
        let directory = disk.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        if diskLock == nil {
            let lock = open(directory.appendingPathComponent("vm.lock").path,
                            O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK, 0o600)
            guard lock >= 0 else { throw systemError() }
            diskLock = FileHandle(fileDescriptor: lock, closeOnDealloc: true)
        }
        if reset && files.fileExists(atPath: disk.path) { try files.removeItem(at: disk) }
        let fd = open(disk.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        if fd < 0 && errno == EEXIST { return }
        guard fd >= 0 else { throw systemError() }
        defer { close(fd) }
        if ftruncate(fd, 64 << 30) != 0 {
            let error = systemError()
            try? files.removeItem(at: disk)
            throw error
        }
    }

    private func configuration() throws -> VZVirtualMachineConfiguration {
        guard let resources else { throw CocoaError(.fileNoSuchFile) }
        let config = VZVirtualMachineConfiguration()
        let boot = VZLinuxBootLoader(kernelURL: resources.appendingPathComponent("Image"))
        boot.commandLine = "console=hvc0 root=/dev/vda ro rootfstype=ext4 init=/sbin/carryseed-init quiet"
        config.bootLoader = boot
        config.platform = VZGenericPlatformConfiguration()
        config.cpuCount = cpu
        config.memorySize = UInt64(memory) * Self.mib
        let root = try VZDiskImageStorageDeviceAttachment(url: resources.appendingPathComponent("rootfs.img"), readOnly: true)
        let data = try VZDiskImageStorageDeviceAttachment(url: disk, readOnly: false,
                                                         cachingMode: .automatic, synchronizationMode: .full)
        config.storageDevices = [root, data].map { VZVirtioBlockDeviceConfiguration(attachment: $0) }
        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        config.networkDevices = [network]
        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        config.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]
        config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        let directory = log.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        if files.fileExists(atPath: log.path) {
            let previous = directory.appendingPathComponent("vm.previous.log")
            if files.fileExists(atPath: previous.path) { try files.removeItem(at: previous) }
            try files.moveItem(at: log, to: previous)
        }
        let console = VZVirtioConsoleDeviceSerialPortConfiguration()
        console.attachment = try VZFileSerialPortAttachment(url: log, append: false)
        config.serialPorts = [console]
        try config.validate()
        return config
    }

    func start(reset: Bool = false) {
        guard enabled, machine == nil else { return }
        cpu = Self.setting("vmCPU", Self.defaultCPU, Self.cpuRange)
        memory = Self.setting("vmMemory", Self.defaultMemory, Self.memoryRange)
        report("Starting")
        do {
            try prepareDisk(reset: reset)
            let vm = VZVirtualMachine(configuration: try configuration())
            machine = vm
            vm.delegate = self
            vm.start { [self] result in
                guard machine === vm else { return }
                switch result {
                case .failure(let error): finished(vm, error.localizedDescription)
                case .success:
                    if stopping != nil { requestShutdown(vm); return }
                    do {
                        guard let device = vm.socketDevices.first as? VZVirtioSocketDevice else {
                            throw CocoaError(.featureUnsupported)
                        }
                        if bridges.isEmpty {
                            bridges = try [27042, 27043, 8080, 27045, 27046].map { try PortBridge(guestPort: $0) }
                        }
                        for bridge in bridges { bridge.device = device }
                        report("Running")
                    } catch {
                        stop { [self] _ in report("Failed", error.localizedDescription) }
                    }
                }
            }
        } catch { report("Failed", error.localizedDescription) }
    }

    func stop(_ completion: @escaping (Bool) -> Void) {
        guard let vm = machine else { completion(true); return }
        // Quit supersedes a pending reset.
        let pending = stopping != nil
        stopping = completion
        guard !pending else { return }
        report("Stopping")
        bridges.forEach { $0.device = nil }
        if vm.canRequestStop { requestShutdown(vm) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak vm] in
            guard let self, let vm, self.machine === vm, self.stopping != nil else { return }
            if vm.state == .stopped || vm.state == .error { self.finished(vm, nil); return }
            vm.stop { error in
                guard self.machine === vm else { return }
                if let error, vm.state != .stopped && vm.state != .error {
                    let callback = self.stopping
                    self.stopping = nil
                    self.report("Failed", error.localizedDescription)
                    callback?(false)
                } else { self.finished(vm, nil) }
            }
        }
    }

    private func requestShutdown(_ vm: VZVirtualMachine) {
        try? vm.requestStop()
        (vm.socketDevices.first as? VZVirtioSocketDevice)?.connect(toPort: 27044) { _ in }
    }

    private func finished(_ vm: VZVirtualMachine, _ reason: String?) {
        guard machine === vm else { return }
        bridges.forEach { $0.device = nil }
        machine = nil
        let callback = stopping
        stopping = nil
        if callback == nil { report("Failed", reason ?? "Linux shut down unexpectedly.") }
        else { report("Stopped"); DispatchQueue.main.async { callback?(true) } }
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) { finished(virtualMachine, nil) }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        finished(virtualMachine, error.localizedDescription)
    }

    @objc func restart() { stop { [self] stopped in if stopped { start() } } }
    @objc func showLog() {
        if !NSWorkspace.shared.open(log) {
            let alert = NSAlert()
            alert.messageText = "Could not open the Linux console log"
            alert.informativeText = log.path
            alert.runModal()
        }
    }
}
