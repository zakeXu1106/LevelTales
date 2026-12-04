import Combine
import SwiftUI

@MainActor
struct ReadAlongHome<Parent: View>: View {
    @ObservedObject var store: LibraryStore
    let avatar: AdventureAvatar
    @ViewBuilder let parent: () -> Parent
    @AppStorage(ReadAlongLocalPreferences.bedtimeKey) private var bedtime = ReadAlongLocalPreferences.defaultBedtime
    @State private var tonight = [UUID]()
    @StateObject private var editions = ReadAlongEditions()
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var greetingOverrides = [String: String]()
    @Environment(\.scenePhase) private var scene

    private var books: [LibraryBook] { store.readAlongBooks }
    private var tonightBooks: [LibraryBook] {
        tonight.compactMap { version in books.first { $0.versionID == version } }
    }
    private var inProgress: [LibraryBook] {
        var shown = Set<UUID>()
        return store.visits.compactMap { visit in
            guard visit.profileID == store.family?.profileID, visit.remoteScope == nil,
                  visit.finishedAt == nil, visit.position > 0 || visit.page > 0,
                  let book = books.first(where: { $0.versionID == visit.versionID }),
                  shown.insert(book.id).inserted else { return nil }
            return book
        }.prefix(5).map { $0 }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: context.date)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let greeting = ReadAlongGreeting.at(minute: minute, bedtime: bedtime)
            let theme: SproutTheme = greeting == .bedtime ? .bedtime : .day
            page(greeting, evening: minute >= 17 * 60 || greeting == .bedtime, theme: theme)
                .environment(\.sproutTheme, theme)
                .background(theme.background.ignoresSafeArea())
        }
        .navigationTitle("小芽伴读")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            refreshTonight()
        }
        .onAppear(perform: refreshTonight)
        .onChange(of: client.generation) { editions.clear() }
        .onChange(of: client.editionChange) { editions.clear() }
        .task(id: editionKey) { await editions.reload(books, client: client) }
    }

    private var editionKey: String {
        "\(client.generation)|\(client.editionChange)|\(client.connected)|\(scene)|" + books.map { $0.versionID.uuidString }.joined()
    }

    private func page(_ greeting: ReadAlongGreeting, evening: Bool, theme: SproutTheme) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 24) {
                companion(greeting, theme: theme)
                if let suggested = books.first(where: { ReadAlongBook.title($0.versionID) != nil }) {
                    hero(evening: evening, suggested: suggested, theme: theme)
                }
                if !inProgress.isEmpty { shelf("继续收听", icon: "play.circle.fill", items: inProgress, theme: theme) }
                voiceWall(theme)
                ForEach(ReadAlongTopic.allCases) { topic in
                    let items = books.filter { ReadAlongTopic(category: $0.category) == topic }
                    shelf(topic.title, icon: topic.icon, items: Array(items.prefix(8)), theme: theme) {
                        ReadAlongShelf(store: store, editions: editions, topic: topic) { ReadAlongStudioView(store: store) }
                    }
                }
                languageEntries(theme)
                creation(theme)
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
                } label: {
                    Label("我的书架", systemImage: "books.vertical.fill").font(SproutTheme.bookTitle)
                        .frame(maxWidth: .infinity, minHeight: 64).modifier(SproutCard())
                }.buttonStyle(.plain)
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .foregroundStyle(theme.ink)
    }

    private func companion(_ greeting: ReadAlongGreeting, theme: SproutTheme) -> some View {
        HStack(spacing: 12) {
            NavigationLink {
                ReadAlongShelf(store: store, editions: editions, favoritesOnly: true) { ReadAlongStudioView(store: store) }
            } label: {
                AdventurePortraitBadge(profile: store.family?.profileID, avatar: avatar, size: 54, apron: false)
                    .frame(width: 54, height: 60)
            }.buttonStyle(.plain).accessibilityLabel("我的书架")
            let name = store.family?.nickname.nonEmpty ?? "小朋友"
            let message = greetingOverrides[greeting.rawValue] ?? greeting.message
            Button {
                SproutFeedback.shared.say(name + "，" + message, theme: theme)
            } label: {
                HStack(spacing: 6) {
                    SproutMascot(pose: greeting == .bedtime ? .sleep : .wave, size: 62)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(SproutTheme.heading)
                        Text(message).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 84)
                .padding(.trailing, 6)
                .background(theme.card, in: RoundedRectangle(cornerRadius: SproutTheme.Radius.book))
            }.buttonStyle(.plain)
            ParentAccessLink("家长空间", systemImage: "shield.fill", iconOnly: true, destination: parent)
                .tint(theme.secondary)
        }
    }

    private func hero(evening: Bool, suggested: LibraryBook, theme: SproutTheme) -> some View {
        let first = evening ? tonightBooks.first ?? suggested : suggested
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ReadAlongCover(book: first, profile: store.family?.profileID)
                    .frame(width: 102)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 7) {
                    Text(evening ? "今晚听什么" : "每日一本").font(SproutTheme.heading)
                        .accessibilityAddTraits(.isHeader)
                    Text(first.title).font(SproutTheme.bookTitle).lineLimit(2)
                    Text(evening && !tonightBooks.isEmpty ? "今晚听 \(tonightBooks.count) 本" : "小芽为你选的")
                        .font(SproutTheme.meta)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                NavigationLink {
                    LibraryReaderView(store: store, book: first, autoplay: true,
                                      following: evening ? Array(tonightBooks.dropFirst().map(\.versionID)) : [])
                } label: {
                    Label("开始听", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(ReadAlongJelly(tone: .orange))
                if evening {
                    NavigationLink {
                        ReadAlongBedtime(store: store, tonight: tonightBooks, suggestion: first)
                    } label: {
                        Label("睡前仪式", systemImage: "moon.stars.fill").font(.subheadline.weight(.semibold))
                            .frame(minHeight: 48)
                    }.buttonStyle(.plain)
                }
            }
            if evening && tonightBooks.isEmpty {
                ParentAccessLink("排今晚的书", systemImage: "list.bullet.circle.fill") { ReadAlongTonightEditor(store: store) }
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 48)
            }
        }
        .padding(14)
        .background(theme.cream, in: RoundedRectangle(cornerRadius: SproutTheme.Radius.section))
    }

    private func voiceWall(_ theme: SproutTheme) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("家人声音墙").font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(editions.voices) { voice in
                        NavigationLink {
                            familyDestination(voice)
                        } label: { voiceBadge(voice.title, relation: voice.relation, theme: theme) }
                            .buttonStyle(.plain)
                    }
                    NavigationLink {
                        ReadAlongShelf(store: store, editions: editions, initialVoice: .device) { ReadAlongStudioView(store: store) }
                    } label: {
                        VStack(spacing: 4) {
                            SproutMascot(pose: .holdBook, size: 48)
                            Text("设备旁白").font(SproutTheme.meta)
                        }.frame(minWidth: 64, minHeight: 64)
                    }.buttonStyle(.plain)
                    if editions.voices.isEmpty {
                        addVoice(.mother, theme: theme)
                        addVoice(.father, theme: theme)
                    } else {
                        addVoice(.other, theme: theme)
                    }
                }.padding(.vertical, 3)
            }.scrollIndicators(.hidden)
        }
    }

    @ViewBuilder private func familyDestination(_ voice: FamilyVoiceClient.ListeningVoice) -> some View {
        if let (book, narration) = editions.latest(for: voice.voiceId, in: books) {
            LibraryReaderView(store: store, book: book, autoplay: true, initialEdition: narration.editionId)
        } else {
            ReadAlongShelf(store: store, editions: editions, initialVoice: .family(voice.voiceId)) {
                ReadAlongStudioView(store: store)
            }
        }
    }

    private func addVoice(_ relation: VoiceRelation, theme: SproutTheme) -> some View {
        ParentAccessLink(relation == .other ? "录一个" : relation.label + "录一个", systemImage: "plus.circle.fill") {
            if client.canManageVoices { VoiceEnrollmentView(initialRelation: relation) }
            else { FamilyVoiceView() }
        }
        .font(SproutTheme.meta)
        .frame(minWidth: 75, minHeight: 64)
        .padding(.horizontal, 7)
        .overlay(Capsule().strokeBorder(theme.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])))
    }

    private func voiceBadge(_ label: String, relation: VoiceRelation, theme: SproutTheme) -> some View {
        let icon: String
        switch relation {
        case .mother, .grandmother: icon = "person.crop.circle.fill"
        case .father, .grandfather: icon = "person.crop.circle.badge.checkmark"
        case .other: icon = "person.2.circle.fill"
        }
        return VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 36))
                .foregroundStyle(theme.ink)
                .frame(width: 50, height: 50)
                .background((relation == .mother || relation == .grandmother ? theme.chinese : theme.english).opacity(0.36), in: Circle())
            Text(label).font(SproutTheme.meta).lineLimit(1)
        }.frame(minWidth: 64, minHeight: 64)
    }

    private func shelf(_ title: String, icon: String, items: [LibraryBook], theme: SproutTheme) -> some View {
        shelf(title, icon: icon, items: items, theme: theme) {
            ReadAlongSimpleShelf(store: store, title: title, books: items)
        }
    }

    private func shelf<Destination: View>(_ title: String, icon: String, items: [LibraryBook], theme: SproutTheme,
                                          @ViewBuilder destination: () -> Destination) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon).font(SproutTheme.heading).accessibilityAddTraits(.isHeader)
                Spacer()
                NavigationLink(destination: destination()) {
                    Label("看全部", systemImage: "arrow.right.circle.fill")
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 48)
                }.buttonStyle(.plain)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items, id: \.versionID) { book in
                        ReadAlongHomeTile(store: store, book: book, editions: editions.byBook[book.versionID, default: []],
                                          resume: title == "继续收听").frame(width: 150)
                    }
                    NavigationLink(destination: destination()) {
                        Label(items.isEmpty ? "看看这个主题" : "看全部", systemImage: "arrow.right.circle.fill")
                            .font(SproutTheme.bookTitle)
                            .frame(width: 130, height: items.isEmpty ? 58 : 108)
                            .modifier(SproutCard(radius: SproutTheme.Radius.book))
                    }.buttonStyle(.plain)
                }
                .padding(.vertical, 3)
            }.scrollIndicators(.hidden)
        }
    }

    private func languageEntries(_ theme: SproutTheme) -> some View {
        HStack(spacing: 12) {
            ForEach(ReadAlongLanguage.allCases) { language in
                let titles = books.filter { ReadAlongLanguage(locale: $0.language) == language }
                NavigationLink {
                    ReadAlongShelf(store: store, editions: editions, entryLanguage: language) { ReadAlongStudioView(store: store) }
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        Label(language.title, systemImage: "books.vertical.fill").font(SproutTheme.bookTitle)
                        Text("\(titles.count) 本").font(SproutTheme.meta)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading).padding(10)
                    .background((language == .chinese ? theme.chinese : theme.english).opacity(0.26),
                                in: RoundedRectangle(cornerRadius: SproutTheme.Radius.section))
                }.buttonStyle(.plain)
            }
        }
    }

    private func creation(_ theme: SproutTheme) -> some View {
        VStack(spacing: 8) {
            SproutMascot(pose: .point, size: 76)
            Text("编一个只属于你的故事").font(SproutTheme.heading)
            ParentAccessLink("AI 生成一本", systemImage: "sparkles", readAlongTone: .purple) {
                ReadAlongStudioView(store: store)
            }
        }.frame(maxWidth: .infinity).padding(14)
            .background(theme.ai.opacity(0.20), in: RoundedRectangle(cornerRadius: SproutTheme.Radius.section))
    }

    private func refreshTonight() {
        if let profile = store.family?.profileID {
            let next = ReadAlongLocalPreferences(profile: profile).tonight
            if next != tonight { tonight = next }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

extension LibraryStore {
    var readAlongBooks: [LibraryBook] {
        books.filter { book in
            ReadAlongBook.title(book.versionID) != nil ||
                (book.shelvedAt != nil && !LibraryTemplate.adventures.contains { $0.versionID == book.versionID })
        }
    }
}

struct ReadAlongCover: View {
    let book: LibraryBook
    let profile: UUID?

    var body: some View {
        StoryPageArtwork(profileID: profile, bookID: book.id, versionID: book.versionID, page: 0, fallbackStyle: book.art)
            .allowsHitTesting(false)
    }
}

struct ReadAlongSimpleShelf: View {
    @ObservedObject var store: LibraryStore
    let title: String
    let books: [LibraryBook]
    @Environment(\.sproutTheme) private var theme

    var body: some View {
        ScrollView {
            if books.isEmpty {
                SproutMessage(text: "这里还没有故事，一起编一本吧。")
                ParentAccessLink("编一本我的故事", systemImage: "sparkles", readAlongTone: .purple) {
                    ReadAlongStudioView(store: store)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: 12)], spacing: 12) {
                    ForEach(books, id: \.versionID) { book in ReadAlongHomeTile(store: store, book: book) }
                }.padding(16)
            }
        }
        .foregroundStyle(theme.ink)
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(title)
        .toolbar(.visible, for: .navigationBar)
    }
}

struct ReadAlongTonightEditor: View {
    @ObservedObject var store: LibraryStore
    @State private var selected = [UUID]()

    var body: some View {
        List {
            Section("按今晚想听的顺序选择") {
                ForEach(store.readAlongBooks, id: \.versionID) { book in
                    Button {
                        if selected.contains(book.versionID) { selected.removeAll { $0 == book.versionID } }
                        else { selected.append(book.versionID) }
                        if let profile = store.family?.profileID {
                            ReadAlongLocalPreferences(profile: profile).tonight = selected
                        }
                    } label: {
                        HStack {
                            Text(book.title)
                            Spacer()
                            if let order = selected.firstIndex(of: book.versionID) {
                                Text("\(order + 1)").font(.headline.monospacedDigit())
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("今晚的书")
        .onAppear {
            if let profile = store.family?.profileID { selected = ReadAlongLocalPreferences(profile: profile).tonight }
        }
    }
}
