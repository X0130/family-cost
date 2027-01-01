"""Prepare and check FamilyCost TestFlight archives in a disposable macOS checkout."""
import datetime as dt
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import uuid

BUNDLE = "com.x0130.familycost"
WIDGET = BUNDLE + ".widgets"
GROUP = "group." + WIDGET
TRIAL_ID = "com.familycost.i4trial"
TRIAL_GROUP = "group.com.familycost.i4trial.widgets"
APP_GROUPS = "com.apple.security.application-groups"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def profile(data, identities):
    ent = data["Entitlements"]
    team, = data["TeamIdentifier"]
    prefix, = data["ApplicationIdentifierPrefix"]
    identifier = ent["application-identifier"]
    require(re.fullmatch(r"[A-Z0-9]{10}", team) and identifier.startswith(prefix + "."), "Unexpected Apple team or app prefix")
    require(ent.get("com.apple.developer.team-identifier") == team, "Team mismatch")
    bundle = identifier[len(prefix)+1:]
    require(re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle), "Explicit app ID required")
    require("iOS" in data["Platform"] and not ent.get("get-task-allow") and ent.get("beta-reports-active")
            and not data.get("ProvisionedDevices") and not data.get("ProvisionsAllDevices"), "Use App Store Connect distribution profiles")
    require(data["ExpirationDate"] > dt.datetime.now(dt.timezone.utc).replace(tzinfo=None), "Expired profile")
    require(any(hashlib.sha1(cert).hexdigest().upper() in identities for cert in data["DeveloperCertificates"]),
            "Distribution identity does not match provisioning profile")
    # Preserve Apple's exact UUID spelling for the installed filename.
    value = data["UUID"]
    require(str(uuid.UUID(value)) == value.lower(), "Expected canonical profile UUID")
    return team, bundle, value, set(ent.get(APP_GROUPS, []))


def settings(app, widget, identities):
    team, bundle, app_uuid, groups = profile(app, identities)
    other_team, extension, widget_uuid, shared = profile(widget, identities)
    require(team == other_team and extension == bundle + ".widgets" and app_uuid.lower() != widget_uuid.lower(),
            "Use matching FamilyCost and FamilyCost.widgets profiles from the same team")
    common = groups & shared
    require(len(common) == 1, "Select exactly one common App Group for app and widget")
    group, = common
    require(re.fullmatch(r"group\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", group)
            and group != "group.com.familycost.i4trial", "Use a dedicated widget App Group")
    require((bundle, extension, group) == (BUNDLE, WIDGET, GROUP),
            "Only the new FamilyCost TestFlight identifiers are accepted")
    names = {bundle: app["Name"], extension: widget["Name"]}
    require(len(set(names.values())) == 2 and
            all(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._-]{0,127}", name) for name in names.values()),
            "Use two distinct, plain profile names")
    return team, names, group


def unique(text, old, new):
    require(text.count(old) == 1, "Unexpected project layout: " + old)
    return text.replace(old, new)


def configure(root, team=None, profiles=None, group=GROUP):
    spec = root / "project.yml"
    raw = spec.read_text(encoding="utf-8")
    for suffix, bundle in [("", BUNDLE), (".widgets", WIDGET)]:
        options = f'        PRODUCT_BUNDLE_IDENTIFIER: "{bundle}"\n'
        if team:
            options += (f'        DEVELOPMENT_TEAM: "{team}"\n'
                        '        CODE_SIGN_STYLE: Manual\n'
                        '        CODE_SIGN_IDENTITY: "Apple Distribution"\n'
                        f'        PROVISIONING_PROFILE_SPECIFIER: "{profiles[bundle]}"\n')
        if not suffix:
            options += '        SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) FAMILY_TESTFLIGHT"\n'
        raw = unique(raw, "        PRODUCT_BUNDLE_IDENTIFIER: " + TRIAL_ID + suffix + "\n", options)
    raw = unique(raw, '$(inherited) FAMILY_WIDGET"', '$(inherited) FAMILY_WIDGET FAMILY_TESTFLIGHT"')
    spec.write_text(raw, encoding="utf-8")
    info = root / "Sources/Resources/Info.plist"
    values = plistlib.loads(info.read_bytes())
    values["CFBundleURLTypes"] = [{"CFBundleURLSchemes": ["familycost-tf"]}]
    values["NSBonjourServices"] = ["_famcost-tf._tcp", "_famcost-tf._udp"]
    values.pop("CKSharingSupported", None)
    values["UIBackgroundModes"] = ["fetch"]  # Local due plans, no push entitlement
    info.write_bytes(plistlib.dumps(values))
    for name in ["Widgets/Widgets.entitlements", "Sources/Intents/WidgetEntry.swift"]:
        path = root / name
        path.write_text(unique(path.read_text(encoding="utf-8"), TRIAL_GROUP, group), encoding="utf-8")


