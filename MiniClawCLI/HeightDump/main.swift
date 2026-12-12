import Foundation

struct Item: Decodable { let id: String; let markdown: String }
struct Out: Encodable { let id: String; let height: Double }

let args = CommandLine.arguments
guard let i = args.firstIndex(of: "--input"), i+1 < args.count,
      let w = args.firstIndex(of: "--width"), w+1 < args.count,
      let width = Double(args[w+1]) else { print("usage: height-dump --input corpus.json --width 343"); exit(2) }
let data = try Data(contentsOf: URL(fileURLWithPath: args[i+1]))
let items = try JSONDecoder().decode([Item].self, from: data)
var out: [Out] = []
MainActor.assumeIsolated {
    var params = HeightLayoutParams()
    params.chrome = RowStyle.chrome(for: .assistantText)
    for it in items {
        let attr = AttributedStringFactory.build(markdown: it.markdown)
        out.append(Out(id: it.id, height: Double(HeightEngine.height(for: attr, width: CGFloat(width), params: params))))
    }
}
let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
print(String(data: try enc.encode(out), encoding: .utf8)!)
