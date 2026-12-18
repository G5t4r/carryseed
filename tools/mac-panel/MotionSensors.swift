// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import simd

// A phone held a little up from flat, still unless it is tilted or shaken (`carryseed tilt`,
// `shake`). The panel protocol and sensor numbers are in kernel/hostlink.h.
final class MotionSensors {
    static let headingKey = "MotionHeading"
    private let queue = DispatchQueue(label: "mac-panel.motion")
    private var timers: [UInt32: DispatchSourceTimer] = [:]
    private var orientationOn = false
    private var attitude = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var heading: Float = 0
    // Quarter turns from portrait: 1 turned left (its top to the left, UIDeviceOrientation
    // landscape left), -1 turned right. `turned` once it has been away from portrait.
    private var turn = 0
    private var turned = false
    private var orientationSend: ((Data) -> Void)?
    // An iPhone Duo's hinge, in degrees: 0 shut, 180 flat. nil on a device without one.
    private var hinge: Float?

    // Held a little up from flat, top edge raised, as a phone is in the hand: flat on its back it
    // has no portrait or landscape, and the Camera app then takes its photos as landscape.
    static let pitch: Float = 15

    init(heading: Int) {
        setAttitude(heading: heading)
    }

    // How it is held, degrees, until tilted otherwise: pitch about the axis to its right (0
    // flat on its back, 90 upright), roll about the axis to its top (positive: its right
    // edge down).
    private var pitch = MotionSensors.pitch
    private var roll: Float = 0
    private var headingDegrees = 0
    // A shake: until when, and when it began.
    private var shakeStart: DispatchTime?
    static let shakeSeconds = 0.7

    func setAttitude(heading: Int) {
        queue.async { [self] in
            headingDegrees = heading
            hold()
        }
    }

    /// Tilts the phone (nil: as it is); it stays so until tilted again.
    func setTilt(pitch: Float?, roll: Float?) {
        queue.async { [self] in
            if let pitch { self.pitch = pitch }
            if let roll { self.roll = roll }
            hold()
        }
    }

    /// Shakes the phone from side to side for a moment: acceleration on top of gravity, in the
    /// accelerometer's samples and device motion's, for as long as iOS takes them.
    func shake() {
        queue.async { [self] in shakeStart = .now() }
    }

    // What shaking adds now, g, on the device's axes.
    private var userAcceleration: SIMD3<Float> {
        guard let start = shakeStart else { return .zero }
        let t = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
        guard t < Self.shakeSeconds else {
            shakeStart = nil
            return .zero
        }
        return [Float(2.5 * sin(2 * Double.pi * 5 * t)), 0, 0]
    }

    // On the queue.
    private func hold() {
        let heading = headingDegrees
        // Degrees. At zero, device right/top/out coincide with east/magnetic north/up.
        // As in MotionAxes.java, q rotates device vectors into the world. Clockwise
        // heading is negative about +Z, then pitch about local X and roll about local Y.
        let radians = Float.pi / 180
        let q = simd_quatf(angle: -Float(heading) * radians, axis: [0, 0, 1])
              * simd_quatf(angle: pitch * radians, axis: [1, 0, 0])
              * simd_quatf(angle: roll * radians, axis: [0, 1, 0])
        self.held = q.normalized
        self.attitude = self.turned(self.held)
        self.heading = Float(((heading % 360) + 360) % 360)
    }

    private var held = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

    // The phone as held, then turned about the axis out of its screen.
    private func turned(_ q: simd_quatf) -> simd_quatf {
        (q * simd_quatf(angle: Float(turn) * .pi / 2, axis: [0, 0, 1])).normalized
    }

    // Turns the phone: its orientation goes to iOS at once when iOS listens for it.
    func setTurn(_ quarterTurns: Int) {
        queue.async { [self] in
            turn = quarterTurns
            if quarterTurns != 0 { turned = true }
            attitude = turned(held)
            // Orientation is an event, not a stream: iOS gives it no rate, so it goes on any
            // link that has asked for a sensor.
            orientationSend?(sample(5))
        }
    }

    // Moves the hinge (or says where it is, on a device that has one). Like the orientation it
    // is an event: it goes at once on a link that has asked for a sensor, and again each time
    // one is asked for, as iOS's readers of it come up one after another.
    func setHinge(_ degrees: Float) {
        queue.async { [self] in
            hinge = min(max(degrees, 0), 180)
            orientationSend?(sample(8))
        }
    }

    // UIDeviceOrientation: 1 portrait, 3 landscape left, 4 landscape right, 5 face up. Held
    // a little up from flat, the phone says face up until it is first turned; then portrait,
    // so that turning it back turns the apps back.
    private var orientation: Float {
        switch turn {
        case 1: return 3
        case -1: return 4
        default: return turned ? 1 : 5
        }
    }

    func rate(sensor: UInt32, intervalUs: UInt32, send: @escaping (Data) -> Void) {
        guard (1...7).contains(sensor) else { return }
        queue.async { [self] in
            orientationSend = send
            if hinge != nil { send(sample(8)) }
            if sensor == 5 {
                let enabled = intervalUs != 0
                if enabled && !self.orientationOn { send(self.sample(sensor)) }
                self.orientationOn = enabled
                return
            }
            self.timers.removeValue(forKey: sensor)?.cancel()
            guard intervalUs != 0 else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            let period = max(10_000, Int(intervalUs))  // at most 100 Hz
            timer.schedule(deadline: .now(), repeating: .microseconds(period))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                send(self.sample(sensor))
            }
            self.timers[sensor] = timer
            timer.resume()
        }
    }

    func off() {
        queue.sync {
            for timer in timers.values { timer.cancel() }
            timers.removeAll()
            orientationOn = false
            orientationSend = nil
        }
    }

    private func sample(_ sensor: UInt32) -> Data {
        let v: SIMD3<Float>
        switch sensor {
        case 1: v = attitude.inverse.act([0, 0, -1]) + userAcceleration  // gravity and shaking, g
        case 2: v = .zero                               // gyro, rad/s
        case 3: v = attitude.inverse.act([0, 25, -40])  // magnetic field, µT
        case 4:
            // iokit.cpp passes x,y,z,w through to the HID report and locationd FastPath.
            let q = attitude.vector
            var packet = inputRecord(0x4d444449, q.x.bitPattern, q.y.bitPattern,
                                     q.z.bitPattern, q.w.bitPattern)  // IDDM
            packet.append(Data(count: 12))  // rotation rate
            let shaking = userAcceleration
            for f in [shaking.x, shaking.y, shaking.z] {
                withUnsafeBytes(of: f.bitPattern.littleEndian) { packet.append(contentsOf: $0) }
            }
            packet.append(Data(count: 4))  // reserved
            return packet
        case 5: v = [orientation, 0, 0]
        case 6, 7: v = [heading, 5, 0]  // the coprocessor's compass: degrees from magnetic north, accuracy
        case 8: v = [hinge ?? 0, 0, 0]  // the hinge's angle, degrees
        default: v = .zero
        }
        return inputRecord(0x4e534449, sensor, v.x.bitPattern, v.y.bitPattern, v.z.bitPattern)  // IDSN
    }
}
