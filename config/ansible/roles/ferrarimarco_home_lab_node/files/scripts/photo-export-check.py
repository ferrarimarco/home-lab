#!/usr/bin/env python3
"""Run export checks 1 and 2 of the photo library on a Google Takeout export.

Check 1, archive integrity: the directory holds the number of ZIP parts that
the export lists, and every member of every part reads back with the checksum
that the part stores for it.

Check 2, pairing: every sidecar file has a media file in the same directory of
the archive, by the name rules of immich-go, the tool that imports the
archive; the media files with no sidecar are listed. Two of the rules pair on
the start of a name: a sidecar that only they paired needs a review.

The sample of check 4, when a sample directory is given: every file of that
directory, copied from a phone, has the SHA-1 hash of a member of the archive.

The run creates a directory, named after its start time, in the records
directory. It receives one line per member of the archive (manifest.jsonl),
with its kind and the SHA-1 hash that the import accounting compares with the
library, and then the record (record.json): a run directory without a record
is a run that did not complete. The exit status is 0 when every check passes,
1 when one fails or needs a review, and 2 when the run is refused or an error
ends it.
"""

from __future__ import annotations

import argparse
import dataclasses
import datetime
import hashlib
import json
import lzma
import os
import pathlib
import platform
import posixpath
import re
import sys
import traceback
import zipfile
import zlib
from typing import Any

READ_SIZE = 1024 * 1024
# A sidecar file is a few kilobytes: a larger JSON file is not parsed
JSON_SIZE_LIMIT = 16 * 1024 * 1024

# The pairing rules and the media types below describe immich-go at this
# release (adapters/googlePhotos/matchers.go, internal/filetypes/supported.go):
# read them again when the import runs another release
IMMICH_GO_RELEASE = "v0.32.0"
VIDEO_EXTENSIONS = ".3gp .avi .flv .insv .m2ts .m4v .mkv .mov .mp4 .mpg .mts .webm .wmv"
IMAGE_EXTENSIONS = (
    ".3fr .ari .arw .avif .bmp .cap .cin .cr2 .cr3 .crw .dcr .dng .erf .fff .gif"
    " .heic .heif .hif .iiq .insp .jpe .jpeg .jpg .jxl .k25 .kdc .mrw .nef .orf .ori"
    " .pef .png .psd .raf .raw .rw2 .rwl .sr2 .srf .srw .tif .tiff .webp .x3f"
)
MEDIA_EXTENSIONS = frozenset(f"{VIDEO_EXTENSIONS} {IMAGE_EXTENSIONS}".split())
# Takeout also cuts this suffix short: what it starts with counts as the suffix
SIDECAR_SUFFIX = "supplemental-metadata"
# Takeout cuts the name of a sidecar file at this length
SIDECAR_NAME_LIMIT = 46

KIND_MEDIA = "media"
KIND_SIDECAR = "sidecar"
KIND_ALBUM = "album-metadata"
KIND_OTHER_JSON = "other-json"
KIND_MOTION_PART = "motion-part"
KIND_OTHER = "other"

RULE_SAME_NAME = "same-name"
RULE_COUNTER_AND_SUFFIX = "counter-and-suffix"
RULE_NAME_PREFIX = "name-prefix"
RULE_EDITED_NAME = "edited-name"
# A loose rule pairs on a name prefix, so it can pair a sidecar with the wrong
# file: the record lists each of these pairs for review
LOOSE_RULES = frozenset({RULE_NAME_PREFIX, RULE_EDITED_NAME})

PART_NAME_PATTERN = re.compile(r"^(?P<prefix>.+)-(?P<number>[0-9]{3})\.zip$")
COUNTER_PATTERN = re.compile(r"[+-]?[0-9]+")
# immich-go reads a counter as a 64-bit integer: a longer one is part of the name
COUNTER_LIMIT = 2**63

# What reading a damaged, encrypted, or unsupported member raises
MEMBER_ERRORS = (
    zipfile.BadZipFile,
    zlib.error,
    lzma.LZMAError,
    EOFError,
    NotImplementedError,
    RuntimeError,
    OSError,
)

TIME_FORMAT = "%Y-%m-%dT%H:%M:%SZ"

EXIT_PASS = 0
EXIT_FAIL = 1
# Also for a run that an error ended
EXIT_REFUSED = 2


