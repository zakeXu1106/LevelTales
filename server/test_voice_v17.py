"""V1.7 voice integration tests. No network or human recordings."""
import hashlib
import io
import os
import wave
from unittest import TestCase
from unittest.mock import patch

from server import app, core, test_voice_queue, voice
from server.provider import FakeProvider, ProviderError


class RecordedProvider(FakeProvider):
    name = "cosyvoice"

    def __init__(self):
        self.creates = []
        self.deletes = []
        self.fail_delete = False

    def clone(self, voice_id, consent_id, sample, statement, *, verified=False, allow_create=True, before_submit=None):
        if allow_create and before_submit:
            before_submit()
        self.creates.append((voice_id, consent_id, verified, allow_create))
        return "simulated-vendor-profile"

    def delete(self, voice_id, consent_id, profile=None):
        self.deletes.append((voice_id, consent_id, profile))
        if self.fail_delete:
            raise ProviderError("provider_pending", retryable=True)


class VoiceV17Tests(TestCase):
    setUp = test_voice_queue.VoiceWorkerTests.setUp
    denied = test_voice_queue.VoiceWorkerTests.denied
    submit_voice = test_voice_queue.VoiceWorkerTests.submit_voice
    run_worker = test_voice_queue.VoiceWorkerTests.run_worker
    approve = test_voice_queue.VoiceWorkerTests.approve
    edition_path = test_voice_queue.VoiceWorkerTests.edition_path
    request_edition = test_voice_queue.VoiceWorkerTests.request_edition
    revoke = test_voice_queue.VoiceWorkerTests.revoke

    def call(self, actor, method, path, body=None):
        if method == "POST" and path in ("/voice-consents", "/voices") and body is not None:
            body = {"providerMode": voice.enrollment_provider(), **body}
        return test_voice_queue.VoiceWorkerTests.call(self, actor, method, path, body)

    def test_bundled_clone_has_exact_sentence_timing_and_is_invalidated_on_revoke(self):
        with self.db:
            self.assertEqual(core.seed_read_along(self.db)["installed"], 28)
            self.assertEqual(self.db.execute("SELECT count(*) FROM read_along_timed_version "
                                             "WHERE version_id LIKE '63b8939c-%'").fetchone()[0], 11)
            core.seed_read_along(self.db)
            self.db.execute("INSERT INTO read_along_storekit VALUES (?,?,?,0)",
                            ("test-purchase", self.parent["familyId"], 0))
        self.book = {"bookId": "63b8939c-185b-44d5-8c1e-8b8479620001",
                     "versionId": "63b8939c-185b-44d5-8c1e-8b8479630001"}
        test_voice_queue.VoiceWorkerTests.activate(self)
        self.approve()
        edition = self.request_edition()
        self.run_worker()
        path = "/editions/" + edition["editionId"]
        result = self.call(self.child, "GET", path + "/manifest")
        self.assertEqual(len(result["pages"]), 10)
        for page in result["pages"]:
            starts = page["sentenceStarts"]
            self.assertEqual(len(starts), 2)
            self.assertEqual(starts[0], 0)
            self.assertLess(starts[1], page["durationMs"] / 1000)
        self.revoke()
        self.denied(self.child, "GET", path + "/download")

    def test_voice_wall_shows_only_active_relations_in_current_household(self):
        test_voice_queue.VoiceWorkerTests.activate(self)
        path = "/read-along/voices"
        expected = [{"voiceId": self.v["voiceId"], "relation": "other"}]
        self.assertEqual(self.call(self.parent, "GET", path)["items"], expected)
        self.assertEqual(self.call(self.child, "GET", path)["items"], expected)
        self.assertEqual(self.call(self.outsider, "GET", path)["items"], [])
        self.revoke()
        self.assertEqual(self.call(self.child, "GET", path)["items"], [])

    def test_goodnight_clip_is_private_and_deleted_with_voice_consent(self):
        base = self.call

        def comparison(actor, method, path, body=None):
            if method == "POST" and path == "/voices":
                body = {**body, "comparisonRelation": "mother", "keepOriginalForComparison": True}
            return base(actor, method, path, body)

        self.call = comparison
        self.submit_voice()
        self.run_worker()
        self.call(self.owner, "GET", self.voice_path + "/original")
        self.call(self.owner, "POST", self.voice_path + "/preview")
        self.call(self.owner, "GET", self.voice_path + "/preview")
        self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
        self.approve()
        edition = self.request_edition()
        self.run_worker()
        path = "/editions/" + edition["editionId"] + "/goodnight/1"
        self.assertTrue(self.call(self.child, "GET", path).startswith(b"RIFF"))
        asset = self.db.execute("SELECT asset FROM voice_goodnight").fetchone()["asset"]
        self.revoke()
        self.denied(self.child, "GET", path)
        self.assertIsNone(self.db.execute("SELECT asset FROM voice_goodnight").fetchone())
        self.run_worker()
        self.assertIsNotNone(self.db.execute(
            "SELECT deleted_at FROM voice_media WHERE id=?", (asset,)).fetchone()["deleted_at"])

    def test_comparison_original_is_owner_only_and_retake_preserves_old_until_activation(self):
        base = self.call
        replacement = None

        def compare(actor, method, path, body=None):
            if method == "POST" and path == "/voice-consents/challenges" and replacement:
                body = {"replaceVoiceId": replacement}
            if method == "POST" and path == "/voices":
                body = {**body, "comparisonRelation": "mother", "keepOriginalForComparison": True}
                if replacement:
                    body["replaceVoiceId"] = replacement
            return base(actor, method, path, body)

        self.call = compare
        self.submit_voice()
        self.run_worker()
        self.assertTrue(self.call(self.owner, "GET", self.voice_path)["originalAvailable"])
        self.denied(self.parent, "GET", self.voice_path + "/original")
        self.assertTrue(self.call(self.owner, "GET", self.voice_path + "/original").startswith(b"RIFF"))
        self.call(self.owner, "POST", self.voice_path + "/preview")
        self.call(self.owner, "GET", self.voice_path + "/preview")
        self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
        self.denied(self.owner, "GET", self.voice_path + "/original")
        original = self.voice_path
        replacement = self.v["voiceId"]
        self.submit_voice()
        self.run_worker()
        self.assertEqual(self.call(self.owner, "GET", original)["status"], "active")
        self.call(self.owner, "POST", self.voice_path + "/preview")
        self.call(self.owner, "GET", self.voice_path + "/preview")
        self.denied(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
        self.call(self.owner, "GET", self.voice_path + "/original")
        self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
        self.assertEqual(self.call(self.owner, "GET", original)["status"], "deleting")

    def test_probe_marks_only_missing_model_and_share_stops_after_revocation(self):
        class Probe(RecordedProvider):
            def profile_exists(self, profile):
                return False

        provider = Probe()
        with patch.dict(os.environ, {"LEVELTALES_VOICE_PROVIDER": "cosyvoice"}), patch(
            "server.provider_cosy.CosyVoiceProvider.from_environment", return_value=provider
        ):
            self.submit_voice()
            self.review()
            self.run_worker()
            self.denied(self.parent, "POST", self.voice_path + "/share", {"confirmed": True})
            link = self.call(self.owner, "POST", self.voice_path + "/share", {"confirmed": True})
            token = link["path"].rsplit("/", 1)[-1]
            self.assertTrue(voice.shared_audition(self.db, token).startswith(b"RIFF"))
            self.assertEqual(voice.probe_provider_voices(self.db, provider=provider, inactive_days=0)["missing"], 1)
            self.assertEqual(self.call(self.owner, "GET", self.voice_path)["status"], "needs_recording")
            with self.assertRaises(core.APIError):
                voice.shared_audition(self.db, token)
            self.revoke()
            self.run_worker()
            self.assertEqual(self.call(self.owner, "GET", self.voice_path)["status"], "deleted")

    def review(self):
        revision_id = self.v["voiceRevisionId"]
        with self.db:
            _, _, binding, _ = voice.recording_review(self.db, revision_id)
        with self.assertRaises(core.APIError):
            voice.attest_recording(self.db, revision_id, "0" * 64)
        voice.attest_recording(self.db, revision_id, binding)

    def test_real_provider_waits_for_exact_recordings_and_revocation_confirms_removal(self):
        provider = RecordedProvider()
        with patch.dict(os.environ, {"LEVELTALES_VOICE_PROVIDER": "cosyvoice"}), patch(
            "server.provider_cosy.CosyVoiceProvider.from_environment", return_value=provider
        ):
            self.submit_voice()
            self.assertEqual(self.v["mode"], "cosyvoice")
            self.assertEqual(self.run_worker(), 0)
            self.assertEqual(provider.creates, [])
            job_url = "/jobs/" + self.v["jobId"]
            self.assertEqual(self.call(self.owner, "GET", job_url)["stage"], "awaiting_recording_review")

            self.review()
            self.run_worker()
            self.assertEqual(provider.creates, [(self.v["voiceId"], self.consent, True, True)])
            self.call(self.owner, "POST", self.voice_path + "/preview")
            self.assertTrue(self.call(self.owner, "GET", self.voice_path + "/preview").startswith(b"RIFF"))
            self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
            self.approve()
            edition = self.request_edition()
            self.run_worker()
            edition_path = "/editions/" + edition["editionId"]
            self.assertEqual(self.call(self.child, "GET", edition_path + "/manifest")["mode"], "cosyvoice")

            deletion = self.revoke()
            pending = self.call(self.owner, "GET", self.voice_path)["deletionReceipt"]
            self.assertEqual(pending["requestId"], deletion)
            self.assertFalse(pending["providerConfirmed"])
            self.assertNotIn("deletedAt", pending)
            self.denied(self.parent, "GET", self.voice_path)
            self.denied(self.child, "GET", edition_path + "/download")
            with self.db:
                admin = core.provision(self.db, role="admin_ops", adult=True)
            provider.fail_delete = True
            self.run_worker()
            items = self.call(admin, "GET", "/admin/deletions")["deletions"]
            job = next(item for item in items if item["jobId"] == deletion)
            self.assertEqual(job["providerDeletion"]["status"], "provider_deletion_unconfirmed")
            self.assertEqual(job["status"], "retry_wait")
            self.assertEqual(list(self.media.glob("*.wav")), [])

            provider.fail_delete = False
            with self.db:
                self.db.execute("UPDATE voice_job SET due_at=0 WHERE id=?", (deletion,))
            self.run_worker()
            items = self.call(admin, "GET", "/admin/deletions")["deletions"]
            job = next(item for item in items if item["jobId"] == deletion)
            self.assertEqual(job["providerDeletion"]["status"], "provider_model_deleted")
            receipt = self.call(self.owner, "GET", self.voice_path)["deletionReceipt"]
            self.assertTrue(receipt["providerConfirmed"])
            self.assertGreaterEqual(receipt["deletedAt"], receipt["providerConfirmedAt"])
            self.assertTrue(receipt["auditId"])
            self.assertEqual(job["status"], "succeeded")
            self.assertEqual(provider.deletes, [(self.v["voiceId"], self.consent, "simulated-vendor-profile")] * 2)

    def test_fixture_download_joins_exact_pcm_and_is_consent_bounded(self):
        test_voice_queue.VoiceWorkerTests.activate(self)
        self.approve()
        edition = self.request_edition()
        self.assertEqual(self.request_edition()["editionId"], edition["editionId"])
        self.run_worker()
        edition_path = "/editions/" + edition["editionId"]
        end = voice.now() + 30
        with self.db:
            self.db.execute("UPDATE voice_consent SET expires_at=? WHERE id=?", (end, self.consent))
        manifest = self.call(self.child, "GET", edition_path + "/manifest")
        offline = manifest["offline"]
        bundle = self.call(self.child, "GET", offline["downloadUrl"].removeprefix("/v1"))
        self.assertEqual(offline["until"], end)
        self.assertEqual(offline["sha256"], hashlib.sha256(bundle).hexdigest())
        self.assertEqual(offline["bytes"], len(bundle))

        frames, pcm, previous = [], [], 0
        for page in manifest["pages"]:
            raw = self.call(self.child, "GET", page["audioUrl"].removeprefix("/v1"))
            self.assertEqual(page["bytes"], len(raw))
            self.assertEqual(page["sha256"], hashlib.sha256(raw).hexdigest())
            with wave.open(io.BytesIO(raw)) as track:
                frames.append(previous)
                previous += track.getnframes()
                pcm.append(track.readframes(track.getnframes()))
        with wave.open(io.BytesIO(bundle)) as book:
            self.assertEqual(book.readframes(book.getnframes()), b"".join(pcm))
            self.assertEqual(offline["pageStartFrames"], frames)
            self.assertEqual(offline["pageStartsMs"], [round(value * 1000 / book.getframerate()) for value in frames])
        self.denied(self.outsider, "GET", edition_path + "/download")
        self.revoke()
        self.denied(self.child, "GET", edition_path + "/manifest")
        self.run_worker()
        self.assertEqual(list(self.media.glob("*.wav")), [])

    def test_fixture_consent_cannot_authorize_remote_provider_after_mode_switch(self):
        self.submit_voice()
        with patch.dict(os.environ, {"LEVELTALES_VOICE_PROVIDER": "cosyvoice"}):
            with self.assertRaises(core.APIError) as captured:
                self.call(self.owner, "POST", "/voices", {
                    "selfConfirmed": True, "label": "Test", "consentId": self.consent,
                    "sampleAssetId": self.source,
                })
            self.assertEqual(captured.exception.code, "voice_provider_mode_changed")
        self.assertIsNone(self.db.execute("SELECT provider_submitted_at FROM voice_revision").fetchone()[0])

    def test_previous_fixture_rows_survive_provider_column_migration(self):
        self.submit_voice()
        with self.db:
            self.db.execute("ALTER TABLE voice_challenge DROP COLUMN provider_name")
            self.db.execute("ALTER TABLE voice_revision DROP COLUMN provider_name")
            self.db.execute("ALTER TABLE voice_revision DROP COLUMN provider_submitted_at")
            self.db.execute("ALTER TABLE voice_edition DROP COLUMN provider_name")
        app.install(self.db)
        self.assertEqual(self.call(self.owner, "GET", self.voice_path)["mode"], "fixture")
        self.run_worker()
        self.assertEqual(self.call(self.owner, "GET", self.voice_path)["status"], "preview_ready")

    def test_revoke_while_enrollment_is_submitting_queues_delayed_provider_lookup(self):
        provider = RecordedProvider()
        original_clone = provider.clone
        with patch.dict(os.environ, {"LEVELTALES_VOICE_PROVIDER": "cosyvoice"}):
            self.submit_voice()
            self.review()
            deletion_job = []

            def revoke_before_result(*args, before_submit, **kwargs):
                before_submit()
                deletion_job.append(self.revoke())
                return original_clone(*args, **kwargs)

            with patch.object(provider, "clone", side_effect=revoke_before_result):
                self.run_worker(provider)
            deletion = "/jobs/" + deletion_job[0]
            self.assertEqual(self.call(self.owner, "GET", deletion)["stage"], "awaiting_provider_enrollment")
            self.assertEqual(list(self.media.glob("*.wav")), [])
            self.assertEqual(provider.deletes, [])
            with self.db:
                self.db.execute("UPDATE voice_job SET due_at=0 WHERE id=?", (deletion_job[0],))
                self.db.execute("UPDATE voice_revision SET provider_submitted_at=1 WHERE id=?",
                                (self.v["voiceRevisionId"],))
            self.run_worker(provider)
            self.assertEqual(provider.deletes, [(self.v["voiceId"], self.consent, None)])
            self.assertEqual(self.call(self.owner, "GET", deletion)["status"], "succeeded")

    def test_pending_retake_reserves_one_and_discard_preserves_original_and_tracks(self):
        test_voice_queue.VoiceWorkerTests.activate(self)
        original, original_path = self.v["voiceId"], self.voice_path
        self.approve()
        audio = self.request_edition()
        self.run_worker()
        base = self.call

        def replace(actor, method, path, body=None):
            if method == "POST" and path in ("/voices", "/voice-consents/challenges"):
                body = {**(body or {}), "replaceVoiceId": original}
            return base(actor, method, path, body)

        self.call = replace
        self.submit_voice()
        self.assertEqual(self.call(self.owner, "GET", original_path)["retakesReserved"], 1)
        with self.assertRaisesRegex(core.APIError, "voice_retake_pending"):
            self.call(self.owner, "POST", "/voice-consents/challenges")
        self.run_worker()
        detail = self.call(self.owner, "GET", self.voice_path)
        self.assertEqual((detail["retakesReserved"], detail["retakesRemaining"]), (1, 2))
        self.assertEqual(detail["replacesVoiceId"], original)
        self.assertEqual((detail["replacementTracks"], detail["replacementBooks"]), (1, 1))
        self.assertNotIn("retakesReserved", self.call(self.parent, "GET", original_path))
        self.revoke()
        saved = self.call(self.owner, "GET", original_path)
        self.assertEqual((saved["status"], saved["retakesReserved"], saved["retakesRemaining"]), ("active", 0, 2))
        self.assertTrue(self.call(self.child, "GET", "/editions/" + audio["editionId"] + "/manifest"))

    def test_retake_allowance_counts_only_activated_successors(self):
        base = self.call
        original = None

        def replace(actor, method, path, body=None):
            if original and method == "POST" and path in ("/voices", "/voice-consents/challenges"):
                body = {**(body or {}), "replaceVoiceId": original}
            return base(actor, method, path, body)

        self.call = replace
        for remaining in [2, 1, 0]:
            test_voice_queue.VoiceWorkerTests.activate(self)
            original = self.v["voiceId"]
            self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
            self.assertEqual(self.call(self.owner, "GET", self.voice_path)["retakesRemaining"], remaining)
        with self.assertRaisesRegex(core.APIError, "retake_limit"):
            self.submit_voice()

    def test_free_narration_both_orders_and_offline_week(self):
        from server import read_along_story
        with self.db:
            core.seed_read_along(self.db)
        def post(route, data=None):
            return self.call(self.parent, "POST", route, data)
        path = "/read-along/stories/" + post("/read-along/stories", {
            "theme": "A garden", "language": "en", "pageCount": 8, "requestId": core.new_id()})["id"]
        for phase in ("text", "art"):
            if phase == "art":
                post(path + "/illustrate")
            while read_along_story.worker(self.db):
                pass
        story = post(path + "/publish", {"confirm": True, "reviewKey": self.call(self.parent, "GET", path)["reviewKey"]})
        test_voice_queue.VoiceWorkerTests.activate(self)
        self.book = story
        ai = self.request_edition()
        self.run_worker()
        self.assertEqual(ai["editionId"], self.request_edition()["editionId"])
        self.assertEqual(self.call(self.parent, "GET", path)["laterEditionId"], ai["editionId"])
        self.book = {"bookId": "63b8939c-185b-44d5-8c1e-8b8479620001",
                     "versionId": "63b8939c-185b-44d5-8c1e-8b8479630001"}
        self.approve()
        edition = self.request_edition()
        self.run_worker()
        start = voice.now()
        info = self.call(self.child, "GET", "/editions/" + edition["editionId"] + "/manifest")
        self.assertGreaterEqual(info["offline"]["until"], start + 604800)
        quota = self.call(self.parent, "GET", "/read-along/entitlements")
        self.assertEqual((quota["storiesUsed"], quota["trialState"]), (1, "spent"))
        with self.assertRaisesRegex(core.APIError, "trial_narration_used"):
            post(self.edition_path, {"voiceRevisionId": self.v["voiceRevisionId"], "speed": 1.2})
        self.revoke()
        restored = self.call(self.parent, "GET", path)
        self.assertEqual(restored["state"], "ready")
        self.assertNotIn("laterEditionId", restored)
