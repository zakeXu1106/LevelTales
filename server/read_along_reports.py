"""Private parent book reports and an operator review queue."""
import re
from uuid import UUID

from . import core


def install(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS read_along_report (
            id TEXT PRIMARY KEY, member TEXT NOT NULL REFERENCES member(id),
            book TEXT NOT NULL, version TEXT NOT NULL, reason TEXT NOT NULL,
            state TEXT NOT NULL, created INTEGER NOT NULL, reviewed INTEGER,
            UNIQUE(member,version,reason)
        );
    """)


def _identifier(body, field):
    try:
        value = body.get(field)
        if not isinstance(value, str):
            raise ValueError
        return str(UUID(value))
    except ValueError:
        raise core.APIError(422, "invalid_book_report") from None


def handle(db, actor, method, path, body):
    if path == "/read-along/reports" and method == "POST":
        core._parent(actor)
        if not actor["adult"]:
            raise core.APIError(403, "adult_verification_required")
        book, version = (_identifier(body, field) for field in ("bookId", "versionId"))
        reason = body.get("reason")
        if not isinstance(reason, str) or reason not in {"inappropriate", "illustration", "audio", "other"}:
            raise core.APIError(422, "invalid_book_report")
        existing = db.execute("SELECT book_id FROM book_version WHERE id=?", (version,)).fetchone()
        if existing:
            if existing["book_id"] != book:
                raise core.APIError(422, "invalid_book_report")
            core.check_version(db, actor, version)
        known = db.execute("SELECT * FROM read_along_report WHERE member=? AND version=? AND reason=?",
                           (actor["member"], version, reason)).fetchone()
        if known:
            return 200, {"id": known["id"], "status": known["state"]}
        identifier = core.new_id()
        db.execute("INSERT INTO read_along_report VALUES (?,?,?,?,?,'open',?,NULL)",
                   (identifier, actor["member"], book, version, reason, core.now()))
        return 201, {"id": identifier, "status": "open"}

    if path == "/admin/read-along-reports" and method == "GET":
        core.require_admin(actor, "admin_ops")
        reports = db.execute("""SELECT id, book AS bookId, version AS versionId, reason, state AS status,
            created, reviewed FROM read_along_report ORDER BY (state='open') DESC, created DESC LIMIT 100""")
        return 200, {"items": [dict(report) for report in reports]}

    match = re.fullmatch(r"/admin/read-along-reports/([a-f0-9-]{36})", path)
    if match and method == "POST":
        core.require_admin(actor, "admin_ops")
        decision = body.get("status")
        if not isinstance(decision, str) or decision not in {"reviewed", "referred"}:
            raise core.APIError(422, "invalid_report_disposition")
        updated = db.execute("UPDATE read_along_report SET state=?,reviewed=? WHERE id=?",
                             (decision, core.now(), match[1])).rowcount
        if not updated:
            raise core.APIError(404, "not_found")
        return 200, {"id": match[1], "status": decision}
    return None
