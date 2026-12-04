import json, os, subprocess, sys, time, urllib.request
SIM, BASE, WORK = sys.argv[1:4]
PATH = os.path.join(WORK, "push.json")
while True:
    try:
        raw = urllib.request.urlopen(BASE + "/__takepush", timeout=3).read().decode()
    except Exception:
        raw = ""
    if raw:
        rid, fp = raw.split(" ", 1)
        cmd = "git fetch --all" if rid != "53" else "git push origin " + " ".join(f"refs/heads/branch-{n}" for n in range(60)) + " LAST"
        card = dict(id=0 if rid == "raw" else int(rid), fingerprint=fp, kind="command", root=False, command=cmd, creds=["GH_TOKEN"], profile="", aws="", context="", details="", cwd="/home/norm/app", sessionCheck="norm-agent: verified", reason="refresh refs", sessionName="work", claims="", pane="w1:p1", quickOff="", tail="\n".join(f"output line {n}" for n in range(1, 41)))
        payload = json.loads(fp) if rid == "raw" else {"aps": {"alert": {"title": f"Approval #{rid}", "body": "git fetch --all"}, "category": "BROKER_QUICK", "sound": "default"}, "t": "approval", "id": int(rid), "fingerprint": fp, "card": json.dumps(card)}
        with open(PATH, "w") as f:
            json.dump(payload, f)
        r = subprocess.run(["xcrun", "simctl", "push", SIM, "codes.vick.broker", PATH], capture_output=True, text=True)
        print(rid, r.returncode, r.stdout.strip(), r.stderr.strip(), flush=True)
    time.sleep(0.5)
