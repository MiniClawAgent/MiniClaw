# MiniClaw 质量保障（QA）

> 2026-12-24 定：**QA 是整个 MiniClaw 项目的长期基础设施，不是某一轮「补完计划」的临时产物。**
> 以后有开发改动，默认都要过这套 QA；不需要它时可用 `QA/uninstall-qa.sh` 整套移除。
> 套件目录与逐条说明见 [QA/README.md](../QA/README.md)。

## 1. 长期约定

1. **责任归开发者侧**。MiniClaw 的 QA 由负责开发此仓库的 AI 助手运行、读数、分析、修复并重跑。
   产品负责人（唐唐）**不操作、不读取** QA 数据。只有设备不在线或锁屏时，才请他把手机连接/解锁。
2. **QA 与产品运行路径分离**。`QA/` 是独立套件；主 App target 不加入测试源码，也不保留
   `FixtureHarness` 之类的旧测试钩子。`MiniClawQATests` 是单独的 unit-test target，由主 App 做
   test host，通过 `@testable import MiniClaw` 测现行代码。
3. **改动后默认跑两项**：`QA/Gates` 两条静态门禁 + `MiniClawQA` XCTest。不要用「我看了一下没问题」
   代替；没跑/没条件跑要明确写原因并补跑。
4. **红灯不得靠削弱断言消掉**。先定位根因；除非是有意改变行为，那就同步更新测试并写清理由，
   然后重新跑绿。
5. **测试数据不来自真实会话**。纯逻辑测试在测试代码里构造固定 `RowSource` / `Row` / 文本；
   不读用户数据库、不联网、不调模型。这样结果可复现。
6. **整套可移除**：`QA/uninstall-qa.sh` 移除 `MiniClawQATests` target、`QA/Tests` 同步组、
   `MiniClawQA.xcscheme` 与 `QA/`；App target/源码不受影响。

## 2. 什么情况下要调用

| 改动 | 必须做 |
|---|---|
| 改 `MiniClaw/` 任意源码、工程配置、测试或 QA 脚本 | 跑两条门禁；跑全部 `MiniClawQA` XCTest；修复到绿 |
| 改 `RowProjection`、`HeightAuthority`、`RowTable`、`TextKitLayout`、`ChatScrollAuthority`、`ChatListController` 等布局/滚动链路 | 同上，并给新增不变量补一条 `QA/Tests` 用例 |
| 修 bug | 跑全套；能写成纯逻辑回归的，补一条复现用例或说明为什么不能；修完复跑 |
| 新增/修改门禁 | 改对应 `QA/Gates/*.sh`，跑 `QA/Gates/selftest.sh` 证明干净 PASS、注入违规 FAIL |
| 只改文档（README/docs） | 不用跑；但不要改旧日志/版本记录来「伪造通过」 |
| 没有手机 / 设备锁屏 | 先跑门禁；在交付里写清 XCTest 没跑的原因，等设备可用补跑。不要拿没跑当真 |

**不要为了绿灯删掉检查、改宽松白名单、把验不到的断言删掉。** 如果确实新增了合法入口/改了
架构，先说明为什么它是新的唯一权威，再更新门禁白名单或测试断言。

## 3. 命令入口（其他开发者可直接照抄）

在仓库根目录（`MiniClaw/`，下同）执行：

```bash
# 1) 静态门禁，Mac 本机就可跑；不需设备/不需编译
./QA/Gates/height_gate.sh       # 退出码 0=PASS，1=FAIL
./QA/Gates/render_gate.sh       # 退出码 0=PASS，1=FAIL
./QA/Gates/selftest.sh          # 门禁自检，0=PASS（干净两过、注入违规两红）

# 2) 纯逻辑 XCTest：需要一台已配对、已解锁、同意开发的 iOS 真机
xcrun devicectl list devices      # 找 UDID/确认 available
./QA/run-tests.sh 'platform=iOS,id=<设备UDID>'
```

`QA/run-tests.sh` 的环境变量：

