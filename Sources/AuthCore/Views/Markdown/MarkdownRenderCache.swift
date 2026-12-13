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
        c.totalCostLimit = 6 * 1024 * 1024
        return c
    }()

    private var pressureSource: DispatchSourceMemoryPressure?

    private init() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            self?.clearAll()
        }
        src.resume()
        pressureSource = src
    }

    /// Compact deterministic 128-bit FNV/SplitMix key + UTF-8 length so large Markdown/code strings
    /// are never retained as duplicate key buffers inside `NSCache`.
    private static func compactKey(seed1: UInt64 = 0, seed2: UInt64 = 0, _ s: String) -> NSString {
        var h1: UInt64 = 0xcbf29ce484222325 ^ seed1
        var h2: UInt64 = 0x9e3779b97f4a7c15 ^ seed2
        var count = 0
        for b in s.utf8 {
            count &+= 1
            h1 ^= UInt64(b)
            h1 &*= 0x100000001b3
            h2 &+= UInt64(b) &+ UInt64(count) &* 0x517cc1b727220a95
            h2 = (h2 ^ (h2 >> 30)) &* 0xbf58476d1ce4e5b9
        }
        return "\(count):\(String(h1, radix: 36)):\(String(h2, radix: 36))" as NSString
    }

    private static func hashString(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 {
            h ^= UInt64(b)
            h &*= 0x100000001b3
        }
        return h
    }

    func parsedBlocks(for markdown: String) -> [MDBlock] {
        let key = Self.compactKey(markdown)
        if let hit = blockCache.object(forKey: key) { return hit.blocks }
        let parsed = MarkdownParser.parse(markdown)
        blockCache.setObject(BlocksBox(parsed), forKey: key, cost: max(1, markdown.utf8.count))
        return parsed
    }

    func inlineAttributed(_ source: String, size: CGFloat, workspace: String?,
                          indexVersion: Int = 0, isDark: Bool = true) -> AttributedString {
        let s1 = UInt64(bitPattern: Int64((size * 10).rounded())) ^ (isDark ? 0x10001 : 0) ^ (UInt64(indexVersion) << 24)
        let s2 = workspace.map(Self.hashString) ?? 0
        let key = Self.compactKey(seed1: s1, seed2: s2, source)
        if let hit = inlineCache.object(forKey: key) { return hit.attributed }
        let rendered = InlineMarkdown.renderUncached(source, size: size, workspace: workspace)
        inlineCache.setObject(AttrBox(rendered), forKey: key, cost: max(1, source.utf8.count * 2))
        return rendered
    }

    func highlightedCode(_ code: String, language: String?) -> AttributedString {
        let langHash = language.map(Self.hashString) ?? 0
        let key = Self.compactKey(seed1: langHash, seed2: 0xfeedfacecafebeef, code)
        if let hit = codeCache.object(forKey: key) { return hit.attributed }
        let highlighted = SyntaxHighlighter.highlight(code, language: language)
        codeCache.setObject(AttrBox(highlighted), forKey: key, cost: max(1, code.utf8.count * 2))
        return highlighted
    }

    func cachedMath(key: String) -> MathImageBox? {
        mathCache.object(forKey: key as NSString)
    }

    func storeMath(_ box: MathImageBox, forKey key: String) {
        let pxCost = Int(box.size.width * box.size.height * 36)
        mathCache.setObject(box, forKey: key as NSString, cost: max(36, pxCost))
    }

    func clearAll() {
        blockCache.removeAllObjects()
        inlineCache.removeAllObjects()
        codeCache.removeAllObjects()
        mathCache.removeAllObjects()
    }
}
