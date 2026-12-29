# Changelog

All notable changes for **CloudStream Performance Evolution** are documented in this file.

## [Unreleased]

### Performance
- **PERF-001:** Removed explicit `System.gc()` invocation from `Editor.apply()` in `app/src/main/java/com/lagradost/cloudstream3/utils/DataStore.kt` to avoid forced stop-the-world GC pauses on bulk preference writes (`ResultViewModel2.kt:1587`, `BackupUtils.kt:313`).
  - Preserved `editor.apply()`, serialization behavior, and public APIs.
  - Build/unit tests and on-device validation pending due to missing Android SDK (`compileSdk = 37`), missing `local.properties`, and missing JDK 17 (host has JDK 24).
