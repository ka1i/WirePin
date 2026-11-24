import AppKit
import SwiftUI
import WirePinCore

struct LogTextView: NSViewRepresentable {
    let entries: [LogEntry]

    func makeNSView(context: Context) -> LogScrollView { LogScrollView() }
    func updateNSView(_ view: LogScrollView, context: Context) { view.setEntries(entries) }
}

final class LogScrollView: NSScrollView {
    private struct RecordSpan {
        let id: UUID
        let range: NSRange
    }
    private struct CharacterAnchor {
        let recordID: UUID
        let offset: Int
    }
    private struct ReadingAnchor {
        let character: CharacterAnchor
        let verticalOffset: CGFloat
    }
    private var spans: [RecordSpan] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        borderType = .noBorder

        let text = NSTextView(frame: bounds)
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        text.textColor = .labelColor
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.textContainer?.lineFragmentPadding = 0
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = true
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 1
        text.defaultParagraphStyle = paragraph
        text.setAccessibilityLabel("WirePin、Helper 与 WireGuard 合并日志，最新内容在顶部，只读纯文本")
        text.setAccessibilityIdentifier("workspace.logs.text")
        documentView = text
        setAccessibilityIdentifier("workspace.logs.content")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setEntries(_ entries: [LogEntry]) {
        guard let view = documentView as? NSTextView else { return }
        var updatedSpans: [RecordSpan] = []
        var text = ""
        var offset = 0
        for (index, entry) in entries.enumerated() {
            // The separator belongs to the preceding record, including whole-line selections.
            let line = entry.line + (index + 1 < entries.count ? "\n" : "")
            let length = line.utf16.count
            updatedSpans.append(RecordSpan(id: entry.id, range: NSRange(location: offset, length: length)))
            text += line
            offset += length
        }
        guard view.string != text else { spans = updatedSpans; return }
        let old = view.string as NSString
        let origin = contentView.bounds.origin
        let reading = readingAnchor(in: view, origin: origin)
        let selections = view.selectedRanges.compactMap { value -> (CharacterAnchor, CharacterAnchor, String)? in
            let range = value.rangeValue
            guard range.length > 0, NSMaxRange(range) <= old.length,
                  let first = anchor(at: range.location), let last = anchor(at: NSMaxRange(range) - 1) else { return nil }
            return (first, last, old.substring(with: range))
        }

        view.string = text
        let previousSize = contentSize
        layoutLog()
        // Legacy scrollbars change the available size after text measurement.
        tile()
        if contentSize != previousSize { layoutLog() }
        spans = updatedSpans
        let updated = text as NSString
        let ranges = selections.compactMap { first, last, selectedText -> NSValue? in
            guard let start = location(of: first), let end = location(of: last), start <= end else { return nil }
            let range = NSRange(location: start, length: end - start + 1)
            // If records were inserted inside a selection, do not silently select the new content too.
            guard updated.substring(with: range) == selectedText else { return nil }
            return NSValue(range: range)
        }
        view.selectedRanges = ranges.isEmpty ? [NSValue(range: NSRange(location: 0, length: 0))] : ranges

        // Record identity keeps repeated diagnostic lines anchored to the same event.
        var restored = origin
        if origin.y <= 1 {
            restored.y = 0
        } else if let reading, let index = location(of: reading.character), let y = characterY(index, in: view) {
            restored.y = y + reading.verticalOffset
        }
        contentView.scroll(to: NSPoint(
            x: max(0, min(restored.x, view.frame.width - contentSize.width)),
            y: max(0, min(restored.y, view.frame.height - contentSize.height))))
        reflectScrolledClipView(contentView)
    }

    override func layout() {
        super.layout()
        layoutLog()
    }

    private func layoutLog() {
        guard let text = documentView as? NSTextView,
              let container = text.textContainer, let manager = text.layoutManager else { return }
        guard contentSize.width > 0 else { return }
        text.minSize = NSSize(width: 0, height: contentSize.height)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let size = NSSize(
            width: max(contentSize.width, ceil(used.maxX + text.textContainerInset.width * 2)),
            height: max(contentSize.height, ceil(used.maxY + text.textContainerInset.height * 2)))
        if text.frame.size != size { text.setFrameSize(size) }
    }

    private func anchor(at index: Int) -> CharacterAnchor? {
        guard let span = spans.first(where: { NSLocationInRange(index, $0.range) }) else { return nil }
        return CharacterAnchor(recordID: span.id, offset: index - span.range.location)
    }

    private func location(of anchor: CharacterAnchor) -> Int? {
        guard let span = spans.first(where: { $0.id == anchor.recordID }), anchor.offset < span.range.length else { return nil }
        return span.range.location + anchor.offset
    }

    private func readingAnchor(in view: NSTextView, origin: NSPoint) -> ReadingAnchor? {
        guard !view.string.isEmpty else { return nil }
        let index = min(view.characterIndexForInsertion(at: origin), (view.string as NSString).length - 1)
        guard let character = anchor(at: index), let y = characterY(index, in: view) else { return nil }
        return ReadingAnchor(character: character, verticalOffset: origin.y - y)
    }

    private func characterY(_ index: Int, in view: NSTextView) -> CGFloat? {
        guard let manager = view.layoutManager, let container = view.textContainer else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: index)
        return manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).minY + view.textContainerOrigin.y
    }
}
