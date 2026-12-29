# 04 — Root Cause Analysis

**Project:** CloudStream Performance Evolution  
**Phase:** 4 (Read-Only Analysis)  
**Date:** 2026-12-29

---

## 1. Root Cause Matrix

### RC-1: SharedPreferences Used as an Uncached JSON Database + Forced `System.gc()`
- **Audit IDs:** `MEM-01`, `MEM-02`, `HOME-01`, `HOME-02`, `SRCH-02`, `EXT-01`, `DET-01`, `REPO-01`
- **Root Cause:** `DataStore.kt` stores every structured domain entity (bookmarks, watch history, resume watching, plugin metadata, download metadata, settings) as JSON strings inside a single `SharedPreferences` XML file (`rebuild_preference.xml`) with no in-memory cache. Additionally, `Editor.apply()` explicitly calls `System.gc()`.
- **Cascading Impact:**
  - Startup & Home screen trigger hundreds of redundant `SharedPreferences.getString()` + JSON deserializations.
  - `getKeys(folder)` copies the entire keyset map on every call.
  - `setKey()` rewrites the entire XML file asynchronously on disk for each individual mutation.
  - Explicit `System.gc()` induces stop-the-world GC pauses on the UI thread / background workers.
  - **Amplifier (`EXT-01`):** `PluginManager.loadPlugin()` calls `setPluginData()` inside a parallel `amap` loop, causing **O(N²) JSON serialization + N full XML writes** on every app launch.

### RC-2: Duplicate `OkHttpClient` Instances Sharing One Disk Cache Directory
- **Audit IDs:** `START-02`, `MEM-04`, `IMG-02`
- **Root Cause:** `RequestsHelper.buildDefaultClient(context, ignoreSSL)` builds a brand new `OkHttpClient` with `Cache(File(context.cacheDir, "http_cache"), 50 MiB)` and calls `Security.insertProviderAt(Conscrypt.newProvider(), 1)` on every call. It is invoked separately by `app.initClient()`, `insecureApp.initClient()`, and Coil's `OkHttpNetworkFetcherFactory`.
- **Cascading Impact:**
  - 3× duplicated OkHttp thread pools, dispatchers, and connection pools (wasting RAM, threads, and preventing HTTP/2 connection coalescing).
  - Multiple `DiskLruCache` instances contending on / potentially corrupting the exact same `cacheDir/http_cache` directory.
  - Repeated Conscrypt provider initialization slows down `MainActivity.onCreate()`.

### RC-3: Disabled Strong Memory Cache in Coil 3
- **Audit IDs:** `IMG-01`, `BAT-01`
- **Root Cause:** `ImageModuleCoil.kt:48` sets `.strongReferencesEnabled(false)` on Coil's `MemoryCache`.
- **Cascading Impact:**
  - Every decoded poster/thumbnail is held only by a `WeakReference` and gets collected on the very next GC cycle (especially catastrophic when paired with `System.gc()` from `RC-1`!).
  - Scrolling back up immediately re-reads from disk and re-decodes bitmaps, spiking CPU usage, frame drops, and battery drain.

### RC-4: Unbounded Concurrency & Shared Mutable State in `amap` Hot Paths
- **Audit IDs:** `SRCH-01`, `EXT-03`, `EXT-04`, `HOME-05`
- **Root Cause:** `ParCollections.amap()` launches an unrestricted `async {}` coroutine per list item. Callers (`SearchViewModel`, `PluginManager`) mutate plain unsynchronized collections (`expandableSearches`, `plugins`, `currentlyLoading`) from parallel coroutines and fire `postValue()` on every individual completion.
- **Cascading Impact:**
  - On 2 GB / quad-core devices (Redmi 6A), 20–50 concurrent HTTP requests + HTML/JS/DEX loads saturate memory, CPU, and network bandwidth.
  - Posting the full search map on every provider response causes excessive RecyclerView diffing/layout passes.
  - Unsynchronized `HashMap`/`LinkedHashMap` writes introduce real race conditions.

### RC-5: Unoptimized Release Builds (`isMinifyEnabled = false` + Legacy JNI Packaging)
- **Audit IDs:** `START-01`, `START-03`
- **Root Cause:** Release builds disable R8 minification/optimization/resource shrinking (and `proguard-rules.pro` has no keep rules for extension APIs), and `useLegacyPackaging = true` keeps native libs compressed in the APK.
- **Cascading Impact:**
  - Larger APK footprint and DEX size.
  - Slower ART class verification/cold startup.
  - Missing R8 optimizations (inlining, devirtualization, dead-code removal) across `:app` and transitive libraries (Jackson, Rhino, Gson, Media3, Coil, Compose).

### RC-6: Player Resource Leaks & Aggressive Buffer Defaults
- **Audit IDs:** `PLY-01`, `PLY-02`, `PLY-03`, `PLY-04`, `MEM-03`
- **Root Cause:** `CS3IPlayer.createVideoSource()` allocates a new `Executors.newSingleThreadExecutor()` per Cronet source without shutting it down; `tryCreateEngine()` wipes `cacheDir/CronetEngine` on every creation; `DefaultLoadControl` keeps `30s` backBuffer and unbounded `targetBufferBytes`.
- **Cascading Impact:**
  - Accumulating idle threads across episode switches.
  - Lost HTTP/2/QUIC session reuse across player restarts.
  - Excessive RAM footprint forcing reliance on `android:largeHeap="true"`.

### RC-7: Blocking Home Screen Render on Secondary Preview Fetches
- **Audit IDs:** `HOME-03`
- **Root Cause:** `HomeViewModel.load()` awaits `updatePreviewResponses(..., size = 3)` (3 extra network calls to `repo.load()`) before posting `_page.postValue(Resource.Success(expandable))`.
- **Cascading Impact:**
  - Time-to-content on Home screen is unnecessarily delayed by the slowest of 3 secondary detail requests, even though the main page list is already loaded in memory.

### RC-8: Algorithmic Inefficiencies in Pure Kotlin Hot Paths
- **Audit IDs:** `EXT-02`, `EXTR-01`, `REPO-02`, `REPO-03`, `HOME-04`
- **Root Cause:** O(N × M) plugin matching, `JsUnpacker.Unbase.unbase()` using `StringBuilder.reverse()` + `HashMap` + `Double.pow()`, per-call regex compilation, `String.format` per byte in `sha256()`, and discarded `distinctBy()` result.
- **Cascading Impact:**
  - Wasted CPU cycles and GC churn on every plugin refresh, homepage expand, or packed-JS extraction.
