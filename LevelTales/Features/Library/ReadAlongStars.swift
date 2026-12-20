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
    let books: [LibraryBook]
    @State private var look = CottageWardrobe()
    @State private var activity = ReadAlongActivity()
    @State private var category = "帽子"
    private var preferences: ReadAlongLocalPreferences { .init(profile: profile) }
    private var titles: [UUID: String] {
        Dictionary(books.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }
    private let palette = SproutTheme.day
    private var next: CottageItem? {
        CottageItem.all.first { $0.target > activity.starCount }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                stage
                if let next {
                    Text("再收集 \(next.target - activity.starCount) 颗星，解锁" + next.name)
                        .font(.subheadline.bold())
                    ProgressView(value: Double(activity.starCount), total: Double(next.target))
                        .tint(palette.accent)
                }
                HStack {
                    ForEach(0..<3, id: \.self) { i in
                        Button {
                            look.portrait = i
                            preferences.outfit = look
                        } label: {
                            CottageAvatar(outfit: .init(portrait: i)).frame(width: 62)
                                .background(look.portrait == i ? palette.mint : .white, in: Circle())
                        }.accessibilityLabel(["短发","双髻","卷发"][i])
                    }
                }.buttonStyle(.plain)
                Picker("装扮", selection: $category) {
                    ForEach(["帽子","衣服","鞋子","伙伴","房间"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 106))]) {
                    ForEach(CottageItem.all.filter { $0.slot == category }) { item in tile(item) }
                }
                Text("每天同一本只得一颗星，每天最多三颗。装扮不会花掉星星。")
                    .font(.footnote).foregroundStyle(palette.secondary)
                Text("故事纪念册").font(SproutTheme.heading)
                ForEach(activity.stars, id: \.self) { id in
                    if let title = titles[id] {
                        let key = activity.souvenirs?[id] ?? CottageItem.souvenir(title)
                        LabeledContent(title, value: CottageItem.all.first { $0.id == key }?.name ?? "故事星")
                    }
                }
            }.padding(18).frame(maxWidth: 600).frame(maxWidth: .infinity)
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

    private var stage: some View {
        let room = look.worn["房间"]
        return ZStack {
            RoundedRectangle(cornerRadius: 30)
                .fill(room == "night" ? SproutTheme.bedtime.background : (room == "forest" ? palette.mint : palette.sky))
            HStack {
                Image(systemName: room == "forest" ? "tree.fill" : "moon.stars.fill")
                Spacer()
                Image(systemName: room == "forest" ? "leaf.fill" : "cloud.fill")
            }.font(.largeTitle).foregroundStyle(.white).padding(26)
            CottageAvatar(outfit: look).frame(height: 246)
        }.overlay(alignment: .topTrailing) {
            Label(String(activity.starCount), systemImage: "star.fill")
                .font(.headline).padding(10).background(.white, in: Capsule()).padding(10)
        }
    }

    private func tile(_ item: CottageItem) -> some View {
        let available = activity.unlocked(item, books: titles)
        let selected = look.worn[category] == item.id
        var sample = CottageWardrobe(portrait: look.portrait)
        sample.toggle(item)
        return Button {
            look.toggle(item)
            preferences.outfit = look
        } label: {
            VStack {
                if category == "房间" {
                    Image(systemName: item.id == "night" ? "moon.stars.fill" : "tree.fill").font(.largeTitle).frame(height: 88)
                } else { CottageAvatar(outfit: sample).frame(height: 88) }
                Text(item.name).font(.subheadline.bold())
                Text(available ? (selected ? "已穿戴 · 取下" : "使用") : requirement(item))
                    .font(.caption).multilineTextAlignment(.center)
            }.padding(8).frame(maxWidth: .infinity, minHeight: 150)
                .background(selected ? palette.mint : .white, in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain).disabled(!available)
    }

    private func requirement(_ item: CottageItem) -> String {
        if item.target > 0 { return "收集 \(item.target) 颗星" }
        if item.target < 0 { return "同一本听满五天" }
        let source = books.first { CottageItem.souvenir($0.title) == item.id }
        return "听完" + (source?.title ?? "专属绘本")
    }
}
