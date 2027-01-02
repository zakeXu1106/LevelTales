import Foundation
import XCTest
@testable import LevelTales

final class ReadAlongDiscoveryTests: XCTestCase {
    func testBannerPrioritizesRecentAccessibleProgressAndDeduplicates() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), hidden = UUID()
        let books = [a, b, c, d]
        XCTAssertEqual(ReadAlongHomePresentation.bannerOrder(visible: books, recent: [hidden, b, b, d],
            tonight: [hidden, b, c], daily: a, evening: true), [b, d])
        XCTAssertEqual(ReadAlongHomePresentation.bannerOrder(visible: books, recent: [],
            tonight: [b], daily: d, evening: false), [d, a, b])
        XCTAssertEqual(ReadAlongHomePresentation.bannerOrder(visible: books, recent: [d, c, b, a],
            tonight: [], daily: nil, evening: true), [d, c, b, a])
        XCTAssertEqual(ReadAlongHomePresentation.bannerOrder(visible: [a], recent: [hidden],
            tonight: [], daily: hidden, evening: true), [a])
        XCTAssertTrue(ReadAlongHomePresentation.bannerOrder(visible: [], recent: [hidden],
            tonight: [hidden], daily: hidden, evening: true).isEmpty)
    }

    func testRecentListeningThresholdAndWholePages() {
        XCTAssertFalse(ReadAlongHomePresentation.qualifies(seconds: 9.99, completedPage: false, finishedAudio: false))
        XCTAssertTrue(ReadAlongHomePresentation.qualifies(seconds: 10, completedPage: false, finishedAudio: false))
        XCTAssertTrue(ReadAlongHomePresentation.qualifies(seconds: 3, completedPage: true, finishedAudio: false))
        XCTAssertTrue(ReadAlongHomePresentation.qualifies(seconds: 4, completedPage: false, finishedAudio: true))
    }

    func testRecentCapsFiveAndDoesNotMixRecommendationsOrLengths() throws {
        let full = try XCTUnwrap(ReadAlongBook.fullRaceVersion)
        let quick = try XCTUnwrap(ReadAlongBook.trialVersion)
        let more = (0..<6).map { _ in UUID() }
        let all = [quick, full] + more
        XCTAssertEqual(ReadAlongHomePresentation.bannerOrder(visible: all, recent: all, tonight: [],
            daily: nil, evening: false), [quick] + Array(more.prefix(4)))
        XCTAssertEqual(ReadAlongHomePresentation.bannerOrder(visible: all, recent: [full, quick],
            tonight: more, daily: more.first, evening: true), [full])
    }

    func testHomeCardsDescribePreviewAndBundleBothMascots() {
        XCTAssertEqual(StoryHomeAction.create.spokenLabel(preview: true), "宝贝当主角，专属定制，为宝贝定制一本绘本")
        XCTAssertEqual(StoryHomeAction.family.spokenLabel(preview: true), "爸妈的声音，模拟试听，不在身边，也能说晚安")
        XCTAssertEqual(StoryHomeAction.family.subtitle(preview: false), "不在身边，也能说晚安")
        for pose in ["paint", "moon"] {
            XCTAssertNotNil(ReadAlongBook.media("Mascots/mascot_xiaoya_\(pose).png"))
        }
    }

    func testShelfPromotesContinuingBooksOnceEvenWhenAlsoRecommended() {
        let first = UUID(), next = UUID(), last = UUID(), hidden = UUID()
        let shelf = ReadAlongShelfPlan(visible: [last, next, first, next],
                                      unfinished: [hidden, first, first, next], daily: next)
        XCTAssertEqual(shelf.order, [first, next, last])
        XCTAssertEqual(shelf.badges, [first: .resume, next: .resume])
    }

    func testShelfRecommendationsCannotBypassGuestOrLanguageFilters() {
        let daily = UUID(), other = UUID()
        let visible = ReadAlongShelfPlan(visible: [other, daily], unfinished: [], daily: daily)
        XCTAssertEqual(visible.order, [daily, other])
        XCTAssertEqual(visible.badges[daily], .daily)
        let filtered = ReadAlongShelfPlan(visible: [other], unfinished: [], daily: daily)
        XCTAssertEqual(filtered.order, [other])
        XCTAssertTrue(filtered.badges.isEmpty)
    }

    func testTrialLabelRequiresLoadedAllowanceWithoutBundledNarration() {
        func allowance(_ state: String?, unlocked: Bool = false) -> ReadAlongAllowance {
            ReadAlongAllowance(familyId: UUID(), paid: unlocked, storyLimit: 1, storiesUsed: 0,
                               storiesReserved: nil, voiceLimit: 1, voicesUsed: 0,
                               bundledVoice: unlocked, trialState: state)
        }
        let loading: ReadAlongAllowance? = nil
        XCTAssertNil(loading?.trialLabel)
        XCTAssertEqual(allowance("available").trialLabel, "可免费制作 1 次")
        XCTAssertEqual(allowance("reserved").trialLabel, "制作中")
        XCTAssertEqual(allowance("spent").trialLabel, "已使用")
        XCTAssertEqual(allowance(nil).trialLabel, "请刷新权益")
        XCTAssertNil(allowance("available", unlocked: true).trialLabel)
    }

    func testAgeBandIsStableForSkipAndToddlerBoundaries() {
        XCTAssertEqual(ReadAlongHomePresentation.ageBand(months: nil), "24-47")
        for month in [24, 35, 36, 47] {
            XCTAssertEqual(ReadAlongHomePresentation.ageBand(months: month), "24-47")
        }
        for month in [48, 59] {
            XCTAssertEqual(ReadAlongHomePresentation.ageBand(months: month), "48-71")
        }
    }

    func testPrivateWorksRequireOriginalAccountButLocalBooksSurviveSignOut() {
        XCTAssertFalse(ReadAlongHomePresentation.canAccess(owner: "a", current: nil))
        XCTAssertFalse(ReadAlongHomePresentation.canAccess(owner: "a", current: "b"))
        XCTAssertTrue(ReadAlongHomePresentation.canAccess(owner: "a", current: "a"))
        XCTAssertTrue(ReadAlongHomePresentation.canAccess(owner: nil, current: nil))
    }

    func testRemainingTimeUsesPageOffsetAndPlaybackSpeed() {
        let pages = [12.0, 20, 16]
        XCTAssertEqual(ReadAlongTimeline.remaining(durations: pages, page: 1, position: 6, speed: 1.2), 25)
        XCTAssertEqual(ReadAlongTimeline.remaining(durations: pages, page: 1, position: 6, speed: 0.8), 38)
        XCTAssertEqual(ReadAlongTimeline.remaining(durations: pages, page: 2, position: 22, speed: 1), 0)
        XCTAssertNil(ReadAlongTimeline.remaining(durations: [], page: 1, position: 0, speed: 1))
    }

    func testPlaylistRequiresExplicitSelectionEvenWhenFirstBookMatches() {
        let ids = [UUID(), UUID(), UUID()]
        XCTAssertEqual(ReadAlongHomePresentation.following(playlist: false, tonight: ids), [])
        XCTAssertEqual(ReadAlongHomePresentation.following(playlist: true, tonight: ids), Array(ids.dropFirst()))
    }

    func testGreetingUsesLocalBedtimeAcrossMidnight() {
        XCTAssertEqual(ReadAlongGreeting.at(minute: 10 * 60, bedtime: 20 * 60), .morning)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 16 * 60, bedtime: 20 * 60), .afternoon)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 17 * 60, bedtime: 20 * 60), .evening)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 19 * 60, bedtime: 20 * 60), .bedtime)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 23 * 60 + 45, bedtime: 30), .bedtime)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 10, bedtime: 30), .bedtime)
    }

    func testEveningHomeStartsOneBookAndDaytimeStaysInReadingMode() {
        XCTAssertFalse(ReadAlongHomePresentation.usesBedtime(minute: 16 * 60 + 59, bedtime: 20 * 60))
        XCTAssertFalse(ReadAlongHomePresentation.usesBedtime(minute: 17 * 60, bedtime: 20 * 60))
        XCTAssertFalse(ReadAlongHomePresentation.usesBedtime(minute: 1199, bedtime: 1200))
        XCTAssertTrue(ReadAlongHomePresentation.usesBedtime(minute: 1200, bedtime: 1200))
        XCTAssertFalse(ReadAlongHomePresentation.usesBedtime(minute: 300, bedtime: 1200))
        XCTAssertFalse(ReadAlongHomePresentation.usesBedtime(minute: 1439, bedtime: 30))
        XCTAssertTrue(ReadAlongHomePresentation.usesBedtime(minute: 30, bedtime: 30))
        XCTAssertTrue(ReadAlongHomePresentation.usesBedtime(minute: 1 * 60, bedtime: 20 * 60))
        XCTAssertNil(ReadAlongHomePresentation.bedtimeMinutes(evening: false))
        XCTAssertEqual(ReadAlongHomePresentation.bedtimeMinutes(evening: true), 0)
    }

    func testHomeResumesBeforeTonightPlanAndFiltersUnavailableBooks() {
        let (a, b, c, hidden) = (UUID(), UUID(), UUID(), UUID())
        XCTAssertEqual(ReadAlongHomePresentation.featured(visible: [a, b, c], unfinished: a,
                                                          tonight: [b], daily: c, evening: true), a)
        XCTAssertEqual(ReadAlongHomePresentation.featured(visible: [a, b, c], unfinished: hidden,
                                                          tonight: [hidden, b], daily: c, evening: true), b)
        XCTAssertEqual(ReadAlongHomePresentation.featured(visible: [a, b, c], unfinished: nil,
                                                          tonight: [b], daily: c, evening: false), c)
        XCTAssertNil(ReadAlongHomePresentation.featured(visible: [], unfinished: hidden,
                                                        tonight: [hidden], daily: hidden, evening: true))
    }

    func testCatalogGrantsExactlyThreeGuestClassicsAndFourAfterSignIn() {
        let originals = ReadAlongBook.shelf.map(\.versionID)
        let trial = originals.filter { ReadAlongCatalogAccess.permits($0, bundled: true, signedIn: false) }
        XCTAssertEqual(Set(trial), ReadAlongCatalogAccess.previewRevisions)
        XCTAssertEqual(trial.count, 3)
        XCTAssertEqual(originals.filter { ReadAlongCatalogAccess.permits($0, bundled: true, signedIn: true) }.count, 4)
        XCTAssertTrue(ReadAlongCatalogAccess.permits(UUID(), bundled: false, signedIn: false))
    }

    func testEnglishRandomPoolAndDailyRecommendationIgnoreChineseCandidates() {
        let chinese = ReadAlongEditorial.Candidate(id: UUID(), revision: UUID(), language: .chinese, age: .all)
        let english = ReadAlongEditorial.Candidate(id: UUID(), revision: UUID(), language: .english, age: .all)
        let alternatives = [chinese, english]
        let range = ReadAlongLanguageRange(rawValue: "english")!
        let pool = range.pool(alternatives, languageOf: { $0.language })
        for _ in 1...5 { XCTAssertEqual(pool.randomElement()?.revision, english.revision) }
        let schedule = ReadAlongEditorial()
        XCTAssertEqual(schedule.choose(from: alternatives, age: .all, history: [:], range: range), english.revision)
        XCTAssertNil(schedule.choose(from: [chinese], age: .all, history: [:], range: range))
        XCTAssertEqual(ReadAlongLanguageRange.all.pool(alternatives, languageOf: { $0.language }).count, 2)
    }

    func testTemporaryMandarinSpeechUsesConstrainedRates() {
        XCTAssertEqual(ReadAlongTemporarySpeech.rate(multiplier: 0.8), 0.45)
        XCTAssertEqual(ReadAlongTemporarySpeech.rate(), 0.47)
        XCTAssertEqual(ReadAlongTemporarySpeech.rate(multiplier: 1.2), 0.50)
    }

    func testUnifiedLanguageControlUsesDailyPreferenceThenMigratesLegacyRandomPreference() {
        let suite = "ReadAlongDiscoveryTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ReadAlongLanguageRange.initialValue(preferences: preferences), .all)
        preferences.set("english", forKey: "readAlong.randomLanguageRange")
        XCTAssertEqual(ReadAlongLanguageRange.initialValue(preferences: preferences), .english)
        preferences.set("chinese", forKey: ReadAlongLanguageRange.dailyKey)
        XCTAssertEqual(ReadAlongLanguageRange.initialValue(preferences: preferences), .chinese)
    }

    func testDefaultNarrationRateHasThreeSupportedSteps() {
        XCTAssertEqual(ReadAlongPlaybackRate.allCases.map(\.rawValue), [0.8, 1.0, 1.2])
        XCTAssertEqual(ReadAlongPlaybackRate.allowed(1.25), 1.0)
        XCTAssertEqual(ReadAlongPlaybackRate.allowed(.nan), 1.0)
    }

    func testSwitchingNarratorUsesTheSameSentenceInTheNewTrack() {
        XCTAssertEqual(ReadAlongTimeline.restart(at: 1, starts: [0, 2.9, 5.1]), 2.9)
        XCTAssertEqual(ReadAlongTimeline.restart(at: 1, starts: []), 0)
        let text = "🌙 Good night. Good night."
        let sentences = ReadAlongTimeline.sentences(text)
        XCTAssertEqual(ReadAlongTimeline.utf16Offset(at: 1, sentences: sentences, text: text), "🌙 Good night. ".utf16.count)
    }

    func testLanguageAgeAndVoiceFilters() {
        XCTAssertEqual(ReadAlongLanguage(locale: "zh-Hant"), .chinese)
        XCTAssertEqual(ReadAlongTopic(category: "动物朋友的睡前故事"), .bedtime)
        XCTAssertTrue(ReadAlongAgeFilter.younger.matches(minimum: 24, maximum: 71))
        XCTAssertFalse(ReadAlongAgeFilter.older.matches(minimum: 0, maximum: 35))
        XCTAssertTrue(ReadAlongVoiceFilter.family("mother").matches(["mother", "father"], hasDeviceNarration: true))
        XCTAssertFalse(ReadAlongVoiceFilter.family("mother").matches(["grandmother"], hasDeviceNarration: false))
        XCTAssertTrue(ReadAlongVoiceFilter.device.matches([], hasDeviceNarration: true))
        XCTAssertFalse(ReadAlongVoiceFilter.device.matches(["mother"], hasDeviceNarration: false))
    }

    func testRecommendationAlternatesAndSkipsBooksListenedWithinSevenDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let first = Date(timeIntervalSince1970: 86_400 * 20)
        let next = first.addingTimeInterval(86_400)
        let older = first.addingTimeInterval(-86_400)
        let a = ReadAlongEditorial.Candidate(id: UUID(), revision: UUID(), language: .chinese, age: .older)
        let b = ReadAlongEditorial.Candidate(id: UUID(), revision: UUID(), language: .chinese, age: .older)
        let c = ReadAlongEditorial.Candidate(id: UUID(), revision: UUID(), language: .english, age: .older)
        let table = ReadAlongEditorial()
        XCTAssertEqual(table.choose(from: [a, b, c], age: .older, history: [a.id: older], at: first, calendar: calendar), b.revision)
        XCTAssertEqual(table.choose(from: [a, b, c], age: .older, history: [:], at: next, calendar: calendar), c.revision)
        XCTAssertNil(table.choose(from: [a, b, c], age: .younger, history: [:], at: next, calendar: calendar))
    }

    func testStarsComeFromUniqueAudioCoverageAcrossListeningSessions() {
        var activity = ReadAlongActivity()
        let book = UUID()
        let revision = UUID()
        for page in 0..<9 {
            XCTAssertFalse(activity.record(book: book, revision: revision, page: page, pageCount: 10, from: 0, to: 1))
        }
        XCTAssertFalse(activity.record(book: book, revision: revision, page: 9, pageCount: 10, from: 0.75, to: 1))
        XCTAssertTrue(activity.record(book: book, revision: revision, page: 9, pageCount: 10, from: 0, to: 0.4))
        XCTAssertFalse(activity.record(book: book, revision: UUID(), page: 0, pageCount: 1, from: 0, to: 1))
        XCTAssertEqual(activity.stars, [book])
    }

    func testListeningTodayKeepsPreviousDayAvailableForRecommendationExclusion() {
        let today = Date.now
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        let book = UUID()
        let revision = UUID()
        var activity = ReadAlongActivity()
        _ = activity.record(book: book, revision: revision, page: 0, pageCount: 8, from: 0, to: 1, now: yesterday)
        _ = activity.record(book: book, revision: revision, page: 1, pageCount: 8, from: 0, to: 1, now: today)
        XCTAssertEqual(activity.recentBefore(today)[book], Calendar.current.startOfDay(for: yesterday))
    }

    func testPromptCursorNeverAdvancesPageUnlessEnabledOrExplicitlyRequested() {
        var cursor = ReadAlongPromptCursor()
        cursor.moveSentence(1, counts: [1, 2], continueOnNextPage: false)
        XCTAssertEqual(cursor.page, 0)
        cursor.moveSentence(1, counts: [1, 2], continueOnNextPage: true)
        XCTAssertEqual(cursor.page, 1)
        XCTAssertEqual(cursor.sentence, 0)
        cursor.moveSentence(1, counts: [1, 2], continueOnNextPage: false)
        XCTAssertEqual(cursor.sentence, 1)
        cursor.movePage(1, pageCount: 2)
        XCTAssertEqual(cursor.page, 1)
    }

    func testParentReadingHistoryCountsUniqueBooksAndClearsWithProfile() {
        var log = ReadAlongCoReadingLog()
        let book = UUID()
        let date = Date(timeIntervalSince1970: 86_400)
        log.finish(book, at: date)
        log.finish(book, at: date)
        log.finish(UUID(), at: date)
        XCTAssertEqual(log.counts.map(\.books), [2])
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ReadAlongLocalPreferences(profile: UUID(), preferences: defaults)
        preferences.coReading = log
        XCTAssertEqual(preferences.coReading.counts.first?.books, 2)
        preferences.clear()
        XCTAssertTrue(preferences.coReading.days.isEmpty)
    }

    func testTonightPreferencesAreIsolatedAndClearable() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ReadAlongLocalPreferences(profile: UUID(), preferences: defaults)
        let second = ReadAlongLocalPreferences(profile: UUID(), preferences: defaults)
        let books = [UUID(), UUID()]
        first.tonight = books
        XCTAssertEqual(first.tonight, books)
        XCTAssertTrue(second.tonight.isEmpty)
        first.clear()
        XCTAssertTrue(first.tonight.isEmpty)
    }
}

