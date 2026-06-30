#!/usr/bin/env python3
"""
Convert missing CCAD epilepsy DICOM subjects into BIDS rawdata on a remote Mac.

The script runs locally but performs filesystem checks and conversion over SSH.
By default it is a dry run: it reports subjects present in sourcedata but absent
from rawdata. Add --convert to run dcm2bids for the missing subjects.
"""

from __future__ import annotations

import argparse
import os
import shlex
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path


DEFAULT_REMOTE = "imac1@10.157.29.87"
DEFAULT_BIDS_ROOT = "/Volumes/fMRI/Epilepsy_Cases/BIDS"
DEFAULT_LOCAL_BIDS_ROOT = (
    "/Users/pw1246/Library/CloudStorage/Box-Box/projects/CCAD/epilepsy/BIDSepi"
)
DEFAULT_SESSION = "01"
REMOTE_CONFIG_DIR_NAME = ".ccad-dcm2bids"


@dataclass(frozen=True)
class Subject:
    source_name: str
    bids_label: str
    source_path: str


def run(
    argv: list[str],
    *,
    capture: bool = False,
    check: bool = True,
    input_text: str | None = None,
) -> subprocess.CompletedProcess:
    kwargs = {
        "text": True,
        "check": check,
        "input": input_text,
    }
    if capture:
        kwargs.update({"stdout": subprocess.PIPE, "stderr": subprocess.PIPE})
    return subprocess.run(argv, **kwargs)


def ssh(remote: str, command: str, *, capture: bool = False) -> subprocess.CompletedProcess:
    return run(["ssh", remote, command], capture=capture)


def remote_zsh(remote: str, command: str, *, capture: bool = False) -> subprocess.CompletedProcess:
    return ssh(remote, "zsh -lc " + shlex.quote(command), capture=capture)


def remote_find_dirs(remote: str, path: str, *, name: str | None = None) -> list[str]:
    parts = [
        "find",
        shlex.quote(path),
        "-mindepth",
        "1",
        "-maxdepth",
        "1",
        "-type",
        "d",
    ]
    if name:
        parts.extend(["-name", shlex.quote(name)])
    parts.append("-print0")
    result = ssh(remote, " ".join(parts), capture=True)
    return [entry for entry in result.stdout.split("\0") if entry]


def bids_label_from_source(source_name: str) -> str:
    label = "".join(char for char in source_name if char.isalnum())
    if not label:
        raise ValueError(f"Could not derive BIDS label from {source_name!r}")
    return label


def discover_subjects(remote: str, source_dir: str) -> list[Subject]:
    subjects = []
    for source_path in sorted(remote_find_dirs(remote, source_dir)):
        source_name = os.path.basename(source_path.rstrip("/"))
        subjects.append(
            Subject(
                source_name=source_name,
                bids_label=bids_label_from_source(source_name),
                source_path=source_path,
            )
        )
    return subjects


def discover_rawdata_labels(remote: str, rawdata_dir: str) -> set[str]:
    labels = set()
    for path in remote_find_dirs(remote, rawdata_dir, name="sub-*"):
        folder = os.path.basename(path.rstrip("/"))
        labels.add(folder.removeprefix("sub-"))
    return labels


def pick_study_dir(remote: str, subject: Subject) -> str:
    study_dirs = sorted(remote_find_dirs(remote, subject.source_path))
    if not study_dirs:
        raise RuntimeError(f"No study directories found under {subject.source_path}")
    if len(study_dirs) > 1:
        names = ", ".join(os.path.basename(path) for path in study_dirs)
        print(
            f"WARNING: {subject.source_name} has multiple study folders; "
            f"using the first sorted folder: {os.path.basename(study_dirs[0])}. "
            f"All folders: {names}",
            file=sys.stderr,
        )
    return study_dirs[0]


def remote_home(remote: str) -> str:
    result = remote_zsh(remote, "printf %s \"$HOME\"", capture=True)
    home = result.stdout.strip()
    if not home.startswith("/"):
        raise RuntimeError(f"Could not determine remote home directory: {home!r}")
    return home


def install_remote_config(remote: str, local_config: Path) -> str:
    remote_config_dir = f"{remote_home(remote)}/{REMOTE_CONFIG_DIR_NAME}"
    remote_config = f"{remote_config_dir}/{local_config.name}"
    remote_zsh(remote, f"mkdir -p {shlex.quote(remote_config_dir)}")
    run(["scp", str(local_config), f"{remote}:{remote_config}"])
    return remote_config


def remote_path_setup() -> str:
    return (
        'export PATH="$HOME/bin:'
        '$HOME/miniconda3/bin:'
        '$HOME/anaconda3/bin:'
        '$HOME/opt/miniconda3/bin:'
        '$HOME/opt/anaconda3/bin:'
        '/opt/miniconda3/bin:'
        '/opt/anaconda3/bin:'
        '$PATH"'
    )