- `QA_DESTINATION`：不给位置参数时使用，值如 `platform=iOS,id=<UDID>`；位置参数优先。
- `QA_DERIVED`：DerivedData 路径，默认 `/tmp/ml-qa`。
- `QA_ONLY`：仅跑一个用例，例如
  `QA_ONLY=HeightAuthorityTests/testBuildTableIsDeterministicAndOffsetsFollowGaps ./QA/run-tests.sh ...`
- 无 destination 时退出码 2；`xcodebuild test` 成功 0 / 失败非 0。

它实际调用：

```bash
xcodebuild -project MiniClaw.xcodeproj -scheme MiniClawQA -configuration Debug \
  -destination 'id=<UDID>' -derivedDataPath /tmp/ml-qa \
  -allowProvisioningUpdates \
  OTHER_SWIFT_FLAGS='$(inherited) -Xfrontend -disable-sandbox' test
```

## 4. 工作机制

### 4.1 两条门禁：静态、快速、会咬人

`QA/Gates/*.sh` 只读源码做 grep，不编译、不连设备，几秒完成。当前守的单一权威：

- **height_gate.sh**：`HeightAuthority.buildTable/patch` 只能由 `ChatListController` 调用；
  `TextKitLayout(` 只能在 `RowTable` 创建；`RowTable.heights/offsets/total` 必须是只读字段。
- **render_gate.sh**：主列表滚动写点只能在 `ChatScrollAuthority`（另允许 `ChatViewComponents`
  的图片缩放局部 `UIScrollView`）；`usedRect(for:)` 只能在 `TextKitLayout`；
  `RowProjection.rows` 只能在 `ChatListController` / `ChatDetailFactory` 两处。
- 两条都**要求「有命中」**：如果 API 改名导致 grep 找不到目标，直接 FAIL（防止空跑假绿）。
- `selftest.sh` 把 `MiniClaw` 源码复制到临时目录，先跑干净两遍（应 PASS），再追加一行违规代码
  （一条 HeightAuthority 旁路、一条 contentInset 写入），跑两遍（应 FAIL）。不碰仓库文件。
- 门禁白名单是一个有意识的契约，不是「允许犯错名单」；只允许当前架构认可的入口。

### 4.2 XCTest：独立 target，主 App 只是 test host

- `MiniClawQATests` 是 `MiniClaw.xcodeproj` 里的**独立 unit-test bundle target**；不是 App target
  的成员，测试源码都在 `QA/Tests/`。由 `MiniClawQA` scheme 的 TestAction 运行。
- xcodebuild 会以 Debug 版 MiniClaw 作 TEST_HOST / BUNDLE_LOADER 安装到设备并启动测试宿主；
  `@testable import MiniClaw` 可访问内部类型（仅测试构建）。
- 测试的数据全部是代码内固定样本：`RowSource`（手写 content/reasoning/tools/position/order/status）、
  `Row`（手写用户/助手行），固定宽 343、固定字体，不读会话数据库、不联网、不调模型。
