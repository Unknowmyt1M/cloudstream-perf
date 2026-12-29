# 03 — Baseline Benchmarks & Environment Status

**Project:** CloudStream Performance Evolution  
**Phase:** 3 (Baseline Benchmarking)  
**Date:** 2026-12-29

---

## 1. Current Environment Assessment (Verified)

| Component | Status | Details |
| --- | --- | --- |
| Host OS | Available | Linux |
| JDK | Available | Oracle Java `24+36-3646` (`/usr/lib/jvm/jdk-24-oracle-x64`) — Note: project targets `jdkToolchain = 17` |
| `adb` | Available | `/home/darko/.local/bin/adb` |
| Physical Device | **Connected** | Xiaomi Redmi 6A (`cactus`), Android 9 (API 28), `armeabi-v7a,armeabi`, `1.81 GB` RAM (`1,854,476 kB` total, `861,520 kB` available at idle) |
| Android SDK (`ANDROID_HOME` / `ANDROID_SDK_ROOT`) | **NOT INSTALLED** | Only `/usr/lib/android-sdk/platform-tools` exists; `platforms;android-37`, `build-tools`, and `local.properties` are absent |
| Rust / Cargo / Android NDK | **NOT INSTALLED** | `cargo` and `rustc` not found on `PATH` |
| CloudStream APK on Device | **NOT INSTALLED** | `pm list packages \| grep -i cloudstream` returned empty |

---

## 2. Baseline Measurements Status

Because the Android SDK (`compileSdk = 37`), Gradle JDK 17 toolchain, and a compiled CloudStream APK are **not yet installed/available** in this environment, **no runtime benchmark numbers have been fabricated**.

| Metric | Target Device | Baseline Status | Notes |
| --- | --- | --- | --- |
| Cold startup (`ThisTime` / `TotalTime` / `WaitTime`) | Redmi 6A (API 28) | **PENDING** | Requires built APK (`./gradlew :app:assembleStableRelease` or `prereleaseDebug`) |
| Warm startup | Redmi 6A (API 28) | **PENDING** | Same |
| Home screen load time (first content) | Redmi 6A (API 28) | **PENDING** | Instrument log / Macrobenchmark / Perfetto |
| Plugin load time (N plugins) | Redmi 6A (API 28) | **PENDING** | Measure `loadAllOnlinePlugins` wall time |
| Search latency (time to first result / all results) | Redmi 6A (API 28) | **PENDING** | Measure across fixed provider set |
| Image scroll jank (`dumpsys gfxinfo`) | Redmi 6A (API 28) | **PENDING** | P50/P90/P95/P99 frame times, % janky frames |
| Memory footprint (`dumpsys meminfo`) | Redmi 6A (API 28) | **PENDING** | Total PSS, Java Heap, Native Heap, Graphics |
| APK size & DEX count | Build output | **PENDING** | `ls -lh` + `apkanalyzer` |
| `JsUnpacker` microbenchmark | JVM / Unit Test | **PENDING** | Can run via JUnit once JDK 17 + Gradle deps are accessible |
| `PluginManager` / `DataStore` batch benchmark | JVM / Android | **PENDING** | Measure N=50 plugin metadata writes |

---

## 3. Reproducible Benchmark Protocol (Once SDK Is Installed)

### 3.1 Prerequisite Setup
1. Install JDK 17 and Android SDK (`platforms;android-37`, `build-tools` matching AGP 9.5.3).
2. Configure `ANDROID_HOME` and `local.properties` (`sdk.dir=...`).
3. Build release (or profileable) APK for `armeabi-v7a` testing:
   ```bash
   ./gradlew :app:assembleStableRelease
   ```
4. Install on Redmi 6A:
   ```bash
   adb install -r app/build/outputs/apk/stable/release/app-stable-release-unsigned.apk
   ```
   *(Sign with debug key if needed for installation.)*

### 3.2 Cold Startup (5 runs, report median & p95)
```bash
for i in 1 2 3 4 5; do
  adb shell am force-stop com.lagradost.cloudstream3
  sleep 2
  adb shell am start -W -n com.lagradost.cloudstream3/.ui.account.AccountSelectActivity2
done
```

### 3.3 Frame Timing / Jank (`gfxinfo`)
```bash
adb shell dumpsys gfxinfo com.lagradost.cloudstream3 reset
# Scroll Home / Search for 15 seconds consistently
adb shell dumpsys gfxinfo com.lagradost.cloudstream3 framestats
```

### 3.4 Memory (`meminfo`)
```bash
adb shell dumpsys meminfo com.lagradost.cloudstream3
```

### 3.5 Perfetto / Method Tracing
CloudStream already includes `<profileable android:shell="true" />` (`AndroidManifest.xml:99-101`), so `perfetto` and `simpleperf` can attach directly to release builds on API 29+. On the connected Redmi 6A (API 28), use `debuggable` or `am profile` / `dumpsys` / `logcat` timing markers.