extension ReadAlongDiscoveryTests {
    func testFamilyTemplateBundleAndPreview() throws {
        XCTAssertEqual(Set(FamilyScenario.all.map(\.id)).count, 8)
        for item in FamilyScenario.all {
            XCTAssertEqual(item.chinese.count, 8)
            XCTAssertEqual(item.english.count, 8)
            #if DEBUG
            for count in [6, 8, 10, 12] {
                let story = PreviewStory(scenario: item, english: true, portrait: 1, count: count,
                                         interests: ["恐龙", "魔法", "彩虹"])
                XCTAssertEqual(story.source.title, item.en)
                XCTAssertEqual(story.source.language, "en-US")
                XCTAssertEqual(story.pages.count, count)
                XCTAssertTrue(story.pages.allSatisfy { !$0.outline.isEmpty && !$0.outline.contains("@") })
            }
            for english in [true, false] {
                for portrait in 0..<3 {
                    let draft = PreviewStory(scenario: item, english: english, portrait: portrait)
                    XCTAssertEqual(draft.pages.count, 10)
                    XCTAssertFalse(draft.pages.contains { $0.text.contains("@") })
                    XCTAssertNotNil(ReadAlongBook.media(try XCTUnwrap(draft.pages.first).art))
                }
            }
            #endif
        }
    }
}

extension ReadAlongDiscoveryTests {
    func testFamilyLengthsAndIdeas() throws {
        XCTAssertEqual(FamilyLength.options, [6, 8, 10, 12])
        XCTAssertEqual([20, 35, 36, 40, 59, 60].map { FamilyLength.suggested(months: $0) }, [8, 8, 10, 10, 10, 12])
        XCTAssertEqual(FamilyLength.suggested(months: nil), 10)
        XCTAssertEqual([6, 8, 10, 12, 16].map { FamilyLength.units($0) }, [1, 1, 1, 1, 2])
        #if DEBUG
        let item = try XCTUnwrap(FamilyScenario.all.first)
        for count in [6, 8, 10, 12] {
            let book = PreviewStory(scenario: item, english: false, portrait: 0, count: count)
            let next = PreviewStory(scenario: item, english: false, portrait: 0, count: count, variant: 1)
            XCTAssertEqual(book.pages.count, count)
            XCTAssertNotEqual(book.pages.first?.text, next.pages.first?.text)
        }
        let shortStory = PreviewStory(scenario: item, english: false, portrait: 2, count: 6, variant: 0, companionID: "turtle")
        XCTAssertEqual(shortStory.pages.count, 6)
        XCTAssertTrue(shortStory.pages[0].text.contains("小乌龟"))
        XCTAssertTrue(shortStory.pages[3].text.contains("花朵壳"))
        XCTAssertTrue(shortStory.pages[5].text.contains("小乌龟"))

        let turtleStory = PreviewStory(scenario: item, english: false, portrait: 2, count: 8, variant: 0, companionID: "turtle")
        let bearStory = PreviewStory(scenario: item, english: false, portrait: 2, count: 8, variant: 1, companionID: "turtle")
        XCTAssertEqual(turtleStory.companion.id, "turtle")
        XCTAssertEqual(bearStory.companion.id, "bear")
        XCTAssertTrue(turtleStory.pages[0].text.contains("小乌龟"))
        XCTAssertTrue(turtleStory.pages[0].text.contains("月宝"))
        XCTAssertTrue(turtleStory.pages[4].text.contains("花朵壳"))
        XCTAssertTrue(turtleStory.pages[7].text.contains("小乌龟"))
        XCTAssertTrue(bearStory.pages[0].text.contains("勇气小熊"))
        XCTAssertTrue(bearStory.pages[4].text.contains("勇气小熊"))
        XCTAssertTrue(bearStory.pages[7].text.contains("击了个掌"))
        let validCompanionIDs = Set(CottageItem.wardrobe.filter { $0.slot == "伙伴" }.map(\.id))
        XCTAssertEqual(Set(PreviewStory.companions.map(\.id)), validCompanionIDs)
        #endif
    }
}

extension ReadAlongDiscoveryTests {
    func testCottageRewardsAndOldActivity() throws {
        let ids = (0..<4).map { _ in UUID() }
        var log = ReadAlongActivity()
        log.stars = [UUID()]
        log = try JSONDecoder().decode(ReadAlongActivity.self, from: JSONEncoder().encode(log))
        let today = Calendar.current.startOfDay(for: Date())
        for (i, id) in ids.enumerated() {
            XCTAssertEqual(log.record(book: id, revision: id, page: 0, pageCount: 1, from: 0, to: 1,
                                      now: today, title: "龟兔赛跑", quiet: true), i < 3)
            XCTAssertFalse(log.record(book: id, revision: id, page: 0, pageCount: 1, from: 0, to: 1, now: today))
        }
        XCTAssertEqual(log.starCount, 4)
        XCTAssertEqual(log.lastSurprise, today)
        XCTAssertTrue(log.unlocked(try XCTUnwrap(CottageItem.all.first { $0.id == "bunnyPal" }), books: [:]))
        for n in 1...4 {
            let day = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: n, to: today))
            XCTAssertTrue(log.record(book: ids[0], revision: ids[0], page: 0, pageCount: 1, from: 0, to: 1, now: day))
        }
        XCTAssertTrue(log.hasMastery)
        XCTAssertEqual(log.starCount, 8)
    }
}

extension ReadAlongDiscoveryTests {
    func testMonthAndPrivateAudioPreferences() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = ReadAlongLocalPreferences(profile: UUID(), preferences: defaults)
        let b = ReadAlongLocalPreferences(profile: UUID(), preferences: defaults)
        a.closingVoice = "local"
        a.ambience = true
        XCTAssertEqual(b.closingVoice, "off")
        XCTAssertFalse(b.ambience)
        XCTAssertNotEqual(a.goodnightFile, b.goodnightFile)
        var log = ReadAlongActivity()
        let calendar = Calendar.current
        let start = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date())?.start)
        let next = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        log.completions = [UUID(): [start.addingTimeInterval(-86400), start, next], UUID(): [start]]
        let month = log.monthSummary(at: next)
        XCTAssertEqual(month.days, 2)
        XCTAssertEqual(month.books, 2)
        XCTAssertEqual(month.repeats, 1)
        a.clear()
        XCTAssertFalse(a.ambience)
        XCTAssertEqual(a.closingVoice, "off")
    }
}

extension ReadAlongDiscoveryTests {
    func testCottagePreviewDoesNotReplaceSavedOutfit() throws {
        let original = CottageWardrobe(portrait: 2, worn: ["帽子": "dino", "伙伴": "bird"])
        let crown = try XCTUnwrap(CottageItem.all.first { $0.id == "crown" })
        let preview = original.previewing(crown)
        XCTAssertEqual(preview.layers, ["crown", "bird"])
        XCTAssertEqual(preview.portrait, 2)
        XCTAssertEqual(original.previewing(nil).layers, ["dino", "bird"])
        XCTAssertFalse(ReadAlongActivity().unlocked(crown, books: [:]))
    }
}

