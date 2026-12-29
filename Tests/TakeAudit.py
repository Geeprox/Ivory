"""Read-only MIDI capture inventory. Never infer authorship from the notes.

Only aggregate counts are emitted. A player, an instrument and the terms for
learning from a take must be confirmed separately from the source.
"""
from collections import Counter
from io import BytesIO
import json
from pathlib import Path
import statistics
import sys

from mido import MidiFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "script"))
from PersonalScores import LIMIT, local_files


def inventory(data, selected=None):
    if not 14 < len(data) <= LIMIT:
        raise ValueError("Unexpected MIDI size")
    midi = MidiFile(file=BytesIO(data))
    if midi.type == 2 or midi.ticks_per_beat <= 0:
        raise ValueError("Expected simultaneous tracks and a PPQ clock")
    attacks = []
    releases = 0
    dynamics, pedal = set(), set()
    for track in midi.tracks:
        if selected and track.name.strip().upper() != selected.upper():
            continue
        tick = 0
        for m in track:
            tick += m.time
            if m.type == "note_on" and m.velocity:
                attacks.append(tick)
                dynamics.add(m.velocity)
            elif m.type in ("note_off", "note_on"):
                releases += 1
            elif m.type == "control_change" and m.control == 64:
                pedal.add(m.value)
    if not attacks:
        return None
    # Measure the actual MIDI tick grid, not seconds after applying the tempo map.
    same = sum(n for n in Counter(attacks).values() if n > 1)
    # Pick the dominant phase so an initial offset cannot hide quantization.
    grid = max(Counter(t*4 % midi.ticks_per_beat for t in attacks).values())
    return dict(notes=len(attacks), releases=releases, distinctVelocities=len(dynamics),
                sameTickFraction=same/len(attacks), sixteenthGridFraction=grid/len(attacks),
                sustain=bool(pedal), multiplePedalLevels=len(pedal)>2)


def audit(inputs, selected=None):
    rows = [inventory(data, selected) for data in inputs]
    valid = [row for row in rows if row]
    if not valid:
        raise ValueError("No matching piano events")
    return dict(files=len(rows), matched=len(valid),
                withSustain=sum(r["sustain"] for r in valid),
                withMultiplePedalLevels=sum(r["multiplePedalLevels"] for r in valid),
                notes=sum(r["notes"] for r in valid), releases=sum(r["releases"] for r in valid),
                median={key:round(statistics.median(r[key] for r in valid), 5)
                        for key in ("distinctVelocities", "sameTickFraction", "sixteenthGridFraction")})


if __name__ == "__main__":
    if len(sys.argv) not in (2,3):
        sys.exit("TakeAudit.py LOCAL_MIDI_OR_PERSONAL_POP909_ZIP [TRACK_NAME]")
    source = Path(sys.argv[1])
    if source.is_file() and source.suffix.lower() in (".mid", ".midi"):
        if source.stat().st_size > LIMIT:
            sys.exit("File too large")
        inputs = [source.read_bytes()]
    else:
        inputs = (data for _, data in local_files(source))
    print(json.dumps(audit(inputs, *sys.argv[2:]), indent=2, allow_nan=False))
