import XCTest
@testable import SnippetBar

final class SnippetDocumentTests: XCTestCase {
    func testUnicodeEmojiLargeBodiesAndPythonEscapesRoundTrip() throws {
        let body = String(repeating: "👩🏽‍💻e\u{301}日本語\n\0", count: 16_384)
        var document = SnippetDocument(categories: [])
        try document.addSnippet(category: "例 🧩", name: "café", body: body)
        let decoded = try SnippetDocument.decode(document.encode())
        XCTAssertEqual(decoded, document)
        XCTAssertEqual(decoded.categories[0].snippets[0].body.unicodeScalars.map(\.value), body.unicodeScalars.map(\.value))
        let legacy = try SnippetDocument.decode(Data(#"{"Legacy":{"emoji":"\ud83d\ude03"}}"#.utf8))
        XCTAssertEqual(legacy.categories[0].snippets[0].body, "😃")
    }

    func testInvalidExecuteCannotBeSavedOrPublishedByMutation() throws {
        for action: SnippetDocument.Action in [
            .execute(executable: "", arguments: []),
            .execute(executable: "relative", arguments: []),
            .execute(executable: "/bin/echo", arguments: ["bad\0argument"])
        ] {
            var document = SnippetDocument(categories: [.init(name: "C", snippets: [.init(name: "n", body: "original")])])
            let original = document
            XCTAssertThrowsError(try document.addSnippet(category: "C", name: "bad", body: "text", action: action))
            XCTAssertEqual(document, original)
            document = original
            XCTAssertThrowsError(try document.updateSnippet(category: "C", originalName: "n", newCategory: "C", newName: "n", body: "text", action: action))
            XCTAssertEqual(document, original)
            let invalid = SnippetDocument(categories: [.init(name: "C", snippets: [.init(name: "n", body: "text", action: action)])])
            XCTAssertThrowsError(try invalid.encode())
        }
    }

    func testMacroParserRejectsTrailingCommasAndDiscardedFields() {
        for invalid in [
            #"{"C":{"n":{"body":"text","action":"paste",}}}"#,
            #"{"C":{"n":{"body":"text","action":"execute","executable":"/bin/echo","arguments":["text",]}}}"#,
            #"{"C":{"n":{"body":"text","action":"paste","extra":"lost"}}}"#,
            #"{"C":{"n":{"body":"text","action":"paste","executable":"/bin/echo"}}}"#,
            #"{"C":{"n":{"body":"text","action":"execute","executable":"relative","arguments":[]}}}"#
        ] {
            XCTAssertThrowsError(try SnippetDocument.decode(Data(invalid.utf8)), invalid)
        }
    }

    func testEmptyObjectRequiresOnlyJSONWhitespaceAfterRoot() throws {
        XCTAssertEqual(try SnippetDocument.decode(Data("{}".utf8)), SnippetDocument(categories: []))
        XCTAssertEqual(
            try SnippetDocument.decode(Data("{} \t\n\r".utf8)),
            SnippetDocument(categories: [])
        )

        XCTAssertThrowsError(try SnippetDocument.decode(Data("{} trailing".utf8))) {
            XCTAssertEqual($0 as? SnippetDocumentError, .trailingContent(offset: 3))
        }
    }

    func testParserRejectsNonJSONWhitespaceAndMalformedRootShapes() throws {
        let invalidDocuments = [
            "",
            "{\u{00A0}\"Category\":{}}",
            "\"root string\"",
            #"{"C":{"n":"bad\q"}}"#,
        ]

        for invalid in invalidDocuments {
            XCTAssertThrowsError(try SnippetDocument.decode(Data(invalid.utf8)), "Unexpectedly accepted: \(invalid)")
        }
    }

    func testParserRejectsDuplicateCategoryAndSnippetKeys() throws {
        XCTAssertThrowsError(try SnippetDocument.decode(Data(#"{"C":{},"C":{}}"#.utf8))) {
            XCTAssertEqual($0 as? SnippetDocumentError, .duplicateCategory("C"))
        }
        XCTAssertThrowsError(try SnippetDocument.decode(Data(#"{"C":{"n":"a","n":"b"}}"#.utf8))) {
            XCTAssertEqual($0 as? SnippetDocumentError, .duplicateSnippet(category: "C", name: "n"))
        }
    }

    func testDecodesLegacyObjectFormatWithoutLosingOrder() throws {
        let data = Data(#"{"Second":{"B":"two","A":"one"},"First":{"Quote":"say \"hi\"","Line":"a\nb"}}"#.utf8)

        let document = try SnippetDocument.decode(data)

        XCTAssertEqual(document.categories.map(\.name), ["Second", "First"])
        XCTAssertEqual(document.categories[0].snippets.map(\.name), ["B", "A"])
        XCTAssertEqual(document.categories[1].snippets.map(\.body), ["say \"hi\"", "a\nb"])
    }

    func testEncodingRoundTripsLegacyFormatAndOrder() throws {
        let original = SnippetDocument(categories: [
            .init(name: "Zed", snippets: [.init(name: "quote", body: "say \"hi\"")]),
            .init(name: "Alpha", snippets: [.init(name: "line", body: "a\nb")]),
        ])

        let encoded = try original.encode()
        let decoded = try SnippetDocument.decode(encoded)

        XCTAssertEqual(decoded, original)
        XCTAssertLessThan(
            try XCTUnwrap(String(data: encoded, encoding: .utf8)?.range(of: "\"Zed\"")?.lowerBound),
            try XCTUnwrap(String(data: encoded, encoding: .utf8)?.range(of: "\"Alpha\"")?.lowerBound)
        )
    }

    func testAddingDuplicateSnippetDoesNotChangeDocument() throws {
        var document = SnippetDocument(categories: [
            .init(name: "Git", snippets: [.init(name: "status", body: "git status")]),
        ])
        let original = document

        XCTAssertThrowsError(try document.addSnippet(category: "Git", name: "status", body: "different")) {
            XCTAssertEqual($0 as? SnippetMutationError, .duplicateSnippet(category: "Git", name: "status"))
        }
        XCTAssertEqual(document, original)
    }

    func testAddTrimsNamesAndRejectsBlankFields() throws {
        var document = SnippetDocument(categories: [])

        try document.addSnippet(category: "  Git  ", name: "  status  ", body: "git status")
        XCTAssertEqual(document.categories, [
            .init(name: "Git", snippets: [.init(name: "status", body: "git status")]),
        ])

        XCTAssertThrowsError(try document.addSnippet(category: " ", name: "name", body: "body")) {
            XCTAssertEqual($0 as? SnippetMutationError, .emptyCategory)
        }
        XCTAssertThrowsError(try document.addSnippet(category: "Git", name: " ", body: "body")) {
            XCTAssertEqual($0 as? SnippetMutationError, .emptyName)
        }
        XCTAssertThrowsError(try document.addSnippet(category: "Git", name: "name", body: "")) {
            XCTAssertEqual($0 as? SnippetMutationError, .emptyBody)
        }
    }

    func testRenameCollisionDoesNotDeleteEitherSnippet() throws {
        var document = SnippetDocument(categories: [
            .init(name: "Git", snippets: [
                .init(name: "status", body: "git status"),
                .init(name: "log", body: "git log"),
            ]),
        ])
        let original = document

        XCTAssertThrowsError(
            try document.updateSnippet(category: "Git", originalName: "status", newCategory: "Git", newName: "log", body: "changed")
        ) {
            XCTAssertEqual($0 as? SnippetMutationError, .duplicateSnippet(category: "Git", name: "log"))
        }
        XCTAssertEqual(document, original)
    }

    func testBodyEditAndRenameKeepSnippetAtItsExistingIndex() throws {
        var document = SnippetDocument(categories: [
            .init(name: "Git", snippets: [
                .init(name: "first", body: "one"),
                .init(name: "second", body: "two"),
                .init(name: "third", body: "three"),
            ]),
        ])

        try document.updateSnippet(
            category: "Git",
            originalName: "first",
            newCategory: "Git",
            newName: "renamed",
            body: "updated"
        )
        try document.updateSnippet(
            category: "Git",
            originalName: "second",
            newCategory: "Git",
            newName: "second",
            body: "body-only update"
        )

        XCTAssertEqual(document.categories[0].snippets, [
            .init(name: "renamed", body: "updated"),
            .init(name: "second", body: "body-only update"),
            .init(name: "third", body: "three"),
        ])
    }

    func testMoveAppendsToExistingDestinationWithoutReorderingUnaffectedItems() throws {
        var document = SnippetDocument(categories: [
            .init(name: "Source", snippets: [
                .init(name: "before", body: "one"),
                .init(name: "stay", body: "two"),
            ]),
            .init(name: "Destination", snippets: [
                .init(name: "existing", body: "three"),
            ]),
            .init(name: "Unaffected", snippets: [.init(name: "fixed", body: "four")]),
        ])

        try document.updateSnippet(
            category: "Source",
            originalName: "before",
            newCategory: "Destination",
            newName: "after",
            body: "updated"
        )

        XCTAssertEqual(document.categories.map(\.name), ["Source", "Destination", "Unaffected"])
        XCTAssertEqual(document.categories[0].snippets.map(\.name), ["stay"])
        XCTAssertEqual(document.categories[1].snippets.map(\.name), ["existing", "after"])
        XCTAssertEqual(document.categories[2].snippets.map(\.name), ["fixed"])
    }

    func testCrossCategoryCollisionLeavesDocumentUnchanged() throws {
        var document = SnippetDocument(categories: [
            .init(name: "Source", snippets: [.init(name: "move", body: "one")]),
            .init(name: "Destination", snippets: [.init(name: "taken", body: "two")]),
        ])
        let original = document

        XCTAssertThrowsError(
            try document.updateSnippet(
                category: "Source",
                originalName: "move",
                newCategory: "Destination",
                newName: "taken",
                body: "changed"
            )
        ) {
            XCTAssertEqual(
                $0 as? SnippetMutationError,
                .duplicateSnippet(category: "Destination", name: "taken")
            )
        }
        XCTAssertEqual(document, original)
    }

    func testUpdateCanMoveSnippetAndDeleteRemovesEmptyCategory() throws {
        var document = SnippetDocument(categories: [
            .init(name: "Old", snippets: [.init(name: "before", body: "one")]),
            .init(name: "Keep", snippets: [.init(name: "stay", body: "two")]),
        ])

        try document.updateSnippet(category: "Old", originalName: "before", newCategory: "New", newName: "after", body: "updated")
        XCTAssertEqual(document.categories.map(\.name), ["Keep", "New"])
        XCTAssertEqual(document.categories[1].snippets, [.init(name: "after", body: "updated")])

        try document.deleteSnippet(category: "New", name: "after")
        XCTAssertEqual(document.categories.map(\.name), ["Keep"])
    }
}
