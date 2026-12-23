#!/usr/bin/env python3

"""Application Health Checker - DEVOPS-013-A."""

import argparse
import math
import os
import socket
import ssl
import sys
import time
from dataclasses import dataclass
from http.client import HTTPException
from typing import Optional, Sequence, Union
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

DEFAULT_TIMEOUT = 5.0


@dataclass
class HealthCheckResult:
    status_code: Optional[int]
    elapsed_ms: float
    error: Optional[str]


def validate_timeout(value: Union[str, float]) -> float:
    """Return a finite, positive timeout in seconds."""

    message = "Timeout must be a finite number greater than zero."
    try:
        timeout = float(value)
    except ValueError:
        raise ValueError(message) from None

    if not math.isfinite(timeout) or timeout <= 0:
        raise ValueError(message)

    return timeout


class NoRedirectHandler(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl) -> None:
        # Returning None makes urllib report the redirect as an HTTPError.
        return None


def check_http_endpoint(url: str, timeout: float) -> HealthCheckResult:
    """Perform a GET and report its HTTP status or a sanitized failure."""

    timeout = validate_timeout(timeout)
    status_code = None
    error = None
    started = time.perf_counter()

    try:
        request = Request(url, method="GET")
        # The default HTTPS handler verifies certificates.
        opener = build_opener(NoRedirectHandler())
        with opener.open(request, timeout=timeout) as response:
            status_code = response.status
    except HTTPError as exc:
        status_code = exc.code
        exc.close()
    except OSError as exc:
        reason = exc.reason if isinstance(exc, URLError) else exc
        if isinstance(reason, TimeoutError):
            error = "Request timed out."
        elif isinstance(reason, socket.gaierror):
            error = "DNS resolution failed."
        elif isinstance(reason, ssl.SSLCertVerificationError):
            error = "TLS certificate verification failed."
        elif isinstance(reason, ssl.SSLError):
            error = "TLS connection failed."
        elif isinstance(reason, ConnectionRefusedError):
            error = "Connection refused."
        elif isinstance(reason, ConnectionResetError):
            error = "Connection reset."
        else:
            error = "Network request failed."
    except (HTTPException, ValueError):
        error = "Invalid HTTP response or endpoint."
    except OverflowError:
        error = "Timeout is outside the supported range."

    elapsed_ms = (time.perf_counter() - started) * 1000
    return HealthCheckResult(status_code, elapsed_ms, error)


def parse_arguments(
    argv: Optional[Sequence[str]] = None
) -> argparse.Namespace:
    """Read and validate endpoint and timeout configuration."""

    parser = argparse.ArgumentParser(
        description="Python Application Health Checker",
        epilog=(
            "Command-line arguments take precedence over HEALTH_URL and "
            f"HEALTH_TIMEOUT. The timeout defaults to {DEFAULT_TIMEOUT:g} seconds."
        )
    )

    parser.add_argument(
        "url",
        nargs="?",
        metavar="URL",
        help="Application health endpoint, or set HEALTH_URL."
    )
    parser.add_argument(
        "--timeout",
        metavar="SECONDS",
        default=None,
        help="Positive request timeout in seconds (default: HEALTH_TIMEOUT or 5)."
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
    try:
        parsed_url = urlsplit(args.url)
        if parsed_url.scheme not in ("http", "https") or not parsed_url.hostname:
            parser.error(
                "The health endpoint must be an HTTP or HTTPS URL with a host."
            )
        # Accessing port validates nonnumeric and out-of-range values.
        _ = parsed_url.port
    except ValueError:
        parser.error("The health endpoint must be a valid HTTP or HTTPS URL.")

    timeout = args.timeout
    if timeout is None:
        timeout = os.environ.get("HEALTH_TIMEOUT")
    if timeout is None:
        args.timeout = DEFAULT_TIMEOUT
    else:
        try:
            args.timeout = validate_timeout(timeout)
        except ValueError:
            parser.error("Timeout must be a finite number greater than zero.")

    return args


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_arguments(argv)

    print("[INFO] Health endpoint configuration loaded.")
    result = check_http_endpoint(args.url, args.timeout)

    if result.error is not None:
        print(
            f"[ERROR] {result.error} Elapsed: {result.elapsed_ms:.2f} ms",
            file=sys.stderr
        )
        return 1

    if result.status_code is not None:
        label = "[INFO]" if 200 <= result.status_code < 300 else "[FAIL]"
        print(
            f"{label} HTTP status: {result.status_code}; "
            f"elapsed: {result.elapsed_ms:.2f} ms"
        )
        return 0 if 200 <= result.status_code < 300 else 1

    print(
        f"[ERROR] No HTTP status received. Elapsed: {result.elapsed_ms:.2f} ms",
        file=sys.stderr
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