def install_profiles(directory, destinations, profiles):
    for index, destination in enumerate(destinations):
        destination.mkdir(parents=True, exist_ok=True)
        with (directory / f"installed-{index}").open("w") as log:
            for role, data in profiles.items():
                identifier = data["UUID"]
                path = destination / (identifier + ".mobileprovision")
                with path.open("xb") as output:
                    print(identifier, file=log, flush=True)
                    output.write((directory / (role + ".mobileprovision")).read_bytes())


def sign(directory, destinations):
    require(os.environ.get("GITHUB_ACTIONS") == "true", "Use a disposable CI checkout")
    identities = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning",
                                         str(directory / "signing.keychain-db")], text=True)
    roles = ["app", "widget"]
    app, widget = [plistlib.loads((directory / (name + ".plist")).read_bytes()) for name in roles]
    team, profiles, group = settings(app, widget, identities)
    configure(Path.cwd(), team, profiles, group)
    # Xcode resolves PROVISIONING_PROFILE_SPECIFIER by name. Only filenames
    # use the UUID. Keep app and extension mapped independently at export.
    install_profiles(directory, destinations, {"app": app, "widget": widget})
    options = dict(method="app-store-connect", destination="upload", signingStyle="manual",
                   teamID=team, signingCertificate="Apple Distribution", provisioningProfiles=profiles,
                   manageAppVersionAndBuildNumber=False, uploadSymbols=True)
    (directory / "ExportOptions.plist").write_bytes(plistlib.dumps(options))


def verify(directory, build, mode):
    app = directory / "FamilyCost.xcarchive/Products/Applications/FamilyCost.app"
    widget = app / "PlugIns/FamilyWidgets.appex"
    main, ext = [plistlib.loads((item / "Info.plist").read_bytes()) for item in [app, widget]]
    require(all(set(t.get("UIDeviceFamily", [])) == {1, 2} for t in [main, ext]), "Universal app and widget required")
    expected = {"UIInterfaceOrientation" + suffix for suffix in ["Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight"]}
    require(set(main.get("UISupportedInterfaceOrientations~ipad", [])) == expected, "iPad orientations missing")
    bundle = main["CFBundleIdentifier"]
    require(ext["CFBundleIdentifier"] == bundle + ".widgets", "Mismatched widget ID")
    require(main["CFBundleVersion"] == ext["CFBundleVersion"] == build, "Build numbers differ")
    require(main["CFBundleShortVersionString"] == ext["CFBundleShortVersionString"], "Versions differ")
    require(ext["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension", "Widget missing")
    require(bundle == BUNDLE and ext["CFBundleIdentifier"] == WIDGET, "Not the dedicated TestFlight app")
    require(main["CFBundleURLTypes"][0]["CFBundleURLSchemes"] == ["familycost-tf"], "Wrong widget destination")
    require(main["NSBonjourServices"] == ["_famcost-tf._tcp", "_famcost-tf._udp"], "Trial LAN discovery is prohibited")
    require(not any(f.suffix.lower() in {".sqlite",".db",".p8",".p12",".key",".csv",".sqlite3",".bak"} for f in app.rglob("*")),
            "Unexpected data or credentials in archive")
    for target, plist in [(app, main), (widget, ext)]:
        data = (target / plist["CFBundleExecutable"]).read_bytes()
        require(GROUP.encode() in data and TRIAL_GROUP.encode() not in data, "Wrong widget storage")
        require(b"acc_shared_pot" not in data and b"acc_shared_kin" not in data, "Trial starter data found")
    if mode == "sign":
        options = plistlib.loads((directory / "ExportOptions.plist").read_bytes())
        group, = plistlib.loads(Path("Widgets/Widgets.entitlements").read_bytes())[APP_GROUPS]
        for target, item in [(app, main), (widget, ext)]:
            require(item["CFBundleIdentifier"] in options["provisioningProfiles"], "Unexpected bundle ID")
            subprocess.run(["codesign", "--verify", "--strict", str(target)], check=True)
            ent = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", ":-", str(target)]))
            require(group in ent[APP_GROUPS] and not ent.get("get-task-allow"), "Invalid distribution entitlements")
            require(ent["com.apple.developer.team-identifier"] == options["teamID"], "Signed by wrong team")
    else:
        require(mode == "check", "Unexpected unsigned archive")
    print("FamilyCost", main["CFBundleShortVersionString"], build, mode, "app and widget verified")


if __name__ == "__main__":
    if sys.argv[1] == "check":
        require(os.environ.get("GITHUB_ACTIONS") == "true", "Use a disposable CI checkout")
        configure(Path.cwd())
    elif sys.argv[1] == "sign":
        sign(Path(sys.argv[2]), [Path(arg) for arg in sys.argv[3:]])
    elif sys.argv[1] == "verify":
        verify(Path(sys.argv[2]), sys.argv[3], sys.argv[4])
    else:
        raise SystemExit(2)
