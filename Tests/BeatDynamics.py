"""Fit beat dynamics from CC0 recording statistics. No performance sequences."""
import csv
import json
import math
import statistics
from collections import defaultdict
from pathlib import Path


def moments(row):
    # Essentia reports the mean and variance of absolute derivatives.
    # Squaring an absolute difference recovers the signed second moment.
    v, d, w, d2, w2 = (float(row[k]) for k in ("var", "dmean", "dvar", "dmean2", "dvar2"))
    if not all(math.isfinite(x) and x >= 0 for x in (v, d, w, d2, w2)) or not v:
        raise ValueError("Invalid beat statistics")
    # With stationary variance and negligible boundary terms, E[(Y-X)^2]
    # and E[(Z-2Y+X)^2] identify lag one and lag two covariances.
    r1 = 1 - (w+d*d)/(2*v)
    r2 = 4*r1 - 3 + (w2+d2*d2)/(2*v)
    if not (-1 <= r1 <= 1 and 2*r1*r1-1 <= r2 <= 1):
        raise ValueError("Inconsistent lag estimates")
    return r1, r2


def average(rows):
    # Match the shipped weights across Python versions and input orders.
    return tuple(statistics.mean(column) for column in zip(*rows))


def fit(artists):
    # Estimate standardized beat energy from the sum of its two neighbours.
    # Each artist has equal weight, regardless of album or track count.
    r1, r2 = average(artists)
    return r1 / (1+r2)


def risk(m, weight):
    r1, r2 = m
    return 1 - 4*weight*r1 + 2*weight*weight*(1+r2)


def train(path):
    groups = defaultdict(list)
    seen = set()
    with path.open(encoding="utf8") as f:
        for row in csv.DictReader(f):
            if row["recording"] in seen:
                raise ValueError("Repeated recording")
            seen.add(row["recording"])
            groups[row["artist"]].append((row["work"],moments(row)))
    artists = {k: average(m for _,m in g) for k, g in groups.items()}
    if len(artists) < 3:
        raise ValueError("Need independent artists")
    held = {}
    for key, m in artists.items():
        # Exclude different performances of the same song as well.
        held_works = {work for work,_ in groups[key]}
        w = fit(average(v for work,v in g if work not in held_works)
                for k, g in groups.items() if k != key)
        held[key] = round(risk(m, w), 6)
    weight = fit(artists.values())
    if not 0 < weight < .5 or max(held.values()) >= 1:
        raise ValueError("Inconclusive held-out estimate")
    return dict(version=1, recordings=len(seen), neighbour=round(weight, 8),
                works=len({work for g in groups.values() for work,_ in g}),
                heldOutRisk=held, meanRisk=round(statistics.mean(held.values()), 6))


if __name__ == "__main__":
    print(json.dumps(train(Path(__file__).with_suffix(".csv")), indent=2, sort_keys=True))
