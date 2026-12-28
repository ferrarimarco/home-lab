#!/usr/bin/env python3
"""Test the photo export check of the node role on archives built for each case.

The archives follow the layout that immich-go documents for a Takeout export,
not a real one: the first export of an account is what tests the pairing rules.

The script under test is the one that PHOTO_EXPORT_CHECK_PATH names, which is
how the verify playbook tests the installed one, or the role's file.
"""

from __future__ import annotations

import contextlib
import datetime
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
import zipfile
from unittest import mock

SCRIPT_PATH = pathlib.Path(
    os.environ.get("PHOTO_EXPORT_CHECK_PATH")
    or pathlib.Path(__file__).resolve().parents[4]
    / "roles/ferrarimarco_home_lab_node/files/scripts/photo-export-check.py"
)
# The installed script has no extension, so the loader is named, and it
# writes no bytecode beside a script that this user may not own
sys.dont_write_bytecode = True
LOADER = importlib.machinery.SourceFileLoader("photo_export_check", str(SCRIPT_PATH))
SPEC = importlib.util.spec_from_loader(LOADER.name, LOADER)
assert SPEC is not None
check = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = check
LOADER.exec_module(check)

SIDECAR = json.dumps(
    {"title": "IMG.jpg", "photoTakenTime": {"timestamp": "1700000000"}}
).encode()
ALBUM = json.dumps({"title": "Trip"}).encode()
YEAR = "Takeout/Google Photos/Photos from 2023"
TRIP = "Takeout/Google Photos/Trip"
PHOTO = b"photo" * 400
VIDEO = b"video" * 400
MOTION_PART = b"motion" * 400
PART_1 = "takeout-20231114T000000Z-001.zip"
PART_2 = "takeout-20231114T000000Z-002.zip"


def write_part(path: pathlib.Path, files: dict[str, bytes]) -> None:
    """Write a ZIP part that stores its files without compression."""
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as archive:
        for name, content in files.items():
            archive.writestr(name, content)


