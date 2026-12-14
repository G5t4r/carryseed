// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation
import Carbon.HIToolbox
import Darwin
import IOKit.hidsystem
import QuartzCore
import UniformTypeIdentifiers

// Little-endian wire values from kernel/hostlink.h.
private let frameMagic: UInt32 = 0x42464449   // IDFB
private let powerMagic: UInt32 = 0x57504449   // IDPW
private let sensorMagic: UInt32 = 0x52534449  // IDSR
private let touchMagic: UInt32 = 0x43544449   // IDTC
private let wheelMagic: UInt32 = 0x52434449   // IDCR
private let keyMagic: UInt32 = 0x594b4449     // IDKY
private let audioMagic: UInt32 = 0x55414449   // IDAU

private func port(_ name: String, default fallback: UInt16) -> UInt16 {
    guard let value = ProcessInfo.processInfo.environment[name] else { return fallback }
    guard let parsed = UInt16(value), parsed != 0 else {
        fputs("\(name) must be a TCP port from 1 to 65535\n", stderr)
        exit(2)
    }
    return parsed
}

private func connectLoopback(_ port: UInt16) -> Int32? {
    let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    guard fd >= 0 else { return nil }

    var enabled: Int32 = 1
    let optionSize = socklen_t(MemoryLayout<Int32>.size)
    guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, optionSize) == 0 else {
        close(fd)
        return nil
    }
    _ = setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &enabled, optionSize)

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard result == 0 else {
        close(fd)
        return nil
    }
    return fd
}

private func readExactly(_ fd: Int32, into bytes: UnsafeMutableRawPointer, count: Int) -> Bool {
    var offset = 0
    while offset < count {
        let received = recv(fd, bytes + offset, count - offset, 0)
        if received < 0 && errno == EINTR { continue }
        guard received > 0 else { return false }
        offset += received
    }
    return true
}

private struct Header {
    let magic: UInt32
    let first: UInt32
    let second: UInt32
    let third: UInt32

    static func read(from fd: Int32) -> Header? {
        var words: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        guard withUnsafeMutableBytes(of: &words, {
            readExactly(fd, into: $0.baseAddress!, count: $0.count)
        }) else { return nil }
        return Header(magic: UInt32(littleEndian: words.0), first: UInt32(littleEndian: words.1),
                      second: UInt32(littleEndian: words.2), third: UInt32(littleEndian: words.3))
    }
}

private func appendLE<T: FixedWidthInteger>(_ word: T, to packet: inout Data) {
    var little = word.littleEndian
    withUnsafeBytes(of: &little) { packet.append(contentsOf: $0) }
}

private func inputRecord(_ magic: UInt32, _ a: UInt32, _ b: UInt32,
                         _ c: UInt32, _ d: UInt32) -> Data {
    var packet = Data(capacity: 20)
    for word in [magic, a, b, c, d] { appendLE(word, to: &packet) }
    return packet
}

private final class PanelLink {
    struct Snapshot {
        var session: UInt64?
        var image: CGImage?
        var powered = true
        var refreshHz: UInt32 = 0
    }

    private let port: UInt16
    private let queue = DispatchQueue(label: "mac-panel.display", qos: .userInitiated)
    private let lock = NSLock()
    private var visible = false
    private var visibilityEpoch: UInt64 = 0
    private var sessionCounter: UInt64 = 0
    private var socket: Int32?
    private var snapshot = Snapshot()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(port: UInt16) {
        self.port = port
    }

    func setVisible(_ value: Bool) {
        lock.lock()
        guard visible != value else {
            lock.unlock()
            return
        }
        visible = value
        visibilityEpoch &+= 1
        let epoch = visibilityEpoch
        if !value {
            // The reader owns close(). shutdown() wakes it without risking reuse of its fd.
            if let socket { shutdown(socket, SHUT_RDWR) }
            snapshot = Snapshot()
        }
        lock.unlock()
        if value { queue.async { self.run(epoch: epoch) } }
    }

