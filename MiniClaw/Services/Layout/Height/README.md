# Height/ — 行高系统唯一实现

**改这里之前先读完这一页。** 行高只有一个真值、一个写入口、一个测量实现；其余路径都是在破坏它。

## 8 条不变量（背下来）

1. 一行只有一个高度，键是 `(itemID, fingerprint, width)`。
2. 指纹 = 内容哈希 + layoutSignature + 附件形态；**不含 streaming**。
3. 测量是 `measure(content, width, layoutSignature)` 的纯函数。
4. 只有 `HeightPipeline` 能写；别的类型编译期写不了。
5. 每次写必带 `cause`，日志能回放到"谁、何时、为什么"。
6. 流式规则靠 `isStreaming` 判断，`isFinal` 一到立即解除。
7. 测量不在主线程、不在 `prepare()` 内。
8. 任何高度变化都必须走位移补偿事务，没有例外路径。

## 两条闸门（按顺序判）

```
if item.isStreaming && !(src == .engine && new >= old) { reject }
if newFP == oldFP {
    if rank(new) < rank(old) { reject }        // 等级只升不降
    if rank(new) == rank(old) && new < old { reject }   // 同级只增
} else {
    accept                                    // 内容变了，旧值不成立
}
```

## 一次事务的时序

```
事务开始：记 offset0、锚点 item、anchorY0
  ├─ 写入…写入…写入（只进 store，不 invalidate）
  ├─ store 内：candidate → committed（手势期只写 candidate）
事务结束：invalidateLayout()
  ├─ offset1 = offset0 + (frame'(anchor).minY − anchorY0)   // 锚点消失则用 ΔAbove
  ├─ clamp 到 [0, maxOff]；原本贴底则保持贴底
  └─ setContentOffset(offset1)   // 每次事务只赋值一次
```

## 三条"别这么干"

- 别在 cell 里存 height（`lastCalcH`、`engineTextHeight` 这类都是历史债，H4 删）。
- 别在 `prepare()` / `sizeForItemAt` 里测量——那里只能读 store。
- 别拿 `sizeThatFits` 当值——长文本上它比实际排版高约 100pt，只能当上限。

## 出问题先看这三个日志

1. `[HeightFallback]` —— 有兜底就有缺口，正常应为 0。
2. `[SettleAnchor]` —— 停手 3 帧后 `applied` 必须为 0，否则光标位置会漂。
3. `[HeightShadow]` —— 影子期用；`cls=unknown` 说明差异归不出类，是真问题。
