#!/usr/bin/env python3
"""Measure a thermal-history CSV without changing it or loading app state."""

from __future__ import annotations

import argparse
import csv
import io
import json
import math
import os
import stat
import statistics
import sys
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Optional

MAXIMUM_BYTES = 32 * 1024 * 1024
WINDOW_DAYS = 30
MAXIMUM_INTERVAL_SECONDS = 90.0
REQUIRED_HEADER = ["timestamp", "composite_c", "max_c"]


@dataclass(frozen=True)
class Observation:
    timestamp: datetime
    composite: float
    maximum: float


def parse_timestamp(value: str) -> datetime:
    """Require a complete ISO 8601 instant with an explicit timezone."""
    if "T" not in value:
        raise ValueError("Expected an ISO 8601 timestamp with a timezone.")
    normalized = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        parsed = datetime.fromisoformat(normalized)
        if parsed.tzinfo is None:
            raise ValueError("A timezone is required.")
        parsed = parsed.astimezone(timezone.utc)
        if not math.isfinite(parsed.timestamp()):
            raise ValueError("A finite timestamp is required.")
    except (OverflowError, OSError, ValueError) as error:
        raise ValueError("Expected an ISO 8601 timestamp with a timezone.") from error
    return parsed


def iso_timestamp(value: datetime) -> str:
    return value.isoformat().replace("+00:00", "Z")


def read_history(path: Path) -> str:
    """Bound the actual read as well as the metadata check; accept files only."""
    descriptor = os.open(path, os.O_RDONLY | getattr(os, "O_NONBLOCK", 0))
    try:
        metadata = os.fstat(descriptor)
        if not stat.S_ISREG(metadata.st_mode):
            raise ValueError("History must be a regular file.")
        if metadata.st_size > MAXIMUM_BYTES:
            raise ValueError("History exceeds the 32 MiB read limit.")
        with os.fdopen(descriptor, "rb") as source:
            descriptor = None
            content = source.read(MAXIMUM_BYTES + 1)
    finally:
        if descriptor is not None:
            os.close(descriptor)
    if len(content) > MAXIMUM_BYTES:
        raise ValueError("History exceeds the 32 MiB read limit.")
    try:
        return content.decode("utf-8-sig")
    except UnicodeDecodeError as error:
        raise ValueError("History must contain UTF-8 CSV text.") from error


def nearest_rank(values: list[float], fraction: float) -> Optional[float]:
    if not values:
        return None
    ordered = sorted(values)
    return ordered[max(0, math.ceil(len(ordered) * fraction) - 1)]


def weighted_quantile(values: list[tuple[float, float]], fraction: float) -> Optional[float]:
    total = sum(weight for _, weight in values)
    if total <= 0:
        return None
    threshold = fraction * total
    accumulated = 0.0
    ordered = sorted(values)
    for value, weight in ordered:
        accumulated += weight
        if accumulated >= threshold:
            return value
    return ordered[-1][0]


def rounded(value: Optional[float]) -> Optional[float]:
    return None if value is None else round(value, 6)


def series_summary(
    observations: list[Observation],
    covered_intervals: list[tuple[Observation, float]],
    attribute: str,
) -> dict:
    values = [getattr(observation, attribute) for observation in observations]
    weighted = [(getattr(observation, attribute), seconds) for observation, seconds in covered_intervals]
    duration = sum(seconds for _, seconds in weighted)
    result = {
        "observed_peak_c": rounded(max(values) if values else None),
        "row_mean_c": rounded(statistics.fmean(values) if values else None),
        "row_p95_c": rounded(nearest_rank(values, 0.95)),
        "time_weighted_mean_c": rounded(
            sum(value * seconds for value, seconds in weighted) / duration if duration else None
        ),
        "time_weighted_p95_c": rounded(weighted_quantile(weighted, 0.95)),
    }
    for threshold in (85, 95):
        seconds = sum(weight for value, weight in weighted if value >= threshold)
        result[f"time_at_or_above_{threshold}_seconds"] = rounded(seconds)
        result[f"time_at_or_above_{threshold}_percent"] = rounded(100 * seconds / duration if duration else None)
    return result


