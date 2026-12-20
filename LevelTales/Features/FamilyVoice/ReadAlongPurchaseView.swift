import SwiftUI
import StoreKit

struct ReadAlongAllowance: Decodable {
    let familyId: UUID
    let paid: Bool
    let storyLimit: Int
    let storiesUsed: Int
    let storiesReserved: Int?

    var availableStories: Int { max(0, storyLimit - storiesUsed - (storiesReserved ?? 0)) }
    let voiceLimit: Int
    let voicesUsed: Int
    let bundledVoice: Bool
    let trialState: String?
    var packRemaining: Int? = nil
    var monthlyStories: Int? = nil
    var offerMonthly: Int? = nil
    var nextSource: String? = nil
    var trialLabel: String? {
        guard !bundledVoice else { return nil }
        return switch trialState {
        case "available": "可免费制作 1 次"
        case "reserved": "制作中"
        case "spent": "已使用"
        default: "请刷新权益"
        }
    }
}

@MainActor
struct ReadAlongPurchaseView: View {
    @ObservedObject var purchase: LearningPurchases
    @ObservedObject private var client = FamilyVoiceClient.shared
    @EnvironmentObject private var gate: ParentSession
    @State private var allowance: ReadAlongAllowance?
    @State private var status: String?
    @State private var loading = false
    @State private var packs: [Product] = []
    private let packIDs = ["leveltales.story.1", "leveltales.story.5"]

    var body: some View {
        #if DEBUG
        if ProductScope.current.localPreview {
            PreviewAccessView()
        } else {
            serviceView
        }
        #else
        serviceView
        #endif
    }

    private var serviceView: some View {
        Form {
            Section("家庭额度") {
                Text("8 页或 12 页用 1 个名额，16 页用 2 个名额。大纲免费。").font(.footnote)
                if let allowance {
                    LabeledContent("可用绘本名额", value: "\(allowance.availableStories) 个")
                    if let n = allowance.monthlyStories {
                        Text("每月含 \(n) 个名额，当月有效。优先使用月赠名额。")
                    }
                    if let n = allowance.packRemaining {
                        LabeledContent("其中加购余额", value: "\(n) 个")
                    }
                    if let reserved = allowance.storiesReserved, reserved > 0 {
                        LabeledContent("暂占名额", value: "\(reserved)")
                    }
                    LabeledContent("家庭音色", value: "\(allowance.voicesUsed) / \(allowance.voiceLimit)")
                    LabeledContent("其他内置书家庭版", value: allowance.bundledVoice ? "已解锁" : "买断解锁")
                    if let label = allowance.trialLabel {
                        LabeledContent("《龟兔赛跑》家庭版", value: label)
                    }
                } else {
                    Text("免费克隆 1 位家人，同一人可免费重录 2 次。首个免费名额可制作 8 或 12 页绘本，含一次家庭配音，和指定内置书分开计算。")
                }
                if !client.isParentSession {
                    NavigationLink("连接家庭账号") { FamilyVoiceView() }
                }
            }
            if let allowance, allowance.paid, allowance.availableStories < 2, allowance.packRemaining != nil {
                Section("加购绘本 · 不随月份清零") {
                    if packs.isEmpty { Text("暂时没有可用的次数包") }
                    ForEach(packs, id: \.id) { pack in
                        Button("\(pack.displayName) · \(pack.displayPrice)") {
                            Task { await perform { await buy(pack, family: allowance.familyId) } }
                        }.disabled(loading)
                    }
                }
            }
            Section("买断解锁") {
                if allowance?.paid == true {
                    Label("已解锁更多绘本和家庭音色", systemImage: "checkmark.circle")
                } else if let product = purchase.product, let allowance, !purchase.isUnlocked {
                    if let count = allowance.offerMonthly { Text("每月含 \(count) 个名额，当月有效。") }
                    Button("一次购买 · \(product.displayPrice)") {
                        Task { await perform { await purchase.purchase(appAccountToken: allowance.familyId) } }
                    }.disabled(loading)
                } else if purchase.isLoadingProduct || loading {
                    ProgressView()
                } else if client.isParentSession && !purchase.isUnlocked {
                    Text("暂时无法读取购买商品。")
                    Button("重新读取") { Task { await purchase.loadProduct(); await refresh(sync: false) } }
                }
                Button("恢复购买") { Task { await perform { await purchase.restore() } } }
                    .disabled(loading || !client.isParentSession)
                if let note = status ?? purchase.status { Text(note).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("购买与恢复")
        .task(id: client.generation) {
            allowance = nil
            status = nil
            await refresh(sync: true)
            if let family = allowance?.familyId, allowance?.packRemaining != nil {
                packs = (try? await Product.products(for: packIDs)) ?? []
                for await result in StoreKit.Transaction.unfinished {
                    await deliver(result, family: family)
                }
            }
        }
        .onChange(of: purchase.isUnlocked) { _, _ in
            if !loading { Task { await refresh(sync: true) } }
        }
    }

    private func buy(_ pack: Product, family: UUID) async {
        do {
            switch try await pack.purchase(options: [.appAccountToken(family)]) {
            case .success(let result): await deliver(result, family: family)
            case .pending: status = "正在等待购买批准。"
            case .userCancelled: break
            @unknown default: status = "请稍后查看购买结果。"
            }
        } catch { status = "购买暂未完成，请稍后再试。" }
    }

    private func deliver(_ result: VerificationResult<StoreKit.Transaction>, family: UUID) async {
        guard case .verified(let tx) = result, packIDs.contains(tx.productID),
              tx.appAccountToken == family, allowance?.familyId == family, client.isParentSession else { return }
        do {
            let response = try await client.object("/read-along/storekit", "POST", ["transaction": result.jwsRepresentation])
            let updated = try JSONDecoder().decode(ReadAlongAllowance.self, from: JSONSerialization.data(withJSONObject: response))
            guard updated.familyId == family, updated.packRemaining != nil else { return }
            await tx.finish()
            if allowance?.familyId == family { allowance = updated }
        } catch { status = "名额尚未到账，请稍后重新打开本页同步，无需再次购买。" }
    }

    private func perform(_ action: @MainActor () async -> Void) async {
        gate.refresh()
        guard gate.isOpen, !loading, client.isParentSession else { return }
        loading = true
        defer { loading = false }
        status = nil
        await action()
        await refresh(sync: true)
    }

    private func refresh(sync: Bool) async {
        guard client.isParentSession else { return }
        do {
            allowance = try await client.decode(ReadAlongAllowance.self, "/read-along/entitlements")
            if sync, let signed = await purchase.signedReadAlongTransaction() {
                let response = try await client.object("/read-along/storekit", "POST", ["transaction": signed])
                allowance = try JSONDecoder().decode(ReadAlongAllowance.self, from: JSONSerialization.data(withJSONObject: response))
            }
        } catch is CancellationError {} catch { status = error.localizedDescription }
    }
}
