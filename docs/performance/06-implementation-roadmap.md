# 06 — Implementation Roadmap

**Project:** CloudStream Performance Evolution  
**Phase:** 6 (Implementation Planning — Ready for Phase 7 Execution)  
**Date:** 2026-12-29

> Execution Rule: Implement **one logical task at a time**. Verify with tests and (once Android SDK is installed) benchmarks before moving to the next task. Update `Actual Results` and `CHANGELOG.md` as each task lands.

---

## Tier 1 — Critical, Zero-Risk / High-ROI Wins

### PERF-001: Remove Forced `System.gc()` in `DataStore.Editor.apply()`
- **Status:** Implemented & CI-Verified — Pending optional on-device Redmi 6A validation
- **Problem & Root Cause:** `DataStore.kt:85` invokes `System.gc()` on every bulk preference commit, causing stop-the-world GC pauses (`MEM-01`, `RC-1`). Call sites: `ResultViewModel2.kt:1587` and `BackupUtils.kt:313`.
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/utils/DataStore.kt`
- **Proposed Solution:** Remove the `System.gc()` call; keep `editor.apply()`.
- **Implementation Details:** Deleted `System.gc()` from `com.lagradost.cloudstream3.utils.Editor.apply()`. Preserved `editor.apply()`, serialization behavior, and all public APIs. Confirmed zero remaining `System.gc()` calls across `app/src/`, `library/src/`, and `shared/src/`.
- **Risks:** None; ART manages heap collection automatically.
- **Tests:**
  - *Existing tests inspected:* No unit or instrumented tests exist for `DataStore` or `Editor` under `app/src/test` or `app/src/androidTest`.
  - *Executed locally:* Static verification (`grep` for remaining `System.gc()` calls returned none; `git diff` confirms single-line removal).
  - *Executed on GitHub Actions:* Run [`52560635523`](https://github.com/Unknowmyt1M/cloudstream-perf/actions/runs/52560635523) (`perf-ci.yml`, commit `5330477`) — **PASSED** in 7m47s:
    - `library:checkKotlinAbi` ✓
    - `:app:testPrereleaseDebugUnitTest :library:jvmTest` ✓
    - `:app:assemblePrereleaseDebug` ✓ (artifact `cloudstream-perf-debug-apk` uploaded)
  - *Local blocker note:* Local Gradle builds remain blocked by missing `ANDROID_HOME`/`local.properties` and JDK 17 (host has JDK 24); CI is now used to build and test.
- **Benchmark Acceptance Criteria:** Elimination of explicit `Explicit concurrent copying GC` / `System.gc()` events in logcat/traces during preference saves.
- **Actual Results:** `PERF-001` compiles cleanly, preserves `library` ABI, passes all existing JVM/unit tests, and builds `prereleaseDebug` APK on CI. No benchmark numbers claimed yet.
- **Remaining Device Validation:** Download `cloudstream-perf-debug-apk` artifact to connected Redmi 6A (API 28) if desired, verify bookmark/watch-state updates (`ResultViewModel2`) and backup restore (`BackupUtils`), and inspect logcat for explicit GC pauses.
- **Rollback Strategy:** Revert single-line commit.

### PERF-002: Enable Coil Strong Memory Cache & Reuse Shared `OkHttpClient`
- **Problem & Root Cause:** `strongReferencesEnabled(false)` causes constant image eviction/re-decoding (`IMG-01`, `RC-3`); `buildDefaultClient(context)` spawns a 3rd `OkHttpClient` sharing `http_cache` (`IMG-02`, `RC-2`).
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/utils/ImageModuleCoil.kt`
- **Proposed Solution:** Set `strongReferencesEnabled(true)`, cap disk cache appropriately (`256 MiB` / `4%`), derive Coil's client from shared `app.baseClient.newBuilder().cache(null).build()` (with safe fallback if not yet initialized).
- **Implementation Details:** Guard low-RAM devices (`ActivityManager.isLowRamDevice`) to keep memory cache at `10%` (else `15%`).
- **Risks:** Slightly higher resident memory while scrolling, mitigated by bounded `maxSizePercent` and ART trimming.
- **Tests:** Verify image loading with and without custom headers, scrolling Home/Search on Redmi 6A.
- **Benchmark Acceptance Criteria:** Measurable drop in image cache misses/re-decodes and janky frames during repeated scroll pass (`gfxinfo`).
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert `ImageModuleCoil.kt` commit.