def ensure_remote_tools(remote: str) -> None:
    command = (
        f"{remote_path_setup()}; "
        "command -v dcm2niix >/dev/null || "
        "{ echo 'ERROR: dcm2niix not found on remote PATH' >&2; exit 127; }; "
        "command -v dcm2bids >/dev/null || "
        "{ echo 'ERROR: dcm2bids not found on remote PATH' >&2; exit 127; }; "
        "echo dcm2niix=$(command -v dcm2niix); "
        "echo dcm2bids=$(command -v dcm2bids)"
    )
    remote_zsh(remote, command)


def convert_subject(
    *,
    remote: str,
    subject: Subject,
    study_dir: str,
    rawdata_dir: str,
    remote_config: str,
    session: str,
    clobber: bool,
) -> None:
    cmd = [
        f"{remote_path_setup()};",
        "dcm2bids",
        "-d",
        shlex.quote(study_dir),
        "-p",
        shlex.quote(subject.bids_label),
        "-s",
        shlex.quote(session),
        "-c",
        shlex.quote(remote_config),
        "-o",
        shlex.quote(rawdata_dir),
        "--force_dcm2bids",
    ]
    if clobber:
        cmd.append("--clobber")
    remote_zsh(remote, " ".join(cmd))


def sync_rawdata_to_local(remote: str, remote_rawdata_dir: str, local_bids_root: Path) -> None:
    local_rawdata_dir = local_bids_root / "rawdata"
    local_rawdata_dir.mkdir(parents=True, exist_ok=True)
    remote_source = f"{remote}:{remote_rawdata_dir.rstrip('/')}/"
    local_destination = f"{local_rawdata_dir}/"
    print(f"\nSyncing remote rawdata to {local_rawdata_dir}")
    run(["rsync", "-avh", remote_source, local_destination])


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Report or convert CCAD DICOM subjects missing from BIDS rawdata."
    )
    parser.add_argument("--remote", default=DEFAULT_REMOTE)
    parser.add_argument("--bids-root", default=DEFAULT_BIDS_ROOT)
    parser.add_argument(
        "--local-bids-root",
        type=Path,
        default=Path(DEFAULT_LOCAL_BIDS_ROOT),
        help="Local BIDS root where remote rawdata is rsynced as <root>/rawdata.",
    )
    parser.add_argument("--session", default=DEFAULT_SESSION)
    parser.add_argument(
        "--config",
        type=Path,
        default=Path(__file__).resolve().parents[1]
        / "configs"
        / "ccad_dcm2bids_config.json",
    )
    parser.add_argument(
        "--convert",
        action="store_true",
        help="Run dcm2bids for missing subjects. Without this, only report.",
    )
    parser.add_argument(
        "--clobber",
        action="store_true",
        help="Allow dcm2bids to overwrite existing output files.",
    )
    parser.add_argument(
        "--no-sync",
        action="store_true",
        help="Do not rsync remote rawdata back to the local BIDS folder after conversion.",
    )
    parser.add_argument(
        "--sync-only",
        action="store_true",
        help="Only rsync remote rawdata to the local BIDS folder; do not convert.",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    source_dir = f"{args.bids_root.rstrip('/')}/sourcedata"
    rawdata_dir = f"{args.bids_root.rstrip('/')}/rawdata"

    if not args.config.exists():
        print(f"Config file not found: {args.config}", file=sys.stderr)
        return 2

    subjects = discover_subjects(args.remote, source_dir)
    rawdata_labels = discover_rawdata_labels(args.remote, rawdata_dir)
    missing = [subject for subject in subjects if subject.bids_label not in rawdata_labels]

    print(f"Remote: {args.remote}")
    print(f"Sourcedata subjects: {len(subjects)}")
    print(f"Rawdata subjects: {len(rawdata_labels)}")
    print(f"Missing from rawdata: {len(missing)}")

    for subject in missing:
        print(f"  {subject.source_name} -> sub-{subject.bids_label}")

    if args.sync_only:
        sync_rawdata_to_local(args.remote, rawdata_dir, args.local_bids_root)
        return 0

    if not args.convert:
        print("\nDry run only. Add --convert to convert the missing subjects.")
        return 0

    if missing:
        remote_config = install_remote_config(args.remote, args.config)
        print(f"\nUploaded config to {args.remote}:{remote_config}")
        ensure_remote_tools(args.remote)

        for subject in missing:
            study_dir = pick_study_dir(args.remote, subject)
            print(f"\nConverting {subject.source_name}")
            print(f"  study: {study_dir}")
            print(f"  output: {rawdata_dir}/sub-{subject.bids_label}/ses-{args.session}")
            convert_subject(
                remote=args.remote,
                subject=subject,
                study_dir=study_dir,
                rawdata_dir=rawdata_dir,
                remote_config=remote_config,
                session=args.session,
                clobber=args.clobber,
            )
    else:
        print("\nNo missing subjects to convert.")

    if not args.no_sync:
        sync_rawdata_to_local(args.remote, rawdata_dir, args.local_bids_root)

    print("\nDone.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
