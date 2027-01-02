# Prints the id of the newest simulator. IOS=18 takes only iOS 18, PHONE="iPhone SE" takes only names that start so.
import json, os, re, subprocess, sys
d = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))["devices"]
want, phone, c = os.environ.get("IOS"), os.environ.get("PHONE") or "iPhone", []
for r, l in d.items():
    m = re.search(r"iOS-(\d+)-(\d+)", r)
    if m and (not want or m[1] == want):
        c += [((int(m[1]), int(m[2])), "Pro" in x["name"] and "Max" not in x["name"], x["name"], x["udid"]) for x in l if x["name"].startswith(phone)]
c.sort()
print(c[-1], file=sys.stderr)
print(c[-1][3])
