import AppKit
import Foundation
import SwiftUI

/// Bounded in-memory caches (`NSCache`, ~12 MB ceiling) so ProMotion 120Hz pan/zoom and card
/// re-renders never re-parse Markdown, regexes, syntax highlighting, or typeset math.
final class MarkdownRenderCache: @unchecked Sendable {
    static let shared = MarkdownRenderCache()

    private final class BlocksBox: NSObject {
        let blocks: [MDBlock]
        init(_ blocks: [MDBlock]) { self.blocks = blocks }
    }

    private final class AttrBox: NSObject {
        let attributed: AttributedString
        init(_ attributed: AttributedString) { self.attributed = attributed }
    }

    final class MathImageBox: NSObject {
        let image: NSImage
        let size: CGSize
        let ascent: CGFloat
        let descent: CGFloat
        init(image: NSImage, size: CGSize, ascent: CGFloat, descent: CGFloat) {
            self.image = image
            self.size = size
            self.ascent = ascent
            self.descent = descent
        }
    }

    private let blockCache: NSCache<NSString, BlocksBox> = {
        let c = NSCache<NSString, BlocksBox>()
        c.countLimit = 400
        c.totalCostLimit = 3 * 1024 * 1024
        return c
    }()

    private let inlineCache: NSCache<NSString, AttrBox> = {
        let c = NSCache<NSString, AttrBox>()
        c.countLimit = 2500
        c.totalCostLimit = 3 * 1024 * 1024
        return c
    }()

    private let codeCache: NSCache<NSString, AttrBox> = {
        let c = NSCache<NSString, AttrBox>()
        c.countLimit = 600
        c.totalCostLimit = 3 * 1024 * 1024
        return c
    }()

    private let mathCache: NSCache<NSString, MathImageBox> = {
        let c = NSCache<NSString, MathImageBox>()
        c.countLimit = 500
        c.totalCostLimit = 3 * 1024 * 1024
        return c
    }()

    private init() {}

    func parsedBlocks(for markdown: String) -> [MDBlock] {
        let key = markdown as NSString
        if let hit = blockCache.object(forKey: key) { return hit.blocks }
        let parsed = MarkdownParser.parse(markdown)
        blockCache.setObject(BlocksBox(parsed), forKey: key, cost: max(1, markdown.utf8.count))
        return parsed
    }

    func inlineAttributed(_ source: String, size: CGFloat, workspace: String?,
                          indexVersion: Int = 0, isDark: Bool = true) -> AttributedString {
        let key = "\(Int((size * 10).rounded()))|\(isDark ? 1 : 0)|\(indexVersion)|\(workspace ?? "")|\(source)" as NSString
        if let hit = inlineCache.object(forKey: key) { return hit.attributed }
        let rendered = InlineMarkdown.renderUncached(source, size: size, workspace: workspace)
        inlineCache.setObject(AttrBox(rendered), forKey: key, cost: max(1, source.utf8.count * 2))
        return rendered
    }

    func highlightedCode(_ code: String, language: String?) -> AttributedString {
        let lang = language ?? ""
        let key = "\(lang)\0\(code)" as NSString
        if let hit = codeCache.object(forKey: key) { return hit.attributed }
        let highlighted = SyntaxHighlighter.highlight(code, language: language)
        codeCache.setObject(AttrBox(highlighted), forKey: key, cost: max(1, code.utf8.count * 2))
        return highlighted
    }

    func cachedMath(key: String) -> MathImageBox? {
        mathCache.object(forKey: key as NSString)
    }

    func storeMath(_ box: MathImageBox, forKey key: String) {
        let pxCost = Int(box.size.width * box.size.height * 16)
        mathCache.setObject(box, forKey: key as NSString, cost: max(64, pxCost))
    }

    func clearAll() {
        blockCache.removeAllObjects()
        inlineCache.removeAllObjects()
        codeCache.removeAllObjects()
        mathCache.removeAllObjects()
    }
}
