"""Exercise the private voice worker using non-human audio and temporary storage."""
import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch

from server import app, core, voice
from server.provider import FakeProvider, ProviderError, fixture_recording


class VoiceWorkerTests(TestCase):
    def setUp(self):
        directory = self.enterContext(TemporaryDirectory())
        self.root = Path(directory)
        self.path = self.root / "family.sqlite3"
        self.media = self.root / "media"
        self.enterContext(patch.dict(os.environ, {
            "LEVELTALES_MEDIA_ROOT": str(self.media),
            "LEVELTALES_REVOCATIONS_DB": str(self.root / "revocations.sqlite3"),
        }))
        self.db = self.enterContext(closing(core.connect(self.path)))
        app.install(self.db)
        with self.db:
            self.parent = core.provision(self.db, role="parent", adult=True)
            self.owner = core.provision(self.db, role="adult", family=self.parent["familyId"], adult=True)
            self.child = core.provision(self.db, role="child", family=self.parent["familyId"])
            self.outsider = core.provision(self.db, role="parent", adult=True)
            self.book = core.seed_demo(self.db)

    def call(self, actor, method, path, body=None):
        return app.dispatch(self.db, method, "/v1" + path, body or {}, bearer=actor["token"])[1]

    def denied(self, actor, method, path, body=None):
        with self.assertRaises(core.APIError) as error:
            self.call(actor, method, path, body)
        self.assertIn(error.exception.status, (401, 403, 404, 409, 422))

    def submit_voice(self):
        challenge = self.call(self.owner, "POST", "/voice-consents/challenges")
        def upload(kind):
            duration = 11 if kind == "sample" else 2
            body = {"purpose": kind, "challengeId": challenge["challengeId"],
                    "audioBase64": base64.b64encode(fixture_recording(duration)).decode()}
            return self.call(self.owner, "POST", "/uploads", body)["assetId"]
        self.consent = self.call(self.owner, "POST", "/voice-consents", {
            "selfConfirmed": True, "challengeId": challenge["challengeId"],
            "statementVersion": challenge["statementVersion"], "challengeAssetId": upload("challenge"),
            "statementAssetId": upload("statement"),
        })["consentId"]
        self.source = upload("sample")
        self.v = self.call(self.owner, "POST", "/voices", {
            "selfConfirmed": True, "label": "测试音色", "sampleAssetId": self.source, "consentId": self.consent,
        })
        self.voice_path = "/voices/" + self.v["voiceId"]

    def activate(self):
        self.submit_voice()
        self.run_worker()
        self.denied(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
        self.denied(self.parent, "POST", self.voice_path + "/preview")
        self.call(self.owner, "POST", self.voice_path + "/preview")
        self.assertTrue(self.call(self.owner, "GET", self.voice_path + "/preview").startswith(b"RIFF"))
        self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
        self.assertEqual(self.call(self.owner, "GET", self.voice_path)["status"], "active")

    def run_worker(self, provider=None):
        return voice.worker(self.db, provider=provider, max_jobs=30)

    def approve(self):
        book = self.call(self.parent, "GET", f"/books/{self.book['bookId']}/versions/{self.book['versionId']}")
        self.call(self.parent, "POST", f"/versions/{book['versionId']}/approvals",
                  {"decision": "approved", "contentHash": book["contentHash"]})

    @property
    def edition_path(self):
        return f"/versions/{self.book['versionId']}/editions"

    def request_edition(self):
        return self.call(self.parent, "POST", self.edition_path, {"voiceRevisionId": self.v["voiceRevisionId"]})

    def revoke(self):
        return self.call(self.owner, "POST", f"/voice-consents/{self.consent}/revoke")["jobId"]

    def test_unapproved_or_unauthorized_users_never_enqueue_audio(self):
        self.denied(self.child, "POST", "/voice-consents/challenges")
        self.activate()
        self.denied(self.parent, "POST", self.edition_path, {"voiceRevisionId": self.v["voiceRevisionId"]})
        self.assertEqual(self.db.execute("SELECT count(*) FROM voice_job WHERE kind='edition'").fetchone()[0], 0)
        self.denied(self.parent, "POST", f"/voice-consents/{self.consent}/revoke")
        self.denied(self.outsider, "GET", self.voice_path)
        self.approve()
        self.denied(self.child, "POST", self.edition_path, {"voiceRevisionId": self.v["voiceRevisionId"]})
        self.denied(self.owner, "POST", self.edition_path, {"voiceRevisionId": self.v["voiceRevisionId"]})

    def test_concurrent_requests_publish_one_edition_and_deactivate_blocks_play(self):
        self.activate()
        self.approve()
        def enqueue(_):
            with closing(core.connect(self.path)) as db:
                return app.dispatch(db, "POST", "/v1" + self.edition_path, {"voiceRevisionId": self.v["voiceRevisionId"]},
                                    bearer=self.parent["token"])[1]
        with ThreadPoolExecutor(3) as pool:
            result = list(pool.map(enqueue, range(3)))
        self.assertEqual(len({item["editionId"] for item in result}), 1)
        self.assertEqual(len({item["jobId"] for item in result}), 1)
        self.run_worker()
        manifest = self.call(self.child, "GET", f"/editions/{result[0]['editionId']}/manifest")
        self.assertEqual([page["pageNo"] for page in manifest["pages"]], [1, 2, 3])
        self.assertEqual(self.request_edition()["status"], "ready")
        path = manifest["pages"][0]["audioUrl"].removeprefix("/v1")
        self.assertTrue(self.call(self.child, "GET", path).startswith(b"RIFF"))
        self.denied(self.outsider, "GET", path)
        self.call(self.owner, "POST", self.voice_path + "/deactivate")
        self.denied(self.child, "GET", path)
        self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
        self.assertTrue(self.call(self.child, "GET", path).startswith(b"RIFF"))

    def test_transient_failure_retries_only_missing_pages(self):
        self.activate()
        self.approve()
        job = self.request_edition()
        seen = []
        class OneFailure(FakeProvider):
            def synthesize(self, profile, text, locale, speed=1):
                seen.append(text)
                if len(seen) == 2:
                    raise ProviderError("synthetic_transient", retryable=True)
                return super().synthesize(profile, text, locale, speed)
        self.run_worker(OneFailure())
        data = self.call(self.parent, "GET", "/jobs/" + job["jobId"])
        self.assertEqual((data["status"], data["completed"]), ("retry_wait", 1))
        self.denied(self.child, "GET", "/editions/" + job["editionId"] + "/manifest")
        with self.db:
            self.db.execute("UPDATE voice_job SET due_at=0 WHERE id=?", (job["jobId"],))
        self.run_worker(OneFailure())
        self.assertEqual(len(seen), 4)
        self.assertEqual(seen[1], seen[2])
        self.assertEqual(len(set(seen)), 3)
        self.assertEqual(self.call(self.parent, "GET", "/jobs/" + job["jobId"])["status"], "succeeded")

    def test_new_lease_rejects_old_worker_and_cancellation_blocks_late_result(self):
        self.activate()
        self.approve()
        job = self.request_edition()
        abandoned = voice._claim(self.db)
        self.assertEqual(job["jobId"], abandoned["id"])
        with self.db:
            self.db.execute("UPDATE voice_job SET lease_until=0 WHERE id=?", (job["jobId"],))
        test = self
        class CancelDuringRendering(FakeProvider):
            def synthesize(self, *args):
                with closing(core.connect(test.path)) as second:
                    with test.assertRaises(voice.LostLease), voice.write_transaction(second):
                        voice._owned(second, abandoned)
                    app.dispatch(second, "POST", "/v1/jobs/" + job["jobId"] + "/cancel",
                                 {}, bearer=test.parent["token"])
                return super().synthesize(*args)
        self.run_worker(CancelDuringRendering())
        self.assertEqual(self.call(self.parent, "GET", "/jobs/" + job["jobId"])["status"], "cancelled")
        self.assertEqual(self.db.execute("SELECT count(*) FROM voice_page_track").fetchone()[0], 0)
        self.denied(self.child, "GET", "/editions/" + job["editionId"] + "/manifest")
        self.call(self.parent, "POST", "/jobs/" + job["jobId"] + "/retry")
        self.run_worker()
        self.assertEqual(self.request_edition()["status"], "ready")

    def test_revoke_during_generation_discards_late_result_and_retries_deletion(self):
        self.activate()
        self.approve()
        job = self.request_edition()
        test = self
        class RevokingProvider(FakeProvider):
            def synthesize(self, *args):
                test.deletion = test.revoke()
                return super().synthesize(*args)
            def delete(self, *args):
                raise ProviderError("provider_deletion_pending", retryable=True)
        self.run_worker(RevokingProvider())
        self.assertEqual(self.call(self.parent, "GET", "/jobs/" + job["jobId"])["status"], "cancelled")
        self.assertEqual(self.call(self.owner, "GET", "/jobs/" + self.deletion)["status"], "retry_wait")
        self.denied(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
        self.denied(self.parent, "POST", self.edition_path, {"voiceRevisionId": self.v["voiceRevisionId"]})
        with self.db:
            self.db.execute("UPDATE voice_job SET due_at=0 WHERE id=?", (self.deletion,))
        self.run_worker()
        self.assertEqual(self.call(self.owner, "GET", self.voice_path)["status"], "deleted")
        self.assertEqual(list(self.media.iterdir()), [])

    def test_restored_database_replays_revocation_before_media_reads(self):
        self.activate()
        self.approve()
        edition = self.request_edition()["editionId"]
        self.run_worker()
        saved = self.root / "restored.sqlite3"
        with closing(core.connect(saved)) as snapshot:
            self.db.backup(snapshot)
        self.revoke()
        path = "/editions/" + edition + "/pages/1/audio"
        self.denied(self.child, "GET", path)
        with closing(core.connect(saved)) as restored:
            app.install(restored)
            with self.assertRaises(core.APIError):
                app.dispatch(restored, "GET", "/v1" + path, {}, bearer=self.child["token"])
            voice.worker(restored, max_jobs=30)
            self.assertEqual(restored.execute("SELECT state FROM voice_revision").fetchone()[0], "deleted")
        self.assertEqual(list(self.media.iterdir()), [])

    def prepare_mixed_edition(self):
        first_owner = self.owner
        self.activate()
        first_voice = self.v["voiceRevisionId"]
        with self.db:
            self.owner = core.provision(self.db, role="adult", family=self.parent["familyId"], adult=True)
        self.activate()
        second_voice = self.v["voiceRevisionId"]
        self.approve()
        settings = {"voiceRevisionId": first_voice, "pageVoiceRevisionIds": {"2": second_voice}}
        grant_path = f"/versions/{self.book['versionId']}/cast-grants"
        grants = self.call(self.parent, "POST", grant_path, settings)["items"]
        for grant in grants:
            owner = self.owner if grant["pageNo"] == 2 else first_owner
            self.call(owner, "POST", f"/cast-grants/{grant['grantId']}/approve")
        secondary_grant = next(grant["grantId"] for grant in grants if grant["pageNo"] == 2)
        return self.call(self.parent, "POST", self.edition_path, settings), secondary_grant, [first_voice, second_voice]

    def test_role_withdrawal_during_render_blocks_late_write_and_purges_prior_pages(self):
        mixed, grant_id, cast = self.prepare_mixed_edition()
        test = self
        seen = []

        class RevokeSecondaryRole(FakeProvider):
            def synthesize(self, profile, *args):
                seen.append(profile)
                if len(seen) == 2:
                    with closing(core.connect(test.path)) as second:
                        app.dispatch(second, "POST", f"/v1/cast-grants/{grant_id}/revoke", {},
                                     bearer=test.owner["token"])
                return super().synthesize(profile, *args)

        self.run_worker(RevokeSecondaryRole())
        refs = [voice.revision(self.db, "r.id", voice_id)["speaker_ref"] for voice_id in cast]
        self.assertEqual(seen, refs)
        job = self.call(self.parent, "GET", "/jobs/" + mixed["jobId"])
        self.assertEqual((job["status"], job["completed"]), ("cancelled", 1))
        self.denied(self.child, "GET", f"/editions/{mixed['editionId']}/pages/1/audio")
        self.assertEqual(self.call(self.owner, "GET", self.voice_path)["status"], "active")
        asset = self.db.execute("""
            SELECT m.object_key,m.deleted_at FROM voice_page_track t JOIN voice_media m ON m.id=t.asset_id
            WHERE t.edition_id=? AND t.page_no=1
            """, (mixed["editionId"],)).fetchone()
        self.assertIsNotNone(asset["deleted_at"])
        self.assertFalse((self.media / asset["object_key"]).exists())

    def test_restored_database_does_not_resurrect_withdrawn_role(self):
        mixed, grant_id, _ = self.prepare_mixed_edition()
        self.run_worker()
        path = f"/editions/{mixed['editionId']}/pages/1/audio"
        self.assertTrue(self.call(self.child, "GET", path).startswith(b"RIFF"))
        saved = self.root / "restored-cast.sqlite3"
        with closing(core.connect(saved)) as snapshot:
            self.db.backup(snapshot)
        self.call(self.owner, "POST", f"/cast-grants/{grant_id}/revoke")
        with closing(core.connect(saved)) as restored:
            app.install(restored)
            with self.assertRaises(core.APIError) as error:
                app.dispatch(restored, "GET", "/v1" + path, {}, bearer=self.child["token"])
            self.assertEqual(error.exception.code, "edition_invalidated")
            voice.worker(restored, max_jobs=30)
            assets = restored.execute("""
                SELECT object_key,deleted_at FROM voice_page_track t JOIN voice_media m ON m.id=t.asset_id
                WHERE t.edition_id=?
                """, (mixed["editionId"],)).fetchall()
            self.assertEqual(len(assets), 3)
            for asset in assets:
                self.assertIsNotNone(asset["deleted_at"])
                self.assertFalse((self.media / asset["object_key"]).exists())

    def test_deleting_sample_before_clone_prevents_subsequent_processing(self):
        self.submit_voice()
        self.denied(self.parent, "DELETE", "/assets/" + self.source)
        self.call(self.owner, "DELETE", "/assets/" + self.source)
        self.run_worker()
        self.assertEqual(self.call(self.owner, "GET", self.voice_path)["status"], "failed")
        self.denied(self.owner, "POST", "/jobs/" + self.v["jobId"] + "/retry")
