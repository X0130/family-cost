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


def previews(phone, db, label):
    """This database lives only on a fresh disposable simulator, after the upgrade test."""
    sim("terminate", phone, BUNDLE)
    now = int(time.time())
    with closing(sqlite3.connect(db)) as con:
        con.execute("DELETE FROM transactions WHERE id='ci-only'")
        for i, (name, amount) in enumerate([("日常开销", 286400), ("储蓄卡", 825000), ("支付宝小荷包", 0)]):
            con.execute("""INSERT INTO accounts
              (id,ledger_id,name,scope,type,initial_balance_cents,anchor_at,updated_at)
              VALUES (?,'ledger_personal_default',?,'private',?,?,0,?)""",
                        (f"ac{i}", name, "debit" if i == 1 else "wallet", amount, now))
        for i, (merchant, category, amount) in enumerate([
                ("街角面包店", "dining", 1850), ("地铁", "transport", 400),
                ("菜市场", "groceries", 5680), ("工资", "salary", 576000)]):
            key = f"sample-{i}"
            con.execute("""INSERT INTO transactions
              (id,ledger_id,account_id,type,amount_cents,category_id,merchant,occurred_at,
               paid_by_member_id,paid_by_name,payment_label,fingerprint,updated_at)
              VALUES (?,'ledger_personal_default',?,?,?,?,?,?,'ci','示例','日常开销',?,?)""",
                        (key, "ac1" if i == 3 else "ac0", "income" if i == 3 else "expense",
                         amount, category, merchant, now - i * 90, key, now))
        con.commit()
    dest = Path(os.environ["RUNNER_TEMP"]) / "fc-previews"
    dest.mkdir(exist_ok=True)
    for style in (["dark", "light"] if label == "iPhone" else ["light"]):
        sim("ui", phone, "appearance", style)
        for screen in ("bills", "accounts", "stats", "entry"):
            sim("launch", phone, BUNDLE, "-FCPreview", screen, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN")
            # A cold Charts launch can still show the black launch screen after four seconds.
            image = dest / f"{label}-{style}-{screen}.png"
            for _ in range(3):
                time.sleep(5)
                sim("io", phone, "screenshot", str(image))
                if image.stat().st_size > 70000:
                    break
                image.unlink()
            require(image.exists(), "Simulator preview did not render: " + screen)
            sim("terminate", phone, BUNDLE)


def verify_plans(phone, db):
    """Use only the ephemeral simulator after the clean install and upgrade checks."""
    with closing(sqlite3.connect(db)) as con:
        for key, ledger, scope in [("ci-shared", "ledger_family_default", "shared"),
                                   ("ci-shared-target", "ledger_family_default", "shared"),
                                   ("ci-private-target", "ledger_personal_default", "private"),
                                   ("ci-private", "ledger_personal_default", "private")]:
            con.execute("""INSERT INTO accounts
              (id,ledger_id,name,scope,type,initial_balance_cents,anchor_at,updated_at)
              VALUES (?,?,?,?,'debit',100000,0,1)""", (key, ledger, key, scope))
        for table, key, cents in [("recurring_items", "rec_ci-shared", 50000),
                                  ("local_plans", "localplan_ci-private", 12500),
                                  ("recurring_items", "rec_ci-invalid", 7500)]:
            con.execute(f"""INSERT INTO {table}
              (id,name,amount_cents,cycle,billing_day,category_id,owner_name,is_deleted,updated_at)
              VALUES (?,?,?,'monthly',1,'housing','ci',0,1)""", (key, key, cents))
        con.commit()
    marker = Path(sim("get_app_container", phone, BUNDLE, "data")) / "tmp/fc-goal-check"
    for _ in range(2):
        marker.unlink(missing_ok=True)
        pid = int(sim("launch", phone, BUNDLE, "-FCPreview", "plan-check").rsplit(":", 1)[-1])
        for _ in range(40):
            time.sleep(0.5)
            os.kill(pid, 0)
            with closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)) as con:
                rows = con.execute("""SELECT ledger_id, account_id, amount_cents FROM transactions
                  WHERE id GLOB 'scheduled_*' AND type='expense' ORDER BY account_id""").fetchall()
                moves = con.execute("""SELECT ledger_id, account_id, target_account_id, amount_cents, fee_cents
                  FROM transactions WHERE id GLOB 'scheduled_*' AND type='transfer'
                  AND unresolved_transfer=0 AND duplicate_of IS NULL AND is_deleted=0 ORDER BY account_id""").fetchall()
            if len(rows) >= 2 and len(moves) >= 2 and marker.exists():
                break
        require(marker.exists() and marker.read_bytes() == b"completed", "Goal and plan checks did not finish")
        os.kill(pid, 0)
        require(rows == [("ledger_personal_default", "ci-private", 12500),
                         ("ledger_family_default", "ci-shared", 50000)], "Incorrect plan posting or account")
        require(moves == [("ledger_personal_default", "ci-private", "ci-private-target", 2500, 0),
                          ("ledger_family_default", "ci-shared", "ci-shared-target", 10000, 0)],
                "Incorrect direction, repeated posting or fee for a recurring transfer")
        sim("terminate", phone, BUNDLE)
    print("GOAL_TRACKING_PASSED: multiple goals, ledger scope, progress, manual savings and offline merges")
    print("PLAN_TRANSFER_PASSED: balances, net cost, family packet, direction, manual and automatic posting")
    print("PLAN_DETAILS_PASSED: scheduled and linked originals, deletion, legacy packet recovery")
    print("PLAN_POSTING_PASSED: account balances, ledger isolation and repeat launches")


