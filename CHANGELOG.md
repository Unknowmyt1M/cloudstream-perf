# Changelog

All notable changes for **CloudStream Performance Evolution** are documented in this file.

## [Unreleased]

### Performance
- **PERF-001:** Removed explicit `System.gc()` invocation from `Editor.apply()` in `app/src/main/java/com/lagradost/cloudstream3/utils/DataStore.kt` to avoid forced stop-the-world GC pauses on bulk preference writes (`ResultViewModel2.kt:1587`, `BackupUtils.kt:313`).
  - Preserved `editor.apply()`, serialization behavior, and public APIs.
  - Verified via GitHub Actions [`perf-ci.yml`](.github/workflows/perf-ci.yml) run `52560635523` (ABI check, unit tests, `assemblePrereleaseDebug` APK all passed in 7m47s).
  - On-device Redmi 6A validation (bookmark/backup persistence & GC logcat check) pending APK install.
