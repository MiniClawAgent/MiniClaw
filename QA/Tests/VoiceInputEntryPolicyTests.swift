import XCTest
@testable import MiniClaw

/// S175 输入框展开状态作为长按语音入口条件：折叠才可长按语音，展开态留给系统的复制粘贴菜单。
final class VoiceInputEntryPolicyTests: XCTestCase {
    func testCollapsedInputAllowsVoiceLongPress() {
        XCTAssertTrue(VoiceInputEntryPolicy.allowsLongPress(
            voiceInputEnabled: true, isInputExpanded: false, voiceIsActive: false))
    }

    func testExpandedInputDoesNotAllowVoiceLongPress() {
        XCTAssertFalse(VoiceInputEntryPolicy.allowsLongPress(
            voiceInputEnabled: true, isInputExpanded: true, voiceIsActive: false))
    }

    func testFeatureToggleOffDisallowsVoiceLongPress() {
        XCTAssertFalse(VoiceInputEntryPolicy.allowsLongPress(
            voiceInputEnabled: false, isInputExpanded: false, voiceIsActive: false))
    }

    func testActiveVoiceSessionDoesNotStartAgain() {
        XCTAssertFalse(VoiceInputEntryPolicy.allowsLongPress(
            voiceInputEnabled: true, isInputExpanded: false, voiceIsActive: true))
    }
}
