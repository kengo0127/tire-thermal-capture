import CoreMotion
import Foundation

/// カメラ（iPhone 背面）の傾き。FLIR ONE は iPhone に固定されているので同じ向きになる。
struct CameraTilt {
    /// 上下の傾き（°）。0 = 水平、マイナス = 下向き、-90 = 真下
    let pitch: Double
    /// 左右の傾き（°）。0 = まっすぐ、プラス = 画面側から見て時計回り
    let roll: Double
}

/// 加速度・ジャイロ（重力の向き）から、カメラの傾きを常時更新する。
/// デバイスモーションの利用に許可ダイアログは不要。
final class MotionTracker {
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let latestL = Locked<CameraTilt?>(nil)

    var latest: CameraTilt? { latestL.get() }

    init() {
        guard manager.isDeviceMotionAvailable else { return }
        queue.maxConcurrentOperationCount = 1
        manager.deviceMotionUpdateInterval = 0.1
        manager.startDeviceMotionUpdates(to: queue) { [weak self] motion, _ in
            guard let g = motion?.gravity else { return }
            // 端末座標（x: 右, y: 上, z: 画面の手前）での重力。背面カメラは -z 方向を向く。
            let pitch = asin(max(-1, min(1, g.z))) * 180 / .pi
            let roll = atan2(g.x, -g.y) * 180 / .pi
            self?.latestL.set(CameraTilt(pitch: pitch, roll: roll))
        }
    }

    deinit { manager.stopDeviceMotionUpdates() }
}
