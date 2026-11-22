using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Threading;
using System.Threading.Tasks;
using DealOrForce.Platform;
using Godot;

namespace DealOrForce.AndroidShell;

/// <summary>
/// Primary Android entrypoint (<c>res://Scenes/AndroidBoot.tscn</c>).
/// Anchors <see cref="AppContext.BaseDirectory"/> to the writable Android sandbox (<c>user://</c>),
/// extracts the version-stamped <c>res://android_game_fs.zip</c> once into <c>user://game/</c>
/// using streaming I/O (safe on 4-6 GB phones), and transitions smoothly into the real
/// <c>res://Scenes/MainMenu.tscn</c> -> 2024 Campaign!
/// </summary>
public partial class AndroidBootEntry : Control
{
    private const string MainMenuScenePath = "res://Scenes/MainMenu.tscn";
    private const string DiagnosticShellScenePath = "res://Scenes/AndroidShell.tscn";
    private const string DataZipResPath = "res://android_game_fs.zip";
    private const string DataVersionResPath = "res://android_game_fs.version";
    private const string StampFileName = ".android_pack_version";
    private const string ManifestFileName = ".android_pack_manifest";

    private readonly record struct ZipExtractItem(int EntryIndex, string FullName, string DestPath, string Signature);

    private MarginContainer _safeMargin;
    private Label _titleLabel;
    private Label _statusLabel;
    private ProgressBar _progressBar;
    private Label _detailLabel;
    private Button _retryButton;
    private Button _diagButton;

    private volatile int _extractedFiles;
    private volatile int _totalFiles;
    private volatile string _phaseText = "Initializing Android environment...";
    private volatile bool _extractionDone;
    private volatile bool _extractionSucceeded;
    private volatile string _extractionError = "";
    private bool _transitioning;

    public override void _Ready()
    {
        WarmThreadPool();
        ApplyMobileViewportAndFpsGuards();
        var profile = GodotPlatformBridge.Refresh(GetViewportRect().Size.Y);
        AnchorAndroidFileSystem();
        GD.Print(GodotPlatformBridge.DescribeRuntimeSummary());

        BuildBootUi(profile);
        ApplySafeArea();
        StartBootstrap();
    }

    private void ApplyMobileViewportAndFpsGuards()
    {
        try
        {
            var vp = GetViewport();
            if (vp is not null) vp.PhysicsObjectPicking = false;
            // Prevent 120 Hz phones from thermal-throttling while keeping 60 FPS smooth on Android/BlueStacks.
            if ((OS.HasFeature("mobile") || OS.GetName() is "Android" or "iOS") &&
                (Engine.MaxFps == 0 || Engine.MaxFps > 60))
            {
                Engine.MaxFps = 60;
            }
        }
        catch (Exception ex)
        {
            GD.PushWarning($"[android-boot] Viewport/FPS guard warning: {ex.Message}");
        }
    }

    private static void WarmThreadPool()
    {
        try
        {
            // Avoid 500 ms CLR ThreadPool hill-climbing ramp-up stalls during Parallel.For on Android/BlueStacks.
            var target = Math.Clamp(System.Environment.ProcessorCount, 2, 8);
            ThreadPool.GetMinThreads(out var curWorker, out var curIo);
            if (curWorker < target || curIo < target)
                ThreadPool.SetMinThreads(Math.Max(curWorker, target), Math.Max(curIo, target));
        }
        catch (Exception ex)
        {
            GD.PushWarning($"[android-boot] ThreadPool warm warning: {ex.Message}");
        }
    }

    public override void _Notification(int what)
    {
        if (what == NotificationResized && _safeMargin is not null)
        {
            GodotPlatformBridge.Refresh(GetViewportRect().Size.Y);
            ApplySafeArea();
        }
    }

