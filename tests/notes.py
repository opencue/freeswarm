#!/usr/bin/env python3
"""Unit tests for bin/fcc_notes.py: read_note and handoff."""
import json
import hashlib
import os
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "bin"))
import fcc_notes


def write_out(folder, lines):
    (folder / "out.json").write_text("\n".join(lines) + "\n", encoding="utf-8")


class ReadNoteTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name)

    def test_valid_result(self):
        folder = self.tmp / "ok"
        folder.mkdir()
        write_out(folder, ['{"type":"log"}', '{"type":"result","result":"final note"}'])
        self.assertEqual(fcc_notes.read_note(folder), "final note")

    def test_clean_note_applied(self):
        folder = self.tmp / "clean"
        folder.mkdir()
        note = "x " * 500
        write_out(folder, [json.dumps({"type": "result", "result": note})])
        self.assertEqual(fcc_notes.read_note(folder), note.strip()[:512])

    def test_missing_file(self):
        self.assertEqual(fcc_notes.read_note(self.tmp / "missing"), "")

    def test_malformed_json(self):
        folder = self.tmp / "bad"
        folder.mkdir()
        (folder / "out.json").write_text("{not json", encoding="utf-8")
        self.assertEqual(fcc_notes.read_note(folder), "")

    def test_not_a_result(self):
        folder = self.tmp / "log"
        folder.mkdir()
        write_out(folder, ['{"type":"log","text":"hi"}'])
        self.assertEqual(fcc_notes.read_note(folder), "")

    def test_is_error(self):
        folder = self.tmp / "err"
        folder.mkdir()
        write_out(folder, [json.dumps({"type": "result", "is_error": True, "result": "boom"})])
        self.assertEqual(fcc_notes.read_note(folder), "")

    def test_non_string_result(self):
        folder = self.tmp / "num"
        folder.mkdir()
        write_out(folder, [json.dumps({"type": "result", "result": 42})])
        self.assertEqual(fcc_notes.read_note(folder), "")

    def test_secret(self):
        folder = self.tmp / "sec"
        folder.mkdir()
        write_out(folder, [json.dumps({"type": "result", "result": "sk-abcdefghijklmnopqrstuv"})])
        self.assertEqual(fcc_notes.read_note(folder), "")

    def test_oversize_note(self):
        folder = self.tmp / "big"
        folder.mkdir()
        write_out(folder, [json.dumps({"type": "result", "result": "x" * 9000})])
        self.assertEqual(fcc_notes.read_note(folder), "")

    def test_blocker_after_preview(self):
        folder = self.tmp / "blocked"
        folder.mkdir()
        write_out(folder, [json.dumps({"type": "result", "result": "x"*600+" BLOCKED"})])
        self.assertEqual(fcc_notes.read_note(folder), "")
        for text in ("Blocked by missing credentials", "Needs_review because offline", "Updated api.txt, but blocked by permissions"):
            write_out(folder, [json.dumps({"type": "result", "result": text})])
            self.assertEqual(fcc_notes.read_note(folder), "")

    def test_pass_requires_inspection(self):
        folder = self.tmp / "unverified"
        folder.mkdir()
        write_out(folder, ['{"type":"result","result":"PASS"}'])
        self.assertEqual(fcc_notes.read_note(folder, verdict=True, expected=hashlib.sha256(b"diff").digest()), "")

    def test_partial_verdict_is_not_a_record(self):
        folder = self.tmp / "partial"
        folder.mkdir()
        write_out(folder, ["x" * 70000 + '{"type":"result","result":"PASS"}'])
        self.assertEqual(fcc_notes.read_note(folder), "")

    def test_incomplete_diff(self):
        folder = self.tmp / "incomplete"
        folder.mkdir()
        for code, output in [(1, "full"), (0, "part")]:
            item = dict(type="command_execution", status="completed", exit_code=code,
                        command=fcc_notes.quality.REVIEW_DIFF, aggregated_output=output)
            write_out(folder, [json.dumps(dict(type="item.completed", item=item)), '{"type":"result","result":"PASS"}'])
            self.assertEqual(fcc_notes.read_note(folder, verdict=True, expected=hashlib.sha256(b"full").digest()), "")

    def test_only_final_attempt_can_authorize_verdict(self):
        folder = self.tmp / "attempts"
        folder.mkdir()
        item = dict(type="command_execution", status="completed", exit_code=0,
                    command=fcc_notes.quality.REVIEW_DIFF, aggregated_output="full")
        proof = dict(type="item.completed", item=item)
        passed = dict(type="result", result="PASS")
        reasoning = dict(type="item.completed", item=dict(type="reasoning"))
        failed = dict(type="item.completed", item=dict(item, exit_code=1))
        extra = dict(type="item.completed", item=dict(item, command="true"))
        for events, want in [([proof, passed], "PASS"),
                             ([failed, dict(type="turn.started"), proof, passed], "PASS"),
                             ([extra, proof, passed], ""),
                             ([extra, dict(type="error"), proof, passed], ""),
                             ([proof, dict(type="turn.failed"), proof, passed], ""),
                             ([reasoning, proof, reasoning, passed], "PASS"),
                             ([proof, dict(type="result", result="BLOCKED"), passed], ""),
                             ([proof, dict(type="turn.started"), passed], ""),
                             ([proof, dict(type="item.completed", item=dict(item, command="true")), passed], "")]:
            write_out(folder, [json.dumps(event) for event in events])
            self.assertEqual(fcc_notes.read_note(folder, verdict=True,
                                                 expected=hashlib.sha256(b"full").digest()), want)

    def test_64kib_tail(self):
        folder = self.tmp / "tail"
        folder.mkdir()
        junk = ("j " * 1000 + "\n") * 500
        write_out(folder, [junk, json.dumps({"type": "result", "result": "tail note"})])
        self.assertEqual(fcc_notes.read_note(folder), "tail note")


class HandoffTests(unittest.TestCase):
    def test_only_after_keys(self):
        notes = {"a": "note a", "b": "note b", "c": "secret note c"}
        self.assertEqual(
            fcc_notes.handoff({"after": ["a", "c"]}, notes),
            fcc_notes.quality.context({"a": "note a", "c": "secret note c"}),
        )

    def test_unknown_after_key_ignored(self):
        notes = {"a": "note a"}
        self.assertEqual(
            fcc_notes.handoff({"after": ["a", "missing"]}, notes),
            fcc_notes.quality.context({"a": "note a"}),
        )

    def test_empty_after(self):
        self.assertEqual(fcc_notes.handoff({"after": []}, {"a": "x"}), "")

    def test_no_after_key(self):
        self.assertEqual(fcc_notes.handoff({}, {"a": "x"}), "")


if __name__ == "__main__":
    unittest.main()
