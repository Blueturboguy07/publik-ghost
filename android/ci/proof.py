"""Emulator proof for publik ghost on Android. Drives the app with adb and reads the location from the system."""
import json, math, os, re, subprocess, sys, time, urllib.request

APK, OUT = sys.argv[1], sys.argv[2]
PKG = "com.publikhq.ghost"
os.makedirs(OUT, exist_ok=True)
checks, notes = [], []
T0 = time.time()

def log(*a):
    line = "[%6.1f] " % (time.time() - T0) + " ".join(str(x) for x in a)
    print(line, flush=True)
    notes.append(line)

def adb(*args, timeout=60, binary=False):
    try:
        r = subprocess.run(["adb", *args], capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return b"" if binary else ""
    return r.stdout if binary else (r.stdout + r.stderr).decode("utf-8", "replace")

def sh(cmd, **k):
    return adb("shell", cmd, **k)

def check(name, ok, detail=""):
    checks.append({"name": name, "pass": bool(ok), "detail": str(detail)})
    log("PASS" if ok else "FAIL", name, detail)

def shot(name):
    data = adb("exec-out", "screencap", "-p", binary=True)
    with open(os.path.join(OUT, name + ".png"), "wb") as f:
        f.write(data)
    log("screenshot", name, len(data))

NODE = re.compile(r'<node[^>]*?text="([^"]*)"[^>]*?class="([^"]*)"[^>]*?content-desc="([^"]*)"[^>]*?bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"')

def dump(tries=4):
    for _ in range(tries):
        xml = adb("exec-out", "uiautomator", "dump", "/dev/tty", timeout=30)
        if "<hierarchy" in xml:
            return [(m.group(1), m.group(2), m.group(3), tuple(int(m.group(i)) for i in range(4, 8))) for m in NODE.finditer(xml)]
        time.sleep(0.7)
    return []

def texts():
    return [n[0] or n[2] for n in dump() if n[0] or n[2]]

def find(label, nodes=None, contains=False, skip_class=None):
    for text, cls, desc, b in (nodes if nodes is not None else dump()):
        if skip_class and skip_class in cls:
            continue
        for value in (text, desc):
            if value.lower() == label.lower() or (contains and label.lower() in value.lower()):
                return ((b[0] + b[2]) // 2, (b[1] + b[3]) // 2)
    return None

def ocr_find(label):
    """Finds text on the screen by text recognition. For Settings pages, which uiautomator cannot read."""
    path = os.path.join(OUT, "ocr.png")
    open(path, "wb").write(adb("exec-out", "screencap", "-p", binary=True))
    try:
        tsv = subprocess.run(["tesseract", path, "stdout", "--psm", "11", "tsv"], capture_output=True, timeout=60).stdout.decode("utf-8", "replace")
    except Exception as e:
        log("ocr failed", repr(e)); return None
    lines = {}
    for row in tsv.splitlines()[1:]:
        c = row.split("\t")
        if len(c) >= 12 and c[11].strip():
            lines.setdefault((c[2], c[3], c[4]), []).append((c[11].strip(), int(c[6]), int(c[7]), int(c[8]), int(c[9])))
    want = label.lower().split()
    for words in lines.values():
        low = [w[0].lower().strip(".,:;") for w in words]
        for i in range(len(low) - len(want) + 1):
            if low[i:i + len(want)] == want:
                part = words[i:i + len(want)]
                x0 = min(w[1] for w in part); x1 = max(w[1] + w[3] for w in part)
                y0 = min(w[2] for w in part); y1 = max(w[2] + w[4] for w in part)
                return ((x0 + x1) // 2, (y0 + y1) // 2)
    return None

known = {}

def tap(label, contains=False, tries=3, skip_class=None):
    for _ in range(tries):
        at = find(label, contains=contains, skip_class=skip_class)
        if at:
            known[label] = at
            sh("input tap %d %d" % at)
            log("tap", label, at)
            return True
        time.sleep(0.8)
    if label in known:
        sh("input tap %d %d" % known[label])
        log("tap (remembered)", label, known[label])
        return True
    log("tap: not found", label, texts())
    return False

def wait_text(label, seconds=15, contains=False):
    end = time.time() + seconds
    while time.time() < end:
        if find(label, contains=contains):
            return True
        time.sleep(0.5)
    return False

UNIT = {"d": 86400, "h": 3600, "m": 60, "s": 1, "ms": 0.001}

def location():
    """The newest gps location that Android reports: (lat, lon, elapsed seconds, is mock, raw)."""
    out = sh("dumpsys location", timeout=20)
    best = None
    global raw_logged
    if not raw_logged:
        raw_logged = True
        log("dumpsys location lines:", [l.strip()[:200] for l in out.splitlines() if "ocation[" in l][:12])
    for m in re.finditer(r"Location\[(?:gps|fused|network) (-?[\d.]+),(-?[\d.]+)([^\]]*)\]", out):
        rest = m.group(3)
        et = re.search(r"et=\+?((?:\d+(?:ms|d|h|m|s))+)", rest)
        seconds = sum(float(n) * UNIT[u] for n, u in re.findall(r"(\d+)(ms|d|h|m|s)", et.group(1))) if et else 0.0
        item = (float(m.group(1)), float(m.group(2)), seconds, "mock" in rest, m.group(0))
        if best is None or item[2] > best[2]:
            best = item
    return best

raw_logged = False

def meters(a, b):
    r = 6371008.8
    dlat, dlon = math.radians(b[0] - a[0]), math.radians(b[1] - a[1])
    h = math.sin(dlat / 2) ** 2 + math.cos(math.radians(a[0])) * math.cos(math.radians(b[0])) * math.sin(dlon / 2) ** 2
    return 2 * r * math.asin(math.sqrt(h))

def to_segment(p, a, b):
    """Distance in meters from p to the segment a-b (flat approximation)."""
    k = math.cos(math.radians(p[0]))
    px, py = (p[1] - a[1]) * k, p[0] - a[0]
    bx, by = (b[1] - a[1]) * k, b[0] - a[0]
    t = 0 if bx == by == 0 else max(0, min(1, (px * bx + py * by) / (bx * bx + by * by)))
    return meters(p, (a[0] + t * by, a[1] + t * bx / k if k else a[1]))

def osrm(a, b):
    url = ("https://router.project-osrm.org/route/v1/driving/%.6f,%.6f;%.6f,%.6f"
           "?overview=full&geometries=geojson&steps=false&alternatives=false&radiuses=1000;1000") % (a[1], a[0], b[1], b[0])
    req = urllib.request.Request(url, headers={"User-Agent": "publik-ghost-android-proof"})
    data = json.load(urllib.request.urlopen(req, timeout=30))
    return [(c[1], c[0]) for c in data["routes"][0]["geometry"]["coordinates"]]

samples = []
RATE = 45 * 1609.344 / 3600

def sample(seconds, label):
    """Reads the system location for a time. Keeps the first reading of each new position."""
    end = time.time() + seconds
    while time.time() < end:
        loc = location()
        if loc and (not samples or meters(samples[-1][:2], loc[:2]) > 0.05):
            samples.append((loc[0], loc[1], loc[2], label))
        time.sleep(0.15)

def front():
    sh("am start -n %s/.MainActivity" % PKG)

def refront(wait=3.0):
    """Leaves the app and comes back, as a person does after a visit to Settings."""
    sh("input keyevent 3"); time.sleep(1.2); front(); time.sleep(wait)

def swipe(dx, dy):
    sh("input swipe 540 1100 %d %d 1500" % (540 + dx, 1100 + dy))
    time.sleep(1.5)

def main():
    log(adb("install", "-r", APK, timeout=180).strip())
    sh("locksettings set-disabled true")
    sh("settings put system screen_off_timeout 1800000")
    sh("svc power stayon false")
    for scale in ("window_animation_scale", "transition_animation_scale", "animator_duration_scale"):
        sh("settings put global %s 1" % scale)
    adb("emu", "geo", "fix", "-87.6233", "41.8826")

    # --- Setup gate -------------------------------------------------------------------
    sh("settings put global development_settings_enabled 0")
    sh("appops set %s android:mock_location default" % PKG)
    front(); time.sleep(6)
    refront(0.6); shot("01-setup-developer-options-a")
    refront(2.6); shot("01-setup-developer-options-taps")
    refront(6.2); shot("01-setup-developer-options-b")
    sh("settings put global development_settings_enabled 1")
    refront(0.6); shot("02-setup-mock-app-a")
    refront(4.5); shot("02-setup-mock-app-b")

    # With animations off, the drawing stays still and the screen can be read.
    sh("am force-stop %s" % PKG)
    sh("settings put global animator_duration_scale 0")
    front(); time.sleep(3)
    seen = texts(); log("setup texts", seen)
    check("setup gate shows only the mock app step", "Select the mock location app" in seen and "Open Settings" in seen
          and "Connect" not in seen and "Search" not in seen, seen)
    def resumed():
        return sh("dumpsys activity activities | grep -E 'topResumedActivity'").strip()[:170]

    def scroll_to(label, swipes=70):
        for _ in range(swipes):
            at = ocr_find(label)
            if at and at[1] < 2150:
                return at
            # A slow swipe: no fling, so no row is skipped. It starts on the right edge, away from the row text.
            sh("input swipe 1000 1500 1000 950 1600"); time.sleep(0.8)
        return None

    def back_to_app():
        """Back from Settings, as a person does."""
        for _ in range(6):
            if PKG in resumed():
                break
            sh("input keyevent 4"); time.sleep(1.0)
        if PKG not in resumed():
            front()
        time.sleep(3)

    # The real path, by taps, as a person does it.
    sh("settings put global development_settings_enabled 0"); refront()
    seen = texts()
    check("developer options step shows when the setting is off", "Turn on Developer options" in seen and "Connect" not in seen, seen)
    tap("Open Settings"); time.sleep(3)
    where = resumed()
    check("Open Settings opens About phone", "com.android.settings" in where, where)
    shot("03-settings-about-phone")
    at = scroll_to("Build number")
    if at:
        for _ in range(7):
            sh("input tap %d %d" % at); time.sleep(0.25)
    time.sleep(1.5); shot("03-settings-build-number")
    on = sh("settings get global development_settings_enabled").strip()
    check("7 taps on Build number turn on Developer options", at is not None and on == "1", "Build number at %s; setting = %s" % (at, on))
    if on != "1":
        sh("settings put global development_settings_enabled 1")
    back_to_app()
    seen = texts()
    check("step ends when Android reports it (no confirm button)", "Select the mock location app" in seen and "Tap publik ghost there." in seen, seen)
    tap("Open Settings"); time.sleep(3)
    where = resumed()
    check("Open Settings opens Developer options", "com.android.settings" in where and "Disabled" not in where, where)
    at = scroll_to("Select mock location app")
    shot("03-settings-developer-options")
    if at:
        sh("input tap %d %d" % at); time.sleep(2); shot("03-settings-select-mock-app")
        app = ocr_find("publik ghost")
        log("publik ghost in the list at", app)
        if app:
            sh("input tap %d %d" % app); time.sleep(1.5)
        shot("03-settings-mock-app-selected")
    op = sh("appops get %s android:mock_location" % PKG).strip()
    check("selecting publik ghost in Settings gives mock location access", at is not None and "allow" in op, "row at %s; %s" % (at, op))
    if "allow" not in op:
        sh("appops set %s android:mock_location allow" % PKG)
    sh("settings put global animator_duration_scale 1")
    back_to_app()

    # --- Idle, connecting, ready ------------------------------------------------------
    seen = texts()
    check("setup complete shows the map with Connect", "Connect" in seen and "Open Settings" not in seen, seen)
    shot("04-idle")
    tap("Connect"); time.sleep(1.5); shot("05-connecting")
    for _ in range(5):
        nodes = dump()
        at = (find("While using the app", nodes) or find("Allow", nodes) or find("Only this time", nodes)
              or find("allow", nodes, contains=True))
        if not at:
            break
        sh("input tap %d %d" % at); time.sleep(1.5)
    time.sleep(2)
    seen = texts()
    check("after the permission prompts the app is ready", "Set location" in seen, seen)
    shot("06-ready")
    # Map labels: look closer, and keep the log of the map engine.
    for _ in range(2):
        sh("input tap 540 1000 & sleep 0.12; input tap 540 1000"); time.sleep(2.5)
    time.sleep(6); shot("06-ready-zoomed")
    open(os.path.join(OUT, "map-log.txt"), "w").write(adb("logcat", "-d", "-v", "brief", timeout=60))
    sh("am force-stop %s" % PKG); front(); time.sleep(5)
    tap("Connect"); time.sleep(4)
    adb("emu", "geo", "fix", "-87.6233", "41.8826"); time.sleep(4)
    real = location(); log("real location", real)
    check("system reports the real location before any simulation", real is not None and not real[3], real)

    # --- Search -----------------------------------------------------------------------
    if tap("Search", contains=True):
        time.sleep(1); sh("input text 'Willis%sTower'"); time.sleep(5); shot("07-search")
        if not tap("Willis Tower", contains=True, skip_class="EditText"):
            sh("input keyevent 4"); swipe(0, -420)
        time.sleep(3)
    else:
        swipe(0, -420)
    sh("input keyevent 111"); time.sleep(1)

    # --- Route to the end, with pause, resume and screen off -----------------------------
    tap("Set location"); time.sleep(1.5)
    seen = texts()
    check("Set location asks 'Route path there?' with Route and Skip",
          "Route path there?" in seen and "Route" in seen and "Skip" in seen, seen)
    shot("08-route-ask")
    tap("Route")
    sample(8, "run"); shot("09-route")
    seen = texts(); log("route texts", seen)
    check("route panel shows distance, time, speed, Pause and Stop",
          "45 mph" in seen and "Pause" in seen and "Stop" in seen and any(" · " in t for t in seen), seen)
    start = samples[0][:2] if samples else None
    sample(4, "run")
    tap("Pause"); time.sleep(1.5)
    held = location(); shot("10-route-paused")
    seen = texts()
    check("Pause shows Paused and Resume", "Paused" in seen and "Resume" in seen, seen)
    time.sleep(5); after = location()
    check("location holds while paused", held and after and meters(held[:2], after[:2]) < 0.5 and after[2] > held[2],
          "moved %.2f m in 5 s; system still gets updates" % (meters(held[:2], after[:2]) if held and after else -1))
    tap("Resume"); sample(5, "run")
    before = len(samples)
    sh("input keyevent 26"); time.sleep(1)
    power = sh("dumpsys power | grep -E 'mWakefulness='").strip()
    sample(10, "screen off")
    moved = len(samples) - before
    check("route continues with the screen off", ("Asleep" in power or "Dozing" in power) and moved >= 6, "%s; %d new positions in 10 s" % (power, moved))
    sh("input keyevent 224"); sh("wm dismiss-keyguard"); time.sleep(1)
    last_change = time.time(); count = len(samples); deadline = time.time() + 240
    while time.time() < deadline:
        sample(1, "run")
        if len(samples) != count:
            count = len(samples); last_change = time.time()
        elif time.time() - last_change > 6:
            break
    time.sleep(1); shot("11-arrived")
    seen = texts(); log("arrived texts", seen)
    check("route ends: panel returns to the location buttons", "Pause" not in seen and "Stop" in seen, seen)
    end = location()
    log("route samples", len(samples), "start", start, "end", end)

    # Speed: the distance between positions that are one update apart, and the average.
    steps = [(meters(a[:2], b[:2]), b[2] - a[2]) for a, b in zip(samples, samples[1:])]
    # A late update covers more ground, so each step is measured for one second of travel.
    single = [d / t for d, t in steps if 0.5 < t < 1.6][:-1]
    if single:
        mean = sum(single) / len(single)
        check("each update moves about 20.1 m for each second (45 mph)", 19.0 <= mean <= 21.5,
              "mean %.2f m, min %.2f, max %.2f over %d steps" % (mean, min(single), max(single), len(single)))
    else:
        check("each update moves about 20.1 m for each second (45 mph)", False, "no one-second steps; %s" % steps[:10])
    runs = [(d, t) for d, t in steps if 0.5 < t < 1.6]
    if runs:
        speed = sum(d for d, _ in runs) / sum(t for _, t in runs)
        check("speed from system timestamps is 45 mph", 42 <= speed * 2.23694 <= 48, "%.2f m/s = %.1f mph" % (speed, speed * 2.23694))
    intervals = [t for _, t in steps if t < 1.6]
    if intervals:
        check("one update each second", 0.9 <= sum(intervals) / len(intervals) <= 1.15, "mean interval %.3f s" % (sum(intervals) / len(intervals)))
    # Between two readings the phone never covers more ground than 45 mph allows (plus the 2 s limit of one late update).
    over = [(round(d, 1), round(t, 2)) for d, t in steps if d > RATE * max(t, 1.0) + RATE * 1.05]
    check("never jumps ahead after a delay", bool(steps) and not over,
          "largest step %.1f m; steps above the 45 mph limit: %s" % (max(d for d, _ in steps) if steps else -1, over))
    if start and end:
        try:
            road = [start] + osrm(start, end[:2]) + [end[:2]]
            off = [min(to_segment(s[:2], a, b) for a, b in zip(road, road[1:])) for s in samples]
            length = sum(meters(a, b) for a, b in zip(road, road[1:]))
            check("every position is on the road path", max(off) < 3.0, "max %.2f m from the OSRM path; path %.0f m; %d positions" % (max(off), length, len(samples)))
            check("first route starts at the real location", real and meters(start, real[:2]) < 25, "%.1f m from the real location" % meters(start, real[:2]))
            along = [meters(road[0], s[:2]) for s in samples]
            check("arrival holds the exact destination", meters(samples[-1][:2], end[:2]) < 0.2 and end[3], end[4])
        except Exception as e:
            check("every position is on the road path", False, "OSRM check failed: %r" % e)
    json.dump(samples, open(os.path.join(OUT, "route-samples.json"), "w"))

    # --- Jump with Skip -------------------------------------------------------------------
    swipe(0, 300)
    tap("Set location"); time.sleep(1.5)
    check("a new place asks the route question again", "Route path there?" in texts())
    before = location(); tap("Skip"); time.sleep(2.5); now = location()
    seen = texts()
    check("Skip jumps to the place", before and now and meters(before[:2], now[:2]) > 100 and "Location set" in seen,
          "jump %.0f m; %s" % (meters(before[:2], now[:2]) if before and now else -1, seen))
    check("at a location the app asks 'Route somewhere new?'", "Route somewhere new?" in seen, seen)
    shot("12-active")
    held = location(); time.sleep(4); again = location()
    check("the system keeps the simulated location", held and again and meters(held[:2], again[:2]) < 0.5 and again[2] > held[2] and again[3], again[4] if again else "")

    # --- Second route, then Stop --------------------------------------------------------------
    swipe(0, -350)
    tap("Set location"); time.sleep(1.5); tap("Route"); time.sleep(7)
    a = location(); time.sleep(3); b = location()
    check("second route starts at the simulated location and moves", a and b and meters(a[:2], b[:2]) > 30, "moved %.1f m in 3 s" % (meters(a[:2], b[:2]) if a and b else -1))
    tap("Stop"); time.sleep(3)
    seen = texts()
    check("Stop ends the route and returns to ready", "Set location" in seen and "Stop" not in seen and "Pause" not in seen, seen)
    adb("emu", "geo", "fix", "-87.6233", "41.8826"); time.sleep(4)
    c = location(); time.sleep(3); d = location()
    check("after Stop the system location does not move", c and d and meters(c[:2], d[:2]) < 0.5, "%s" % (d[4] if d else ""))
    check("after Stop the system reports the real location again", d and not d[3] and meters(d[:2], (41.8826, -87.6233)) < 30, d[4] if d else "")
    shot("13-stopped")

    # --- Error with the technical line --------------------------------------------------------
    swipe(0, 350)
    tap("Set location"); time.sleep(1.5)
    if "Route path there?" in texts():
        sh("cmd connectivity airplane-mode enable"); time.sleep(3)
        tap("Route"); time.sleep(2); shot("14-route-planning")
        ok = wait_text("No road route there.", 45)
        seen = texts()
        raw = adb("exec-out", "uiautomator", "dump", "/dev/tty", timeout=30)
        open(os.path.join(OUT, "error-screen.xml"), "w").write(raw)
        check("no network: 'No road route there.' with the technical line", ok and "routing service" in raw, seen)
        shot("15-error")
        sh("cmd connectivity airplane-mode disable"); time.sleep(6)
    else:
        check("no network: 'No road route there.' with the technical line", False, "no route question: %s" % texts())

    # --- Mock location access lost later ---------------------------------------------------------
    tap("Skip") or tap("Set location"); time.sleep(2)
    sh("settings put global animator_duration_scale 0")
    sh("appops set %s android:mock_location deny" % PKG); time.sleep(3)
    refront()
    seen = texts()
    check("lost mock location access shows the setup step again", "Select the mock location app" in seen and "Set location" not in seen, seen)
    sh("settings put global animator_duration_scale 1")
    shot("16-setup-returns")
    sh("appops set %s android:mock_location allow" % PKG)

    # --- Dark appearance ----------------------------------------------------------------------------
    sh("cmd uimode night yes"); sh("am force-stop %s" % PKG); front(); time.sleep(6); shot("17-dark-idle")
    tap("Connect"); time.sleep(4); shot("18-dark-ready")
    sh("cmd uimode night no")

try:
    main()
except Exception as e:
    import traceback
    check("script completed", False, traceback.format_exc())
finally:
    json.dump(checks, open(os.path.join(OUT, "checks.json"), "w"), indent=1)
    open(os.path.join(OUT, "log.txt"), "w").write("\n".join(notes))
    failed = [c for c in checks if not c["pass"]]
    print("\n%d checks, %d failed" % (len(checks), len(failed)))
    sys.exit(1 if failed else 0)