    public override void _Process(double delta)
    {
        if (_transitioning) return;

        if (_progressBar is not null && _totalFiles > 0)
        {
            _progressBar.MaxValue = _totalFiles;
            _progressBar.Value = _extractedFiles;
        }
        if (_statusLabel is not null)
        {
            _statusLabel.Text = _phaseText;
        }
        if (_detailLabel is not null && _totalFiles > 0 && !_extractionDone)
        {
            var pct = Math.Clamp(100.0 * _extractedFiles / Math.Max(1, _totalFiles), 0.0, 100.0);
            _detailLabel.Text = string.Create(CultureInfo.InvariantCulture,
                $"{_extractedFiles} / {_totalFiles} files ({pct:0}%)");
        }

        if (_extractionDone)
        {
            if (_extractionSucceeded)
            {
                _transitioning = true;
                if (_statusLabel is not null) _statusLabel.Text = "Launching Deal or Force...";
                if (_progressBar is not null)
                {
                    _progressBar.MaxValue = 100;
                    _progressBar.Value = 100;
                }
                CallDeferred(nameof(LaunchMainMenu));
            }
            else if (_retryButton is not null && !_retryButton.Visible)
            {
                _retryButton.Visible = true;
                if (_detailLabel is not null) _detailLabel.Text = _extractionError;
            }
        }
    }

    private void LaunchMainMenu()
    {
        if (!ResourceLoader.Exists(MainMenuScenePath))
        {
            _transitioning = false;
            _extractionSucceeded = false;
            _extractionError = $"Missing {MainMenuScenePath}; run Tools/sync-core.ps1 before export.";
            if (_detailLabel is not null) _detailLabel.Text = _extractionError;
            if (_retryButton is not null) _retryButton.Visible = true;
            return;
        }
        try
        {
            // Prime audio buses & catalogs after user://game/ is ready so MainMenu & Campaign
            // immediately play music and SFX at configured non-zero volumes on Android.
            if (AudioServer.BusCount > 0)
            {
                AudioServer.SetBusMute(0, false);
                AudioServer.SetBusVolumeDb(0, 0f);
            }
            DealOrForce.Simulation.SettingsCatalog.ResetCatalog();
            var masterVol = DealOrForce.Simulation.SettingsCatalog.Number("volume_master");
            var musicVol = DealOrForce.Simulation.SettingsCatalog.Number("volume_music");
            var sfxVol = DealOrForce.Simulation.SettingsCatalog.Number("volume_effects");
            DealOrForce.Simulation.SoundCatalog.Load();
            DealOrForce.Simulation.MusicCatalog.Load();
            GD.Print($"[android-audio] music_tracks={DealOrForce.Simulation.MusicCatalog.Count} " +
                     $"sound_cues={DealOrForce.Simulation.SoundCatalog.Count} " +
                     $"vol=({masterVol:0.00},{musicVol:0.00},{sfxVol:0.00}) " +
                     $"bus_count={AudioServer.BusCount} master_mute={(AudioServer.BusCount > 0 && AudioServer.IsBusMute(0))}");
        }
        catch (Exception ex)
        {
            GD.PushWarning($"[android-audio] Audio catalog prime warning: {ex.Message}");
        }
        var err = GetTree().ChangeSceneToFile(MainMenuScenePath);
        if (err != Error.Ok)
        {
            _transitioning = false;
            _extractionSucceeded = false;
            _extractionError = $"ChangeSceneToFile({MainMenuScenePath}) returned {err}.";
            if (_detailLabel is not null) _detailLabel.Text = _extractionError;
            if (_retryButton is not null) _retryButton.Visible = true;
        }
    }

