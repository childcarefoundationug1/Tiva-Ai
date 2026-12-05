#!/usr/bin/env python3
"""TIVA AI Error Analyzer - identifies and explains development errors."""

import re
from pathlib import Path


class ErrorAnalyzer:
    def __init__(self, root=None):
        self.root = Path(root or Path(__file__).resolve().parent.parent)

    def analyze_finding(self, finding):
        code = finding.get("code", "UNKNOWN")
        message = finding.get("message", "No error message supplied.")
        severity = finding.get("severity", "WARNING")
        file = finding.get("file")

        explanations = {
            "PYTHON_SYNTAX": (
                "Python source contains invalid syntax.",
                "Inspect the reported line and correct the Python syntax.",
                "Run python -m py_compile on the affected file.",
            ),
            "PYTHON_READ": (
                "The analyzer could not read a Python source file.",
                "Check the file path, permissions and text encoding.",
                "Run the Python syntax scanner again.",
            ),
            "MISSING_FILE": (
                "A required project file could not be found.",
                "Check the project structure and restore the file from a verified source.",
                "Run the required-file scanner again.",
            ),
            "GIT_DIFF_CHECK": (
                "Git detected whitespace problems in tracked changes.",
                "Inspect the affected lines and correct whitespace errors.",
                "Run git diff --check again.",
            ),
            "CI_FAILED": (
                "The GitHub Actions workflow failed.",
                "Inspect the failed workflow step and its error log before changing code.",
                "Rerun the relevant CI checks after correction.",
            ),
            "CI_COMMIT_MISMATCH": (
                "The available CI result belongs to a different commit.",
                "Verify the current commit and obtain a CI result for that exact commit.",
                "Compare the tested commit with git rev-parse HEAD.",
            ),
            "TOOL_MISSING": (
                "A required local development tool is unavailable.",
                "Check whether the tool is required locally or provided by GitHub Actions.",
                "Repeat the relevant environment check.",
            ),
            "CI_UNVERIFIED": (
                "A current GitHub Actions result could not be verified.",
                "Check GitHub CLI authentication and workflow history.",
                "Run the read-only GitHub monitor again.",
            ),
            "TOOL_AVAILABLE": (
                "A required development tool is installed and accessible.",
                "No repair is necessary. Continue using the available tool.",
                "Run the relevant tool version or availability check again.",
            ),
            "FLUTTER_SETUP": (
                "The Android workflow contains Flutter environment setup.",
                "No repair is necessary. Verify the configured Flutter version in CI.",
                "Check the Flutter setup step in GitHub Actions.",
            ),
            "FLUTTER_ANALYSIS": (
                "The Android workflow includes Flutter static analysis.",
                "No repair is necessary. Ensure analyzer errors are not ignored.",
                "Verify the Flutter analysis step in GitHub Actions.",
            ),
            "ANDROID_BUILD": (
                "The Android workflow includes release APK compilation.",
                "No repair is necessary. Verify the release build in CI.",
                "Check the Android build step in GitHub Actions.",
            ),
            "CI_SUCCESS": (
                "GitHub Actions successfully completed the checks for the current commit.",
                "No repair is necessary. Preserve the verified commit.",
                "Confirm the tested commit matches the current local commit.",
            ),
        }

        if code == "GIT_DIFF_CHECK" and severity == "INFO":
            explanation = "Git confirmed that tracked changes contain no whitespace errors."
            recommendation = "No repair is necessary."
            verification = "Run git diff --check again after future edits."
        else:
            explanation, recommendation, verification = explanations.get(
                code,
                (
                    "The analyzer does not yet recognize this error category.",
                    "Inspect the original message and investigate the affected component.",
                    "Repeat the check that originally detected the issue.",
                ),
            )

        line = None
        match = re.search(r"\bline\s+(\d+)\b", message, re.IGNORECASE)
        if match:
            line = int(match.group(1))

        return {
            "category": code,
            "severity": severity,
            "file": file,
            "line": line,
            "message": message,
            "explanation": explanation,
            "recommendation": recommendation,
            "verification": verification,
        }

    def analyze_text(self, text):
        results = []

        python_traceback = re.search(
            r'File "([^"]+)", line (\d+).*?\n'
            r'([A-Za-z_][A-Za-z0-9]*Error|SyntaxError): (.+)',
            text,
            re.DOTALL,
        )

        if python_traceback:
            file, line, error_type, message = python_traceback.groups()
            results.append({
                "category": error_type,
                "severity": "ERROR",
                "file": file,
                "line": int(line),
                "message": message,
                "explanation": (
                    f"Python reported {error_type} while executing this file."
                ),
                "recommendation": (
                    "Inspect the traceback and correct the underlying source issue."
                ),
                "verification": (
                    "Run python -m py_compile on the affected file, "
                    "then rerun the failing test."
                ),
            })

        flutter_patterns = [
            re.compile(
                r"^\s*(error|warning|info)\s*-\s*"
                r"([^:\n]+\.dart):(\d+):(\d+)\s*-\s*"
                r"(.*?)\s*-\s*([a-zA-Z0-9_]+)\s*$",
                re.IGNORECASE | re.MULTILINE,
            ),
            re.compile(
                r"^\s*(error|warning|info)\s*[•]\s*"
                r"(.*?)\s*[•]\s*"
                r"([^:\n]+\.dart):(\d+):(\d+)\s*[•]\s*"
                r"([a-zA-Z0-9_]+)\s*$",
                re.IGNORECASE | re.MULTILINE,
            ),
        ]

        for pattern in flutter_patterns:
            for match in pattern.finditer(text):
                groups = match.groups()

                if pattern is flutter_patterns[0]:
                    severity, file, line, column, message, rule = groups
                else:
                    severity, message, file, line, column, rule = groups

                results.append({
                    "category": "FLUTTER_" + severity.upper(),
                    "severity": severity.upper(),
                    "file": file.strip(),
                    "line": int(line),
                    "column": int(column),
                    "rule": rule.strip(),
                    "message": message.strip(),
                    "explanation": (
                        "Flutter analysis reported an issue at this source location."
                    ),
                    "recommendation": (
                        "Inspect the analyzer rule and correct the reported Dart code."
                    ),
                    "verification": (
                        "Run flutter analyze in GitHub Actions."
                    ),
                })

        if results and any(item["category"].startswith("FLUTTER_") for item in results):
            results = [
                item for item in results
                if not item["category"].startswith("FLUTTER_")
            ] + [
                item for item in results
                if item["category"].startswith("FLUTTER_")
            ]

        if not results and text.strip():
            results.append({
                "category": "UNCLASSIFIED",
                "severity": "WARNING",
                "file": None,
                "line": None,
                "message": text.strip()[:2000],
                "explanation": (
                    "The error format is not yet recognized by TIVA."
                ),
                "recommendation": (
                    "Preserve the original output and inspect it before attempting repairs."
                ),
                "verification": (
                    "Repeat the original failing check after investigation."
                ),
            })

        return results
