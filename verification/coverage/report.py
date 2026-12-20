"""Read Verilator Coverage-3 counters and preserve each RTL instance."""
from collections import Counter
import csv
from dataclasses import dataclass
import json
from pathlib import Path

# Instrumentation contract for the pinned 5.054 build at FIFO_DEPTH=4.
# A missing counter is a configuration change, never a successful test.
# The bounds mask uses three expression points (error, bad PC, normal drive).
TOTALS = {"line": 53, "branch": 56, "expr": 96, "toggle": 2096, "imem": 8192}
SOURCES = {"dut": "rtl/protocol_engine.sv", "dut.cpu": "rtl/protocol_cpu.sv",
           "dut.tx_fifo": "rtl/word_fifo.sv", "dut.rx_fifo": "rtl/word_fifo.sv"}
SUITES = {"baseline": 6, "alu": 6, "control": 5, "protocols": 6,
          "random": 8, "host": 11, "uvm": 3, "closure": 3}


@dataclass(frozen=True, order=True)
class Point:
    instance: str
    file: str
    line: int
    column: int
    kind: str
    description: str
    span: str

    @property
    def category(self):
        if self.kind == "toggle" and self.instance == "dut" and self.description.startswith("imem["):
            return "imem"
        return self.kind


def read_dat(path, top):
    points = {}
    with path.open(encoding="utf-8") as f:
        if f.readline().strip() != "# SystemC::Coverage-3":
            raise ValueError(f"Unrecognized coverage header in {path}")
        for line in f:
            if not line.startswith("C '\x01"):
                raise ValueError(f"Malformed counter in {path}")
            meta, raw = line[3:].rstrip().rsplit("' ", 1)
            fields = dict(pair.split("\x02", 1) for pair in meta[1:].split("\x01"))
            source = fields["f"]
            if not source.startswith("rtl/"):
                continue  # tool runtime, library, testbenches
            bench, _, instance = fields["h"].partition(".")
            if bench != top or SOURCES.get(instance) != source:
                raise ValueError(f"Unexpected hierarchy in {path}: {fields['h']} {source}")
            p = Point(instance, source, int(fields["l"]), int(fields["n"]),
                      fields["t"], fields["o"], fields.get("S", ""))
            if p in points or not raw.isdecimal():
                raise ValueError(f"Duplicate or invalid counter in {path}: {p}")
            points[p] = int(raw)
    if Counter(p.category for p in points) != TOTALS:
        raise ValueError(f"Unexpected inventory in {path}: {Counter(p.category for p in points)}")
    return points


def counts(points):
    tally = Counter(p.category for p in points)
    return {key: tally[key] for key in TOTALS}


class Coverage:
    def __init__(self):
        self.runs = {}
        self.total = Counter()
        self.suites = {name: set() for name in SUITES}
        self.first = {}

    def record(self, suite, name, path, edges):
        if name in self.runs or edges <= 0:
            raise ValueError(f"Duplicate or empty run {name}")
        top = "tb_uvm_engine" if suite == "uvm" else "tb_protocol_engine"
        data = read_dat(path, top)
        if self.total and self.total.keys() != data.keys():
            raise ValueError(f"Counter identity mismatch in {name}")
        hit = {p for p, n in data.items() if n > 0}
        self.total.update(data)
        self.suites[suite].update(hit)
        for p in hit:
            self.first.setdefault(p, name)
        self.runs[name] = {"suite": suite, "edges": edges, "hit": counts(hit)}

    def report(self, out):
        if Counter(r["suite"] for r in self.runs.values()) != SUITES:
            raise ValueError("Incomplete suite matrix")
        before = set().union(*(s for key, s in self.suites.items() if key != "closure"))
        final = set(self.first)
        missed = self.total.keys() - final
        points = sorted(self.total)
        # Every metric has its own denominator. Never average suite percentages.
        report = {
            "design": "protocol_engine", "fifo_depth": 4,
            "passed": not missed, "tests": len(self.runs),
            "edges": sum(r["edges"] for r in self.runs.values()),
            "total": TOTALS, "before": counts(before), "hit": counts(final),
            "instances": {unit: {k: counts(p for p in ps if p.instance == unit)
                                 for k, ps in (("total", points), ("before", before), ("hit", final))}
                          for unit in SOURCES},
            "suites": {k: counts(v) for k, v in self.suites.items()},
            "runs": self.runs,
            "gaps": [dict(vars(p), first_hit=self.first.get(p)) for p in points
                     if p not in before and p.category != "imem"],
        }
        out.mkdir(parents=True, exist_ok=True)
        (out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
        with (out / "points.csv").open("w", newline="") as f:
            writer = csv.writer(f)
            writer.writerow(["instance", "file", "line", "column", "metric", "description",
                             "span", "hits", "first_hit", *SUITES])
            for p in points:
                writer.writerow([p.instance, p.file, p.line, p.column, p.category, p.description,
                                 p.span, self.total[p], self.first.get(p, ""),
                                 *(int(p in hits) for hits in self.suites.values())])
        template = Path(__file__).with_name("report.html").read_text(encoding="utf-8")
        page = template.replace("__DATA__", json.dumps(report).replace("<", "\\u003c"))
        (out / "rtl_coverage.html").write_text(page, encoding="utf-8")
        print(f"\n{'Metric':<12}{'Before':>9}{'Final':>9}{'Total':>9}")
        for key, total in TOTALS.items():
            print(f"{key:<12}{report['before'][key]:>9}{report['hit'][key]:>9}{total:>9}")
        print(f"Coverage report: {out}/rtl_coverage.html")
        if missed:
            raise ValueError(f"{len(missed)} untouched RTL points. Filter points.csv for hits=0")
        print(f"COVERAGE_PASS {len(self.runs)} runs, {report['edges']} edges, {len(final)}/{len(points)} RTL points")
