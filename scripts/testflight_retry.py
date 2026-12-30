"""Permit a fallback runner only for an unstarted, cancelled publish attempt."""
import json
import os
from urllib.request import Request, urlopen


def allowed(jobs, sha):
    publishes = [job for job in jobs if job.get("name") == "publish"]
    if len(publishes) != 1:
        return False
    job = publishes[0]
    return (job.get("head_sha") == sha and job.get("conclusion") == "cancelled"
            and type(job.get("runner_id")) is int and job["runner_id"] == 0
            and "runner_name" in job and job["runner_name"] in (None, "")
            and job.get("steps") == [])


def all_items(path, field):
    prefix = "https://api.github.com/repos/" + os.environ["GITHUB_REPOSITORY"] + "/actions/"
    req = Request(prefix + path, headers={"Authorization": "Bearer " + os.environ["GH_TOKEN"]})
    with urlopen(req, timeout=30) as response:
        data = json.load(response)
    if data["total_count"] != len(data[field]):
        raise SystemExit("Incomplete workflow history. Verify Apple receipts before uploading.")
    return data[field]


if __name__ == "__main__":
    env = os.environ
    current = int(env["GITHUB_RUN_ID"])
    if env["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        runs = all_items("workflows/deploy-testflight.yml/runs?head_sha=" + env["GITHUB_SHA"], "workflow_runs")
        for run in runs:
            if run["id"] == current:
                continue
            jobs = all_items(f'runs/{run["id"]}/jobs', "jobs")
            if not jobs or any(j["name"] in ("publish", "upload") and j["conclusion"] != "skipped" for j in jobs):
                raise SystemExit("Possible release for this commit. Verify Apple receipts first.")
    for attempt in range(1, int(env["GITHUB_RUN_ATTEMPT"])):
        jobs = all_items(f"runs/{current}/attempts/{attempt}/jobs", "jobs")
        if not allowed(jobs, env["GITHUB_SHA"]):
            raise SystemExit("Earlier job may have started. Check Apple receipts before a new release.")
    print("Release history checked.")
