"""Exercises line union and the file contract independently of the compiler."""

import contextlib
import io
import itertools
import json
import tempfile
import unittest
from pathlib import Path
from xml.etree import ElementTree as XML

from coverage_merge import load_part, main, merge, read_lines


def report(source, *, tag="coverage", filename="x.cr", number="1", hits="1", copies=1, total=1, covered=1):
    """Changes one XML field at a time while keeping paths intact."""
    root = XML.Element(tag, {"lines-valid": str(total), "lines-covered": str(covered)})
    if source is not None:
        XML.SubElement(XML.SubElement(root, "sources"), "source").text = str(source)
    lines = XML.SubElement(XML.SubElement(root, "class", filename=str(filename)), "lines")
    for _ in range(copies):
        line = XML.SubElement(lines, "line", number=number)
        if hits is not None:
            line.set("hits", hits)
    return XML.tostring(root)


class CoverageMergeTest(unittest.TestCase):
    def test_a_hit_in_any_part_counts_once(self):
        # A line is absent, measured or hit. Ask every prefix of the five jobs.
        for states in itertools.product((None, False, True), repeat=5):
            reports = []
            for i, state in enumerate(states):
                reports.append({} if state is None else {("a", 1): state})
                seen = set(states[:i + 1])
                expected = [] if seen == {None} else [
                    {"file": "a", "total_lines": 1, "covered_lines": int(True in seen)}]
                self.assertEqual(expected, merge(reports)["files"], "a hit in any part counts once")

    def test_file_and_line_both_matter(self):
        self.assertEqual(merge([{("a", 1): True, ("b", 1): False}, {("a", 2): False}]),
                         {"files": [{"file": "a", "total_lines": 2, "covered_lines": 1},
                                    {"file": "b", "total_lines": 1, "covered_lines": 0}]})

    def test_part_edges(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "coverage" / "src" / "x.cr" / "a&b"
            source = root / "src"
            path = root / "part-1" / "cobertura.xml"
            path.parent.mkdir(parents=True)
            with self.assertRaisesRegex(SystemExit, "^coverage: missing part 2$"):
                load_part(root, 2, root)

            invalid = {
                "empty": b"",
                "truncated": report(source)[:-1],
                "missing source": report(None),
                "wrong root": report(source, tag="report"),
                "parent": report(source, filename="../x.cr"),
                "sibling source": report(root / "src-other"),
                "absolute sibling": report(source, filename=root / "lib/x.cr"),
                "duplicate": report(source, copies=2),
                "duplicate with raw counts": report(source, copies=2, total=2, covered=2),
                "zero line": report(source, number="0"),
                "negative hits": report(source, hits="-1", covered=0),
                "missing hits": report(source, hits=None),
                "invalid number": report(source, number="x"),
                "wrong total": report(source, total=2),
                "wrong hits": report(source, hits="0"),
                "no measured lines": report(source, copies=0, total=0, covered=0),
            }
            for case, data in invalid.items():
                with self.subTest(case=case):
                    path.write_bytes(data)
                    with self.assertRaisesRegex(SystemExit, "^coverage: invalid part 1$"):
                        load_part(root, 1, root)

            # The public message names the part. Check which guard rejected it too.
            for case, reason in [("wrong root", "invalid report"), ("sibling source", "invalid source"),
                                 ("absolute sibling", "invalid source"), ("parent", "invalid source"),
                                 ("duplicate", "invalid line"), ("duplicate with raw counts", "invalid line")]:
                with self.subTest(case=case):
                    with self.assertRaisesRegex(ValueError, f"^{reason}$"):
                        read_lines(invalid[case], root)

            path.write_bytes(report(source, hits="0", covered=0))
            self.assertEqual({("src/x.cr", 1): False}, load_part(root, 1, root))
            path.write_bytes(report(source))
            self.assertEqual({("src/x.cr", 1): True}, load_part(root, 1, root))
            path.write_bytes(report(source, hits="2"))
            self.assertEqual({("src/x.cr", 1): True}, load_part(root, 1, root))

    def test_matrix_size_and_missing_report(self):
        for args in [[], ["."], [".", "1", "extra"], [".", "0"], [".", "01"], [".", "257"], [".", "x"]]:
            with self.subTest(args=args):
                with self.assertRaisesRegex(SystemExit, "^usage: coverage_merge.py DIRECTORY PART_COUNT_1_TO_256$"):
                    main(args)
        with tempfile.TemporaryDirectory() as folder:
            data = report(Path.cwd() / "src")
            for n in range(1, 257):
                directory = Path(folder) / f"part-{n}"
                directory.mkdir()
                (directory / "cobertura.xml").write_bytes(data)
                if n == 1:
                    with self.assertRaisesRegex(SystemExit, "^coverage: missing part 2$"):
                        main([folder, "2"])
            for count in ["1", "256"]:
                with contextlib.redirect_stdout(io.StringIO()) as output:
                    main([folder, count])
                self.assertEqual([{"file": "src/x.cr", "total_lines": 1, "covered_lines": 1}],
                                 json.loads(output.getvalue())["files"])


if __name__ == "__main__":
    unittest.main()