class Refusal(Exception):
    """The run cannot start, or cannot write its record."""


@dataclasses.dataclass(slots=True)
class Member:
    """A file of the archive."""

    part: str
    path: str
    size: int
    crc32: int
    sha1: str
    kind: str
    title: str = ""
    sidecar: str = ""
    rule: str = ""


def extension(name: str) -> str:
    """Return the name's last dot and what follows it, or nothing."""
    position = name.rfind(".")
    return name[position:] if position >= 0 else ""


def without_extension(name: str) -> str:
    """Return the name up to its last dot."""
    position = name.rfind(".")
    return name[:position] if position >= 0 else name


def split_counter(name: str) -> tuple[str, str]:
    """Take the "(n)" that Takeout adds to a repeated name out of the name."""
    start = name.rfind("(")
    end = name.rfind(")")
    if not 0 <= start < end:
        return name, ""
    counter = name[start:end].removeprefix("(")
    if (
        COUNTER_PATTERN.fullmatch(counter)
        and -COUNTER_LIMIT <= int(counter) < COUNTER_LIMIT
    ):
        return name[:start] + name[end:].removeprefix(")"), counter
    return name, ""


def matches_same_name(sidecar: str, media: str) -> bool:
    """IMG.jpg.json describes IMG.jpg."""
    return without_extension(sidecar) == media


def matches_counter_and_suffix(sidecar: str, media: str) -> bool:
    """Pair names that differ by the counter, the suffix, or the length limit.

    IMG.jpg(1).json describes IMG(1).jpg, IMG.jpg.supplemental-metadata.json
    and its shortened forms describe IMG.jpg, and a sidecar name cut at the
    length limit describes the media file whose name starts with it. A media
    name within the limit in characters and over it in bytes is compared
    without its extension and its last character.
    """
    media, media_counter = split_counter(media)
    sidecar, sidecar_counter = split_counter(sidecar)
    if media_counter != sidecar_counter:
        return False
    last_dot = sidecar.rfind(".")
    if last_dot > 1:
        previous_dot = sidecar.rfind(".", 0, last_dot)
        segment = sidecar[previous_dot:last_dot].removeprefix(".")
        if previous_dot > 1 and SIDECAR_SUFFIX.startswith(segment):
            sidecar = sidecar[:previous_dot] + sidecar[last_dot:]
    sidecar = without_extension(sidecar)
    if sidecar == media:
        return True
    if len(media.encode("utf-8", "replace")) <= SIDECAR_NAME_LIMIT:
        return False
    if len(media) > SIDECAR_NAME_LIMIT:
        return media[:SIDECAR_NAME_LIMIT] == sidecar
    return without_extension(media)[:-1] == sidecar


def matches_name_prefix(sidecar: str, media: str) -> bool:
    """The media name starts with the sidecar's and is hardly longer."""
    sidecar = without_extension(sidecar)
    media = without_extension(media)
    return media.startswith(sidecar) and len(media) - len(sidecar) < 10


def matches_edited_name(sidecar: str, media: str) -> bool:
    """IMG.jpg.json describes IMG-edited.jpg, whatever the added text."""
    if split_counter(media)[1]:
        return False
    base = without_extension(sidecar)
    last_dot = base.rfind(".")
    if last_dot > 1 and SIDECAR_SUFFIX.startswith(base[last_dot:].removeprefix(".")):
        base = base[:last_dot]
    if extension(base).lower() in MEDIA_EXTENSIONS:
        base = without_extension(base)
        media = without_extension(media)
    return media.startswith(base)


# In the order immich-go tries them
RULES = (
    (RULE_SAME_NAME, matches_same_name),
    (RULE_COUNTER_AND_SUFFIX, matches_counter_and_suffix),
    (RULE_NAME_PREFIX, matches_name_prefix),
    (RULE_EDITED_NAME, matches_edited_name),
)


def classify_json(content: bytes) -> tuple[str, str]:
    """Tell a sidecar from an album's metadata, and return the title."""
    try:
        document = json.loads(content)
    except (ValueError, RecursionError):
        return KIND_OTHER_JSON, ""
    if not isinstance(document, dict):
        return KIND_OTHER_JSON, ""
    if isinstance(document.get("albumData"), dict):
        document = document["albumData"]
    title = document.get("title")
    title = title if isinstance(title, str) else ""
    taken = document.get("photoTakenTime")
    if isinstance(taken, dict):
        timestamp = taken.get("timestamp")
        if isinstance(timestamp, str) and timestamp:
            return KIND_SIDECAR, title
    if title:
        return KIND_ALBUM, title
    return KIND_OTHER_JSON, ""