### PERF-003: Unify `OkHttpClient` & Guard One-Time Conscrypt Initialization
- **Problem & Root Cause:** `buildDefaultClient()` re-inserts Conscrypt on every call and builds separate `OkHttpClient` instances sharing `cacheDir/http_cache` (`START-02`, `MEM-04`, `RC-2`).
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/network/RequestsHelper.kt`, `app/src/main/java/com/lagradost/cloudstream3/MainActivity.kt`
- **Proposed Solution:** Guard Conscrypt installation with an `AtomicBoolean`. Build one root `OkHttpClient` owning `http_cache` and derive `insecureApp` (and Coil) via `.newBuilder()`.
- **Implementation Details:** Support rebuilding root client when user changes DNS settings (`SettingsGeneral*`, `SettingsUpdates`).
- **Risks:** Changing DNS must update both `app` and `insecureApp` cleanly.
- **Tests:** Unit test provider guard & client derivation; manual test DoH toggle and HTTPS/ignoreSSL sites.
- **Benchmark Acceptance Criteria:** Reduced `MainActivity.onCreate()` duration; only 1 `OkHttpClient` owning `http_cache`.
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert commit.

### PERF-004: Batch `PluginManager` Persistence & Fix O(N × M) / Race Issues
- **Problem & Root Cause:** Every `loadPlugin()` triggers a locked full-array JSON read-modify-write (`EXT-01`, `RC-1`); update loops are O(N × M) (`EXT-02`); `plugins.containsKey()` is unsynchronized (`EXT-03`); unbounded `amap` spikes RAM/CPU (`EXT-04`, `RC-4`).
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/plugins/PluginManager.kt`
- **Proposed Solution:** Batch `setPluginData` writes at the end of `loadAllOnlinePlugins()` / `loadAllLocalPlugins()`; index remote plugins with `groupBy { it.plugin.internalName }`; synchronize `plugins` check-and-put; bound concurrent plugin loading via `Semaphore(4)`.
- **Implementation Details:** Preserve `loadSinglePlugin()` immediate persistence behavior. Use `ConcurrentHashMap.newKeySet()` or `AtomicReference` for loading tracking.
- **Risks:** Ensure partial failures do not drop already-valid plugin metadata.
- **Tests:** Unit test batch merge & O(N) lookup logic; manual test plugin install/update/unload/hot-reload.
- **Benchmark Acceptance Criteria:** 1 `PLUGINS_KEY` write per batch instead of N; measurable reduction in plugin load wall time for 20+ plugins.
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert commit.

---

## Tier 2 — High-Impact UX, Player & Extraction Improvements

### PERF-005: Unblock Home Screen Render from Secondary Preview Fetches
- **Problem & Root Cause:** `HomeViewModel.load()` waits for 3 `repo.load()` calls before posting `_page` (`HOME-03`, `RC-7`), and discards `distinctBy { it.url }` (`HOME-04`).
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/ui/home/HomeViewModel.kt`
- **Proposed Solution:** Post `_page.postValue(Resource.Success(expandable))` immediately after populating `expandable`, then asynchronously populate `previewResponses` and post `_preview`. Assign `distinctBy` result and guard `expandable`/`lock`.
- **Implementation Details:** Maintain existing `Resource.Loading` → `Resource.Success` state transitions for `_preview`.
- **Risks:** Ensure cancellation of `addJob` prevents stale preview updates when switching providers quickly.
- **Tests:** Rapidly switch Home providers and confirm no stale rows or previews appear.
- **Benchmark Acceptance Criteria:** Home grid renders immediately upon `getMainPage()` completion (no extra wait for 3 detail fetches).
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert commit.

### PERF-006: Bound Search Concurrency, Fix Race Condition & Throttle UI Updates
- **Problem & Root Cause:** Unbounded `amap` + unsynchronized `expandableSearches` + `postValue` per provider completion (`SRCH-01`, `RC-4`).
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/ui/search/SearchViewModel.kt`
- **Proposed Solution:** Use `Semaphore` to cap concurrent provider searches (e.g., 6 normal / 4 low-RAM), store results in `ConcurrentHashMap`, emit immutable map snapshots throttled (~100ms) plus final emission on completion.
- **Implementation Details:** Respect `currentSearchIndex` cancellation before acquiring/inside semaphore.
- **Risks:** Slightly slower worst-case total completion if 40+ slow providers are all enabled; much faster first results and far lower peak RAM/jank.
- **Tests:** Multi-provider search + rapid query cancellation test.
- **Benchmark Acceptance Criteria:** Zero `ConcurrentModificationException`, lower peak memory/active threads during search, smoother frame times.
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert commit.

