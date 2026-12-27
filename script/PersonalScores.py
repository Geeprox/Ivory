"""Build a *private* offline bank only from an explicitly supplied local collection."""
import hashlib
import itertools
import re
import stat
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

NAME = "Ivory-Personal-POP909.zip"
MARKER = b"Ivory private POP909 v1"
LIMIT = 2_000_000


def number(name):
    parts = name.split("/")
    if any(not part or part.startswith(".") or part == "__MACOSX" or "\\" in part or ":" in part for part in parts):
        return None
    match = re.fullmatch(r"(?:POP909_([0-9]{3})_)?([0-9]{3})\.midi?", parts[-1], re.IGNORECASE)
    if not match or match[1] not in (None, match[2]) or not 1 <= int(match[2]) <= 909:
        return None
    if len(parts) > 1 and parts[-2].lower() not in (match[2], "pop909"):
        return None
    return match[2]


def local_files(source):
    if source.is_symlink():
        raise ValueError("Select the original score library")
    if source.is_file() and source.suffix.lower() in {".mid", ".midi"}:
        key = number(source.name)
        if not key or not 14 < source.stat().st_size <= LIMIT:
            raise ValueError("Select a numbered MIDI file")
        yield key, source.read_bytes()
        return
    if source.is_file() and source.suffix.lower() == ".zip":
        if source.stat().st_size > 256 * 1024**2:
            raise ValueError("Oversized library")
        with ZipFile(source) as z:
            for member in z.infolist():
                key = number(member.filename)
                if not key or stat.S_ISLNK(member.external_attr >> 16):
                    continue
                if not 14 < member.file_size <= LIMIT:
                    raise ValueError("Invalid score size " + key)
                yield key, z.read(member)
        return
    if not source.is_dir():
        raise ValueError("Select a local folder or ZIP")
    for folder in (source, source / "POP909"):
        if not folder.is_dir() or folder.is_symlink():
            continue
        for item in sorted(folder.iterdir()):
            if item.is_symlink():
                continue
            nested = item.is_dir() and re.fullmatch(r"[0-9]{3}", item.name)
            for file in (sorted(item.iterdir()) if nested else [item]):
                key = number(file.relative_to(folder).as_posix())
                if key and not file.is_symlink() and file.is_file():
                    if not 14 < file.stat().st_size <= LIMIT:
                        raise ValueError("Invalid score size " + key)
                    yield key, file.read_bytes()


def pack(source, destination, *additional):
    seen, total = {}, 0
    inputs = (local_files(Path(item)) for item in (source, *additional))
    with ZipFile(destination, "w") as archive:
        archive.comment = MARKER
        for key, data in itertools.chain.from_iterable(inputs):
            if not data.startswith(b"MThd") or b"MTrk" not in data or len(data) > LIMIT:
                raise ValueError("Invalid MIDI " + key)
            digest = hashlib.sha256(data).digest()
            if key in seen:
                if seen[key] != digest:
                    raise ValueError("Conflicting scores " + key)
                continue
            total += len(data)
            if total > 128 * 1024**2:
                raise ValueError("Oversized score collection")
            seen[key] = digest
            archive.writestr(ZipInfo(key + ".mid"), data, compress_type=ZIP_DEFLATED)
    if not seen:
        raise ValueError("No numbered scores in personal collection")
    with ZipFile(destination) as archive:
        if any(hashlib.sha256(archive.read(key + ".mid")).digest() != digest for key, digest in seen.items()):
            raise ValueError("Personal score pack verification failed")
    return len(seen)
