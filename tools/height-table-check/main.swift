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

func checkBuilder() {
    let font = "x"
    _ = font
    let short = NSAttributedString(string: "hello")
    let long = NSAttributedString(string: String(repeating: "字", count: 500))
    let items = [HeightBuildItem(id: "b:1", content: short),
                 HeightBuildItem(id: "b:2", content: long),
                 HeightBuildItem(id: "t:3", content: nil)]
    // 假测量：按字符数线性（结构验证用，不代表真实排版）
    let fake: (NSAttributedString, CGFloat) -> CGFloat = { c, _ in 20 + CGFloat(c.length) * 0.5 }
    let t = HeightBuilderCore.build(items: items, width: 390, measure: fake)
    check(t.count == 3, "builder 行数")
    check(abs(t.total - t.heights.reduce(0, +)) < 0.001, "builder total == sum(heights)")
    check(t.heights[1] > t.heights[0], "长文本更高")
    check(t.heights[2] == HeightBuilderCore.constant(forID: "t:3"), "无 attr 走常量")
    let t2 = HeightBuilderCore.build(items: items, width: 390, measure: fake)
    check(t2.total == t.total && t2.heights == t.heights, "确定性")
    print("OK builder rows=\(t.count) total=\(Int(t.total)) deterministic=1")
}

checkBuilder()
print("OK total=\(Int(m.total)) rows=\(m.count)")
