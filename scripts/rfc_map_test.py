"""Sensitivity checks for feature rows. The GitHub lookup is injected."""

from pathlib import Path
import json
import unittest
from unittest.mock import patch

import rfc_map as mapping


class RFCMapTest(unittest.TestCase):
    def setUp(self):
        self.issue = "[#1870](https://github.com/amberframework/amber/issues/1870)"
        self.path = "spec/example_spec.cr"
        self.files = patch.object(mapping, "read_spec", return_value=[
            'describe "a boundary" do', '  it "accepts the last byte" do', '    value.should eq 4'])
        self.files.start()
        self.addCleanup(self.files.stop)

    def document(self, status="yes", gap="-", number=2):
        link = f"[{self.path}:{number}](../{self.path}#L{number})"
        return "\n".join([mapping.START, mapping.END, "## RFC 1234: Example", mapping.HEADER,
                          mapping.DIVIDER, f"| Field | §1 | source | {link} | 4 | {status} | {gap} |",
                          "", "| Other | supplemental table |"])

    def test_closed_issue_refuses_both_gap_states(self):
        for status in ("partial", "no"):
            planted = self.document(status, self.issue)
            with self.assertRaisesRegex(ValueError, "open issue"):
                mapping.render(planted, lambda _: False)
            _, data = mapping.render(planted, lambda issue: issue == "1870")
            self.assertEqual(json.loads(data)[0]["issue"], 1870)

    def test_a_decision_cannot_hide_a_closed_issue(self):
        record = next(Path("docs/decisions").glob("0001-*.md"))
        planted = self.document("partial", f"[record]({record.relative_to('docs')})")
        with self.assertRaisesRegex(ValueError, "expected open issue #1870"):
            mapping.render(planted.replace("Field", self.issue), lambda _: False)

    def test_gap_requires_a_real_record_or_issue(self):
        for gap in ("-", "[decision](decisions/0000-missing.md)", self.issue + " extra"):
            with self.assertRaisesRegex(ValueError, "open issue"):
                mapping.render(self.document("partial", gap), lambda _: True)
        record = next(Path("docs/decisions").glob("0001-*.md"))
        mapping.render(self.document("no", f"[record]({record.relative_to('docs')})"))

    def test_example_boundaries(self):
        for number in (1, 2):
            original = self.document(number=number)
            md, data = mapping.render(original)
            self.assertEqual(mapping.render(md), (md, data))
            self.assertIn("1 of 1", md)
            self.assertEqual(len(json.loads(data)), 1)
        for number in (0, 3, 4):
            with self.assertRaisesRegex(ValueError, "spec link|it or describe"):
                mapping.render(self.document(number=number))

    def test_malformed_or_missing_rows(self):
        for doc in (self.document("pinned"), self.document().replace(mapping.HEADER, ""),
                    self.document().replace("#L2", "#L1"), self.document().replace(" | 4 |", " | |")):
            with self.assertRaises(ValueError):
                mapping.render(doc)


if __name__ == "__main__":
    unittest.main()
