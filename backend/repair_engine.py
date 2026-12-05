#!/usr/bin/env python3
"""TIVA AI controlled, backup-first repair engine."""

import ast
import json
import os
import shutil
import tempfile
from datetime import datetime, timezone
from pathlib import Path

try:
    from .backup_manager import BackupManager
except ImportError:
    from backup_manager import BackupManager


class RepairEngine:
    def __init__(self, root=None):
        self.root = Path(
            root or Path(__file__).resolve().parent.parent
        ).resolve()

        self.backup_dir = self.root / ".tiva_backups"
        self.history_file = self.root / ".tiva_repair_history.jsonl"
        self.backup_manager = BackupManager(self.root)

    def _resolve_target(self, relative_path):
        relative = Path(relative_path)

        if relative.is_absolute():
            raise ValueError("Absolute paths are not allowed.")

        if ".." in relative.parts:
            raise ValueError("Parent-directory traversal is not allowed.")

        if (
            not relative.parts
            or relative.parts[0] == ".tiva_backups"
            or relative.as_posix() == ".tiva_repair_history.jsonl"
        ):
            raise ValueError("Internal repair data is protected.")

        target = self.root / relative

        current = self.root
        for part in relative.parts:
            current = current / part
            if current.is_symlink():
                raise ValueError("Symbolic links are not allowed.")

        if not target.resolve().is_relative_to(self.root):
            raise ValueError("Target is outside the project.")

        if not target.is_file():
            raise FileNotFoundError(relative_path)

        return target

    def preview_text_replacement(
        self, relative_path, old_text, new_text
    ):
        target = self._resolve_target(relative_path)
        content = target.read_text(encoding="utf-8")

        occurrences = content.count(old_text)

        return {
            "file": str(target.relative_to(self.root)),
            "occurrences": occurrences,
            "safe_to_apply": occurrences == 1,
            "changes_file": False,
            "approval_required": True,
            "message": (
                "One exact replacement is available."
                if occurrences == 1
                else "Repair rejected: expected exactly one matching section."
            ),
        }

    def _record(self, entry):
        self.history_file.parent.mkdir(
            parents=True, exist_ok=True
        )

        with self.history_file.open("a", encoding="utf-8") as history:
            history.write(json.dumps(entry) + "\n")

    def apply_text_replacement(
        self,
        relative_path,
        old_text,
        new_text,
        approved=False,
    ):
        if not approved:
            raise PermissionError(
                "Explicit repair approval is required."
            )

        if not isinstance(old_text, str) or not old_text:
            raise ValueError("Original text must be a non-empty string.")

        if not isinstance(new_text, str):
            raise ValueError("Replacement text must be a string.")

        target = self._resolve_target(relative_path)
        original = target.read_text(encoding="utf-8")

        if original.count(old_text) != 1:
            raise ValueError(
                "Repair rejected: original text must occur exactly once."
            )

        updated = original.replace(old_text, new_text, 1)

        if updated == original:
            raise ValueError("Repair would not change the file.")

        if target.suffix == ".py":
            ast.parse(updated, filename=str(target))

        backup_entry = self.backup_manager.create_backup(
            str(target.relative_to(self.root))
        )

        if not self.backup_manager.verify_backup(
            backup_entry["backup"],
            backup_entry["sha256"],
        ):
            raise RuntimeError("Backup integrity verification failed.")

        timestamp = backup_entry["timestamp"]
        backup = self.root / backup_entry["backup"]

        temporary_path = None

        try:
            with tempfile.NamedTemporaryFile(
                mode="w",
                encoding="utf-8",
                dir=target.parent,
                delete=False,
            ) as temporary:
                temporary.write(updated)
                temporary.flush()
                os.fsync(temporary.fileno())
                temporary_path = Path(temporary.name)

            os.replace(temporary_path, target)

            verified = target.read_text(encoding="utf-8")

            if verified != updated:
                raise RuntimeError("Content verification failed.")

            if target.suffix == ".py":
                ast.parse(verified, filename=str(target))

            entry = {
                "timestamp": timestamp,
                "file": str(target.relative_to(self.root)),
                "backup": str(backup.relative_to(self.root)),
                "operation": "exact_text_replacement",
                "status": "verified",
            }

            self._record(entry)

            return {
                **entry,
                "message": "Repair applied and verified successfully.",
            }

        except Exception:
            self.backup_manager.restore_backup(
                backup_entry["backup"],
                str(target.relative_to(self.root)),
                backup_entry["sha256"],
                approved=True,
            )
            raise

        finally:
            if temporary_path and temporary_path.exists():
                temporary_path.unlink()