class ExportCheckTest(unittest.TestCase):
    """Run the script on a directory of parts and read its record."""

    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.archives = pathlib.Path(temporary.name) / "archives"
        self.records = pathlib.Path(temporary.name) / "records"
        self.sample = pathlib.Path(temporary.name) / "sample"
        self.archives.mkdir()
        self.records.mkdir()
        self.output = ""

    def run_check(self, expected_parts: int, status: int, sample: bool = False) -> dict:
        """Run the script, check its exit status, and return its record."""
        command = [
            sys.executable,
            "-B",
            str(SCRIPT_PATH),
            "--archives-directory",
            str(self.archives),
            "--records-directory",
            str(self.records),
            "--expected-parts",
            str(expected_parts),
        ]
        if sample:
            command += ["--sample-directory", str(self.sample)]
        result = subprocess.run(command, capture_output=True, check=False, text=True)
        self.output = result.stdout + result.stderr
        self.assertEqual(result.returncode, status, self.output)
        if status == 2:
            # A refused run writes no record
            return {}
        return json.loads((self.run_directory() / "record.json").read_text())

    def run_directory(self) -> pathlib.Path:
        """Return the directory of the one run."""
        (run_directory,) = self.records.iterdir()
        return run_directory

    def write_complete_export(self) -> None:
        """Write two parts whose every sidecar has its media file."""
        write_part(
            self.archives / PART_1,
            {
                "Takeout/archive_browser.html": b"<html></html>",
                f"{YEAR}/IMG.jpg.json": SIDECAR,
                f"{YEAR}/IMAG0061.JPG.supplemental-metadata.json": SIDECAR,
                f"{YEAR}/IMAG0061.JPG": PHOTO,
                f"{YEAR}/IMAG0061-edited.JPG": PHOTO,
                f"{YEAR}/PXL_1.MP.jpg.json": SIDECAR,
                f"{YEAR}/PXL_1.MP.jpg": PHOTO,
                f"{YEAR}/PXL_1.MP": MOTION_PART,
                f"{TRIP}/metadata.json": ALBUM,
            },
        )
        write_part(
            self.archives / PART_2,
            {
                # The media file of a sidecar that the first part holds
                f"{YEAR}/IMG.jpg": PHOTO,
                f"{YEAR}/no-sidecar.mp4": VIDEO,
                f"{TRIP}/IMG.jpg.json": SIDECAR,
                f"{TRIP}/IMG.jpg": PHOTO,
            },
        )

    def test_complete_export_passes(self) -> None:
        """Both checks pass, and the record lists what a reader reviews."""
        self.write_complete_export()
        record = self.run_check(2, 0)
        self.assertEqual(record["result"], "pass")
        self.assertEqual(record["check_1_archive_integrity"]["result"], "pass")
        pairing = record["check_2_pairing"]
        self.assertEqual(pairing["result"], "pass")
        self.assertTrue(pairing["every_part_was_read"])
        self.assertEqual(pairing["counts"]["sidecars"], 4)
        self.assertEqual(pairing["counts"]["media_files"], 6)
        self.assertEqual(
            pairing["counts"]["media_files_paired_by_rule"],
            {
                "same-name": 3,
                "counter-and-suffix": 1,
                "name-prefix": 0,
                "edited-name": 1,
            },
        )
        self.assertEqual(pairing["media_without_sidecar"], [f"{YEAR}/no-sidecar.mp4"])
        self.assertEqual(
            pairing["loose_pairs"],
            [
                {
                    "sidecar": f"{YEAR}/IMAG0061.JPG.supplemental-metadata.json",
                    "media": f"{YEAR}/IMAG0061-edited.JPG",
                    "rule": "edited-name",
                }
            ],
        )
        self.assertEqual(pairing["counts"]["motion_parts"], 1)
        self.assertEqual(pairing["counts"]["album_metadata_files"], 1)
        self.assertEqual(pairing["counts"]["other_files_by_extension"], {".html": 1})

    def test_manifest_lists_every_file_with_its_hash(self) -> None:
        """The manifest has one line per file, with the SHA-1 of its content."""
        self.write_complete_export()
        self.run_check(2, 0)
        lines = [
            json.loads(line)
            for line in (self.run_directory() / "manifest.jsonl")
            .read_text()
            .splitlines()
        ]
        self.assertEqual(len(lines), 13)
        photo = next(line for line in lines if line["path"] == f"{YEAR}/IMG.jpg")
        self.assertEqual(photo["sha1"], hashlib.sha1(PHOTO).hexdigest())
        self.assertEqual(photo["part"], PART_2)
        self.assertEqual(photo["sidecar"], f"{YEAR}/IMG.jpg.json")
        album = next(line for line in lines if line["kind"] == "album-metadata")
        self.assertEqual(album["path"], f"{TRIP}/metadata.json")
        self.assertEqual(album["title"], "Trip")

    def test_missing_part_fails(self) -> None:
        """Fewer parts than the export lists fail check 1."""
        self.write_complete_export()
        integrity = self.run_check(3, 1)["check_1_archive_integrity"]
        self.assertEqual(integrity["result"], "fail")
        self.assertEqual(
            integrity["failures"],
            [
                "the directory holds 2 parts and the export lists 3",
                "missing part numbers: 3",
            ],
        )

    def test_numbering_gap_fails(self) -> None:
        """The right count of parts with a number missing fails check 1."""
        self.write_complete_export()
        (self.archives / PART_2).rename(
            self.archives / "takeout-20231114T000000Z-003.zip"
        )
        self.assertEqual(
            self.run_check(2, 1)["check_1_archive_integrity"]["failures"],
            ["missing part numbers: 2"],
        )

    def test_parts_of_two_exports_fail(self) -> None:
        """Parts whose names carry two export times fail check 1."""
        self.write_complete_export()
        (self.archives / PART_2).rename(
            self.archives / "takeout-20231115T000000Z-002.zip"
        )
        failures = self.run_check(2, 1)["check_1_archive_integrity"]["failures"]
        self.assertIn("more than one export", failures[0])

    def test_truncated_part_fails(self) -> None:
        """A part cut short, as by an interrupted download, fails check 1."""
        self.write_complete_export()
        part = self.archives / PART_2
        content = part.read_bytes()
        part.write_bytes(content[: len(content) // 2])
        record = self.run_check(2, 1)
        errors = record["check_1_archive_integrity"]["parts"][1]["errors"]
        self.assertIn("the part does not open", errors[0])
        self.assertFalse(record["check_2_pairing"]["every_part_was_read"])

    def test_corrupted_member_fails(self) -> None:
        """A byte changed inside a file fails check 1 and names the file."""
        self.write_complete_export()
        part = self.archives / PART_2
        content = bytearray(part.read_bytes())
        content[content.index(PHOTO) + 10] ^= 0xFF
        part.write_bytes(content)
        integrity = self.run_check(2, 1)["check_1_archive_integrity"]
        errors = integrity["parts"][1]["errors"]
        self.assertEqual(len(errors), 1)
        self.assertIn(f"{YEAR}/IMG.jpg: Bad CRC-32", errors[0])

    def test_sidecar_without_media_fails(self) -> None:
        """A sidecar whose media file is in no part fails check 2."""
        write_part(
            self.archives / PART_1,
            {f"{YEAR}/IMG.jpg.json": SIDECAR, f"{YEAR}/other.jpg": PHOTO},
        )
        record = self.run_check(1, 1)
        self.assertEqual(record["check_1_archive_integrity"]["result"], "pass")
        self.assertEqual(record["check_2_pairing"]["result"], "fail")
        self.assertEqual(
            record["check_2_pairing"]["sidecars_without_media"],
            [f"{YEAR}/IMG.jpg.json"],
        )

    def test_sidecar_paired_only_by_a_loose_rule_needs_review(self) -> None:
        """A sidecar whose media file is missing pairs with another item's file."""
        write_part(
            self.archives / PART_1,
            {
                f"{YEAR}/A.jpg.json": SIDECAR,
                f"{YEAR}/AB.jpg.json": SIDECAR,
                f"{YEAR}/AB.jpg": PHOTO,
                f"{YEAR}/AB-edited.jpg": PHOTO,
            },
        )
        record = self.run_check(1, 1)
        self.assertEqual(record["result"], "review")
        pairing = record["check_2_pairing"]
        self.assertEqual(pairing["result"], "review")
        self.assertEqual(
            pairing["sidecars_paired_only_by_a_loose_rule"], [f"{YEAR}/A.jpg.json"]
        )
        self.assertIn(
            f"to review: {YEAR}/A.jpg.json with {YEAR}/AB-edited.jpg", self.output
        )

    def test_file_that_the_sidecar_of_another_item_takes_passes(self) -> None:
        """A file with no sidecar that a loose rule pairs is listed as a pair."""
        write_part(
            self.archives / PART_1,
            {
                f"{YEAR}/IMG.jpg.json": SIDECAR,
                f"{YEAR}/IMG.jpg": PHOTO,
                f"{YEAR}/IMG2.jpg": PHOTO,
            },
        )
        pairing = self.run_check(1, 0)["check_2_pairing"]
        self.assertEqual(pairing["result"], "pass")
        self.assertEqual(pairing["media_without_sidecar"], [])
        self.assertEqual(
            pairing["loose_pairs"],
            [
                {
                    "sidecar": f"{YEAR}/IMG.jpg.json",
                    "media": f"{YEAR}/IMG2.jpg",
                    "rule": "edited-name",
                }
            ],
        )

    def test_export_without_sidecars_fails(self) -> None:
        """An archive with no sidecar pairs nothing, which fails check 2."""
        write_part(self.archives / PART_1, {f"{YEAR}/IMG.jpg": PHOTO})
        record = self.run_check(1, 1)
        self.assertEqual(record["check_1_archive_integrity"]["result"], "pass")
        self.assertEqual(record["check_2_pairing"]["result"], "fail")

    def test_member_that_does_not_decompress_fails(self) -> None:
        """Compressed data that does not decode fails check 1, with its record."""
        content = b"".join(hashlib.sha256(bytes([i])).digest() for i in range(125))
        part = self.archives / PART_1
        with zipfile.ZipFile(part, "w", zipfile.ZIP_LZMA) as archive:
            archive.writestr(f"{YEAR}/IMG.jpg", content)
        damaged = bytearray(part.read_bytes())
        damaged[len(damaged) // 2] ^= 0xFF
        part.write_bytes(damaged)
        integrity = self.run_check(1, 1)["check_1_archive_integrity"]
        errors = integrity["parts"][0]["errors"]
        self.assertEqual(len(errors), 1)
        self.assertIn(f"{YEAR}/IMG.jpg", errors[0])

    def test_unreadable_sample_file_leaves_no_run_directory(self) -> None:
        """A sample that cannot be read ends the run before it reads a part."""
        self.write_complete_export()
        self.sample.mkdir()
        (self.sample / "IMG.jpg").write_bytes(PHOTO)
        (self.sample / "IMG.jpg").chmod(0)
        self.run_check(2, 2, sample=True)
        self.assertIn("Permission denied", self.output)
        self.assertEqual(list(self.records.iterdir()), [])

    def test_sample_with_the_hashes_of_the_archive_passes(self) -> None:
        """Each file of the sample matches a member, whatever its name or kind."""
        self.write_complete_export()
        self.sample.mkdir()
        (self.sample / "renamed.jpg").write_bytes(PHOTO)
        (self.sample / "PXL_1.MP").write_bytes(MOTION_PART)
        (self.sample / "a directory").mkdir()
        sample = self.run_check(2, 0, sample=True)["check_4_sample"]
        self.assertEqual(sample["result"], "pass")
        self.assertTrue(sample["every_part_was_read"])
        self.assertEqual(sample["counts"], {"files": 2, "files_without_match": 0})
        self.assertEqual(sample["other_entries"], ["a directory"])
        motion, photo = sample["files"]
        self.assertEqual(
            motion["matches"],
            [
                {
                    "part": PART_1,
                    "path": f"{YEAR}/PXL_1.MP",
                    "kind": "motion-part",
                }
            ],
        )
        self.assertEqual(photo["sha1"], hashlib.sha1(PHOTO).hexdigest())
        # The same content is in the year folder, as an edited copy, and in
        # the album
        self.assertEqual(len(photo["matches"]), 5)

    def test_sample_file_that_the_archive_changed_fails(self) -> None:
        """A file with no member of its hash fails, with the member of its name."""
        self.write_complete_export()
        self.sample.mkdir()
        (self.sample / "IMG.jpg").write_bytes(PHOTO)
        (self.sample / "no-sidecar.MP4").write_bytes(b"the video of the phone")
        record = self.run_check(2, 1, sample=True)
        self.assertEqual(record["result"], "fail")
        self.assertEqual(record["check_2_pairing"]["result"], "pass")
        sample = record["check_4_sample"]
        self.assertEqual(sample["result"], "fail")
        self.assertEqual(sample["files_without_match"], ["no-sidecar.MP4"])
        video = sample["files"][1]
        self.assertEqual(video["matches"], [])
        self.assertEqual(
            video["members_with_the_same_name"],
            [
                {
                    "part": PART_2,
                    "path": f"{YEAR}/no-sidecar.mp4",
                    "kind": "media",
                    "size": len(VIDEO),
                    "sha1": hashlib.sha1(VIDEO).hexdigest(),
                }
            ],
        )

    def test_empty_sample_fails(self) -> None:
        """A sample directory with no file compares nothing, which fails."""
        self.write_complete_export()
        self.sample.mkdir()
        sample = self.run_check(2, 1, sample=True)["check_4_sample"]
        self.assertEqual(sample["result"], "fail")

    def test_run_without_a_sample_records_no_sample(self) -> None:
        """The record has the sample's section only when a sample is given."""
        self.write_complete_export()
        self.assertNotIn("check_4_sample", self.run_check(2, 0))

    def test_missing_sample_directory_is_refused(self) -> None:
        """A sample directory that does not exist is refused, with no record."""
        self.write_complete_export()
        self.run_check(2, 2, sample=True)
        self.assertEqual(list(self.records.iterdir()), [])

    def test_missing_archives_directory_is_refused(self) -> None:
        """A directory that does not exist is refused, with no record."""
        self.archives.rmdir()
        self.run_check(1, 2)
        self.assertEqual(list(self.records.iterdir()), [])

    def test_records_directory_of_another_user_is_refused(self) -> None:
        """The root directory belongs to root: no user may record there."""
        self.write_complete_export()
        self.records = pathlib.Path("/")
        self.run_check(2, 2)
        self.assertIn("the records directory belongs to UID 0", self.output)


class UnexpectedErrorTest(unittest.TestCase):
    """An error that the script does not expect is not a check that fails."""

    def test_unexpected_error_exits_with_the_status_of_a_refusal(self) -> None:
        """Python alone would exit with 1, the status of a check that fails."""
        arguments = ["photo-export-check", "--expected-parts", "1"]
        arguments += ["--archives-directory", "a", "--records-directory", "r"]
        with (
            mock.patch.object(sys, "argv", arguments),
            mock.patch.object(check, "run", side_effect=RuntimeError("unexpected")),
            contextlib.redirect_stderr(io.StringIO()) as stderr,
        ):
            self.assertEqual(check.main(), 2)
        self.assertIn("RuntimeError: unexpected", stderr.getvalue())


class RunDirectoryTest(unittest.TestCase):
    """A run has a directory of its own, named after its start time."""

    def test_second_run_of_the_same_second_is_refused(self) -> None:
        """A run directory that exists is not written again."""
        moment = datetime.datetime(2026, 1, 2, 3, 4, 5, tzinfo=datetime.timezone.utc)
        with tempfile.TemporaryDirectory() as temporary:
            records = pathlib.Path(temporary)
            run_directory = check.create_run_directory(records, moment)
            self.assertEqual(run_directory.name, "20260102T030405Z-export-check")
            self.assertEqual(run_directory.stat().st_mode & 0o777, 0o700)
            with self.assertRaises(check.Refusal):
                check.create_run_directory(records, moment)


class IdentityTest(unittest.TestCase):
    """The script runs as the owner of the records directory, never as root."""

    def test_root_is_refused(self) -> None:
        """Root is refused even on a directory it owns."""
        with self.assertRaises(check.Refusal):
            check.refuse_unsafe_identity(0, 0)

    def test_another_owner_is_refused(self) -> None:
        """A user is refused on a directory of another user."""
        with self.assertRaises(check.Refusal):
            check.refuse_unsafe_identity(1000, 0)

    def test_owner_is_accepted(self) -> None:
        """The owner of the records directory runs the check."""
        check.refuse_unsafe_identity(1000, 1000)


class PairingRulesTest(unittest.TestCase):
    """Each rule pairs the names it describes and leaves the others."""

    def test_same_name(self) -> None:
        """The sidecar's name is the media file's name plus .json."""
        self.assertTrue(check.matches_same_name("IMG.jpg.json", "IMG.jpg"))
        self.assertFalse(check.matches_same_name("IMG.jpg.json", "IMG.png"))

    def test_counter(self) -> None:
        """The counter sits before the extension of the media file."""
        rule = check.matches_counter_and_suffix
        self.assertTrue(rule("IMG_3479.JPG(1).json", "IMG_3479(1).JPG"))
        self.assertFalse(rule("DSC_0103.JPG(1).json", "DSC_0103.JPG"))
        self.assertFalse(rule("DSC_0103.JPG.json", "DSC_0103(1).JPG"))

    def test_counter_is_an_integer_of_immich_go(self) -> None:
        """Digits that overflow a 64-bit integer stay in the name."""
        self.assertEqual(check.split_counter("IMG(+7).jpg"), ("IMG.jpg", "+7"))
        largest = str(2**63 - 1)
        self.assertEqual(
            check.split_counter(f"IMG({largest}).jpg"), ("IMG.jpg", largest)
        )
        overflowing = f"IMG({2**63}).jpg"
        self.assertEqual(check.split_counter(overflowing), (overflowing, ""))
        self.assertEqual(check.split_counter("IMG(1\n).jpg"), ("IMG(1\n).jpg", ""))

    def test_sidecar_suffix(self) -> None:
        """The sidecar suffix is dropped, whole or cut short."""
        rule = check.matches_counter_and_suffix
        self.assertTrue(rule("IMG.jpg.supplemental-metadata.json", "IMG.jpg"))
        self.assertTrue(rule("IMG.jpg.supplemental-me.json", "IMG.jpg"))
        self.assertTrue(rule("IMG.jpg.supplemental-metadata(1).json", "IMG(1).jpg"))
        self.assertFalse(rule("IMG.jpg.other.json", "IMG.jpg"))

    def test_length_limit(self) -> None:
        """A sidecar name cut at the limit pairs with the longer media name."""
        rule = check.matches_counter_and_suffix
        media = "a" * 47 + ".jpg"
        self.assertTrue(rule(media[:46] + ".json", media))
        self.assertFalse(rule(media[:45] + ".json", media))
        # Fewer characters than the limit, more bytes: the extension and the
        # last character are cut instead
        accented = "é" * 30 + ".jpg"
        self.assertTrue(rule("é" * 29 + ".json", accented))

    def test_name_prefix(self) -> None:
        """The media name extends the sidecar's by fewer than ten characters."""
        rule = check.matches_name_prefix
        self.assertTrue(rule("original_1d4c_.json", "original_1d4c_P(1).jpg"))
        self.assertFalse(rule("original_1d4c_.json", "original_1d4c_0123456789.jpg"))

    def test_edited_name(self) -> None:
        """Text added to the media name pairs, a counter does not."""
        rule = check.matches_edited_name
        self.assertTrue(
            rule("IMAG0061.JPG.supplemental-metadata.json", "IMAG0061-edited.JPG")
        )
        self.assertTrue(rule("PXL_1.PORTRAIT.jpg.json", "PXL_1.PORTRAIT-x.jpg"))
        self.assertFalse(rule("DSC_0104.JPG.json", "DSC_0104(1).JPG"))


class JsonKindTest(unittest.TestCase):
    """A JSON file is a sidecar, an album's metadata, or neither."""

    def test_kinds(self) -> None:
        """The capture time makes a sidecar, a title alone an album."""
        self.assertEqual(check.classify_json(SIDECAR), ("sidecar", "IMG.jpg"))
        self.assertEqual(check.classify_json(ALBUM), ("album-metadata", "Trip"))
        self.assertEqual(
            check.classify_json(b'{"albumData": {"title": "Trip"}}'),
            ("album-metadata", "Trip"),
        )
        for other in (
            b"{}",
            b"[]",
            b"not JSON",
            b'{"photoTakenTime": {"timestamp": 1700000000}}',
        ):
            self.assertEqual(check.classify_json(other), ("other-json", ""))


if __name__ == "__main__":
    unittest.main()