    func takeSnapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        let current = snapshot
        snapshot.image = nil
        return current
    }

    func send(_ packet: Data, session: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard snapshot.session == session, let socket else { return false }
        let complete = packet.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let sent = Darwin.send(socket, bytes.baseAddress! + offset, bytes.count - offset,
                                       MSG_DONTWAIT)
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
        if !complete {
            // Closing a stalled stream also releases any touches owned by this connection.
            shutdown(socket, SHUT_RDWR)
            snapshot = Snapshot()
        }
        return complete
    }

    private func run(epoch: UInt64) {
        lock.lock()
        let active = visible && visibilityEpoch == epoch
        lock.unlock()
        guard active else { return }

        if let fd = connectLoopback(port) {
            lock.lock()
            if visible && visibilityEpoch == epoch {
                sessionCounter &+= 1
                let session = sessionCounter
                socket = fd
                snapshot = Snapshot(session: session)
                lock.unlock()

                readPanel(fd, session: session)

                lock.lock()
                socket = nil
                snapshot = Snapshot()
            }
            lock.unlock()
            close(fd)
        }

        queue.asyncAfter(deadline: .now() + 1) { self.run(epoch: epoch) }
    }

    private func readPanel(_ fd: Int32, session: UInt64) {
        var firstFrame = true
        while let header = Header.read(from: fd) {
            switch header.magic {
            case frameMagic:
                guard let image = readImage(fd, width: Int(header.first), height: Int(header.second))
                else { return }
                lock.lock()
                if snapshot.session == session { snapshot.image = image }
                lock.unlock()
                if firstFrame {
                    fputs("Panel 127.0.0.1:\(port) received \(image.width)x\(image.height) (frame \(header.third))\n",
                          stderr)
                    firstFrame = false
                }
            case powerMagic:
                lock.lock()
                if snapshot.session == session {
                    snapshot.powered = header.first != 0
                    snapshot.refreshHz = header.second
                }
                lock.unlock()
            case sensorMagic:
                continue
            default:
                return
            }
        }
    }

    private func readImage(_ fd: Int32, width: Int, height: Int) -> CGImage? {
        guard (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 32 * 1024 * 1024 else { return nil }
        let rowBytes = width * 4
        let byteCount = rowBytes * height
        let pixels = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        guard readExactly(fd, into: pixels, count: byteCount),
              let provider = CGDataProvider(dataInfo: nil, data: pixels, size: byteCount,
                                            releaseData: { _, data, _ in
                                                UnsafeMutableRawPointer(mutating: data).deallocate()
                                            }) else {
            pixels.deallocate()
            return nil
        }
        // The panel is opaque. Skip the alpha byte while using the wire order R, G, B, A.
        let bitmap = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue))
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: rowBytes, space: colorSpace, bitmapInfo: bitmap,
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// TCP has no chunk boundaries. Assemble 10 ms of whole PCM frames per queue slot.
private final class AudioBuffer {
    let samplesPerChunk: Int
    private let channels: Int
    private let chunkFrames: Int
    private let capacity = 10
    private let startThreshold = 7
    private let slots: UnsafeMutablePointer<Int16>
    private let current: UnsafeMutablePointer<Int16>
    private let lock = NSLock()
    private var head = 0
    private var count = 0
    private var primed = false
    private var offset: Int

    init(rate: Int, channels: Int) {
        self.channels = channels
        chunkFrames = rate / 100
        offset = chunkFrames
        samplesPerChunk = chunkFrames * channels
        slots = .allocate(capacity: samplesPerChunk * capacity)
        current = .allocate(capacity: samplesPerChunk)
    }

    deinit {
        slots.deallocate()
        current.deallocate()
    }

    func enqueue(_ samples: UnsafePointer<Int16>) {
        lock.lock()
        if count == capacity {
            head = (head + 1) % capacity
            count -= 1
        }
        let tail = (head + count) % capacity
        memcpy(slots + tail * samplesPerChunk, samples, samplesPerChunk * MemoryLayout<Int16>.stride)
        count += 1
        lock.unlock()
    }

    func render(frames: Int, into buffers: UnsafeMutablePointer<AudioBufferList>) -> Bool {
        let output = UnsafeMutableAudioBufferListPointer(buffers)
        for buffer in output {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }

        var written = 0
        while written < frames {
            if offset == chunkFrames {
                guard lock.try() else { break }
                if count >= startThreshold { primed = true }
                let available = primed && count > 0
                if available {
                    memcpy(current, slots + head * samplesPerChunk,
                           samplesPerChunk * MemoryLayout<Int16>.stride)
                    head = (head + 1) % capacity
                    count -= 1
                    offset = 0
                } else {
                    primed = false
                }
                lock.unlock()
                if !available { break }
            }

            let length = min(frames - written, chunkFrames - offset)
            for channel in 0..<channels {
                guard let data = output[channel].mData?.assumingMemoryBound(to: Float.self) else {
                    continue
                }
                for index in 0..<length {
                    let sample = Int16(littleEndian: current[(offset + index) * channels + channel])
                    data[written + index] = Float(sample) / 32768
                }
            }
            written += length
            offset += length
        }
        return written == 0
    }
}

private final class AudioLink {
    private let port: UInt16
    private let queue = DispatchQueue(label: "mac-panel.audio", qos: .userInitiated)

    init(port: UInt16) {
        self.port = port
    }

    func start() {
        queue.async { self.run() }
    }

    private func run() {
        if let fd = connectLoopback(port) {
            play(fd)
            close(fd)
        }
        queue.asyncAfter(deadline: .now() + 1) { self.run() }
    }

    private func play(_ fd: Int32) {
        // The guest speaker exports signed 16-bit interleaved PCM.
        guard let header = Header.read(from: fd), header.magic == audioMagic, header.third == 16,
              (8_000...192_000).contains(header.first), (1...2).contains(header.second),
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(header.first),
                                         channels: AVAudioChannelCount(header.second)) else { return }

