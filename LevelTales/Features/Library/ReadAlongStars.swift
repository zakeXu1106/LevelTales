import SwiftUI

@MainActor private enum CottageFit {
    static let frames: [String: [String: [CGFloat]]] = {
        guard let url = ReadAlongBook.media("Cottage/fit4.json"), let data = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode([String: [String: [CGFloat]]].self, from: data)
        else { return [:] }
        return result
    }()
}

struct CottageAvatar: View {
    let outfit: CottageWardrobe
    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let unit = proxy.size.width / 720
                    ForEach(outfit.sprites, id: \.self) { key in
                        if let url = ReadAlongBook.media("Cottage/" + key + ".png"),
                           let image = UIImage(contentsOfFile: url.path) {
                            let box = CottageFit.frames[String(outfit.portrait)]?[key] ?? [720, 720, 0, 0]
                            Image(uiImage: image).resizable().interpolation(.high)
                                .frame(width: box[0] * unit, height: box[1] * unit)
                                .offset(x: box[2] * unit, y: box[3] * unit)
                        }
                    }
                }
            }.clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct CottagePortrait: View {
    let portrait: Int
    let size: CGFloat
    var hat: String? = nil
    private var portraitAsset: String {
        let index = hat.flatMap { Int($0.suffix(1)) } ?? CottageWardrobe(portrait: portrait).starter
        return "Cottage/v5/head" + String(portrait) + "-" + String(index) + ".png"
    }

    var body: some View {
        Circle().fill(SproutTheme.day.cream)
            .frame(width: size, height: size)
            .overlay {
                if let url = ReadAlongBook.media(portraitAsset),
                   let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: size * 2.52, height: size * 2.52)
                        .offset(y: size * 0.72)
                } else { SproutMascot(pose: .wave, size: size) }
            }
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .accessibilityHidden(true)
    }
}

