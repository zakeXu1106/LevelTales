import CryptoKit
import Foundation
import XCTest
@testable import LevelTales

final class ReadAlongTests: XCTestCase {
    func testFullRaceSharesOneTileButHasIndependentPagesAndTracks() throws {
        let version = try XCTUnwrap(ReadAlongBook.fullRaceVersion)
        let story = try XCTUnwrap(ReadAlongBook.title(version))
        let quick = try XCTUnwrap(ReadAlongBook.trialVersion)
        XCTAssertNotEqual(version, quick)
        XCTAssertEqual(ReadAlongBook.shelfVersion(for: version), quick)
        XCTAssertTrue(ReadAlongCatalogAccess.permits(version, bundled: true, signedIn: false))
        XCTAssertEqual(ReadAlongBook.title(quick)?.pages.count, 12)
        XCTAssertEqual(story.pages.count, 16)
        XCTAssertEqual(Set(story.pages.map(\.art)).count, 16)
        for page in story.pages { XCTAssertNotNil(ReadAlongBook.media(page.art)) }
        let editions = ReadAlongApprovedAudio.BookDefault.editions(version: version, months: 36)
        XCTAssertEqual(editions.map(\.voice), ["longhuhu_v3", "longjielidou_v3"])
        for edition in editions {
            XCTAssertEqual(edition.tracks.count, 16)
            let seconds = edition.tracks.reduce(0.0) { $0 + $1.1.seconds }
            XCTAssertTrue((337.0...341.0).contains(seconds))
        }
    }

    func testPageLeadScalesWithRefreshRate() {
        XCTAssertEqual(ReadAlongTimeline.pageLead(framesPerSecond: 60), .seconds(2.0 / 60))
        XCTAssertEqual(ReadAlongTimeline.pageLead(framesPerSecond: 120), .seconds(2.0 / 120))
        XCTAssertEqual(ReadAlongTimeline.pageLead(framesPerSecond: 0), .seconds(2.0 / 60))
    }

    func testAllShelfBooksLoadBothBundledChildVoices() {
        XCTAssertEqual(ReadAlongBook.shelf.count, 4)
        for book in ReadAlongBook.shelf {
            let versions = ReadAlongApprovedAudio.BookDefault.editions(version: book.versionID, months: 24)
            XCTAssertEqual(versions.map(\.voice), ["longhuhu_v3", "longjielidou_v3"], book.title)
            for version in versions {
                XCTAssertEqual(version.tracks.count, book.pages.count, book.title)
            }
        }
    }

    func testBailianTracksAreScopedToTheBookAndRespectAge() throws {
        let id = try XCTUnwrap(ReadAlongBook.trialVersion)
        let tracks = ReadAlongApprovedAudio.BookDefault.editions(version: id, months: 36)
        XCTAssertEqual(tracks.map(\.label), ["女童 · 龙呼呼", "男童 · 龙杰力豆"])
        XCTAssertTrue(ReadAlongApprovedAudio.BookDefault.editions(version: id, months: 23).isEmpty)
        var settings = NarratorSettings()
        settings.pickTrack("longjielidou_v3", version: id)
        let restored = try JSONDecoder().decode(NarratorSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.tracks?[id], "longjielidou_v3")
        XCTAssertNil(restored.tracks?[UUID()])
        settings.pickTrack(nil, version: id)
        XCTAssertNil(settings.tracks?[id])
    }

    func testClayCoverDoesNotReplaceFirstPage() throws {
        let chinese = try XCTUnwrap(ReadAlongBook.classics.first { $0.title == "龟兔赛跑" })
        let english = try XCTUnwrap(ReadAlongBook.classics.first { $0.title == "The Tortoise and the Hare" })
        XCTAssertEqual(chinese.coverURL?.lastPathComponent, "race-cover.png")
        XCTAssertEqual(english.coverURL?.lastPathComponent, "race1.png")
        XCTAssertEqual(chinese.pages.first?.art, "Classics/race1.png")
        XCTAssertEqual(chinese.pages.map(\.art), english.pages.map(\.art))
    }

