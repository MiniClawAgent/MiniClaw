import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import MiniClaw

/// S217：HEIC 给模型前必须转 JPEG；缩略图/转码都要应用 EXIF orientation，不能横转。
final class LLMImagePayloadTests: XCTestCase {
    /// 80×40 像素 + orientation=6：正确应用方向后应显示为 40×80。
    private func makeOrientedHEIC() throws -> Data {
        let width = 80, height = 40
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = try XCTUnwrap(context.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(
            out, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testHEICNormalizedToJPEGWithOrientationApplied() throws {
        let payload = try XCTUnwrap(LLMClient.modelImagePayload(data: try makeOrientedHEIC(), ext: "heic"))
        XCTAssertEqual(payload.mime, "image/jpeg")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(payload.data as CFData, nil))
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(cg.width, 40)
        XCTAssertEqual(cg.height, 80)
    }

    func testChatImageLoaderThumbnailAppliesOrientation() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("orientation-\(UUID().uuidString).heic")
        try makeOrientedHEIC().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let done = expectation(description: "chat image loader thumbnail")
        ChatImageLoader.load(url) { image in
            XCTAssertNotNil(image)
            XCTAssertEqual(image?.size.width ?? 0, 40, accuracy: 0.01)
            XCTAssertEqual(image?.size.height ?? 0, 80, accuracy: 0.01)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }
}