struct ReadAlongStars: View {
    let profile: UUID
    @ObservedObject var store: LibraryStore
    let books: [LibraryBook]
    @State private var look = CottageWardrobe()
    @State private var activity = ReadAlongActivity()
    @State private var preview: CottageItem?
    @State private var category = "套装"
    @State private var interests: [String] = []
    private var preferences: ReadAlongLocalPreferences { .init(profile: profile) }
    private var titles: [UUID: String] {
        Dictionary(books.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }
    private let palette = SproutTheme.day
    private var next: CottageItem? {
        CottageItem.sets.filter { $0.target > activity.starCount }.min { $0.target < $1.target }
    }

    private var items: [CottageItem] {
        CottageItem.wardrobe.filter { $0.slot == category }
            .sorted { $0.target < $1.target }

    }

    @Environment(\.verticalSizeClass) private var verticalSize
    var body: some View {
        VStack(spacing: 0) {
            stage.padding(.horizontal, 18).frame(maxWidth: 600)

            ScrollView {
                VStack(spacing: 14) {
                    if let preview {
                        HStack {
                            Button { self.preview = nil } label: {
                                Label("退出试穿", systemImage: "xmark.circle.fill")
                                    .font(.subheadline.bold()).frame(minHeight: 44)
                            }
                            unlockHint(preview)
                        }.padding(.horizontal, 12)
                    } else {
                        ParentAccessLink("带主角去冒险", systemImage: "wand.and.stars", readAlongTone: .honey) {
                            ReadAlongStudioView(store: store)
                        }
                    }
                    HStack {
                        ForEach(0..<3, id: \.self) { i in
                            Button {
                                preview = nil
                                if look.portrait != i { look.resetClothing() }
                                look.portrait = i
                                preferences.outfit = look
                            } label: {
                                VStack(spacing: 3) {
                                    CottagePortrait(portrait: i, size: 48)
                                    Text(CottageWardrobe.names[i]).font(.caption.bold())
                                }.padding(6).frame(maxWidth: .infinity)
                                    .background(look.portrait == i ? palette.mint : .white, in: RoundedRectangle(cornerRadius: 21))
                            }.accessibilityLabel(CottageWardrobe.names[i])
                                .accessibilityAddTraits(look.portrait == i ? .isSelected : [])
                        }
                    }.buttonStyle(.plain)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(["套装","帽子","衣服","鞋子","伙伴","房间"], id: \.self) { slot in
                                Button {
                                    preview = nil
                                    category = slot
                                } label: {
                                    Text(slot).font(.subheadline.bold())
                                        .padding(.horizontal, 14).frame(minHeight: 44)
                                        .foregroundStyle(category == slot ? Color.white : palette.ink)
                                        .background(category == slot ? palette.accent : palette.secondarySurface, in: Capsule())
                                }.buttonStyle(.plain).accessibilityAddTraits(category == slot ? .isSelected : [])
                            }
                        }
                    }
                    if category == "套装" {
                        HStack {
                            Text("整套穿上，也能分开搭配").font(.footnote)
                            Spacer()
                            Button("恢复默认") {
                                preview = nil
                                look.resetClothing()
                                preferences.outfit = look
                            }.font(.footnote.bold()).frame(minHeight: 44)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 106))]) {
                        ForEach(items) { item in tile(item) }
                    }
                    if let next {
                        Text("再收集 \(next.target - activity.starCount) 颗星，解锁" + next.name)
                            .font(.subheadline.bold())
                        ProgressView(value: Double(activity.starCount), total: Double(next.target)).tint(palette.accent)
                    }
                    Text("每天同一本只得一颗星，每天最多三颗。小屋装扮不会花掉星星，绘本里的服装会随故事场景自然搭配。")
                        .font(.footnote).foregroundStyle(palette.secondary)
                    Divider()
                    DisclosureGroup("宝贝的兴趣 · " + (interests.isEmpty ? "未设置" : interests.joined(separator: "、"))) {
                        StoryInterestPicker(interests: Binding(
                            get: { interests },
                            set: { interests = $0; preferences.storyInterests = $0 }
                        ))
                    }.padding(14).modifier(SproutCard())
                    Text("故事纪念册").font(SproutTheme.heading)
                    if activity.stars.isEmpty { Text("听完第一本故事，就能领一件纪念品。") }
                    ForEach(activity.stars, id: \.self) { id in
                        if let title = titles[id] {
                            let key = activity.keepsake(id, title: title)
                            LabeledContent(title, value: CottageItem.wardrobe.first { $0.id == key }?.name ?? "故事星")
                        }
                    }
                }.padding(18).frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
        }
        .background(palette.background.ignoresSafeArea())
        .foregroundStyle(palette.ink)
        .navigationTitle("我的故事小屋")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear {
            look = preferences.outfit
            interests = preferences.storyInterests
            activity = preferences.activity
            if let day = activity.lastSurprise, day < Calendar.current.startOfDay(for: Date()) {
                activity.lastSurprise = nil
                preferences.activity = activity
            }
        }
    }

    private var displayed: CottageWardrobe { look.previewing(preview) }

    private var stage: some View {
        let room = displayed.worn["房间"]
        return ZStack {
            Color.clear.overlay {
                if let url = ReadAlongBook.media("Cottage/" + (room ?? "room") + ".jpg"),
                   let picture = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: picture).resizable()
                }
            }.clipShape(RoundedRectangle(cornerRadius: 26))
            Ellipse().fill(.black.opacity(0.08)).frame(width: 112, height: 11)
                .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 6)
            CottageAvatar(outfit: displayed)
        }.frame(height: verticalSize == .compact ? 106 : 222)
        .overlay(alignment: .topTrailing) {
            Label(String(activity.starCount), systemImage: "star.fill")
                .font(.headline).padding(10).background(.white, in: Capsule()).padding(10)
        }
    }

    private func fitting(_ item: CottageItem) -> CottageWardrobe {
        var candidate = look.previewing(item)
        candidate.worn["伙伴"] = nil
        return candidate
    }

    private func tile(_ item: CottageItem) -> some View {
        let available = activity.unlocked(item, books: titles)
        let selected = look.chosen(item.slot) == item.id
        let trying = preview?.id == item.id
        return Button {
            guard available else { preview = trying ? nil : item; return }
            preview = nil
            if item.slot == "套装" && !selected {
                look = look.previewing(item)
            } else { look.toggle(item) }
            preferences.outfit = look
        } label: {
            VStack {
                if category == "房间" || category == "伙伴" {
                    if let url = ReadAlongBook.media(category == "房间"
                        ? "Cottage/" + item.id + ".jpg" : "Cottage/icons/" + item.id + ".png"),
                       let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(height: 98).clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                } else {
                    CottageAvatar(outfit: fitting(item))
                        .frame(width: 98, height: 98)
                        .scaleEffect(item.slot == "帽子" ? 1.9 : (item.slot == "鞋子" ? 2.15 : (item.slot == "衣服" ? 1.44 : 1.0)),
                                     anchor: item.slot == "帽子" ? .top : .bottom)
                        .clipped()
                }
                Text(item.name).font(.subheadline.bold())
                Text(available ? (selected ? "已穿戴" : "使用") : (trying ? "取消预览" : (item.isCollection ? "★ " + String(item.target) + " · 试穿" : "试试看")))
                    .font(.caption).multilineTextAlignment(.center)
            }.padding(4).frame(maxWidth: .infinity, minHeight: 158)
                .overlay(alignment: .topTrailing) {
                    if selected || !available {
                        Image(systemName: selected ? "checkmark.circle.fill" : "lock.fill")
                            .font(.caption).padding(5).background(.white, in: Circle()).padding(4)
                    }
                }
                .background(trying ? palette.cream : (selected ? palette.mint : .white), in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain)
            .accessibilityHint(available ? "点击使用或恢复默认" : requirement(item))
    }

    @ViewBuilder private func unlockHint(_ item: CottageItem) -> some View {
        if let book = sourceBook(item) {
            NavigationLink {
                ReadAlongBookDetails(store: store, book: book)
            } label: {
                Label("听完《" + book.title + "》解锁", systemImage: "book.fill")
                    .font(.subheadline.bold()).foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
            }.padding(.horizontal, 16)
        } else {
            Text(requirement(item)).font(.subheadline.bold()).frame(minHeight: 44)
        }
    }

    private func sourceBook(_ item: CottageItem) -> LibraryBook? {
        guard item.target >= 0 else { return nil }
        return books.first { CottageItem.reward($0.id, title: $0.title) == item.id }
    }

    private func requirement(_ item: CottageItem) -> String {
        if item.target > 0 { return "再收集 " + String(max(0, item.target - activity.starCount)) + " 颗星解锁" }
        if item.target < 0 { return "同一本听满五天" }
        if let source = sourceBook(item) { return "听完" + source.title + "解锁" }
        return "暂时没有可解锁这件装扮的绘本"
    }
}

