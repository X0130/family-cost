"""Exercise a fresh, disposable hosted simulator. Never open an existing device."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import time
from contextlib import closing
from testflight import BUNDLE, require


def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=240).strip()


def launch(phone):
    pid = sim("launch", phone, BUNDLE).rsplit(":", 1)[-1].strip()
    container = Path(sim("get_app_container", phone, BUNDLE, "data"))
    db = container / "Library/Application Support/FamilyCost/familycost.sqlite"
    for _ in range(50):
        time.sleep(0.5)
        if db.exists():
            try:
                with closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)) as con:
                    if con.execute("SELECT count(*) FROM ledgers").fetchone()[0] == 2:
                        time.sleep(2)
                        os.kill(int(pid), 0)
                        return db
            except sqlite3.OperationalError:
                pass
    raise RuntimeError("App did not initialize an isolated local database")


def verify(phone):
    derived = Path(os.environ["RUNNER_TEMP"]) / "fc-simulator"
    # Compile before boot so the simulator and compiler don't compete for RAM
    # on hosted Intel Macs. These build overrides never apply to the archive.
    print("Building the local simulator app", flush=True)
    subprocess.run(["xcodebuild", "-quiet", "build", "-scheme", "FamilyCostVerify",
                    "-project", "FamilyCost.xcodeproj", "-configuration", "Release",
                    "-destination", "id=" + phone, "-derivedDataPath", str(derived),
                    "CODE_SIGNING_ALLOWED=NO", "ONLY_ACTIVE_ARCH=YES", "COMPILER_INDEX_STORE_ENABLE=NO",
                    "SWIFT_COMPILATION_MODE=incremental", "SWIFT_OPTIMIZATION_LEVEL=-Onone",
                    "DEBUG_INFORMATION_FORMAT=dwarf"], check=True)
    print("Starting the clean simulator", flush=True)
    sim("boot", phone)
    sim("bootstatus", phone, "-b")
    app = derived / "Build/Products/Release-iphonesimulator/FamilyCost.app"
    sim("install", phone, str(app))
    db = launch(phone)
    sim("terminate", phone, BUNDLE)
    with closing(sqlite3.connect(db)) as con:
        ledgers = dict(con.execute("SELECT id,monthly_budget_cents FROM ledgers"))
        require(ledgers == {"ledger_family_default": 0, "ledger_personal_default": 0}, "Unexpected seed budget")
        for table in ("transactions", "accounts", "merchant_rules", "savings_goals", "recurring_items", "bill_events"):
            require(con.execute(f"SELECT count(*) FROM {table}").fetchone()[0] == 0, "Unexpected seed: " + table)
        print("PASS: two empty ledgers, no transactions, accounts, budgets, goals or recurring items")
        con.execute("""INSERT INTO transactions
          (id,ledger_id,type,amount_cents,category_id,merchant,occurred_at,paid_by_member_id,
           paid_by_name,payment_label,fingerprint,updated_at)
          VALUES ('ci-only','ledger_personal_default','expense',1250,'dining','Fixture',100,'ci','ci','test','ci',100)""")
        con.commit()
    sim("install", phone, str(app))
    current = launch(phone)
    with closing(sqlite3.connect(current.as_uri() + "?mode=ro", uri=True)) as con:
        require(con.execute("SELECT id,amount_cents FROM transactions").fetchall() == [("ci-only", 1250)],
                "Reinstall lost or duplicated data")
    print("PASS: installing over the same app preserved the test transaction")


if __name__ == "__main__":
    require(os.environ.get("GITHUB_ACTIONS") == "true", "Only run on a disposable GitHub runner")
    runtimes = json.loads(sim("list", "runtimes", "--json"))["runtimes"]
    ios = [r for r in runtimes if r["isAvailable"] and r["name"].startswith("iOS ") and int(r["version"].split(".")[0]) >= 18]
    if ios:
        runtime = max(ios, key=lambda r: tuple(map(int, r["version"].split("."))))
        udid = sim("create", "FamilyCostCleanInstall", "com.apple.CoreSimulator.SimDeviceType.iPhone-16", runtime["identifier"])
        try:
            verify(udid)
        finally:
            subprocess.run(["xcrun", "simctl", "shutdown", udid], check=False)
            sim("delete", udid)
    else:
        print("::warning::No iOS 18+ simulator runtime. Archive checked, launch test unavailable.")
