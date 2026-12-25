import XCTest
import WebKit
@testable import MiniClaw

/// S187: WebKit 的 window.open 会把 opener 的 WKUserContentController 原样交给
/// createWebViewWith 的 configuration。以前 registerGestureHandler 没先 remove 就 add，
/// 同名 handler 重复注册会抛 NSInvalidArgumentException，打开弹窗网页直接崩。
@MainActor
final class BrowserPopupHandlerTests: XCTestCase {
    func testPopupEngineWithOpenerConfigurationDoesNotDuplicateGestureHandler() {
        let parent = MiniClawBrowserEngine()
        let popupConfiguration = parent.webView.configuration

        // 模拟 createWebViewWith：弹窗 engine 用同一份 configuration 创建并再次注册 handlers。
        let popup = MiniClawBrowserEngine(profile: .desktopSafari,
                                          customString: nil,
                                          configuration: popupConfiguration)

        XCTAssertTrue(parent.webView.configuration.userContentController
            === popup.webView.configuration.userContentController)
        XCTAssertNotNil(popup.webView)
    }
}