def classify(path: str, content: bytes | None) -> tuple[str, str]:
    """Return the kind of a member and, for a JSON file, its title."""
    suffix = extension(posixpath.basename(path)).lower()
    if suffix == ".json":
        if content is None:
            return KIND_OTHER_JSON, ""
        return classify_json(content)
    if suffix in MEDIA_EXTENSIONS:
        return KIND_MEDIA, ""
    if suffix == ".mp" or suffix.startswith(".mp~"):
        return KIND_MOTION_PART, ""
    return KIND_OTHER, ""


def read_member(archive: zipfile.ZipFile, info: zipfile.ZipInfo, part: str) -> Member:
    """Read a member to its end, which compares its checksum, and hash it."""
    digest = hashlib.sha1(usedforsecurity=False)
    is_json = info.filename.lower().endswith(".json")
    keep = is_json and info.file_size <= JSON_SIZE_LIMIT
    content = bytearray()
    with archive.open(info) as stream:
        while block := stream.read(READ_SIZE):
            digest.update(block)
            if keep:
                content += block
    kind, title = classify(info.filename, bytes(content) if keep else None)
    return Member(
        part=part,
        path=info.filename,
        size=info.file_size,
        crc32=info.CRC,
        sha1=digest.hexdigest(),
        kind=kind,
        title=title,
    )


def read_part(path: pathlib.Path) -> tuple[list[Member], list[str]]:
    """Read every member of a part: return the members and the errors."""
    members: list[Member] = []
    errors: list[str] = []
    try:
        with zipfile.ZipFile(path) as archive:
            for info in archive.infolist():
                if info.is_dir():
                    continue
                try:
                    members.append(read_member(archive, info, path.name))
                except MEMBER_ERRORS as error:
                    errors.append(f"{info.filename}: {error}")
    except (zipfile.BadZipFile, OSError, ValueError) as error:
        errors.append(f"the part does not open: {error}")
    return members, errors


def check_part_names(names: list[str], expected_parts: int) -> dict:
    """Compare the parts in the directory with the count that the export lists."""
    result: dict = {
        "expected_parts": expected_parts,
        "found_parts": len(names),
        "failures": [],
        "unnumbered_parts": [],
    }
    if len(names) != expected_parts:
        result["failures"].append(
            f"the directory holds {len(names)} parts and the export lists"
            f" {expected_parts}"
        )
    matches = [PART_NAME_PATTERN.match(name) for name in names]
    numbered = [match for match in matches if match]
    result["unnumbered_parts"] = [
        name for name, match in zip(names, matches) if not match
    ]
    # Google documents no naming of the parts: the numbering is checked only
    # when every name carries one
    if not numbered or result["unnumbered_parts"]:
        return result
    prefixes = sorted({match["prefix"] for match in numbered})
    if len(prefixes) > 1:
        result["failures"].append(
            "the parts belong to more than one export: " + ", ".join(prefixes)
        )
        return result
    numbers = {int(match["number"]) for match in numbered}
    missing = sorted(set(range(1, expected_parts + 1)) - numbers)
    if missing:
        result["failures"].append(
            "missing part numbers: " + ", ".join(map(str, missing))
        )
    return result


def pair_directory(sidecars: list[Member], media: list[Member]) -> dict[str, set[str]]:
    """Pair the media files of a directory: return the rules that paired each sidecar.

    Each rule runs over every sidecar before the next rule, and a media file
    leaves the pool at its first pairing, as in immich-go.
    """
    paired: dict[str, set[str]] = {}
    pool = {posixpath.basename(member.path): member for member in media}
    for rule, matches in RULES:
        for sidecar in sidecars:
            sidecar_name = posixpath.basename(sidecar.path)
            for media_name in [name for name in pool if matches(sidecar_name, name)]:
                member = pool.pop(media_name)
                member.sidecar = sidecar.path
                member.rule = rule
                paired.setdefault(sidecar.path, set()).add(rule)
    return paired


