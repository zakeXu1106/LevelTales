from unittest import TestCase

from scripts.simulate_read_along_grants import Grant, simulate


class GrantSimulationTests(TestCase):
    def test_duplicate_restore_and_subscription_expiry_leave_old_buyout_intact(self):
        old = Grant("original", "buyout", 11, 0)
        period = Grant("period", "subscription", 7, 10, expires=40)
        events = [old, period, old, period]
        self.assertEqual(simulate(events, 39), {"buyout": 11, "subscription": 7, "extra": 0})
        self.assertEqual(simulate(events, 40), {"buyout": 11, "subscription": 0, "extra": 0})

    def test_refund_survives_reordered_notifications_and_keeps_other_addons(self):
        events = [Grant("one", "extra", 5, 10, refunded=True), Grant("two", "extra", 3, 2),
                  Grant("one", "extra", 5, 1)]
        self.assertEqual(simulate(events, 9)["extra"], 8)
        self.assertEqual(simulate(events, 10)["extra"], 3)
