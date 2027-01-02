#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pytest==9.1.1"]
# ///
"""Prove how backup-drive treats a partial home backup (restic exit 3)."""

import os
import subprocess
import sys
from collections.abc import Iterator
from pathlib import Path

import pytest
from test_backup_restore import (
    REAL_RESTIC,
    REAL_UV,
    Machine,
    calls,
    machine,  # noqa: F401
    run_script,
)

# Only the home backup is scripted here; every other call reaches the shared fake restic.
HOME_BACKUP_STUB = r"""#!/bin/bash
"$TEST_PYTHON" "$HOME/fake_commands.py" restic "$@" || exit
if [ "$1" = backup ] && [[ " $* " != *" --stdin-from-command "* ]]; then
  cat "$HOME/home-backup-output"
  exit "${HOME_BACKUP_EXIT:-0}"
fi
"""
# The line shapes restic 0.20.0 prints for absolute source paths, taken from a real run.
UNREADABLE_FILE = "error: open /src/a file: permission denied\n"
UNREADABLE_DIR = "error: openfile for readdirnames failed: open /src/db: permission denied\n"
SUMMARY = "snapshot e59a3ade saved\nWarning: at least one source file could not be read\n"


@pytest.fixture
def drive(machine: Machine) -> Machine:  # noqa: F811
    """Script the home backup's output and exit code on top of the shared fake machine."""
    home, env = machine
    (home / ".local/bin/restic").write_text(HOME_BACKUP_STUB)
    (home / "home-backup-output").write_text(UNREADABLE_FILE + SUMMARY)
    return home, env


@pytest.fixture
def unreadable(drive: Machine) -> Iterator[tuple[Path, Path]]:
    """Make one real file and one real folder unreadable, and restore them for cleanup."""
    home, _ = drive
    blocked_file, blocked_dir = home / "work/secret file", home / "projects/db"
    blocked_file.write_text("unreadable fixture\n")
    blocked_dir.mkdir()
    blocked_file.chmod(0)
    blocked_dir.chmod(0)
    yield blocked_file, blocked_dir
    blocked_file.chmod(0o600)
    blocked_dir.chmod(0o700)


def read_state(home: Path, name: str) -> str:
    """Return one of the files backup-drive leaves for the health check and for him."""
    return (home / ".local/state/backup-drive" / name).read_text()


def read_failure(home: Path) -> str:
    """Return the failure text of a status that must be one dated FAIL line."""
    status = read_state(home, "status")
    assert status.count("\n") == 1 and status.endswith("\n"), status
    _, verdict, message = status.rstrip("\n").split(" ", 2)
    assert verdict == "FAIL"
    return message


def restic_steps(home: Path) -> list[str]:
    """Return the restic subcommands in the order they ran."""
    return [entry[0] for entry in calls(home)]


def test_complete_home_backup_prunes_and_reports_ok(drive: Machine) -> None:
    home, env = drive
    (home / "home-backup-output").write_text("snapshot e59a3ade saved\n")
    result = run_script("backup-drive", env)
    assert result.returncode == 0, result.stdout + result.stderr
    assert restic_steps(home) == ["backup", "backup", "snapshots", "snapshots", "check", "forget"]
    assert read_state(home, "status").endswith(" OK\n")


@pytest.mark.parametrize(
    ("errors", "named"),
    [
        pytest.param(UNREADABLE_FILE, "unreadable: /src/a file;", id="file"),
        pytest.param(UNREADABLE_DIR, "unreadable: /src/db;", id="folder"),
        pytest.param(
            UNREADABLE_FILE + UNREADABLE_DIR, "unreadable: /src/a file, /src/db;", id="multiple"
        ),
        pytest.param("error: disk went away\n", "unreadable: disk went away;", id="unknown-shape"),
        pytest.param("", "unreadable: not named by restic, see last-run.log;", id="none-named"),
    ],
)
def test_partial_home_backup_finishes_without_prune_and_fails(
    drive: Machine, errors: str, named: str
) -> None:
    home, env = drive
    (home / "home-backup-output").write_text(errors + SUMMARY)
    result = run_script("backup-drive", {**env, "HOME_BACKUP_EXIT": "3"})
    assert result.returncode == 1
    assert restic_steps(home) == ["backup", "backup", "snapshots", "snapshots", "check"]
    assert (home / "machine-backed-up").exists()
    message = read_failure(home)
    assert "exit 3" in message and named in message
    assert message in read_state(home, "last-run.log")
    # The health check shows only the first 75 characters of the message.
    assert "exit 3" in message[:75] and named[:16] in message[:75]


