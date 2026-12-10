"""Drives the app on an emulator through the v1 and v2 features and saves screenshots."""
import os, re, subprocess, time

OUT = "shots"
os.makedirs(OUT, exist_ok=True)

def adb(*args, binary=False):
    result = subprocess.run(["adb", *args], capture_output=True, check=True)
    return result.stdout if binary else result.stdout.decode(errors="replace")

def screen():
    adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
    return adb("shell", "cat", "/sdcard/ui.xml")

def find(pattern, wait=60, required=True):
    end = time.time() + wait
    while time.time() < end:
        try:
            xml = screen()
        except subprocess.CalledProcessError:
            xml = ""
        for node in re.findall(r"<node [^>]*>", xml):
            text = re.search(r' text="([^"]*)"', node).group(1)
            if re.search(pattern, text, re.I):
                x1, y1, x2, y2 = map(int, re.findall(r"\d+", re.search(r'bounds="([^"]*)"', node).group(1)))
                return text, (x1 + x2) // 2, (y1 + y2) // 2
        if "com.ghaggai.decideforme" in xml or not xml:
            pass
        elif not subprocess.run(["adb", "shell", "pidof", "com.ghaggai.decideforme"], capture_output=True, text=True).stdout.strip():
            print("RELAUNCH: the app process died (emulator Google services restart)")
            adb("shell", "am", "start", "-n", "com.ghaggai.decideforme/.MainActivity")
        time.sleep(2)
    if not required:
        return None
    shot("failure")
    log = adb("logcat", "-d")
    keep = [l for l in log.splitlines()
            if re.search(r"FATAL|AndroidRuntime: [^>ULCS]| ANR in|has died|(ActivityTaskManager|ActivityManager|WindowManager).*decideforme", l)]
    print("DIAG:", *keep[:60], sep="\nDIAG: ")
    print("DIAG: pid", subprocess.run(["adb", "shell", "pidof", "com.ghaggai.decideforme"], capture_output=True, text=True).stdout)
    raise SystemExit(f"not found on screen: {pattern}\n{xml}")

def tap(pattern):
    _, x, y = find(pattern)
    adb("shell", "input", "tap", str(x), str(y))

def shot(name):
    with open(f"{OUT}/{name}.png", "wb") as f:
        f.write(adb("exec-out", "screencap", "-p", binary=True))

def hide_keyboard():
    if "mInputShown=true" in adb("shell", "dumpsys", "input_method"):
        adb("shell", "input", "keyevent", "4")
        time.sleep(1)

def type_into(hint, text):
    tap(hint)
    time.sleep(1)
    adb("shell", "input", "text", text)
    hide_keyboard()

def wait_go(prompt_wait=3):
    # The Android 13+ notification prompt covers the screen at GO, so accept either.
    hit = find(r"^(GO|Allow)$")
    if hit[0] == "Allow":
        adb("shell", "input", "tap", str(hit[1]), str(hit[2]))
    find(r"^GO$")

PKG = "com.ghaggai.decideforme"
adb("install", "-r", "android/app/build/outputs/apk/debug/app-debug.apk")
adb("logcat", "-c")
# Slow emulators raise "isn't responding" pop-ups for system apps; hide them and let boot settle.
adb("shell", "settings", "put", "global", "hide_error_dialogs", "1")
time.sleep(45)
adb("shell", "am", "broadcast", "-a", "android.intent.action.CLOSE_SYSTEM_DIALOGS")
print("START:", adb("shell", "am", "start", "-W", "-n", PKG + "/.MainActivity"))
find(r"^Should I")
shot("1-start")

# 1. Yes/no, gut-check, share
type_into(r"^skip breakfast$", "skip%sbreakfast")
tap(r"^Decide$")
find(r"^(YES|NO)$")
wait_go(15)
find(r"^How do you feel")
shot("2-answer-gutcheck")
print("SOURCE:", find(r"Beacon")[0])
tap(r"^Disappointed$")
find(r"That feeling tells you")
shot("3-disappointed")
tap(r"^Share$")
time.sleep(5)
shot("4-share")
adb("shell", "input", "keyevent", "BACK")
find(r"^Quick flip$")

# 4. Quick flip, in-app button
tap(r"^Quick flip$")
find(r"^(YES|NO)$")
wait_go()
shot("8-quick-flip-button")

# 5. Quick flip through the launcher shortcut intent
print("SHORTCUTS:", [l.strip() for l in adb("shell", "dumpsys", "shortcut").splitlines() if "quick_flip" in l][:3])
before = len(re.findall("Quick flip", adb("shell", "run-as", PKG, "cat", "shared_prefs/app.xml")))
adb("shell", "am", "start", "-a", "com.ghaggai.decideforme.QUICK_FLIP", "-n", PKG + "/.MainActivity")
find(r"^Start in")
time.sleep(1)
shot("9-quick-flip-intent")
wait_go()
after = len(re.findall("Quick flip", adb("shell", "run-as", PKG, "cat", "shared_prefs/app.xml")))
print("QUICK FLIPS STORED:", before, "->", after)
if after <= before:
    raise SystemExit("quick flip intent did not create a decision")