- 当前 173 个：`HeightAuthorityTests` 6（建表确定性/offset 间距、增量 patch 复用、压缩/预压缩标记高、
  `index(atY:)`、宽度口径、空表）；`RowProjectionTests` 7（轮次分组、隐藏思考、纯空白片、
  压缩标记位置、预压缩标记位置/优先级、`snapToRoundBoundary`）；`VoiceTranscriptComposerTests` 5（听写文字并入草稿）；
  `ModelSlotFilterTests` 9（含 S233 显式语音识别能力开关/旧 ASR 推导兼容，语音识别=纯 audio→text、语音输出=TTS、实时语音=audio in+out 的能力门槛；主模型可带 audio input，不再有语音输入槽）；`BrowserPopupHandlerTests` 1（window.open 复用 opener configuration 时同名 script message handler 不再重复注册崩溃）；`ThinkingIndicatorDurationTests` 2（思考胶囊耗时 1s/1m30s 与 RowProjection 传递 reasoning 起止时间）；`SpeechAPIEndpointTests` 3（DeepSeek 走 /v1/tools/{asr,tts}，OpenAI 兼容走 /v1/audio/{transcriptions,speech}；transcribe 模型名启发式为纯 ASR）；`SystemSpeechCatalogTests` 4（系统语音是一个虚拟模型，同时具备语音识别/语音合成两能力，默认两槽都选它，旧 system-asr/tts 可解析；S237 增加 system-voice/旧 key/.none→系统 Apple 路由判定）；`ModelCapabilitySummaryTests` 4（文字/图片/音频/视频双向绿、单向黄、不支持隐藏，以及语音识别/合成专属能力）；`VideoNativeInputTests` 3（mp4→video_url data URI、Responses input_video、Qwen input_audio data URI）；`ModelRefreshTimestampTests` 2（yyyy-MM-dd HH:mm 格式与未刷新文案、LLMProvider.lastModelRefreshAt Codable 往返）；`VoiceAudioTimeFormatTests` 2（未播放显示 0:00 / 总时长、clamp 到总时长）；`ToolMetadataTests` 4（40 个内置工具全量 purpose/rules 校验、rules 注入 schema、ToolRouter.unregister、原生音频判定、plugin-creator 规范含强制字段）；
  `SpeechOutputOptionsTests` 5（S235 语音输出页语速倍率/语言换算；S238 系统音高/音量/停顿与 PCM→WAV 封装；S240 系统音色按语言基础码过滤/默认开启）；`SpeechTTSSynthesisOptionsTests` 4（S236/S238 DeepSeek voice_id/format/filter_markdown、OpenAI voice/speed/instructions/format、音色目录与语速范围）；`AutoReadReplyPolicyTests` 2（S236 自动朗读只读正常完成回复，优先 previewText）；
  `OpenRouterCatalogTests` 3（按完整模型 ID 精确匹配 OpenRouter `/models` 汇总层 top_provider.max_completion_tokens、`:batch/:tee` 不参与合并不取最大、maxOutputTokens 只补空缺）；
  `ReplyStatusSnapshotTests` 3（本轮 token 用量含缓存/未缓存/输出推导、RowProjection 状态行携带模型名/完成时间/完整错误文本、Domain metrics_json 快照往返）；
  `VoiceInputEntryPolicyTests` 4（长按语音只在输入框折叠态入口生效）；
  `ModelTestOutputTests` 3（模型测试 SSE：content 文本算输出、reasoning_content/thinking 也算首输出、只有 role/空 content/finish 不算）；
  `VolatileSnapshotDeltaTests` 5（无基线发完整快照、相同不发、改时间只发变化行、记忆新增只发新增行、apiVolatileSnapshot 经 metrics_json 往返）；
  `OutputSpeedSamplePolicyTests` 2（极短解码窗口如 52tok/4ms 不得进入速度统计，100ms 起才算有效）；
  `UserAttachmentChipLayoutTests` 2（单个/多个附件 chip 以行右缘对齐、overflow +N 最右对齐）；
  `SessionListTimeDisplayTests` 2（<1分钟→1分钟内、<1小时→整分钟、≥1小时沿用 relative）；
  `HomeHeaderTintTests` 2（随机 seed 起色在范围内、30 秒走完一圈色相且覆盖完整色环）；
  `UserMediaAttachmentRowTests` 2（图片/视频 visual-only 判定、78pt 缩略图行高）；
  `LLMImagePayloadTests` 2（HEIC 转 JPEG 应用 orientation6、ChatImageLoader 缩略图方向）；
  `ThinkingIndicatorToneTests` 2（思考中 tone=running、完成 success；RowProjection active 判定含工具/正文后失效）；
  `ToolIndicatorStateTests` 2（溢出徽标据显示 +N 不画 symbol；ToolExecution 失败落定后 isRunning=false）；
  `HeaderZoomTimingTests` 3（缩放转场基准 0.48/0.38s、0.5–1.75 倍率/标签、旧 2.0 存储值回退 1.0）；
  `VoiceAudioMessageRowTests` 5（纯音频用户消息投影为 audioMessage 行、带文字/混合附件仍走附件 chip 行、语音行高=单行用户文字气泡高）。
  `MCLCoreTests` 62（MCL 默认关门控、配对邀请 codec/JSON 解析/Node 二维码 URI 向量、独立缓存快照、协议 envelope/序号门、X25519 PairKey/Node 固定向量、PairRecord/一次性配对窗口/设备侧客户端、Keychain 存储、RuntimeState 装入/多电脑切换/远程搜索/删除电脑/远程任务状态、DSH snapshot 解码、客户端传输、快照缓存同步、配对连接控制器与离线缓存恢复/重开自动重连/忽略配对、心跳超时/连接阶段门控/顶栏状态圆点、mDNS TXT 发现解析/过期清理与窗口期一键邀请/设备型号图标/10 分钟忽略抑制存储/两行名称拆分/启动恢复缓存并自动重连）。
