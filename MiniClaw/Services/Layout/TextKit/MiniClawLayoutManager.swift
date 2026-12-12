//
//  MiniClawLayoutManager.swift
//  MiniClaw
//
//  [F50] 从 MarkdownTextView.swift 原样搬出（76 行 NSLayoutManager 子类）。
//  搬到 Layout（PBXFileSystemSynchronizedRootGroup）下，height-dump CLI 可直接复用；
//  逻辑未改，App 侧 import 不变。
//

import UIKit

// MARK: - MiniClawLayoutManager

let nativeVideoExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm"]
final class MiniClawLayoutManager: NSLayoutManager {

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<CGRect>,count rectCount: Int,forCharacterRange charRange: NSRange,color: UIColor) {
        guard let textStorage = self.textStorage else {
            super.fillBackgroundRectArray(rectArray,count: rectCount,forCharacterRange: charRange,color: color)
            return
        }

        var hasInlineCode = false
        if charRange.location+charRange.length <= textStorage.length {
            textStorage.enumerateAttribute(.inlineCodeBackground,in: charRange,options: []) { value,_,_ in
                if value != nil { hasInlineCode = true }
            }
        }

        guard hasInlineCode,let context = UIGraphicsGetCurrentContext() else {
            super.fillBackgroundRectArray(rectArray,count: rectCount,forCharacterRange: charRange,color: color)
            return
        }

        // Same dynamic color as the theme; resolve
        let bgColor = miniClawInlineCodeBackgroundColor.resolvedColor(with: UITraitCollection.current)
        context.saveGState()
        context.setFillColor(bgColor.cgColor)

        let glyphRange = self.glyphRange(forCharacterRange: charRange,actualCharacterRange: nil)

        var lineFragCount = 0
        enumerateLineFragments(forGlyphRange: glyphRange) { _,_,_,_,_ in
            lineFragCount += 1
        }

        for i in 0..<rectCount {
            var rawRect = rectArray[i]
            guard rawRect.width>2 else { continue }

            var hasVisibleText = false
            var correctedOriginY: CGFloat = rawRect.minY
            var correctedHeight: CGFloat = rawRect.height
            enumerateLineFragments(forGlyphRange: glyphRange) { lineFragRect,usedRect,_,lineGlyphRange,_ in
                guard lineFragRect.midY >= rawRect.minY && lineFragRect.midY <= rawRect.maxY else { return }
                let overlapStart = max(glyphRange.location,lineGlyphRange.location)
                let overlapEnd = min(NSMaxRange(glyphRange),NSMaxRange(lineGlyphRange))
                guard overlapEnd>overlapStart else { return }
                let overlapCharRange = self.characterRange(forGlyphRange: NSRange(location: overlapStart,length: overlapEnd-overlapStart),actualGlyphRange: nil)
                guard overlapCharRange.length>0 else { return }
                let overlapText = (textStorage.string as NSString).substring(with: overlapCharRange)
                if !overlapText.trimmingCharacters(in: .whitespaces).isEmpty {
                    hasVisibleText = true
                    if rawRect.height>usedRect.height+2 {
                        correctedOriginY = usedRect.minY
                        correctedHeight = usedRect.height
                    }
                    if lineFragCount == 1 && rawRect.height<usedRect.height*0.8 {
                        correctedOriginY = usedRect.minY
                        correctedHeight = usedRect.height
                    }
                }
            }
            guard hasVisibleText else { continue }

            rawRect = CGRect(x: rawRect.minX,y: correctedOriginY,width: rawRect.width,height: correctedHeight)

            let codeFont = textStorage.attribute(.font,at: charRange.location,effectiveRange: nil) as? UIFont
            let fontLineHeight = codeFont?.lineHeight ?? rawRect.height
            let bgPaddingV: CGFloat = 2 // top + bottom padding inside the pill
            let bgHeight = min(fontLineHeight+bgPaddingV*2,rawRect.height)
            let bgY = rawRect.midY-bgHeight/2-0.5
            let rect = CGRect(x: rawRect.minX-0.5,y: bgY,width: rawRect.width+1,height: bgHeight)
            let path = UIBezierPath(roundedRect: rect,cornerRadius: 5)
            context.addPath(path.cgPath)
        }
        context.fillPath()
        context.restoreGState()
    }
}

// MARK: - MarkdownTextView
