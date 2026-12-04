import hashlib, json, os, plistlib, struct, subprocess, sys

ART = {
    "AppIcon.png": "9711c60b5f7b3c7578fac4fee524760d6b71678e01b7f7633a853d440bcc6c1f",
    "AppIcon-dark.png": "d90857b453c80e1decd4ade35dbbef83fb51f28df0ebded499140fb10862ceef",
    "AppIcon-tinted.png": "7af58f17397cc21ee7a91ba1201d8267038578f018d8181a885846d2e18fa864",
}
IDS = {"": "codes.vick.broker", "PlugIns/Service.appex": "codes.vick.broker.service", "PlugIns/Content.appex": "codes.vick.broker.content"}
APPEARANCES = {(None, "AppIcon.png"), ("UIAppearanceDark", "AppIcon-dark.png"), ("ISAppearanceTintable", "AppIcon-tinted.png")}


def info(app, bundle):
    with open(os.path.join(app, bundle, "Info.plist"), "rb") as f:
        return plistlib.load(f)


def name(app, root):
    names = {b: info(app, b).get("CFBundleDisplayName") for b in IDS}
    strings = [d for d, _, files in os.walk(app) if "InfoPlist.strings" in files or "InfoPlist.loctable" in files]
    return set(names.values()) == {"Assent"} and not strings


def ids(app, root):
    return {b: info(app, b).get("CFBundleIdentifier") for b in IDS} == IDS


def icon_name(app, root):
    return info(app, "").get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName") == "AppIcon"


def appearances(app, root):
    car = os.path.join(app, "Assets.car")
    if not os.path.isfile(car):
        return False
    raw = subprocess.run(["xcrun", "assetutil", "--info", car], capture_output=True, check=True).stdout
    found = {(e.get("Appearance"), e.get("RenditionName")) for e in json.loads(raw) if e.get("Name") == "AppIcon" and e.get("AssetType") == "Icon Image"}
    return found == APPEARANCES


def art(app, root):
    for file, want in ART.items():
        path = os.path.join(root, "App/Assets.xcassets/AppIcon.appiconset", file)
        if not os.path.isfile(path):
            return False
        with open(path, "rb") as f:
            data = f.read()
        width, height, _, color = struct.unpack(">IIBB", data[16:26])
        if hashlib.sha256(data).hexdigest() != want or (width, height) != (1024, 1024) or color in (4, 6) or b"tRNS" in data:
            return False
    return True


def main():
    app, root = sys.argv[1:3]
    checks = {"name": name, "ids": ids, "icon-name": icon_name, "appearances": appearances, "art": art}
    failed = [n for n, check in checks.items() if not check(app, root)]
    print("failed: " + " ".join(failed) if failed else "identity ok")
    return 1 if failed else 0


sys.exit(main())
