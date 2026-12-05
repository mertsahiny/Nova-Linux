#!/usr/bin/env python3
"""Add NOVA's safety and post-install jobs to Debian's Calamares settings."""

from pathlib import Path
import re
import sys

settings = Path(sys.argv[1] if len(sys.argv) > 1 else "/etc/calamares/settings.conf")
text = settings.read_text(encoding="utf-8")

if "sequence:" not in text:
    raise SystemExit("Calamares settings.conf has no sequence section")

instances = [
    ("nova-efi-check", "nova-efi-check.conf"),
    ("nova-efi-rename", "nova-efi-rename.conf"),
    ("nova-live-cleanup", "nova-live-cleanup.conf"),
]

if not re.search(r"(?m)^instances\s*:", text):
    block = ["instances:"]
    for ident, config in instances:
        block.extend(
            [
                f"- id: {ident}",
                "  module: shellprocess",
                f"  config: {config}",
            ]
        )
    text = re.sub(r"(?m)^sequence\s*:", "\n".join(block) + "\n\nsequence:", text, count=1)
else:
    # The standard Calamares settings file may already define other instances.
    block = []
    for ident, config in instances:
        if not re.search(rf"(?m)^- id: {re.escape(ident)}\s*$", text):
            block.extend(
                [
                    f"- id: {ident}",
                    "  module: shellprocess",
                    f"  config: {config}",
                ]
            )
    if block:
        text = re.sub(r"(?m)^sequence\s*:", "\n".join(block) + "\n\nsequence:", text, count=1)

def insert_before_once(anchor: str, item: str) -> None:
    global text
    item_pattern = rf"(?m)^ *- *{re.escape(item)} *$"
    if re.search(item_pattern, text):
        return
    pattern = rf"(?m)^( *)- *{re.escape(anchor)} *$"

    def replace(match: re.Match[str]) -> str:
        indent = match.group(1)
        return f"{indent}- {item}\\n{indent}- {anchor}"

    text, count = re.subn(pattern, replace, text, count=1)
    if count != 1:
        raise SystemExit(f"Could not find Calamares sequence item: {anchor}")


def insert_after_once(anchor: str, item: str) -> None:
    global text
    item_pattern = rf"(?m)^ *- *{re.escape(item)} *$"
    if re.search(item_pattern, text):
        return
    pattern = rf"(?m)^( *)- *{re.escape(anchor)} *$"

    def replace(match: re.Match[str]) -> str:
        indent = match.group(1)
        return f"{indent}- {anchor}\\n{indent}- {item}"

    text, count = re.subn(pattern, replace, text, count=1)
    if count != 1:
        raise SystemExit(f"Could not find Calamares sequence item: {anchor}")

def insert_before_exec_item(anchor: str, item: str) -> None:
    global text
    item_pattern = rf"(?m)^ *- *{re.escape(item)} *$"
    if re.search(item_pattern, text):
        return
    exec_match = re.search(r"(?m)^ *- *exec: *$", text)
    if not exec_match:
        raise SystemExit("Could not find Calamares exec phase")
    before_exec, exec_tail = text[:exec_match.end()], text[exec_match.end():]
    pattern = rf"(?m)^( *)- *{re.escape(anchor)} *$"

    def replace(match: re.Match[str]) -> str:
        indent = match.group(1)
        return f"{indent}- {item}\\n{indent}- {anchor}"

    exec_tail, count = re.subn(pattern, replace, exec_tail, count=1)
    if count != 1:
        raise SystemExit(f"Could not find exec-phase sequence item: {anchor}")
    text = before_exec + exec_tail


# Run before the partition job: once Calamares applies partition changes,
# it is too late to protect a mistakenly selected Debian EFI/root partition.
insert_before_exec_item("partition", "nova-efi-guard")

# The check runs after Calamares has mounted the selected partitions, but
# before unpackfs/bootloader jobs can write NOVA's files.
insert_after_once("mount", "shellprocess@nova-efi-check")

# Generate the target GRUB configuration before installing GRUB.
if not re.search(r"(?m)^\s*-\s*grubcfg\s*$", text):
    insert_before_once("bootloader", "grubcfg")

insert_after_once("bootloader", "shellprocess@nova-efi-rename")
insert_after_once("shellprocess@nova-efi-rename", "shellprocess@nova-live-cleanup")

settings.write_text(text, encoding="utf-8")
print(f"Updated Calamares settings: {settings}")
