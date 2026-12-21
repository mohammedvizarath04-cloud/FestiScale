"""Bounded live load test using only the Python standard library."""
import argparse
import concurrent.futures
import json
import re
import statistics
import time
import urllib.error
import urllib.request
from urllib.parse import urlparse


def send(base, run, index):
    start = time.perf_counter()
    body = json.dumps({"name": f"Load Test {index+1}", "email": f"load-{run}-{index}@example.com",
                       "ticket_type": ["General", "VIP", "VVIP"][index % 3], "quantity": 1}).encode()
    req = urllib.request.Request(base + "/book", data=body, headers={"Content-Type": "application/json"}, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=18) as res:
            payload = json.load(res)
            code = res.status if payload.get("booking_id") else "invalid response"
    except urllib.error.HTTPError as err:
        code = err.code
    except (OSError, ValueError) as err:
        code = type(err).__name__
    return code, (time.perf_counter() - start) * 1000


def main():
    parser = argparse.ArgumentParser(description="FestiScale real booking requests; use your own API only.")
    parser.add_argument("--api", required=True, help="Terraform api_url output")
    parser.add_argument("--requests", type=int, default=100, choices=range(1, 101), metavar="1..100")
    parser.add_argument("--workers", type=int, default=5, choices=range(1, 11), metavar="1..10")
    parser.add_argument("--rate", type=float, default=12, help="Maximum submission rate (1–15 requests/sec)")
    parser.add_argument("--yes", action="store_true", help="Confirm real AWS requests using dummy data")
    args = parser.parse_args()
    url = urlparse(args.api)
    if url.scheme != "https" or not re.fullmatch(r"[a-z0-9-]+\.execute-api\.[a-z0-9-]+\.amazonaws\.com", url.netloc) or url.path not in ("", "/") or url.query or url.fragment:
        parser.error("Use the HTTPS API Gateway base URL from your Terraform output.")
    if not 1 <= args.rate <= 15:
        parser.error("Rate must be 1–15 requests/sec.")
    if not args.yes and input(f"Send {args.requests} real AWS requests? [y/N] ").lower() != "y":
        return
    run = int(time.time() * 1000)
    started = time.perf_counter()
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
        pending = set()
        for i in range(args.requests):
            if len(pending) >= args.workers:
                done, pending = concurrent.futures.wait(pending, return_when=concurrent.futures.FIRST_COMPLETED)
                results.extend(f.result() for f in done)
            pending.add(pool.submit(send, args.api.rstrip("/"), run, i))
            if i != args.requests - 1:
                time.sleep(1 / args.rate)
        for future in concurrent.futures.as_completed(pending):
            results.append(future.result())
    duration = time.perf_counter() - started
    success = sum(code == 202 for code, _ in results)
    throttled = sum(code == 429 for code, _ in results)
    times = sorted(ms for _, ms in results)
    p95 = times[max(0, (95 * len(times) + 99) // 100 - 1)]
    print(f"Attempts: {len(results)} | Queued (202): {success} | Failed/unknown: {len(results)-success} | Throttled: {throttled}")
    print(f"Duration: {duration:.2f}s | Observed attempts/s: {len(results)/duration:.2f} | Mean latency: {statistics.mean(times):.1f}ms | P95: {p95:.1f}ms")
    print("HTTP 202 indicates queue acceptance, not DynamoDB confirmation. Check CloudWatch and the admin ledger.")
    if success != len(results):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
