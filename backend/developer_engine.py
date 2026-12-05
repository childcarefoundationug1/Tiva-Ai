#!/usr/bin/env python3
"""Central coordinator for TIVA AI developer diagnostics and repairs."""

from pathlib import Path

from .diagnostics import Diagnostics
from .error_analyzer import ErrorAnalyzer
from .repair_engine import RepairEngine
from .backup_manager import BackupManager


class DeveloperEngine:
    def __init__(self, root=None):
        self.root = Path(
            root or Path(__file__).resolve().parent.parent
        ).resolve()

        self.diagnostics = Diagnostics(self.root)
        self.analyzer = ErrorAnalyzer(self.root)
        self.repair = RepairEngine(self.root)
        self.backups = BackupManager(self.root)

    def diagnose(self):
        """Scan the project and explain detected findings."""
        return self.diagnostics.run()

    def analyze_output(self, output):
        """Analyze Python, Flutter or other development output."""
        if not isinstance(output, str) or not output.strip():
            raise ValueError("Development output cannot be empty.")

        return self.analyzer.analyze_text(output)

    def preview_repair(self, file, old_text, new_text):
        """Preview a repair without changing the original file."""
        return self.repair.preview_text_replacement(
            file,
            old_text,
            new_text,
        )

    def apply_repair(
        self,
        file,
        old_text,
        new_text,
        approved=False,
    ):
        """Apply an explicitly approved repair."""
        if approved is not True:
            raise PermissionError(
                "User approval is required before applying repairs."
            )

        return self.repair.apply_text_replacement(
            file,
            old_text,
            new_text,
            approved=True,
        )

    def backup_inventory(self):
        """Return the recorded backup inventory."""
        return self.backups.list_backups()
