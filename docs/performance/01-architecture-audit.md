# 01 — Architecture Audit & Repository Intelligence

**Project:** CloudStream Performance Evolution  
**Phase:** 1 (Read-Only Investigation)  
**Repository Snapshot:** `recloudstream/cloudstream` — `master` @ `dce18a3` (v4.9.1, `versionCode=68`)  
**Audit Date:** 2026-12-29

---

## 1. Repository & Module Topology

CloudStream is a multi-module Gradle / Kotlin Multiplatform (KMP) project configured in `settings.gradle.kts`:

| Module | Role | Primary Tech | Source Files (`.kt`/`.java`) |
| --- | --- | --- | ---: |
| `:app` | Main Android application (`com.lagradost.cloudstream3`) | Kotlin, XML/ViewBinding, Fragments, Navigation, Jetpack Compose (transitional), Media3/ExoPlayer | 270 |
| `:library` | Public extension API, extractors, metaproviders, JS/HLS/crypto helpers (`com.lagradost.api`) | KMP (`android`, `jvm`, `web`) with ABI validation | 177 |
| `:shared` | Shared Compose Multiplatform UI & settings (`com.lagradost.cloudstream4`) | KMP + Compose Multiplatform + Ktor Client + Coil3/Ktor3 | 71 |
| `:desktopApp` | Experimental JVM desktop entry point | Compose Desktop | 1 |
| `:docs` | Dokka API documentation module | Gradle/Dokka | — |

### Build Configuration Snapshot (`gradle/libs.versions.toml`, `gradle.properties`, `app/build.gradle.kts`)
- **AGP:** `9.5.3` | **Kotlin:** `2.4.0` | **Compose Multiplatform:** `1.12.0`
- **SDKs:** `minSdk = 23`, `targetSdk = 36`, `compileSdk = 37`, `jvmTarget = 11`, `jdkToolchain = 17`
- **Release build flags:**
  - `isMinifyEnabled = false`
  - `isShrinkResources = false`
  - `app/proguard-rules.pro` contains only template comments (no keep rules yet)
- **Packaging:** `jniLibs.useLegacyPackaging = true` (explicitly commented in `app/build.gradle.kts:208-209`: reduces APK size, slightly increases startup time)
- **Gradle flags:** `org.gradle.caching=true`, `org.gradle.configuration-cache=true`, `org.gradle.parallel=true` is **commented out**
- **Profiling readiness:** `<profileable android:shell="true" />` is already declared in `app/src/main/AndroidManifest.xml:99-101`

---

## 2. Core Execution Flows

### 2.1 App Startup Flow
```text
CloudStreamApp.attachBaseContext()
  └─ sets WeakReference<Context> + com.lagradost.api.setContext()
CloudStreamApp.onCreate()
  └─ registers ExceptionHandler (writes last_error file on crash)
  └─ sets AppDebug.isDebug = BuildConfig.DEBUG
  (Coil ImageLoader is deferred via SingletonImageLoader.Factory)

AccountSelectActivity2.onCreate()  [LAUNCHER]
  ├─ CommonActivity.init(this) + loadThemes(this)
  ├─ Reads DataStoreHelper.accounts + AppSettings(this).security.skipAccountSelection
  ├─ Fast path: if single account & no PIN (or skip enabled) → navigates directly to MainActivity BEFORE calling setContent (skips Compose)
  └─ Multi-account/PIN path: optional BiometricPrompt + Compose AccountScreen

MainActivity.onCreate()
  ├─ Synchronous: app.initClient(this, ignoreSSL=false)          [Conscrypt + OkHttpClient + 50MB Cache]
  ├─ Synchronous: insecureApp.initClient(this, ignoreSSL=true)   [Conscrypt + OkHttpClient + 50MB Cache]
  ├─ Synchronous: setLastError(), loadThemes(), updateLocale(), updateTv()
  ├─ Synchronous: CastContext.getSharedInstance(this)
  ├─ Synchronous (on version bump): backup(this) + PluginManager.deleteAllOatFiles(this)
  ├─ Synchronous: ActivityMainBinding / ActivityMainTvBinding inflation
  ├─ Synchronous: composeView.setContent { MainActivityScreen.Content() }
  ├─ Synchronous: SearchResultBuilder.updateCache(this)
  ├─ Async (main): checkGithubConnectivity() if jsdelivr_proxy_key is null
  ├─ Async (ioSafe): SafeFile.check(this)
  ├─ Async (ioSafe): initAll() + apis = allProviders.distinctBy { it }
  └─ Async (ioSafe):
       1. loadSinglePlugin(homeApi) → mainPluginsLoadedEvent
       2. In parallel:
            a. updateAllOnlinePluginsAndLoadThem()  (or loadAllOnlinePlugins())
            b. loadAllLocalPlugins()
```

