#!/usr/bin/env python3
"""Gate new high and critical findings while retaining complete scan evidence."""

import argparse
import json
from collections import Counter
from pathlib import Path


def load_findings(path: Path) -> Counter:
    report = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(report.get("SchemaVersion"), int) or not isinstance(report.get("ArtifactName"), str):
        raise ValueError(f"Invalid Trivy report: {path.name}")

    findings = Counter()
    for result in report.get("Results") or []:
        category = result["Class"]
        target = result["Target"] if category != "os-pkgs" else result["Type"]
        for item in result.get("Vulnerabilities") or []:
            if item["Severity"] in {"HIGH", "CRITICAL"}:
                findings[(item["Severity"], item["VulnerabilityID"], item["PkgName"], target)] += 1
        for item in result.get("Misconfigurations") or []:
            if item["Status"] == "FAIL" and item["Severity"] in {"HIGH", "CRITICAL"}:
                resource = item.get("CauseMetadata", {}).get("Resource") or "configuration"
                findings[(item["Severity"], item["ID"], resource, target)] += 1
    return findings


def load_grype_findings(path: Path) -> Counter:
    report = json.loads(path.read_text(encoding="utf-8"))
    if report.get("descriptor", {}).get("name") != "grype" or not isinstance(report.get("matches"), list):
        raise ValueError(f"Invalid Grype report: {path.name}")

    findings = Counter()
    for match in report["matches"]:
        vulnerability = match["vulnerability"]
        severity = vulnerability["severity"].upper()
        if severity in {"HIGH", "CRITICAL"}:
            artifact = match["artifact"]
            findings[(severity, vulnerability["id"], artifact["name"], artifact["type"])] += 1
    return findings


def load_codeql_findings(directory: Path) -> Counter:
    reports = sorted(directory.rglob("*.sarif"))
    if not reports:
        raise ValueError(f"No CodeQL SARIF reports in {directory.name}")

    findings = Counter()
    for path in reports:
        report = json.loads(path.read_text(encoding="utf-8"))
        if report.get("version") != "2.1.0" or not report.get("runs"):
            raise ValueError(f"Invalid CodeQL SARIF report: {path.name}")
        for run in report["runs"]:
            tool = run["tool"]
            components = [tool["driver"], *tool.get("extensions", [])]
            rules = {rule["id"]: rule for component in components for rule in component.get("rules", [])}
            for result in run.get("results", []):
                rule_id = result["ruleId"]
                score = rules[rule_id].get("properties", {}).get("security-severity")
                if score is None or float(score) < 7:
                    continue
                severity = "CRITICAL" if float(score) >= 9 else "HIGH"
                location = result["locations"][0]["physicalLocation"]["artifactLocation"]["uri"]
                fingerprint = result.get("partialFingerprints", {}).get("primaryLocationLineHash")
                findings[(severity, rule_id, location, fingerprint or result["message"].get("text", ""))] += 1
    return findings


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    formats = parser.add_mutually_exclusive_group()
    formats.add_argument("--sarif", action="store_true", help="Compare CodeQL SARIF directories")
    formats.add_argument("--grype", action="store_true", help="Compare Grype reports")
    args = parser.parse_args()
    load = load_findings
    if args.sarif:
        load = load_codeql_findings
    if args.grype:
        load = load_grype_findings
    baseline = load(args.baseline)
    candidate = load(args.candidate)
    regressions = candidate - baseline
    print(f"High or critical findings: baseline {baseline.total()}, candidate {candidate.total()}")
    for (severity, finding_id, component, _target), count in sorted(regressions.items()):
        print(f"{severity} {finding_id}: {component!r} ({count} new occurrence(s))")
    return int(bool(regressions))


if __name__ == "__main__":
    raise SystemExit(main())