    func testMixedLanguageSentenceOffsetsUsePlaybackSeconds() {
        XCTAssertEqual(ReadAlongTimeline.sentences("小兔跑了。 Good night! 回家"), ["小兔跑了。", "Good night!", "回家"])
        XCTAssertEqual(ReadAlongTimeline.sentences("Really?! 是的！"), ["Really?!", "是的！"])
        XCTAssertEqual(ReadAlongTimeline.sentence(at: 1.25, starts: [0, 1.25, 2]), 1)
        XCTAssertEqual(ReadAlongTimeline.sentence(at: 9, starts: [0, 1.25, 2]), 2)
        XCTAssertNil(ReadAlongTimeline.sentence(at: .nan, starts: [0, 2]))
        XCTAssertNil(ReadAlongTimeline.sentence(at: 2, starts: [0, 2, 1]))
    }

    func testPlaybackQueueAdvancesInOrderAndStopsAtEnd() {
        let first = UUID()
        let second = UUID()
        var queue = ReadAlongQueue()
        queue.add(first)
        queue.add(first)
        queue.add(second)
        XCTAssertEqual(queue.next(), first)
        XCTAssertEqual(queue.next(), second)
        XCTAssertNil(queue.next())
    }

    func testAudioKeyInvalidatesOnContentOrVoiceChange() {
        let book = UUID()
        let version = UUID()
        let key = ReadAlongAudioKey(book: book, revision: version, voice: "device-v1")
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: book, revision: version, voice: "device-v2"))
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: book, revision: UUID(), voice: "device-v1"))
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: UUID(), revision: version, voice: "device-v1"))
    }
    func testListeningLimitAccumulatesAndResetsOnTheNextLocalDay() throws {
        let name = "read-along-test-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        preferences.set(1, forKey: ReadAlongListeningBudget.limitKey)
        let budget = ReadAlongListeningBudget(preferences: preferences)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(budget.allowed(seconds: 59, at: date, calendar: calendar))
        XCTAssertFalse(budget.allowed(seconds: 1, at: date, calendar: calendar))
        XCTAssertFalse(budget.allowed(at: date, calendar: calendar))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: date))
        XCTAssertTrue(budget.allowed(at: tomorrow, calendar: calendar))
        XCTAssertTrue(budget.allowed(seconds: 59, at: tomorrow, calendar: calendar))
    }
}

extension ReadAlongTests {
    func testPlayerRatesUseTheSameStepsForCachedAndDirectSpeech() {
        XCTAssertEqual(ReadAlongPlaybackRate.allCases.map(\.display), ["0.8×", "1.0×", "1.2×"])
        for language in ["zh-CN", "en-US"] {
            let base = ReadAlongTemporarySpeech.liveRate(language: language, speed: 1)
            for rate in ReadAlongPlaybackRate.allCases {
                XCTAssertEqual(ReadAlongTemporarySpeech.liveRate(language: language, speed: rate.rawValue),
                               base * Float(rate.rawValue), accuracy: 0.001)
            }
            XCTAssertEqual(ReadAlongTemporarySpeech.liveRate(language: language, speed: .nan), base)
        }
    }

    #if DEBUG
    func testClassicsStayInStudioUntilConfirmedAndHaveBothLanguages() throws {
        let books = PreviewStory.classics
        XCTAssertEqual(books.count, 4)
        XCTAssertEqual(Set(books.map(\.versionID)).count, 4)
        XCTAssertTrue(Set(books.map(\.versionID)).isDisjoint(with: ReadAlongBook.bundled.map(\.versionID)))
        XCTAssertEqual(books.filter { $0.language == "zh-CN" }.count, 2)
        XCTAssertEqual(books.filter { $0.language == "en-US" }.count, 2)
        for book in books {
            XCTAssertTrue([6, 12].contains(book.pages.count))
            for page in book.pages { XCTAssertNotNil(ReadAlongBook.media(page.art)) }
        }
    }

    func testNarrationCoversOriginalBooksAllStudioLengthsAndShortPages() throws {
        var verified = Set<Int>()
        func verify(_ pages: [String], language: String) throws {
            let clips = try XCTUnwrap(PreviewNarration.edition(language: language, pages: pages))
            XCTAssertEqual(clips.count, pages.count)
            for (text, clip) in zip(pages, clips) {
                XCTAssertTrue(clip.matches(text))
                if verified.insert(clip.number).inserted {
                    let file = try XCTUnwrap(clip.url)
                    XCTAssertTrue(VerifiedAudioFile.matches(file, digest: clip.sha256))
                }
            }
        }
        for source in ReadAlongBook.bundled + ReadAlongBook.classics.filter({ $0.pages.count == 12 }) {
            let language = source.language
            try verify(source.pages.map { $0.text(language: language) }, language: language)
            for length in [6, 8, 12] {
                let draft = try XCTUnwrap(PreviewStory(source: source, count: length))
                try verify(draft.pages.map(\.text), language: language)
                try verify(draft.pages.map(\.outline), language: language)
            }
        }
        XCTAssertFalse(verified.isEmpty)
    }

