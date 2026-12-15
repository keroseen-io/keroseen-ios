#!/usr/bin/env python3
"""Checks each module's PrivacyInfo.xcprivacy against its code, for CI and each
release: core's (Sources/Keroseen) and KeroseenDiagnostics' (a separate
product, so an app that doesn't add it declares nothing new).

Fails when:
  - the manifest isn't a valid property list, or claims any tracking;
  - the source calls a required-reason API the manifest doesn't declare, or the
    manifest declares a category nothing uses (stale entries hide real ones);
  - a declared reason isn't one Apple lists for that category (checked by hand
    against "Describing use of required reason API", 2026-11-02);
  - a collected data type is used for anything but App Functionality, or is
    marked as tracking;
  - a data type the SDK sends isn't declared.

It can't prove the manifest is complete: a new kind of data needs a new line
here, in the manifest and in PRIVACY-LABELS.md. scripts/footprint.sh's app is
archived with the manifest in its bundle, so the build side is covered there.
"""
import os
import plistlib
import re
import sys

ROOT = os.path.join(os.path.dirname(__file__), "..")

# Category → (what in the source means it's used, the reasons Apple lists that fit).
REQUIRED_REASON = {
    "NSPrivacyAccessedAPICategoryUserDefaults": (r"\bUserDefaults\b", {"CA92.1"}),
    "NSPrivacyAccessedAPICategorySystemBootTime": (r"\bsystemUptime\b|\bmach_absolute_time\b", {"35F9.1", "3D61.1"}),
    "NSPrivacyAccessedAPICategoryDiskSpace": (r"volumeAvailableCapacity|systemFreeSize|systemSize", {"7D9E.1", "E174.1"}),
    # Timestamp APIs only (Apple's list): resourceValues for file sizes or
    # disk space reads no timestamp, so it doesn't count.
    "NSPrivacyAccessedAPICategoryFileTimestamp": (
        r"contentModificationDateKey|creationDateKey|contentAccessDateKey|attributesOfItem|\.modificationDate\b|\.creationDate\b"
        r"|fileModificationDate|fileCreationDate|NSFileModificationDate|NSFileCreationDate|\bgetattrlist|\b[fl]?stat(at)?\(",
        {"C617.1", "3B52.1"}),
}

# Data core sends → the type a privacy manifest calls it.
DATA_SENT = {
    "NSPrivacyCollectedDataTypePhotosorVideos": "screenshots and screen recordings",
    "NSPrivacyCollectedDataTypeAudioData": "voice notes",
    "NSPrivacyCollectedDataTypeCustomerSupport": "the reporter's note",
    "NSPrivacyCollectedDataTypeProductInteraction": "screens and taps",
    "NSPrivacyCollectedDataTypePerformanceData": "memory, battery, heat and call timings",
    "NSPrivacyCollectedDataTypeOtherDiagnosticData": "device, OS, network metadata and logs",
    "NSPrivacyCollectedDataTypeEmailAddress": "Keroseen.identify(email:)",
    "NSPrivacyCollectedDataTypeName": "Keroseen.identify(name:)",
    "NSPrivacyCollectedDataTypeUserID": "the on-device id",
}

# KeroseenDiagnostics: handled errors, and MetricKit's crashes and hangs, the
# last two not linked (no identifier).
DIAGNOSTICS_SENT = {
    "NSPrivacyCollectedDataTypeOtherDiagnosticData": "handled errors: domain, code, scrubbed description, context, screen, stack",
    "NSPrivacyCollectedDataTypeCrashData": "MetricKit's crash reports: stacks, exception, build and device",
    "NSPrivacyCollectedDataTypePerformanceData": "MetricKit's hang reports: duration, sampled stack, build and device",
}

# Each module: its manifest, its sources, what it sends, and which types are
# linked to the user. Core's all are (identify() and the on-device id); the
# library's Other Diagnostic Data is, as an error's description or context can
# hold personal data.
MODULES = [
    ("Keroseen", DATA_SENT, set(DATA_SENT)),
    ("KeroseenDiagnostics", DIAGNOSTICS_SENT, {"NSPrivacyCollectedDataTypeOtherDiagnosticData"}),
]


def source_text(sources):
    parts = []
    for folder, _, files in os.walk(sources):
        for name in files:
            if name.endswith(".swift"):
                with open(os.path.join(folder, name), encoding="utf-8") as f:
                    parts.append(f.read())
    return "\n".join(parts)


def check(module, data_sent, linked):
    problems = []
    with open(os.path.join(ROOT, "Sources", module, "Resources/PrivacyInfo.xcprivacy"), "rb") as f:
        manifest = plistlib.load(f)

    if manifest.get("NSPrivacyTracking") is not False:
        problems.append("NSPrivacyTracking must be false")
    if manifest.get("NSPrivacyTrackingDomains"):
        problems.append("NSPrivacyTrackingDomains must be empty")

    code = source_text(os.path.join(ROOT, "Sources", module))
    declared = {a["NSPrivacyAccessedAPIType"]: set(a["NSPrivacyAccessedAPITypeReasons"]) for a in manifest.get("NSPrivacyAccessedAPITypes", [])}
    for category, (pattern, reasons) in REQUIRED_REASON.items():
        used = re.search(pattern, code) is not None
        if used and category not in declared:
            problems.append(f"the source uses {category} but the manifest doesn't declare it")
        if category in declared and not used:
            problems.append(f"the manifest declares {category} but nothing uses it")
        for reason in declared.get(category, set()) - reasons:
            problems.append(f"{category}: {reason} isn't a reason that fits")
    for category in declared.keys() - REQUIRED_REASON.keys():
        problems.append(f"{category} isn't one this check knows: add it here after reading Apple's list")

    collected = {c["NSPrivacyCollectedDataType"]: c for c in manifest.get("NSPrivacyCollectedDataTypes", [])}
    for data_type, what in data_sent.items():
        if data_type not in collected:
            problems.append(f"{data_type} ({what}) isn't declared")
    for data_type, entry in collected.items():
        if data_type not in data_sent:
            problems.append(f"{data_type} is declared but this check doesn't know why")
        if entry.get("NSPrivacyCollectedDataTypeTracking") is not False:
            problems.append(f"{data_type} must not be for tracking")
        if entry.get("NSPrivacyCollectedDataTypePurposes") != ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]:
            problems.append(f"{data_type} must be for App Functionality only")
        if entry.get("NSPrivacyCollectedDataTypeLinked") is not (data_type in linked):
            problems.append(f"{data_type} must be declared {'linked' if data_type in linked else 'not linked'} to the user")
    return problems, len(declared), len(collected)


def main():
    failed = False
    for module, data_sent, linked in MODULES:
        problems, apis, types = check(module, data_sent, linked)
        for p in problems:
            print(f"✗ {module}: {p}", file=sys.stderr)
        if problems:
            failed = True
        else:
            print(f"✓ {module}: the privacy manifest's {apis} required-reason categories and {types} data types match the code")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
