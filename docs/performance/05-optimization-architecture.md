# 05 — Optimization Architecture Design

**Project:** CloudStream Performance Evolution  
**Phase:** 5 (Architecture Design — Read-Only Planning)  
**Date:** 2026-12-29

---

## 1. Guiding Principles

1. **Preserve 100% extension compatibility** (`MainAPI`, `ExtractorApi`, `BasePlugin`, `library` ABI, `AppUtils.parseJson`).
2. **Fix proven architectural bottlenecks first** before considering native code.
3. **Optimize for constrained real-world hardware** (Redmi 6A: 1.81 GB RAM, 32-bit `armeabi-v7a`, Android 9) — improvements there automatically benefit flagship devices too.
4. **Incremental, reversible changes:** one logical change per commit/task, backed by unit tests and benchmarks.

---

## 2. Target Architecture Changes

### 2.1 Networking: Shared Base `OkHttpClient` Architecture
```text
Conscrypt init (once via @Volatile / AtomicBoolean guard)
        │
        ▼
Shared Root OkHttpClient (single ConnectionPool, Dispatcher, 50 MiB http_cache)
   ├── app.baseClient            (standard SSL + DoH)
   ├── insecureApp.baseClient    (derived via newBuilder() + ignoreAllSSLErrors())
   └── Coil OkHttpFetcherFactory (derived via newBuilder(), cache(null) — uses Coil's DiskCache!)
```
- Eliminates 2 redundant thread pools, 2 redundant connection pools, and the `http_cache` directory contention/corruption hazard.
- Allows HTTP/2 connection reuse across API calls, extension calls, and image loads.
- Defer `initClient()` safely or minimize work on main thread (avoid repeated Conscrypt provider insertion).

### 2.2 Persistence & `DataStore` Fast Path
- **Phase A (Low-risk, high-impact):**
  - Remove `System.gc()` from `DataStore.Editor.apply()`.
  - Add bounded in-memory read cache (or batch APIs) in `PluginManager` and `RepositoryManager` (cache `jsdelivr_proxy_key` with preference change listener).
- **Phase B (Batch plugin metadata persistence):**
  - Refactor `PluginManager` so `loadAllOnlinePlugins()` and `loadAllLocalPlugins()` collect updated `PluginData` entries and write `PLUGINS_KEY` / `PLUGINS_KEY_LOCAL` **once** after the batch completes instead of N locked read-modify-write cycles.
- **Phase C (Future evaluation — only if benchmarks still show SharedPreferences bottleneck):**
  - Evaluate migrating high-churn structured tables (watch history, view positions, download headers) to SQLite/Room while keeping `DataStore` public API compatible.

### 2.3 Image Loading (Coil 3)
- Re-enable `strongReferencesEnabled(true)` on `MemoryCache`.
- Scale memory cache percent conservatively for low-RAM devices (e.g., `ActivityManager.isLowRamDevice` check: 10% on low-RAM, 15% on normal RAM) and cap `cs3_image_cache` sensibly (e.g., `256 MiB` or `2%–4%` of storage).
- Reuse `app.baseClient.newBuilder().cache(null).build()` in `OkHttpNetworkFetcherFactory`.
- Optionally disable or shorten `crossfade` during rapid fling or on low-RAM devices.

### 2.4 Bounded Concurrency & Progressive UI Updates
- Add `amapBounded(concurrency: Int, transform: suspend (A) -> B)` helper (using `kotlinx.coroutines.sync.Semaphore`) in `:library` or `:app` (internal, does not break extension ABI).
- **Search (`SearchViewModel`):**
  - Replace plain `expandableSearches` `MutableMap` with a `ConcurrentHashMap` (or mutex-guarded map).
  - Cap concurrent provider searches (e.g., `6`–`8` concurrent on normal devices, `4` on low-RAM/slow devices).
  - Batch/throttle `_currentSearch.postValue(...)` (e.g., emit immutable snapshot every `100–150ms` or after each batch) to prevent RecyclerView thrashing.
- **Home (`HomeViewModel`):**
  - Post `_page.postValue(Resource.Success(expandable))` **immediately** after `getMainPage()` parses, BEFORE awaiting `updatePreviewResponses(..., size = 3)`.
  - Fix discarded `distinctBy { it.url }` return value and guard `expandable`/`lock`.
- **Plugins (`PluginManager`):**
  - Replace O(N × M) scans with `onlinePlugins.groupBy { it.plugin.internalName }`.
  - Fix `plugins.containsKey(filePath)` race and replace global `currentlyLoading` with a concurrent-safe set/atomic reference.
  - Bound concurrent `PathClassLoader` creation (e.g., `4` concurrent) to avoid cold-start CPU/RAM spikes.

