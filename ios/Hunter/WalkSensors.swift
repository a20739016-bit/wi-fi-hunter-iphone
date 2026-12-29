#if canImport(CoreMotion)
import Foundation
import CoreMotion

/// A compass shared by both walkers. All session state lives on main.
final class WalkSensors {
    private let manager = CMMotionManager()
    private let maxSideTilt = sin(35.0 * Double.pi / 180.0)
    private let backTiltTolerance = sin(15.0 * Double.pi / 180.0)
    private let minAlignment = cos(25.0 * Double.pi / 180.0)
    private var generation: UInt64 = 0
    private var lastTime = 0.0
    private var receiver: ((Double, Double, Bool, Double) -> Void)?

    @discardableResult
    func start(_ onSample: @escaping (Double, Double, Bool, Double) -> Void) -> Bool {
        if !Thread.isMainThread {
            return DispatchQueue.main.sync { self.start(onSample) }
        }
        stop()
        guard manager.isDeviceMotionAvailable, manager.isMagnetometerAvailable,
              CMMotionManager.availableAttitudeReferenceFrames().contains(.xMagneticNorthZVertical) else {
            return false
        }
        let session = generation
        lastTime = ProcessInfo.processInfo.systemUptime
        receiver = onSample
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(using: .xMagneticNorthZVertical, to: .main) { [weak self] motion, error in
            guard let self, self.generation == session else { return }
            guard error == nil, let motion else {
                let notify = self.receiver
                self.stop()
                notify?(0, 0, false, ProcessInfo.processInfo.systemUptime)
                return
            }
            self.sample(motion)
        }
        return true
    }

    private func sample(_ motion: CMDeviceMotion) {
        let t = motion.timestamp
        let age = ProcessInfo.processInfo.systemUptime - t
        guard t > lastTime, (-0.05...0.4).contains(age) else { return }

        // Core Motion maps reference (north, west, up) to device coordinates.
        // Its rows are the device axes in that frame. Horizontal forward is
        // up × device-right = upZ * (+Y) + upY * (-Z). This turns continuously
        // from the top edge when flat to the rear camera when upright.
        let m = motion.attitude.rotationMatrix
        let north = m.m33 * m.m21 - m.m23 * m.m31
        let east = m.m23 * m.m32 - m.m33 * m.m22
        let heading = atan2(east, north) * 180.0 / Double.pi
        let a = motion.userAcceleration
        let magnitude = hypot(hypot(a.x, a.y), a.z) * 9.80665
        let pose = abs(m.m13) <= maxSideTilt && m.m23 >= -backTiltTolerance &&
            m.m33 >= -backTiltTolerance && hypot(east, north) > 0.8
        let valid = pose && heading.isFinite && magnitude.isFinite &&
            manager.attitudeReferenceFrame == .xMagneticNorthZVertical &&
            fieldReliable(motion.magneticField, m)
        lastTime = t
        let degrees = heading < 0 ? heading + 360.0 : heading
        receiver?(valid ? degrees : 0, magnitude.isFinite ? magnitude : 0, valid, t)
    }

    private func fieldReliable(_ reading: CMCalibratedMagneticField, _ m: CMRotationMatrix) -> Bool {
        guard reading.accuracy == .medium || reading.accuracy == .high else { return false }
        let b = reading.field
        // Reject extreme local fields (µT) and a weak or inconsistent horizontal
        // component. These are quality gates, not guarantees of compass accuracy.
        let strength = hypot(hypot(b.x, b.y), b.z)
        guard (15.0...90.0).contains(strength) else { return false }
        let n = b.x * m.m11 + b.y * m.m21 + b.z * m.m31
        let w = b.x * m.m12 + b.y * m.m22 + b.z * m.m32
        let horizontal = hypot(n, w)
        return horizontal >= 5.0 && n >= minAlignment * horizontal
    }

    func stop() {
        if !Thread.isMainThread {
            DispatchQueue.main.sync { self.stop() }
            return
        }
        generation &+= 1
        receiver = nil
        manager.stopDeviceMotionUpdates()
    }

    deinit { manager.stopDeviceMotionUpdates() }
}
#endif