def check_pairing(members: list[Member]) -> dict:
    """Pair sidecars and media files, directory by directory."""
    directories: dict[str, dict[str, dict[str, Member]]] = {}
    duplicate_paths = 0
    for member in members:
        by_kind = directories.setdefault(posixpath.dirname(member.path), {})
        by_path = by_kind.setdefault(member.kind, {})
        if member.path in by_path:
            # The same path in two parts: the first one stands for both
            duplicate_paths += 1
            continue
        by_path[member.path] = member

    sidecars_without_media: list[str] = []
    sidecars_paired_loosely: list[str] = []
    for directory in sorted(directories):
        by_kind = directories[directory]
        sidecars = sorted(by_kind.get(KIND_SIDECAR, {}).values(), key=lambda m: m.path)
        media = sorted(by_kind.get(KIND_MEDIA, {}).values(), key=lambda m: m.path)
        paired = pair_directory(sidecars, media)
        sidecars_without_media += [
            member.path for member in sidecars if member.path not in paired
        ]
        sidecars_paired_loosely += [
            path for path, rules in sorted(paired.items()) if rules <= LOOSE_RULES
        ]

    def unique(kind: str) -> list[Member]:
        return [
            member
            for directory in sorted(directories)
            for member in directories[directory].get(kind, {}).values()
        ]

    media_files = unique(KIND_MEDIA)
    by_rule = {rule: 0 for rule, _ in RULES}
    for member in media_files:
        if member.rule:
            by_rule[member.rule] += 1
    other_extensions: dict[str, int] = {}
    for member in unique(KIND_OTHER):
        suffix = extension(posixpath.basename(member.path)).lower()
        other_extensions[suffix] = other_extensions.get(suffix, 0) + 1
    sidecar_count = len(unique(KIND_SIDECAR))
    # An archive with no sidecar compares nothing, and one with no media file
    # leaves every sidecar without one
    if sidecars_without_media or not sidecar_count:
        result = "fail"
    else:
        result = "review" if sidecars_paired_loosely else "pass"
    return {
        "result": result,
        "pairing_rules_of": f"immich-go {IMMICH_GO_RELEASE}",
        "counts": {
            "sidecars": sidecar_count,
            "media_files": len(media_files),
            "media_files_paired_by_rule": by_rule,
            "album_metadata_files": len(unique(KIND_ALBUM)),
            "other_json_files": len(unique(KIND_OTHER_JSON)),
            "motion_parts": len(unique(KIND_MOTION_PART)),
            "other_files_by_extension": dict(sorted(other_extensions.items())),
            "paths_in_more_than_one_part": duplicate_paths,
        },
        "sidecars_without_media": sidecars_without_media,
        "sidecars_paired_only_by_a_loose_rule": sidecars_paired_loosely,
        "media_without_sidecar": [
            member.path for member in media_files if not member.rule
        ],
        "loose_pairs": [
            {
                "sidecar": member.sidecar,
                "media": member.path,
                "rule": member.rule,
            }
            for member in media_files
            if member.rule in LOOSE_RULES
        ],
    }


def hash_file(path: pathlib.Path) -> str:
    """Return the SHA-1 hash of a file's content."""
    digest = hashlib.sha1(usedforsecurity=False)
    with path.open("rb") as stream:
        while block := stream.read(READ_SIZE):
            digest.update(block)
    return digest.hexdigest()


def read_sample(
    sample_directory: pathlib.Path,
) -> tuple[list[dict[str, Any]], list[str]]:
    """Hash each file of the sample: return the files and the other entries."""
    entries = sorted(sample_directory.iterdir())
    files = [
        {"name": path.name, "size": path.stat().st_size, "sha1": hash_file(path)}
        for path in entries
        if path.is_file()
    ]
    return files, [path.name for path in entries if not path.is_file()]


