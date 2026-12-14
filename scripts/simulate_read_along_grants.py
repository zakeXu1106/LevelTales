"""Offline design check only. No StoreKit, database, network or production grants."""
from dataclasses import dataclass


@dataclass(frozen=True)
class Grant:
    transaction: str
    kind: str
    books: int
    updated: int
    expires: int | None = None
    refunded: bool = False


def simulate(events, now):
    """Replay verified events using the newest state of each purchase, independently by product."""
    latest = {}
    for event in events:
        if event.kind not in {"buyout", "subscription", "extra"} or not event.transaction or event.books < 0:
            raise ValueError("invalid fixture")
        if (event.kind == "subscription") != (event.expires is not None):
            raise ValueError("only subscriptions must have an expiry")
        if event.updated > now:
            continue
        previous = latest.get(event.transaction)
        if previous and previous.kind != event.kind:
            raise ValueError("transaction product changed")
        if not previous or (event.updated, event.refunded) > (previous.updated, previous.refunded):
            latest[event.transaction] = event
    active = [item for item in latest.values() if not item.refunded and
              (item.expires is None or item.expires > now)]
    # Overlapping subscription periods and restored buyouts never double the base grant.
    return {"buyout": max((i.books for i in active if i.kind == "buyout"), default=0),
            "subscription": max((i.books for i in active if i.kind == "subscription"), default=0),
            "extra": sum(i.books for i in active if i.kind == "extra")}