extension ReadAlongDiscoveryTests {
    func testCompanionSpritesPreservePosesAndSwapBodies() {
        for i in 0...2 {
            var outfit = CottageWardrobe(portrait: i, vintage: true)
            let id = String(i)
            XCTAssertEqual(outfit.sprites, ["kid" + id])
            outfit.worn["伙伴"] = "bird"
            XCTAssertEqual(outfit.sprites, ["kid" + id, "bird"])
            outfit.worn["帽子"] = "pilot"
            XCTAssertEqual(outfit.sprites, ["stand" + id, "pilot", "bird"])
            outfit.worn["鞋子"] = "boots"
            XCTAssertEqual(outfit.sprites, ["short-stand" + id, "pilot", "boots", "bird"])
            outfit.worn["衣服"] = "cape"
            XCTAssertEqual(outfit.sprites, ["short-cape", "head" + id, "pilot", "boots", "bird"])
            XCTAssertEqual(outfit.layers, ["cape", "pilot", "boots", "bird"])
        }
    }
}

extension ReadAlongDiscoveryTests {
    func testLockedLookSnapshotAndProfileIsolation() throws {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        let other = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear(); other.clear() }
        let look = try XCTUnwrap(CottageWardrobe.snapshot(portrait: 2, layers: ["dino","raincoat","boots","turtle"]))
        let version = UUID()
        prefs.confirm(look)
        prefs.remember(look, version: version)
        let second = look.forStory("trip", automatic: true)
        prefs.outfit = second
        prefs.remember(second, version: version)
        XCTAssertTrue(prefs.confirmed(look))
        XCTAssertFalse(prefs.confirmed(second))
        XCTAssertFalse(other.confirmed(look))
        XCTAssertNil(other.storyOutfit(version))
        XCTAssertEqual(prefs.storyOutfit(version)?.sprites, look.sprites)
        XCTAssertEqual(second.layers, ["pajamas","dino","boots","turtle"])
        XCTAssertEqual(look.forStory("trip", automatic: false).layers, look.layers)
        XCTAssertNil(CottageWardrobe.snapshot(portrait: 3, layers: []))
        XCTAssertNil(CottageWardrobe.snapshot(portrait: 0, layers: ["dino","pilot"]))
        prefs.clear()
        XCTAssertFalse(prefs.confirmed(look))
        XCTAssertNil(prefs.storyOutfit(version))
    }

    func testClassicRewardSurvivesTitleChange() throws {
        let book = try XCTUnwrap(UUID(uuidString: "b72b00f2-8171-43bc-988e-ebabcf107134"))
        var activity = ReadAlongActivity()
        XCTAssertTrue(activity.record(book: book, revision: UUID(), page: 0, pageCount: 1,
                                      from: 0, to: 1, title: "新版"))
        XCTAssertEqual(activity.souvenirs?[book], "turtle")
        XCTAssertTrue(activity.unlocked(try XCTUnwrap(CottageItem.all.first { $0.id == "turtle" }), books: [:]))
    }
}

extension ReadAlongDiscoveryTests {
    func testStarterSetsAndRewards() throws {
        for i in 0..<3 {
            let look = CottageWardrobe(portrait: i)
            let n = String([0, 4, 7][i])
            XCTAssertEqual(look.layers, ["body"+n, "hat"+n, "feet"+n])
            XCTAssertEqual(look.chosen("套装"), "set"+n)
        }
        for (stars, count) in [(0,3),(1,4),(3,5),(5,6),(8,7),(12,8),(16,9)] {
            var activity = ReadAlongActivity()
            activity.earned = stars
            let items = CottageItem.collection.filter { activity.unlocked($0, books: [:]) }
            XCTAssertEqual(items.count, count * 4)
        }
        let mixed = try XCTUnwrap(CottageWardrobe.snapshot(portrait: 2, layers: ["body1","hat5","feet4","bird"]))
        XCTAssertEqual(mixed.sprites, ["v5/body1","v5/feet4","v5/head2-5","bird"])
        XCTAssertNil(mixed.chosen("套装"))
        XCTAssertEqual(mixed.previewing(CottageItem.sets[3]).layers, ["body3","hat3","feet3","bird"])
        XCTAssertNil(CottageWardrobe.snapshot(portrait: 0, layers: ["body0","dino","feet3"]))
    }

    func testRetiredApparelIsNotSelectableOrAwarded() throws {
        let retired = CottageItem.all.filter { !$0.isCollection && CottageItem.slots.contains($0.slot) }
        XCTAssertFalse(retired.isEmpty)
        var activity = ReadAlongActivity()
        activity.earned = 100
        for item in retired {
            XCTAssertFalse(CottageItem.wardrobe.contains { $0.id == item.id })
            XCTAssertFalse(activity.unlocked(item, books: [:]))
        }
        for key in ["bunny", "boots", "skates", "raincoat", "tiger", "pilot"] {
            let id = UUID()
            activity.stars = [id]
            activity.souvenirs = [id: key]
            let reward = activity.keepsake(id, title: nil)
            let partner = try XCTUnwrap(CottageItem.wardrobe.first { $0.id == reward })
            XCTAssertEqual(partner.slot, "伙伴")
            XCTAssertTrue(activity.unlocked(partner, books: [:]))
        }
    }

    func testV5MigrationKeepsOldBooks() throws {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        let old = CottageWardrobe(portrait: 1, worn: ["帽子":"dino","伙伴":"bird","房间":"night"])
        prefs.preferences.set(try JSONEncoder().encode(old), forKey: prefs.activityKey + ".look")
        XCTAssertEqual(prefs.outfit.layers, ["body4", "hat4", "feet4", "bird"])
        XCTAssertEqual(prefs.outfit.worn["房间"], "night")
        let version = UUID()
        prefs.remember(old, version: version)
        XCTAssertEqual(prefs.storyOutfit(version)?.sprites, old.sprites)
        prefs.preferences.set(try JSONEncoder().encode(old), forKey: prefs.activityKey + ".look5")
        XCTAssertEqual(prefs.outfit.layers, ["body4", "hat4", "feet4", "bird"])
        XCTAssertEqual(prefs.outfit.worn["房间"], "night")
        prefs.outfit = old
        XCTAssertTrue(prefs.outfit.modern)
        prefs.outfit = old.previewing(CottageItem.sets[7])
        XCTAssertEqual(prefs.outfit.layers, ["body7","hat7","feet7","bird"])
        prefs.clear()
        XCTAssertEqual(prefs.outfit.layers, ["body0","hat0","feet0"])
    }
}

extension ReadAlongDiscoveryTests {
    func testSimplePagesForAllThreeCasts() {
        for source in CottageSample.collection {
            for portrait in 0...2 {
                let book = source.featuring(portrait)
                XCTAssertTrue(book.offersSimpleEdition)
                let pages = book.lines.indices.map { book.simpleLine($0) }
                XCTAssertTrue(pages.joined().contains(book.featuredHeroName))
                XCTAssertTrue(pages.allSatisfy { !$0.isEmpty && $0.count <= 36 && !$0.contains("{") })
                XCTAssertFalse(pages.joined().contains("——"))
                for i in pages.indices {
                    XCTAssertEqual(book.readerLine(i, simple: true), pages[i])
                    XCTAssertFalse(book.readerLine(i, simple: false).contains("一——"))
                    XCTAssertFalse(book.readerLine(i, simple: false).contains("二——"))
                }
                if book.id == "baby" {
                    XCTAssertTrue(pages[3].contains("轻轻数：“一！”"))
                    XCTAssertTrue(pages[4].contains("接着数：“二！”"))
                    XCTAssertTrue(pages[10].contains(book.featuredHeroName + "答：“二！”"))
                    XCTAssertTrue(pages[11].hasPrefix("“三！”"))
                }
                if book.id == "shot" {
                    XCTAssertFalse(pages.joined().contains("胖云"))
                    XCTAssertTrue(pages[7].contains("小熊胸前的星星"))
                    XCTAssertTrue(pages[5...6].allSatisfy { $0.contains("手") })
                }
                if book.id == "brush" {
                    XCTAssertTrue(pages[5].contains("红灯"))
                    XCTAssertTrue(pages[6].contains(book.featuredHeroName + "一举手"))
                    XCTAssertTrue(pages[7].contains("绿灯"))
                }
                if book.id == "share" {
                    XCTAssertTrue(pages[2].hasPrefix(portrait == 1 ? "芽芽" : "桃桃"))
                }
                let copy = book.personalized(MoonLetter(look: CottageWardrobe(portrait: portrait),
                                                        nickname: "小米", interests: []))
                XCTAssertFalse(copy.offersSimpleEdition)
                XCTAssertEqual(copy.simpleLine(0), copy.lines[0])
            }
        }
    }

    func testFamilyCollectionAndLocalPacing() throws {
        let expectedCounts: [String: Int] = [
            "brush": 9, "pacifier": 8, "share": 8, "shot": 9,
            "school": 10, "sleep": 10, "trip": 10, "baby": 12
        ]
        let books = CottageSample.collection
        XCTAssertEqual(books.count, 8)
        XCTAssertEqual(Set(books.map(\.id)), Set(FamilyScenario.all.map(\.id)))
        XCTAssertEqual(books.map(\.lines.count).reduce(0, +), 76)
        XCTAssertEqual(books.filter(\.isShortStory).count, 4)
        XCTAssertEqual(books.filter { !$0.isShortStory }.count, 4)
        var images = Set<Data>()
        for book in books {
            XCTAssertFalse(book.topic.isEmpty)
            let expected = try XCTUnwrap(expectedCounts[book.id], book.id)
            XCTAssertEqual(book.lines.count, expected, book.title)
            XCTAssertEqual(Set(book.lines).count, expected)
            XCTAssertEqual(book.paceLabel, expected <= 9 ? "轻快短篇" : "温情中篇")
            let han = book.lines.joined().unicodeScalars.filter { (0x4e00...0x9fff).contains($0.value) }.count
            XCTAssertTrue((150...(book.id == "baby" ? 850 : 650)).contains(han), "\(book.title): \(han)")
            XCTAssertEqual(book.questions.count, 2)
            XCTAssertEqual(book.lines.indices.dropLast().filter { book.question($0) != nil }.count, 2)
            XCTAssertEqual(book.partnerPages.count, 3)
            XCTAssertTrue(book.partnerPages.allSatisfy { book.lines.indices.contains($0) }, book.title)
            for file in [book.cover] + book.lines.indices.map({ book.image($0) }) {
                let data = try Data(contentsOf: XCTUnwrap(ReadAlongBook.media(file), file))
                XCTAssertTrue(images.insert(data).inserted, file)
                XCTAssertTrue(data.starts(with: [255,216]) && data.count > 10000, file)
            }
        }
        XCTAssertLessThan(CottageSample.nextRate(0.40, elapsed: 6, spoken: 50, total: 800), 0.40)
        XCTAssertGreaterThan(CottageSample.nextRate(0.40, elapsed: 22, spoken: 50, total: 800), 0.40)

        // Short books (e.g. 8-page pacifier ~219 chars) must stay at a natural children's pace instead of dropping to 0.35.
        var shortRate: Float = 0.39
        for _ in 0..<8 {
            shortRate = CottageSample.nextRate(shortRate, elapsed: 6.75, spoken: 27, total: 219)
        }
        XCTAssertGreaterThan(shortRate, 0.37)
        XCTAssertEqual(shortRate, 0.39, accuracy: 0.005)
    }

    private struct NarrationManifest: Decodable {
        struct Page: Decodable {
            let page: Int
            let file: String
            let text: String
        }
        let pages: [Page]
    }

    func testFamilySampleAudioPathsAndDetection() throws {
        let trip = try XCTUnwrap(CottageSample.collection.first { $0.id == "trip" })
        let brush = try XCTUnwrap(CottageSample.collection.first { $0.id == "brush" })
        XCTAssertEqual(trip.audioPath(for: 0), "Family/Trip/audio/01.m4a")
        XCTAssertEqual(trip.audioPath(for: 9), "Family/Trip/audio/10.m4a")
        XCTAssertNil(trip.audioURL(for: 10))
        XCTAssertEqual(brush.audioPath(for: 0), "Family/Train/audio/01.m4a")
        XCTAssertEqual(brush.audioPath(for: 8), "Family/Train/audio/09.m4a")
        XCTAssertNil(brush.audioURL(for: 9))
        XCTAssertNil(trip.audioURL(for: -1))

        var totalAudioFiles = 0
        for book in CottageSample.collection {
            for page in book.lines.indices {
                let expectedSuffix = "/audio/\(String(format: "%02d", page + 1)).m4a"
                XCTAssertTrue(book.audioPath(for: page).hasSuffix(expectedSuffix), book.title)
            }
            XCTAssertTrue(book.hasRecordedAudio, book.title)
            XCTAssertEqual(book.narrationLabel, "AI 朗读", book.title)
            let folder = try XCTUnwrap(book.audioURL(for: 0)).deletingLastPathComponent()
            let m4aFiles = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "m4a" }
            XCTAssertEqual(m4aFiles.count, book.lines.count, book.title)
            totalAudioFiles += m4aFiles.count
            let data = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
            let manifest = try JSONDecoder().decode(NarrationManifest.self, from: data)
            XCTAssertEqual(manifest.pages.map { $0.text }, book.lines, book.title)
            for (index, entry) in manifest.pages.enumerated() {
                let url = try XCTUnwrap(book.audioURL(for: index), book.title)
                XCTAssertEqual(url.lastPathComponent, entry.file)
                XCTAssertEqual(entry.page, index + 1)
            }
        }
        XCTAssertEqual(totalAudioFiles, 76)