        let buffer = AudioBuffer(rate: Int(header.first), channels: Int(header.second))
        let engine = AVAudioEngine()
        // Says once that the output device's own render thread pulled sound, not silence:
        // from there it is the Mac's mixer and speaker.
        final class Once: @unchecked Sendable { var said = false }
        let once = Once()
        let source = AVAudioSourceNode(format: format) { silence, _, frames, output in
            let quiet = buffer.render(frames: Int(frames), into: output)
            silence.pointee = ObjCBool(quiet)
            if !quiet, !once.said, UnsafeMutableAudioBufferListPointer(output).contains(where: { b in
                guard let data = b.mData else { return false }
                let bytes = UnsafeRawBufferPointer(start: data, count: Int(b.mDataByteSize))
                return bytes.contains { $0 != 0 }
            }) {
                once.said = true
                DispatchQueue.global().async {
                    fputs("Audio output: the output device is pulling sound (\(frames) frames a cycle)\n", stderr)
                }
            }
            return noErr
        }
        engine.attach(source)
        do {
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                try engine.connectNode(source, to: engine.mainMixerNode, format: format)
            } else {
                engine.connect(source, to: engine.mainMixerNode, format: format)
            }
            #else
            engine.connect(source, to: engine.mainMixerNode, format: format)
            #endif
            try engine.start()
        } catch {
            fputs("Audio output could not start: \(error)\n", stderr)
            return
        }
        defer { engine.stop() }

        let samples = UnsafeMutablePointer<Int16>.allocate(capacity: buffer.samplesPerChunk)
        defer { samples.deallocate() }
        let count = buffer.samplesPerChunk * MemoryLayout<Int16>.stride
        var heard = false
        while readExactly(fd, into: samples, count: count) {
            buffer.enqueue(samples)
            if !heard, (0..<buffer.samplesPerChunk).contains(where: { samples[$0] != 0 }) {
                fputs("Audio 127.0.0.1:\(port) playing \(header.first) Hz, \(header.second) channels\n", stderr)
                heard = true
            }
        }
    }
}

@MainActor
// AppKit can skip responder keyUp delivery while Command is held.
private final class PanelWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyUp, event.modifierFlags.contains(.command),
           let panel = firstResponder as? PanelView {
            panel.keyUp(with: event)
            return
        }
        super.sendEvent(event)
    }
}

private final class PanelView: NSView {
    private struct Gesture {
        let session: UInt64
        let pinch: Bool
        var point: CGPoint
    }

    private let link: PanelLink
    private let screenLayer = CALayer()
    private var gesture: Gesture?
    var session: UInt64? {
        willSet { releaseKeys() }
        didSet {
            // A broken socket cannot carry the ups. Retry before accepting new input.
            if session != nil { releaseKeys() }
        }
    }
    var panelSize: CGSize = .zero
    let installStatus = NSTextField(wrappingLabelWithString: "")
    var dropIPA: ((URL) -> Bool)?

    private func droppedFile(_ sender: NSDraggingInfo) -> URL? {
        let board = sender.draggingPasteboard
        guard board.pasteboardItems?.count == 1,
              let path = board.string(forType: .fileURL), let url = URL(string: path),
              url.isFileURL, url.pathExtension.lowercased() == "ipa",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { return nil }
        return url
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFile(sender) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let file = droppedFile(sender) else { return false }
        return dropIPA?(file) == true
    }

