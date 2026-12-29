# 02 — Complete Performance Audit

**Project:** CloudStream Performance Evolution  
**Phase:** 2 (Read-Only Static Source Audit)  
**Scope:** All 12 target areas (Startup, Home, Repo/Refresh, Extensions, Search, Content Details, Images, Extraction, Player, UI, RAM/CPU, Battery)

> Note: Findings below are verified directly against source code in this repository. Runtime measurements require a built APK and profiling run (see `03-baseline-benchmarks.md`).

---

## Severity Legend
- **CRITICAL:** Systemic bottleneck, crash/corruption risk, or major startup/jank/memory impact on low-end devices.
- **HIGH:** Significant measurable impact on latency, throughput, RAM, or CPU.
- **MEDIUM:** Moderate impact or edge-case inefficiency.
- **LOW:** Minor allocation/build/cleanup opportunity.

---

## 1. App Startup

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `START-01` | **CRITICAL** | `app/build.gradle.kts:146-153` | `release` build has `isMinifyEnabled = false` and `isShrinkResources = false`. `app/proguard-rules.pro` is empty. Larger DEX/APK size, slower class loading/ART verification, zero R8 inlining/dead-code elimination. |
| `START-02` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/MainActivity.kt:1191-1193` | Both `app.initClient()` and `insecureApp.initClient()` run synchronously on the main thread inside `MainActivity.onCreate()`, each invoking `Security.insertProviderAt(Conscrypt.newProvider(), 1)` and creating a separate `OkHttpClient` + `Cache`. |
| `START-03` | **HIGH** | `app/build.gradle.kts:207-211` | `jniLibs.useLegacyPackaging = true` keeps native libraries compressed in the APK; Android extracts them on install/update and increases cold-start overhead on low-storage/low-CPU devices (like Redmi 6A). |
| `START-04` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/MainActivity.kt:1223-1238` | On app version update, `backup(this)` and `PluginManager.deleteAllOatFiles(this)` run synchronously on the main thread in `onCreate()`. |
| `START-05` | **INFO (Good)** | `app/src/main/java/com/lagradost/cloudstream3/ui/account/AccountSelectActivity2.kt:99-125` | Single-account users without a PIN skip Compose initialization in `AccountSelectActivity2` and immediately forward to `MainActivity`. |
| `START-06` | **INFO (Good)** | `app/src/main/java/com/lagradost/cloudstream3/CloudStreamApp.kt:72-97` | `CloudStreamApp.onCreate()` is lightweight and defers Coil initialization to first image load. |

---

## 2. Home Screen Loading

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `HOME-01` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/ui/home/HomeViewModel.kt:62-109` | `getResumeWatching()` scans all SharedPreferences keys (`getAllResumeStateIds()`), then executes 3–4 separate `SharedPreferences` reads + JSON deserializations per item (`lastWatched`, `DOWNLOAD_HEADER_CACHE`, optional `BACKUP`, `viewPos`). |
| `HOME-02` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/ui/home/HomeViewModel.kt:167-210` | `loadStoredData()` scans all SharedPreferences keys (`getAllWatchStateIds()`), parses JSON for every watch state, then parses JSON again for every bookmarked item in the active filter. |
| `HOME-03` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/ui/home/HomeViewModel.kt:378-399` | Initial homepage display (`_page.postValue(Resource.Success(expandable))`) is **blocked until after** `updatePreviewResponses(..., size = 3)` finishes fetching full detail pages for 3 random items over the network! |
| `HOME-04` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/ui/home/HomeViewModel.kt:261` | `this.list.list.distinctBy { it.url }` discards its return value (dead work + duplicate items remain). |
| `HOME-05` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/ui/home/HomeViewModel.kt:227,232` | `expandable` (`MutableMap`) and `lock` (`MutableSet`) are unsynchronized collections mutated from coroutines. |

---

## 3. Repository Loading & Refreshing

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `REPO-01` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/plugins/RepositoryManager.kt:125-130` | `convertRawGitUrl()` calls `getKey<Boolean>(jsdelivr_proxy_key)` (SharedPreferences + JSON parse) on **every** URL conversion instead of caching the setting in memory. |
| `REPO-02` | **LOW** | `app/src/main/java/com/lagradost/cloudstream3/plugins/RepositoryManager.kt:132-142` | `parseRepoUrl()` allocates/compiles 3 `Regex` objects per invocation. |
| `REPO-03` | **LOW** | `app/src/main/java/com/lagradost/cloudstream3/plugins/RepositoryManager.kt:110-122` | `sha256()` formats each byte via `"%02x".format(it)` (32 `Formatter` allocations per file) instead of a hex lookup table. |