def check_sample(
    sample_directory: pathlib.Path,
    files: list[dict[str, Any]],
    other_entries: list[str],
    members: list[Member],
) -> dict:
    """Look the hash of each file of the sample up among the archive's members.

    A member of any kind counts, so the record shows what a file matched: the
    piece of a motion photo, for instance. A file that matches nothing comes
    with the members that have its name, whose sizes tell a file that Takeout
    changed from one that it left out.
    """
    by_hash: dict[str, list[Member]] = {}
    by_name: dict[str, list[Member]] = {}
    for member in members:
        by_hash.setdefault(member.sha1, []).append(member)
        name = posixpath.basename(member.path).lower()
        by_name.setdefault(name, []).append(member)

    for file in files:
        file["matches"] = [
            {"part": member.part, "path": member.path, "kind": member.kind}
            for member in by_hash.get(file["sha1"], [])
        ]
        if not file["matches"]:
            file["members_with_the_same_name"] = [
                {
                    "part": member.part,
                    "path": member.path,
                    "kind": member.kind,
                    "size": member.size,
                    "sha1": member.sha1,
                }
                for member in by_name.get(file["name"].lower(), [])
            ]
    without_match = [file["name"] for file in files if not file["matches"]]
    return {
        # A sample with no file compares nothing
        "result": "pass" if files and not without_match else "fail",
        "sample_directory": str(sample_directory),
        "counts": {
            "files": len(files),
            "files_without_match": len(without_match),
        },
        "files_without_match": without_match,
        "other_entries": other_entries,
        "files": files,
    }


def refuse_unsafe_identity(user_id: int, records_directory_owner: int) -> None:
    """Refuse to run as root, or as another user than the records' owner."""
    if user_id == 0:
        raise Refusal("refusing to run as root: run as the records' owner")
    if user_id != records_directory_owner:
        raise Refusal(
            f"the records directory belongs to UID {records_directory_owner}"
            f" and this process runs as UID {user_id}"
        )


def create_run_directory(
    records_directory: pathlib.Path, moment: datetime.datetime
) -> pathlib.Path:
    """Create the directory of a run, which holds that run alone."""
    run_directory = records_directory / f"{moment:%Y%m%dT%H%M%SZ}-export-check"
    try:
        run_directory.mkdir(mode=0o700)
    except FileExistsError as error:
        raise Refusal(
            f"{run_directory} exists: a run directory holds one run, so start"
            " this one again"
        ) from error
    return run_directory


def write_replacing(path: pathlib.Path, lines: list[str]) -> None:
    """Write a file under another name and rename it, so it is never partial."""
    partial = path.with_name(path.name + ".partial")
    with partial.open("w", encoding="utf-8", errors="backslashreplace") as file:
        file.writelines(lines)
        file.flush()
        os.fsync(file.fileno())
    partial.replace(path)