    init(link: PanelLink) {
        self.link = link
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(screenLayer)
        screenLayer.contentsGravity = .resizeAspect
        registerForDraggedTypes([.fileURL])
        installStatus.isHidden = true
        installStatus.textColor = .white
        installStatus.backgroundColor = NSColor.black.withAlphaComponent(0.85)
        installStatus.drawsBackground = true
        installStatus.alignment = .center
        installStatus.maximumNumberOfLines = 5
        installStatus.translatesAutoresizingMaskIntoConstraints = false
        addSubview(installStatus)
        NSLayoutConstraint.activate([
            installStatus.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            installStatus.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            installStatus.topAnchor.constraint(equalTo: topAnchor, constant: 20)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenLayer.frame = bounds
        CATransaction.commit()
    }

    func display(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenLayer.contents = image
        CATransaction.commit()
    }

    // HIToolbox Events.h virtual keys to USB HID Keyboard/Keypad page (0x07).
    private static let usages: [Int: UInt32] = [
        kVK_ANSI_A: 0x04, kVK_ANSI_B: 0x05, kVK_ANSI_C: 0x06, kVK_ANSI_D: 0x07,
        kVK_ANSI_E: 0x08, kVK_ANSI_F: 0x09, kVK_ANSI_G: 0x0a, kVK_ANSI_H: 0x0b,
        kVK_ANSI_I: 0x0c, kVK_ANSI_J: 0x0d, kVK_ANSI_K: 0x0e, kVK_ANSI_L: 0x0f,
        kVK_ANSI_M: 0x10, kVK_ANSI_N: 0x11, kVK_ANSI_O: 0x12, kVK_ANSI_P: 0x13,
        kVK_ANSI_Q: 0x14, kVK_ANSI_R: 0x15, kVK_ANSI_S: 0x16, kVK_ANSI_T: 0x17,
        kVK_ANSI_U: 0x18, kVK_ANSI_V: 0x19, kVK_ANSI_W: 0x1a, kVK_ANSI_X: 0x1b,
        kVK_ANSI_Y: 0x1c, kVK_ANSI_Z: 0x1d,
        kVK_ANSI_1: 0x1e, kVK_ANSI_2: 0x1f, kVK_ANSI_3: 0x20, kVK_ANSI_4: 0x21,
        kVK_ANSI_5: 0x22, kVK_ANSI_6: 0x23, kVK_ANSI_7: 0x24, kVK_ANSI_8: 0x25,
        kVK_ANSI_9: 0x26, kVK_ANSI_0: 0x27,
        kVK_Return: 0x28, kVK_Escape: 0x29, kVK_Delete: 0x2a, kVK_Tab: 0x2b,
        kVK_Space: 0x2c, kVK_ANSI_Minus: 0x2d, kVK_ANSI_Equal: 0x2e,
        kVK_ANSI_LeftBracket: 0x2f, kVK_ANSI_RightBracket: 0x30, kVK_ANSI_Backslash: 0x31,
        kVK_ANSI_Semicolon: 0x33, kVK_ANSI_Quote: 0x34, kVK_ANSI_Grave: 0x35,
        kVK_ANSI_Comma: 0x36, kVK_ANSI_Period: 0x37, kVK_ANSI_Slash: 0x38,
        kVK_CapsLock: 0x39,
        kVK_F1: 0x3a, kVK_F2: 0x3b, kVK_F3: 0x3c, kVK_F4: 0x3d,
        kVK_F5: 0x3e, kVK_F6: 0x3f, kVK_F7: 0x40, kVK_F8: 0x41,
        kVK_F9: 0x42, kVK_F10: 0x43, kVK_F11: 0x44, kVK_F12: 0x45,
        kVK_Home: 0x4a, kVK_PageUp: 0x4b, kVK_ForwardDelete: 0x4c,
        kVK_End: 0x4d, kVK_PageDown: 0x4e, kVK_RightArrow: 0x4f,
        kVK_LeftArrow: 0x50, kVK_DownArrow: 0x51, kVK_UpArrow: 0x52,
        kVK_Control: 0xe0, kVK_Shift: 0xe1, kVK_Option: 0xe2, kVK_Command: 0xe3,
        kVK_RightControl: 0xe4, kVK_RightShift: 0xe5, kVK_RightOption: 0xe6,
        kVK_RightCommand: 0xe7
    ]

    // Device-independent flags merge the two sides of each modifier.
    private static let modifierMasks: [Int: Int32] = [
        kVK_Control: NX_DEVICELCTLKEYMASK, kVK_RightControl: NX_DEVICERCTLKEYMASK,
        kVK_Shift: NX_DEVICELSHIFTKEYMASK, kVK_RightShift: NX_DEVICERSHIFTKEYMASK,
        kVK_Option: NX_DEVICELALTKEYMASK, kVK_RightOption: NX_DEVICERALTKEYMASK,
        kVK_Command: NX_DEVICELCMDKEYMASK, kVK_RightCommand: NX_DEVICERCMDKEYMASK
    ]
    private var heldKeys = Set<Int>()
    private var pendingCommands = Set<Int>()

    override var acceptsFirstResponder: Bool { true }

    private func setKey(_ code: Int, down: Bool) {
        guard let session, let usage = Self.usages[code], heldKeys.contains(code) != down else { return }
        if link.send(inputRecord(keyMagic, 7, usage, down ? 1 : 0, 0), session: session) {
            if down { heldKeys.insert(code) } else { heldKeys.remove(code) }
        }
    }

    func releaseKeys() {
        pendingCommands.removeAll()
        for code in heldKeys { setKey(code, down: false) }
    }

    private func isMenuShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        return flags == .command && [kVK_ANSI_H, kVK_ANSI_L, kVK_UpArrow, kVK_DownArrow,
                                     kVK_ANSI_Comma, kVK_ANSI_I, kVK_ANSI_Q].contains(Int(event.keyCode))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), !isMenuShortcut(event),
              Self.usages[Int(event.keyCode)] != nil else { return false }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard !event.isARepeat, !isMenuShortcut(event) else { return }
        if event.modifierFlags.contains(.command) {
            for code in [kVK_Command, kVK_RightCommand] {
                if modifierDown(code, event) { setKey(code, down: true) }
            }
            pendingCommands.removeAll()
        }
        setKey(Int(event.keyCode), down: true)
    }

    override func keyUp(with event: NSEvent) {
        setKey(Int(event.keyCode), down: false)
    }

    func consumeMenuCommand() {
        pendingCommands.removeAll()
    }

    private func modifierDown(_ code: Int, _ event: NSEvent) -> Bool {
        guard let mask = Self.modifierMasks[code] else { return false }
        return event.modifierFlags.rawValue & UInt(mask) != 0
    }

