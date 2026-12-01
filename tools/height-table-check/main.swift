// 离线复算器：不依赖 UIKit、不依赖 Xcode 测试宿主
import CoreGraphics
import Foundation

func check(_ cond: Bool, _ msg: String) {
    if !cond { print("FAIL: \(msg)"); exit(1) }
}

let e = HeightTable(ids: [], heights: [])
check(e.count == 0 && e.total == 0, "空表")

let one = HeightTable(ids: ["a"], heights: [44])
check(one.total == 44 && one.y(at: 0) == 0, "单行")

let m = HeightTable(ids: ["a","b","c"], heights: [10, 20, 30])
check(m.total == 60, "多行 total")
check(m.y(at: 2) == 30, "y(at:2)")

check(m.index(atY: 0) == 0, "y=0 落第 0 行")
check(m.index(atY: 10) == 1, "y=10 落第 1 行（交界）")
check(m.index(atY: 59.9) == 2, "y 接近 total 落最后一行")
check(m.index(atY: 999) == 2, "超出 total 仍返回最后一行")

check(m.y(at: 1) == m.heights[0], "y(at:1) == heights[0]")
check(zip(m.offsets, m.offsets.dropFirst()).allSatisfy { $0 <= $1 }, "offsets 单调")

print("OK total=\(Int(m.total)) rows=\(m.count)")