        let tempBundleDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SampleAudioTest-\(UUID().uuidString).bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBundleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBundleDir) }

        let testBundle = try XCTUnwrap(Bundle(url: tempBundleDir))
        XCTAssertNil(trip.audioURL(for: 0, in: testBundle))

        let audioDir = tempBundleDir.appendingPathComponent("ReadAlongMedia/Family/Trip/audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        let page1Audio = audioDir.appendingPathComponent("01.m4a")
        try Data([0x00, 0x00, 0x00, 0x18]).write(to: page1Audio)

        XCTAssertEqual(trip.audioURL(for: 0, in: testBundle)?.standardizedFileURL, page1Audio.standardizedFileURL)
        XCTAssertNil(trip.audioURL(for: 1, in: testBundle))
    }

    func testSharedStoryInterestsAndProfileIsolation() {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        prefs.preferences.set(["魔法","魔法","无效","森林"], forKey: "preview.interests." + prefs.profile.uuidString)
        XCTAssertEqual(prefs.storyInterests, ["魔法", "森林"])
        prefs.storyInterests = ["火车","恐龙","彩虹","魔法"]
        XCTAssertEqual(ReadAlongLocalPreferences(profile: prefs.profile).storyInterests, ["火车","恐龙","彩虹"])
        XCTAssertTrue(ReadAlongLocalPreferences(profile: UUID()).storyInterests.isEmpty)
        prefs.storyInterests = []
        XCTAssertTrue(prefs.storyInterests.isEmpty)
        #if DEBUG
        let book = PreviewStory(scenario: FamilyScenario.all[1], english: false, portrait: 1)
        XCTAssertTrue(book.pages.first?.text.contains("桃桃") == true)
        #endif
    }

    func testNaturalInterestWeavingAndStoryCastDecoupling() throws {
        let bareHero = CottageWardrobe(portrait: 0)
        XCTAssertNil(bareHero.companionName)
        XCTAssertEqual(bareHero.storyCastDescription, "芽芽")

        let dressedWithCompanion = try XCTUnwrap(
            CottageWardrobe.snapshot(portrait: 2, layers: ["body1", "hat5", "feet4", "turtle"])
        )
        XCTAssertEqual(dressedWithCompanion.companionName, "小乌龟")
        XCTAssertEqual(dressedWithCompanion.storyCastDescription, "月宝 · 小乌龟")
        XCTAssertFalse(dressedWithCompanion.storyCastDescription.contains("水手服"))
        XCTAssertFalse(dressedWithCompanion.storyCastDescription.contains("小熊发带"))
        XCTAssertTrue(dressedWithCompanion.description.contains("水手服"))

        #if DEBUG
        let scenario = try XCTUnwrap(FamilyScenario.all.first)
        for tag in FamilyLength.tags {
            let zh = PreviewStory(scenario: scenario, english: false, portrait: 0, count: 8, interests: [tag])
            let en = PreviewStory(scenario: scenario, english: true, portrait: 1, count: 8, interests: [tag])
            XCTAssertFalse(zh.pages.contains { $0.text.contains("贴纸") }, tag)
            XCTAssertFalse(en.pages.contains { $0.text.lowercased().contains("sticker") }, tag)
            XCTAssertTrue(zh.pages[1].text.contains("芽芽"), tag)
            XCTAssertTrue(en.pages[1].text.contains("Taotao"), tag)
        }
        let dinoZh = PreviewStory(scenario: scenario, english: false, portrait: 0, count: 8, interests: ["恐龙"])
        let dinoEn = PreviewStory(scenario: scenario, english: true, portrait: 0, count: 8, interests: ["恐龙"])
        XCTAssertTrue(dinoZh.pages[1].text.contains("恐龙小玩具"))
        XCTAssertTrue(dinoEn.pages[1].text.contains("dinosaur toy"))
        #endif
    }
}

extension ReadAlongDiscoveryTests {
    func testSampleAmbienceModesAndSleepTailHelpers() {
        XCTAssertEqual(SampleAmbienceMode.allCases, [.off, .breeze, .rain, .lullaby])
        XCTAssertEqual(SampleAmbienceMode.off.title, "无氛围音")
        XCTAssertEqual(SampleAmbienceMode.breeze.title, "晚安微风")
        XCTAssertEqual(SampleAmbienceMode.rain.title, "温柔小雨")
        XCTAssertEqual(SampleAmbienceMode.lullaby.title, "摇篮风铃")
        XCTAssertFalse(SampleAmbienceMode.off.isActive)
        XCTAssertEqual(SampleAmbienceMode.off.baseGain, 0)

        for mode in [SampleAmbienceMode.breeze, .rain, .lullaby] {
            XCTAssertTrue(mode.isActive, mode.rawValue)
            XCTAssertTrue((0.06...0.10).contains(mode.baseGain), mode.rawValue)
            XCTAssertFalse(mode.shortTitle.isEmpty)
            XCTAssertFalse(mode.symbolName.isEmpty)
        }

        XCTAssertEqual(BedtimeAmbienceEngine.sleepTailDuration, 300)
        XCTAssertEqual(BedtimeAmbienceEngine.formattedCountdown(300), "5:00")
        XCTAssertEqual(BedtimeAmbienceEngine.formattedCountdown(65), "1:05")
        XCTAssertEqual(BedtimeAmbienceEngine.formattedCountdown(0), "0:00")
        XCTAssertEqual(BedtimeAmbienceEngine.formattedCountdown(-5), "0:00")

        XCTAssertEqual(BedtimeAmbienceEngine.sleepTailGainFactor(remainingSeconds: 300), 1.0)
        XCTAssertEqual(BedtimeAmbienceEngine.sleepTailGainFactor(remainingSeconds: 60), 1.0)
        XCTAssertEqual(BedtimeAmbienceEngine.sleepTailGainFactor(remainingSeconds: 30), 0.5, accuracy: 0.001)
        XCTAssertEqual(BedtimeAmbienceEngine.sleepTailGainFactor(remainingSeconds: 0), 0.0)

        XCTAssertFalse(SampleReaderDefaults.isDefaultNightReading(minuteOfDay: 20 * 60 + 29))
        XCTAssertTrue(SampleReaderDefaults.isDefaultNightReading(minuteOfDay: 20 * 60 + 30))
        XCTAssertTrue(SampleReaderDefaults.isDefaultNightReading(minuteOfDay: 23 * 60 + 59))
        XCTAssertTrue(SampleReaderDefaults.isDefaultNightReading(minuteOfDay: 0))
        XCTAssertTrue(SampleReaderDefaults.isDefaultNightReading(minuteOfDay: 5 * 60 + 59))
        XCTAssertFalse(SampleReaderDefaults.isDefaultNightReading(minuteOfDay: 6 * 60))
        XCTAssertFalse(SampleReaderDefaults.isDefaultNightReading(minuteOfDay: 14 * 60))
    }

    func testSampleCompletionAwardsStarOncePerDayAndUpdatesCompanionship() throws {
        let suite = "ReadAlongDiscoveryTests.SampleCompletion." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let ids = CottageSample.collection.map { SampleCompletionRecorder.bookID(for: $0.id) }
        XCTAssertEqual(Set(ids).count, 8)
        XCTAssertEqual(SampleCompletionRecorder.bookID(for: "sleep"), SampleCompletionRecorder.bookID(for: "sleep"))

        let profile = UUID()
        let otherProfile = UUID()
        let today = Calendar.current.startOfDay(for: Date())
        let first = try XCTUnwrap(CottageSample.collection.first)
        let second = CottageSample.collection[1]
        let progress = ReadAlongLocalPreferences(profile: profile, preferences: defaults)
        var firstMark = FamilyBookmark()
        firstMark.visit(first.lines.count - 1, count: first.lines.count, qualified: true)
        progress.familyBookmarks[first.id] = firstMark
        XCTAssertFalse(SampleCompletionRecorder.recordCompletion(
            sampleID: first.id, title: first.title, profile: profile, now: today, preferences: defaults))
        for i in 0..<(first.lines.count - 1) { firstMark.visit(i, count: first.lines.count, qualified: true) }
        progress.familyBookmarks[first.id] = firstMark
        var secondMark = FamilyBookmark()
        for i in second.lines.indices { secondMark.visit(i, count: second.lines.count, qualified: true) }
        progress.familyBookmarks[second.id] = secondMark

        XCTAssertTrue(SampleCompletionRecorder.recordCompletion(
            sampleID: first.id,
            title: first.title,
            profile: profile,
            quiet: true,
            now: today,
            preferences: defaults
        ))
        // Re-reading the same sample on the same day does not double-award a star.
        XCTAssertFalse(SampleCompletionRecorder.recordCompletion(
            sampleID: first.id,
            title: first.title,
            profile: profile,
            quiet: true,
            now: today,
            preferences: defaults
        ))

        let prefs = ReadAlongLocalPreferences(profile: profile, preferences: defaults)
        XCTAssertEqual(prefs.activity.starCount, 1)
        XCTAssertTrue(prefs.activity.stars.contains(SampleCompletionRecorder.bookID(for: first.id)))
        XCTAssertEqual(prefs.coReading.counts.first?.books, 1)

        // Reading a second distinct sample awards another star and increments co-reading count.
        XCTAssertTrue(SampleCompletionRecorder.recordCompletion(
            sampleID: second.id,
            title: second.title,
            profile: profile,
            quiet: false,
            now: today,
            preferences: defaults
        ))
        XCTAssertEqual(prefs.activity.starCount, 2)
        XCTAssertEqual(prefs.coReading.counts.first?.books, 2)

        // Isolated per profile.
        let otherPrefs = ReadAlongLocalPreferences(profile: otherProfile, preferences: defaults)
        XCTAssertEqual(otherPrefs.activity.starCount, 0)
        XCTAssertTrue(otherPrefs.coReading.counts.isEmpty)
    }
}

extension ReadAlongDiscoveryTests {
    func testFamilyResumeAndHonestCompletion() {
        var mark = FamilyBookmark()
        for i in 0..<16 { mark.visit(i, count: 16, qualified: false) }
        XCTAssertFalse(mark.complete)
        for _ in 0..<20 { mark.visit(15, count: 16, qualified: true) }
        XCTAssertFalse(mark.complete)
        for i in 0..<13 { mark.visit(i, count: 16, qualified: true) }
        XCTAssertFalse(mark.complete)
        mark.visit(13, count: 16, qualified: true)
        XCTAssertTrue(mark.complete)
        mark.visit(0, count: 16, qualified: false)
        XCTAssertFalse(mark.complete)
        XCTAssertTrue(mark.read.isEmpty)
        for i in 0..<15 { mark.visit(i, count: 16, qualified: true) }
        XCTAssertFalse(mark.complete)
    }