    override func flagsChanged(with event: NSEvent) {
        let code = Int(event.keyCode)
        if code == kVK_CapsLock {
            // macOS reports each toggle, while the guest expects a complete press.
            setKey(code, down: true)
            setKey(code, down: false)
            return
        }
        guard session != nil, Self.modifierMasks[code] != nil else { return }
        let down = modifierDown(code, event)
        if code == kVK_Command || code == kVK_RightCommand {
            // Defer Command until a guest key follows so menu actions stay local.
            if down {
                pendingCommands.insert(code)
                return
            }
            // A standalone Command tap was consumed by neither a menu nor a guest chord.
            if pendingCommands.remove(code) != nil { setKey(code, down: true) }
        }
        setKey(code, down: down)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Device > Two-Finger Drag: every drag is a pinch, as one that starts with Option held.
    var pinchDrags = false

    override func mouseDown(with event: NSEvent) {
        guard let session, let point = position(event, clamp: false) else { return }
        // Option as the event has it, or as this window's own key events left it.
        let pinch = pinchDrags || event.modifierFlags.contains(.option)
            || heldKeys.contains(kVK_Option) || heldKeys.contains(kVK_RightOption)
        let gesture = Gesture(session: session, pinch: pinch, point: point)
        if sendTouch(gesture, phase: 0) { self.gesture = gesture }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var gesture, let point = position(event, clamp: true) else { return }
        gesture.point = point
        self.gesture = sendTouch(gesture, phase: 1) ? gesture : nil
    }

    override func mouseUp(with event: NSEvent) {
        guard var gesture else { return }
        self.gesture = nil
        gesture.point = position(event, clamp: true) ?? gesture.point
        _ = sendTouch(gesture, phase: 2)
    }

    func cancelTouch() {
        guard let gesture else { return }
        self.gesture = nil
        _ = sendTouch(gesture, phase: 3)
    }

    // Home on a phone without a Home button: a quarter-second swipe up from the bottom edge,
    // as docker/web-panel.py's "Home Swipe". Not while the mouse holds a touch of its own.
    func homeSwipe() {
        guard gesture == nil, let session else { return }
        let steps = 15
        var gesture = Gesture(session: session, pinch: false, point: CGPoint(x: 0.5, y: 0.99))
        guard sendTouch(gesture, phase: 0) else { return }
        for step in 1...steps {
            let y = 0.99 - 0.59 * CGFloat(step) / CGFloat(steps)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250 * step / steps)) {
                guard self.session == session else { return }
                gesture.point.y = y
                _ = self.sendTouch(gesture, phase: step == steps ? 2 : 1)
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let session else { return }
        _ = link.send(inputRecord(wheelMagic, Float(event.scrollingDeltaY).bitPattern,
                                  Float(event.scrollingDeltaX).bitPattern, 0, 0), session: session)
    }

    private func position(_ event: NSEvent, clamp: Bool) -> CGPoint? {
        guard panelSize.width > 0, panelSize.height > 0 else { return nil }
        let rect = AVMakeRect(aspectRatio: panelSize, insideRect: bounds)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        if !clamp && !rect.contains(point) { return nil }
        return CGPoint(x: min(1, max(0, (point.x - rect.minX) / rect.width)),
                       y: min(1, max(0, (rect.maxY - point.y) / rect.height)))
    }

    private func sendTouch(_ gesture: Gesture, phase: UInt32) -> Bool {
        // No 'IDTM' before a touch: ikernel reads that time against its own CLOCK_MONOTONIC
        // (mach_time_of(), kernel/iokit.cpp), which is the Linux VM's, not this Mac's. Without
        // one a touch happened when it arrived, and each is sent as its event comes.
        var packet = Data(capacity: gesture.pinch ? 40 : 20)
        func appendContact(_ finger: UInt32, x: CGFloat, y: CGFloat) {
            packet.append(inputRecord(touchMagic, finger, phase, Float(x).bitPattern, Float(y).bitPattern))
        }
        appendContact(1, x: gesture.point.x, y: gesture.point.y)
        if gesture.pinch {
            appendContact(2, x: 1 - gesture.point.x, y: 1 - gesture.point.y)
        }
        return link.send(packet, session: gesture.session)
    }
}

private var webPanelURL: URL? {
    guard let port = UInt16(ProcessInfo.processInfo.environment["IDROID_WEB_PORT"] ?? "8080"),
          port != 0 else { return nil }
    return URL(string: "http://127.0.0.1:\(port)")
}

// The project's pages, in Settings and the Help menu.
private let projectLinks: [(String, String)] = [
    ("Website", "https://carryseed.com/"),
    ("Report an Issue", "https://github.com/everettjf/carryseed/issues"),
    ("Telegram", "https://t.me/carryseed"),
    ("Discord", "https://discord.gg/qBrwsf8aF3"),
    ("iDroid (upstream)", "https://github.com/tiann/iDroid"),
]

private extension NSBox {
    static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }
}

