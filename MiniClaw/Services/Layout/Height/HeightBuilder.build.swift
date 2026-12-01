//
//  HeightBuilder.build.swift
//  MiniClaw
//
//  [R2 · 2026-12-01] 唯一的"整表构建"纯函数。
//
//  为什么测量要以闭包注入：`HeightEngine` 依赖 UIKit，而这一层要能在 Mac 上
//  用 swiftc 离线复算（tools/height-table-check）。把测量作为参数传进来，
//  本文件就只依赖 Foundation/CoreGraphics —— 结构可离线验，测量由 app 注入。
//

import Foundation
import CoreGraphics

/// 参与整表构建的最小行描述（不依赖 MessageListItem，便于离线编译）。
struct HeightBuildItem {
    let id: String
    let content: NSAttributedString?

    init(id: String, content: NSAttributedString?) {
        self.id = id
        self.content = content
    }
}

enum HeightBuilderCore {

    /// 无 attr 的行使用的常量（集中一处，别散落）。
    static func constant(forID id: String) -> CGFloat {
        if id.hasPrefix("h:") { return 28 }      // 头部
        if id.hasPrefix("f:") { return 4 }       // 尾部
        if id.hasPrefix("w:") { return 48 }      // 用户气泡
        return 44                                 // 其它（工具块、附件）
    }

    /// 整表构建：纯函数，不读全局、不写 store、不碰 layout。
    /// - Parameter measure: 真实测量（app 里传 HeightEngine；离线校验传假实现）
    static func build(items: [HeightBuildItem],
                      width: CGFloat,
                      measure: (NSAttributedString, CGFloat) -> CGFloat) -> HeightTable {
        var ids: [String] = []
        var heights: [CGFloat] = []
        ids.reserveCapacity(items.count)
        heights.reserveCapacity(items.count)
        for it in items {
            ids.append(it.id)
            if let c = it.content, c.length > 0 {
                heights.append(measure(c, width))
            } else {
                heights.append(constant(forID: it.id))
            }
        }
        return HeightTable(ids: ids, heights: heights)
    }
}
