#!/usr/bin/env python3
"""Isolated fixtures for the read-only thermal-history analyzer."""

import csv
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone

sys.dont_write_bytecode = True
SCRIPT = Path(__file__).resolve().parents[1] / "analyze_thermal_history.py"
SPEC = importlib.util.spec_from_file_location("thermal_history_analysis", SCRIPT)
analysis = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = analysis
SPEC.loader.exec_module(analysis)


class ThermalHistoryAnalysisTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="Ventilador analysis fixtures ")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.start = datetime(2026, 10, 31, tzinfo=timezone.utc)

    def timestamp(self, seconds=0):
        return analysis.iso_timestamp(self.start + timedelta(seconds=seconds))

    def write_csv(self, rows, header=None):
        text = io.StringIO(newline="")
        writer = csv.writer(text)
        writer.writerow(header or ["timestamp", "composite_c", "max_c"])
        writer.writerows(rows)
        path = self.root / "thermal history.csv"
        path.write_text(text.getvalue(), encoding="utf-8")
        return path

    def analyze(self, rows, now_seconds=1000):
        return analysis.analyze_history(
            self.write_csv(rows),
            self.start + timedelta(seconds=now_seconds),
        )

    def run_cli(self, *arguments):
        environment = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        return subprocess.run(
            [sys.executable, str(SCRIPT), *map(str, arguments)],
            capture_output=True,
            text=True,
            cwd=self.directory.name,
            env=environment,
            check=False,
        )

    def test_gaps_are_fully_excluded_and_last_sample_is_not_extrapolated(self):
        report = self.analyze([
            [self.timestamp(0), 90, 90],
            [self.timestamp(60), 100, 100],
            [self.timestamp(600), 40, 40],
            [self.timestamp(660), 50, 50],
        ])
        self.assertEqual(report["coverage"]["observed_seconds"], 120)
        self.assertEqual(report["coverage"]["span_seconds"], 660)
        self.assertEqual(report["gaps"], {"count": 1, "excluded_seconds": 540, "longest_seconds": 540})
        maximum = report["temperature"]["maximum_c"]
        self.assertEqual(maximum["time_weighted_mean_c"], 65)
        self.assertEqual(maximum["time_at_or_above_85_percent"], 50)
        self.assertEqual(maximum["time_at_or_above_95_percent"], 0)
        self.assertEqual(maximum["observed_peak_c"], 100)

    def test_dense_hot_sampling_does_not_inflate_time_weighted_statistics(self):
        sparse = [
            [self.timestamp(0), 50, 50],
            [self.timestamp(60), 100, 100],
            [self.timestamp(65), 50, 50],
            [self.timestamp(125), 50, 50],
        ]
        sparse_report = self.analyze(sparse)
        dense = sparse[:1] + [
            [self.timestamp(seconds), 100, 100] for seconds in range(60, 65)
        ] + sparse[2:]
        dense_report = self.analyze(dense)
        sparse_values = sparse_report["temperature"]["maximum_c"]
        dense_values = dense_report["temperature"]["maximum_c"]
        self.assertEqual(dense_report["coverage"]["observed_seconds"], 125)
        self.assertEqual(dense_values["time_weighted_mean_c"], 52)
        self.assertEqual(dense_values["time_weighted_mean_c"], sparse_values["time_weighted_mean_c"])
        self.assertEqual(dense_values["time_weighted_p95_c"], 50)
        self.assertEqual(dense_values["row_p95_c"], 100)
        self.assertGreater(dense_values["row_mean_c"], sparse_values["row_mean_c"])
        self.assertEqual(dense_values["time_at_or_above_95_percent"], 4)

    def test_sorting_deduplication_and_invalid_future_expired_rows(self):
        now = self.start + timedelta(seconds=20)
        report = self.analyze([
            [self.timestamp(20), 60, 80],
            [self.timestamp(0), 50, 60],
            [self.timestamp(10), 55, 70],
            [self.timestamp(10), 58, 65],
            [self.timestamp(30), 80, 90],
            [analysis.iso_timestamp(now - timedelta(days=30, seconds=1)), 50, 60],
            ["not-an-instant", 50, 70],
            [self.timestamp(5), "nan", 70],
            [self.timestamp(6), 50, 115],
            [self.timestamp(7), 50],
        ], now_seconds=20)
        self.assertEqual(report["counts"], {
            "data_rows": 10,
            "eligible_rows": 4,
            "invalid_rows": 4,
            "future_rows": 1,
            "expired_rows": 1,
            "duplicate_rows": 1,
            "conflicting_duplicate_rows": 1,
            "out_of_order_transitions": 1,
            "unique_observations": 3,
        })
        self.assertEqual(report["invalid_reasons"], {"field_count": 1, "timestamp": 1, "temperature": 2})
        self.assertEqual(report["coverage"]["observed_seconds"], 20)
        self.assertEqual(report["temperature"]["composite_c"]["time_weighted_mean_c"], 54)
        self.assertEqual(report["temperature"]["maximum_c"]["time_weighted_mean_c"], 65)
        self.assertEqual(report["temperature"]["maximum_c"]["observed_peak_c"], 80)

    def test_exact_gap_limit_and_weighted_p95_boundary(self):
        report = self.analyze([
            [self.timestamp(0), 70, 70],
            [self.timestamp(90), 100, 100],
            [self.timestamp(181), 40, 40],
        ])
        self.assertEqual(report["coverage"]["observed_seconds"], 90)
        self.assertEqual(report["gaps"]["excluded_seconds"], 91)
        self.assertEqual(report["temperature"]["maximum_c"]["time_weighted_p95_c"], 70)
        self.assertEqual(analysis.weighted_quantile([(50, 95), (100, 5)], 0.95), 50)
        self.assertEqual(analysis.weighted_quantile([(50, 94), (100, 6)], 0.95), 100)

    def test_equivalent_timezones_deduplicate_and_temperature_endpoints_are_explicit(self):
        report = self.analyze([
            ["2026-10-30T19:00:00-05:00", 5, 114.999],
            [self.timestamp(), 5, 114.999],
            [self.timestamp(10), 4.999, 80],
            [self.timestamp(20), 80, "inf"],
            [self.timestamp(30), 80, 115],
        ])
        self.assertEqual(report["counts"]["duplicate_rows"], 1)
        self.assertEqual(report["counts"]["conflicting_duplicate_rows"], 0)
        self.assertEqual(report["counts"]["invalid_rows"], 3)
        self.assertEqual(report["counts"]["unique_observations"], 1)
        self.assertEqual(report["temperature"]["maximum_c"]["observed_peak_c"], 114.999)

    def test_empty_and_single_observation_have_no_invented_duration(self):
        for rows in ([], [[self.timestamp(), 60, 70]]):
            with self.subTest(rows=rows):
                report = self.analyze(rows)
                self.assertEqual(report["coverage"]["observed_seconds"], 0)
                self.assertIsNone(report["temperature"]["maximum_c"]["time_weighted_mean_c"])
                self.assertIsNone(report["temperature"]["maximum_c"]["time_at_or_above_85_percent"])
        self.assertEqual(report["temperature"]["maximum_c"]["observed_peak_c"], 70)

    def test_invalid_header_malformed_csv_and_non_files_are_rejected(self):
        for header in (["date", "composite_c", "max_c"], ["timestamp", "composite_c", "max_c", "max_c"]):
            with self.subTest(header=header), self.assertRaises(ValueError):
                analysis.analyze_history(self.write_csv([], header), self.start)
        path = self.root / "broken.csv"
        path.write_text('timestamp,composite_c,max_c\n"unterminated', encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "malformed CSV"):
            analysis.analyze_history(path, self.start)
        with self.assertRaisesRegex(ValueError, "regular file"):
            analysis.analyze_history(self.root, self.start)
        fifo = self.root / "history.fifo"
        os.mkfifo(fifo)
        with self.assertRaisesRegex(ValueError, "regular file"):
            analysis.analyze_history(fifo, self.start)

    def test_input_larger_than_limit_is_rejected_without_reading_it(self):
        path = self.root / "oversized.csv"
        with path.open("wb") as destination:
            destination.truncate(analysis.MAXIMUM_BYTES + 1)
        with self.assertRaisesRegex(ValueError, "32 MiB"):
            analysis.analyze_history(path, self.start)

    def test_cli_is_read_only_deterministic_private_and_never_overwrites(self):
        path = self.write_csv(
            [
                [self.timestamp(0), 50, 60, "com.example.private", "42000", "Personal app"],
                [self.timestamp(60), 70, 80, "com.example.private", "42000", "Personal app"],
            ],
            ["timestamp", "composite_c", "max_c", "bundle_id", "pid", "name"],
        )
        original = path.read_bytes()
        output = self.root / "new report.json"
        arguments = ["--history", path, "--now", self.timestamp(60)]
        result = self.run_cli(*arguments, "--output", output)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(output.read_text(encoding="utf-8"), result.stdout)
        self.assertEqual(output.stat().st_mode & 0o077, 0)
        self.assertEqual(path.read_bytes(), original)
        input_collision = self.run_cli(*arguments, "--output", path)
        self.assertEqual(input_collision.returncode, 2)
        self.assertEqual(path.read_bytes(), original)
        self.assertEqual(self.run_cli(*arguments).stdout, result.stdout)
        for private_value in ("com.example.private", "42000", "Personal app", str(path)):
            self.assertNotIn(private_value, result.stdout)
        self.assertEqual(json.loads(result.stdout)["coverage"]["observed_seconds"], 60)
        collision = self.run_cli(*arguments, "--output", output)
        self.assertEqual(collision.returncode, 2)
        self.assertIn("nothing was overwritten", collision.stderr)
        self.assertEqual(output.read_text(encoding="utf-8"), result.stdout)
        self.assertEqual(path.read_bytes(), original)

    def test_cli_rejects_analysis_time_without_timezone(self):
        path = self.write_csv([])
        result = self.run_cli("--history", path, "--now", "2026-10-31T00:00:00")
        self.assertEqual(result.returncode, 2)
        self.assertIn("with a timezone", result.stderr)
        self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