    func testMissingOrEditedPageRequiresExplicitVoiceChoice() throws {
        let source = try XCTUnwrap(ReadAlongBook.bundled.first { $0.title == "The Button Moon" })
        var pages = source.pages.map { $0.text(language: source.language) }
        let clips = try XCTUnwrap(PreviewNarration.edition(language: "en-US", pages: pages))
        XCTAssertEqual(clips[3].starts.count, 2)
        XCTAssertNil(PreviewNarration.edition(language: "zh-CN", pages: pages))
        pages[3] += " New words."
        XCTAssertNil(PreviewNarration.edition(language: "en-US", pages: pages))
        XCTAssertNil(PreviewNarration.edition(language: "en-US", pages: []))
        let invalid = PreviewNarration.Clip(number: 1, seconds: 2, starts: [0, 3], sha256: clips[3].sha256)
        XCTAssertFalse(invalid.matches("First. Second."))
    }
    #endif
}

extension ReadAlongTests {
    func testCuratedShelfShowsOnlySelectedClassics() {
        XCTAssertEqual(ReadAlongBook.shelfVersions.count, 4)
        XCTAssertEqual(Set(ReadAlongBook.inventory.map(\.versionID)).count, 25)
        XCTAssertTrue(ReadAlongCatalogAccess.previewRevisions.isSubset(of: ReadAlongBook.shelfVersions))
        for (locale, expected) in [("en-US", 2), ("zh-CN", 2)] {
            let books = ReadAlongBook.shelf.filter { $0.language == locale }
            XCTAssertEqual(books.count, expected)
            XCTAssertTrue(books.allSatisfy { $0.storyCode == nil })
            for classic in ReadAlongBook.classics where classic.language == locale {
                XCTAssertEqual(books.contains { $0.versionID == classic.versionID }, classic.onShelf != false)
                XCTAssertEqual(ReadAlongBook.title(classic.versionID)?.title, classic.title)
            }
        }
        for book in ReadAlongBook.bundled {
            XCTAssertEqual(ReadAlongBook.title(book.versionID)?.id, book.id)
        }
    }

    func testOriginalRecordingsMatchEveryPageInBothBuilds() throws {
        XCTAssertEqual(ReadAlongBook.recordings.count, 4)
        for entry in ReadAlongBook.recordings {
            let pages = entry.pages.map { $0.text(language: entry.language) }
            let story = ReadAlongApprovedAudio.Story(version: entry.versionID)
            let audio = ListeningAudio(approved: story, pages: pages, usePreview: true)
            XCTAssertTrue(audio.available)
            XCTAssertTrue(audio.title.contains(try XCTUnwrap(entry.reader)))
            XCTAssertEqual(audio.timings?.count, 8)
            for (index, page) in entry.pages.enumerated() {
                XCTAssertNotNil(ReadAlongBook.media(page.art))
                let (url, starts) = try XCTUnwrap(audio.track(page: index))
                XCTAssertEqual(url.pathExtension, "mp3")
                XCTAssertEqual(starts.count, ReadAlongTimeline.sentences(pages[index]).count)
                XCTAssertTrue(VerifiedAudioFile.matches(url, digest: try XCTUnwrap(page.sha256)))
            }
            XCTAssertNil(audio.track(page: pages.count))
            XCTAssertNil(audio.track(page: -1))
            let partial = ListeningAudio(approved: story, pages: Array(pages.dropLast()), usePreview: true)
            XCTAssertFalse(partial.available)
            XCTAssertNil(partial.track(page: 0))
            let another = ListeningAudio(approved: .init(version: UUID()), pages: pages, usePreview: true)
            XCTAssertFalse(another.available)
        }
    }
}

