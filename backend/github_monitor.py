#!/usr/bin/env python3
"""Read-only GitHub Actions monitor for TIVA AI."""

import json
import shutil
import subprocess
from pathlib import Path


class GitHubMonitor:
    def __init__(self, root=None):
        self.root = Path(root or Path(__file__).resolve().parent.parent)

    def command(self, args):
        try:
            result = subprocess.run(
                ["gh", *args],
                cwd=self.root,
                capture_output=True,
                text=True,
                timeout=45,
            )
            if result.returncode != 0:
                return None, result.stderr.strip() or "GitHub CLI command failed."
            return result.stdout, None
        except subprocess.TimeoutExpired:
            return None, "GitHub CLI request timed out."
        except OSError as exc:
            return None, str(exc)

    def run(self):
        if not shutil.which("gh"):
            return {
                "status": "unavailable",
                "message": "GitHub CLI (gh) is not installed.",
            }

        local = subprocess.run(
            ["git", "rev-parse", "HEAD"],
            cwd=self.root,
            capture_output=True,
            text=True,
        )

        current_sha = local.stdout.strip() if local.returncode == 0 else None

        output, error = self.command([
            "run", "list",
            "--workflow", "android-apk.yml",
            "--limit", "10",
            "--json",
            "databaseId,headSha,status,conclusion,createdAt,event,headBranch,url",
        ])

        if error:
            return {"status": "unavailable", "message": error}

        try:
            runs = json.loads(output)
        except (TypeError, json.JSONDecodeError):
            return {
                "status": "error",
                "message": "GitHub returned invalid workflow data.",
            }

        if not runs:
            return {
                "status": "not_run",
                "message": "No Android workflow runs were found.",
            }

        latest = runs[0]
        matching = next(
            (run for run in runs if run.get("headSha") == current_sha),
            None,
        )

        selected = matching or latest

        details_output, details_error = self.command([
            "run", "view", str(selected["databaseId"]),
            "--json", "status,conclusion,headSha,jobs,url",
        ])

        if details_error:
            return {
                "status": "unavailable",
                "message": details_error,
                "latest_run": latest,
            }

        try:
            details = json.loads(details_output)
        except (TypeError, json.JSONDecodeError):
            return {
                "status": "error",
                "message": "Could not read workflow job details.",
            }

        jobs = []
        for job in details.get("jobs", []):
            steps = [
                {
                    "name": step.get("name"),
                    "status": step.get("status"),
                    "conclusion": step.get("conclusion"),
                }
                for step in job.get("steps", [])
            ]
            jobs.append({
                "name": job.get("name"),
                "status": job.get("status"),
                "conclusion": job.get("conclusion"),
                "steps": steps,
            })

        conclusion = details.get("conclusion")
        status = details.get("status")

        if status != "completed":
            result_status = "running"
        elif conclusion == "success":
            result_status = "success"
        elif conclusion == "failure":
            result_status = "failure"
        else:
            result_status = "completed_with_other_result"

        return {
            "status": result_status,
            "matches_local_commit": bool(
                current_sha and details.get("headSha") == current_sha
            ),
            "local_commit": current_sha,
            "tested_commit": details.get("headSha"),
            "run_id": selected.get("databaseId"),
            "created_at": selected.get("createdAt"),
            "event": selected.get("event"),
            "branch": selected.get("headBranch"),
            "url": details.get("url"),
            "jobs": jobs,
            "historical_run_count": len(runs),
        }


if __name__ == "__main__":
    print(json.dumps(GitHubMonitor().run(), indent=2))