- 2026-12-24 16:08 iPhone Air 真机 11 tests 0 failures；S166 语音听写 +5 个 composer 用例后 16 tests；S170 语音模型槽位过滤 +5 个用例后 21 tests；S175 长按入口门控 +4 个用例后共 25 个；S180 原生音频消息行投影 +4 个用例后共 29 个；S181 语音行高规范 +1 个用例后共 30 个；S185 三种语音模型概念拆分 +3 个用例后共 33 个；S186 按唐唐纠正删掉语音输入槽、保留 7 条过滤用例后共 32 个；S187 内置浏览器弹窗 handler 回归 +1 后共 33 个；S188 思考胶囊字数改时间 +2 后共 35 个；S190 语音 API 端点分流 +2 后共 37 个；S191 ASR 模型名启发式 +1 后共 38 个；S193 系统语音虚拟模型 +3 后共 41 个；S195 模型能力图标 +3 后共 44 个；S197 原生视频输入与 Qwen 音频数据 URI +3 后共 47 个；S198 模型刷新快照时间 +2 后共 49 个；S199 语音时间始终当前/总时长 +2 后共 51 个；S200 工具元数据/原生音频抑制 +3 后共 54 个；S201 plugin-creator 规范 +1 后共 55 个；S202 OpenRouter 汇总层精确匹配 +3 后共 58 个；S203 状态快照卡 +3 后共 61 个；S207 模型测试 SSE 输出判定 +3 后共 64 个；S208 易变段增量快照 +5 后共 69 个；S209 速度样本过滤 +2 后共 71 个；S210 附件右对齐布局 +2 后共 73 个；S214 首页时间格式 +2 后共 75 个；S215 首页顶色随机缓慢漂移 +2 后共 77 个；S216 用户图片/视频缩略图 +2 后共 79 个；S217 HEIC 转码/方向修复 +2 后共 81 个；S219 思考指示器状态色 +2 后共 83 个；S220 工具溢出/失败态 +2 后共 85 个；S223 转场时长倍率 +2 后共 87 个；S224 预设改六档并兼容旧值 +1 后共 88 个。
  Mac 的 iOS 兼容目标（Designed for iPad，不是模拟器）也跑通过。

### 4.3 一次完整流程

1. 改代码 → `./QA/Gates/height_gate.sh && ./QA/Gates/render_gate.sh`
2. 真机可用 → `./QA/run-tests.sh 'platform=iOS,id=<UDID>'`
3. 读 xcodebuild 末尾：`Test Case ... passed`、`Executed N tests, with X failures`、
   `** TEST SUCCEEDED **`；失败看第一条 `error:` 和失败的用例名。
   原始输出可用 `... > /tmp/ml-qa.log 2>&1` 留存；xcresult 在
   `/tmp/ml-qa/Logs/Test/Test-MiniClawQA-*.xcresult`（xcodebuild 也会打印实际路径）。
4. 红灯：定位根因 → 改代码/测试/门禁 → 复跑两遍直至绿。不要停在「已知失败」。
5. 在 commit / 交付说明里写清跑了什么、结果或为什么没跑。

## 5. 当前套件