@MainActor
private final class BatterySettings: NSObject {
    private struct Reading: Decodable {
        let percent: Int
        let charging: Bool
        let connected: Bool
    }

    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 215),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let level = NSTextField(labelWithString: "—")
    private let charging = NSButton(checkboxWithTitle: "Charging", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private var busy = false

    override init() {
        super.init()
        window.title = "Carryseed Settings"
        window.isReleasedWhenClosed = false
        slider.isContinuous = false
        slider.target = self
        slider.action = #selector(changeLevel)
        charging.target = self
        charging.action = #selector(changeCharging)
        level.alignment = .right
        level.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        level.widthAnchor.constraint(equalToConstant: 48).isActive = true
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let row = NSStackView(views: [NSTextField(labelWithString: "Battery"), slider, level])
        row.alignment = .centerY
        let links = NSStackView(views: projectLinks.map { title, url in
            let b = NSButton(title: title, target: self, action: #selector(openLink(_:)))
            b.isBordered = false
            b.attributedTitle = NSAttributedString(string: title, attributes: [
                .foregroundColor: NSColor.linkColor,
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            ])
            b.toolTip = url
            return b
        })
        links.spacing = 8
        let about = NSTextField(labelWithString: "Carryseed is based on iDroid. Thanks to its authors.")
        about.textColor = .secondaryLabelColor
        about.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let stack = NSStackView(views: [row, charging, status, NSBox.separator(), about, links])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            row.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        window.center()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        request()
    }

    @objc private func openLink(_ sender: NSButton) {
        if let url = URL(string: sender.toolTip ?? "") { NSWorkspace.shared.open(url) }
    }

    @objc private func changeLevel() {
        let percent = Int(slider.doubleValue.rounded())
        level.stringValue = "\(percent)%"
        request(["percent": percent])
    }

    @objc private func changeCharging() {
        request(["charging": charging.state == .on])
    }

    private func request(_ changes: [String: Any]? = nil) {
        guard !busy else { return }
        slider.isEnabled = false
        charging.isEnabled = false
        guard let base = webPanelURL else {
            status.stringValue = "Battery control needs a valid web panel port (IDROID_WEB_PORT)."
            return
        }
        let host = base.absoluteString
        var request = URLRequest(url: base.appendingPathComponent("api/battery"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        if let changes {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: changes)
        }
        busy = true
        status.stringValue = changes == nil ? "Connecting to \(host)…" : "Saving…"
        Task {
            defer { busy = false }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let reading = try? JSONDecoder().decode(Reading.self, from: data) else {
                    status.stringValue = "Web panel at \(host) could not process the battery request."
                    return
                }
                slider.integerValue = reading.percent
                level.stringValue = "\(reading.percent)%"
                charging.state = reading.charging ? .on : .off
                slider.isEnabled = true
                charging.isEnabled = true
                status.stringValue = reading.connected ? "Connected to \(host)"
                    : "Connected to \(host) — waiting for the guest battery link."
            } catch {
                status.stringValue = "Web panel not reachable. Battery control needs the container’s web panel at \(host)."
            }
        }
    }
}

// Tells the container the Mac's time zone (POST /api/timezone), so iOS's clock is the Mac's:
// at launch, again when the Mac's zone changes, and every 10 s until the web panel answers
// (the container may start after the app). The container keeps it for the next boot.
@MainActor
private final class TimeZoneSync {
    private var sent: String?
    private var retry: Timer?

    func start() {
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.send() }
        }
        send()
    }

    private func send() {
        retry?.invalidate()
        retry = nil
        NSTimeZone.resetSystemTimeZone()
        let zone = TimeZone.current.identifier
        guard zone != sent, let base = webPanelURL else { return }
        var request = URLRequest(url: base.appendingPathComponent("api/timezone"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["zone": zone])
        Task {
            let status = (try? await URLSession.shared.data(for: request))
                .flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
            if status == 200 {
                sent = zone
            } else if status == 400 {
                FileHandle.standardError.write(Data("time zone \(zone): not in iOS's zone data\n".utf8))
                sent = zone
            } else {
                retry = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { _ in
                    MainActor.assumeIsolated { self.send() }
                }
            }
        }
    }
}

