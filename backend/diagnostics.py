#!/usr/bin/env python3
"""TIVA AI Developer Diagnostics Engine - safe project scanner."""

import ast
import json
import shutil
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent

REQUIRED_FILES = [
    "backend/server.py",
    "backend/diagnostics.py",
    "pubspec.yaml",
    "lib/main.dart",
    "lib/app.dart",
    "lib/services/ai_service.dart",
    "lib/services/voice_service.dart",
    "lib/screens/chat_screen.dart",
    "test/widget_test.dart",
]

EXCLUDED_DIRS = {
    ".git", ".dart_tool", ".venv", "venv",
    "__pycache__", "build", ".idea",
}


class Diagnostics:
    def __init__(self, root=ROOT):
        self.root = Path(root)
        self.findings = []
        self.ci_status = "unverified"
        self.ci_details = {}

    def report(self, severity, code, message, file=None, recommendation=None):
        self.findings.append({
            "severity": severity,
            "code": code,
            "message": message,
            "file": file,
            "recommendation": recommendation,
        })

    def check_required_files(self):
        for name in REQUIRED_FILES:
            if not (self.root / name).is_file():
                self.report(
                    "ERROR", "MISSING_FILE",
                    f"Required project file is missing: {name}",
                    name,
                    "Restore the file from a verified backup or project source.",
                )

    def check_python_syntax(self):
        backend = self.root / "backend"

        for path in backend.rglob("*.py"):
            if any(part in EXCLUDED_DIRS for part in path.parts):
                continue

            try:
                source = path.read_text(encoding="utf-8")
                ast.parse(source, filename=str(path))
            except SyntaxError as exc:
                self.report(
                    "ERROR", "PYTHON_SYNTAX",
                    f"Python syntax error at line {exc.lineno}: {exc.msg}",
                    str(path.relative_to(self.root)),
                    "Inspect the reported line and correct the syntax.",
                )
            except (OSError, UnicodeError) as exc:
                self.report(
                    "ERROR", "PYTHON_READ",
                    f"Could not inspect Python file: {exc}",
                    str(path.relative_to(self.root)),
                    "Check file permissions and encoding.",
                )

    def check_development_tools(self):
        for tool in ("python", "pytest", "git"):
            if shutil.which(tool):
                self.report(
                    "INFO", "TOOL_AVAILABLE",
                    f"{tool} is available in the local Termux environment.",
                )
            else:
                self.report(
                    "ERROR", "TOOL_MISSING",
                    f"Required local tool {tool} was not found.",
                    recommendation=f"Install or configure {tool}.",
                )

    def check_ci_workflow(self):
        workflow = self.root / ".github/workflows/android-apk.yml"

        if not workflow.is_file():
            self.report(
                "ERROR", "CI_WORKFLOW_MISSING",
                "Android GitHub Actions workflow was not found.",
                ".github/workflows/android-apk.yml",
                "Restore the Android workflow.",
            )
            return

        content = workflow.read_text(encoding="utf-8")

        checks = {
            "FLUTTER_SETUP": "subosito/flutter-action",
            "FLUTTER_ANALYSIS": "flutter analyze",
            "ANDROID_BUILD": "flutter build apk",
        }

        for code, required in checks.items():
            if required in content:
                self.report(
                    "INFO", code,
                    f"GitHub Actions workflow contains: {required}.",
                    ".github/workflows/android-apk.yml",
                )
            else:
                self.report(
                    "WARNING", code,
                    f"GitHub Actions workflow does not contain: {required}.",
                    ".github/workflows/android-apk.yml",
                    "Review the Android CI workflow configuration.",
                )

    def check_github_actions(self):
        try:
            try:
                from .github_monitor import GitHubMonitor
            except ImportError:
                from github_monitor import GitHubMonitor

            result = GitHubMonitor(self.root).run()
        except Exception as exc:
            self.ci_status = "unverified"
            self.report(
                "WARNING", "CI_MONITOR_ERROR",
                f"Could not inspect GitHub Actions: {exc}",
                recommendation="Check the GitHub CLI and monitor configuration.",
            )
            return

        status = result.get("status", "unknown")
        matches = result.get("matches_local_commit", False)
        self.ci_status = "unverified"

        if status == "unavailable" or status == "not_run" or status == "error":
            self.report(
                "WARNING", "CI_UNVERIFIED",
                result.get("message", "GitHub Actions could not be verified."),
                recommendation="Check GitHub authentication and workflow history.",
            )
        elif not matches:
            self.report(
                "WARNING", "CI_COMMIT_MISMATCH",
                "The available workflow result does not match the current local commit.",
                recommendation="Run CI for the current commit before claiming a verified build.",
            )
        elif status == "running":
            self.ci_status = "running"
            self.report(
                "INFO", "CI_RUNNING",
                "GitHub Actions is still running for the current local commit.",
            )
        elif status == "success":
            self.ci_status = "success"
            self.report(
                "INFO", "CI_SUCCESS",
                "GitHub Actions successfully analyzed and built the current commit.",
            )
        elif status == "failure":
            self.ci_status = "failure"
            self.report(
                "ERROR", "CI_FAILED",
                "GitHub Actions failed for the current local commit.",
                recommendation="Inspect the failed workflow steps and correct the reported cause.",
            )
        else:
            self.report(
                "WARNING", "CI_OTHER_RESULT",
                f"GitHub Actions finished with result: {status}.",
                recommendation="Inspect the workflow result before treating the build as successful.",
            )

        self.ci_details = {
            "run_id": result.get("run_id"),
            "tested_commit": result.get("tested_commit"),
            "matches_local_commit": matches,
            "status": status,
            "url": result.get("url"),
            "working_tree_clean": self.working_tree_clean,
            "local_changes": self.git_change_counts,
        }

    def check_git_changes(self):
        self.working_tree_clean = None
        self.git_change_counts = {
            "modified": 0,
            "staged": 0,
            "untracked": 0,
            "deleted": 0,
        }

        if not shutil.which("git"):
            return

        status = subprocess.run(
            ["git", "status", "--porcelain=v1", "--untracked-files=all"],
            cwd=self.root,
            capture_output=True,
            text=True,
            timeout=30,
        )

        if status.returncode != 0:
            self.report(
                "WARNING", "GIT_STATUS_UNAVAILABLE",
                status.stderr.strip() or "Could not inspect Git working-tree status.",
                recommendation="Check the Git repository and permissions.",
            )
            return

        lines = [line for line in status.stdout.splitlines() if line]
        for line in lines:
            code = line[:2]

            if code == "??":
                self.git_change_counts["untracked"] += 1
                continue

            if "D" in code:
                self.git_change_counts["deleted"] += 1
            elif "A" in code:
                self.git_change_counts["staged"] += 1
            else:
                self.git_change_counts["modified"] += 1

            if code[0] != " ":
                self.git_change_counts["staged"] += 1

        self.working_tree_clean = not lines

        diff = subprocess.run(
            ["git", "diff", "--check"],
            cwd=self.root,
            capture_output=True,
            text=True,
            timeout=30,
        )

        if diff.returncode:
            self.report(
                "ERROR", "GIT_DIFF_CHECK",
                diff.stdout.strip() or diff.stderr.strip(),
                recommendation="Inspect and correct the reported whitespace errors.",
            )
        else:
            self.report(
                "INFO", "GIT_DIFF_CHECK",
                "No whitespace errors were detected in tracked unstaged changes.",
            )

        if self.working_tree_clean:
            self.report(
                "INFO", "GIT_WORKTREE_CLEAN",
                "Git working tree is clean.",
            )
        else:
            counts = self.git_change_counts
            self.report(
                "WARNING", "LOCAL_CHANGES_UNVERIFIED",
                "Local changes exist and have not been verified by the recorded GitHub Actions build. "
                f"Modified: {counts['modified']}; staged: {counts['staged']}; "
                f"untracked: {counts['untracked']}; deleted: {counts['deleted']}.",
                recommendation="Run local checks and obtain a successful GitHub Actions build for these exact changes before claiming full verification.",
            )

    def run(self):
        self.check_required_files()
        self.check_python_syntax()
        self.check_development_tools()
        self.check_ci_workflow()
        self.check_git_changes()
        self.check_github_actions()

        try:
            from .error_analyzer import ErrorAnalyzer
        except ImportError:
            from error_analyzer import ErrorAnalyzer

        analyzer = ErrorAnalyzer(self.root)
        analyzed_findings = [
            analyzer.analyze_finding(finding)
            for finding in self.findings
        ]

        errors = sum(x["severity"] == "ERROR" for x in self.findings)
        warnings = sum(x["severity"] == "WARNING" for x in self.findings)

        if errors:
            overall_status = "issues_found"
        elif warnings:
            overall_status = "attention_required"
        elif self.ci_status == "success" and self.working_tree_clean is True:
            overall_status = "healthy"
        elif self.ci_status == "success" and self.working_tree_clean is False:
            overall_status = "local_changes_unverified"
        elif self.ci_status == "running":
            overall_status = "ci_in_progress"
        else:
            overall_status = "local_checks_passed_ci_unverified"

        return {
            "engine": "TIVA Developer Diagnostics",
            "version": "0.2.0",
            "status": overall_status,
            "github_actions": self.ci_details,
            "summary": {
                "total": len(self.findings),
                "errors": errors,
                "warnings": warnings,
                "information": len(self.findings) - errors - warnings,
            },
            "findings": self.findings,
            "analysis": analyzed_findings,
        }


if __name__ == "__main__":
    result = Diagnostics().run()
    print(json.dumps(result, indent=2))
    raise SystemExit(
        1 if result["summary"]["errors"] else 0
    )