### 2.2 Repository & Extension Discovery Flow
- `RepositoryManager.getRepoPlugins()` fetches repository manifest JSON (`cacheTime = 15m`), then fans out via `amap` to fetch all `pluginLists` URLs and parses `Array<SitePlugin>`.
- `PluginManager.___DO_NOT_CALL_FROM_A_PLUGIN_updateAllOnlinePluginsAndLoadThem()`:
  1. Calls `loadAllOnlinePlugins()` → `getPluginsOnline().toList().amap { loadPlugin(...) }`.
  2. Each `loadPlugin()`: sets read-only, creates a `PathClassLoader`, reads `manifest.json`, parses JSON, instantiates `BasePlugin` via reflection, calls `setPluginData()` (mutex-locked read-modify-write of entire `PLUGINS_KEY` JSON array in `SharedPreferences`), optionally creates `AssetManager`/`Resources`, registers plugin maps, and calls `plugin.load(context)`.
  3. Fetches all online repo manifests in parallel via `amap`.
  4. Matches installed vs remote plugins, downloads/reloads outdated plugins via `downloadPluginToFile()` (streams to temp file, optional SHA-256 verification, atomic move).
  5. Fires `afterPluginsLoadedEvent`.

### 2.3 Home Screen Loading Flow
- `HomeViewModel` listens to `mainPluginsLoadedEvent`, `afterPluginsLoadedEvent`, `bookmarksUpdatedEvent`, `reloadHomeEvent`, `reloadAccountEvent`.
- `load(api)`:
  - Calls `repo.getMainPage(1, null)`.
  - Populates `expandable` map (wrapped in `CopyOnWriteArrayList` per section).
  - Selects random items, calls `updatePreviewResponses(..., size = 3)` which fetches full `repo.load(url)` for 3 random items **in parallel** before posting `_preview` and `_page`.
- `getResumeWatching()`: reads all resume state IDs from `SharedPreferences`, then individually reads `lastWatched`, `DOWNLOAD_HEADER_CACHE` (with fallback to `DOWNLOAD_HEADER_CACHE_BACKUP`), and `viewPos` for each item.
- `loadStoredData()`: reads all watch state IDs from `SharedPreferences`, individually reads `resultWatchState` for each ID, filters, then individually reads `bookmarkedData` for each match.

### 2.4 Search Flow
- `SearchViewModel.search()` writes a `SearchHistoryItem` to `SharedPreferences`, clears state, then runs `repos.filter { ... }.amap { a.search(query, 1) }` concurrently across **all** selected/enabled providers with **no concurrency cap**.
- On each provider completion, mutates the shared `expandableSearches` `MutableMap` and posts it to `_currentSearch`.
- At completion, interleaves results round-robin via `bundleSearch()` and posts to `_searchResponse`.
- Suggestions are debounced at `300ms` via `suggestionJob?.cancel()` + `delay(300)`.

### 2.5 Persistence Layer (`DataStore.kt`)
- Single `SharedPreferences` XML file: `rebuild_preference`.
- All structured records (bookmarks, watch history, view positions, download headers/episodes, repos, plugins, search history, accounts) are stored as JSON strings using `AppUtils.toJsonLiteral()` / `AppUtils.parseJson()`.
- `AppUtils` prefers `kotlinx.serialization` and falls back to Jackson (`mapper`) for non-`@Serializable` or failing types.
- `Editor.apply()` calls `editor.apply()` followed immediately by **`System.gc()`** (`DataStore.kt:85`).

