import XCTest
@testable import LevelTales

final class LaunchRouteTests: XCTestCase {
    func testAvailableModelOpensWelcome() {
        let route = LaunchRoute.resolve(arguments: []) { true }
        XCTAssertEqual(route, .welcome)
    }

    func testUnavailableModelOpensUnsupportedPage() {
        let route = LaunchRoute.resolve(arguments: []) { false }
        XCTAssertEqual(route, .unsupported)
    }

    func testAvailableOverrideOnlyWorksInDebug() {
        let route = LaunchRoute.resolve(arguments: ["--model-available"]) { false }
        #if DEBUG
        XCTAssertEqual(route, .welcome)
        #else
        XCTAssertEqual(route, .unsupported)
        #endif
    }

    func testUnavailableOverrideOnlyWorksInDebug() {
        let route = LaunchRoute.resolve(arguments: ["--model-unavailable"]) { true }
        #if DEBUG
        XCTAssertEqual(route, .unsupported)
        #else
        XCTAssertEqual(route, .welcome)
        #endif
    }

    func testConflictingOverridesUseSystemAvailability() {
        let arguments = ["--model-available", "--model-unavailable"]
        XCTAssertEqual(LaunchRoute.resolve(arguments: arguments) { true }, .welcome)
        XCTAssertEqual(LaunchRoute.resolve(arguments: arguments) { false }, .unsupported)
    }
    func testReadAlongIsDefaultAndLearningCanBeRestored() {
        XCTAssertFalse(ProductScope(arguments: []).learningEnabled)
        XCTAssertTrue(ProductScope(arguments: ["--enable-learning"]).learningEnabled)
    }
}

extension LaunchRouteTests {
    func testLocalPreviewIsExplicitAndNeverOverridesLearningOrLegacy() {
        XCTAssertFalse(ProductScope(arguments: []).localPreview)
        for option in ["--enable-learning", "--legacy-launch"] {
            XCTAssertFalse(ProductScope(arguments: ["--local-preview", option]).localPreview)
        }
        let scope = ProductScope(arguments: ["--local-preview"])
        #if DEBUG
        XCTAssertTrue(scope.localPreview)
        #else
        XCTAssertFalse(scope.localPreview)
        #endif
    }

    func testPreviewDoesNotReuseFamilyLibraryOrListeningLimits() {
        let normal = ProductScope(arguments: [])
        let preview = ProductScope(arguments: ["--local-preview"])
        let key = "readAlong.listening.limit"
        XCTAssertNil(normal.previewLibraryURL)
        XCTAssertEqual(normal.preferenceKey(key), key)
        #if DEBUG
        XCTAssertEqual(preview.previewLibraryURL?.lastPathComponent, "ReadAlongPreview.store")
        XCTAssertNotEqual(normal.preferenceKey(key), preview.preferenceKey(key))
        #else
        XCTAssertNil(preview.previewLibraryURL)
        XCTAssertEqual(preview.preferenceKey(key), key)
        #endif
    }

    #if DEBUG
    func testPreviewUsesOnlyBundledSentencesAndArtAtEveryLength() {
        XCTAssertEqual(ReadAlongBook.bundled.count, 11)
        for source in ReadAlongBook.bundled {
            XCTAssertNil(PreviewStory(source: source, count: 0))
            let separator = source.language == "zh-CN" ? "" : " "
            let original = source.pages.flatMap(\.sentences).joined(separator: separator)
            for length in [6, 8, 12] {
                let draft = PreviewStory(source: source, count: length)
                XCTAssertEqual(draft?.pages.count, length)
                XCTAssertEqual(draft?.pages.map(\.text).joined(separator: separator), original)
                for page in draft?.pages ?? [] {
                    XCTAssertFalse(page.outline.isEmpty)
                    XCTAssertTrue(source.pages.contains { $0.art == page.art && $0.sentences.contains(page.outline) })
                }
            }
        }
    }

    func testPreviewRoleRemovalOnlyResetsBooksUsingThatRole() throws {
        var cast = PreviewCast()
        let a = UUID(), b = UUID()
        cast.select("father", for: a)
        XCTAssertNil(cast.selections[a])
        cast.enable("mother")
        cast.enable("father")
        cast.enable("father")
        XCTAssertEqual(cast.roles.count, 2)
        cast.select("mother", for: a)
        cast.select("father", for: b)
        cast.remove("mother")
        let restored = try JSONDecoder().decode(PreviewCast.self, from: JSONEncoder().encode(cast))
        XCTAssertNil(restored.selections[a])
        XCTAssertEqual(restored.selections[b], "father")
    }
    #endif
}
