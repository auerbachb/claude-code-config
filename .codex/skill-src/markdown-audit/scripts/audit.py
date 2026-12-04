#!/usr/bin/env python3
"""Run the canonical Markdown audit over pipes, including inside a read-only shell."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys


ENGINE = Path(__file__).resolve().with_name("mdaudit.py")


def send(writer, payload):
    with writer:
        try:
            writer.write(payload)
        except BrokenPipeError:
            pass  # The analyzer already rejected another input.


def analyze(command, *args, inputs=()):
    # The canonical CLI takes filenames. Use inherited pipes for its JSON inputs,
    # including payloads larger than a pipe buffer. No scratch directory is needed.
    argv = [sys.executable, "-I", "-B", str(ENGINE), command, *map(str, args)]
    fds = []
    with ThreadPoolExecutor() as workers, ExitStack() as stack:
        for flag, payload in inputs:
            reader, writer = os.pipe()
            stack.callback(os.close, reader)
            workers.submit(send, os.fdopen(writer, "wb"), payload)
            fds.append(reader)
            argv.extend([flag, "/dev/fd/%d" % reader])
        return subprocess.check_output(argv, pass_fds=fds)


def run(args):
    snapshot = analyze("inventory", *(["--target", args.target] if args.target else []))
    snap = json.loads(snapshot)
    source = [("--snapshot", snapshot)]
    before = analyze("fingerprint", inputs=source)
    if json.loads(before)["head"] != snap["head"]:
        raise ValueError("HEAD changed during inventory; restart the audit")
    options = []
    if args.from_level:
        options += ["--from", args.from_level]
    if args.stop_at:
        options += ["--stop-at", args.stop_at]
    low, high = map(int, analyze("levels", "--kind", snap["target_kind"], *options).split())
    token = hashlib.sha256(snapshot + before + bytes([low, high])).hexdigest()
    if args.command != "prepare" and args.expect != token:
        raise ValueError("audit inputs changed or the scope differs; restart the audit")

    if args.command == "read":
        if args.file not in snap["files"]:
            raise ValueError("file is outside the snapshot")
        engine = runpy.run_path(str(ENGINE))
        engine["EXPECT"].update({p: meta["sha256"] for p, meta in snap["files"].items()})
        lines = engine["read_lines"](snap["checkout"], args.file)
        end = len(lines) if args.end is None else args.end
        if not (not lines and args.start == 1 and args.end is None) and not 1 <= args.start <= end <= len(lines):
            raise ValueError("line range is outside the file")
        output = "".join("%d\t%s\n" % (n, lines[n - 1]) for n in range(args.start, end + 1)).encode()
    else:
        pairs = [analyze("pairs", "--level", level, inputs=source)
                 for level in (6, 7) if low <= level <= high]
        if args.command == "prepare":
            segments = json.loads(analyze("segment", inputs=source)) if low <= 5 else None
            output = json.dumps(dict(token=token, head=snap["head"], scope=snap["in_scope"],
                                     excluded=snap["excluded"], levels=[low, high], segments=segments,
                                     pairs=[json.loads(p) for p in pairs]), ensure_ascii=False).encode() + b"\n"
        else:
            judgments = json.load(sys.stdin)
            if not isinstance(judgments, dict):
                raise ValueError("expected a JSON object containing findings and coverage arrays")
            streams = list(source)
            for key in ("findings", "coverage"):
                rows = judgments[key]
                if not isinstance(rows, list):
                    raise ValueError(key + " must be a JSON array")
                data = "".join(json.dumps(row, allow_nan=False) + "\n" for row in rows)
                streams.append(("--" + key, data.encode()))
            streams.extend(("--pairs", p) for p in pairs)
            output = analyze("report", "--from", low, "--stop-at", high,
                             "--format", args.format, inputs=streams)
    analyze("verify-unchanged", inputs=source + [("--before", before)])
    sys.stdout.buffer.write(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("prepare", "read", "report"):
        cmd = sub.add_parser(name)
        cmd.add_argument("target", nargs="?")
        cmd.add_argument("--from", dest="from_level")
        cmd.add_argument("--stop-at")
        if name != "prepare":
            cmd.add_argument("--expect", required=True)
        if name == "read":
            cmd.add_argument("--file", required=True)
            cmd.add_argument("--start", type=int, default=1)
            cmd.add_argument("--end", type=int)
        if name == "report":
            cmd.add_argument("--format", choices=("md", "json"), default="md")
    os.environ["GIT_OPTIONAL_LOCKS"] = "0"
    try:
        run(parser.parse_args())
    except subprocess.CalledProcessError as exc:
        if exc.output:
            sys.stderr.buffer.write(exc.output)
        return exc.returncode
    except (OSError, ValueError, KeyError) as exc:
        print("markdown-audit: %s" % exc, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
