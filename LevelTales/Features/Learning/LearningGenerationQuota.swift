import Foundation

struct LearningGenerationQuota {
    struct Reservation: Equatable, Sendable {
        fileprivate let id = UUID()
        fileprivate let dayOfRequest: Date
        fileprivate let usesAllowance: Bool
    }

    private let defaults: UserDefaults
    private let calendar: Calendar
    private var pending: Reservation?
    private static let lastFreeDelivery = "learning.quota.lastFreeDelivery"

    init(defaults: UserDefaults, calendar: Calendar) {
        self.defaults = defaults
        self.calendar = calendar
    }

    func hasAllowance(at date: Date, unlocked: Bool) -> Bool {
        guard !unlocked, let last = defaults.object(forKey: Self.lastFreeDelivery) as? Date else { return true }
        return !calendar.isDate(last, inSameDayAs: date)
    }

    mutating func reserve(at date: Date, unlocked: Bool) -> Reservation? {
        guard pending == nil, hasAllowance(at: date, unlocked: unlocked) else { return nil }
        let reservation = Reservation(dayOfRequest: date, usesAllowance: !unlocked)
        pending = reservation
        return reservation
    }

    mutating func finish(_ reservation: Reservation, deliveredGeneratedStory: Bool) {
        guard pending == reservation else { return }
        pending = nil
        if reservation.usesAllowance && deliveredGeneratedStory {
            defaults.set(reservation.dayOfRequest, forKey: Self.lastFreeDelivery)
        }
    }
}
