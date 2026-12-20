import SwiftUI

struct CottageAvatar: View {
    let outfit: CottageWardrobe
    var body: some View {
        ZStack {
            ForEach(["kid" + String(outfit.portrait)] + outfit.layers, id: \.self) { key in
                if let url = ReadAlongBook.media("Cottage/" + key + ".png"),
                   let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            }
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}

struct ReadAlongStars: View {
    let profile: UUID
    @ObservedObject var store: LibraryStore
    let books: [LibraryBook]
    @State private var look = CottageWardrobe()
    @State private var activity = ReadAlongActivity()
    @State private var preview: CottageItem?
    @State private var category = "帽子"
    private var preferences: ReadAlongLocalPreferences { .init(profile: profile) }
    private var titles: [UUID: String] {
        Dictionary(books.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }
    private let palette = SproutTheme.day
    private var next: CottageItem? {
        CottageItem.all.first { $0.target > activity.starCount }
    }

    @Environment(\.verticalSizeClass) private var verticalSize
    var body: some View {
        VStack(spacing: 0) {
            stage.padding(.horizontal, 18).frame(maxWidth: 600)
            if let preview {
                unlockHint(preview)
            }
            ScrollView {
                VStack(spacing: 14) {
                    if preview == nil, let next {
                        Text("再收集 \(next.target - activity.starCount) 颗星，解锁" + next.name)
                            .font(.subheadline.bold())
                        ProgressView(value: Double(activity.starCount), total: Double(next.target))
                            .tint(palette.accent)
                    }
                    HStack {
                        ForEach(0..<3, id: \.self) { i in
                            Button {
                                preview = nil
                                look.portrait = i
                                preferences.outfit = look
                            } label: {
                                CottageAvatar(outfit: .init(portrait: i)).frame(width: 62)
                                    .background(look.portrait == i ? palette.mint : .white, in: Circle())
                            }.accessibilityLabel(["青芽短发","花朵双髻","蓝衣齐刘海"][i])
                        }
                    }.buttonStyle(.plain)
                    Picker("装扮", selection: $category) {
                        ForEach(["帽子","衣服","鞋子","伙伴","房间"], id: \.self) { Text($0).tag($0) }
                    }.pickerStyle(.segmented).onChange(of: category) { preview = nil }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 106))]) {
                        ForEach(CottageItem.all.filter { $0.slot == category }) { item in tile(item) }
                    }
                    Text("每天同一本只得一颗星，每天最多三颗。装扮不会花掉星星。")
                        .font(.footnote).foregroundStyle(palette.secondary)
                    Divider()
                    Text("故事纪念册").font(SproutTheme.heading)
                    if activity.stars.isEmpty { Text("听完第一本故事，就能领一件纪念品。") }
                    ForEach(activity.stars, id: \.self) { id in
                        if let title = titles[id] {
                            let key = activity.souvenirs?[id] ?? CottageItem.souvenir(title)
                            LabeledContent(title, value: CottageItem.all.first { $0.id == key }?.name ?? "故事星")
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
            RoundedRectangle(cornerRadius: 30)
                .fill(room == "night" ? SproutTheme.bedtime.background : (room == "forest" ? palette.mint : palette.sky))
            HStack {
                Image(systemName: room == "forest" ? "tree.fill" : "moon.stars.fill")
                Spacer()
                Image(systemName: room == "forest" ? "leaf.fill" : "cloud.fill")
            }.font(.largeTitle).foregroundStyle(.white).padding(26)
            Ellipse().fill(.black.opacity(0.08)).frame(width: 112, height: 11)
                .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 6)
            CottageAvatar(outfit: displayed)
        }.frame(height: verticalSize == .compact ? 108 : 198)
        .overlay(alignment: .topLeading) {
            if let preview {
                Button { self.preview = nil } label: {
                    Label("预览 " + preview.name, systemImage: "xmark.circle.fill")
                        .font(.caption.bold()).padding(9).background(.white, in: Capsule())
                }.buttonStyle(.plain).padding(8).accessibilityLabel("退出预览")
            }

        }.overlay(alignment: .topTrailing) {
            Label(String(activity.starCount), systemImage: "star.fill")
                .font(.headline).padding(10).background(.white, in: Capsule()).padding(10)
        }
    }

    private func tile(_ item: CottageItem) -> some View {
        let available = activity.unlocked(item, books: titles)
        let selected = look.worn[category] == item.id
        let trying = preview?.id == item.id
        return Button {
            guard available else { preview = trying ? nil : item; return }
            preview = nil
            look.toggle(item)
            preferences.outfit = look
        } label: {
            VStack {
                if category == "房间" {
                    Image(systemName: item.id == "night" ? "moon.stars.fill" : "tree.fill").font(.largeTitle).frame(height: 88)
                } else if let url = ReadAlongBook.media("Cottage/" + item.id + ".png"),
                          let image = UIImage(contentsOfFile: url.path) {
                    Color.clear.frame(height: 86).overlay {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: 148, height: 148)
                            .offset(x: category == "伙伴" ? -42 : 0, y: imageOffset)
                    }.clipped()
                }
                Text(item.name).font(.subheadline.bold())
                Text(available ? (selected ? "✓ 已选 · 取下" : "使用") : (trying ? "取消预览" : "🔒 试试看"))
                    .font(.caption).multilineTextAlignment(.center)
            }.padding(8).frame(maxWidth: .infinity, minHeight: 150)
                .background(trying ? palette.cream : (selected ? palette.mint : .white), in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain)
            .accessibilityHint(available ? "点击使用或取下" : requirement(item))
    }

    private var imageOffset: CGFloat {
        switch category {
        case "帽子": 38
        case "鞋子": -53
        case "伙伴": -39
        default: -29
        }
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
        guard item.target == 0 else { return nil }
        return books.first { CottageItem.souvenir($0.title) == item.id }
    }

    private func requirement(_ item: CottageItem) -> String {
        if item.target > 0 { return "再收集 " + String(max(0, item.target - activity.starCount)) + " 颗星解锁" }
        if item.target < 0 { return "同一本听满五天" }
        if let source = sourceBook(item) { return "听完" + source.title + "解锁" }
        return "暂时没有可解锁这件装扮的绘本"
    }
}