struct StoryProfileSummary: View {
    let look: CottageWardrobe
    let interests: [String]
    var body: some View {
        HStack(spacing: 12) {
            CottagePortrait(portrait: look.portrait, size: 52, hat: look.chosen("帽子"))
            VStack(alignment: .leading, spacing: 4) {
                Text(look.storyCastDescription + (interests.isEmpty ? "" : " · " + interests.joined(separator: "、")))
                    .font(.subheadline.bold())
                Text("绘本会锁定主角形象与陪伴伙伴，服装随故事场景自然搭配。可在故事小屋更换主角、伙伴与兴趣。")
                    .font(.footnote)
            }
        }
    }
}

struct StoryLookRestore: View {
    let look: CottageWardrobe
    let profile: UUID
    @State private var applied = false
    var body: some View {
        HStack {
            CottageAvatar(outfit: look).frame(width: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text("本书角色 · " + look.storyCastDescription).font(.subheadline.bold())
                Text("绘本服装随故事场景自然搭配；可把创作时的小屋装扮穿回小屋。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(applied ? "已穿回故事小屋" : "在小屋穿回当时装扮") {
                    let prefs = ReadAlongLocalPreferences(profile: profile)
                    var copy = look
                    copy.worn["房间"] = prefs.outfit.worn["房间"]
                    prefs.outfit = copy
                    applied = true
                }.disabled(applied).frame(minHeight: 44)
            }
        }
    }
}

struct StoryStarSheet: View {
    let reward: ReadingReward
    @ObservedObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var wearing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Label("读完一本，故事星 +1", systemImage: "star.fill")
                        .font(.title2.bold()).foregroundStyle(SproutTheme.day.ink)
                    let prefs = ReadAlongLocalPreferences(profile: reward.profile)
                    CottageAvatar(outfit: prefs.outfit.previewing(reward.unlocked ?? reward.next))
                        .frame(width: 172, height: 172)
                        .background(SproutTheme.day.mint, in: Circle())
                        .accessibilityHidden(true)
                    Text(reward.hint).font(.headline)
                    if let next = reward.next {
                        ProgressView(value: Double(reward.count), total: Double(next.target))
                            .tint(SproutTheme.day.accent)
                    }
                    Text("已攒 \(reward.count) 颗星 · 换装不扣星").font(.subheadline)
                    if let outfit = reward.unlocked {
                        Button(wearing ? "已穿上" : "穿上" + outfit.name) {
                            guard store.family?.profileID == reward.profile,
                                  prefs.activity.starCount >= outfit.target else { return }
                            prefs.outfit = prefs.outfit.previewing(outfit)
                            wearing = true
                        }.buttonStyle(ReadAlongJelly(tone: .honey)).disabled(wearing)
                    }
                    NavigationLink {
                        ReadAlongStars(profile: reward.profile, store: store,
                            books: store.historyBooks(signedIn: FamilyVoiceClient.shared.fullCatalogAccess))
                    } label: {
                        Label("去故事小屋换装", systemImage: "tshirt.fill")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(ReadAlongJelly(tone: .green))
                    Button("下次再换") { dismiss() }.frame(minHeight: 44)
                }.padding(24).multilineTextAlignment(.center)
            }
            .background(SproutTheme.day.background.ignoresSafeArea())
            .onAppear { wearing = false }
        }
        .preferredColorScheme(.light)
        .onChange(of: store.family?.profileID) { dismiss() }
    }
}
