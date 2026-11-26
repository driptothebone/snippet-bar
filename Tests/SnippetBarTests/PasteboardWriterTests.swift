import AppKit
import XCTest
@testable import SnippetBar

@MainActor
final class PasteboardWriterTests: XCTestCase {
    func testTemporaryPasteRestoresAllOriginalTypes() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let custom = NSPasteboard.PasteboardType("com.example.original")
        let item = NSPasteboardItem()
        item.setString("original", forType: .string)
        item.setData(Data([1, 2, 3]), forType: custom)
        pasteboard.writeObjects([item])
        try await PasteboardWriter.paste("temporary", to: pasteboard, post: {
            XCTAssertEqual(pasteboard.string(forType: .string), "temporary")
            XCTAssertTrue(pasteboard.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
        }, wait: {})
        XCTAssertEqual(pasteboard.string(forType: .string), "original")
        XCTAssertEqual(pasteboard.data(forType: custom), Data([1, 2, 3]))
    }

    func testTemporaryPasteDoesNotOverwriteNewClipboardOwner() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        PasteboardWriter.write("original", to: pasteboard)
        try await PasteboardWriter.paste("temporary", to: pasteboard, post: {}, wait: {
            PasteboardWriter.write("new user copy", to: pasteboard)
        })
        XCTAssertEqual(pasteboard.string(forType: .string), "new user copy")
    }

    func testTemporaryPasteRefusesConcealedClipboardWithoutChangingIt() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        PasteboardWriter.write("private original", to: pasteboard)
        pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        let changeCount = pasteboard.changeCount
        do {
            try await PasteboardWriter.paste("temporary", to: pasteboard, post: { XCTFail("Must not paste") }, wait: {})
            XCTFail("Must refuse concealed clipboard")
        } catch {}
        XCTAssertEqual(pasteboard.changeCount, changeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), "private original")
    }

    func testTemporaryPasteRestoresAfterCancellation() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        PasteboardWriter.write("original", to: pasteboard)
        do {
            try await PasteboardWriter.paste("temporary", to: pasteboard, post: {}, wait: { throw CancellationError() })
            XCTFail("Expected cancellation")
        } catch is CancellationError {} catch { XCTFail("Unexpected error") }
        XCTAssertEqual(pasteboard.string(forType: .string), "original")
    }

    func testTemporaryPasteRefusesOversizedClipboardWithoutChangingIt() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setData(Data(repeating: 1, count: 4 * 1024 * 1024 + 1), forType: .init("com.example.large"))
        let changeCount = pasteboard.changeCount
        do {
            try await PasteboardWriter.paste("temporary", to: pasteboard, post: { XCTFail("Must not paste") }, wait: {})
            XCTFail("Must refuse oversized clipboard")
        } catch {}
        XCTAssertEqual(pasteboard.changeCount, changeCount)
    }

    func testTemporaryPasteRestoresMultipleNonTextItems() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let representations: [[NSPasteboard.PasteboardType: Data]] = [
            [.rtf: Data(#"{\rtf1 original}"#.utf8), .png: Data([137, 80, 78, 71])],
            [.fileURL: Data("file:///example/fixture.txt".utf8)]
        ]
        let items = representations.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        }
        XCTAssertTrue(pasteboard.writeObjects(items))
        try await PasteboardWriter.paste("👨‍👩‍👧‍👦 café 日本語", to: pasteboard, post: {}, wait: {})
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 2)
        for (item, types) in zip(pasteboard.pasteboardItems ?? [], representations) {
            for (type, data) in types { XCTAssertEqual(item.data(forType: type), data) }
        }
    }

    func testOverlappingPasteIsRefusedAndFirstPasteRestoresOriginal() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        PasteboardWriter.write("original", to: pasteboard)
        try await PasteboardWriter.paste("first", to: pasteboard, post: {}, wait: {
            do {
                try await PasteboardWriter.paste("second", to: pasteboard, post: { XCTFail("No nested paste") }, wait: {})
                XCTFail("Must refuse overlapping temporary owner")
            } catch {}
            XCTAssertEqual(pasteboard.string(forType: .string), "first")
        })
        XCTAssertEqual(pasteboard.string(forType: .string), "original")
    }

    func testEmptyClipboardIsRestoredAfterPostFailure() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        do {
            try await PasteboardWriter.paste("temporary", to: pasteboard, post: { throw SnippetMacroError.noFocusedTarget }, wait: { XCTFail("No wait after failed post") })
            XCTFail("Must fail")
        } catch {}
        XCTAssertTrue(pasteboard.pasteboardItems?.isEmpty ?? true)
    }

    func testOrderlyQuitRestoresPendingClipboardBeforeAsyncWaitEnds() async throws {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        PasteboardWriter.write("original", to: pasteboard)
        try await PasteboardWriter.paste("temporary", to: pasteboard, post: {}, wait: {
            SnippetAppDelegate().applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            XCTAssertEqual(pasteboard.string(forType: .string), "original")
            PasteboardWriter.write("new user copy", to: pasteboard)
        })
        XCTAssertEqual(pasteboard.string(forType: .string), "new user copy")
    }

    func testWritesOnlyTheSelectedSnippetBody() {
        let pasteboard = NSPasteboard(name: .init("SnippetBarTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let staleType = NSPasteboard.PasteboardType("com.driptothebone.snippetbar.tests.stale")
        pasteboard.setData(Data("old".utf8), forType: staleType)

        PasteboardWriter.write("new snippet", to: pasteboard)

        XCTAssertEqual(pasteboard.string(forType: .string), "new snippet")
        XCTAssertNil(pasteboard.data(forType: staleType))
    }
}