@pytest.mark.parametrize(
    ("setting", "named"),
    [
        ({"FAIL_PRODUCER": "1"}, "machine-state producer"),
        ({"FAIL_RESTIC": "snapshots"}, "cannot read home-state snapshots"),
        ({"STALE_TAG": "home-state"}, "newest home-state snapshot"),
        ({"STALE_TAG": "machine-state"}, "newest machine-state snapshot"),
        ({"FAIL_RESTIC": "check"}, "restic check"),
    ],
)
def test_later_failure_after_partial_backup_names_both(
    drive: Machine, setting: dict[str, str], named: str
) -> None:
    home, env = drive
    result = run_script("backup-drive", {**env, "HOME_BACKUP_EXIT": "3", **setting})
    assert result.returncode == 1
    assert "forget" not in restic_steps(home)
    message = read_failure(home)
    assert message.startswith(named)
    assert "exit 3" in message and "/src/a file" in message


def test_fatal_home_backup_stops_at_once_and_names_its_exit_code(drive: Machine) -> None:
    home, env = drive
    result = run_script("backup-drive", {**env, "HOME_BACKUP_EXIT": "1"})
    assert result.returncode == 1
    assert restic_steps(home) == ["backup"]
    assert "restic exit 1" in read_failure(home)


@pytest.mark.parametrize("restic_exit", ["0", "3"])
def test_log_failure_during_home_backup_stops_at_once(drive: Machine, restic_exit: str) -> None:
    home, env = drive
    # The first tee call writes "backup start"; the second carries the home backup.
    result = run_script(
        "backup-drive", {**env, "HOME_BACKUP_EXIT": restic_exit, "FAIL_TEE_AT": "2"}
    )
    assert result.returncode == 1
    assert restic_steps(home) == ["backup"]
    message = read_failure(home)
    assert f"restic exit {restic_exit}" in message and "tee exit 9" in message


def test_alert_is_still_sent_when_very_many_paths_are_unreadable(drive: Machine) -> None:
    home, env = drive
    paths = [f"/src/{'x' * 100}/{number}" for number in range(2000)]
    errors = "".join(f"error: open {path}: permission denied\n" for path in paths)
    (home / "home-backup-output").write_text(errors + SUMMARY)
    result = run_script("backup-drive", {**env, "HOME_BACKUP_EXIT": "3"})
    assert result.returncode == 1
    assert ", ".join(paths) in read_failure(home)
    assert "exit 3" in calls(home, "notify-send")[0][-1]


def test_real_restic_partial_backup_is_kept_checked_and_reported(
    drive: Machine, unreadable: tuple[Path, Path]
) -> None:
    assert os.geteuid() != 0, "root reads every file, so this proof needs a normal user"
    assert REAL_RESTIC and REAL_UV, "installed restic and uv are required for the real proof"
    home, env = drive
    (home / ".local/bin/restic").write_text(
        f'#!/bin/bash\necho "$1" >> "$HOME/real-calls"\nexec "{REAL_RESTIC}" "$@"\n'
    )
    (home / ".local/bin/uv").unlink()
    (home / ".local/bin/uv").symlink_to(REAL_UV)
    env.update(
        RESTIC_REPOSITORY=str(home.parent / "encrypted-repository"),
        RESTIC_PASSWORD="fixture-only-test-passphrase",
        RESTIC_CACHE_DIR=str(home.parent / "cache"),
    )
    subprocess.run([REAL_RESTIC, "init"], env=env, capture_output=True, check=True, timeout=30)
    result = run_script("backup-drive", env)
    assert result.returncode == 1, result.stdout + result.stderr
    steps = (home / "real-calls").read_text().split()
    assert steps == ["backup", "backup", "snapshots", "snapshots", "check"]
    message = read_failure(home)
    assert "exit 3" in message
    listed = message.split("unreadable: ")[1].split(";")[0].split(", ")
    assert sorted(listed) == sorted(str(path) for path in unreadable)


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v", "-p", "no:cacheprovider", *sys.argv[1:]]))
