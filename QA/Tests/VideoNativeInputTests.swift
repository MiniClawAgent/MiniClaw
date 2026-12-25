import XCTest
@testable import MiniClaw

/// [S197] 模型管理手动打开 inputVideo 后，必须真的发原生 video_url，而不是 file。
final class VideoNativeInputTests: XCTestCase {
    func testMP4BuildsNativeVideoURLContentPart() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("s197-\(UUID().uuidString).mp4")
        try Data([0, 0, 0, 1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let content = LLMClient.buildUserContent(text: "看这个视频", attachments: [url.path])
        guard case .parts(let parts) = content else { return XCTFail("expected multimodal parts") }
        let hasVideo = parts.contains { part in
            if case .videoURL(let url) = part {
                return url.hasPrefix("data:video/mp4;base64,")
            }
            return false
        }
        XCTAssertTrue(hasVideo)
        let encoded = try JSONEncoder().encode(parts)
        let objects = try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]]
        XCTAssertTrue(objects?.contains { $0["type"] as? String == "video_url" } ?? false)
    }

    func testQwenAudioBase64GetsDataURIPrefix() {
        XCTAssertEqual(LLMClient.qwenAudioDataURI(data: "AAAA", format: "wav"),
                       "data:audio/wav;base64,AAAA")
        XCTAssertEqual(LLMClient.qwenAudioDataURI(data: "data:audio/wav;base64,AAAA", format: "wav"),
                       "data:audio/wav;base64,AAAA")
    }

    func testResponsesVideoPartUsesInputVideoShape() throws {
        let part = ResponsesContentPart.inputVideo(videoURL: "data:video/mp4;base64,AAAA")
        let encoded = try JSONEncoder().encode(part)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        XCTAssertEqual(object?["type"] as? String, "input_video")
        XCTAssertEqual(object?["video_url"] as? String, "data:video/mp4;base64,AAAA")
    }
}