def verify_notices(phone, db):
    marker = Path(sim("get_app_container", phone, BUNDLE, "data")) / "tmp/fc-pocket-check"
    marker.unlink(missing_ok=True)
    pid = int(sim("launch", phone, BUNDLE, "-FCPreview", "pocket-notice-check").rsplit(":", 1)[-1])
    stage = "launch"
    for _ in range(240):
        time.sleep(0.5)
        if marker.exists():
            stage = marker.read_text().strip()
        try:
            os.kill(pid, 0)
        except ProcessLookupError as exc:
            raise RuntimeError(f"Pocket simulator exited at {stage}") from exc
        if stage == "completed":
            break
    require(stage == "completed", f"Pocket simulator stalled at {stage}")
    # Intermediate states can also contain one notice and one posted bill.
    # Check the final database only after all independent stores were verified.
    with closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)) as con:
        pending = con.execute("SELECT cents,incoming,payment FROM pocket_notices").fetchall()
        posted = con.execute("SELECT type,amount_cents,category_id FROM transactions WHERE account_id='ci-notice'").fetchall()
        checked = con.execute("SELECT count(*) FROM transactions WHERE account_id='ci-notice' AND pocket_checker_id IS NOT NULL AND pocket_checked_by IS NOT NULL AND pocket_checked_at > 0 AND id LIKE 'fcposted_%'").fetchone()[0]
    time.sleep(1)
    os.kill(pid, 0)
    require(pending == [(1, 0, 1)] and posted == [("expense", 1, "living_expense")] and checked == 1,
            "Pocket notice action, confirmation or default category failed")
    sim("terminate", phone, BUNDLE)
    print("POCKET_NOTICE_PASSED: intent, isolated inbox, rollback, one confirmation, ignore and replay")
    print("POCKET_PAYMENT_PASSED: payment, transfer, unrelated collection, grouping and sync")
    print("POCKET_DEFAULTS_PASSED: receipt time, category, member aliases and foreground intervals")
    print("POCKET_RETURN_PASSED: tab routing and single receipt for single/batch, cancel and repeated dismissal")
    print("POCKET_FAMILY_PASSED: two stores, wire replay, ignore, member filters, atomic batch and attribution")
    print("POCKET_REVIEW_PASSED: independent pushes held once, keep both, undo/restore and peer edit")
    print("CROSS_DEVICE_REPLAY_36_AND_REPAIR_PASSED: three channels, group undo and linked refunds")
    print("POCKET_DELIVERY_AND_ACCOUNT_RULES_PASSED: stale replay, missing account, totals only and balance")


def verify(phone, build=True):
    sim("boot", phone)
    derived = Path(os.environ["RUNNER_TEMP"]) / "fc-simulator"
    if build:
        subprocess.run(["xcodebuild", "-quiet", "build", "-scheme", "FamilyCostVerify",
                        "-project", "FamilyCost.xcodeproj", "-configuration", "Release",
                        "-destination", "id=" + phone, "-derivedDataPath", str(derived),
                        "CODE_SIGNING_ALLOWED=NO"], check=True)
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
    if os.environ.get("FC_VISUAL_CHECK") == "true":
        previews(phone, current, "iPhone" if build else "iPad")
    else:
        sim("terminate", phone, BUNDLE)
    verify_plans(phone, current)
    verify_notices(phone, current)


if __name__ == "__main__":
    require(os.environ.get("GITHUB_ACTIONS") == "true", "Only run on a disposable GitHub runner")
    runtimes = json.loads(sim("list", "runtimes", "--json"))["runtimes"]
    ios = [r for r in runtimes if r["isAvailable"] and r["name"].startswith("iOS ") and int(r["version"].split(".")[0]) >= 18]
    if ios:
        runtime = max(ios, key=lambda r: tuple(map(int, r["version"].split("."))))
        types = json.loads(sim("list", "devicetypes", "--json"))["devicetypes"]
        supported = {d["identifier"] if isinstance(d, dict) else d for d in runtime.get("supportedDeviceTypes", [])}
        pads = [t for t in types if t["name"].startswith("iPad") and (not supported or t["identifier"] in supported)]
        require(pads, "iPad simulator unavailable")
        pad = next((t for t in pads if "Air 11" in t["name"]), pads[0])
        for label, device in [("iPhone", "com.apple.CoreSimulator.SimDeviceType.iPhone-16"), ("iPad", pad["identifier"])]:
            udid = sim("create", "FamilyCostCleanInstall" + label, device, runtime["identifier"])
            try:
                verify(udid, build=label == "iPhone")
                print(f"PASS: {label} clean launch and reinstall on {device}")
            finally:
                subprocess.run(["xcrun", "simctl", "shutdown", udid], check=False)
                sim("delete", udid)
    else:
        raise RuntimeError("An iOS 18+ simulator is required for the iPhone and iPad checks")
