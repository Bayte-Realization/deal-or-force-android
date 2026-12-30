# Deal or Force — Android (PortAlpha 0.12.4.4)

Проект Android для Godot 4.8-stable .NET и .NET 10. Пресеты указывают `versionCode` 52. Перед отправкой в магазин сверьте код с последним занятым номером. Симуляция, данные и интерфейс живут в [основном репозитории](https://github.com/Bayte-Realization/deal-or-force) в ветке `PortAlpha`. В этом проекте находятся загрузчик, настройки телефона и экспорт.

The Android shell targets Godot 4.8-stable .NET and .NET 10. The presets use `versionCode` 52. Check it against the most recent Play upload before submitting a release. The [core project](https://github.com/Bayte-Realization/deal-or-force) contains the game, campaign data and interface on `PortAlpha`.

### Первый кадр / First frame

При запуске с погашенным экраном движок может потерять поверхность ещё до первого кадра. Оболочка откладывает присоединение игрового экрана до возврата в активное окно. При обычном запуске Godot получает своё представление сразу. Эта логика касается только первого открытия окна. Она не участвует в проверке покупок или пробного доступа.

If Android starts the game while the display sleeps, the first surface can disappear during startup. The shell defers attaching the engine view until the activity resumes in a visible, interactive window. On a normal start it returns the engine view immediately. Purchase and trial handling stay outside this hook.

Экспорт APK и AAB использует Gradle и шаблон `android_source.zip` для этой версии движка. Скрипт сохраняет существующую папку `android/build` при несовпадении версии. Проверить совместимость шаблона можно без подключения телефона.

Both APK and AAB use Gradle and the matching `android_source.zip`. A conflicting `android/build` is preserved. To test the template without a device, run

```powershell
pwsh -NoProfile -File Tools/SurfaceGate/Test-FirstSurface.ps1
```

---

## Как устроено / How it is built

Вместо форка симуляции и неизбежного расхождения ПК и Android этот репозиторий — **тонкая оболочка**: `project.godot` для телефона (`gl_compatibility`, GLES 3, текстуры ETC2/ASTC, без настольных и редакторских аддонов) и пресеты экспорта. Код игры подключается из основного репозитория через свойство MSBuild `$(DoFCoreDir)`:
Instead of a fork of the simulation and the drift between PC and Android that would follow, this repository is a **thin shell**: a phone `project.godot` (`gl_compatibility`, GLES 3, ETC2/ASTC textures, no desktop or editor add-ons) and the export presets. The game's code comes from the main repository through the MSBuild property `$(DoFCoreDir)`:

1. **Явно / Explicit:** `-p:DoFCoreDir=<path>`, переменная `DOF_CORE_DIR` или параметр `-CoreDir` скриптов. / `-p:DoFCoreDir=<path>`, the `DOF_CORE_DIR` variable or the scripts' `-CoreDir` parameter.
2. **Подмодуль / Submodule:** `./core` (`git submodule add https://github.com/Bayte-Realization/deal-or-force.git core`).
3. **Соседняя папка / Sibling folder:** `../deal-or-force-godot-4-8`, если `./core` не инициализирован. / used when `./core` is not initialised.

`Tools/sync-core.ps1` переносит из ядра `Scripts/`, сцены `Scenes/*.tscn` и ресурсы `game/{gfx,fonts,shaders,sound}` и собирает `android_game_fs.zip` для быстрой первой распаковки на телефоне; всё перенесённое в git не попадает.
`Tools/sync-core.ps1` mirrors the core's `Scripts/`, the scenes `Scenes/*.tscn` and the resources `game/{gfx,fonts,shaders,sound}`, and builds `android_game_fs.zip` for a fast first unpacking on the phone; nothing it mirrors is committed.

### Что важно для телефона / What matters on a phone
- **Отрисовка / Renderer:** `gl_compatibility` (GLES 3); упакованный шейдер карты укладывается в 12 текстурных блоков из 16. / the packed map shader fits 12 texture units of 16.
- **Память / Memory:** Workstation GC с конкурентной сборкой для устройств на 4–6 ГБ, `PublishTrimmed=false` (F#, JSON и сохранения проходят туда и обратно без потерь). / Workstation GC with concurrent collection for 4–6 GB devices; `PublishTrimmed=false` so F#, JSON and saves round-trip.
- **Нативные ядра / Native kernels:** `libdof_kernels.so` (Rust, NEON) для `arm64-v8a` кладётся в APK несжатым и выровненным по 16 КБ (`Tools/ApkZipTool`); без него игра считает то же самое на C#. / packed stored and 16 KB-aligned; without it the game computes the same in C#.
- **Только arm64 / arm64 only:** `arm64-v8a`; бандл для Google Play — `minSdk` 24, `targetSdk` 36. / the Google Play bundle targets `minSdk` 24, `targetSdk` 36.

---

## Сборка / Building

```powershell
# Проверка окружения без сборки / Preflight without building
powershell -ExecutionPolicy Bypass -File Tools\build-apk.ps1 -DryRun

# APK из соседней папки игры: CoreCLR — последний шаг / APK from the sibling game folder: CoreCLR is its last step
powershell -ExecutionPolicy Bypass -File Tools\build-apk.ps1 -Godot "<Godot_v4.8-stable_mono_win64.exe>" -CoreDir "<path to deal-or-force>"
```

- Результат / Output: `build\android\DealOrForce-release.apk` (CoreCLR) и рядом `DealOrForce-mono.apk`. `-Mono` оставляет среду выполнения движка; `-Install -Launch` ставит отладочную сборку по USB. / `-Mono` keeps the engine's own runtime; `-Install -Launch` installs a debug build over USB.
- **Google Play:** `Tools\build-play.ps1 -CoreDir "<path to deal-or-force>"` собирает AAB, подписанный ключом загрузки (`Tools\make-upload-key.ps1` создаёт ключ один раз). Скрипт спрашивает пароль сам и нигде его не хранит. / builds the AAB signed with the upload key (`Tools\make-upload-key.ps1` makes it once). The script asks for the password itself and keeps it nowhere.
- **Тестовые копии / Test copies:** `python Tools/CoreClrAndroid/build.py <apk> <out> --package <id> --label "<name>"` в основном репозитории делает копию APK под другим именем пакета, чтобы ставить её рядом и не трогать сохранения основного приложения. / in the main repository makes a copy of the APK under another package name, installed beside the main app without touching its saves.
- **itch.io** — `Tools\build-apk.ps1 -Itch -CoreDir "<path to deal-or-force>"`. Используйте свежую папку сборки версии 0.12.4.4 или новее. Получится `build\android\DealOrForce-itch-unsigned.apk` для `com.bayterealization.dofitchfull`. Подпишите его отдельным ключом itch.io. Храните ключ и резервную копию вне репозитория. Пользователю понадобится перенести сохранения из предыдущего приложения вручную.
- The itch.io build uses a separate application ID. Run the same command in a fresh build directory. Use the same dedicated signing key for every itch.io update. Verify the signed APK with `apksigner verify --verbose --print-certs` before distribution. The unsigned file is an intermediate artifact.

### Что нужно / Prerequisites
- **JDK 17** (`build-apk.ps1` ставит его в `PATH` раньше JDK 25+ / puts it ahead of JDK 25+ on `PATH`).
- **Android SDK:** `platform-tools`, `build-tools` (36.1.0 или новее / or newer), `platforms;android-36`, переменная `ANDROID_HOME`.
- **Godot 4.8 .NET** и его шаблоны экспорта для Android (`%APPDATA%\Godot\export_templates\4.8.stable.mono`). / and its Android export templates.
- **.NET SDK 10** и Python 3 (для шага CoreCLR / for the CoreCLR step); `crossgen2` из NuGet `microsoft.netcore.app.crossgen2.win-x64` той же версии, что и среда выполнения (`-Crossgen2` или `DOF_CROSSGEN2`). / of the runtime's version.

Лицензия — [GNU GPL v3 или более поздняя](LICENSE), та же, что у игры в основном репозитории. / Licence: [GNU GPL v3 or later](LICENSE), the same as the game's in the main repository.