### PERF-007: Fix `CS3IPlayer` Cronet Executor Leak, Cache Wipe & Low-RAM Buffers
- **Problem & Root Cause:** Fresh `Executors.newSingleThreadExecutor()` per video source (`PLY-01`), `cacheDirectory.deleteRecursively()` (`PLY-02`), repeated `AppSettings(context)` (`PLY-03`), aggressive `backBuffer` / `targetBufferBytes` (`PLY-04`).
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/ui/player/CS3IPlayer.kt`
- **Proposed Solution:** Reuse a shared `ExecutorService` tied to `CronetEngine` lifecycle; remove unconditional `deleteRecursively()`; hoist `AppSettings(context)` outside renderer lambda; scale `backBuffer` & default buffer target on low-RAM devices.
- **Implementation Details:** Guard against corrupted Cronet cache directory with try/catch fallback to recreate only on error.
- **Risks:** Verify clean shutdown of executor when `activePlayers` drops to 0.
- **Tests:** Switch episodes 10+ times; verify thread count stays flat via `adb shell ps -T`.
- **Benchmark Acceptance Criteria:** Zero leaked executor threads across 10 episode transitions; faster repeat playback startup.
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert commit.

### PERF-008: Optimize `JsUnpacker` & `RepositoryManager` Pure Kotlin Hot Paths
- **Problem & Root Cause:** Per-call regex compilation, `StringBuilder.reverse()`, `HashMap`, and `Double.pow()` in `JsUnpacker` (`EXTR-01`, `RC-8`); uncached `jsdelivr_proxy_key` and per-byte `String.format` in `RepositoryManager` (`REPO-01`, `REPO-02`, `REPO-03`).
- **Affected Files:**
  - `library/src/commonMain/kotlin/com/lagradost/cloudstream3/utils/JsUnpacker.kt`
  - `app/src/main/java/com/lagradost/cloudstream3/plugins/RepositoryManager.kt`
- **Proposed Solution:** Precompile regexes; replace `Unbase.unbase()` with O(n) integer accumulation + ASCII lookup array; use hex lookup table for `sha256()`; cache `jsdelivr_proxy_key`.
- **Implementation Details:** Preserve exact `JsUnpacker` public API and output for radices 2–95.
- **Risks:** Edge cases for radix > 62 alphabet characters; cover with unit tests.
- **Tests:** Add JUnit tests in `library/src/commonTest` comparing packed/unpacked outputs across radices 10, 36, 62, 95 and `sha256` hex output.
- **Benchmark Acceptance Criteria:** ≥5× speedup on `JsUnpacker.unpack()` microbenchmark; zero allocations from `String.format` in `sha256()`.
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert commits independently.

---

## Tier 3 — Build, Packaging & Structural Evolution (After Tier 1–2 Verified)

### PERF-009: Enable R8 Minification & Resource Shrinking with Extension-Safe Rules
- **Problem & Root Cause:** `isMinifyEnabled = false` and empty `proguard-rules.pro` (`START-01`, `RC-5`).
- **Affected Files:** `app/build.gradle.kts`, `app/proguard-rules.pro`
- **Proposed Solution:** Author keep rules covering `library` ABI, `MainAPI`, `ExtractorApi`, `BasePlugin`, `@Serializable`, Jackson/Gson reflection models, Rhino, Cast, and Media3. Test thoroughly with real `.cs3` extensions before enabling by default.
- **Risks:** **HIGH** risk of stripping classes only referenced by dynamically loaded `.cs3` extensions. Mitigate with a thorough extension smoke-test matrix.
- **Benchmark Acceptance Criteria:** Smaller APK/DEX size and faster cold startup with 0 `ClassNotFoundException` / `NoSuchMethodError` across test extensions.
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert `isMinifyEnabled` / `isShrinkResources` flags.

### PERF-010: Replace Remaining `notifyDataSetChanged()` & Evaluate `useLegacyPackaging`
- **Problem & Root Cause:** Full rebinds in `HomeFragment.kt:265` and `DownloadAdapter.kt:409` (`UI-01`); `useLegacyPackaging = true` (`START-03`).
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/ui/home/HomeFragment.kt`, `app/src/main/java/com/lagradost/cloudstream3/ui/download/DownloadAdapter.kt`, `app/build.gradle.kts`
- **Proposed Solution:** Use `DiffUtil` / targeted range notifications. Benchmark `useLegacyPackaging = false` on Redmi 6A (weighing APK size vs cold start).
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert commit.

### PERF-011: Defer On-Update `backup()` / `deleteAllOatFiles()` & Parallel Gradle Flag
- **Problem & Root Cause:** Synchronous file I/O on main thread during version upgrade (`START-04`); `org.gradle.parallel=true` commented out.
- **Affected Files:** `app/src/main/java/com/lagradost/cloudstream3/MainActivity.kt`, `gradle.properties`
- **Proposed Solution:** Move `backup(this)` to background IO coroutine; ensure `deleteAllOatFiles()` finishes before plugins load without blocking main thread UI inflation.
- **Actual Results:** *Pending (Phase 7)*
- **Rollback Strategy:** Revert commit.

---

## Conditional Future Task (Only If Profiling Proves Need)

### PERF-012: Evaluate SQLite/Room Migration for High-Churn `DataStore` Entities
- Triggered only if post-Tier-1/2 benchmarks show `SharedPreferences` XML load/save or JSON parsing still causes >16ms stalls on Home/Library/Startup.