    private void StartBootstrap()
    {
        _extractionDone = false;
        _extractionSucceeded = false;
        _extractionError = "";
        _extractedFiles = 0;
        _totalFiles = 0;
        if (_retryButton is not null) _retryButton.Visible = false;

        var writableRoot = AnchorAndroidFileSystem();
        var gameDir = Path.Combine(writableRoot, "game");
        var stampPath = Path.Combine(gameDir, StampFileName);
        var expectedVersion = Godot.FileAccess.FileExists(DataVersionResPath)
            ? Godot.FileAccess.GetFileAsString(DataVersionResPath).Trim()
            : "dev";

        // Fast path (< 5 ms): already extracted for this build version!
        var fastSw = Stopwatch.StartNew();
        if (File.Exists(stampPath) &&
            File.Exists(Path.Combine(gameDir, "map_data", "definition.csv")) &&
            File.Exists(Path.Combine(gameDir, "map_data", "provinces.png")) &&
            File.Exists(Path.Combine(gameDir, "map_data", "compiled.json")) &&
            string.Equals(File.ReadAllText(stampPath).Trim(), expectedVersion, StringComparison.Ordinal))
        {
            LogBootCachePresence(gameDir, fastSkip: true, fastSw.ElapsedMilliseconds);
            _phaseText = "Game data ready. Starting...";
            _extractionSucceeded = true;
            _extractionDone = true;
            return;
        }

        if (!Godot.FileAccess.FileExists(DataZipResPath))
        {
            // Desktop editor/dev fallback if running straight out of a tree with game/ already on disk
            if (Directory.Exists(gameDir) && File.Exists(Path.Combine(gameDir, "map_data", "definition.csv")))
            {
                _phaseText = "Using local game/ data...";
                _extractionSucceeded = true;
                _extractionDone = true;
                return;
            }
            _phaseText = "Android game data archive not found";
            _extractionError = $"Missing {DataZipResPath}. Run Tools/sync-core.ps1 before building the APK.";
            _extractionSucceeded = false;
            _extractionDone = true;
            return;
        }

        // Stream res://android_game_fs.zip to a temp file in user:// on the main thread?
        // Godot FileAccess is thread-safe for reading distinct files; stream in 1 MB chunks on a worker task.
        _phaseText = "First launch: preparing world data...";
        Task.Run(() => ExtractPackWorker(writableRoot, gameDir, stampPath, expectedVersion));
    }

