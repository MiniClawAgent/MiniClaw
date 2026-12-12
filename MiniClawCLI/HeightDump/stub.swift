import Foundation
final class AppLogger {
    static let shared = AppLogger()
    func warn(_ m: String, category: String = "") {}
    func info(_ m: String, category: String = "") {}
    func debug(_ m: String, category: String = "") {}
    func warning(_ m: String, category: String = "") {}
}