def analyze_history(path: Path, now: datetime) -> dict:
    if now.tzinfo is None or not math.isfinite(now.timestamp()):
        raise ValueError("Analysis time must be a finite instant with a timezone.")
    now = now.astimezone(timezone.utc)
    try:
        cutoff = now - timedelta(days=WINDOW_DAYS)
    except OverflowError as error:
        raise ValueError("Analysis time cannot define the 30-day window.") from error
    reader = csv.reader(io.StringIO(read_history(path), newline=""), strict=True)
    try:
        header = next(reader, None)
    except csv.Error as error:
        raise ValueError("History has an invalid CSV header.") from error
    if (
        header is None
        or header[:3] != REQUIRED_HEADER
        or any(not column for column in header)
        or len(header) != len(set(header))
    ):
        raise ValueError("CSV header must begin with timestamp,composite_c,max_c and contain unique columns.")

    counts = {
        "data_rows": 0,
        "eligible_rows": 0,
        "invalid_rows": 0,
        "future_rows": 0,
        "expired_rows": 0,
        "duplicate_rows": 0,
        "conflicting_duplicate_rows": 0,
        "out_of_order_transitions": 0,
        "unique_observations": 0,
    }
    invalid_reasons = {"field_count": 0, "timestamp": 0, "temperature": 0}
    by_timestamp = {}
    previous_input_timestamp = None
    try:
        for row in reader:
            counts["data_rows"] += 1
            reason = None
            if len(row) != len(header):
                reason = "field_count"
            else:
                try:
                    timestamp = parse_timestamp(row[0])
                except ValueError:
                    reason = "timestamp"
                if reason is None:
                    try:
                        composite, maximum = float(row[1]), float(row[2])
                        if not all(math.isfinite(value) and 5 <= value < 115 for value in (composite, maximum)):
                            reason = "temperature"
                    except ValueError:
                        reason = "temperature"
            if reason is not None:
                counts["invalid_rows"] += 1
                invalid_reasons[reason] += 1
                continue
            if timestamp > now:
                counts["future_rows"] += 1
                continue
            if timestamp < cutoff:
                counts["expired_rows"] += 1
                continue
            counts["eligible_rows"] += 1
            if previous_input_timestamp is not None and timestamp < previous_input_timestamp:
                counts["out_of_order_transitions"] += 1
            previous_input_timestamp = timestamp
            observation = Observation(timestamp, composite, maximum)
            previous = by_timestamp.get(timestamp)
            if previous is not None:
                counts["duplicate_rows"] += 1
                if previous.composite != composite or previous.maximum != maximum:
                    counts["conflicting_duplicate_rows"] += 1
                observation = Observation(
                    timestamp,
                    max(previous.composite, composite),
                    max(previous.maximum, maximum),
                )
            by_timestamp[timestamp] = observation
    except csv.Error as error:
        # A structural CSV error can consume multiple lines. Do not silently
        # present a partial report as an analysis of the complete file.
        raise ValueError("History contains malformed CSV records.") from error

    observations = sorted(by_timestamp.values(), key=lambda item: item.timestamp)
    counts["unique_observations"] = len(observations)
    covered_intervals = []
    intervals = []
    gaps = []
    for previous, current in zip(observations, observations[1:]):
        seconds = (current.timestamp - previous.timestamp).total_seconds()
        intervals.append(seconds)
        if seconds <= MAXIMUM_INTERVAL_SECONDS:
            covered_intervals.append((previous, seconds))
        else:
            gaps.append(seconds)
    duration = sum(seconds for _, seconds in covered_intervals)
    span = (observations[-1].timestamp - observations[0].timestamp).total_seconds() if observations else 0.0

    return {
        "format_version": 1,
        "analysis_time_utc": iso_timestamp(now),
        "policy": {
            "window_days": WINDOW_DAYS,
            "maximum_interval_seconds": MAXIMUM_INTERVAL_SECONDS,
            "duplicate_policy": "maximum temperature per series at each timestamp",
            "interval_policy": "previous observed value; exclude entire gaps; no final extrapolation",
            "row_statistics_policy": "one observation per unique timestamp; nearest-rank p95",
        },
        "counts": counts,
        "invalid_reasons": invalid_reasons,
        "coverage": {
            "first_observation_utc": iso_timestamp(observations[0].timestamp) if observations else None,
            "last_observation_utc": iso_timestamp(observations[-1].timestamp) if observations else None,
            "span_seconds": rounded(span),
            "observed_seconds": rounded(duration),
            "observed_interval_count": len(covered_intervals),
            "percent_of_observed_span": rounded(100 * duration / span if span else None),
            "percent_of_30_day_window": rounded(100 * duration / timedelta(days=WINDOW_DAYS).total_seconds()),
        },
        "cadence_seconds": {
            "minimum": rounded(min(intervals) if intervals else None),
            "median": rounded(statistics.median(intervals) if intervals else None),
            "p95": rounded(nearest_rank(intervals, 0.95)),
            "maximum": rounded(max(intervals) if intervals else None),
        },
        "gaps": {
            "count": len(gaps),
            "excluded_seconds": rounded(sum(gaps)),
            "longest_seconds": rounded(max(gaps) if gaps else 0.0),
        },
        "temperature": {
            "composite_c": series_summary(observations, covered_intervals, "composite"),
            "maximum_c": series_summary(observations, covered_intervals, "maximum"),
        },
        "known_limits": [
            "This is a retrospective aggregate analysis. It does not train or update any model.",
            "Time statistics use only observed intervals of at most 90 seconds; gaps and the last observation are not extrapolated.",
            "Sparse normal sampling and denser sampling under control or heat can bias row statistics. Both row and time statistics are reported.",
            "The CSV lacks workload, CPU usage, power state, thermal pressure, fan limits and training provenance needed for complete neural examples.",
            "No prediction error is reported: prediction algorithms are not replayed and future observations are not interpolated.",
            "Historical temperatures reflect the controller that actually ran; hypothetical RPM changes do not establish better cooling or lower noise.",
            "Only the last 30 days at or before the analysis time are included. Invalid temperatures, future records and older records are excluded.",
        ],
    }


def write_new_output(path: Path, content: str) -> None:
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as destination:
        destination.write(content)


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--history", type=Path, required=True, help="Existing thermal-history CSV; read only.")
    parser.add_argument("--output", type=Path, help="Optional new JSON file. Existing paths are never overwritten.")
    parser.add_argument("--now", help="ISO 8601 timestamp with timezone for reproducible analysis.")
    arguments = parser.parse_args(argv)
    try:
        now = parse_timestamp(arguments.now) if arguments.now else datetime.now(timezone.utc)
        report = analyze_history(arguments.history, now)
        content = json.dumps(report, ensure_ascii=True, allow_nan=False, indent=2, sort_keys=True) + "\n"
        if arguments.output is not None:
            write_new_output(arguments.output, content)
    except (OSError, ValueError) as error:
        if isinstance(error, FileExistsError):
            message = "Output already exists; nothing was overwritten."
        elif isinstance(error, OSError):
            message = "Cannot access the requested regular input file or create the new output file."
        else:
            message = str(error)
        parser.error(message)
    print(content, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
