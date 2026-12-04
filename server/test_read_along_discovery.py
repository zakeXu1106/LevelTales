from datetime import date
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch
from uuid import uuid4

from server import app, core


class ReadAlongDiscoveryTests(TestCase):
    def test_authenticated_config_returns_only_curated_fields(self):
        with TemporaryDirectory() as directory:
            filename = Path(directory) / "discovery.json"
            version = str(uuid4())
            row = {"day": date.today().isoformat(), "age": "older", "language": "en-US", "versionId": version}
            filename.write_text(json.dumps({"greetings": {"morning": "早上好", "unknown": "hello"},
                                            "recommendations": [row, {**row, "age": "invalid"}],
                                            "secret": "discard"}))
            with core.connect(":memory:") as db, patch.dict("os.environ", {"LEVELTALES_READ_ALONG_DISCOVERY": str(filename)}):
                core.install(db)
                with db:
                    child = core.provision(db, role="child", family=core.provision(
                        db, role="parent", adult=True)["familyId"])
                path = "/v1/read-along/discovery"
                with self.assertRaises(core.APIError):
                    app.dispatch(db, "GET", path, {})
                result = app.dispatch(db, "GET", path, {}, bearer=child["token"])
                self.assertEqual(result, (200, {"greetings": {"morning": "早上好"}, "recommendations": [row]}))
