#!/usr/bin/env python3

"""Application Health Checker - DEVOPS-013-A."""

import argparse
import os
import sys
from typing import Optional, Sequence


def parse_arguments(
    argv: Optional[Sequence[str]] = None
) -> argparse.Namespace:
    """Read and validate endpoint configuration."""

    parser = argparse.ArgumentParser(
        description="Python Application Health Checker",
        epilog="Command-line arguments take precedence over HEALTH_URL."
    )

    parser.add_argument(
        "url",
        nargs="?",
        metavar="URL",
        help="Application health endpoint, or set HEALTH_URL."
    )

    args = parser.parse_args(argv)

    endpoint = (
        args.url
        if args.url is not None
        else os.environ.get("HEALTH_URL", "")
    )

    if not endpoint.strip():
        parser.error(
            "A health endpoint is required. "
            "Supply URL or set HEALTH_URL."
        )

    args.url = endpoint.strip()

    return args


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_arguments(argv)

    print("[INFO] Health endpoint configuration loaded.")
    print("[INFO] HTTP health checks are not yet implemented.")

    return 0


if __name__ == "__main__":
    sys.exit(main())
