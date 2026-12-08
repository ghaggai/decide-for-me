"""Drives the app on an emulator: asks a question, opens History, saves screenshots."""
import os, re, subprocess, time

OUT = "shots"
os.makedirs(OUT, exist_ok=True)

def adb(*args, binary=False):
    result = subprocess.run(["adb", *args], capture_output=True, check=True)
    return result.stdout if binary else result.stdout.decode(errors="replace")

def screen():
    adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
    return adb("shell", "cat", "/sdcard/ui.xml")

def find(pattern, wait=60):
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
        time.sleep(2)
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

adb("install", "-r", "android/app/build/outputs/apk/debug/app-debug.apk")
adb("logcat", "-c")
# Slow emulators raise "isn't responding" pop-ups for system apps; hide them and let boot settle.
adb("shell", "settings", "put", "global", "hide_error_dialogs", "1")
time.sleep(45)
adb("shell", "am", "broadcast", "-a", "android.intent.action.CLOSE_SYSTEM_DIALOGS")
print("START:", adb("shell", "am", "start", "-W", "-n", "com.ghaggai.decideforme/.MainActivity"))
find(r"^Should I")
shot("1-start")
tap(r"^skip breakfast$")
adb("shell", "input", "text", "skip%sbreakfast")
tap(r"^Decide$")
find(r"^(YES|NO)$")
find(r"^GO$")
shot("2-answer")
source = find(r"Beacon")[0]
print("SOURCE:", source)
tap(r"^Share$")
time.sleep(5)
shot("3-share")
adb("shell", "input", "keyevent", "BACK")
tap(r"^History$")
find(r"^Last 7 days")
time.sleep(15)  # let the test banner load
shot("4-history")
crashes = adb("logcat", "-d", "-b", "crash")
print("CRASHES:", crashes.strip() or "none")
if "com.ghaggai.decideforme" in crashes:
    raise SystemExit(1)
