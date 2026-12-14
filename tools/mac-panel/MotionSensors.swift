// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import simd

// A stationary phone, held a little up from flat. The panel protocol and sensor numbers are in kernel/hostlink.h.
final class MotionSensors {
    static let headingKey = "MotionHeading"
    private let queue = DispatchQueue(label: "mac-panel.motion")
    private var timers: [UInt32: DispatchSourceTimer] = [:]
    private var orientationOn = false
    private var attitude = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var heading: Float = 0

    // Held a little up from flat, top edge raised, as a phone is in the hand: flat on its back it
    // has no portrait or landscape, and the Camera app then takes its photos as landscape.
    static let pitch: Float = 15

    init() {
        setAttitude(heading: UserDefaults.standard.integer(forKey: Self.headingKey))
    }

    func setAttitude(heading: Int, pitch: Float = MotionSensors.pitch, roll: Float = 0) {
        // Degrees. At zero, device right/top/out coincide with east/magnetic north/up.
        // As in MotionAxes.java, q rotates device vectors into the world. Clockwise
        // heading is negative about +Z, then pitch about local X and roll about local Y.
        let radians = Float.pi / 180
        let q = simd_quatf(angle: -Float(heading) * radians, axis: [0, 0, 1])
              * simd_quatf(angle: pitch * radians, axis: [1, 0, 0])
              * simd_quatf(angle: roll * radians, axis: [0, 1, 0])
        queue.async {
            self.attitude = q.normalized
            self.heading = Float(((heading % 360) + 360) % 360)
        }
    }

    func rate(sensor: UInt32, intervalUs: UInt32, send: @escaping (Data) -> Void) {
        guard (1...7).contains(sensor) else { return }
        queue.async { [self] in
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
        }
    }

    private func sample(_ sensor: UInt32) -> Data {
        let v: SIMD3<Float>
        switch sensor {
        case 1: v = attitude.inverse.act([0, 0, -1])    // gravity, g
        case 2: v = .zero                               // gyro, rad/s
        case 3: v = attitude.inverse.act([0, 25, -40])  // magnetic field, µT
        case 4:
            // iokit.cpp passes x,y,z,w through to the HID report and locationd FastPath.
            let q = attitude.vector
            var packet = inputRecord(0x4d444449, q.x.bitPattern, q.y.bitPattern,
                                     q.z.bitPattern, q.w.bitPattern)  // IDDM
            packet.append(Data(count: 28))  // rotation rate, user acceleration, reserved
            return packet
        case 6, 7: v = [heading, 5, 0]  // the coprocessor's compass: degrees from magnetic north, accuracy
        default: v = [5, 0, 0]  // face up
        }
        return inputRecord(0x4e534449, sensor, v.x.bitPattern, v.y.bitPattern, v.z.bitPattern)  // IDSN
    }
}
