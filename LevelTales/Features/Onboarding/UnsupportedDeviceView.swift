import SwiftUI

struct UnsupportedDeviceView: View {
    var forStoryCreation = false

    var body: some View {
        ScrollView {
            ContentUnavailableView {
                Label("需要 Apple Intelligence", systemImage: "apple.intelligence")
            } description: {
                Text(forStoryCreation ? "自定义故事需要设备上的语言模型。你可以返回绘本中心阅读精选绘本，或在系统设置中启用 Apple Intelligence 后再回来。" : "LevelTales 需要运行 iOS 26 或更新版本、支持 Apple Intelligence 的 iPhone，例如 iPhone 15 Pro。若设备符合要求，请在系统设置中启用 Apple Intelligence，等待模型就绪后返回 App。")
            }
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
    }
}