### 2.6 Networking Layer
- `RequestsHelper.buildDefaultClient(context, ignoreSSL)`:
  - Calls `Security.insertProviderAt(Conscrypt.newProvider(), 1)` on every invocation.
  - Creates a new `OkHttpClient` with a `50 MiB` `Cache(File(context.cacheDir, "http_cache"), ...)`.
  - Optionally attaches a DoH DNS resolver based on user preference.
- **3 separate `OkHttpClient` instances** are created via `buildDefaultClient`: `app`, `insecureApp`, and Coil's `OkHttpNetworkFetcherFactory`. All 3 point to the exact same `context.cacheDir/http_cache` directory.
- `:shared` additionally pulls in `ktor-client-android` and `coil-network-ktor3`.

### 2.7 Image Loading Layer (`ImageModuleCoil.kt`)
- Uses Coil 3 (`3.3.0`) initialized lazily via `SingletonImageLoader.Factory` in `CloudStreamApp`.
- `crossfade(200)`, `allowHardware(SDK_INT >= 28 && !isBrokenHardware)`.
- `MemoryCache`: `maxSizePercent(0.1)` with **`strongReferencesEnabled(false)`**.
- `DiskCache`: `cs3_image_cache`, `512 MiB` / `4%` of storage.
- `OkHttpNetworkFetcherFactory` calls `buildDefaultClient(context)` lazily.

### 2.8 Media Extraction & Player Initialization (`RepoLinkGenerator.kt`, `CS3IPlayer.kt`)
- `RepoLinkGenerator` maintains an in-memory `HashMap<Pair<String, Int>, Cache>` with a 20-minute TTL and deduplicates link/subtitle URLs via `ConcurrentHashMap.newKeySet()`.
- `CS3IPlayer` wraps Media3 `ExoPlayer` (`1.11.1`), NextLib FFmpeg extensions (`1.11.1-0.19.0`), optional `libass` subtitle rendering, and optional `DynamicRangeCompressor`.
- Network source selection:
  - Uses `CronetEngine` (Brotli + HTTP/2 + QUIC) when available, wiping `cacheDir/CronetEngine` on every engine creation and passing a fresh `Executors.newSingleThreadExecutor()` per `createVideoSource()` call.
  - Falls back to `OkHttpDataSource.Factory(app.baseClient)`.
- On-disk media cache: `SimpleCache` in `cacheDir/exoplayer` (marked for deletion on exit).
- `DefaultLoadControl`: `backBuffer(30000, true)` and `targetBufferBytes` driven directly by `cacheSize` (up to `Int.MAX_VALUE`).

---

## 3. Extension Compatibility Constraints (Non-Negotiable)

The following APIs/dependencies are part of the public or runtime extension contract and **must not** be broken:
- `library` ABI surface (validated via Kotlin `abiValidation`, `library/api/jvm/library.api`).
- `MainAPI`, `ExtractorApi`, `BasePlugin`, `AcraApplication` (deprecated bridge), `AppUtils.parseJson` (inlined in extensions!).
- Legacy/transitional dependencies kept explicitly for extensions (`app/build.gradle.kts:281-284`, `gradle/libs.versions.toml:13,22,51`):
  - `jackson-module-kotlin:2.13.1` (pinned for `minSdk < 26`)
  - `gson:2.11.0`
  - `me.xdrop:fuzzywuzzy:1.4.0`
  - `rhino:1.8.1` (pinned for `minSdk < 26`)
  - `conscrypt-android:2.5.2` (pinned due to 2.5.3 crash)
  - `jsoup:1.22.1`

---

## 4. Target Hardware Profile (Connected Device)

Observed via `adb shell` (read-only):
- **Device:** Xiaomi Redmi 6A (`cactus`)
- **OS:** Android 9 (API 28)
- **ABI:** `armeabi-v7a,armeabi` (32-bit ARM)
- **RAM:** `1,854,476 kB` (~1.81 GB total, ~841 MB available at idle)

This makes memory efficiency, GC pause reduction, bounded concurrency, and avoiding extra native bloat critical priorities.