extension ReadAlongTests {
    func testCoReadingExcerptStopsAtNextSentenceOrPageEnd() {
        let starts = [0.0, 4.16]
        XCTAssertEqual(ReadAlongTimeline.sentenceRange(0, starts: starts, duration: 7.39), 0..<4.16)
        XCTAssertEqual(ReadAlongTimeline.sentenceRange(1, starts: starts, duration: 7.39), 4.16..<7.39)
        XCTAssertNil(ReadAlongTimeline.sentenceRange(2, starts: starts, duration: 7.39))
        XCTAssertNil(ReadAlongTimeline.sentenceRange(0, starts: [0, 2, 1], duration: 3))
        XCTAssertNil(ReadAlongTimeline.sentenceRange(0, starts: starts, duration: 4))
    }
}

extension ReadAlongTests {
    func testNarratorPriorityAndAgeLimits() {
        var settings = NarratorSettings()
        let adventure = NarrationContext(language: .zh, scene: .daytime, emotion: "adventure", tags: ["勇气"])
        let english = NarrationContext(language: .en, scene: .bedtime, emotion: "family")
        XCTAssertEqual(settings.select(english, months: 11, hasFamily: false, minute: 0, manual: .dad), .bedtime)
        XCTAssertEqual(settings.select(english, months: 11, hasFamily: true, minute: 0), .family)
        XCTAssertEqual(settings.select(english, months: 23, hasFamily: true, minute: 0, segment: .dialogue), .family)
        XCTAssertEqual(settings.select(english, months: 24, hasFamily: true, minute: 0, segment: .question), .child)
        XCTAssertEqual(settings.select(adventure, months: 24, hasFamily: false, minute: 420), .storyDay)
        settings.includeDad = true
        settings.englishFamily = false
        XCTAssertEqual(settings.select(english, months: 24, hasFamily: true, minute: 0), .english)
        XCTAssertEqual(settings.select(adventure, months: 24, hasFamily: false, minute: 1139), .dad)
        XCTAssertEqual(settings.select(adventure, months: 24, hasFamily: false, minute: 1140), .bedtime)
        XCTAssertEqual(settings.select(adventure, months: 24, hasFamily: true, minute: 1140, manual: .storyDay), .storyDay)
        XCTAssertFalse(settings.options(.init(language: .mixed), months: 48, hasFamily: false).contains(.english))
        XCTAssertFalse(settings.options(english, months: 48, hasFamily: false).contains(.child))
        XCTAssertFalse(settings.options(english, months: 48, hasFamily: false).contains(.family))
        settings.start = 500
        settings.end = 700
        XCTAssertTrue(settings.isNight(500))
        XCTAssertFalse(settings.isNight(700))
    }

    func testNarratorPreferencesAreScopedAndResettable() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = NarratorSettings()
        let book = NarrationContext(language: .en, scene: .bedtime)
        settings.choices[book.key] = .english
        settings.accent = .gb
        settings.save(owner: "one", defaults: defaults)
        XCTAssertEqual(NarratorSettings.load(owner: "one", defaults: defaults), settings)
        XCTAssertEqual(NarratorSettings.load(owner: "two", defaults: defaults), NarratorSettings())
        XCTAssertNil(settings.choices[NarrationContext(language: .zh, scene: .bedtime).key])
        XCTAssertNil(settings.choices[NarrationContext(language: .en, scene: .daytime).key])
        XCTAssertEqual(settings.select(book, months: 24, hasFamily: true, minute: 0), .english)
        settings.choices.removeAll()
        XCTAssertEqual(settings.select(book, months: 24, hasFamily: true, minute: 0), .family)
        XCTAssertEqual(NarrationVariant(role: .english, accent: .gb).candidates.map(\.key),
                       ["english_native-gb", "english_native-gb-fallback", "bedtime", "bedtime-fallback"])
        XCTAssertEqual(NarrationContext.catalog.count, ReadAlongBook.inventory.count)
        for item in ReadAlongBook.inventory {
            XCTAssertNotNil(NarrationContext.catalog[item.versionID.uuidString.lowercased()])
        }
    }
}