# 6. Shake (best effort: needs the emulator sensor console)
try:
    adb("emu", "sensor", "set", "acceleration", "40:40:40")
    time.sleep(1)
    shaken = find(r"^Start in", wait=10, required=False)
    adb("emu", "sensor", "set", "acceleration", "0:9.77:0.813")
    print("SHAKE:", "triggered a flip" if shaken else "no flip seen")
    if shaken:
        shot("10-shake")
        wait_go()
except Exception as e:  # not fatal
    print("SHAKE: could not drive the sensor:", e)

# 7. History, summary, daily limit
tap(r"^History$")
find(r"^Last 7 days")
find(r"^Relieved 0, disappointed 1")
for _ in range(4):
    if find(r"^Daily limit: 3 per day$", wait=2, required=False):
        break
    tap(r"^Daily limit")
    time.sleep(1)
find(r"^Daily limit: 3 per day$")
time.sleep(15)  # let the test banner load
shot("11-history-limit")
tap(r"^Back$")
find(r"^Should I|^Pick one of")
tap(r"^Yes or no$")
find(r"^Should I")
tap(r"^Quick flip$")  # counts toward the limit, so it is refused
find(r"That's enough deciding for today")
shot("12-daily-limit")

# Back to 5 per day, then pick one of several options (the last decision)
tap(r"^History$")
find(r"^Daily limit: 3 per day$")
tap(r"^Daily limit")
find(r"^Daily limit: 5 per day$")
tap(r"^Back$")


# 2. Options mode (last decision, so the timer is not cancelled)
tap(r"^Pick one$")
find(r"^Pick one of")
type_into(r"^rice, eggs, nothing$", "rice,%seggs,%snothing")
shot("13-options-input")
tap(r"^Decide$")
find(r"^The universe picked this")
wait_go()
chosen = find(r"^(rice|eggs|nothing)$")[0]
print("OPTION CHOSEN:", chosen)
shot("14-options-answer")
tap(r"^Relieved$")
find(r"^You felt: relieved")

# 3. Two-minute timer (runs while the rest of the script goes on)
timer_start = time.time()
tap(r"^Start 2-minute timer$")
find(r"^\d:\d\d$")
shot("15-timer")

# 8. Check-in reminder and the first answer's 20 s check-in (debug build)
print("ALARMS:", len([l for l in adb("shell", "dumpsys", "alarm").splitlines() if "decideforme" in l and "CHECKIN" in l]))
reminder = None
for _ in range(45):  # the test build asks "did you do it?" after 20 seconds
    out = adb("shell", "dumpsys", "notification", "--noredact")
    if "Did you do it?" in out:
        reminder = True
        break
    time.sleep(2)
print("REMINDER NOTIFICATION:", "posted" if reminder else "MISSING")
adb("shell", "cmd", "statusbar", "expand-notifications")
time.sleep(3)
shot("16-notification")
adb("shell", "cmd", "statusbar", "collapse")
if not reminder:
    raise SystemExit(1)

# 9. Timer finishes after two minutes
remaining = 130 - (time.time() - timer_start)
if remaining > 0:
    time.sleep(remaining)
adb("shell", "am", "start", "-n", PKG + "/.MainActivity")
find(r"^Two minutes done", wait=20)
timer_note = "Two minutes done" in adb("shell", "dumpsys", "notification", "--noredact")
print("TIMER NOTIFICATION:", "posted" if timer_note else "not posted (permission may be denied)")
shot("17-timer-done")

# 10. Streak milestone: check in the three newest answers
tap(r"^History$")
find(r"^Last 7 days")
for _ in range(3):
    tap(r"tap to check in")
    tap(r"^I did$")
    time.sleep(1)
tap(r"^Back$")
find(r"^Streak 3: three in a row")
shot("18-milestone")

# 11. Themes: locked themes, then try the rewarded ad
tap(r"^Themes$")
find(r"^Sunset: locked")
shot("19-themes")
tap(r"^Sunset: locked")
time.sleep(25)
shot("20-rewarded-attempt")
adb("shell", "am", "start", "-n", PKG + "/.MainActivity")
time.sleep(3)
shot("21-after-ad")

crashes = adb("logcat", "-d", "-b", "crash")
print("CRASHES:", crashes.strip() or "none")
if PKG in crashes:
    raise SystemExit(1)
