import Foundation

// height-dump：离线纯函数复算（Mac Catalyst CLI）
// 用法：height-dump --input corpus.json [--width 370]
// 复用 App 的 HeightEngine + AttributedStringFactory，不另写量法。

struct Args { var input: String; var width: Double }

func die(_ m: String) -> Never { FileHandle.standardError.write((m+"\n").data(using: .utf8)!); exit(2) }

var input: String?; var width = 370.0
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--input": input = it.next()
    case "--width": width = Double(it.next() ?? "") ?? 370
    default: break
    }
}
guard let path = input else { die("usage: height-dump --input corpus.json [--width 370]") }
guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let rows = root["rows"] as? [[String: Any]] else { die("bad corpus") }
let snap = root["params"] as? [String: Any] ?? [:]

var params = HeightLayoutParams()
params.chrome = RowStyle.chrome(for: .assistantText)
let mine: [String: Any] = ["width": Double(width), "insetTop": Double(params.insetTop),
    "insetBottom": Double(params.insetBottom), "lineFragmentPadding": Double(params.lineFragmentPadding),
    "lineSpacing": Double(params.lineSpacing), "paragraphSpacing": Double(params.paragraphSpacing),
    "maxLines": params.maxLines, "exclusionCount": params.exclusionCount,
    "chrome": Double(params.chrome), "fontSignature": RowStyle.fontSignature]
func fmt(_ v: Any?) -> String {
    if let d = v as? Double { return String(format: "%.1f", d) }
    if let i = v as? Int { return "\(i)" }
    if let s = v as? String { return s }
    return "\(v ?? "nil")"
}
let keys = ["width","insetTop","insetBottom","lineFragmentPadding","lineSpacing","paragraphSpacing","maxLines","exclusionCount","chrome","fontSignature"]
func equal(_ a: Any?, _ b: Any?) -> Bool {
    if let x = a as? NSNumber, let y = b as? NSNumber { return abs(x.doubleValue - y.doubleValue) < 0.0001 }
    return fmt(a) == fmt(b)
}
var paramsSame = true
print("[Params] side=device")
for k in keys { print("  \(k)=\(fmt(snap[k]))") }
print("[Params] side=cli")
for k in keys {
    let a = fmt(snap[k]), b = fmt(mine[k])
    if !equal(snap[k], mine[k]) { paramsSame = false }
    print("  \(k)=\(b)\(a == b ? "" : "  != device(\(a))")")
}
guard paramsSame else { print("PARAMS MISMATCH"); exit(3) }

// [F56] 拆解对账：同一行两侧各打一条
if let breaks = root["breaks"] as? [[String: Any]] {
    MainActor.assumeIsolated {
        for b in breaks {
            guard let id = b["id"] as? String, let md = b["md"] as? String else { continue }
            // device 侧（corpus 里已带前 40 字，用全量 markdown 从 rows 找）
            let full = (rows.first { ($0["id"] as? String) == id }?["markdown"] as? String) ?? md
            func d(_ k: String) -> Double { (b[k] as? NSNumber)?.doubleValue ?? -1 }
            let lh = ((b["lineHeights"] as? [NSNumber]) ?? []).map { String(format: "%.2f", $0.doubleValue) }.joined(separator: ",")
            print(String(format: "[HeightBreak] side=device id=%@", id))
            print(String(format: "  usedRaw=%.2f usedCeil=%.2f usedFloor=%.2f nLines=%d lineHeights=[%@]",
                         d("usedRaw"), d("usedCeil"), d("usedFloor"), (b["nLines"] as? NSNumber)?.intValue ?? -1, lh))
            print(String(format: "  font.lineHeight=%.2f ascender=%.2f descender=%.2f leading=%.2f",
                         d("fontLineHeight"), d("ascender"), d("descender"), d("leading")))
            print(String(format: "  insetTop=%.1f insetBottom=%.1f chrome=%.1f lineSpacing=%.1f paragraphSpacing=%.1f final=%.2f",
                         d("insetTop"), d("insetBottom"), d("chrome"), d("lineSpacing"), d("paragraphSpacing"), d("final")))
            let attr = AttributedStringFactory.build(markdown: full)
            let bc = HeightEngine.breakdown(for: attr, width: CGFloat(width), params: params)
            print(String(format: "[HeightBreak] side=cli id=%@", id))
            print(String(format: "  usedRaw=%.2f usedCeil=%.2f usedFloor=%.2f nLines=%d lineHeights=[%@]",
                         bc.usedRaw, bc.usedCeil, bc.usedFloor, bc.nLines,
                         bc.lineHeights.map { String(format: "%.2f", $0) }.joined(separator: ",")))
            print(String(format: "  font.lineHeight=%.2f ascender=%.2f descender=%.2f leading=%.2f",
                         bc.fontLineHeight, bc.ascender, bc.descender, bc.leading))
            print(String(format: "  insetTop=%.1f insetBottom=%.1f chrome=%.1f lineSpacing=%.1f paragraphSpacing=%.1f final=%.2f",
                         bc.insetTop, bc.insetBottom, bc.chrome, bc.lineSpacing, bc.paragraphSpacing, bc.final))
        }
    }
}

