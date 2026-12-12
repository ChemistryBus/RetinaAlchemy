import Foundation
import CoreGraphics

// MARK: - 外接屏亮度控制（VESA DDC/CI，经 IOAVService I2C 通道）
// 协议实现参考 MIT 协议开源项目 MonitorControl 的公开源码与 VESA DDC/CI 标准。
// 已实测：USB-C 连接的显示器支持；HDMI 连接在 Apple Silicon 上通常不透传 DDC。

enum BrightnessControl {

    /// 读取当前亮度百分比（0-100）；失败返回 nil（如 HDMI 不透传）
    static func read(for displayID: CGDirectDisplayID) async -> Int? {
        let serial = UInt32(CGDisplaySerialNumber(displayID))
        return await Task.detached {
            var cur: UInt32 = 0, max: UInt32 = 0
            guard ra_ddc_read_brightness_for_serial(serial, &cur, &max) != 0, max != 0 else { return nil }
            return Int(Double(cur) / Double(max) * 100)
        }.value
    }

    /// 写入亮度百分比；失败返回 false
    static func write(_ percent: Int, for displayID: CGDirectDisplayID) async -> Bool {
        let serial = UInt32(CGDisplaySerialNumber(displayID))
        let pct = max(0, min(100, percent))
        return await Task.detached {
            ra_ddc_write_brightness_for_serial(serial, UInt32(pct)) != 0
        }.value
    }
}
