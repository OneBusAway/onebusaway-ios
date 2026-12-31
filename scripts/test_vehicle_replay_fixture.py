#!/usr/bin/env python3
"""Unit tests for scripts/vehicle_replay_fixture."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "scripts" / "vehicle_replay_fixture"


def _make_poll(
    *,
    code: int = 200,
    route: str = "40",
    trip_id: str = "trip_1",
    shape_id: str = "shape_1",
    service_date_ms: int = 1_700_000_000_000,
    receive_time: float = 1_700_000_100.1234,
    current_time_ms: int = 1_700_000_090_000,
    age: str | None = None,
    status: dict | None = None,
    include_entry: bool = True,
    headers: dict | None = None,
) -> dict:
    data = {}
    if include_entry:
        entry = {
            "tripId": trip_id,
            "serviceDate": service_date_ms,
            "schedule": {
                "stopTimes": [
                    {"distanceAlongTrip": 120.5, "arrivalTime": 300, "departureTime": 310},
                    {"arrivalTime": 420, "departureTime": 430},
                ]
            },
        }
        if status is not None:
            entry["status"] = status
        data = {
            "entry": entry,
            "references": {"trips": [{"id": trip_id, "shapeId": shape_id}]},
        }
    poll = {
        "route": route,
        "requestTime": receive_time - 0.5,
        "receiveTime": receive_time,
        "response": {
            "code": code,
            "currentTime": current_time_ms,
            "data": data,
        },
    }
    if headers is not None:
        poll["headers"] = headers
    elif age is not None:
        poll["headers"] = {"Age": age}
    return poll


def _run_cli(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(SCRIPT_PATH), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )


class VehicleReplayFixtureTests(unittest.TestCase):
    def _write_recording_and_shape(self, root: Path, polls: list[dict], shape_id: str = "shape_1") -> tuple[Path, Path, Path]:
        recording = root / "recording.jsonl"
        recording.write_text("\n".join(json.dumps(p) for p in polls) + "\n", encoding="utf-8")
        shape_dir = root / "shapes"
        shape_dir.mkdir(parents=True, exist_ok=True)
        shape_path = shape_dir / f"shape_{shape_id}.json"
        shape_path.write_text(
            json.dumps({"data": {"entry": {"points": "encoded_polyline"}}}),
            encoding="utf-8",
        )
        output = root / "fixture.json"
        return recording, shape_dir, output

    def test_wrong_argument_count_exits_with_usage(self):
        res = _run_cli("only_one_arg")
        self.assertEqual(res.returncode, 1)
        self.assertIn("Usage: scripts/vehicle_replay_fixture", res.stderr)

    def test_exits_when_no_usable_polls(self):
        polls = [
            _make_poll(code=500),
            _make_poll(code=200, include_entry=False),
        ]
        with tempfile.TemporaryDirectory() as tmpdir:
            recording, shape_dir, output = self._write_recording_and_shape(Path(tmpdir), polls)
            res = _run_cli(str(recording), str(shape_dir), str(output))
            self.assertEqual(res.returncode, 1)
            self.assertIn("no usable polls", res.stderr)
            self.assertFalse(output.exists())

    def test_filters_deduplicates_and_builds_expected_fixture(self):
        polls = [
            # Non-200 and empty-entry polls before the first usable poll must be skipped.
            _make_poll(code=503, route="bad"),
            _make_poll(code=200, include_entry=False, route="empty"),
            # First usable poll has no location and should yield no observation.
            _make_poll(receive_time=1_700_000_100.0, status={"lastLocationUpdateTime": 1_700_000_080_000}),
            # Missing fix timestamp should be skipped.
            _make_poll(
                receive_time=1_700_000_115.0,
                status={"lastLocationUpdateTime": 0, "lastKnownLocation": {"lat": 47.6, "lon": -122.3}},
            ),
            # First valid observation with Age header and full status fields.
            _make_poll(
                receive_time=1_700_000_130.9876,
                current_time_ms=1_700_000_120_000,
                age="7.5",
                status={
                    "lastLocationUpdateTime": 1_700_000_110_000,
                    "lastKnownLocation": {"lat": 47.61, "lon": -122.34},
                    "position": {"lat": 47.611, "lon": -122.341},
                    "activeTripId": "trip_1",
                    "vehicleId": "veh_42",
                    "predicted": True,
                    "scheduleDeviation": 45,
                    "totalDistanceAlongTrip": 5100.2,
                },
            ),
            # Duplicate fix timestamp must be ignored even if received later.
            _make_poll(
                receive_time=1_700_000_145.0,
                current_time_ms=1_700_000_140_000,
                status={
                    "lastLocationUpdateTime": 1_700_000_110_000,
                    "lastKnownLocation": {"lat": 47.99, "lon": -122.99},
                },
            ),
            # Second distinct fix without headers or optional fields uses defaults.
            _make_poll(
                receive_time=1_700_000_160.2,
                current_time_ms=1_700_000_155_000,
                headers=None,
                status={
                    "lastLocationUpdateTime": 1_700_000_150_000,
                    "lastKnownLocation": {"lat": 47.62, "lon": -122.35},
                },
            ),
        ]

        with tempfile.TemporaryDirectory() as tmpdir:
            recording, shape_dir, output = self._write_recording_and_shape(Path(tmpdir), polls)
            res = _run_cli(str(recording), str(shape_dir), str(output))
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("2 fixes, 2 stops", res.stdout)

            raw = output.read_text(encoding="utf-8")
            # Output should be single-line compact JSON with no spaces after separators.
            self.assertNotIn("\n", raw)
            self.assertNotIn('", "', raw)
            self.assertNotIn('": ', raw)
            fixture = json.loads(raw)

        self.assertEqual(fixture["route"], "40")
        self.assertEqual(fixture["tripId"], "trip_1")
        self.assertEqual(fixture["serviceDate"], 1_700_000_000.0)
        self.assertEqual(fixture["shape"], "encoded_polyline")
        self.assertEqual(
            fixture["stopTimes"],
            [
                {"distanceAlongTrip": 120.5, "arrivalTime": 300, "departureTime": 310},
                {"distanceAlongTrip": None, "arrivalTime": 420, "departureTime": 430},
            ],
        )
        self.assertEqual(len(fixture["observations"]), 2)

        first, second = fixture["observations"]
        self.assertEqual(first["receivedAt"], 1_700_000_130.988)
        self.assertAlmostEqual(first["serverTime"], 1_700_000_127.5)
        self.assertEqual(first["fixTime"], 1_700_000_110.0)
        self.assertEqual(first["lat"], 47.61)
        self.assertEqual(first["lon"], -122.34)
        self.assertEqual(first["positionLat"], 47.611)
        self.assertEqual(first["positionLon"], -122.341)
        self.assertEqual(first["activeTripId"], "trip_1")
        self.assertEqual(first["vehicleId"], "veh_42")
        self.assertTrue(first["predicted"])
        self.assertEqual(first["scheduleDeviation"], 45)
        self.assertEqual(first["totalDistanceAlongTrip"], 5100.2)

        self.assertEqual(second["receivedAt"], 1_700_000_160.2)
        self.assertEqual(second["serverTime"], 1_700_000_155.0)
        self.assertEqual(second["fixTime"], 1_700_000_150.0)
        self.assertIsNone(second["positionLat"])
        self.assertIsNone(second["positionLon"])
        self.assertIsNone(second["activeTripId"])
        self.assertIsNone(second["vehicleId"])
        self.assertFalse(second["predicted"])
        self.assertEqual(second["scheduleDeviation"], 0)
        self.assertIsNone(second["totalDistanceAlongTrip"])

    def test_null_headers_and_null_status_are_tolerated(self):
        null_status_poll = _make_poll(headers=None, status=None)
        null_status_poll["response"]["data"]["entry"]["status"] = None
        null_status_poll["headers"] = None

        null_headers_poll = _make_poll(
            receive_time=1_700_000_200.0,
            current_time_ms=1_700_000_190_000,
            status={
                "lastLocationUpdateTime": 1_700_000_180_000,
                "lastKnownLocation": {"lat": 47.63, "lon": -122.36},
            },
        )
        null_headers_poll["headers"] = None

        null_age_poll = _make_poll(
            receive_time=1_700_000_215.0,
            current_time_ms=1_700_000_205_000,
            status={
                "lastLocationUpdateTime": 1_700_000_195_000,
                "lastKnownLocation": {"lat": 47.64, "lon": -122.37},
            },
        )
        null_age_poll["headers"] = {"Age": None}

        polls = [null_status_poll, null_headers_poll, null_age_poll]

        with tempfile.TemporaryDirectory() as tmpdir:
            recording, shape_dir, output = self._write_recording_and_shape(Path(tmpdir), polls)
            res = _run_cli(str(recording), str(shape_dir), str(output))
            self.assertEqual(res.returncode, 0, res.stderr)
            fixture = json.loads(output.read_text(encoding="utf-8"))

        self.assertEqual(len(fixture["observations"]), 2)
        self.assertEqual(fixture["observations"][0]["serverTime"], 1_700_000_190.0)
        self.assertEqual(fixture["observations"][1]["serverTime"], 1_700_000_205.0)


if __name__ == "__main__":
    unittest.main()
