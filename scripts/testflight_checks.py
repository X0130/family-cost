"""Offline checks with fake profile metadata, no signing material or network."""
import datetime as dt
import hashlib
from pathlib import Path
import plistlib
import re
import shutil
import tempfile
import unittest
import uuid

import testflight as tf
from testflight_retry import allowed


def fixture(suffix=""):
    team = "ABCDE12345"
    return {
        "Name": "FamilyCost Widgets App Store" if suffix else "FamilyCost App Store",
        "TeamIdentifier": [team], "ApplicationIdentifierPrefix": [team],
        "Platform": ["iOS"], "UUID": str(uuid.uuid4()),
        "ExpirationDate": dt.datetime(2090, 1, 1), "DeveloperCertificates": [b"fixture"],
        "Entitlements": {"com.apple.developer.team-identifier": team,
                         "application-identifier": team + ".com.x0130.familycost" + suffix,
                         "beta-reports-active": True, "get-task-allow": False,
                         tf.APP_GROUPS: ["group.com.x0130.familycost.widgets"]},
    }


class Checks(unittest.TestCase):
    identity = hashlib.sha1(b"fixture").hexdigest().upper()

    def test_retry_only_for_unassigned_cancelled_job(self):
        job = dict(name="publish", head_sha="abc", conclusion="cancelled", steps=[], runner_id=0, runner_name=None)
        self.assertTrue(allowed([job], "abc"))
        self.assertFalse(allowed([job], "other"))
        self.assertFalse(allowed([], "abc"))
        for field in job:
            self.assertFalse(allowed([{k:v for k,v in job.items() if k != field}], "abc"))
        for changes in [dict(conclusion="success"), dict(conclusion="failure"), dict(runner_id=1),
                        dict(runner_name="Mac"), dict(steps=[dict(name="upload")])]:
            self.assertFalse(allowed([{**job, **changes}], "abc"))

    def test_shortcut_metadata(self):
        # App Store Connect 90626: check Siri-facing copy, not payment data.
        root = Path(__file__).resolve().parents[1] / "FamilyCost" / "Sources" / "Intents"
        pattern = r'(?:static\s+(?:let|var)\s+title(?:\s*:\s*LocalizedStringResource)?\s*=|IntentDescription\s*\()\s*"([^"]*)"'
        values = [value for path in root.glob("*.swift")
                  for value in re.findall(pattern, path.read_text(encoding="utf-8"))]
        self.assertIn("交易自动记账", values)
        self.assertTrue(any("「交易」" in value for value in values))
        for value in values:
            self.assertNotIn("apple", value.casefold())

    def test_accounting_shortcuts(self):
        root = Path(__file__).resolve().parents[1] / "FamilyCost" / "Sources"
        view = (root / "Views/AutomationGuideView.swift").read_text(encoding="utf-8")
        # A mislabeled import can give an automation the wrong trigger or input.
        links = re.findall(r'case \.(\w+):\s*return URL\(string:\s*"https://www\.icloud\.com/shortcuts/([a-f0-9]{32})"\)', view)
        self.assertCountEqual(links, [
            ("pocket", "63e5337d3ff848b7bd8f7bdb5a300a53"),
            ("capture", "fef50896612a4ee59924d56ee68308e7"),
            ("sms", "dafa730d02364f07b7713c3e8a9359c5"),
        ])
        self.assertNotIn("shortcuts://run-shortcut", view)
        intents = (root / "Intents/ScreenshotAccountingIntents.swift").read_text(encoding="utf-8")
        for name in ("RecordScreenshotIntent", "RecordBankSMSIntent", "CollectPocketNoticeIntent"):
            block = intents.split(f"struct {name}: AppIntent", 1)[1].split("\n}", 1)[0]
            self.assertRegex(block, r"openAppWhenRun\s*(?::\s*Bool)?\s*=\s*false")
            self.assertNotIn("ShowsSnippetView", block)
            if name == "RecordScreenshotIntent":
                self.assertIn("var screenshot: IntentFile", block)
                self.assertIn("[.image, .plainText]", block)

    def test_generation(self):
        team, profiles, group = tf.settings(fixture(), fixture(".widgets"), self.identity)
        self.assertEqual(profiles, {tf.BUNDLE: "FamilyCost App Store", tf.WIDGET: "FamilyCost Widgets App Store"})
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ["project.yml", "Sources/Resources/Info.plist", "Widgets/Widgets.entitlements", "Sources/Intents/WidgetEntry.swift"]:
                (root / name).parent.mkdir(exist_ok=True, parents=True)
                shutil.copyfile(Path(__file__).resolve().parents[1] / "FamilyCost" / name, root / name)
            tf.configure(root, team, profiles, group)
            project = (root / "project.yml").read_text(encoding="utf-8")
            self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.familycost.app\n", project)
            self.assertEqual(project.count("FAMILY_TESTFLIGHT"), 2)
            self.assertNotIn(tf.TRIAL_ID, project)
            info = plistlib.loads((root / "Sources/Resources/Info.plist").read_bytes())
            self.assertEqual(info["CFBundleURLTypes"][0]["CFBundleURLSchemes"], ["familycost-tf"])
            self.assertNotIn("_famcost-sync._tcp", info["NSBonjourServices"])
            self.assertEqual(info["UIBackgroundModes"], ["fetch"])
            self.assertEqual(info["BGTaskSchedulerPermittedIdentifiers"], ["com.x0130.familycost.plan-refresh"])
            for bundle, profile in profiles.items():
                self.assertIn(f'PRODUCT_BUNDLE_IDENTIFIER: "{bundle}"', project)
                self.assertIn(f'PROVISIONING_PROFILE_SPECIFIER: "{profile}"', project)
            self.assertEqual(plistlib.loads((root / "Widgets/Widgets.entitlements").read_bytes())[tf.APP_GROUPS], [group])
            self.assertIn(group, (root / "Sources/Intents/WidgetEntry.swift").read_text(encoding="utf-8"))

    def test_install_preserves_uuid_spelling(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            files = {"app": fixture(), "widget": fixture(".widgets")}
            files["widget"]["UUID"] = files["widget"]["UUID"].upper()
            tf.settings(files["app"], files["widget"], self.identity)
            destinations = [root / "Xcode" / "Provisioning Profiles", root / "MobileDevice" / "Provisioning Profiles"]
            for role in files:
                (root / (role + ".mobileprovision")).write_bytes(role.encode())
            tf.install_profiles(root, destinations, files)
            for index, dest in enumerate(destinations):
                self.assertEqual((root / f"installed-{index}").read_text().splitlines(),
                                 [data["UUID"] for data in files.values()])
                for role, data in files.items():
                    self.assertEqual((dest / (data["UUID"] + ".mobileprovision")).read_bytes(), role.encode())

    def test_mismatches(self):
        for change in [{"ExpirationDate": dt.datetime(2000, 1, 1)}, {"ProvisionedDevices": ["device"]},
                       {"TeamIdentifier": ["ZZZZZ12345"]}, {"DeveloperCertificates": [b"other"]},
                       {"Name": "FamilyCost App Store"}, {"Name": 'unsafe"'}]:
            item = fixture(".widgets")
            item.update(change)
            with self.assertRaises(ValueError):
                tf.settings(fixture(), item, self.identity)
        for ent in [{tf.APP_GROUPS: []}, {"get-task-allow": True}, {"beta-reports-active": False},
                    {"application-identifier": "ABCDE12345.com.x0130.familycost"}]:
            item = fixture(".widgets")
            item["Entitlements"].update(ent)
            with self.assertRaises(ValueError):
                tf.settings(fixture(), item, self.identity)


if __name__ == "__main__":
    unittest.main()