@MainActor
private final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let timeZone = TimeZoneSync()
    private let panel: PanelLink
    private let audio: AudioLink
    private let view: PanelView
    private let window: NSWindow
    private var timer: Timer?
    private var refreshHz: UInt32 = 0
    private var latestImage: CGImage?
    private var visible = false
    private var wasDark = false
    private var presented = 0
    private var fps = 0
    private var fpsStart = ProcessInfo.processInfo.systemUptime
    private var buttonsDown: [Int: UInt64] = [:]
    private var installing = false
    private var hideStatus: Task<Void, Never>?
    private lazy var settings = BatterySettings()
    private var pinchItem: NSMenuItem?
    private var pinchMenuItem: NSMenuItem?
    private let keepConnected = ["CARRYSEED_KEEP_CONNECTED", "PIPSILL_KEEP_CONNECTED"]  // the latter: the name before 0.2
        .contains { ProcessInfo.processInfo.environment[$0] == "1" }

    init(panelPort: UInt16, audioPort: UInt16) {
        let panel = PanelLink(port: panelPort)
        self.panel = panel
        audio = AudioLink(port: audioPort)
        view = PanelView(link: panel)
        let initialSize = CGSize(width: 320, height: 320 * 2532.0 / 1170)
        window = PanelWindow(contentRect: CGRect(origin: .zero, size: initialSize),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        view.dropIPA = { [weak self] file in
            guard let self, !self.installing else { return false }
            self.install(file)
            return true
        }
        window.contentView = view
        window.delegate = self
        window.title = "Carryseed — Connecting"
        installTitlebarMenu()
        resizeWindow(to: initialSize, firstFrame: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        updateVisibility()
        scheduleDisplay(hz: 0)
        audio.start()
        timeZone.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { updateVisibility() }
    func windowDidDeminiaturize(_ notification: Notification) { updateVisibility() }
    func windowDidBecomeKey(_ notification: Notification) { window.makeFirstResponder(view) }
    func windowDidResignKey(_ notification: Notification) {
        view.releaseKeys()
        view.cancelTouch()
    }

    func applicationWillTerminate(_ notification: Notification) { view.releaseKeys() }

    func windowWillClose(_ notification: Notification) {
        view.cancelTouch()
        view.releaseKeys()
        panel.setVisible(false)
        timer?.invalidate()
    }

    private func updateVisibility() {
        // CARRYSEED_KEEP_CONNECTED=1: stay on the panel link while covered by other windows too
        // (for a screen recorder, or a tool that drives the window in the background).
        let value = window.isVisible && !window.isMiniaturized
            && (keepConnected || window.occlusionState.contains(.visible))
        guard value != visible else { return }
        if !value {
            view.releaseKeys()
            view.cancelTouch()
        }
        visible = value
        panel.setVisible(value)
        present()
    }

    private func scheduleDisplay(hz: UInt32) {
        refreshHz = hz
        timer?.invalidate()
        let rate = hz == 0 ? 60 : min(hz, 240)
        let timer = Timer(timeInterval: 1 / Double(rate), target: self,
                          selector: #selector(present), userInfo: nil, repeats: true)
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func present() {
        let snapshot = panel.takeSnapshot()
        let now = ProcessInfo.processInfo.systemUptime
        if view.session != snapshot.session {
            view.cancelTouch()
            view.session = snapshot.session
            latestImage = nil
            presented = 0
            fps = 0
            fpsStart = now
            view.display(nil)
        }

        if let image = snapshot.image {
            let size = CGSize(width: image.width, height: image.height)
            if size != view.panelSize {
                let firstFrame = view.panelSize == .zero
                view.panelSize = size
                resizeWindow(to: size, firstFrame: firstFrame)
            }
            latestImage = image
        }

        if !snapshot.powered && !wasDark {
            view.display(nil)
        } else if snapshot.powered, let latestImage, snapshot.image != nil || wasDark {
            view.display(latestImage)
            presented += 1
        }
        wasDark = !snapshot.powered

        if now - fpsStart >= 1 {
            fps = Int((Double(presented) / (now - fpsStart)).rounded())
            presented = 0
            fpsStart = now
        }
        let title: String
        if !visible {
            title = "Carryseed — Paused"
        } else if snapshot.session == nil {
            title = "Carryseed — Connecting"
        } else if let image = latestImage {
            title = "Carryseed — \(image.width)×\(image.height) — \(fps) fps"
        } else {
            title = "Carryseed — Waiting for frame"
        }
        if title != window.title { window.title = title }
        if snapshot.refreshHz != refreshHz { scheduleDisplay(hz: snapshot.refreshHz) }
    }

    private func resizeWindow(to size: CGSize, firstFrame: Bool) {
        let screen = window.screen ?? NSScreen.main
        let visibleSize = screen?.visibleFrame.size ?? CGSize(width: 800, height: 800)
        let chrome = window.frameRect(forContentRect: .zero).height
        let available = CGSize(width: visibleSize.width * 0.9, height: visibleSize.height * 0.9 - chrome)
        let previous = view.bounds.size
        let limits = firstFrame ? available : CGSize(width: min(previous.width, available.width),
                                                       height: min(previous.height, available.height))
        let scale = min(1, limits.width / size.width, limits.height / size.height)
        window.contentAspectRatio = size
        window.setContentSize(CGSize(width: size.width * scale, height: size.height * scale))
        if firstFrame { window.center() }
    }

    private struct InstallJob: Decodable {
        let entry: String
        let app: String
    }

    private struct Receipt: Decodable {
        let state: String
        let detail: String?
        let done: Bool?
    }

    @objc private func chooseApp() {
        view.consumeMenuCommand()
        guard !installing else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: "ipa")!]
        picker.message = "Choose an unencrypted .ipa to install in iOS"
        // Its own window: a sheet on the narrow phone-shaped window would not fit.
        picker.begin { [weak self] response in
            if response == .OK, let file = picker.url, file.pathExtension.lowercased() == "ipa" {
                self?.install(file)
            }
        }
    }

    // Finder's Open With, a double-click once the .ipa type is ours, or `open -a Carryseed X.ipa`.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let file = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "ipa" }) {
            install(file)
        }
    }

    private func showInstall(_ message: String) {
        guard view.installStatus.isHidden || view.installStatus.stringValue != message else { return }
        fputs("Install: \(message)\n", stderr)
        view.installStatus.stringValue = message
        view.installStatus.isHidden = false
    }

    private func install(_ file: URL) {
        guard !installing else { return }
        installing = true
        hideStatus?.cancel()
        Task {
            defer {
                installing = false
                hideStatus = Task {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    if !Task.isCancelled { view.installStatus.isHidden = true }
                }
            }
            guard let base = webPanelURL else {
                showInstall("Set IDROID_WEB_PORT to a valid port.")
                return
            }
            let url = base.appendingPathComponent("api/install")
            var request = URLRequest(url: url, timeoutInterval: 300)
            request.httpMethod = "POST"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            showInstall("Uploading \(file.lastPathComponent)…")
            do {
                let decoder = JSONDecoder()
                let (data, response) = try await URLSession.shared.upload(for: request, fromFile: file)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    let problem = try? decoder.decode([String: String].self, from: data)
                    showInstall(problem?["error"] ?? "Upload rejected by \(base.absoluteString)")
                    return
                }
                let job = try decoder.decode(InstallJob.self, from: data)
                let poll = URLRequest(url: url.appendingPathComponent(job.entry),
                                      cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
                let deadline = ProcessInfo.processInfo.systemUptime + 60
                repeat {
                    let (data, response) = try await URLSession.shared.data(for: poll)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        showInstall("Cannot read installation status for \(job.app)")
                        return
                    }
                    let result = try decoder.decode(Receipt.self, from: data)
                    let detail = result.detail ?? ""
                    showInstall("\(job.app): \(result.state)" + (detail.isEmpty ? "" : " — " + detail))
                    if result.done == true { return }
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } while ProcessInfo.processInfo.systemUptime < deadline
                showInstall("Timed out waiting for \(job.app) (\(job.entry))")
            } catch {
                showInstall("Web panel \(base.absoluteString): \(error.localizedDescription)")
            }
        }
    }

    @objc private func showSettings() {
        view.consumeMenuCommand()
        settings.show()
    }

    private func installMenus() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        bar.addItem(appItem)
        let appMenu = NSMenu(title: "Carryseed")
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings),
                        keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Carryseed", action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")

        let deviceItem = NSMenuItem()
        bar.addItem(deviceItem)
        let deviceMenu = NSMenu(title: "Device")
        deviceItem.submenu = deviceMenu
        deviceMenu.addItem(withTitle: "Install App…", action: #selector(chooseApp),
                           keyEquivalent: "i").target = self
        deviceMenu.addItem(.separator())
        for (title, shortcut, usage) in [
            ("Home", "h", 0x40), ("Power / Lock", "l", 0x30),
            ("Volume Up", String(UnicodeScalar(NSUpArrowFunctionKey)!), 0xe9),
            ("Volume Down", String(UnicodeScalar(NSDownArrowFunctionKey)!), 0xea)
        ] {
            let item = deviceMenu.addItem(withTitle: title, action: #selector(pressButton(_:)),
                                          keyEquivalent: shortcut)
            item.keyEquivalentModifierMask = .command
            item.target = self
            item.tag = usage
        }
        deviceMenu.addItem(.separator())
        let pinch = deviceMenu.addItem(withTitle: "Two-Finger Drag", action: #selector(togglePinchDrags(_:)),
                                       keyEquivalent: "")
        pinch.target = self
        pinchItem = pinch

        let helpItem = NSMenuItem()
        bar.addItem(helpItem)
        let helpMenu = NSMenu(title: "Help")
        helpItem.submenu = helpMenu
        for (title, url) in projectLinks {
            let item = helpMenu.addItem(withTitle: title == "Website" ? "Carryseed Website" : title,
                                        action: #selector(openLink(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
        }
        NSApp.helpMenu = helpMenu
        NSApp.mainMenu = bar
    }

    // One menu button in the title bar, for a mouse: the device's buttons and the panel's
    // switches, the same actions as the Device menu. It never takes the keyboard, which
    // goes on to the guest.
    private func installTitlebarMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "", action: nil, keyEquivalent: ""))  // a pull-down's title slot
        func add(_ title: String, _ symbol: String, _ action: Selector, tag: Int = 0) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }
        _ = add("Home", "house", #selector(pressButton(_:)), tag: 0x40)
        _ = add("Power / Lock", "lock", #selector(pressButton(_:)), tag: 0x30)
        _ = add("Volume Up", "speaker.plus", #selector(pressButton(_:)), tag: 0xe9)
        _ = add("Volume Down", "speaker.minus", #selector(pressButton(_:)), tag: 0xea)
        menu.addItem(.separator())
        pinchMenuItem = add("Two-Finger Drag", "arrow.up.left.and.arrow.down.right", #selector(togglePinchDrags(_:)))
        _ = add("Install App…", "square.and.arrow.down", #selector(chooseApp))
        _ = add("Settings…", "gearshape", #selector(showSettings))

        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.menu = menu
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.refusesFirstResponder = true
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        let title = menu.items[0]
        title.image = NSImage(systemSymbolName: "iphone.gen3", accessibilityDescription: "Device")
        title.title = ""
        button.toolTip = "Device: Home, Power, Volume, Install App, Settings"
        button.setAccessibilityLabel("Device")
        // Centre the button in the title bar: an accessory view as tall as the bar, with the
        // button in its middle, and a margin from the window's corner.
        button.sizeToFit()
        let barHeight = max(window.frame.height - window.contentLayoutRect.height, 28)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: button.frame.width + 20,
                                          height: barHeight))
        holder.addSubview(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            button.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -12),
        ])
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = holder
        window.addTitlebarAccessoryViewController(accessory)
    }

    @objc private func togglePinchDrags(_ sender: Any) {
        view.pinchDrags.toggle()
        let state: NSControl.StateValue = view.pinchDrags ? .on : .off
        pinchItem?.state = state
        pinchMenuItem?.state = state
    }

    @objc private func openLink(_ sender: NSMenuItem) {
        if let url = URL(string: sender.representedObject as? String ?? "") { NSWorkspace.shared.open(url) }
    }

    @objc private func pressButton(_ sender: Any) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? 0
        view.consumeMenuCommand()
        if tag == 0x40 {
            view.homeSwipe()
            return
        }
        guard let session = view.session, buttonsDown[tag] != session else { return }
        let usage = UInt32(tag)
        guard panel.send(inputRecord(keyMagic, 0x0c, usage, 1, 0), session: session) else { return }
        buttonsDown[tag] = session
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) {
            guard self.buttonsDown[tag] == session else { return }
            self.buttonsDown[tag] = nil
            _ = self.panel.send(inputRecord(keyMagic, 0x0c, usage, 0, 0), session: session)
        }
    }
}

@MainActor
private func runApplication() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = Application(panelPort: port("IDROID_PANEL_PORT", default: 27042),
                               audioPort: port("IDROID_AUDIO_PORT", default: 27043))
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

MainActor.assumeIsolated { runApplication() }