    private void ExtractPackWorker(string writableRoot, string gameDir, string stampPath, string expectedVersion)
    {
        var tempZip = Path.Combine(writableRoot, ".android_game_fs.tmp.zip");
        var manifestPath = Path.Combine(gameDir, ManifestFileName);
        var totalSw = Stopwatch.StartNew();
        long stagedMs = 0;
        long totalBytes = 0;
        try
        {
            Directory.CreateDirectory(writableRoot);
            Directory.CreateDirectory(gameDir);
            _phaseText = "First launch: staging data archive...";

            var stageSw = Stopwatch.StartNew();
            using (var src = Godot.FileAccess.Open(DataZipResPath, Godot.FileAccess.ModeFlags.Read))
            {
                if (src is null)
                    throw new IOException($"Godot.FileAccess.Open({DataZipResPath}) failed: {Godot.FileAccess.GetOpenError()}");

                totalBytes = (long)src.GetLength();
                // 4 MB bulk chunks reduce Godot/JNI boundary crossings 4x while staying low-RAM on 4 GB phones.
                const int chunkSize = 4 * 1024 * 1024;
                long copied = 0;
                using var dst = new FileStream(tempZip, FileMode.Create, System.IO.FileAccess.Write, FileShare.None, 1024 * 1024);
                while (copied < totalBytes)
                {
                    var toRead = (int)Math.Min(chunkSize, totalBytes - copied);
                    var buffer = src.GetBuffer(toRead);
                    if (buffer is null || buffer.Length == 0) break;
                    dst.Write(buffer, 0, buffer.Length);
                    copied += buffer.Length;
                }
            }
            stagedMs = stageSw.ElapsedMilliseconds;

            // Load previous incremental manifest (FullName -> Length:Crc32) so upgrades skip unchanged files!
            var previousManifest = LoadPackManifest(manifestPath);
            if (File.Exists(stampPath))
            {
                try { File.Delete(stampPath); } catch { }
            }

            _phaseText = "Unpacking world map & data...";
            var unpackSw = Stopwatch.StartNew();
            var fullGameRoot = Path.GetFullPath(gameDir) + Path.DirectorySeparatorChar;
            var createdDirs = new HashSet<string>(StringComparer.Ordinal) { Path.GetFullPath(gameDir) };
            var newManifestLines = new List<string>(6400);
            var toExtract = new List<ZipExtractItem>(6400);
            var skippedFiles = 0;

            using (var indexArchive = ZipFile.OpenRead(tempZip))
            {
                var entryCount = indexArchive.Entries.Count;
                for (var i = 0; i < entryCount; i++)
                {
                    var entry = indexArchive.Entries[i];
                    if (string.IsNullOrEmpty(entry.Name))
                        continue;

                    var rel = entry.FullName.Replace('/', Path.DirectorySeparatorChar).TrimStart(Path.DirectorySeparatorChar);
                    var destPath = Path.GetFullPath(Path.Combine(gameDir, rel));
                    if (!destPath.StartsWith(fullGameRoot, StringComparison.Ordinal))
                        continue;

                    var sig = string.Create(CultureInfo.InvariantCulture, $"{entry.Length:X}:{entry.Crc32:X8}");
                    newManifestLines.Add(entry.FullName + "\t" + sig);

                    if (previousManifest.TryGetValue(entry.FullName, out var prevSig) &&
                        string.Equals(prevSig, sig, StringComparison.Ordinal) &&
                        File.Exists(destPath) &&
                        new FileInfo(destPath).Length == entry.Length)
                    {
                        skippedFiles++;
                        continue;
                    }

                    var parent = Path.GetDirectoryName(destPath);
                    if (!string.IsNullOrEmpty(parent) && createdDirs.Add(parent))
                        Directory.CreateDirectory(parent);

                    toExtract.Add(new ZipExtractItem(i, entry.FullName, destPath, sig));
                }
            }

            var totalWork = toExtract.Count + skippedFiles;
            _totalFiles = Math.Max(1, totalWork);
            Interlocked.Exchange(ref _extractedFiles, skippedFiles);

            // 4-thread parallel extraction: each worker opens its own read-only FileStream + ZipArchive
            // and extracts strictly disjoint round-robin entry indices into distinct target paths (0 locks/races).
            var workerCount = toExtract.Count < 32
                ? 1
                : Math.Clamp(System.Environment.ProcessorCount, 1, 4);

            if (toExtract.Count > 0)
            {
                if (workerCount == 1)
                {
                    ExtractSliceWorker(tempZip, toExtract, workerIndex: 0, workerCount: 1);
                }
                else
                {
                    var tasks = new Task[workerCount];
                    for (var w = 0; w < workerCount; w++)
                    {
                        var workerId = w;
                        tasks[w] = Task.Run(() => ExtractSliceWorker(tempZip, toExtract, workerId, workerCount));
                    }
                    Task.WaitAll(tasks);
                }
            }

            Interlocked.Exchange(ref _extractedFiles, totalWork);
            WritePackManifestAtomically(manifestPath, newManifestLines);
            File.WriteAllText(stampPath, expectedVersion);
            GD.Print($"[android-boot] workers={workerCount} extracted={toExtract.Count} skipped={skippedFiles} " +
                     $"dirs={createdDirs.Count} archive_mb={totalBytes / (1024.0 * 1024.0):0.1} " +
                     $"staged_ms={stagedMs} unpack_ms={unpackSw.ElapsedMilliseconds} total_ms={totalSw.ElapsedMilliseconds}");
            LogBootCachePresence(gameDir, fastSkip: false, totalSw.ElapsedMilliseconds);
            _phaseText = "World data ready!";
            _extractionSucceeded = true;
        }
        catch (Exception ex)
        {
            _phaseText = "First-boot extraction failed";
            _extractionError = $"{ex.GetType().Name}: {ex.Message}";
            GD.PushError($"[android-boot] Data extraction failed: {ex}");
            _extractionSucceeded = false;
        }
        finally
        {
            try { if (File.Exists(tempZip)) File.Delete(tempZip); } catch { }
            _extractionDone = true;
        }
    }

    private void ExtractSliceWorker(string zipPath, List<ZipExtractItem> items, int workerIndex, int workerCount)
    {
        var copyBuffer = new byte[65536]; // Per-worker reusable 64 KB buffer (256 KB total across 4 workers, 0 per-entry GC churn)
        using var fs = new FileStream(zipPath, FileMode.Open, System.IO.FileAccess.Read, FileShare.Read, 131072, FileOptions.RandomAccess);
        using var archive = new ZipArchive(fs, ZipArchiveMode.Read, leaveOpen: false);
        var entries = archive.Entries;
        var localCompleted = 0;

        for (var i = workerIndex; i < items.Count; i += workerCount)
        {
            var item = items[i];
            var entry = entries[item.EntryIndex];
            using (var entryStream = entry.Open())
            using (var outStream = new FileStream(item.DestPath, FileMode.Create, System.IO.FileAccess.Write, FileShare.None, 65536))
            {
                int read;
                while ((read = entryStream.Read(copyBuffer, 0, copyBuffer.Length)) > 0)
                    outStream.Write(copyBuffer, 0, read);
            }

            localCompleted++;
            if ((localCompleted & 15) == 0)
            {
                Interlocked.Add(ref _extractedFiles, 16);
                localCompleted = 0;
            }
        }

        if (localCompleted > 0)
            Interlocked.Add(ref _extractedFiles, localCompleted);
    }

