"""Merges kcov 44 Cobertura reports into coverage_report.cr's file format."""

import json
import sys
import re
from pathlib import Path
from xml.etree import ElementTree as XML


def read_lines(data, root):
    """Checks one report against its declared totals and canonical source root."""
    report = XML.fromstring(data)
    if report.tag != "coverage":
        raise ValueError("invalid report")
    source = Path(report.findtext("sources/source"))
    lines = {}
    for item in report.iter("class"):
        path = source / item.attrib["filename"]
        if ".." in path.parts or not path.is_relative_to(root / "src"):
            raise ValueError("invalid source")
        for line in item.findall("lines/line"):
            number, hits = int(line.attrib["number"]), int(line.attrib["hits"])
            key = str(path.relative_to(root)), number
            if number < 1 or hits < 0 or key in lines:
                raise ValueError("invalid line")
            lines[key] = hits > 0
    if (not lines or len(lines) != int(report.attrib["lines-valid"])
            or sum(lines.values()) != int(report.attrib["lines-covered"])):
        raise ValueError("incomplete report")
    return lines


def merge(reports):
    """Counts each measured line once and keeps a hit from any part."""
    files = {}
    for report in reports:
        for (path, number), hit in report.items():
            lines = files.setdefault(path, {})
            lines[number] = lines.get(number, False) or hit
    return {"files": [{"file": path, "total_lines": len(lines), "covered_lines": sum(lines.values())}
                      for path, lines in sorted(files.items())]}


def load_part(folder, number, root):
    try:
        return read_lines((folder / f"part-{number}" / "cobertura.xml").read_bytes(), root)
    except FileNotFoundError:
        sys.exit(f"coverage: missing part {number}")
    except (OSError, TypeError, KeyError, ValueError, XML.ParseError):
        sys.exit(f"coverage: invalid part {number}")


def main(args):
    """Accepts a positive part count up to the Actions matrix limit."""
    if len(args) != 2 or not re.fullmatch("[1-9][0-9]{0,2}", args[1]) or int(args[1]) > 256:
        sys.exit("usage: coverage_merge.py DIRECTORY PART_COUNT_1_TO_256")
    folder = Path(args[0])
    print(json.dumps(merge(load_part(folder, n, Path.cwd()) for n in range(1, int(args[1]) + 1))))


if __name__ == "__main__":
    main(sys.argv[1:])
