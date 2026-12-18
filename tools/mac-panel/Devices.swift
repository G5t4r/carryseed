// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

// The models themselves are Models.swift's (the table, tools/fwprep/devices.json).
@MainActor
final class Device {
    let folder: URL
    let model: DeviceModel
    let legacy: Bool
    var id: String { folder.lastPathComponent }
    /// Where its disk and GPU caches are: its own folder, or the one made for it in the folder
    /// chosen at New Device ("storage" in device.plist: another volume, say). Its settings stay
    /// in `folder` either way, so the list knows the device while that volume is away.
    var storage: URL {
        (values["storage"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? folder
    }
    var external: Bool { values["storage"] is String }
    /// False while the volume its storage is on is not there: it cannot start, and nothing
    /// may be made at that path meanwhile (it would land on the startup disk).
    var connected: Bool { !external || FileManager.default.fileExists(atPath: storage.path) }
    var disk: URL { storage.appendingPathComponent("data.img") }
    var name: String { values["name"] as? String ?? model.name }
    var created: Date { values["created"] as? Date ?? .distantPast }
    fileprivate var values: [String: Any]
    private var plist: URL { folder.appendingPathComponent("device.plist") }

    init(folder: URL, model: DeviceModel = .first, values: [String: Any] = [:], legacy: Bool = false) {
        self.folder = folder
        self.model = model
        self.legacy = legacy
        self.values = values
    }

    fileprivate func save(_ updated: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: updated, format: .binary, options: 0)
        try data.write(to: plist, options: .atomic)
        values = updated
    }

    private func value(_ key: String) -> Any? {
        let defaults = UserDefaults.standard
        if legacy { return defaults.object(forKey: key) }
        return defaults.volatileDomain(forName: UserDefaults.argumentDomain)[key] ?? values[key]
    }

    func string(forKey key: String) -> String? { value(key) as? String }
    func array(forKey key: String) -> [Any]? { value(key) as? [Any] }
    func integer(forKey key: String) -> Int {
        (value(key) as? NSNumber)?.intValue ?? (value(key) as? NSString)?.integerValue ?? 0
    }
    func bool(forKey key: String) -> Bool {
        (value(key) as? NSNumber)?.boolValue ?? (value(key) as? NSString)?.boolValue ?? false
    }
    func set(_ value: Any?, forKey key: String) {
        guard key != "model", key != "storage" else { return }
        if legacy { UserDefaults.standard.set(value, forKey: key); return }
        var updated = values
        updated[key] = value
        do { try save(updated) }
        catch { NSApp.presentError(error) }
    }

    func setting(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        let value = integer(forKey: key)
        return min(range.upperBound, max(range.lowerBound, value == 0 ? fallback : value))
    }

    /// Set up: iOS has been prepared on its disk once (the first start makes data.img).
    var installed: Bool { FileManager.default.fileExists(atPath: disk.path) }

    var cpu: Int { setting("vmCPU", GuestVM.defaultCPU, GuestVM.cpuRange) }
    var memory: Int { (setting("vmMemory", model.defaultMemory, GuestVM.memoryRange) + 1023) / 1024 * 1024 }

    static func lock(_ folder: URL) throws -> FileHandle {
        let fd = open(folder.appendingPathComponent("vm.lock").path,
                      O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        if fd < 0 && errno == EWOULDBLOCK {
            throw NSError(domain: "Carryseed", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Another copy of Carryseed is using this disk. Quit it and try again."])
        }
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    // After a crash, krun-vm can still hold its flock on data.img while it flushes the disk.
    static func lockDisk(_ folder: URL) throws -> FileHandle? {
        let fd = open(folder.appendingPathComponent("data.img").path, O_RDONLY | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        if fd < 0 && errno == EWOULDBLOCK {
            throw NSError(domain: "Carryseed", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "This device is still shutting down. Try again in a few seconds."])
        }
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

@MainActor
final class DeviceStore {
    private let files = FileManager.default
    private let directory: URL
    private(set) var devices = [Device]()

    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("Carryseed")) throws {
        directory = root.appendingPathComponent("Devices")
        if !files.fileExists(atPath: directory.path) {
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            try migrate(root)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for folder in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where UUID(uuidString: folder.lastPathComponent) != nil {
            do {
                let data = try Data(contentsOf: folder.appendingPathComponent("device.plist"))
                guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      values["name"] is String, values["created"] is Date,
                      let id = values["model"] as? String, let model = DeviceModel.named(id)
                else { throw CocoaError(.fileReadCorruptFile) }
                devices.append(Device(folder: folder, model: model, values: values))
            } catch {
                fputs("Skipping device \(folder.lastPathComponent): \(error.localizedDescription)\n", stderr)
            }
        }
        devices.sort { $0.created < $1.created }
    }

    // Publish the whole directory with a single rename. If interrupted, resume the
    // same UUID on the next launch, even if the disk has already moved.
    private func migrate(_ root: URL) throws {
        let stage = root.appendingPathComponent(".Devices-migration")
        guard files.fileExists(atPath: root.appendingPathComponent("data.img").path)
                || files.fileExists(atPath: stage.path) else { return }
        let lock = try Device.lock(root)
        defer { try? lock.close() }
        let diskLock = try Device.lockDisk(root)
        defer { try? diskLock?.close() }
        guard !files.fileExists(atPath: directory.path) else { return }
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        let folder = try files.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
            .first { UUID(uuidString: $0.lastPathComponent) != nil } ?? stage.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let stagedLock = try Device.lockDisk(folder)
        defer { try? stagedLock?.close() }
        var values: [String: Any] = ["name": "iPhone", "model": "iPhone14,7", "created": Date()]
        // Never save transient command-line overrides into the migrated device.
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let persisted = UserDefaults.standard.persistentDomain(forName: domain)
        for key in ["vmCPU", "vmMemory", "packagesSileo", "packagesTweaks", "packagesRoothide",
                    "packagesRemove", "packagesInstalled", "CameraSource", "CameraVideoPath",
                    "Location", "LocationMode", "LocationCustom", "MotionHeading"] {
            values[key] = persisted?[key]
        }
        try Device(folder: folder).save(values)
        for name in ["gpu", "data.img"] {
            let old = root.appendingPathComponent(name)
            let new = folder.appendingPathComponent(name)
            if files.fileExists(atPath: old.path) {
                guard renamex_np(old.path, new.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
        }
        guard files.fileExists(atPath: folder.appendingPathComponent("data.img").path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try files.moveItem(at: stage, to: directory)
        try files.removeItem(at: root.appendingPathComponent("vm.lock"))
    }

    /// The first free name for a new device of this model: "iPhone", then "iPhone 2", "iPhone 3"…
    func freeName(for model: DeviceModel) -> String {
        var name = model.name
        var index = 1
        while devices.contains(where: { $0.name == name }) {
            index += 1
            name = "\(model.name) \(index)"
        }
        return name
    }

    /// `location`: the folder chosen for its disk, nil for Carryseed's own.
    func create(model: DeviceModel = .first, name: String? = nil, location: URL? = nil) throws -> Device {
        try add(name: name ?? freeName(for: model), model: model, source: nil, location: location)
    }

    /// A folder a device's disk can be in: on an APFS volume that can be written. The disk is
    /// a sparse file of 64 GiB that holds a few, and a copy of a device is a clone of it; other
    /// file systems would fill the whole size or have no clones.
    static func check(location: URL) throws {
        var info = statfs()
        guard statfs(location.path, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let type = withUnsafeBytes(of: &info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let name = location.lastPathComponent
        guard type == "apfs" else {
            throw NSError(domain: "Carryseed", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "\(name) is on a volume formatted as \(type.uppercased()).",
                NSLocalizedRecoverySuggestionErrorKey: "A device's disk needs an APFS volume. Choose a folder on one, or format the volume as APFS in Disk Utility."])
        }
        guard info.f_flags & UInt32(MNT_RDONLY) == 0, access(location.path, W_OK) == 0 else {
            throw NSError(domain: "Carryseed", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Carryseed cannot write in \(name).",
                NSLocalizedRecoverySuggestionErrorKey: "Choose another folder."])
        }
    }

    func duplicate(_ source: Device) throws -> Device {
        let lock = try Device.lock(source.storage)
        defer { try? lock.close() }
        let diskLock = try Device.lockDisk(source.storage)
        defer { try? diskLock?.close() }
        return try add(name: source.name + " copy", model: source.model, source: source, location: nil)
    }

    private func add(name: String, model: DeviceModel, source: Device?, location: URL?) throws -> Device {
        let folder = directory.appendingPathComponent(UUID().uuidString)
        let stage = directory.appendingPathComponent("." + folder.lastPathComponent)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        var values = source?.values ?? ["model": model.identifier]
        values["name"] = name
        values["created"] = Date()
        // A chosen folder gets "Carryseed/<id>" in it; a copy of a device kept in one goes
        // beside it (a clone cannot cross volumes).
        var storage: URL?
        if let location {
            try Self.check(location: location)
            storage = location.appendingPathComponent("Carryseed").appendingPathComponent(folder.lastPathComponent)
        } else if let source, source.external {
            storage = source.storage.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent)
        }
        values["storage"] = storage?.path
        try Device(folder: stage, model: model).save(values)
        var done = false
        if let storage {
            try files.createDirectory(at: storage, withIntermediateDirectories: true)
        }
        defer { if !done, let storage { try? files.removeItem(at: storage) } }
        if let source, files.fileExists(atPath: source.disk.path),
           clonefile(source.disk.path, (storage ?? stage).appendingPathComponent("data.img").path, 0) != 0 {
            let reason = NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription
            throw NSError(domain: "Carryseed", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Could not clone the disk for \(source.name). \(reason)"])
        }
        try files.moveItem(at: stage, to: folder)
        done = true
        let device = Device(folder: folder, model: model, values: values)
        devices.append(device)
        return device
    }

    func rename(_ device: Device, to name: String) throws {
        var values = device.values
        values["name"] = name
        try device.save(values)
    }

    func delete(_ device: Device) throws {
        // Storage that is away stays where it is: only what Carryseed knows of the device goes.
        if device.connected {
            let lock = try Device.lock(device.storage)
            defer { try? lock.close() }
            let diskLock = try Device.lockDisk(device.storage)
            defer { try? diskLock?.close() }
            if device.external { try files.trashItem(at: device.storage, resultingItemURL: nil) }
        }
        try files.trashItem(at: device.folder, resultingItemURL: nil)
        devices.removeAll { $0 === device }
    }
}