extension ReadAlongTests {
    #if DEBUG
    func testWholePageAuditionsCoverTheShelfAndSeparateAccents() throws {
        var paths = Set<URL>()
        // Validate every previously shipped audition, including archived titles.
        let root = try XCTUnwrap(Bundle.main.resourceURL).appending(path: "StoryVoices/Roles")
        for book in ReadAlongBook.inventory where FileManager.default.fileExists(
            atPath: root.appending(path: book.versionID.uuidString.lowercased()).path) {
            var story = ReadAlongApprovedAudio.Story(version: book.versionID)
            let context = NarrationContext(version: book.versionID, locale: book.language)
            let roles = NarratorSettings().options(context, months: 36, hasFamily: false)
            for role in roles {
                for accent in (role == .english ? [NarratorSettings.Accent.us, .gb] : [.us]) {
                    story.variant = NarrationVariant(role: role, accent: accent)
                    let tracks = try XCTUnwrap(AuditionTrack.edition(story))
                    XCTAssertEqual(tracks.count, book.pages.count)
                    for (url, duration) in tracks {
                        XCTAssertTrue(paths.insert(url).inserted)
                        XCTAssertGreaterThan(duration, 0)
                    }
                }
            }
        }
        XCTAssertEqual(paths.count, 384)
    }
    #endif

    func testMissingTimelineRequiresExplicitPageModeAndMatchingRole() throws {
        let book = try XCTUnwrap(ReadAlongBook.shelf.first)
        var story = ReadAlongApprovedAudio.Story(version: book.versionID)
        story.variant = NarrationVariant(role: .bedtime, accent: .us)
        let digest = String(repeating: "a", count: 64)
        let pages = book.pages.indices.map {
            ReadAlongApprovedAudio.Manifest.Page(number: $0 + 1, starts: [], seconds: 1, sha256: digest, format: "aac")
        }
        var manifest = ReadAlongApprovedAudio.Manifest(versionId: book.versionID, provider: "cosyvoice",
            model: "test", voice: "test", locale: book.language, releaseId: digest, pages: pages)
        manifest.variant = "bedtime"
        XCTAssertFalse(story.accepts(manifest))
        manifest.pageOnly = true
        XCTAssertTrue(story.accepts(manifest))
        manifest.variant = "dad"
        XCTAssertFalse(story.accepts(manifest))
    }
}

extension ReadAlongTests {
    func testBookOnlyNarrationNeedsExactTextAndAllVerifiedPages() throws {
        let race = try XCTUnwrap(ReadAlongBook.classics.first { $0.title == "龟兔赛跑" })
        let other = try XCTUnwrap(ReadAlongBook.classics.first { $0.language == "en-US" })
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data("stubftyp-test".utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let entries = try race.pages.indices.map { index in
            try bytes.write(to: folder.appending(path: "\(index + 1).m4a"))
            return ReadAlongApprovedAudio.Manifest.Page(number: index + 1, starts: [0], seconds: 1.0,
                                                        sha256: digest, format: "aac")
        }
        var manifest = ReadAlongApprovedAudio.Manifest(versionId: race.versionID, provider: "cosyvoice",
            model: "test", voice: "test", locale: race.language, releaseId: digest, pages: entries,
            variant: "book-default", textSHA256: "189823c6ad12ef04428b48eb32c5150496287686738320eafedf1bb10dc83f67",
            displayName: "专属测试音")
        let metadata = folder.appending(path: "manifest.json")
        try JSONEncoder().encode(manifest).write(to: metadata)
        let story = ReadAlongApprovedAudio.Story(version: race.versionID)
        let special = try XCTUnwrap(ReadAlongApprovedAudio.BookDefault.load(story, folder: folder))
        let audio = ListeningAudio(approved: story, pages: [], usePreview: true, bookDefault: special)
        let selection = NarrationResolution(target: .init(role: .bedtime, accent: .us), original: audio)
        XCTAssertEqual(selection.audio.title, "专属测试音")
        XCTAssertEqual(selection.audio.timings?.count, 12)
        XCTAssertEqual(selection.audio.track(page: 11)?.1, [0])
        XCTAssertNil(selection.notice)
        XCTAssertNil(ReadAlongApprovedAudio.BookDefault.load(.init(version: other.versionID), folder: folder))
        manifest.textSHA256 = digest
        try JSONEncoder().encode(manifest).write(to: metadata)
        XCTAssertNil(ReadAlongApprovedAudio.BookDefault.load(story, folder: folder))
        manifest.textSHA256 = "189823c6ad12ef04428b48eb32c5150496287686738320eafedf1bb10dc83f67"
        try JSONEncoder().encode(manifest).write(to: metadata)
        try Data("corrupt".utf8).write(to: folder.appending(path: "12.m4a"))
        XCTAssertNil(ReadAlongApprovedAudio.BookDefault.load(story, folder: folder))
    }
}
