#!/usr/bin/env python3
"""Regression test for NOVA's Calamares settings configurator."""

from pathlib import Path
import subprocess
import sys
import tempfile

import yaml


REPO = Path(__file__).resolve().parents[1]
CONFIGURATOR = REPO / "build/configure-calamares-settings.py"
SAMPLE = """\
modules-search: [ local ]

sequence:
- show:
- welcome
- partition
- users
- summary
- exec:
- partition
- mount
- unpackfs
- machineid
- initramfs
- users
- bootloader
- umount
- show:
- finished

branding: debian
"""


def main():
    with tempfile.TemporaryDirectory(prefix="nova-calamares-test-") as temp:
        settings = Path(temp) / "settings.conf"
        settings.write_text(SAMPLE, encoding="utf-8")

        subprocess.run([sys.executable, str(CONFIGURATOR), str(settings)], check=True)
        first = settings.read_text(encoding="utf-8")
        parsed = yaml.safe_load(first)
        assert isinstance(parsed, dict)
        assert parsed["branding"] == "debian"

        exec_section = first.split("- exec:", 1)[1].split("- show:", 1)[0]
        assert exec_section.index("- nova-efi-guard") < exec_section.index("- partition")
        assert exec_section.index("- mount") < exec_section.index("- shellprocess@nova-efi-check")
        assert exec_section.index("- grubcfg") < exec_section.index("- bootloader")
        assert exec_section.index("- bootloader") < exec_section.index("- shellprocess@nova-efi-rename")
        assert exec_section.index("- shellprocess@nova-live-cleanup") < exec_section.index("- users")

        subprocess.run([sys.executable, str(CONFIGURATOR), str(settings)], check=True)
        second = settings.read_text(encoding="utf-8")
        assert second == first, "Calamares settings configurator must be idempotent"

    print("NOVA Calamares settings tests passed.")


if __name__ == "__main__":
    main()
