import SwiftUI

struct ReadAlongStars: View {
    let activity: ReadAlongActivity
    let books: [LibraryBook]
    private let theme = SproutTheme.bedtime

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                SproutMessage(text: activity.stars.isEmpty ? "听完故事，星星就会住进这里。" : "每本听完的故事，都是一颗星。",
                              pose: .sleep)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 14)], spacing: 24) {
                    ForEach(Array(activity.stars.enumerated()), id: \.element) { index, id in
                        if let title = books.first(where: { $0.id == id })?.title {
                            VStack(spacing: 10) {
                                Image(systemName: "star.fill").font(.system(size: index.isMultiple(of: 2) ? 40 : 28))
                                    .foregroundStyle(theme.star)
                                    .rotationEffect(.degrees(index.isMultiple(of: 2) ? -12 : 9))
                                    .accessibilityHidden(true)
                                Text(title).font(SproutTheme.meta).lineLimit(2)
                            }.frame(maxWidth: .infinity)
                                .accessibilityElement(children: .combine)
                        }
                    }
                }
            }.padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .background(theme.background.ignoresSafeArea())
        .foregroundStyle(theme.ink)
        .environment(\.sproutTheme, theme)
        .navigationTitle("故事星收集册")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}
