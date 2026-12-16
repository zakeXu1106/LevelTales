import Foundation

enum ReadAlongPlaybackRate: Double, CaseIterable {
    static let key = ProductScope.current.preferenceKey("readAlong.playbackRate")
    case slow = 0.8, normal = 1.0, quick = 1.2

    var display: String {
        switch self {
        case .slow: "0.8×"
        case .normal: "1.0×"
        case .quick: "1.2×"
        }
    }

    static func allowed(_ value: Double) -> Double { Self(rawValue: value)?.rawValue ?? normal.rawValue }
}

enum ReadAlongTemporarySpeech {
    static func liveRate(language: String, speed: Double) -> Float {
        let base: Float = language.hasPrefix("zh") ? rate() : 0.45
        return base * Float(ReadAlongPlaybackRate.allowed(speed))
    }

    static func rate(multiplier: Float = 1) -> Float {
        if multiplier < 1 { return 0.45 }
        if multiplier > 1 { return 0.50 }
        return 0.47
    }

    static let settingsPath = "设置 → 辅助功能 → 阅读与朗读（部分版本为「朗读内容」）→ 声音 → 中文。请选择已标记为增强版或高级版的音色并下载。"
}

struct ReadAlongListeningBudget {
    static let limitKey = ProductScope.current.preferenceKey("readAlong.listening.limit")
    private static let dayKey = ProductScope.current.preferenceKey("readAlong.listening.day")
    private static let usedKey = ProductScope.current.preferenceKey("readAlong.listening.used")

    let preferences: UserDefaults

    func allowed(seconds: Double = 0, at date: Date = .now, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: date)
        let formerDay = preferences.object(forKey: Self.dayKey) as? Date
        let prior = formerDay.map { calendar.isDate($0, inSameDayAs: day) } == true
            ? preferences.double(forKey: Self.usedKey) : 0
        let used = prior + (seconds.isFinite ? max(0, seconds) : 0)
        if seconds > 0 || formerDay == nil {
            preferences.set(day, forKey: Self.dayKey)
            preferences.set(used, forKey: Self.usedKey)
        }
        let minutes = preferences.integer(forKey: Self.limitKey)
        return minutes <= 0 || used < Double(minutes) * 60
    }

    func clear() {
        for key in [Self.limitKey, Self.dayKey, Self.usedKey] { preferences.removeObject(forKey: key) }
    }
}

#if canImport(SwiftUI)
import SwiftUI
import UIKit

struct ReadAlongListeningSettings: View {
    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var voices = NarratorSettings()

    private func clock(_ minute: Binding<Int>) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: minute.wrappedValue / 60,
                                  minute: minute.wrappedValue % 60, second: 0, of: .now) ?? .now
        }, set: { minute.wrappedValue = NarratorSettings.localMinute($0) })
    }

    private var voiceOptions: some View {
        Section("自动选声") {
            Toggle("优先家人声", isOn: $voices.preferFamily)
            Toggle("英文书也用家人声", isOn: $voices.englishFamily)
            Toggle("男声参与", isOn: $voices.includeDad)
            Picker("英文口音", selection: $voices.accent) {
                Text("美式").tag(NarratorSettings.Accent.us)
                Text("英式").tag(NarratorSettings.Accent.gb)
            }
            DatePicker("睡前声开始", selection: clock($voices.start), displayedComponents: .hourAndMinute)
            DatePicker("睡前声结束", selection: clock($voices.end), displayedComponents: .hourAndMinute)
            Text("切换旁白会记住相同语言、相同场景的选择。只有已做好的家人旁白才会自动播放。")
                .font(.footnote)
            Button("恢复自动选声") { voices.choices.removeAll() }.disabled(voices.choices.isEmpty)
        }
    }

    @AppStorage(ReadAlongPlaybackRate.key) private var rate = ReadAlongPlaybackRate.normal.rawValue
    @AppStorage(ReadAlongListeningBudget.limitKey) private var limit = 0
    @AppStorage(ReadAlongLocalPreferences.bedtimeKey) private var bedtime = ReadAlongLocalPreferences.defaultBedtime
    @AppStorage(SproutFeedback.promptsKey) private var spokenPrompts = true
    @AppStorage(SproutFeedback.effectsKey) private var soundEffects = true

    var body: some View {
        Form {
            voiceOptions
            Picker("旁白语速", selection: $rate) {
                ForEach(ReadAlongPlaybackRate.allCases, id: \.rawValue) { option in
                    Text(option.rawValue.formatted(.number.precision(.fractionLength(1))) + "×").tag(option.rawValue)
                }
            }
            Text("之后播放按新语速变速，已下载的音频可以继续使用。").font(.footnote).foregroundStyle(.secondary)
            NavigationLink("下载增强版语音可提升朗读音质") {
                Form {
                    Text(ReadAlongTemporarySpeech.settingsPath)
                    Button("打开 iPhone 设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    Text("系统会打开 App 设置，请返回系统设置首页后按上方路径操作。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.navigationTitle("增强版语音")
            }
            Picker("每日收听上限", selection: $limit) {
                Text("不限制").tag(0)
                ForEach([10, 15, 20, 30, 45, 60], id: \.self) { Text("\($0) 分钟").tag($0) }
            }
            DatePicker("通常几点睡觉", selection: Binding(get: {
                Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(bedtime) * 60)
            }, set: { date in
                let time = Calendar.current.dateComponents([.hour, .minute], from: date)
                bedtime = (time.hour ?? 20) * 60 + (time.minute ?? 0)
            }), displayedComponents: .hourAndMinute)
            Toggle("儿童侧语音提示", isOn: $spokenPrompts)
            Toggle("儿童侧轻音效", isOn: $soundEffects)
            Text("上限按本机当天的旁白播放时长计算。").font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("收听设置")
        .onAppear { voices = NarratorSettings.load(owner: client.narrationCacheScope) }
        .onChange(of: voices) { voices.save(owner: client.narrationCacheScope) }
    }
}

@MainActor
struct ReadAlongReportView: View {
    let book: UUID
    let version: UUID

    @ObservedObject private var client = FamilyVoiceClient.shared
    @State private var reason = "inappropriate"
    @State private var sending = false
    @State private var message: String?

    var body: some View {
        Form {
            Picker("举报原因", selection: $reason) {
                Text("内容不适龄").tag("inappropriate")
                Text("插图有问题").tag("illustration")
                Text("旁白有问题").tag("audio")
                Text("其他问题").tag("other")
            }
            if ProductScope.current.localPreview {
                Button("模拟提交") { message = "体验模式下未向运营发送举报。" }
            } else if client.isParentSession {
                Button("提交给运营审核") {
                    sending = true
                    Task {
                        defer { sending = false }
                        do {
                            _ = try await client.object("/read-along/reports", "POST", [
                                "bookId": book.uuidString.lowercased(),
                                "versionId": version.uuidString.lowercased(),
                                "reason": reason,
                            ])
                            message = "已收到。家长可以先把这本书移出书架。"
                        } catch is CancellationError {} catch {
                            message = error.localizedDescription
                        }
                    }
                }
                .disabled(sending)
            } else {
                NavigationLink("连接家庭账号后提交") { FamilyVoiceView() }
            }
            if let message { Text(message) }
        }.navigationTitle("举报绘本")
    }
}
#endif