### 2.5 Player Lifecycle & Memory Efficiency (`CS3IPlayer`)
- Store a single shared, lazily-created `ExecutorService` for `CronetDataSource.Factory` (or reuse Media3's executor), properly shutting it down only when `CronetEngine` is destroyed.
- Stop calling `cacheDirectory.deleteRecursively()` on every `tryCreateEngine()` — let Cronet reuse HTTP/2/QUIC tickets and disk cache.
- Read `AppSettings(context)` once before building `ExoPlayer` rather than inside `setRenderersFactory`.
- Provide low-RAM aware `DefaultLoadControl` defaults (e.g., smaller `backBufferMs` and capped `targetBufferBytes` when `ActivityManager.isLowRamDevice` or total RAM ≤ 2.5 GB).

### 2.6 Pure Kotlin Algorithmic Cleanups
- **`JsUnpacker.kt`:**
  - Precompile regexes (`companion object`).
  - Rewrite `Unbase.unbase()` using a direct left-to-right integer accumulation loop with an `IntArray(128)` ASCII lookup table (zero `StringBuilder.reverse()`, zero `substring()`, zero `HashMap`, zero `Double.pow()`).
- **`RepositoryManager.kt`:**
  - Precompile regexes used in `parseRepoUrl()`.
  - Replace `"%02x".format(it)` in `sha256()` with a static hex char array.
  - Cache `jsdelivr_proxy_key` setting in memory.

### 2.7 Build & Release Optimization (R8 + Native Packaging)
- Draft comprehensive `app/proguard-rules.pro` keeping:
  - Public extension APIs (`com.lagradost.cloudstream3.**` public/protected members used by plugins, or exact ABI surface).
  - `@Serializable` classes, Jackson/Gson models, Rhino/JS interop, Cast/Media3 reflection classes.
- Enable `isMinifyEnabled = true` and `isShrinkResources = true` behind careful verification with real `.cs3` extensions.
- Evaluate `jniLibs.useLegacyPackaging = false` (measure APK size vs cold-start time trade-off on Redmi 6A).
- Enable `org.gradle.parallel=true` in `gradle.properties` for faster developer builds.

---

## 3. Rust Integration Evaluation (JNI/FFI Analysis)

Per the architectural strategy, Rust should **only** be introduced when profiling proves a measurable CPU-bound win that justifies JNI/FFI overhead, binary size, and maintenance complexity.

| Candidate Operation | Pure Kotlin Speedup Expected | JNI/FFI Overhead | Binary Size Impact (32-bit `armeabi-v7a` + `arm64-v8a`) | Recommendation |
| --- | --- | --- | --- | --- |
| `JsUnpacker` (P.A.C.K.E.R. decode) | **10–50×** (fix `Double.pow`, `reverse`, `HashMap`, regexes) | High relative to short JS strings (UTF-8 copy across JNI boundary) | +300–800 KB per ABI | **Keep in pure Kotlin** |
| `PluginManager` SHA-256 | Hardware-accelerated via Android/BoringSSL `MessageDigest` | Higher than JVM `MessageDigest` | +300–800 KB per ABI | **Keep in Kotlin** (fix hex formatting only) |
| JSON parsing (`DataStore` / repo manifests) | Eliminate redundant calls via caching & batching | Serialization boundary overhead negates wins for small payloads | +500 KB–1.2 MB per ABI | **Keep in Kotlin** (`kotlinx.serialization`) |
| HTML parsing (`jsoup` / `ksoup`) | Network I/O dominates (100–2000ms vs 2–15ms parse) | Returning DOM across JNI requires copying full tree | +1–2 MB per ABI | **Keep in Kotlin** (unless future profiling isolates a hot HTML-heavy extractor) |
| Subtitle/ASS rendering | Already native (`libass` C/C++ + `nextlib` FFmpeg) | Already C/C++ | Already included | **No Rust needed** |

### Verdict on Rust
**No Rust module is justified at this stage.** Every identified CPU bottleneck is currently dominated by algorithmic waste (`JsUnpacker`, O(N²) `PluginManager`), redundant I/O (`DataStore`/`SharedPreferences`), GC thrashing (`System.gc()`, `strongReferencesEnabled(false)`), or unbounded concurrency (`amap`). Also, Rust/Cargo and the Android NDK are not installed in this environment. Re-evaluate Rust **only** after Phase 7/8 profiling if a pure CPU hotspot remains >10% of frame/extraction time in real traces.