---

## 4. Extension Discovery & Initialization

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `EXT-01` | **CRITICAL** | `app/src/main/java/com/lagradost/cloudstream3/plugins/PluginManager.kt:125-136,467,637` | **O(N²) persistence storm during parallel plugin load:** Every `loadPlugin()` calls `setPluginData()`, which acquires a global `Mutex`, reads and JSON-deserializes the entire `PLUGINS_KEY` array, appends one entry, re-serializes the entire array, and writes `SharedPreferences`. |
| `EXT-02` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/plugins/PluginManager.kt:289-297,844-850` | `updateAllOnlinePluginsAndLoadThem()` and `manuallyReloadAndUpdatePlugins()` perform O(N × M) nested linear scans over installed × remote plugins instead of indexing remote plugins by `internalName`. |
| `EXT-03` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/plugins/PluginManager.kt:639,596` | `plugins.containsKey(filePath)` is checked outside `synchronized(plugins)` on a `LinkedHashMap` accessed concurrently via `amap`. Global `currentlyLoading` is also overwritten concurrently across parallel loads. |
| `EXT-04` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/plugins/PluginManager.kt:467` | Unbounded `amap` spawns concurrent `PathClassLoader` + DEX verification + `AssetManager` creation for all installed plugins at once, spiking CPU/RAM on 2 GB devices during cold start. |

---

## 5. Search

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `SRCH-01` | **CRITICAL** | `app/src/main/java/com/lagradost/cloudstream3/ui/search/SearchViewModel.kt:234-244` | Unbounded parallel `amap` across all enabled providers + **shared unsynchronized `expandableSearches` mutation** + `_currentSearch.postValue(expandableSearches)` on **every single provider completion** (causes UI diff thrashing and race/`ConcurrentModificationException` risk). |
| `SRCH-02` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/ui/search/SearchViewModel.kt:85-90` | `updateHistory()` copies the entire `SharedPreferences` keyset and individually JSON-parses every search history entry. |
| `SRCH-03` | **INFO (Good)** | `app/src/main/java/com/lagradost/cloudstream3/ui/search/SearchViewModel.kt:98-111` | Search suggestions properly cancel in-flight jobs and debounce by `300ms`. |

---

## 6. Content Details

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `DET-01` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/ui/result/ResultViewModel2.kt` | Heavy ViewModel (2,712 lines) combining data loading, sync status, bookmarking, episode sorting, and download orchestration. Also relies on `DataStore.editor().apply()` which triggers `System.gc()` (`DataStore.kt:85`). |

---

## 7. Image Loading

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `IMG-01` | **CRITICAL** | `app/src/main/java/com/lagradost/cloudstream3/utils/ImageModuleCoil.kt:46-50` | `MemoryCache.Builder().strongReferencesEnabled(false)` **disables the strong LRU memory cache**! Decoded bitmaps become immediately eligible for GC on every cycle, causing repeated disk reads and bitmap re-decoding during scroll on low-RAM devices. |
| `IMG-02` | **CRITICAL** | `app/src/main/java/com/lagradost/cloudstream3/utils/ImageModuleCoil.kt:61` | Coil calls `buildDefaultClient(context)`, creating a **3rd independent `OkHttpClient`** (own thread pool + connection pool) that shares the exact same `cacheDir/http_cache` directory as `app` and `insecureApp`. |
| `IMG-03` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/utils/ImageModuleCoil.kt:51-57` | `cs3_image_cache` is configured up to `512 MiB` (4% of storage) on top of the `50 MiB` OkHttp cache and ExoPlayer/Cronet caches. |
| `IMG-04` | **LOW** | `app/src/main/java/com/lagradost/cloudstream3/utils/ImageModuleCoil.kt:42` | Global `crossfade(200)` adds extra blending work during fast RecyclerView flinging on budget GPUs. |

---

