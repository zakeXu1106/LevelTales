import Foundation
import StoreKit
import SwiftUI

@MainActor
final class LearningPurchases: ObservableObject {
    typealias GenerationReservation = LearningGenerationQuota.Reservation

    static let productID = "leveltales.fullaccess"

    @Published private(set) var isUnlocked = false
    @Published private(set) var product: Product?
    @Published private(set) var isLoadingProduct = true
    @Published private(set) var isWorking = false
    @Published private(set) var status: String?

    private var quota: LearningGenerationQuota
    private let now: () -> Date
    private let familySharingConfigured = Bundle.main.object(forInfoDictionaryKey: "LearningFamilySharingEnabled") as? Bool == true
    private var entitlements = LearningEntitlementState()
    private var entitlementRevision = 0
    private var entitlementCheck: Task<Void, Never>?
    private var transactionUpdates: Task<Void, Never>?

    init(
        preferences: UserDefaults = .standard,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = { .now }
    ) {
        self.quota = LearningGenerationQuota(defaults: preferences, calendar: calendar)
        self.now = now
        guard !ProductScope.current.localPreview else {
            isLoadingProduct = false
            return
        }

        transactionUpdates = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                guard let self, !Task.isCancelled else { return }
                guard case let .verified(transaction) = result, let entry = Self.entitlement(for: transaction) else { continue }
                self.applyEntitlement(entry)
                await transaction.finish()
                await self.refreshEntitlements()
            }
        }
        entitlementCheck = Task { [weak self] in
            guard let self else { return }
            await self.refreshEntitlements()
        }
        Task { [weak self] in
            guard let self else { return }
            await self.fetchProduct()
        }
    }

    deinit {
        entitlementCheck?.cancel()
        transactionUpdates?.cancel()
    }

    var hasGenerationAllowance: Bool {
        quota.hasAllowance(at: now(), unlocked: isUnlocked)
    }

    var familySharingAllowed: Bool {
        familySharingConfigured && product?.isFamilyShareable == true
    }

    func prepareForGeneration() async {
        await entitlementCheck?.value
    }

    func reserveGeneration() -> GenerationReservation? {
        quota.reserve(at: now(), unlocked: isUnlocked)
    }

    func finishGeneration(_ reservation: GenerationReservation, deliveredGeneratedStory: Bool) {
        let previouslyAllowed = hasGenerationAllowance
        quota.finish(reservation, deliveredGeneratedStory: deliveredGeneratedStory)
        if hasGenerationAllowance != previouslyAllowed { objectWillChange.send() }
    }

    func loadProduct() async {
        guard !isLoadingProduct, product == nil else { return }
        isLoadingProduct = true
        await fetchProduct()
    }

    private func fetchProduct() async {
        defer { isLoadingProduct = false }
        let products = try? await Product.products(for: [Self.productID])
        let previouslyAllowedFamilySharing = familySharingAllowed
        product = products?.first { $0.id == Self.productID && $0.type == .nonConsumable }
        if previouslyAllowedFamilySharing != familySharingAllowed {
            await refreshEntitlements()
        }
    }

    func purchase(appAccountToken: UUID? = nil) async {
        guard !isUnlocked, !isWorking, let product else { return }
        isWorking = true
        status = nil
        defer { isWorking = false }
        do {
            let options: Set<Product.PurchaseOption> = appAccountToken.map { [.appAccountToken($0)] } ?? []
            switch try await product.purchase(options: options) {
            case .success(.verified(let transaction)):
                guard let entry = Self.entitlement(for: transaction) else {
                    status = "暂时无法验证这笔购买。请稍后尝试恢复购买。"
                    return
                }
                applyEntitlement(entry)
                await transaction.finish()
                await refreshEntitlements()
            case .success:
                status = "暂时无法验证这笔购买。请稍后尝试恢复购买。"
            case .pending:
                status = "购买正在等待批准。通过后将自动解锁。"
            case .userCancelled:
                break
            @unknown default:
                status = "暂时无法确认购买状态，请稍后再试。"
            }
        } catch {
            status = "购买未能完成，请稍后再试。"
        }
    }

    func restore() async {
        guard !isWorking else { return }
        isWorking = true
        status = nil
        defer { isWorking = false }
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if !isUnlocked {
                status = "未找到可恢复的购买。"
            }
        } catch {
            status = "暂时无法恢复购买，请稍后再试。"
        }
    }

    func signedReadAlongTransaction() async -> String? {
        guard let result = await StoreKit.Transaction.latest(for: Self.productID),
              case let .verified(transaction) = result, Self.entitlement(for: transaction) != nil else { return nil }
        return result.jwsRepresentation
    }

    private func refreshEntitlements() async {
        entitlementRevision += 1
        let revision = entitlementRevision
        var entries: [LearningEntitlementState.Entry] = []
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case let .verified(transaction) = result, let entry = Self.entitlement(for: transaction) else { continue }
            entries.append(entry)
        }
        guard revision == entitlementRevision, !Task.isCancelled else { return }
        entitlements.replace(with: entries, familySharingAllowed: familySharingAllowed)
        publishEntitlement()
    }

    private func applyEntitlement(_ entry: LearningEntitlementState.Entry) {
        entitlementRevision += 1
        entitlements.apply(entry, familySharingAllowed: familySharingAllowed)
        publishEntitlement()
    }

    private func publishEntitlement() {
        if isUnlocked != entitlements.isUnlocked { isUnlocked = entitlements.isUnlocked }
    }

    private static func entitlement(for transaction: StoreKit.Transaction) -> LearningEntitlementState.Entry? {
        guard transaction.productID == productID, transaction.productType == .nonConsumable else { return nil }
        let ownership: LearningEntitlementState.Entry.Ownership
        switch transaction.ownershipType {
        case .purchased: ownership = .purchased
        case .familyShared: ownership = .familyShared
        default: ownership = .unsupported
        }
        return .init(id: transaction.id, isRevoked: transaction.revocationDate != nil, ownership: ownership)
    }
}

struct LearningPurchaseView: View {
    @ObservedObject var purchase: LearningPurchases
    @EnvironmentObject private var session: ParentSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section("故事生成") {
                Text("每天可免费生成一个故事。一次购买即可不限次数地生成故事。")
                Text("无订阅，无广告。学习数据仅保存在此设备。")
                if purchase.familySharingAllowed {
                    Text("支持 Apple 家人共享。")
                }
            }
            Section("购买") {
                if purchase.isUnlocked {
                    Label("已解锁不限次数生成", systemImage: "checkmark.circle")
                } else {
                    if let product = purchase.product {
                        Button("一次购买 · \(product.displayPrice)") {
                            session.refresh()
                            guard session.isOpen else { return }
                            Task { await purchase.purchase() }
                        }
                        .disabled(purchase.isWorking)
                    } else if purchase.isLoadingProduct {
                        ProgressView("正在读取商品信息")
                    } else {
                        Text("暂时无法读取商品信息。")
                        Button("重试") { Task { await purchase.loadProduct() } }
                    }
                    Button("恢复购买") {
                        session.refresh()
                        guard session.isOpen else { return }
                        Task { await purchase.restore() }
                    }
                    .disabled(purchase.isWorking)
                    if purchase.isWorking { ProgressView() }
                    if let status = purchase.status { Text(status) }
                }
            }
        }
        .navigationTitle("解锁故事生成")
        .onChange(of: purchase.isUnlocked) { _, unlocked in
            if unlocked { dismiss() }
        }
    }
}
