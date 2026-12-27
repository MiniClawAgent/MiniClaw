# MiniClaw-QA · 轻量验收套件

> 项目级长期制度（QA 属于全项目，不只是补完计划）见 [`../docs/QA.md`](../docs/QA.md)。

第三档「验收基建」的**精简版**；同时是 MiniClaw 项目的长期 QA 基建。不是用户功能，不进入正式运行路径，不依赖模型/网络。

## 为什么是精简版

原计划想全量恢复旧 `MiniClawTests`、975 行 `FixtureHarness`、六点像素等整套基线。
但重写后旧架构多数作废，全量恢复成本高、维护负担大。这里只保留投入产出最高的部分：

| 部分 | 状态 |
|---|---|
| 纯函数 XCTest（RowProjection / HeightAuthority / VoiceTranscriptComposer / ModelSlotFilter / VoiceInputEntryPolicy） | ✅ |
| `height_gate.sh` / `render_gate.sh` 门禁 | ✅ |
| 真机自动夹具 / 截图基线 / 六点像素 | ❌ 不做（以后有需要再上） |
| 旧 FixtureHarness 全功能 / capture_fixture 等 | ❌ 不做 |

## 目录

```
QA/
├─ Tests/RowProjectionTests.swift   # 行投影：轮分组、文字切片、空白片、压缩标记、position 吸附
├─ Tests/HeightAuthorityTests.swift # 行表：纯函数复算、增量复用、压缩标记高度、索引、宽度
├─ Tests/VoiceTranscriptComposerTests.swift # 听写文字并入输入框草稿（S166 新增 5 例）
├─ Tests/ModelSlotFilterTests.swift # 语音识别/语音输出/实时语音候选过滤（S186 为 7 例）
├─ Tests/BrowserPopupHandlerTests.swift # 弹窗复用 configuration 不重复注册 script handler（S187）
├─ Tests/ThinkingIndicatorDurationTests.swift # 思考胶囊时长格式与 RowProjection 时间传递（S188）
├─ Tests/SpeechAPIEndpointTests.swift # DeepSeek tools / OpenAI audio 语音 API 端点分流（S190）
├─ Tests/SystemSpeechCatalogTests.swift # 系统 ASR/TTS 虚拟模型与默认槽（S193）
├─ Tests/ModelCapabilitySummaryTests.swift # 模型能力图标 both/single/none（S195）
├─ Tests/VideoNativeInputTests.swift # 原生 video_url / input_video 与 Qwen audio data URI（S197）
├─ Tests/ModelRefreshTimestampTests.swift # 刷新快照时间格式 & lastModelRefreshAt 持久化（S198）
├─ Tests/VoiceAudioTimeFormatTests.swift # 未播放音频也显示「0:00 / 总时长」（S199）
├─ Tests/ToolMetadataTests.swift # 40 工具 purpose/rules、schema 注入、原生音频隐藏 apple_speech（S200）
├─ Tests/OpenRouterCatalogTests.swift # 按完整模型 ID 匹配 OpenRouter /models 汇总层，不跨 :batch 变体取最大（S202）
├─ Tests/ReplyStatusSnapshotTests.swift # 状态快照卡：本轮 token/缓存/模型/完成时间/完整错误（S203）
├─ Tests/ModelTestOutputTests.swift # 模型测试 SSE：reasoning_content/thinking 也算首输出（S207）
├─ Tests/VolatileSnapshotDeltaTests.swift # 易变段按行 diff 只追加变化（S208）
├─ Tests/OutputSpeedSamplePolicyTests.swift # 成块下发的超短解码窗口不算速度（S209）
├─ Tests/UserAttachmentChipLayoutTests.swift # 用户附件 chip 整组右对齐（S210）
├─ Tests/SessionListTimeDisplayTests.swift # 首页相对时间 <1分=1分钟内、<1小时=整分钟（S214）
├─ Tests/HomeHeaderTintTests.swift # 首页顶色随机 seed + 缓慢 hue 漂移（S215）
├─ Tests/UserMediaAttachmentRowTests.swift # 用户图片/视频附件 78pt 缩略图行（S216）
├─ Tests/LLMImagePayloadTests.swift # HEIC→JPEG + EXIF orientation 方向修复（S217）
├─ Tests/ThinkingIndicatorToneTests.swift # 思考中蓝框/完成绿框（S219）
├─ Tests/ToolIndicatorStateTests.swift # 工具溢出只 +N / 失败工具 isRunning=false（S220）
├─ Tests/HeaderZoomTimingTests.swift # 缩放转场时长倍率（S223）
├─ Tests/VoiceInputEntryPolicyTests.swift # 长按语音入口：折叠态才可，展开态不行（S175 新增 4 例）
├─ Tests/MCLCoreTests.swift # MCL 门控/配对邀请/二维码 URI 向量/缓存/协议/密钥/PairRecord/RuntimeState/多电脑切换/远程搜索/删除电脑/远程任务状态/快照同步/连接控制器（含重开自动重连/忽略配对）/心跳阶段/顶栏状态圆点/mDNS 发现解析/过期清理与一键邀请/设备型号图标/10 分钟忽略抑制存储/两行名称拆分/启动恢复缓存并自动重连 62 例
├─ Gates/height_gate.sh             # 只允许 HeightAuthority/TextKitLayout 单一入口
├─ Gates/render_gate.sh             # 滚动写点/usedRect/行投影入口的门禁
├─ Gates/selftest.sh                # 门禁自检（干净 PASS、注入违规 FAIL）
├─ run-tests.sh                     # 真机跑 XCTest（主 App 作 test host）
├─ uninstall-qa.sh                  # 整套移除测试 target + scheme + QA 目录
└─ README.md
```

主 App 的**业务 target 没有加入任何测试源码**。测试 target `MiniClawQATests` 住在
`MiniClaw.xcodeproj`（用 `@testable import MiniClaw`），另有一个共享 `MiniClawQA.xcscheme`。
这是目前唯一的「接缝」。

## 怎么跑（详细工作机制/调用规范见 ../docs/QA.md）

```bash
# 1. 静态门禁（Mac 本机，不连设备）
./QA/Gates/height_gate.sh
./QA/Gates/render_gate.sh
./QA/Gates/selftest.sh   # 临时副本自检：违规必须 FAIL

# 2. 纯逻辑 XCTest（需要真机 + 主 App 作 host）
xcrun devicectl list devices
./QA/run-tests.sh 'platform=iOS,id=<设备UDID>'
```

结果必须看 `TEST SUCCEEDED`；门禁必须两行都是 `PASS`。门禁内所有检查都要求
「有命中且违规为 0」，API 改名导致 grep 空跑时会主动 FAIL，不再假绿。

## 不需要时怎么整套清理

```bash
./QA/uninstall-qa.sh
```

它会用 `xcodeproj` 移除 `MiniClawQATests` target 及 `QA/Tests` 组、删
`MiniClawQA.xcscheme` 和整个 `QA/` 目录。主 App target/源码不受影响。
之后 `xcodebuild -list -project MiniClaw.xcodeproj` 不再出现 QA target/scheme。

## 边界

- 这是**开发期**套件；不新增 App 内 QA 插件，不暴露给模型，不进入 Release。
- 纯逻辑测试不启动 UI、不写入模型数据；host App 以测试方式启动。
- 测的是「同样的输入 → 同样的 Row / 高度 / 偏移」。视觉主观手感仍由唐唐目测。
- 以后加用例先放 `QA/Tests`；如要增加对生产代码的调用点，先确认方向，必要时更新门禁白名单。
