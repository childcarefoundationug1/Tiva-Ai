#!/usr/bin/env python3
"""TIVA AI backup manager with integrity verification."""

import hashlib
import json
import shutil
from datetime import datetime, timezone
from pathlib import Path


class BackupManager:
    def __init__(self, root=None):
        self.root = Path(
            root or Path(__file__).resolve().parent.parent
        ).resolve()

        self.backup_dir = self.root / ".tiva_backups"
        self.manifest = self.backup_dir / "manifest.jsonl"

    def _target(self, relative_path):
        relative = Path(relative_path)

        if relative.is_absolute() or ".." in relative.parts:
            raise ValueError("Unsafe backup path.")

        if (
            not relative.parts
            or relative.parts[0] == ".tiva_backups"
            or relative.as_posix() == ".tiva_repair_history.jsonl"
        ):
            raise ValueError("Internal backup data is protected.")

        target = self.root / relative
        current = self.root

        for part in relative.parts:
            current = current / part
            if current.is_symlink():
                raise ValueError("Symbolic links are not allowed.")

        if not target.resolve().is_relative_to(self.root):
            raise ValueError("Path is outside the project.")

        return target

    def _backup_target(self, relative_path):
        relative = Path(relative_path)

        if relative.is_absolute() or ".." in relative.parts:
            raise ValueError("Unsafe backup path.")

        if not relative.parts or relative.parts[0] != ".tiva_backups":
            raise ValueError("Restoration source must be inside backup storage.")

        if relative.suffix != ".bak":
            raise ValueError("Only .bak files can be restored.")

        target = self.root / relative
        current = self.root

        for part in relative.parts:
            current = current / part
            if current.is_symlink():
                raise ValueError("Symbolic links are not allowed.")

        if not target.resolve().is_relative_to(self.backup_dir.resolve()):
            raise ValueError("Backup is outside backup storage.")

        if not target.is_file():
            raise FileNotFoundError(relative_path)

        return target

    @staticmethod
    def _hash(path):
        digest = hashlib.sha256()

        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(65536), b""):
                digest.update(chunk)

        return digest.hexdigest()

    def _record(self, entry):
        self.backup_dir.mkdir(parents=True, exist_ok=True)

        with self.manifest.open("a", encoding="utf-8") as output:
            output.write(json.dumps(entry) + "\n")

    def create_backup(self, relative_path):
        target = self._target(relative_path)

        if not target.is_file():
            raise FileNotFoundError(relative_path)

        self.backup_dir.mkdir(parents=True, exist_ok=True)

        timestamp = datetime.now(timezone.utc).strftime(
            "%Y%m%dT%H%M%S%fZ"
        )

        backup = self.backup_dir / (
            f"{timestamp}-{target.name}.bak"
        )

        shutil.copy2(target, backup)

        entry = {
            "timestamp": timestamp,
            "file": str(target.relative_to(self.root)),
            "backup": str(backup.relative_to(self.root)),
            "sha256": self._hash(backup),
            "status": "created",
        }

        self._record(entry)
        return entry

    def list_backups(self):
        if not self.manifest.is_file():
            return []

        entries = []

        for line in self.manifest.read_text(
            encoding="utf-8"
        ).splitlines():
            if line.strip():
                entries.append(json.loads(line))

        return entries

    def verify_backup(self, backup_path, expected_hash):
        try:
            backup = self._backup_target(backup_path)
        except (ValueError, FileNotFoundError):
            return False

        return self._hash(backup) == expected_hash

    def restore_backup(
        self,
        backup_path,
        relative_path,
        expected_hash,
        approved=False,
    ):
        if not approved:
            raise PermissionError(
                "Explicit restoration approval is required."
            )

        backup = self._backup_target(backup_path)
        target = self._target(relative_path)

        if not backup.is_file():
            raise FileNotFoundError(backup_path)

        if not self.verify_backup(backup_path, expected_hash):
            raise ValueError("Backup integrity verification failed.")

        if not target.parent.is_dir():
            raise FileNotFoundError("Target directory does not exist.")

        # Preserve the current version before restoration.
        current_backup = None

        if target.is_file():
            current_backup = self.create_backup(relative_path)

        shutil.copy2(backup, target)

        if self._hash(target) != expected_hash:
            if current_backup:
                shutil.copy2(
                    self.root / current_backup["backup"],
                    target,
                )
            raise RuntimeError("Restoration verification failed.")

        entry = {
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "file": str(target.relative_to(self.root)),
            "backup": str(backup.relative_to(self.root)),
            "status": "restored",
        }

        self._record(entry)
        return entry
