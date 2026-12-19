"""Render the RFC map and its JSON projection from the reviewed feature tables."""

import argparse
from collections import Counter
from functools import lru_cache
import json
from pathlib import Path
import re
import subprocess

MAP = Path("docs/rfc-map.md")
HEADER = "| Feature | RFC section | Source | Specs | Limits | Boundary-tested | Gap issue |"
DIVIDER = "|---|---|---|---|---|---|---|"
START = "<!-- RFC counts -->"
END = "<!-- End RFC counts -->"
STATES = ("yes", "partial", "no", "n/a")
CITE = re.compile(r"\[(spec/[\w./-]+_spec\.cr):([1-9]\d*)\]\(\.\./\1#L\2\)")
ISSUE = re.compile(r"\[#([1-9]\d*)\]\(https://github\.com/amberframework/amber/issues/\1\)")
RECORD = re.compile(r"\[[^\]]+\]\((decisions/\d{4}-[a-z0-9-]+\.md)\)")


@lru_cache(None)
def open_issue(number):
    # gh uses the workflow's read-only token. A lookup error stops generation.
    data = subprocess.check_output([
        "gh", "api", f"repos/amberframework/amber/issues/{number}",
        "--jq", '.state == "open" and (.pull_request == null)'
    ], text=True)
    return data.strip() == "true"


def gap_reference(status, gap, is_open):
    if gap == "-" and status in ("yes", "n/a"):
        return None
    issue = ISSUE.fullmatch(gap)
    if issue and is_open(issue[1]):
        return int(issue[1])
    record = RECORD.fullmatch(gap)
    if record and (Path("docs") / record[1]).is_file():
        return "docs/" + record[1]
    raise ValueError(f"missing decision or open issue for {status}: {gap}")


@lru_cache(None)
def read_spec(path):
    if ".." in Path(path).parts or not Path(path).resolve().is_relative_to(Path("spec").resolve()):
        raise ValueError(f"outside spec directory: {path}")
    return Path(path).read_text().splitlines()


def evidence(cell):
    for link in cell.split("<br>"):
        match = CITE.fullmatch(link)
        if not match:
            raise ValueError(f"expected a spec link: {link}")
        path, number = match.groups()
        lines = read_spec(path)
        index = int(number) - 1
        if index >= len(lines) or not re.match(r"^\s*(?:it|describe)\s+\S", lines[index]):
            raise ValueError(f"{path}:{number} must cite an it or describe")
        yield f"{path}:{number}", lines[index].strip()


def features(text, is_open, first_line):
    heading = None
    active = False
    for number, line in enumerate(text.splitlines(), first_line):
        if line.startswith("## "):
            heading = line[3:]
        if line == HEADER:
            active = True
            continue
        if not line.startswith("|"):
            active = False
        if not active and line.startswith("| ") and line.count(" | ") == 6 and "_spec.cr" in line:
            raise ValueError(f"{MAP}:{number}: feature outside its table")
        if not active or line == DIVIDER:
            continue
        try:
            if not heading or not line.startswith("| ") or not line.endswith(" |"):
                raise ValueError("malformed feature row")
            feature, section, source, links, limits, status, gap = line[2:-2].split(" | ")
            if status not in STATES or not all((feature, section, source, limits)):
                raise ValueError("missing feature data or invalid boundary status")
            if status in ("partial", "no"):
                for target in re.findall(r"github\.com/amberframework/amber/issues/(\d+)", line):
                    if not is_open(target):
                        raise ValueError(f"expected open issue #{target}")
            citations = dict(evidence(links))
            yield dict(rfc=heading.split(": ")[0], section=section, feature=feature,
                       status=status, spec=next(iter(citations)), issue=gap_reference(status, gap, is_open),
                       evidence=citations, source=source, limits=limits, group=heading)
        except (OSError, ValueError) as error:
            raise ValueError(f"{MAP}:{number}: {error}") from error


def summary(rows):
    counts = {}
    total = Counter()
    for row in rows:
        counts.setdefault(row["group"], Counter())[row["status"]] += 1
        total[row["status"]] += 1
    tested = len(rows) - total["n/a"]
    if not tested:
        raise ValueError("no testable feature rows")
    result = [START, "", f"**{len(rows)} features** · {total['yes']} of {tested} with limits "
              f"fully tested ({total['yes'] / tested:.1%}). Rows with no limit are excluded.", "",
              "| Standard | Rows | yes | partial | no | n/a |", "|---|---:|---:|---:|---:|---:|"]
    for group, values in [*counts.items(), ("Total", total)]:
        cells = [group, str(sum(values.values())), *(str(values[key]) for key in STATES)]
        result.append("| " + " | ".join(cells) + " |")
    return "\n".join([*result, "", END])


def render(text, is_open=open_issue):
    if text.count(START) != 1 or text.count(END) != 1:
        raise ValueError("expected one counts section")
    prefix, rest = text.split(START)
    _, body = rest.split(END)
    first_line = text[:text.index(END)].count("\n") + 1
    rows = list(features(body, is_open, first_line))
    markdown = prefix + summary(rows) + body
    return markdown, json.dumps(rows, indent=2, ensure_ascii=False) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    outputs = render(MAP.read_text())
    for path, content in zip((MAP, MAP.with_suffix(".json")), outputs):
        if args.check:
            if path.read_text() != content:
                raise SystemExit(f"{path} is stale. Run python3 scripts/rfc_map.py")
        else:
            path.write_text(content)


if __name__ == "__main__":
    main()
