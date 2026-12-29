"""Run compiler reference cases in input order, including duplicate names."""

from concurrent.futures import ThreadPoolExecutor
import os


def job_limit(jobs):
    if jobs is None:
        return min(os.cpu_count() or 4, 16)
    if jobs < 1:
        raise SystemExit("--jobs must be positive")
    return jobs


def run_cases(items, check, jobs):
    workers = min(jobs, len(items))
    if workers <= 1:
        return [check(item) for item in items]
    with ThreadPoolExecutor(max_workers=workers) as pool:
        return list(pool.map(check, items))