    private static void LogBootCachePresence(string gameDir, bool fastSkip, long elapsedMs)
    {
        var cacheDir = Path.Combine(gameDir, "cache");
        long SizeOf(string name)
        {
            var p = Path.Combine(cacheDir, name);
            return File.Exists(p) ? new FileInfo(p).Length : -1L;
        }
        GD.Print($"[android-boot] cache_ready fast_skip={fastSkip} ms={elapsedMs} " +
                 $"map_boot_v2={SizeOf("map_boot_v2.bin")}B hydrology_v2={SizeOf("hydrology_v2.bin")}B " +
                 $"political_rasters_v1={SizeOf("political_rasters_v1.bin")}B lakes_boot_v1={SizeOf("lakes_boot_v1.bin")}B " +
                 $"sprite_index_v1={SizeOf("sprite_index_v1.json")}B");
    }

    private static Dictionary<string, string> LoadPackManifest(string manifestPath)
    {
        var map = new Dictionary<string, string>(6400, StringComparer.Ordinal);
        if (!File.Exists(manifestPath)) return map;
        try
        {
            foreach (var line in File.ReadLines(manifestPath))
            {
                var tab = line.IndexOf('\t');
                if (tab <= 0 || tab >= line.Length - 1) continue;
                map[line[..tab]] = line[(tab + 1)..];
            }
        }
        catch
        {
            map.Clear();
        }
        return map;
    }

    private static void WritePackManifestAtomically(string manifestPath, List<string> lines)
    {
        var tmp = manifestPath + ".tmp";
        File.WriteAllLines(tmp, lines);
        File.Move(tmp, manifestPath, overwrite: true);
    }

    internal static string AnchorAndroidFileSystem()
    {
        var writableRoot = ProjectSettings.GlobalizePath("user://");
        if (string.IsNullOrWhiteSpace(writableRoot))
            writableRoot = GodotPlatformBridge.ResolveWritableDataRoot();

        try
        {
            Directory.CreateDirectory(writableRoot);
            if (OS.HasFeature("mobile") || OS.GetName() is "Android" or "iOS" ||
                string.IsNullOrWhiteSpace(AppContext.BaseDirectory))
            {
                AppDomain.CurrentDomain.SetData("APP_CONTEXT_BASE_DIRECTORY", writableRoot);
                System.Environment.CurrentDirectory = writableRoot;
            }
        }
        catch (Exception ex)
        {
            GD.PushWarning($"[android-boot] BaseDirectory anchor warning: {ex.Message}");
        }
        return writableRoot;
    }