## 8. Media Source Extraction

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `EXTR-01` | **HIGH** | `library/src/commonMain/kotlin/com/lagradost/cloudstream3/utils/JsUnpacker.kt:15-91` | `detect()` compiles regex per call; `unpack()` compiles 2 regexes per call; `Unbase.unbase()` uses `StringBuilder.reverse()`, per-char `substring()`, `HashMap<String, Int>`, and `Double.pow()` instead of O(n) integer accumulation. |
| `EXTR-02` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/network/CloudflareKiller.kt:53` & `DdosGuardKiller.kt:23` | OkHttp interceptors wrap suspend calls in `runBlocking`, blocking OkHttp dispatcher threads while solving challenges. |
| `EXTR-03` | **INFO (Good)** | `app/src/main/java/com/lagradost/cloudstream3/ui/player/RepoLinkGenerator.kt:66-152` | Proper link/subtitle deduplication via `ConcurrentHashMap.newKeySet()`, `AtomicInteger` suffix counting, and 20-minute cache TTL. |

---

## 9. Player Initialization

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `PLY-01` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/ui/player/CS3IPlayer.kt:922` | `Executors.newSingleThreadExecutor()` is allocated on **every** `createVideoSource()` call using Cronet and never shut down → **thread leak** across episode switches. |
| `PLY-02` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/ui/player/CS3IPlayer.kt:882` | `cacheDirectory.deleteRecursively()` wipes the Cronet disk cache on every engine creation, discarding HTTP/2/QUIC session tickets and cached segments. |
| `PLY-03` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/ui/player/CS3IPlayer.kt:1222` | `AppSettings(context)` is re-instantiated inside the `setRenderersFactory` lambda on every player init. |
| `PLY-04` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/ui/player/CS3IPlayer.kt:1393-1403` | `targetBufferBytes` accepts arbitrary `cacheSize` up to `Int.MAX_VALUE` and `backBuffer` is fixed at `30,000ms` (retain=true), increasing RAM pressure on 2 GB devices. |

---

## 10. UI Responsiveness

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `UI-01` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/ui/home/HomeFragment.kt:265`, `DownloadAdapter.kt:409` | Direct `notifyDataSetChanged()` calls force full RecyclerView rebinds instead of incremental `DiffUtil` updates. |
| `UI-02` | **MEDIUM** | `app/src/main/java/com/lagradost/cloudstream3/MainActivity.kt:1308-1314` | `composeView.setContent {}` initializes Compose runtime inside `MainActivity` eagerly on every launch even for XML-only flows. |
| `UI-03` | **INFO (Good)** | `HomeFragment.kt:219,698`, `SearchFragment.kt:250,644` | Shared `RecycledViewPool` is already wired for nested Home and Search RecyclerViews. |

---

## 11. RAM, CPU & Garbage Collection

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `MEM-01` | **CRITICAL** | `app/src/main/java/com/lagradost/cloudstream3/utils/DataStore.kt:83-86` | `Editor.apply()` calls **`System.gc()`** explicitly — forcing stop-the-world GC pauses on every bulk preference write! |
| `MEM-02` | **CRITICAL** | `app/src/main/java/com/lagradost/cloudstream3/utils/DataStore.kt:103-240` | All structured app state lives as JSON strings inside a single `SharedPreferences` XML file with zero in-memory cache; every `getKeys()` copies the entire map, every `getKey()` parses JSON, every `setKey()` rewrites the whole XML file asynchronously. |
| `MEM-03` | **HIGH** | `app/src/main/AndroidManifest.xml:87` | `android:largeHeap="true"` masks OOMs from large ExoPlayer buffers, leaked executors, and unoptimized caches rather than bounding memory properly. |
| `MEM-04` | **HIGH** | `app/src/main/java/com/lagradost/cloudstream3/network/RequestsHelper.kt:36-83` | Three separate `OkHttpClient` instances (separate thread pools, connection pools, dispatchers) contending over the same `http_cache` directory. |
| `MEM-05` | **MEDIUM** | `gradle/libs.versions.toml` | Overlapping heavy libraries in APK: 3 JSON stacks (`kotlinx.serialization`, `jackson`, `gson`), 2 HTML parsers (`jsoup`, `ksoup`), 2 HTTP stacks (`OkHttp/NiceHttp`, `Ktor` via `:shared`), 2 JS engines (`Rhino`, `Zipline`). Note: several are retained for extension compatibility. |

---

## 12. Battery Consumption

| ID | Severity | Location | Finding |
| --- | --- | --- | --- |
| `BAT-01` | **HIGH** | `EXT-01`, `SRCH-01`, `IMG-01`, `MEM-01` | Combined effect of repeated JSON parsing, forced `System.gc()`, uncached image re-decoding, and unbounded concurrent network requests keeps CPU cores boosted at higher frequencies and radios awake longer. |
| `BAT-02` | **MEDIUM** | `PLY-01`, `PLY-02` | Leaked `ExecutorService` threads and wiped Cronet HTTP/2/QUIC caches increase TLS handshakes and wakeups per playback session. |
| `BAT-03` | **MEDIUM** | `MainActivity.kt:1374-1381` | `auto_update_plugins_key` defaults to `true`, triggering full remote repository manifest fetches on every cold launch. |
