#!/usr/bin/env bash
set -euo pipefail

mkdir -p emulator-results
APK=$(ls apk/*.apk | head -n 1)
echo "Installing $APK..."
adb install -g -r "$APK"

PKG="com.lagradost.cloudstream3.prerelease.debug"
ACT="com.lagradost.cloudstream3.ui.account.AccountSelectActivity2"

adb logcat -c
echo "=== Cold Startup Timing (3 runs) ===" | tee emulator-results/startup.txt
for i in 1 2 3; do
  adb shell am force-stop "$PKG"
  sleep 2
  echo "--- Run $i ---" | tee -a emulator-results/startup.txt
  adb shell am start -W -n "$PKG/$ACT" | tee -a emulator-results/startup.txt
  sleep 5
done

adb shell dumpsys gfxinfo "$PKG" reset || true
adb shell input swipe 540 1500 540 500 300 || true
sleep 2
adb shell input swipe 540 1500 540 500 300 || true
sleep 2

adb exec-out screencap -p > emulator-results/screen.png || true
adb shell uiautomator dump /sdcard/ui.xml && adb pull /sdcard/ui.xml emulator-results/ui.xml || true
adb shell dumpsys meminfo "$PKG" > emulator-results/meminfo.txt || true
adb shell dumpsys gfxinfo "$PKG" > emulator-results/gfxinfo.txt || true
adb logcat -d > emulator-results/logcat.txt || true
grep -iE "Explicit.*GC|System\.gc|FATAL EXCEPTION|AndroidRuntime" emulator-results/logcat.txt > emulator-results/gc-and-crashes.txt || true

echo "=== Summary: GC & Crashes ==="
cat emulator-results/gc-and-crashes.txt || true
echo "=== Summary: Top meminfo lines ==="
head -n 35 emulator-results/meminfo.txt || true