| 位置 | 作用 |
|---|---|
| `QA/Tests/RowProjectionTests.swift` | 行投影：思考/工具轮分组、隐藏思考、空白片、压缩标记、position 吸附 |
| `QA/Tests/HeightAuthorityTests.swift` | 高度权威：确定性、offset 间距、增量 patch 复用、压缩标记、索引、宽度、空表 |
| `QA/Gates/height_gate.sh` | 高度/排版单一入口 |
| `QA/Gates/render_gate.sh` | 滚动写点/测量/行投影入口 |
| `QA/Gates/selftest.sh` | 验证两道门禁能抓违规 |
| `QA/run-tests.sh` | 真机跑 XCTest |
| `QA/uninstall-qa.sh` | 整套移除 |
| `QA/README.md` | 套件目录/最短用法 |
| `docs/QA.md` | 本文件：项目级长期制度与规范 |

`docs/QA.md` 是项目级规范；`QA/README.md` 是套件手册；两者都必须随 QA 改动更新。

## 6. 新增/维护规范

- **新增测试**：在 `QA/Tests/` 新建/追加 `.swift`（该目录是同步组，自动进入测试 target，不用改 pbxproj）。
  用 `@testable import MiniClaw`；调用 `@MainActor` 的 `MiniClawChatAdapter` 时测试方法加 `@MainActor`。
  断言要明确（精确数组/数值），不要用「差不多正好」。
- **新增门禁**：改 `QA/Gates/*.sh` 里的检查，必须保留「有命中才 PASS」和 `selftest.sh` 的负向证明；
  同时把新增约束写到本文 §4.1 和 `QA/README.md`。
- **白名单调整**：只在确认为唯一权威的新入口时改；写清原因。不要因为门禁红就把它删掉。
- **改 `MiniClawQATests` 的 build settings**：当前依赖 `TEST_HOST` / `BUNDLE_LOADER` 指向
  `MiniClaw.app`，并设置了 `SWIFT_INCLUDE_PATHS=$(SRCROOT)/../Kit/swift-cmark/src/include`
  （否则 `@testable import MiniClaw` 会报 cmark_gfm 模块依赖）。这些是必需的接线。
- **不要**把测试 target 的源码/接缝塞回 App target；不要把 QA 做成模型可调用的 tool 插件。
- 旧 `MiniClawTests`、`FixtureHarness` 历史实现不再恢复（按 2026-12-24 精简决定）。

## 7. 清理（不需要 QA 时）

```bash
./QA/uninstall-qa.sh
```

它会用 `xcodeproj` 移除 `MiniClawQATests` target 与 `QA/Tests` 同步组，删
`MiniClaw.xcodeproj/xcshareddata/xcschemes/MiniClawQA.xcscheme` 和整个 `QA/`。
主 App target、源码、App 包不受影响。**不要手删 `QA/` 目录了事**（会留下 pbxproj 悬空引用）；
也不要只摘 App scheme（QA scheme 仍在）。

## 8. 边界（当前轻量版）

- 只覆盖：行投影、HeightAuthority/RowTable 纯函数不变量、四条单一权威门禁。
- **不做**：旧 `FixtureHarness`（原 975 行）、旧 `capture_fixture.sh` / `fixture_suite.sh` /
  `verify_all.sh`、六点像素/冷启动截图基线、真机 UI 自动化夹具。想要时按需求另立项。
- 不覆盖主观手感/颜色观感；这些仍需人眼确认。
- 没有 App 内 QA 插件，不把 QA 暴露给模型，不进入 Release App 包。
- 目前没有 CI 自动触发；由开发者/助手在本机调用。以后接 CI 仍沿用同一组入口。

  `SpeechStreamChunkerTests` 3（S239 流式正文按句/40字切块、final flush）；

  `AutoTitlePolicyTests` 2（S243 纯图片/语音首条消息需等 AI 回复后标题；优先最终预览回复再回退内容）；

  `SpeechOutputOptionsTests` +1（S244 试听内容为空回落默认模板 / 自定义输入去空白）；
