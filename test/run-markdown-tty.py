#!/usr/bin/env python3
"""Run Markdown review PTY integration tests or paired latency benchmarks."""

import argparse
import errno
import fcntl
import os
from pathlib import Path
import pty
import select
import shlex
import struct
import subprocess
import tempfile
import termios
import time


def run(mode, rows, cols):
    repo_root = Path(__file__).resolve().parent.parent
    emacs = shlex.split(os.environ.get("EMACS", "emacs"))
    straight_build = Path(
        os.environ.get("STRAIGHT_BUILD", str(Path.home() / ".emacs.d/straight/build"))
    )
    diff_review_dir = Path(
        os.environ.get("DIFF_REVIEW_DIR", str(Path.home() / "checkout/diff-review"))
    )
    fn_name = (
        "treemacs-magit-markdown-tty-bench-run"
        if mode == "bench"
        else "treemacs-magit-markdown-tty-test-run"
    )
    with tempfile.TemporaryDirectory(prefix="treeview-md-tty-") as tmp:
        result_path = Path(tmp) / "result"
        env = dict(
            os.environ,
            TERM="xterm-256color",
            GIT_CONFIG_COUNT="1",
            GIT_CONFIG_KEY_0="core.fsmonitor",
            GIT_CONFIG_VALUE_0="false",
            TREEVIEW_MARKDOWN_TTY_RESULT=str(result_path),
            TREEVIEW_REPO_ROOT=str(repo_root),
        )
        master, slave = pty.openpty()
        try:
            command = emacs + [
                "-nw",
                "-t",
                os.ttyname(slave),
                "-Q",
                "--eval",
                (
                    f'(let ((default-directory "{straight_build}/")) '
                    "(normal-top-level-add-subdirs-to-load-path))"
                ),
                "-L",
                str(diff_review_dir),
                "-L",
                str(repo_root),
                "-L",
                str(repo_root / "test"),
                "-l",
                "treemacs-magit-markdown-tty-test",
                "-f",
                fn_name,
            ]
            fcntl.ioctl(
                slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0)
            )
            with subprocess.Popen(
                command, stdin=slave, stdout=slave, stderr=slave, env=env
            ) as proc:
                os.close(slave)
                slave = None
                deadline = time.monotonic() + (180 if mode == "bench" else 120)
                transcript = bytearray()
                try:
                    while proc.poll() is None:
                        remaining = deadline - time.monotonic()
                        if remaining <= 0:
                            raise TimeoutError("Emacs timed out in PTY")
                        if select.select([master], [], [], min(remaining, 0.2))[0]:
                            try:
                                transcript.extend(os.read(master, 65536))
                            except OSError as err:
                                if err.errno != errno.EIO:
                                    raise
                                break
                            del transcript[:-8192]
                    status = proc.wait(timeout=max(0.1, deadline - time.monotonic()))
                finally:
                    if proc.poll() is None:
                        proc.kill()
                        proc.wait()
        finally:
            os.close(master)
            if slave is not None:
                os.close(slave)
        if not result_path.exists():
            raise RuntimeError(
                f"No result written (exit={status}):\n"
                f"{transcript.decode(errors='replace')}"
            )
        print(result_path.read_text(), end="")
        return status


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--bench", action="store_true", help="Run paired latency benchmarks"
    )
    parser.add_argument("--rows", type=int, default=40)
    parser.add_argument("--cols", type=int, default=140)
    args = parser.parse_args()
    raise SystemExit(run("bench" if args.bench else "test", args.rows, args.cols))


if __name__ == "__main__":
    main()
