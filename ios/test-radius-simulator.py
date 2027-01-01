#!/usr/bin/env python3
"""iPhone 15 simulator exercise. No signing material or real contact is used."""
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess as sp
import sys
import time

ROOT = Path(__file__).resolve().parent
APP = "org.nearbyhunter.prototype"
DEVICE = "com.apple.CoreSimulator.SimDeviceType.iPhone-15"
DEVICE_NAME = "Hunter-Radius-QA"
SIM = ["xcrun", "simctl"]


def run(*args, timeout=90, env=None, check=True):
    return sp.run(args, check=check, stdout=sp.PIPE, text=True, timeout=timeout, env=env).stdout.strip()


def test(work, out, hold):
    assert work.parent == Path(os.environ["RUNNER_TEMP"]).resolve()
    assert work.name.startswith("hunter.") and work.is_dir()
    assert out == (ROOT.parent / "out").resolve()
    assert hold in (5, 990) and (hold == 990 or (out / "Hunter.ipa").is_file())
    tmp = work / "qa"
    tmp.mkdir()
    for folder in ("Hunter", "HunterTests"):
        shutil.copytree(ROOT / folder, tmp / folder)
    for name in ("BookFixture.txt", "project.yml"):
        shutil.copy2(ROOT / name, tmp / name)
    shutil.copy2(ROOT / "RadiusSimulator.swift", tmp / "Hunter" / "RadiusSimulator.swift")
    main = tmp / "Hunter" / "HunterApp.swift"
    text = main.read_text()
    original = "DeveloperProfile.shared.opened(); model.resumeRadius()"
    assert text.count(original) == 1
    main.write_text(text.replace(original, original + "; RadiusSimulator.begin(model)"))
    os.chdir(tmp)
    run("xcodegen", "generate", "--spec", "project.yml")
    devices = json.loads(run(*SIM, "list", "devicetypes", "-j"))["devicetypes"]
    assert any(d["identifier"] == DEVICE for d in devices)
    runtimes = json.loads(run(*SIM, "list", "runtimes", "-j"))["runtimes"]
    runtimes = [r for r in runtimes if r.get("isAvailable") and ".iOS-" in r["identifier"] and
                (not r.get("supportedDeviceTypes") or any(d["identifier"] == DEVICE for d in r["supportedDeviceTypes"]))]
    if not runtimes:
        raise RuntimeError("no installed iPhone 15 simulator runtime")
    version = run("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version")
    key = lambda r: tuple(int(n) for n in r["version"].split("."))
    usable = [r for r in runtimes if key(r)[0] <= int(version.split(".")[0])]
    runtime = max(usable or runtimes, key=key)
    label = "qa" + secrets.token_hex(8)
    udid = run(*SIM, "create", DEVICE_NAME, DEVICE, runtime["identifier"])
    assert re.fullmatch(r"[a-fA-F0-9-]{36}", udid)
    def sim(name, *args, **kw):
        return run(*SIM, name, udid, *args, **kw)
    proof = []
    def passed(message):
        line = "PASS iPhone 15 simulator " + message
        print(line, flush=True)
        proof.append(line)
    def exercise(stage, seconds):
        env = dict(os.environ, SIMCTL_CHILD_HUNTER_QA_LABEL=label, SIMCTL_CHILD_HUNTER_QA_STAGE=stage)
        sim("launch", APP, env=env)
        flag = state / ("qa-" + stage)
        last = ""
        end = time.monotonic() + seconds
        retry = 0
        while time.monotonic() < end:
            time.sleep(0.4)
            if not flag.exists():
                continue
            value = flag.read_text()
            if not re.fullmatch(r"[A-Za-z0-9 -]{1,48}", value):
                raise RuntimeError("invalid test signal")
            if value != last:
                print("Simulator", stage, value, flush=True)
                last = value
                if value.startswith("FAIL"):
                    raise RuntimeError("app check " + value)
                if value == "PASS":
                    return
                if value in ("MATCH", "CHAT"):
                    time.sleep(0.8)
                    sim("io", "screenshot", str(out / ("sim-" + value.lower() + ".png")))
            if value == "WAIT publication" and time.monotonic() >= retry:
                sim("location", "set", "0.0000,1.0000")
                retry = time.monotonic() + 6
        raise RuntimeError("timeout at " + stage + " " + last)
    state = None
    published = False
    try:
        arch = run("uname", "-m")
        assert arch in ("arm64", "x86_64")
        print("Building simulator for", arch, flush=True)
        dd = work / "dd-sim"
        sp.run(["xcodebuild", "-quiet", "-project", "NearbyHunter.xcodeproj", "-scheme", "Hunter",
                "-configuration", "Debug", "-sdk", "iphonesimulator", "-destination", "id=" + udid + ",arch=" + arch,
                "-derivedDataPath", str(dd), "-jobs", "3", "-skipPackageUpdates", "-clonedSourcePackagesDirPath", str(work / "dd/SourcePackages"),
                "CODE_SIGN_IDENTITY=-", "ONLY_ACTIVE_ARCH=YES", "COMPILER_INDEX_STORE_ENABLE=NO",
                "DEBUG_INFORMATION_FORMAT=dwarf", "build"], check=True, timeout=1750)
        print("Booting iPhone 15 iOS", runtime["version"], flush=True)
        sim("boot", timeout=120)
        sim("bootstatus", timeout=200)
        sim("install", str(dd / "Build/Products/Debug-iphonesimulator/Hunter.app"))
        state = Path(sim("get_app_container", APP, "data")) / "Documents"
        sim("privacy", "grant", "location", APP)
        sim("location", "set", "0.0000,1.0000")
        published = True
        exercise("publish", 110)
        passed("iOS " + runtime["version"] + " active server watch from CoreLocation, no auto approval")
        time.sleep(1.0)
        sim("io", "screenshot", str(out / "sim-watch.png"))
        sim("terminate", APP)
        started = time.monotonic()
        sim("privacy", "revoke", "location", APP)
        sim("location", "clear")
        if hold == 990:
            # Use the idle interval to package the unmodified app for the device.
            # The physical build has a separate source tree, derived data and tests.
            print("App is terminated. Running the device build during the idle check.", flush=True)
            sp.run(["bash", str(ROOT / "build-sideloadly.sh"), "--phone-only"],
                   cwd=ROOT, timeout=1980, check=True)
            assert (out / "Hunter.ipa").is_file() and (out / "street-check.txt").is_file()
            print("Simulator app terminated for", int(time.monotonic() - started), "s", flush=True)
        while time.monotonic() - started < hold:
            time.sleep(min(60, max(0, hold - (time.monotonic() - started))))
            print("Simulator app terminated for", int(time.monotonic() - started), "s", flush=True)
        duration = int(time.monotonic() - started)
        exercise("resume", 290)
        published = False
        passed("cold restored same request without location permission after " + str(duration) + " s")
        passed("revoked alert link dropped without stopping search")
        passed("live HTTPS match 9.79 km, one consent blocked, mutual chat, both messages delivered once")
        with (out / "street-check.txt").open("a") as summary:
            summary.write("\n" + "\n".join(proof) + "\n")
    finally:
        if published and state is not None:
            try:
                sim("terminate", APP, check=False)
                exercise("cancel", 50)
            except Exception:
                print("Test card has bounded expiry", flush=True)
        sim("shutdown", check=False)
        sim("delete", check=False)


if __name__ == "__main__":
    if not __debug__ or os.getenv("GITHUB_REPOSITORY") != "a20739016-bit/wi-fi-hunter-iphone":
        raise SystemExit("Run in the dedicated iPhone CI build only.")
    try:
        test(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), int(sys.argv[3]))
    except Exception as error:
        print("error: iPhone simulator check failed", type(error).__name__, str(error)[:240])
        raise