// math 守卫：CLI 下 MathAttachment 走占位；出现真 LaTeX 必须退出，不许静默
func looksLikeLaTeX(_ md: String) -> Bool {
    guard let re = try? NSRegularExpression(pattern: "\\$[^$\\n]{1,200}\\$") else { return false }
    let ns = md as NSString
    for m in re.matches(in: md, range: NSRange(location: 0, length: ns.length)) {
        let seg = ns.substring(with: m.range)
        if seg.contains("\\") || seg.contains("^") || seg.contains("_") || seg.contains("{") { return true }
    }
    return false
}
var outs: [(String, Double)] = []
var detail: [[String: Any]] = []
var bad = 0; var maxAbs = 0.0; var sumAbs = 0.0; var skipped = 0; var deltas: [Double] = []
MainActor.assumeIsolated {
    for r in rows {
        guard let id = r["id"] as? String, let md = r["markdown"] as? String,
              let expect = r["height"] as? Double else { continue }
        // 只比引擎测量的文本行；h/f/w 是布局常量行（不经 HeightEngine），单独计数
        if md.isEmpty { skipped += 1; continue }
        if looksLikeLaTeX(md) {
            print("MATH-IN-CLI id=\(id) md=\(String(md.prefix(40)))")
            exit(4)
        }
        let attr = AttributedStringFactory.build(markdown: md)
        let h = Double(HeightEngine.height(for: attr, width: CGFloat(width), params: params))
        let d = abs(h - expect); maxAbs = max(maxAbs, d); sumAbs += d; deltas.append(h - expect)
        if d > 0.5 {
            bad += 1
            let head = String(md.prefix(40)).replacingOccurrences(of: "\n", with: "⏎")
            print(String(format: "FAIL id=%@ expect=%.1f cli=%.1f Δ=%.2f md=%@", id, expect, h, d, head))
        }
        outs.append((id, h))
        let nl = HeightEngine.breakdown(for: attr, width: CGFloat(width), params: params).nLines
        detail.append(["id": id, "expect": expect, "cli": h, "delta": h - expect, "nLines": nl])
    }
}
deltas.sort()
let med = deltas.isEmpty ? 0 : deltas[deltas.count/2]
let mn = deltas.first ?? 0, mx = deltas.last ?? 0
print(String(format: "rows=%d measured=%d skippedConstant=%d bad=%d min=%.2f median=%.2f max=%.2f paramsSame=%d",
             rows.count, deltas.count, skipped, bad, mn, med, mx, paramsSame ? 1 : 0))
if let d = try? JSONSerialization.data(withJSONObject: outs.map { ["id": $0.0, "height": $0.1] }, options: [.prettyPrinted]) {
    try? d.write(to: URL(fileURLWithPath: "height-detail.json"))
    if let dj = try? JSONSerialization.data(withJSONObject: detail, options: []) {
        try? dj.write(to: URL(fileURLWithPath: "height-detail.json"))
    }
}
exit(bad == 0 ? 0 : 1)
