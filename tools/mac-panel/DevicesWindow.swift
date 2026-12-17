// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

@MainActor
protocol DevicesWindowDelegate: AnyObject {
    func openDevice(_ device: Device)
    func stopDevice(_ device: Device)
    func state(of device: Device) -> String
    func devicesChanged()
    func devicesFocused()
}

@MainActor
final class DevicesWindow: NSObject, NSWindowDelegate, NSTableViewDelegate, NSTableViewDataSource {
    private let store: DeviceStore
    private unowned let delegate: DevicesWindowDelegate
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 416),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
    private let table = NSTableView()
    private let cpu = NSStepper()
    private let memory = NSStepper()
    private let cpuText = NSTextField(labelWithString: "")
    private let memoryText = NSTextField(labelWithString: "")
    private lazy var open = button("Open", #selector(openSelected))
    private lazy var stop = button("Stop", #selector(stopSelected))
    private lazy var rename = button("Rename…", #selector(renameSelected))
    private lazy var duplicate = button("Duplicate", #selector(duplicateSelected))
    private lazy var delete = button("Delete…", #selector(deleteSelected))
    private lazy var reveal = button("Show in Finder", #selector(revealSelected))
    private var timer: Timer?

    private var selected: Device? {
        let index = table.selectedRow
        return store.devices.indices.contains(index) ? store.devices[index] : nil
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    init(store: DeviceStore, delegate: DevicesWindowDelegate) {
        self.store = store
        self.delegate = delegate
        super.init()
        window.title = "Devices"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 660, height: 280)
        window.center()
        window.setFrameAutosaveName("CarryseedDevices")

        let list = NSScrollView()
        list.hasVerticalScroller = true
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 58
        table.allowsEmptySelection = false
        let column = NSTableColumn(identifier: .init("Device"))
        column.width = window.frame.width
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(renameSelected)
        list.documentView = table
        table.autoresizingMask = [.width]

        let add = button("", #selector(create))
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Device")
        add.toolTip = "New Device"
        let actions = NSStackView(views: [add, open, stop, rename, duplicate, delete, reveal])
        for (stepper, range, step) in [(cpu, GuestVM.cpuRange, 1), (memory, GuestVM.memoryRange, 1024)] {
            stepper.minValue = Double(range.lowerBound)
            stepper.maxValue = Double(range.upperBound)
            stepper.increment = Double(step)
            stepper.target = self
            stepper.action = #selector(changeResource(_:))
            stepper.setAccessibilityLabel(stepper === cpu ? "CPUs" : "Memory in MiB")
        }
        let note = NSTextField(labelWithString: "Changes apply at the next start.")
        note.textColor = .secondaryLabelColor
        let resources = NSStackView(views: [cpuText, cpu, memoryText, memory, note])
        resources.setCustomSpacing(24, after: cpu)
        resources.setCustomSpacing(24, after: memory)
        let content = window.contentView!
        for view in [list, actions, resources] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: content.topAnchor),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            actions.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 12),
            actions.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            resources.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 16),
            resources.leadingAnchor.constraint(equalTo: actions.leadingAnchor),
            resources.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        refresh()
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        delegate.devicesFocused()
        refresh()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let row = max(0, table.selectedRow)
        table.reloadData()
        if !store.devices.isEmpty { select(min(row, store.devices.count - 1)) }
        updateControls()
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { store.devices.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let device = store.devices[row]
        let icon = NSImageView(image: NSImage(systemSymbolName: device.model.symbol,
                                                   accessibilityDescription: device.model.name)!)
        icon.symbolConfiguration = .init(pointSize: 28, weight: .regular)
        let name = NSTextField(labelWithString: device.name)
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let model = NSTextField(labelWithString: device.model.subtitle)
        model.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [name, model])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        let state = NSTextField(labelWithString: delegate.state(of: device))
        let size = try? device.disk.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize
        let usage = NSTextField(labelWithString: ByteCountFormatter.string(fromByteCount: Int64(size ?? 0),
                                                                          countStyle: .file))
        usage.alignment = .right
        usage.widthAnchor.constraint(equalToConstant: 105).isActive = true
        let stack = NSStackView(views: [icon, labels, NSView(), state, usage])
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        return stack
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateControls() }

    private func updateControls() {
        let device = selected
        let state = device.map { delegate.state(of: $0) }
        open.isEnabled = device != nil && state != "Stopping"
        stop.isEnabled = state == "Running" || state == "Starting"
        duplicate.isEnabled = state == "Stopped"
        delete.isEnabled = state == "Stopped"
        for control in [rename, reveal, cpu, memory] as [NSControl] { control.isEnabled = device != nil }
        cpu.integerValue = device?.cpu ?? GuestVM.cpuRange.lowerBound
        memory.integerValue = device?.memory ?? GuestVM.memoryRange.lowerBound
        cpuText.stringValue = device == nil ? "CPUs" : "CPUs: \(cpu.integerValue)"
        memoryText.stringValue = device == nil ? "Memory" : "Memory: \(memory.integerValue) MiB"
    }

    @objc private func changeResource(_ sender: NSStepper) {
        selected?.set(sender.integerValue, forKey: sender === cpu ? "vmCPU" : "vmMemory")
        updateControls()
    }

    @objc private func openSelected() { if let selected { delegate.openDevice(selected) } }
    @objc private func stopSelected() { if let selected { delegate.stopDevice(selected) } }
    @objc private func revealSelected() {
        if let selected { NSWorkspace.shared.activateFileViewerSelecting([selected.folder]) }
    }

    private func add(_ makeDevice: () throws -> Device) {
        do {
            let device = try makeDevice()
            delegate.devicesChanged()
            if let row = store.devices.firstIndex(where: { $0 === device }) {
                select(row)
                table.scrollRowToVisible(row)
            }
        } catch { NSApp.presentError(error) }
    }

    @objc private func create() {
        let alert = NSAlert()
        alert.messageText = "New Device"
        alert.addButton(withTitle: DeviceModel.phone.name)
        alert.addButton(withTitle: DeviceModel.duo.name)
        alert.addButton(withTitle: DeviceModel.watch.name)
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: add { try store.create(model: .phone) }
        case .alertSecondButtonReturn: add { try store.create(model: .duo) }
        case .alertThirdButtonReturn: add { try store.create(model: .watch) }
        default: break
        }
    }

    @objc private func duplicateSelected() {
        guard let selected, delegate.state(of: selected) == "Stopped" else { return }
        add { try store.duplicate(selected) }
    }

    @objc private func renameSelected() {
        guard let selected else { return }
        let alert = NSAlert()
        alert.messageText = "Rename \(selected.name)"
        let field = NSTextField(string: selected.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            try store.rename(selected, to: name)
            delegate.devicesChanged()
        } catch { NSApp.presentError(error) }
    }

    @objc private func deleteSelected() {
        guard let selected, delegate.state(of: selected) == "Stopped" else { return }
        let alert = NSAlert()
        alert.messageText = "Delete \(selected.name)?"
        alert.informativeText = "Moving this device to the Trash removes its apps, files and settings."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn, delegate.state(of: selected) == "Stopped" else { return }
        do {
            try store.delete(selected)
            delegate.stopDevice(selected)
            delegate.devicesChanged()
        } catch { NSApp.presentError(error) }
    }
}
