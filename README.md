# Deal or Force — Android Client (PortAlpha 0.8.7.3 · Thin-Shell)

Чистый мобильный клиент **Deal or Force** (**PortAlpha 0.8.7.3**, `versionCode=13`) на **Godot 4.8 .NET (`net10.0`)** с разделяемым чистым C#-ядром симуляции.  
A clean, standalone **Godot 4.8 .NET (`net10.0`)** thin-shell Android client for **Deal or Force** (**PortAlpha 0.8.7.3**, `versionCode=13`) sharing the deterministic pure-C# simulation and mobile platform core with the main desktop repository.

---

## Архитектура / Architecture (Variant B)

Вместо форка всей симуляции и неминуемого рассинхрона между ПК и Android этот репозиторий содержит **только мобильную оболочку** (`project.godot` под `mobile` Vulkan/GLES3, `ETC2/ASTC`, нулевые десктопные/редакторские GDExtension-аддоны, Android-пресеты и мобильный UI), а симуляция и платформенный слой подключаются напрямую из основного репозитория через MSBuild-свойство `$(DoFCoreDir)`:

1. **Явный параметр / Explicit override**: `-p:DoFCoreDir=<path>` или переменная окружения `DOF_CORE_DIR`.
2. **Git-подмодуль / Standalone CI**: `./core` (`git submodule add <url> core`).
3. **Локальная разработка / Local workstation**: соседний каталог `../deal-or-force-godot-4-8` (используется автоматически, если `./core` не инициализирован).

### Что подключается из ядра / Shared Core Links
- `Scripts/Simulation/**/*.cs` + `Scripts/Rules/DealOrForce.Rules.fsproj` (100% детерминированная симуляция без зависимостей от Godot и с чистым C#-фолбэком для `dof_kernels`).
- `Scripts/Platform/PlatformProfile.cs` — форм-фактор (`Desktop` / `AndroidPhone` / `AndroidTablet`), `SafeAreaInsets`, `UiScaleFactor`, минимальные тач-цели `44–48dp`, `PlatformGraphicsTier` и защитные флаги (`IsSteamSupported`, `IsDesktopFileDialogSupported`, `IsExternalWorkerModSupported`).
- `Scripts/Platform/TouchGestureMath.cs` — детерминированный конечный автомат мультитач-жестов (1-пальцевый пан с инерцией, 2-пальцевый pinch-to-zoom, 2-пальцевый наклон/поворот 3D-глобуса, тап vs долгое нажатие как ПКМ, `PostPinchGrace`).
- `Scripts/Platform/GodotPlatformBridge.cs`, `Scripts/Input/TouchCameraAdapter.cs`, `Scripts/GamePaths.cs`.

### Мобильные настройки / Mobile Guardrails
- **Renderer**: Forward Mobile (`mobile`, Vulkan) с поддержкой GLES 3 (`PackedMapShader`, 12 texture units <= 16).
- **GC & Trimming**: `<ServerGarbageCollection>false</ServerGarbageCollection>` (Workstation GC для 4–6 ГБ устройств), `<ConcurrentGarbageCollection>true</ConcurrentGarbageCollection>`, `<PublishTrimmed>false</PublishTrimmed>` (безопасный F#/JSON/BDF3 round-trip). `<RunAOTCompilation>` не включается в `.csproj`: эмпирическая проверка на `Godot.NET.Sdk/4.8.0-beta.3` + prebuilt Mono templates (`net10.0`, без установленного `android` workload) показала, что `-p:RunAOTCompilation=true` (включая `-r android-arm64`) не генерирует `.so`/`.aotdata`, оставляя JIT/TieredCompilation на `libmonosgen-2.0.so`.
- **Native Rust SIMD (`libdof_kernels.so`)**: `Tools/sync-core.ps1` копирует `native_libs/{arm64-v8a,x86_64}/libdof_kernels.so` (собираются из `$(DoFCoreDir)\Tools\build-native-kernels.ps1`), а `Tools/ApkZipTool` + `Tools/build-apk.ps1` упаковывают `lib/<abi>/libdof_kernels.so` в APK в режиме `STORED(0)` и выравнивают по 16 КБ (`zipalign -f -P 16 4`).
- **Zero Desktop Addons**: без `fennara`, `ziva_agent`, `godotsteam`, `godot_mcp`, `limboai`, Windows-only `luau`.

---

## Быстрый старт / Quick Start

```powershell
# 1. Проверить связь с чистым C#-ядром / Verify shared core link
powershell -ExecutionPolicy Bypass -File Tools\sync-core.ps1

# 2. Собрать управляемый проект / Build C# assembly (isolated obj/bin)
$env:PATH = "C:\Program Files\dotnet;$env:PATH"
dotnet build DealOrForceAndroid.csproj

# 3. Проверить готовность Android SDK/JDK/шаблонов / Dry-run APK preflight
powershell -ExecutionPolicy Bypass -File Tools\build-apk.ps1 -DryRun

# 4. Собрать Debug APK и установить на телефон по USB / Build & install Debug APK
powershell -ExecutionPolicy Bypass -File Tools\build-apk.ps1 -Godot "<path-to-Godot-4.8-beta3-mono.exe>" -Install -Launch
```

### Подключение `core` как git-подмодуля / Adding `core` Submodule
```powershell
powershell -ExecutionPolicy Bypass -File Tools\sync-core.ps1 -InitSubmoduleUrl https://github.com/<org>/deal-or-force-godot-4-8.git
```

### Предварительные требования для сборки APK / Prerequisites for APK Export
- **JDK 17** (`Microsoft OpenJDK 17`; `Tools/build-apk.ps1` автоматически ставит его в `PATH` раньше JDK 25+).
- **Android SDK**: `platform-tools`, `build-tools;35.0.1`, `platforms;android-35` (и опционально `ndk;28.1.13356709`, `cmake;3.10.2.4988404`), переменная `ANDROID_HOME`.
- **Godot 4.8.beta3.mono** + установленные Android Export Templates (`%APPDATA%\Godot\export_templates\4.8.beta3.mono`).
- **.NET Android Workload**: `"C:\Program Files\dotnet\dotnet.exe" workload install android`.