    func testLegacyPersonalBookAndNewPrompts() throws {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        let legacy = Data(#"{"portrait":1,"name":"小月","companion":"bear","interest":"太空"}"#.utf8)
        prefs.preferences.set(legacy, forKey: prefs.activityKey + ".moonLetter")
        prefs.familyBookmarks["moon-letter"] = FamilyBookmark(page: 6)
        XCTAssertEqual(prefs.personalBooks.first?.title, "小月的月亮口袋")
        let look = CottageWardrobe(portrait: 2)
        let young = MoonLetter(look: look, nickname: "乐乐", interests: ["海洋"], ageMonths: 36)
        let school = try XCTUnwrap(CottageSample.collection.first { $0.id == "school" })
        let trip = try XCTUnwrap(CottageSample.collection.first { $0.id == "trip" })
        prefs.savePersonalization(young, for: school)
        XCTAssertEqual(school.personalized(young).question(school.lines.count - 2), "你想把海洋画在哪里？指一指吧。")
        XCTAssertEqual(trip.personalized(young).question(2), "月亮在哪里？快指一指，再摸摸小耳朵吧！")
        XCTAssertEqual(prefs.familyBookmarks["moon-letter"]?.page, 6)
        XCTAssertEqual(Set(CottageSample.collection.map(\.goodnightPrompt)).count, 8)
    }

    func testEachFamilyPageHasThreeIllustratedLeads() throws {
        let expectedCovers: [String: Int] = [
            "brush": 4, "pacifier": 5, "share": 5, "shot": 3,
            "school": 2, "sleep": 7, "trip": 2, "baby": 12
        ]
        XCTAssertEqual(CottageSample.collection.count, 8)
        for source in CottageSample.collection {
            let books = (0...2).map { index in
                source.personalized(MoonLetter(look: CottageWardrobe(portrait: index),
                    nickname: ["芽芽", "桃桃", "月宝"][index], interests: []))
            }
            let coverPage = try XCTUnwrap(expectedCovers[source.id])
            for book in books {
                XCTAssertEqual(book.lines.count, source.lines.count)
                let expectsCoverArt = source.id == "baby" || book.activePortrait == source.defaultPortrait
                if expectsCoverArt {
                    XCTAssertTrue(book.cover.hasSuffix("/cover.jpg"), book.cover)
                } else {
                    XCTAssertTrue(book.cover.hasSuffix("/\(coverPage).jpg"), book.cover)
                }
                XCTAssertNotNil(ReadAlongBook.media(book.cover), book.cover)
            }
            for page in source.lines.indices {
                let variants = try books.map { book in
                    try Data(contentsOf: XCTUnwrap(ReadAlongBook.media(book.image(page)), book.image(page)))
                }
                XCTAssertEqual(Set(variants).count, 3, "\(source.id) page \(page + 1)")
            }
            if source.id == "trip" {
                // The child sends a kiss. Page 8 stays with Dad.
                XCTAssertTrue(books[1].lines[4].contains("桃桃摸摸耳朵"))
                XCTAssertTrue(books[1].lines[6].contains("桃桃翻出深蓝色的纸"))
                XCTAssertTrue(books[1].lines[7].contains("他摸了摸耳朵"))
                XCTAssertFalse(books[1].lines[7].contains("她"))
                XCTAssertTrue(books[1].lines[8].contains("桃桃托起手心"))
                var child = MoonLetter(look: CottageWardrobe(portrait: 1), nickname: "乐乐", interests: [])
                XCTAssertEqual(child.readingChoices, ["乐乐", "月月"])
                child.pronunciation = "月月"
                XCTAssertTrue(source.personalized(child).lines[0].contains("乐乐"))
            }
            if source.id == "share" {
                XCTAssertTrue(books[1].lines[1].contains("芽芽松了手，桃桃终于"))
                XCTAssertTrue(books[1].lines[2].contains("芽芽举起一颗粉红色的星球，笑着问桃桃"))
            }
        }
    }

    func testFamilyRecommendations() {
        let ids = CottageSample.collection.map(\.id)
        XCTAssertEqual(CottageSample.suggestion(night: false, recent: nil, completed: nil,
                                              favorite: nil, available: ids), "brush")
        XCTAssertEqual(CottageSample.suggestion(night: false, recent: "brush", completed: "share",
                                              favorite: nil, available: ids), "shot")
        XCTAssertEqual(CottageSample.suggestion(night: false, recent: nil, completed: nil,
                                              favorite: "brush", available: ids), "pacifier")
        XCTAssertEqual(CottageSample.suggestion(night: true, recent: nil, completed: nil,
                                              favorite: nil, available: ids), "sleep")
        XCTAssertEqual(CottageSample.suggestion(night: true, recent: "sleep", completed: "trip",
                                              favorite: "school", available: ids), "baby")
        XCTAssertEqual(CottageSample.suggestion(night: true, recent: "sleep", completed: "trip",
                                              favorite: "brush", available: ids), "pacifier")
        XCTAssertNil(CottageSample.suggestion(night: false, recent: nil, completed: nil,
                                            favorite: nil, available: []))
    }

    func testFamilyEditionsAndGuides() throws {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        XCTAssertEqual(Set(CottageSample.collection.map { $0.guide.situation }).count, 8)
        for story in CottageSample.collection {
            XCTAssertTrue(story.listeningTime.hasSuffix("秒"), story.listeningTime)
            XCTAssertEqual(story.featuredTime, story.listeningTime)
            let hero = MoonLetter(look: CottageWardrobe(), nickname: "小米", interests: [])
            prefs.savePersonalization(hero, for: story)
            prefs.familyBookmarks[story.personalID] = FamilyBookmark(page: 5)
            let file = prefs.greeting(story.personalID, opening: true)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2]).write(to: file)
            try prefs.archiveCurrent(story)
            prefs.savePersonalization(nil, for: story)
            let copy = try XCTUnwrap(prefs.personalBooks.first)
            XCTAssertEqual(copy.originalID, story.id)
            XCTAssertTrue(copy.listeningTime.hasPrefix("约 ") && copy.listeningTime.hasSuffix(" 分钟"), copy.listeningTime)
            XCTAssertNotEqual(copy.listeningTime, "约 3–4 分钟")
            XCTAssertEqual(prefs.familyBookmarks[copy.id]?.page, 5)
            let archived = prefs.greeting(copy.id, opening: true)
            XCTAssertEqual(try Data(contentsOf: archived), Data([1, 2]))
            prefs.deleteArchive(copy)
            XCTAssertFalse(FileManager.default.fileExists(atPath: archived.path))
            XCTAssertTrue(prefs.personalBooks.isEmpty)
        }
    }

    func testPersonalFamilyLibrary() throws {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        var look = CottageWardrobe(portrait: 1)
        look.worn["伙伴"] = "bird"
        let letter = MoonLetter(look: look, nickname: "朵朵", interests: ["太空"])
        for source in CottageSample.collection {
            prefs.savePersonalization(letter, for: source)
            let book = try XCTUnwrap(prefs.personalBooks.first { $0.originalID == source.id })
            XCTAssertEqual(book.lines.count, source.lines.count)
            XCTAssertEqual(book.partnerPages, source.partnerPages)
            XCTAssertTrue(book.lines.joined().contains("朵朵"))
            for partnerPage in book.partnerPages {
                XCTAssertTrue(book.lines[partnerPage].contains("小黄鸟"), "\(source.id) page \(partnerPage)")
            }
            XCTAssertNil(book.audioURL(for: 0))
            XCTAssertNotEqual(book.id, source.id)
            XCTAssertEqual(book.personalHero?.portrait, 1)
            XCTAssertTrue(book.lines.indices.allSatisfy { ReadAlongBook.media(book.image($0)) != nil })
            prefs.familyBookmarks[book.id] = FamilyBookmark(page: 3)
            prefs.closingVoice = "local"
            prefs.closingScope = book.id
            XCTAssertTrue(prefs.permitsLocalEnding(for: book.id))
            XCTAssertFalse(prefs.permitsLocalEnding(for: source.id))
        }
        XCTAssertEqual(Set(prefs.personalBooks.map(\.id)).count, 8)
        XCTAssertTrue(ReadAlongLocalPreferences(profile: UUID()).personalBooks.isEmpty)
        let source = try XCTUnwrap(CottageSample.collection.first)
        prefs.savePersonalization(nil, for: source)
        XCTAssertEqual(prefs.personalBooks.count, 7)
        XCTAssertEqual(prefs.familyBookmarks.count, 7)
        prefs.clear()
        XCTAssertTrue(prefs.personalBooks.isEmpty)
    }

    func testMoonLetterFrozenPortraitAndLocalPrivacy() throws {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        var images = Set<Data>()
        for portrait in 0...2 {
            var look = CottageWardrobe(portrait: portrait)
            look.worn["伙伴"] = "turtle"
            let letter = MoonLetter(look: look, nickname: "小米", interests: ["太空"])
            prefs.moonLetter = letter
            look.portrait = (portrait + 1) % 3
            prefs.outfit = look
            let book = try XCTUnwrap(prefs.moonLetter?.book)
            XCTAssertEqual(book.lines.count, 10)
            XCTAssertFalse(book.hasRecordedAudio)
            XCTAssertNil(book.audioURL(for: 0))
            XCTAssertTrue(book.lines[0].contains("小米"))
            XCTAssertTrue(book.lines[6].contains("太空"))
            XCTAssertEqual(book.storyFriend, "turtle")
            for idx in [2, 6, 8] {
                XCTAssertTrue(book.lines[idx].contains("小乌龟"), "trip beat page \(idx)")
            }
            for n in book.lines.indices {
                let path = try XCTUnwrap(ReadAlongBook.media(book.image(n)))
                XCTAssertTrue(images.insert(try Data(contentsOf: path)).inserted)
            }
            XCTAssertNil(prefs.familyBookmarks[book.id])
            var mark = FamilyBookmark()
            mark.visit(8, count: 10, qualified: false)
            prefs.familyBookmarks[book.id] = mark
            XCTAssertEqual(prefs.familyBookmarks[book.id]?.page, 8)
        }
        XCTAssertEqual(images.count, 30)
        prefs.clear()
        XCTAssertNil(prefs.moonLetter)
        XCTAssertTrue(prefs.familyBookmarks.isEmpty)
    }

    func testAllFamilyIdeasAndLanguages() {
        XCTAssertEqual(FamilyScenario.all.count, 8)
        for scenario in FamilyScenario.all {
            XCTAssertEqual(Set(scenario.ideas.map(\.zh)).count, 3)
            XCTAssertEqual(Set(scenario.ideas.map(\.en)).count, 3)
            for idea in scenario.ideas {
                for lines in [idea.chinese, idea.english, idea.extraChinese, idea.extraEnglish] {
                    XCTAssertEqual(lines.count, 8)
                    XCTAssertFalse(lines.contains(""))
                }
                #if DEBUG
                for english in [false, true] {
                    for count in [6, 8, 10, 12] {
                        let story = PreviewStory(scenario: idea, english: english, portrait: 1, count: count, companionID: "turtle")
                        XCTAssertEqual(story.pages.count, count)
                        XCTAssertFalse(story.pages.contains { $0.text.contains("@") || $0.text.isEmpty })
                        XCTAssertEqual(story.companion.id, "turtle")
                    }
                }
                #endif
            }
        }
    }
}

extension ReadAlongDiscoveryTests {
    func testGoodnightScopeAndExpiry() {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        XCTAssertFalse(prefs.permitsLocalEnding(for: nil))
        prefs.closingVoice = "local"
        XCTAssertTrue(prefs.permitsLocalEnding(for: nil))
        prefs.closingScope = "moon-letter"
        XCTAssertTrue(prefs.permitsLocalEnding(for: "moon-letter"))
        XCTAssertFalse(prefs.permitsLocalEnding(for: "trip"))
        XCTAssertFalse(prefs.permitsLocalEnding(for: nil))
        prefs.closingScope = "10000"
        XCTAssertTrue(prefs.permitsLocalEnding(for: "trip", at: Date(timeIntervalSince1970: 9999)))
        XCTAssertFalse(prefs.permitsLocalEnding(for: "trip", at: Date(timeIntervalSince1970: 10000)))
    }
}

extension ReadAlongDiscoveryTests {
    func testBailianPartialReuseAndPrivacy() throws {
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        let original = try XCTUnwrap(CottageSample.collection.first { $0.id == "brush" })
        var look = CottageWardrobe(portrait: 1)
        look.worn["伙伴"] = nil
        var hero = MoonLetter(look: look, nickname: "Zane", interests: [])
        hero.pronunciation = "赞恩"
        hero.bailianVoice = StoryVoicePlan.huhu
        prefs.savePersonalization(hero, for: original)
        let book = try XCTUnwrap(prefs.personalBooks.first)
        let plan = StoryVoicePlan(book, profile: prefs.profile)
        XCTAssertTrue(book.lines[0].contains("Zane"))
        XCTAssertTrue(plan.lines[0].contains("赞恩"))
        XCTAssertTrue(plan.missing.contains(0))
        XCTAssertNil(plan.audio(1))
        XCTAssertEqual(plan.missing.count, original.lines.count)
        var other = hero
        other.bailianVoice = StoryVoicePlan.jelly
        let jelly = StoryVoicePlan(original.personalized(other), profile: prefs.profile)
        XCTAssertNotEqual(jelly.cache(0), plan.cache(0))
        XCTAssertFalse(plan.cache(0).path.contains("赞恩"))
        try FileManager.default.createDirectory(at: plan.folder, withIntermediateDirectories: true)
        try Data([1]).write(to: plan.cache(0))
        jelly.prune()
        XCTAssertTrue(jelly.missing.contains(0))
        XCTAssertFalse(plan.missing.contains(0))
        XCTAssertTrue(StoryVoicePlan(book, profile: UUID()).missing.contains(0))
        hero.pronunciation = "小赞"
        let next = StoryVoicePlan(original.personalized(hero), profile: prefs.profile)
        XCTAssertTrue(next.missing.contains(0))
        next.prune()
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.cache(0).path))
        let opening = prefs.greeting(book.id, opening: true)
        XCTAssertNotEqual(opening, prefs.greeting(book.id, opening: false))
        try Data([1]).write(to: opening)
        prefs.savePersonalization(nil, for: original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: opening.path))
    }
}

