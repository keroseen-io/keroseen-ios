#!/usr/bin/env python3
"""Line coverage of the SDK's own code (Sources/Keroseen/, and
Sources/KeroseenDiagnostics/ with its Objective-C shim,
Sources/KeroseenDiagnosticsShim/), from one or more test result bundles made with
-enableCodeCoverage YES, merged line by line: a line counts as covered if any
of the runs ran it. Tests, the example app and the mock aren't counted. The
floor is over both modules together; each one's own figure is printed too.

  scripts/coverage.py hosted.xcresult ui.xcresult            # per file and in total
  scripts/coverage.py --min 80.0 hosted.xcresult ui.xcresult # exit 1 below 80.0%
  scripts/coverage.py --json hosted.xcresult                 # the same, as JSON

CI runs it over the example scheme's run (the package's unit tests and the
app-hosted tests) and scripts/e2e.sh's run (the UI tests against the mock
API), with the floor in .github/workflows/ci.yml. Both runs have to list the
package's test targets in their scheme, or xccov leaves the package's files
out of the bundle (see Example/project.yml).
"""
import argparse
import json
import re
import subprocess
import sys

# The SDK's modules: core and KeroseenDiagnostics (its Objective-C shim counted
# with it, when a run reports that file: the example scheme's runs don't today).
MARK = re.compile(r"/Sources/(Keroseen|KeroseenDiagnostics|KeroseenDiagnosticsShim)/")


def lines(bundle):
    """{module/file under Sources: (executable lines, covered lines)}."""
    out = subprocess.run(["xcrun", "xccov", "view", "--archive", "--json", bundle],
                         check=True, capture_output=True, text=True).stdout
    files = {}
    for path, records in json.loads(out).items():
        match = MARK.search(path)
        if not match:
            continue
        name = path[match.start() + len("/Sources/"):]
        executable = {r["line"] for r in records if r.get("isExecutable")}
        covered = {r["line"] for r in records if r.get("isExecutable") and r.get("executionCount", 0) > 0}
        files[name] = (executable, covered)
    if not files:
        sys.exit(f"coverage: {bundle} has no coverage for the SDK's sources: "
                 "was it run with -enableCodeCoverage YES, from a scheme that lists the package's tests?")
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("bundles", nargs="+", help=".xcresult bundles")
    parser.add_argument("--min", type=float, help="fail below this percentage of lines")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    merged = {}
    for bundle in args.bundles:
        for name, (executable, covered) in lines(bundle).items():
            have = merged.setdefault(name, (set(), set()))
            have[0].update(executable)
            have[1].update(covered)

    rows = sorted((name, len(e), len(c & e)) for name, (e, c) in merged.items())
    total_e = sum(r[1] for r in rows)
    total_c = sum(r[2] for r in rows)
    percent = 100.0 * total_c / total_e if total_e else 0.0

    if args.json:
        print(json.dumps({"bundles": args.bundles, "covered": total_c, "executable": total_e, "percent": round(percent, 2),
                          "files": {n: {"covered": c, "executable": e, "percent": round(100.0 * c / e, 1) if e else 100.0}
                                    for n, e, c in rows}}, indent=2))
    else:
        for name, e, c in rows:
            print(f"  {name:46} {100.0 * c / e if e else 100.0:6.1f}%  {c:5}/{e}")
        for module in ("Keroseen", "KeroseenDiagnostics"):
            mine = [r for r in rows if r[0].split("/", 1)[0].removesuffix("Shim") == module]
            me, mc = sum(r[1] for r in mine), sum(r[2] for r in mine)
            if me: print(f"  {module + ' alone':46} {100.0 * mc / me:6.2f}%  {mc:5}/{me}")
        print(f"  {'The SDK (' + str(len(args.bundles)) + ' run' + ('s' if len(args.bundles) > 1 else '') + ')':46} {percent:6.2f}%  {total_c:5}/{total_e}")

    if args.min is not None and percent < args.min:
        print(f"coverage: {percent:.2f}% of the SDK's lines are covered, under the floor of {args.min:.2f}%. "
              "Add tests for what you changed (TESTING.md).", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
