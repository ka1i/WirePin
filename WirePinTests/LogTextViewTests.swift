import AppKit
import XCTest
import WirePinCore
@testable import WirePin

final class LogTextViewTests: XCTestCase {
    @MainActor
    func testPrependingLogsPreservesSelectedUnicodeTextAndReadingPosition() throws {
        let scroll = LogScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        scroll.scrollerStyle = .legacy
        let entries = records(count: 160)
        scroll.setEntries(entries)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        let original = text.string as NSString
        let recordStart = original.range(of: "1970-01-01T00:01:20Z").location
        let selection = original.range(of: "重复输出 🧭", range: NSRange(location: recordStart, length: original.length - recordStart))
        text.setSelectedRange(selection)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 600))
        scroll.reflectScrolledClipView(scroll.contentView)
        let visible = visibleLine(in: scroll, text: text)
        let origin = scroll.contentView.bounds.origin.y
        let added = records(count: 2, startingAt: 1000)
        let addedLength = (added.map(\.line).joined(separator: "\n") as NSString).length + 1

        // Keep a bounded history: the old tail disappears as new records arrive.
        scroll.setEntries(added + entries.dropLast(2))

        XCTAssertEqual(text.selectedRange(), NSRange(location: selection.location + addedLength, length: selection.length))
        XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), "重复输出 🧭")
        XCTAssertEqual(visibleLine(in: scroll, text: text), visible)
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, origin)
    }

    @MainActor
    func testPrependingLogsPreservesASelectionIncludingTheRecordSeparator() throws {
        let scroll = LogScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        let entries = records(count: 3)
        scroll.setEntries(entries)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        let selection = (text.string as NSString).range(of: "记录 0\n")
        text.setSelectedRange(selection)
        let added = records(count: 1, startingAt: 1000)

        scroll.setEntries(added + entries)

        XCTAssertEqual(text.selectedRange(), NSRange(location: selection.location + (added[0].line as NSString).length + 1,
                                                     length: selection.length))
        XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), "记录 0\n")
    }

    @MainActor
    func testAnUnchangedSnapshotDoesNotResetTheSelectionOrScrollPosition() throws {
        let scroll = LogScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        let entries = records(count: 100)
        scroll.setEntries(entries)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        let selection = (text.string as NSString).range(of: "重复输出 🧭")
        text.setSelectedRange(selection)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))
        let origin = scroll.contentView.bounds.origin

        scroll.setEntries(entries)

        XCTAssertEqual(text.selectedRange(), selection)
        XCTAssertEqual(scroll.contentView.bounds.origin, origin)
    }

    @MainActor
    func testLongLinesRemainReadableThroughHorizontalScrolling() throws {
        let scroll = LogScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 100))
        let diagnostic = CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1, durationMilliseconds: 1,
            standardError: String(repeating: "长日志内容 0123456789 ", count: 100))
        scroll.setEntries([LogEntry(source: .wireguard, event: .commandCompleted, diagnostic: diagnostic)])
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        let wideHeight = text.frame.height
        let documentWidth = text.frame.width

        scroll.setFrameSize(NSSize(width: 300, height: 100))
        scroll.layout()

        XCTAssertEqual(text.frame.height, wideHeight)
        XCTAssertEqual(text.frame.width, documentWidth)
        XCTAssertGreaterThan(text.frame.width, scroll.contentSize.width)
        XCTAssertTrue(scroll.hasHorizontalScroller)
        XCTAssertFalse(text.isEditable)
        XCTAssertTrue(text.isSelectable)
    }

    @MainActor
    func testClearingLogsDropsAnObsoleteSelectionAndReturnsToTheTop() throws {
        let scroll = LogScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        scroll.scrollerStyle = .overlay
        scroll.setEntries(records(count: 100))
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        text.setSelectedRange((text.string as NSString).range(of: "重复输出 🧭"))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))

        scroll.setEntries([])

        XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertEqual(scroll.contentView.bounds.origin.y, 0)
    }

    private func records(count: Int, startingAt first: Int = 0) -> [LogEntry] {
        (first..<(first + count)).map { index in
            LogEntry(date: Date(timeIntervalSince1970: Double(index)), source: .helper, event: .commandCompleted,
                diagnostic: CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1, durationMilliseconds: 1,
                    standardOutput: "重复输出 🧭", standardError: "记录 \(index)"))
        }
    }

    @MainActor
    private func visibleLine(in scroll: NSScrollView, text: NSTextView) -> String {
        let point = text.convert(scroll.contentView.bounds.origin, from: scroll.contentView)
        let index = min(text.characterIndexForInsertion(at: point), (text.string as NSString).length - 1)
        return (text.string as NSString).substring(with: (text.string as NSString).lineRange(for: NSRange(location: index, length: 0)))
    }
}