extension ReadAlongDiscoveryTests {
    func testReviewReasonMapsTextEditedAndContinuity() {
        XCTAssertEqual(ReadAlongStudioView.reviewReason("text_edited"), "本页文字已修改，请顺眼确认与画面是否匹配")
        XCTAssertEqual(ReadAlongStudioView.reviewReason("continuity"), "整本联排检查提示本页画风或角色略有偏差，建议查看或重绘")
        XCTAssertEqual(ReadAlongStudioView.reviewReason("emotion"), "这里情绪比较强烈，看看宝贝能否接受。")
        XCTAssertEqual(ReadAlongStudioView.reviewReason("unknown_code"), "有细节需要家长核对。")
    }

    func testPollBackoffExponentialStepsAndCap() {
        XCTAssertEqual(ReadAlongPollBackoff.maxConsecutiveFailures, 5)
        XCTAssertNil(ReadAlongPollBackoff.delaySeconds(forFailureCount: 0))
        XCTAssertEqual(ReadAlongPollBackoff.delaySeconds(forFailureCount: 1), 3)
        XCTAssertEqual(ReadAlongPollBackoff.delaySeconds(forFailureCount: 2), 6)
        XCTAssertEqual(ReadAlongPollBackoff.delaySeconds(forFailureCount: 3), 12)
        XCTAssertEqual(ReadAlongPollBackoff.delaySeconds(forFailureCount: 4), 24)
        XCTAssertEqual(ReadAlongPollBackoff.delaySeconds(forFailureCount: 5), 30)
        XCTAssertNil(ReadAlongPollBackoff.delaySeconds(forFailureCount: 6))
        XCTAssertNil(ReadAlongPollBackoff.delaySeconds(forFailureCount: -1))
    }
}


extension ReadAlongDiscoveryTests {
    func testPlayfulScriptsFollowTheOriginalArtworkAndKeepSpokenNamesSeparate() {
        XCTAssertEqual(CottageSample.collection.count, 8)
        for source in CottageSample.collection {
            XCTAssertTrue(source.hasPlayfulScript, source.id)
            let old = source.lines
            var hero = MoonLetter(look: CottageWardrobe(portrait: 1), nickname: "乐乐", interests: [])
            hero.pronunciation = "月月"
            let copy = source.personalized(hero)
            let pages = source.lines.indices.map { copy.playfulLine($0) }
            XCTAssertEqual(Set(pages).count, source.lines.count)
            XCTAssertTrue(pages.joined().contains("乐乐"))
            XCTAssertTrue(source.lines.indices.map { copy.playfulLine($0, spoken: true) }.joined().contains("月月"))
            for (i, page) in pages.enumerated() {
                XCTAssertFalse(page.isEmpty || page.contains("{") || page.contains("}"))
                XCTAssertFalse(source.playfulLine(i).isEmpty)
            }
            XCTAssertEqual(source.lines, old)
            XCTAssertEqual(copy.playfulLine(source.lines.count), "")
            if source.id == "share" {
                XCTAssertTrue(pages[1].contains("芽芽"))
                XCTAssertTrue(pages[2].contains("芽芽"))
            }
        }
    }

    func testStarReceiptUsesOnlyCurrentOutfitsAndHandlesLastMilestone() {
        for count in 1...18 {
            let reward = ReadingReward(profile: UUID(), count: count)
            XCTAssertEqual(reward.unlocked != nil, [1, 3, 5, 8, 12, 16].contains(count))
            XCTAssertEqual(reward.next?.target, [1, 3, 5, 8, 12, 16].first { $0 > count })
            if let item = reward.unlocked {
                XCTAssertEqual(CottageWardrobe().previewing(item).chosen("套装"), item.id)
                XCTAssertTrue(reward.hint.contains(item.name))
            }
        }
    }
}

extension ReadAlongDiscoveryTests {
    func testTenMinutesPrintsThreeCastsWithoutReplacingTheRecordedEdition() throws {
        let source = try XCTUnwrap(CottageSample.collection.first { $0.id == "baby" })
        XCTAssertEqual(source.lines.count, 12)
        XCTAssertEqual(source.preferredMode, .listen)
        XCTAssertTrue(source.hasRecordedAudio)
        XCTAssertEqual(source.narrationLabel, "AI 朗读")
        XCTAssertEqual(SampleReadingMode.selectableModes, [.listen, .parentRead])
        XCTAssertEqual(SampleReadingMode.playful.effective, .listen)
        XCTAssertTrue(source.lines[0].contains("腿要蹲麻啦"))
        XCTAssertTrue(source.lines[8].contains("书又不会走"))
        XCTAssertTrue(source.readerLine(10, simple: false).hasSuffix("“二！”"))
        XCTAssertTrue(source.lines[11].hasSuffix("“我还没抱够呢。”"))
        XCTAssertEqual(source.lines.indices.filter { source.question($0, mode: .listen) != nil }, [4, 6])
        XCTAssertEqual(source.lines.indices.filter { source.question($0, mode: .parentRead) != nil }, [4, 6])
        XCTAssertEqual(source.partnerPages, [2, 5, 8])
        var art = Set<Data>()
        for cast in 0...2 {
            let castCover = cast == 1 ? "Family/Baby/cover.jpg" : "Family/Baby/cast\(cast)/cover.jpg"
            XCTAssertTrue(art.insert(try Data(contentsOf: XCTUnwrap(ReadAlongBook.media(castCover), castCover))).inserted)
            var hero = MoonLetter(look: CottageWardrobe(portrait: cast), nickname: "乐乐", interests: [])
            hero.pronunciation = "月月"
            let copy = source.personalized(hero)
            XCTAssertEqual(copy.lines.count, 12)
            XCTAssertEqual(copy.cover, castCover)
            XCTAssertFalse(copy.cover.contains("TenMinutes"))
            XCTAssertTrue(copy.lines[6].contains("乐乐伸出一根小手指"))
            XCTAssertTrue(copy.lines[10].contains("乐乐一回头"))
            XCTAssertTrue(copy.playfulLine(1).contains("乐乐"))
            XCTAssertTrue(copy.playfulLine(1, spoken: true).contains("月月"))
            let expectedPrefix = cast == 1 ? "Family/Baby/" : "Family/Baby/cast\(cast)/"
            for page in 0..<12 {
                let path = copy.image(page, mode: .listen)
                XCTAssertEqual(copy.image(page, mode: .parentRead), path)
                XCTAssertEqual(path, "\(expectedPrefix)\(page + 1).jpg")
                XCTAssertFalse(path.contains("TenMinutes"))
                XCTAssertTrue(art.insert(try Data(contentsOf: XCTUnwrap(ReadAlongBook.media(path), path))).inserted)
            }
            hero.bailianVoice = StoryVoicePlan.huhu
            XCTAssertEqual(source.personalized(hero).preferredMode, .listen)
        }
        XCTAssertEqual(art.count, 39)
        XCTAssertNotNil(ReadAlongBook.media("Family/Baby/TenMinutes/together.jpg"))
        XCTAssertNil(ReadAlongBook.media("Family/Baby/TenMinutes/cast1/1.jpg"))
        for book in CottageSample.collection where book.id != "baby" {
            XCTAssertFalse(book.hasTenMinutes)
            XCTAssertEqual(book.preferredMode, .listen)
            XCTAssertEqual(book.image(3, mode: .parentRead), book.image(3))
        }
    }

    func testTenMinutesClockExcludesPausesAndCountsSleepWithoutTicks() {
        let start = ContinuousClock.now
        var clock = FamilyTimeSession(now: start)
        XCTAssertEqual(clock.seconds(at: start), 600)
        clock.toggle(at: start.advanced(by: .milliseconds(90_500)))
        XCTAssertTrue(clock.paused)
        let later = start.advanced(by: .seconds(900))
        XCTAssertEqual(clock.seconds(at: later), 510)
        clock.toggle(at: later)
        XCTAssertFalse(clock.paused)
        XCTAssertEqual(clock.seconds(at: later.advanced(by: .seconds(509))), 1)
        XCTAssertEqual(clock.seconds(at: later.advanced(by: .milliseconds(509_500))), 0)
        clock.toggle(at: later.advanced(by: .seconds(520)))
        XCTAssertEqual(clock.seconds(at: later.advanced(by: .seconds(530))), 0)
    }
}

extension ReadAlongDiscoveryTests {
    func testPreviewRepaginatesWithoutDroppingOrAddingPlot() {
        #if DEBUG
        for book in CottageSample.collection {
            for count in [6, 8, 10, 12, 16] {
                let pages = PreviewStory.playfulLines(from: book.lines, hero: book.featuredHeroName,
                                                      portrait: book.activePortrait, count: count)
                XCTAssertEqual(pages.count, count, book.id)
                XCTAssertEqual(pages.joined(), book.lines.joined(), book.id)
                XCTAssertFalse(pages.contains { $0.isEmpty })
            }
        }
        #endif
    }

    func testPreviewStoryPlayfulScriptsAndCompanionQuirks() throws {
        #if DEBUG
        for scenario in FamilyScenario.all {
            for count in [6, 8, 10, 12] {
                let story = PreviewStory(
                    scenario: scenario,
                    english: false,
                    portrait: 0,
                    count: count,
                    companionID: "bunnyPal",
                    interests: ["太空"]
                )
                XCTAssertEqual(story.pages.count, count, "\(scenario.id)-\(count)")
                for page in story.pages {
                    XCTAssertFalse(page.outline.isEmpty, scenario.id)
                    XCTAssertNotEqual(page.text, page.outline, scenario.id)
                    XCTAssertGreaterThan(page.text.count, page.outline.count, scenario.id)
                    XCTAssertGreaterThanOrEqual(page.text.count, 18, scenario.id)
                    XCTAssertFalse(page.text.contains("@") || page.text.contains("{") || page.text.contains("}"), scenario.id)
                    XCTAssertFalse(page.outline.contains("@") || page.outline.contains("{") || page.outline.contains("}"), scenario.id)
                    XCTAssertFalse(page.text.contains("贴纸"), scenario.id)
                    XCTAssertFalse(page.outline.contains("贴纸"), scenario.id)
                }
                XCTAssertTrue(story.pages[0].text.contains("芽芽"), scenario.id)
                XCTAssertTrue(story.pages[1].text.contains("小火箭玩具"), scenario.id)
                if PreviewStory.isBedtimeScenario(scenario.id) {
                    XCTAssertFalse(story.pages[1].text.contains("推进器"), scenario.id)
                    XCTAssertFalse(story.pages[0].text.contains("我们一起出发吧！"), scenario.id)
                } else {
                    XCTAssertTrue(story.pages[1].text.contains("推进器"), scenario.id)
                }
                XCTAssertTrue(story.pages[0].text.contains("蝴蝶结"), scenario.id)
                XCTAssertTrue(story.pages[count / 2].text.contains("绕了个结"), scenario.id)
                XCTAssertTrue(story.pages[count - 1].text.contains("月光口袋"), scenario.id)
            }
        }

        let school = try XCTUnwrap(FamilyScenario.all.first { $0.id == "school" })
        let bunny = PreviewStory(scenario: school, english: false, portrait: 0, count: 8, companionID: "bunnyPal")
        let turtle = PreviewStory(scenario: school, english: false, portrait: 0, count: 8, companionID: "turtle")
        let bear = PreviewStory(scenario: school, english: false, portrait: 0, count: 8, companionID: "bear")
        let bird = PreviewStory(scenario: school, english: false, portrait: 0, count: 8, companionID: "bird")

        XCTAssertTrue(bunny.pages[0].text.contains("蝴蝶结"))
        XCTAssertTrue(bunny.pages[4].text.contains("绕了个结"))
        XCTAssertTrue(bunny.pages[7].text.contains("月光口袋"))

        XCTAssertTrue(turtle.pages[0].text.contains("一、二、三"))
        XCTAssertTrue(turtle.pages[4].text.contains("花朵壳"))
        XCTAssertTrue(turtle.pages[7].text.contains("数了三下"))

        XCTAssertTrue(bear.pages[0].text.contains("红领结"))
        XCTAssertTrue(bear.pages[4].text.contains("红领结"))
        XCTAssertTrue(bear.pages[7].text.contains("击了个掌"))

        XCTAssertTrue(bird.pages[0].text.contains("啾"))
        XCTAssertTrue(bird.pages[0].text.contains("翅膀"))
        XCTAssertTrue(bird.pages[4].text.contains("翅膀"))
        XCTAssertTrue(bird.pages[7].text.contains("啾"))

        let openings = Set([bunny, turtle, bear, bird].map { $0.pages[0].text })
        XCTAssertEqual(openings.count, 4)

        // Alternative ideas & English stories keep their own scripts and support 6/8/10/12 cleanly without out-of-bounds
        let altIdea = try XCTUnwrap(school.ideas.dropFirst().first)
        for count in [6, 8, 10, 12] {
            let altStory = PreviewStory(scenario: altIdea, english: false, portrait: 1, count: count, companionID: "bird", interests: ["魔法"])
            XCTAssertEqual(altStory.pages.count, count)
            XCTAssertEqual(altStory.source.title, altIdea.zh)
            XCTAssertTrue(altStory.pages[1].text.contains("魔法棒"))
            XCTAssertTrue(altStory.pages[count / 2].text.contains("翅膀"))
            XCTAssertTrue(altStory.pages[count - 1].text.contains("啾"))
            XCTAssertFalse(altStory.pages.contains { $0.text.contains("贴纸") })

            let enStory = PreviewStory(scenario: school, english: true, portrait: 2, count: count, companionID: "bird", interests: ["恐龙"])
            XCTAssertEqual(enStory.pages.count, count)
            XCTAssertEqual(enStory.source.language, "en-US")
            XCTAssertTrue(enStory.pages[0].text.contains("chirp"))
            XCTAssertTrue(enStory.pages[1].text.contains("dinosaur toy"))
            XCTAssertTrue(enStory.pages[count / 2].text.contains("flapped its wings"))
            XCTAssertTrue(enStory.pages[count - 1].text.contains("chirped softly"))
            XCTAssertFalse(enStory.pages.contains { $0.text.lowercased().contains("sticker") })
        }
        #endif
    }
}

