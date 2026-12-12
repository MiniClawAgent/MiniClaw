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
var paramsSame = true
print("[Params] side=device")
for k in keys { print("  \(k)=\(fmt(snap[k]))") }
print("[Params] side=cli")
for k in keys {
    let a = fmt(snap[k]), b = fmt(mine[k])
    if a != b { paramsSame = false }
    print("  \(k)=\(b)\(a == b ? "" : "  != device(\(a))")")
}
guard paramsSame else { print("PARAMS MISMATCH"); exit(3) }

var outs: [(String, Double)] = []
var bad = 0; var maxAbs = 0.0; var sumAbs = 0.0
MainActor.assumeIsolated {
    for r in rows {
        guard let id = r["id"] as? String, let md = r["markdown"] as? String,
              let expect = r["height"] as? Double else { continue }
        let attr = AttributedStringFactory.build(markdown: md)
        let h = Double(HeightEngine.height(for: attr, width: CGFloat(width), params: params))
        let d = abs(h - expect); maxAbs = max(maxAbs, d); sumAbs += d
        if d > 0.5 {
            bad += 1
            let head = String(md.prefix(40)).replacingOccurrences(of: "\n", with: "⏎")
            print(String(format: "FAIL id=%@ expect=%.1f cli=%.1f Δ=%.2f md=%@", id, expect, h, d, head))
        }
        outs.append((id, h))
    }
}
print(String(format: "rows=%d bad=%d maxAbs=%.2f meanAbs=%.3f paramsSame=%d", rows.count, bad, maxAbs, sumAbs/Double(max(rows.count,1)), paramsSame ? 1 : 0))
if let d = try? JSONSerialization.data(withJSONObject: outs.map { ["id": $0.0, "height": $0.1] }, options: [.prettyPrinted]) {
    try? d.write(to: URL(fileURLWithPath: "height-out.json"))
}
exit(bad == 0 ? 0 : 1)