    private void BuildBootUi(PlatformProfile profile)
    {
        var bg = new ColorRect { Color = new Color(0.07f, 0.09f, 0.12f, 1f) };
        bg.SetAnchorsPreset(LayoutPreset.FullRect);
        AddChild(bg);

        _safeMargin = new MarginContainer();
        _safeMargin.SetAnchorsPreset(LayoutPreset.FullRect);
        AddChild(_safeMargin);

        var center = new CenterContainer();
        _safeMargin.AddChild(center);

        var fontScale = Math.Clamp(profile.UiScaleFactor, 1.0f, 1.4f);
        var minBtnH = MathF.Max(48f, PlatformProfile.ClampTouchTarget(48f, profile));

        var card = new PanelContainer { CustomMinimumSize = new Vector2(560f, 0f) };
        card.AddThemeStyleboxOverride("panel", new StyleBoxFlat
        {
            BgColor = new Color(0.11f, 0.13f, 0.17f, 0.98f),
            BorderColor = new Color(0.55f, 0.45f, 0.24f, 0.90f),
            BorderWidthLeft = 1,
            BorderWidthTop = 2,
            BorderWidthRight = 1,
            BorderWidthBottom = 1,
            CornerRadiusTopLeft = 8,
            CornerRadiusTopRight = 8,
            CornerRadiusBottomLeft = 8,
            CornerRadiusBottomRight = 8,
            ContentMarginLeft = 24,
            ContentMarginRight = 24,
            ContentMarginTop = 20,
            ContentMarginBottom = 20
        });
        center.AddChild(card);

        var box = new VBoxContainer();
        box.AddThemeConstantOverride("separation", 12);
        card.AddChild(box);

        _titleLabel = new Label
        {
            Text = "DEAL OR FORCE",
            HorizontalAlignment = HorizontalAlignment.Center
        };
        _titleLabel.AddThemeFontSizeOverride("font_size", (int)MathF.Round(26f * fontScale));
        _titleLabel.AddThemeColorOverride("font_color", new Color(0.94f, 0.86f, 0.66f));
        box.AddChild(_titleLabel);

        _statusLabel = new Label
        {
            Text = _phaseText,
            HorizontalAlignment = HorizontalAlignment.Center,
            AutowrapMode = TextServer.AutowrapMode.WordSmart
        };
        _statusLabel.AddThemeFontSizeOverride("font_size", (int)MathF.Round(15f * fontScale));
        _statusLabel.AddThemeColorOverride("font_color", new Color(0.88f, 0.90f, 0.94f));
        box.AddChild(_statusLabel);

        _progressBar = new ProgressBar
        {
            MinValue = 0,
            MaxValue = 100,
            Value = 0,
            ShowPercentage = false,
            CustomMinimumSize = new Vector2(0f, 14f)
        };
        box.AddChild(_progressBar);

        _detailLabel = new Label
        {
            Text = string.Create(CultureInfo.InvariantCulture,
                $"{profile.FormFactor} ({profile.ScreenDiagonalInches:0.0}\") · {profile.GraphicsQualityTier}"),
            HorizontalAlignment = HorizontalAlignment.Center,
            AutowrapMode = TextServer.AutowrapMode.WordSmart
        };
        _detailLabel.AddThemeFontSizeOverride("font_size", (int)MathF.Round(12f * fontScale));
        _detailLabel.AddThemeColorOverride("font_color", new Color(0.68f, 0.72f, 0.78f));
        box.AddChild(_detailLabel);

        var btnRow = new HBoxContainer { Alignment = BoxContainer.AlignmentMode.Center };
        btnRow.AddThemeConstantOverride("separation", 12);
        box.AddChild(btnRow);

        _retryButton = new Button
        {
            Text = "Retry",
            Visible = false,
            CustomMinimumSize = new Vector2(140f, minBtnH)
        };
        _retryButton.Pressed += StartBootstrap;
        btnRow.AddChild(_retryButton);

        _diagButton = new Button
        {
            Text = "Diagnostics",
            CustomMinimumSize = new Vector2(150f, minBtnH)
        };
        _diagButton.Pressed += () => GetTree().ChangeSceneToFile(DiagnosticShellScenePath);
        btnRow.AddChild(_diagButton);
    }

    private void ApplySafeArea()
    {
        if (_safeMargin is null) return;
        var vp = GetViewportRect().Size;
        var usable = PlatformProfile.Current.SafeArea.ApplyToViewport(vp.X, vp.Y);
        const int pad = 16;
        _safeMargin.AddThemeConstantOverride("margin_left", Math.Max(pad, (int)MathF.Ceiling(usable.X) + pad));
        _safeMargin.AddThemeConstantOverride("margin_top", Math.Max(pad, (int)MathF.Ceiling(usable.Y) + pad));
        _safeMargin.AddThemeConstantOverride("margin_right", Math.Max(pad, (int)MathF.Ceiling(vp.X - (usable.X + usable.Width)) + pad));
        _safeMargin.AddThemeConstantOverride("margin_bottom", Math.Max(pad, (int)MathF.Ceiling(vp.Y - (usable.Y + usable.Height)) + pad));
    }
}