extension ReadAlongDiscoveryTests {
    func testCottageSampleHooksAreNonEmptyAndConcise() {
        let books = CottageSample.collection
        XCTAssertEqual(books.count, 8)
        let hooks = books.map { $0.hook.trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertEqual(Set(hooks).count, 8)
        for book in books {
            let trimmed = book.hook.trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertFalse(trimmed.isEmpty, book.id)
            XCTAssertLessThanOrEqual(trimmed.count, 40, "\(book.id) hook too long: \(trimmed.count)")
            let personalized = book.personalized(MoonLetter(look: CottageWardrobe(portrait: 0), nickname: "小芽", interests: []))
            XCTAssertEqual(personalized.hook, book.hook, book.id)
        }
    }

    func testPreviewStoryParentHooksAndRefrainsCoverAllThemes() {
        #if DEBUG
        XCTAssertEqual(FamilyScenario.all.count, 8)
        var zhHooks = Set<String>()
        var zhRefrains = Set<String>()
        var enHooks = Set<String>()
        var enRefrains = Set<String>()
        for scenario in FamilyScenario.all {
            let zh = PreviewStory(scenario: scenario, english: false, portrait: 0, count: 8)
            let en = PreviewStory(scenario: scenario, english: true, portrait: 1, count: 8)
            XCTAssertFalse(zh.parentHook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, scenario.id)
            XCTAssertFalse(zh.refrain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, scenario.id)
            XCTAssertFalse(en.parentHook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, scenario.id)
            XCTAssertFalse(en.refrain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, scenario.id)
            zhHooks.insert(zh.parentHook)
            zhRefrains.insert(zh.refrain)
            enHooks.insert(en.parentHook)
            enRefrains.insert(en.refrain)
        }
        XCTAssertEqual(zhHooks.count, 8)
        XCTAssertEqual(zhRefrains.count, 8)
        XCTAssertEqual(enHooks.count, 8)
        XCTAssertEqual(enRefrains.count, 8)
        #endif
    }

    func testReadAlongOutlineDecodesLegacyAndHookPayloads() throws {
        let legacyJSON = Data("""
        {
          "id": "plan-legacy-1",
          "brief": {
            "theme": "爱上刷牙",
            "language": "zh-Hans",
            "pageCount": 12
          },
          "pages": ["第 1 页", "第 2 页"],
          "edited": [false, false],
          "state": "draft"
        }
        """.utf8)
        let legacy = try JSONDecoder().decode(ReadAlongOutline.self, from: legacyJSON)
        XCTAssertEqual(legacy.id, "plan-legacy-1")
        XCTAssertEqual(legacy.pages.count, 2)
        XCTAssertNil(legacy.parentHook)
        XCTAssertNil(legacy.refrain)

        let modernJSON = Data("""
        {
          "id": "plan-modern-2",
          "brief": {
            "theme": "勇敢打针",
            "language": "zh-Hans",
            "pageCount": 12
          },
          "pages": ["第 1 页", "第 2 页"],
          "edited": [false, true],
          "state": "draft",
          "parentHook": "接纳害怕也允许掉眼泪，陪孩子数到三完成勇敢。",
          "refrain": "一二三，深呼吸，我可以！"
        }
        """.utf8)
        let modern = try JSONDecoder().decode(ReadAlongOutline.self, from: modernJSON)
        XCTAssertEqual(modern.id, "plan-modern-2")
        XCTAssertEqual(modern.parentHook, "接纳害怕也允许掉眼泪，陪孩子数到三完成勇敢。")
        XCTAssertEqual(modern.refrain, "一二三，深呼吸，我可以！")

        let nullFieldsJSON = Data("""
        {
          "id": "plan-null-3",
          "brief": {
            "theme": "自己睡觉",
            "language": "zh-Hans",
            "pageCount": 8
          },
          "pages": ["第 1 页"],
          "edited": [false],
          "state": "queued",
          "parentHook": null,
          "refrain": null
        }
        """.utf8)
        let nullFields = try JSONDecoder().decode(ReadAlongOutline.self, from: nullFieldsJSON)
        XCTAssertTrue(nullFields.running)
        XCTAssertNil(nullFields.parentHook)
        XCTAssertNil(nullFields.refrain)
        XCTAssertNil(nullFields.title)
        XCTAssertNil(nullFields.twistStyle)
        XCTAssertEqual(nullFields.displayTitle, "自己睡觉")
    }

    func testCottageSampleFeaturingMatchesNarrationForEveryIllustratedPage() throws {
        let expectedDefaults: [String: Int] = [
            "school": 0, "trip": 0, "share": 0,
            "brush": 1, "shot": 1, "baby": 1,
            "sleep": 2, "pacifier": 2
        ]
        let expectedCoverPages: [String: Int] = [
            "brush": 4, "pacifier": 5, "share": 5, "shot": 3,
            "school": 2, "sleep": 7, "trip": 2, "baby": 12
        ]
        let heroNames = ["芽芽", "桃桃", "月宝"]

        for book in CottageSample.collection {
            let defaultCast = try XCTUnwrap(expectedDefaults[book.id], book.id)
            let fallbackPage = try XCTUnwrap(expectedCoverPages[book.id], book.id)
            XCTAssertEqual(book.defaultPortrait, defaultCast, book.id)
            XCTAssertEqual(book.activePortrait, defaultCast, book.id)
            XCTAssertEqual(book.featuredHeroName, heroNames[defaultCast], book.id)
            XCTAssertTrue(book.cover.hasSuffix("/cover.jpg"), book.cover)

            // Out-of-range portrait returns self without altering featuredPortrait.
            XCTAssertNil(book.featuring(-1).featuredPortrait)
            XCTAssertNil(book.featuring(3).featuredPortrait)

            for portrait in 0...2 {
                let featured = book.featuring(portrait)
                XCTAssertEqual(featured.activePortrait, portrait, "\(book.id)-\(portrait)")
                XCTAssertEqual(featured.featuredHeroName, heroNames[portrait], "\(book.id)-\(portrait)")

                XCTAssertTrue(featured.hasRecordedAudio, "\(book.id)-\(portrait)")
                XCTAssertTrue(featured.lines.joined().contains(heroNames[portrait]))
                XCTAssertEqual(featured.featuring(defaultCast).lines, book.lines)
                let plan = StoryVoicePlan(featured, profile: UUID())
                XCTAssertTrue(plan.missing.isEmpty)
                for i in featured.lines.indices {
                    XCTAssertEqual(featured.playfulLine(i), featured.lines[i])
                    let path = featured.audioPath(for: i)
                    XCTAssertEqual(path == book.audioPath(for: i), featured.lines[i] == book.lines[i])
                    if featured.lines[i] != book.lines[i] {
                        XCTAssertTrue(path.contains("/cast\(portrait)/"))
                    }
                    let recorded = try XCTUnwrap(featured.audioURL(for: i))
                    XCTAssertEqual(plan.audio(i), recorded)
                    XCTAssertEqual(plan.lines[i], featured.lines[i])
                }
                if book.id == "share" {
                    XCTAssertTrue(featured.lines[1].contains(heroNames[portrait] + "终于"))
                    XCTAssertTrue(featured.lines[2].contains(portrait == 1 ? "芽芽" : "桃桃"))
                }
                let customized = featured.personalized(MoonLetter(look: CottageWardrobe(portrait: defaultCast),
                    nickname: "安安", interests: []))
                XCTAssertTrue(customized.lines.joined().contains("安安"))
                XCTAssertEqual(customized.image(0), book.image(0))

                // Cover resolves to cast cover.jpg when present (default casts & Baby), else representative page.
                XCTAssertNotNil(ReadAlongBook.media(featured.cover), featured.cover)
                if portrait == defaultCast {
                    XCTAssertEqual(featured.cover, book.cover, "\(book.id)-\(portrait)")
                } else if book.id == "baby" {
                    XCTAssertTrue(featured.cover.hasSuffix("/cast\(portrait)/cover.jpg"), featured.cover)
                } else {
                    XCTAssertTrue(featured.cover.hasSuffix("/cast\(portrait)/\(fallbackPage).jpg"), featured.cover)
                }

                // Every page artwork resolves to the featured cast and exists on disk.
                for page in book.lines.indices {
                    let imagePath = featured.image(page)
                    XCTAssertNotNil(ReadAlongBook.media(imagePath), imagePath)
                    if portrait == defaultCast {
                        XCTAssertFalse(imagePath.contains("/cast"), imagePath)
                    } else {
                        XCTAssertTrue(imagePath.contains("/cast\(portrait)/"), imagePath)
                    }
                }
            }

            // Personalized copies ignore featuring(_:).
            let custom = book.personalized(MoonLetter(look: CottageWardrobe(portrait: 2), nickname: "小糖", interests: []))
            let ignored = custom.featuring(0)
            XCTAssertEqual(ignored.activePortrait, 2)
            XCTAssertEqual(ignored.featuredHeroName, "小糖")
        }
    }

    func testCottageSampleRefrainsTitlesAndPlayfulPageAlignment() throws {
        let expectedTitles: [String: String] = [
            "brush": "谁把火车停住了？",
            "school": "口袋里的三个抱抱",
            "sleep": "歪耳朵，今晚留下来好吗？",
            "shot": "小熊怎么变重了？",
            "trip": "爸爸把晚安藏在月亮里",
            "share": "船长，往哪儿开？",
            "pacifier": "奶嘴今晚睡哪儿？",
            "baby": "妈妈，数到三再走"
        ]
        let expectedRefrains: [String: String] = [
            "brush": "嘟嘟嘟，刷刷刷",
            "school": "你好呀",
            "sleep": "沙，沙沙",
            "shot": "咚咚咚咚咚",
            "trip": "啵！",
            "share": "三、二、一，发射！",
            "pacifier": "晚安，明早见。",
            "baby": "三！"
        ]

        XCTAssertEqual(CottageSample.collection.count, 8)
        XCTAssertEqual(Set(CottageSample.collection.map(\.refrain)).count, 8)
        for book in CottageSample.collection {
            XCTAssertEqual(book.title, expectedTitles[book.id], book.id)
            XCTAssertEqual(book.refrain, expectedRefrains[book.id], book.id)
            XCTAssertFalse(book.refrain.isEmpty, book.id)
            XCTAssertTrue(book.lines.joined().contains(book.refrain), "\(book.id) lines missing refrain")
            XCTAssertTrue(book.hasPlayfulScript, book.id)
        }
    }

    func testTripPersonalizationPronounsCoverPages5_7_9AndPreserveDadOnPage8() throws {
        let trip = try XCTUnwrap(CottageSample.collection.first { $0.id == "trip" })
        let girl = MoonLetter(look: CottageWardrobe(portrait: 1), nickname: "小糖", interests: [])
        let personal = trip.personalized(girl)
        XCTAssertTrue(personal.lines[4].contains("小糖摸摸耳朵"))
        XCTAssertTrue(personal.lines[6].contains("小糖翻出深蓝色的纸"))
        XCTAssertFalse(personal.lines[7].contains("她"))
        XCTAssertTrue(personal.lines[7].contains("他摸了摸耳朵"))
        XCTAssertTrue(personal.lines[8].contains("小糖托起手心"))
        XCTAssertTrue(personal.question(6)?.contains("月亮") == true)
    }

    func testPolishedFamilyBooksAudioAlignmentCustomEndearmentAndCopySafety() throws {
        struct AudioManifest: Decodable {
            struct Page: Decodable {
                let page: Int
                let file: String
                let text: String
            }
            let pages: [Page]
        }

        // 1. All 8 family books (76 pages) have recorded audio matching manifest.json 100%.
        var verifiedPages = 0
        let forbiddenLegacyCopy = ["打鼓的在我这儿", "小羊还有几条腿", "这边还空着呢", "脉络清晰的小树叶"]
        for book in CottageSample.collection {
            XCTAssertTrue(book.hasRecordedAudio, book.id)
            XCTAssertEqual(book.narrationLabel, "AI 朗读", book.id)
            let firstURL = try XCTUnwrap(book.audioURL(for: 0), book.id)
            let manifestURL = firstURL.deletingLastPathComponent().appendingPathComponent("manifest.json")
            let manifest = try JSONDecoder().decode(AudioManifest.self, from: Data(contentsOf: manifestURL))
            XCTAssertEqual(manifest.pages.count, book.lines.count, book.id)
            XCTAssertEqual(manifest.pages.map(\.text), book.lines, book.id)
            for page in book.lines.indices {
                XCTAssertNotNil(book.audioURL(for: page), "\(book.id) page \(page)")
            }
            verifiedPages += book.lines.count

            // 3. Zero residual legacy awkward copy across lines, hook, and questions.
            let combined = (book.lines + [book.hook] + Array(book.questions.values)).joined(separator: "\n")
            for phrase in forbiddenLegacyCopy {
                XCTAssertFalse(combined.contains(phrase), "\(book.id) still contains \(phrase)")
            }
        }
        XCTAssertEqual(verifiedPages, 76)

        // 2. Trip custom nickname uses 小、宝、贝 on P5 while default names keep their endearments,
        //    and P7 puts companion action before the next-day interest thought.
        let trip = try XCTUnwrap(CottageSample.collection.first { $0.id == "trip" })
        for portrait in 0...2 {
            var look = CottageWardrobe(portrait: portrait)
            look.worn["伙伴"] = "bear"
            let custom = trip.personalized(MoonLetter(look: look, nickname: "豆豆", interests: ["太空"]))
            XCTAssertTrue(custom.lines[4].contains("小、宝、贝"), "portrait \(portrait)")
            XCTAssertFalse(custom.lines[4].contains("小、嫩、芽"), "portrait \(portrait)")
            XCTAssertFalse(custom.lines[4].contains("小、桃、花"), "portrait \(portrait)")
            XCTAssertFalse(custom.lines[4].contains("小、月、亮"), "portrait \(portrait)")
            XCTAssertTrue(custom.lines[7].contains("他摸了摸耳朵"), "portrait \(portrait)")
            XCTAssertFalse(custom.lines[7].contains("她"), "portrait \(portrait)")

            let beatRange = try XCTUnwrap(custom.lines[6].range(of: "勇气小熊用爪子压住纸角。"))
            let nextDayRange = try XCTUnwrap(custom.lines[6].range(of: "画完月亮，豆豆又悄悄想：明天还要在月亮旁边画上最喜欢的太空。"))
            XCTAssertLessThan(beatRange.lowerBound, nextDayRange.lowerBound)
        }

        let defaultCases: [(Int, String, String)] = [
            (0, "芽芽", "小、嫩、芽"),
            (1, "桃桃", "小、桃、花"),
            (2, "月宝", "小、月、亮")
        ]
        for (portrait, heroName, expectedEndearment) in defaultCases {
            let book = trip.personalized(MoonLetter(look: CottageWardrobe(portrait: portrait), nickname: heroName, interests: []))
            XCTAssertTrue(book.lines[4].contains(expectedEndearment), heroName)
            XCTAssertFalse(book.lines[4].contains("小、宝、贝"), heroName)
        }

        #if DEBUG
        for book in CottageSample.collection {
            let highlights = PreviewStory.parentHighlights(for: book.id, english: false)
            XCTAssertEqual(highlights.refrain, book.refrain, book.id)
        }
        for id in ["sleep", "pacifier", "trip", "baby"] {
            let scenario = try XCTUnwrap(FamilyScenario.all.first { $0.id == id })
            for companionID in ["bunnyPal", "turtle", "bear", "bird"] {
                let story = PreviewStory(
                    scenario: scenario,
                    english: false,
                    portrait: 0,
                    count: 8,
                    companionID: companionID,
                    interests: ["太空"]
                )
                let joined = story.pages.map(\.text).joined()
                XCTAssertFalse(joined.contains("我们一起出发吧！"), "\(id)-\(companionID)")
                XCTAssertFalse(joined.contains("点亮推进器"), "\(id)-\(companionID)")
            }
        }
        let forestDay = PreviewStory.interestDetail(for: "森林", hero: "芽芽", english: false, bedtime: false)
        let forestBed = PreviewStory.interestDetail(for: "森林", hero: "芽芽", english: false, bedtime: true)
        XCTAssertTrue(forestDay.contains("画满小细纹的小树叶"))
        XCTAssertFalse(forestDay.contains("脉络清晰的小树叶"))
        XCTAssertTrue(forestBed.contains("画满小细纹的小树叶"))
        #endif
    }

    func testCompanionPersonalizationLinesAreDistinctAndAvoidPreachyCopy() {
        let companions: [(id: String, name: String, signature: String)] = [
            ("bird", "小黄鸟", "啾"),
            ("bear", "勇气小熊", "红领结"),
            ("bunnyPal", "月光兔", "长耳朵"),
            ("turtle", "小乌龟", "花朵壳")
        ]
        let banned = ["一声不响地陪在旁边", "提醒道：紧张的时候，可以握住爸爸的手"]

        for book in CottageSample.collection {
            var perCompanionJoined = Set<String>()
            for companion in companions {
                var look = CottageWardrobe(portrait: 0)
                look.worn["伙伴"] = companion.id
                let letter = MoonLetter(look: look, nickname: "豆豆", interests: [])
                let copy = book.personalized(letter)
                let companionText = copy.partnerPages.map { copy.lines[$0] }.joined()
                XCTAssertTrue(companionText.contains(companion.name), "\(book.id)-\(companion.id)")
                XCTAssertTrue(companionText.contains(companion.signature), "\(book.id)-\(companion.id)")
                for phrase in banned {
                    XCTAssertFalse(companionText.contains(phrase), "\(book.id)-\(companion.id) contains banned copy")
                }
                perCompanionJoined.insert(companionText)
            }
            XCTAssertEqual(perCompanionJoined.count, 4, book.id)
        }
    }

    func testCloudOutlineAndStoryJobDecodeNewFieldsAndLegacyDefaults() throws {
        // 1. Outline with top-level title & twistStyle
        let outlineTopJSON = Data("""
        {
          "id": "plan-v2-1",
          "title": "小嘴巴，今日关门！",
          "twistStyle": "kid_boss",
          "brief": {
            "theme": "闭嘴不肯刷牙",
            "language": "zh-Hans",
            "pageCount": 8,
            "title": "旧标题",
            "twistStyle": "companion_oops"
          },
          "pages": ["第 1 页", "第 2 页"],
          "edited": [false, false],
          "state": "draft",
          "parentHook": "让孩子当红绿灯总指挥。",
          "refrain": "嘟嘟嘟，刷刷刷！"
        }
        """.utf8)
        let outlineTop = try JSONDecoder().decode(ReadAlongOutline.self, from: outlineTopJSON)
        XCTAssertEqual(outlineTop.title, "小嘴巴，今日关门！")
        XCTAssertEqual(outlineTop.displayTitle, "小嘴巴，今日关门！")
        XCTAssertEqual(outlineTop.twistStyle, "kid_boss")
        XCTAssertEqual(outlineTop.resolvedTwistStyle, "kid_boss")

        // 2. Outline falling back to brief.title & brief.twistStyle
        let outlineBriefJSON = Data("""
        {
          "id": "plan-v2-2",
          "brief": {
            "theme": "抢玩具闹脾气",
            "language": "zh-Hans",
            "pageCount": 8,
            "title": "纸箱飞船熄火啦！",
            "twistStyle": "companion_oops"
          },
          "pages": ["第 1 页"],
          "edited": [false],
          "state": "draft"
        }
        """.utf8)
        let outlineBrief = try JSONDecoder().decode(ReadAlongOutline.self, from: outlineBriefJSON)
        XCTAssertNil(outlineBrief.title)
        XCTAssertEqual(outlineBrief.displayTitle, "纸箱飞船熄火啦！")
        XCTAssertEqual(outlineBrief.resolvedTwistStyle, "companion_oops")

        // 3. StoryJob with top-level interactionCues & refrain
        let storyTopJSON = Data("""
        {
          "id": "story-v2-1",
          "state": "ready",
          "title": "墙上长出歪耳朵！",
          "brief": {
            "theme": "关灯怕黑找妈",
            "language": "zh-Hans",
            "pageCount": 2,
            "refrain": "旧口号",
            "interactionCues": ["旧提示", ""]
          },
          "pages": ["第一页", "第二页"],
          "art": [1, 2],
          "interactionCues": ["拿小手电照照墙角！", ""],
          "refrain": "小夜灯，站好岗！"
        }
        """.utf8)
        let storyTop = try JSONDecoder().decode(ReadAlongStoryJob.self, from: storyTopJSON)
        XCTAssertEqual(storyTop.resolvedRefrain, "小夜灯，站好岗！")
        XCTAssertEqual(storyTop.resolvedInteractionCues, ["拿小手电照照墙角！", ""])

        // 4. StoryJob falling back to brief & legacy StoryJob omitting both
        let storyBriefJSON = Data("""
        {
          "id": "story-v2-2",
          "state": "ready",
          "title": "纸箱飞船熄火啦！",
          "brief": {
            "theme": "抢玩具闹脾气",
            "language": "zh-Hans",
            "pageCount": 2,
            "refrain": "三、二、一，发射！",
            "interactionCues": ["", "小裁判快吹哨！"]
          },
          "pages": ["第一页", "第二页"],
          "art": [1, 2]
        }
        """.utf8)
        let storyBrief = try JSONDecoder().decode(ReadAlongStoryJob.self, from: storyBriefJSON)
        XCTAssertEqual(storyBrief.resolvedRefrain, "三、二、一，发射！")
        XCTAssertEqual(storyBrief.resolvedInteractionCues, ["", "小裁判快吹哨！"])

        let storyLegacyJSON = Data("""
        {
          "id": "story-legacy-1",
          "state": "ready",
          "title": "旧版故事",
          "brief": {
            "theme": "睡前故事",
            "language": "zh-Hans",
            "pageCount": 1
          },
          "pages": ["第一页"],
          "art": [1]
        }
        """.utf8)
        let storyLegacy = try JSONDecoder().decode(ReadAlongStoryJob.self, from: storyLegacyJSON)
        XCTAssertNil(storyLegacy.resolvedRefrain)
        XCTAssertNil(storyLegacy.resolvedInteractionCues)

        // 5. StoryReadingGuide local persistence per book version
        let prefs = ReadAlongLocalPreferences(profile: UUID())
        defer { prefs.clear() }
        let versionID = UUID()
        let guide = StoryReadingGuide(refrain: storyTop.resolvedRefrain, interactionCues: storyTop.resolvedInteractionCues)
        XCTAssertFalse(guide.isEmpty)
        prefs.remember(guide, version: versionID)
        let loaded = try XCTUnwrap(prefs.storyReadingGuide(for: versionID))
        XCTAssertEqual(loaded, guide)
        XCTAssertEqual(loaded.cue(for: 0), "拿小手电照照墙角！")
        XCTAssertNil(loaded.cue(for: 1))
        XCTAssertNil(loaded.cue(for: 99))
        XCTAssertNil(prefs.storyReadingGuide(for: UUID()))

        // 6. StoryPageSFXEngine procedural synthesis stays within 0.25-0.32s and gentle amplitude bounds
        for kind in StoryPageSFXKind.allCases {
            let samples = StoryPageSFXEngine.synthesizeSamples(for: kind, sampleRate: 44100, gain: 0.85)
            let seconds = Double(samples.count) / 44100.0
            XCTAssertTrue((0.25...0.32).contains(seconds), "\(kind.rawValue): \(seconds)")
            XCTAssertTrue(samples.allSatisfy { $0.isFinite && abs($0) <= 0.25 }, kind.rawValue)
            XCTAssertTrue(samples.contains { abs($0) > 0.005 }, kind.rawValue)
        }
    }
}


