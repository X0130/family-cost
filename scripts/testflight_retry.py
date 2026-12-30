"""Permit a fallback runner only for an unstarted, cancelled publish attempt."""
import json
import os
from urllib.request import Request, urlopen


def allowed(jobs, sha):
    publishes = [job for job in jobs if job["name"] == "publish"]
    return (len(publishes) == 1 and publishes[0]["head_sha"] == sha
            and publishes[0]["conclusion"] == "cancelled"
            and not publishes[0].get("runner_id") and not publishes[0].get("runner_name")
            and not publishes[0].get("steps"))


if __name__ == "__main__":
    env = os.environ
    base = f'https://api.github.com/repos/{env["GITHUB_REPOSITORY"]}/actions/runs/{env["GITHUB_RUN_ID"]}'
    for attempt in range(1, int(env["GITHUB_RUN_ATTEMPT"])):
        req = Request(f"{base}/attempts/{attempt}/jobs",
                      headers={"Authorization": "Bearer " + env["GH_TOKEN"]})
        with urlopen(req, timeout=30) as response:
            data = json.load(response)
        if data["total_count"] != len(data["jobs"]) or not allowed(data["jobs"], env["GITHUB_SHA"]):
            raise SystemExit("Earlier job may have started. Check Apple receipts before a new release.")
    print("Earlier publish jobs were cancelled before assignment. Same commit, alternate Mac.")