def run(
    archives_directory: pathlib.Path,
    records_directory: pathlib.Path,
    expected_parts: int,
    sample_directory: pathlib.Path | None,
) -> int:
    """Run the checks and write the record: return the exit status."""
    refuse_unsafe_identity(os.geteuid(), records_directory.stat().st_uid)
    if expected_parts < 1:
        raise Refusal("an export has at least one part")
    if sample_directory is not None and not sample_directory.is_dir():
        raise Refusal(f"{sample_directory} is not a directory")
    started = datetime.datetime.now(datetime.timezone.utc)
    # Listed and hashed before the run directory exists, so that a run that
    # cannot read them leaves none
    entries = sorted(archives_directory.iterdir())
    sample_read = None
    if sample_directory is not None:
        print(f"Hashing the sample of {sample_directory}", flush=True)
        sample_read = read_sample(sample_directory)
    run_directory = create_run_directory(records_directory, started)
    record_path = run_directory / "record.json"
    print(f"Run directory: {run_directory}", flush=True)
    part_paths = [
        entry
        for entry in entries
        if entry.is_file() and entry.name.lower().endswith(".zip")
    ]
    names = check_part_names([path.name for path in part_paths], expected_parts)

    members: list[Member] = []
    parts: list[dict[str, Any]] = []
    for path in part_paths:
        size = path.stat().st_size
        print(f"Reading {path.name} ({size} bytes)", flush=True)
        part_members, errors = read_part(path)
        members += part_members
        parts.append(
            {
                "name": path.name,
                "size": size,
                "files": len(part_members),
                "bytes_read": sum(member.size for member in part_members),
                "errors": errors,
            }
        )
        print(
            f"Read {path.name}: {len(part_members)} files, {len(errors)} errors",
            flush=True,
        )

    integrity_passed = not names["failures"] and not any(
        part["errors"] for part in parts
    )
    pairing = check_pairing(members)
    sample = None
    if sample_directory is not None and sample_read is not None:
        sample = check_sample(sample_directory, *sample_read, members)
    integrity_result = "pass" if integrity_passed else "fail"
    results = [integrity_result, pairing["result"]] + (
        [sample["result"]] if sample else []
    )
    result = next((r for r in ("fail", "review") if r in results), "pass")
    record: dict[str, Any] = {
        "record": "photo-export-check",
        "result": result,
        "started": f"{started:{TIME_FORMAT}}",
        "finished": f"{datetime.datetime.now(datetime.timezone.utc):{TIME_FORMAT}}",
        "archives_directory": str(archives_directory),
        "script_sha256": hashlib.sha256(
            pathlib.Path(__file__).read_bytes()
        ).hexdigest(),
        "python": platform.python_version(),
        "check_1_archive_integrity": {
            "result": integrity_result,
            **names,
            "parts": parts,
            "other_entries": [
                entry.name for entry in entries if entry not in part_paths
            ],
        },
        "check_2_pairing": {
            # A pairing computed on parts that did not all read says nothing
            # about the files that were not read
            "every_part_was_read": integrity_passed,
            **pairing,
        },
    }
    if sample is not None:
        # A file of the sample can match a member of a part that did not read
        record["check_4_sample"] = {"every_part_was_read": integrity_passed, **sample}
    write_replacing(
        run_directory / "manifest.jsonl",
        [
            json.dumps(dataclasses.asdict(member), ensure_ascii=False) + "\n"
            for member in members
        ],
    )
    write_replacing(
        record_path, [json.dumps(record, indent=2, ensure_ascii=False) + "\n"]
    )

    counts = pairing["counts"]
    print(f"Check 1, archive integrity: {integrity_result}")
    for failure in names["failures"]:
        print(f"  {failure}")
    for part in parts:
        for error in part["errors"]:
            print(f"  {part['name']}: {error}")
    sidecars_to_review = pairing["sidecars_paired_only_by_a_loose_rule"]
    print(f"Check 2, pairing: {pairing['result']}")
    print(
        f"  {counts['sidecars']} sidecars,"
        f" {len(pairing['sidecars_without_media'])} without a media file,"
        f" {len(sidecars_to_review)} paired only by a loose rule"
    )
    for pair in pairing["loose_pairs"]:
        if pair["sidecar"] in sidecars_to_review:
            print(f"  to review: {pair['sidecar']} with {pair['media']}")
    print(
        f"  {counts['media_files']} media files,"
        f" {len(pairing['media_without_sidecar'])} without a sidecar,"
        f" {len(pairing['loose_pairs'])} paired by a loose rule"
    )
    if sample is not None:
        print(f"Sample of check 4: {sample['result']}")
        print(
            f"  {sample['counts']['files']} files,"
            f" {sample['counts']['files_without_match']} with no member of the"
            " archive that has their hash"
        )
    print(f"Record: {record_path}", flush=True)
    return EXIT_PASS if result == "pass" else EXIT_FAIL


def main() -> int:
    """Parse the arguments and run the checks."""
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "--archives-directory",
        required=True,
        type=pathlib.Path,
        help="the directory that holds the ZIP parts of one export",
    )
    parser.add_argument(
        "--records-directory",
        required=True,
        type=pathlib.Path,
        help="an existing directory of the records dataset, which belongs to"
        " the user that runs the check: the run creates its directory there",
    )
    parser.add_argument(
        "--expected-parts",
        required=True,
        type=int,
        help="the number of parts that the export lists, on its page or in its"
        " Drive folder",
    )
    parser.add_argument(
        "--sample-directory",
        type=pathlib.Path,
        help="a directory of files copied from a phone, to compare with the"
        " members of the archive (the sample of check 4)",
    )
    arguments = parser.parse_args()
    try:
        return run(
            arguments.archives_directory,
            arguments.records_directory,
            arguments.expected_parts,
            arguments.sample_directory,
        )
    except (Refusal, OSError) as error:
        print(f"photo-export-check: {error}", file=sys.stderr)
        return EXIT_REFUSED
    # Python would exit with 1, the status of a check that fails, on any error
    # that reaches it
    except Exception:  # noqa: BLE001 pylint: disable=broad-exception-caught
        traceback.print_exc()
        return EXIT_REFUSED


if __name__ == "__main__":
    sys.exit(main())
