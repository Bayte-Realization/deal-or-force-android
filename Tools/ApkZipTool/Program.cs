#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Text;

/// <summary>
/// Dependency-free .NET 10 ZIP utility for Deal or Force Android builds:
///   1. pack-fs <manifestPath> <outZip>
///      Packs android_game_fs.zip using .NET 10 ZipArchive so CompressionLevel.NoCompression writes
///      TRUE ZIP Method 0 (STORED) instead of .NET Framework 4.8's method-8 stored-blocks!
///   2. restore-apk <inApk> <outApk>
///      Re-packs an exported APK preserving every already-STORED entry (ctex, sparsepck, arsc, Mono .so)
///      and upgrading assets/android_game_fs.zip + imported audio streams (*.oggvorbisstr/*.mp3str/*.sample)
///      to TRUE Method 0 (STORED), stripping stale META-INF signatures for clean zipalign + apksigner!
///   3. verify-stored <apkPath>
///      Parses raw ZIP Central Directory headers of both the APK and nested assets/android_game_fs.zip
///      to assert Method == 0 (STORED) on all seek-sensitive & pre-compressed entries.
/// </summary>
static class Program
{
    private static readonly string[] ForceStoreSuffixes =
    {
        ".oggvorbisstr", ".mp3str", ".sample"
    };

    private static readonly HashSet<string> InnerStoreExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".png", ".jpg", ".jpeg", ".webp", ".ogg", ".mp3", ".zip", ".gz", ".woff2"
    };

    static int Main(string[] args)
    {
        if (args.Length < 2)
        {
            Console.Error.WriteLine("Usage: ApkZipTool <pack-fs|restore-apk|verify-stored> ...");
            return 2;
        }

        try
        {
            return args[0] switch
            {
                "pack-fs" when args.Length >= 3 => PackFs(args[1], args[2]),
                "restore-apk" when args.Length >= 3 => RestoreApk(args[1], args[2]),
                "verify-stored" => VerifyStored(args[1]),
                _ => throw new ArgumentException($"Unknown command or bad arg count: {string.Join(' ', args)}")
            };
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[ApkZipTool] ERROR: {ex.Message}");
            return 1;
        }
    }

    // Manifest format: <S|D>\t<entryName>\t<fullSourcePath>
    private static int PackFs(string manifestPath, string outZipPath)
    {
        var sw = Stopwatch.StartNew();
        var tmp = outZipPath + ".tmp";
        if (File.Exists(tmp)) File.Delete(tmp);

        var storedCount = 0;
        var deflatedCount = 0;
        var buf = new byte[262144];
        using (var fs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None, 1048576))
        using (var archive = new ZipArchive(fs, ZipArchiveMode.Create, leaveOpen: false))
        {
            foreach (var rawLine in File.ReadLines(manifestPath, Encoding.UTF8))
            {
                if (string.IsNullOrWhiteSpace(rawLine)) continue;
                var parts = rawLine.Split('\t');
                if (parts.Length < 3) continue;
                var store = parts[0] == "S";
                var entryName = parts[1];
                var srcPath = parts[2];

                var level = store ? CompressionLevel.NoCompression : CompressionLevel.Fastest;
                var entry = archive.CreateEntry(entryName, level);
                entry.LastWriteTime = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
                using (var inStream = new FileStream(srcPath, FileMode.Open, FileAccess.Read, FileShare.Read, 131072, FileOptions.SequentialScan))
                using (var outStream = entry.Open())
                {
                    int read;
                    while ((read = inStream.Read(buf, 0, buf.Length)) > 0)
                        outStream.Write(buf, 0, read);
                }

                if (store) storedCount++; else deflatedCount++;
            }
        }

        File.Move(tmp, outZipPath, overwrite: true);
        var mb = new FileInfo(outZipPath).Length / (1024.0 * 1024.0);
        Console.WriteLine($"[ApkZipTool] pack-fs OK: {outZipPath} ({mb:0.2} MB, stored={storedCount}, deflated={deflatedCount}, ms={sw.ElapsedMilliseconds})");
        return 0;
    }

    private static int RestoreApk(string inApkPath, string outApkPath)
    {
        var sw = Stopwatch.StartNew();
        var origMethods = ReadCentralDirectoryMethods(inApkPath);
        var nativeLibsDir = ResolveNativeLibsDir(inApkPath);
        var tmp = outApkPath + ".tmp";
        if (File.Exists(tmp)) File.Delete(tmp);

        var upgraded = 0;
        var keptStored = 0;
        var keptDeflated = 0;
        var strippedSig = 0;
        var strippedSo = 0;
        var injectedSo = 0;
        var apkAbis = new SortedSet<string>(StringComparer.Ordinal);
        var buf = new byte[524288];

        using (var inFs = new FileStream(inApkPath, FileMode.Open, FileAccess.Read, FileShare.Read, 1048576))
        using (var inArchive = new ZipArchive(inFs, ZipArchiveMode.Read, leaveOpen: false))
        using (var outFs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None, 1048576))
        using (var outArchive = new ZipArchive(outFs, ZipArchiveMode.Create, leaveOpen: false))
        {
            foreach (var srcEntry in inArchive.Entries)
            {
                var name = srcEntry.FullName;
                if (IsApkSignatureFile(name))
                {
                    strippedSig++;
                    continue;
                }

                if (TryExtractLibAbi(name, out var abi))
                {
                    apkAbis.Add(abi);
                    if (name.Equals($"lib/{abi}/libdof_kernels.so", StringComparison.Ordinal))
                    {
                        strippedSo++;
                        continue;
                    }
                }

                var wasStored = origMethods.TryGetValue(name, out var m) && m == 0;
                var forceStore = ShouldForceStoreInApk(name);
                var store = wasStored || forceStore;
                if (forceStore && !wasStored) upgraded++;
                else if (store) keptStored++;
                else keptDeflated++;

                var level = store ? CompressionLevel.NoCompression : CompressionLevel.Fastest;
                var dstEntry = outArchive.CreateEntry(name, level);
                dstEntry.LastWriteTime = srcEntry.LastWriteTime;
                using (var srcStream = srcEntry.Open())
                using (var dstStream = dstEntry.Open())
                {
                    int read;
                    while ((read = srcStream.Read(buf, 0, buf.Length)) > 0)
                        dstStream.Write(buf, 0, read);
                }
            }

            if (nativeLibsDir != null)
            {
                if (apkAbis.Count == 0 && Directory.Exists(nativeLibsDir))
                {
                    foreach (var dir in Directory.GetDirectories(nativeLibsDir))
                        apkAbis.Add(Path.GetFileName(dir));
                }

                foreach (var abi in apkAbis)
                {
                    var soPath = Path.Combine(nativeLibsDir, abi, "libdof_kernels.so");
                    if (!File.Exists(soPath)) continue;

                    var entryName = $"lib/{abi}/libdof_kernels.so";
                    var dstEntry = outArchive.CreateEntry(entryName, CompressionLevel.NoCompression);
                    dstEntry.LastWriteTime = new DateTimeOffset(File.GetLastWriteTimeUtc(soPath), TimeSpan.Zero);
                    using (var inSo = File.OpenRead(soPath))
                    using (var dstStream = dstEntry.Open())
                        inSo.CopyTo(dstStream);
                    injectedSo++;
                }
            }
        }

        File.Move(tmp, outApkPath, overwrite: true);
        var mb = new FileInfo(outApkPath).Length / (1024.0 * 1024.0);
        Console.WriteLine($"[ApkZipTool] restore-apk OK: {mb.ToString("F2", System.Globalization.CultureInfo.InvariantCulture)} MB, upgraded_to_STORED={upgraded}, kept_STORED={keptStored}, kept_DEFLATED={keptDeflated}, stripped_sig={strippedSig}, replaced_so={strippedSo}, injected_so={injectedSo}, ms={sw.ElapsedMilliseconds}");
        return 0;
    }

    private static int VerifyStored(string apkPath)
    {
        var entries = ReadCentralDirectoryEntries(apkPath);
        var methods = new Dictionary<string, ushort>(entries.Count, StringComparer.Ordinal);
        foreach (var kv in entries) methods[kv.Key] = kv.Value.Method;
        var nativeLibsDir = ResolveNativeLibsDir(apkPath);
        var failures = 0;

        var printedFailures = 0;
        void Fail(string msg)
        {
            failures++;
            if (printedFailures < 20)
            {
                Console.Error.WriteLine("  [FAIL] " + msg);
                printedFailures++;
            }
        }

        void RequireStored(string name)
        {
            if (!methods.TryGetValue(name, out var m))
            {
                Fail($"Missing expected APK entry: {name}");
                return;
            }
            if (m != 0)
            {
                Fail($"APK entry not STORED(0): {name} (method={m})");
            }
        }

        RequireStored("assets/android_game_fs.zip");

        var audioTotal = 0;
        var audioStored = 0;
        var ctexTotal = 0;
        var ctexStored = 0;
        var sparseTotal = 0;
        var sparseStored = 0;
        var soTotal = 0;
        var soStored = 0;
        var soAligned4K = 0;
        var soAligned16K = 0;
        var dofKernelsBundled = 0;
        var apkAbis = new SortedSet<string>(StringComparer.Ordinal);

        foreach (var (name, info) in entries)
        {
            var m = info.Method;
            if (TryExtractLibAbi(name, out var abi))
            {
                apkAbis.Add(abi);
                if (name.EndsWith(".so", StringComparison.OrdinalIgnoreCase))
                {
                    soTotal++;
                    if (m == 0)
                    {
                        soStored++;
                        if (info.DataOffset % 4096 == 0) soAligned4K++;
                        else Fail($"Native .so not 4KB-aligned: {name} (offset={info.DataOffset})");
                        if (info.DataOffset % 16384 == 0) soAligned16K++;
                    }
                    else
                    {
                        Fail($"Native .so not STORED(0): {name} (method={m})");
                    }
                }
                continue;
            }

            if (IsImportedAudio(name))
            {
                audioTotal++;
                if (m == 0) audioStored++;
                else Fail($"Audio not STORED(0): {name} (method={m})");
            }
            else if (name.StartsWith("assets/.godot/imported/", StringComparison.Ordinal) &&
                     name.EndsWith(".ctex", StringComparison.OrdinalIgnoreCase))
            {
                ctexTotal++;
                if (m == 0) ctexStored++;
            }
            else if (name.EndsWith(".sparsepck", StringComparison.OrdinalIgnoreCase))
            {
                sparseTotal++;
                if (m == 0) sparseStored++;
            }
        }

        foreach (var abi in apkAbis)
        {
            var expectedOnDisk = nativeLibsDir != null && File.Exists(Path.Combine(nativeLibsDir, abi, "libdof_kernels.so"));
            var entryName = $"lib/{abi}/libdof_kernels.so";
            if (entries.TryGetValue(entryName, out var kInfo))
            {
                if (kInfo.Method == 0 && kInfo.DataOffset % 4096 == 0)
                    dofKernelsBundled++;
                else
                    Fail($"Bundled {entryName} invalid: method={kInfo.Method}, dataOffset={kInfo.DataOffset}");
            }
            else if (expectedOnDisk || abi == "arm64-v8a")
            {
                Fail($"Missing native kernel in APK: {entryName}");
            }
        }

        // Verify nested assets/android_game_fs.zip inner methods
        var innerMediaTotal = 0;
        var innerMediaStored = 0;
        var innerBinTotal = 0;
        var innerBinStored = 0;
        var tmpInner = Path.Combine(Path.GetTempPath(), $"dof_verify_inner_{Guid.NewGuid():N}.zip");
        try
        {
            using (var z = ZipFile.OpenRead(apkPath))
            {
                var entry = z.GetEntry("assets/android_game_fs.zip")
                    ?? throw new InvalidDataException("Missing assets/android_game_fs.zip");
                using var sIn = entry.Open();
                using var sOut = File.Create(tmpInner);
                sIn.CopyTo(sOut);
            }
            var innerMethods = ReadCentralDirectoryMethods(tmpInner);
            foreach (var (name, m) in innerMethods)
            {
                var ext = Path.GetExtension(name);
                if (InnerStoreExtensions.Contains(ext))
                {
                    innerMediaTotal++;
                    if (m == 0) innerMediaStored++;
                    else Fail($"Inner media not STORED(0): {name} (method={m})");
                }
                else if (name is "cache/hydrology_v2.bin" or "cache/political_rasters_v1.bin" or "cache/world_raster_boot_v1.bin" or "cache/lakes_boot_v1.bin")
                {
                    innerBinTotal++;
                    if (m == 0) innerBinStored++;
                    else Fail($"Inner compressed cache not STORED(0): {name} (method={m})");
                }
            }
        }
        finally
        {
            try { if (File.Exists(tmpInner)) File.Delete(tmpInner); } catch { }
        }

        Console.WriteLine($"VERIFY_STORED apk_fs_zip_method={methods.GetValueOrDefault("assets/android_game_fs.zip", (ushort)99)} " +
                          $"audio_stored={audioStored}/{audioTotal} ctex_stored={ctexStored}/{ctexTotal} " +
                          $"sparsepck_stored={sparseStored}/{sparseTotal} so_stored={soStored}/{soTotal} " +
                          $"so_4k={soAligned4K}/{soTotal} so_16k={soAligned16K}/{soTotal} dof_kernels_abis={dofKernelsBundled} " +
                          $"inner_media_stored={innerMediaStored}/{innerMediaTotal} " +
                          $"inner_bin_stored={innerBinStored}/{innerBinTotal} failures={failures}");
        return failures == 0 ? 0 : 1;
    }

    private static bool TryExtractLibAbi(string entryName, out string abi)
    {
        abi = string.Empty;
        if (!entryName.StartsWith("lib/", StringComparison.Ordinal)) return false;
        var slash = entryName.IndexOf('/', 4);
        if (slash <= 4) return false;
        abi = entryName.Substring(4, slash - 4);
        return abi.Length > 0;
    }

    private static string? ResolveNativeLibsDir(string apkPath)
    {
        var explicitDir = Environment.GetEnvironmentVariable("DOF_ANDROID_NATIVE_LIBS_DIR");
        if (!string.IsNullOrWhiteSpace(explicitDir) && Directory.Exists(explicitDir))
            return Path.GetFullPath(explicitDir);

        foreach (var start in new[] { Path.GetDirectoryName(Path.GetFullPath(apkPath)), Directory.GetCurrentDirectory(), AppContext.BaseDirectory })
        {
            var cur = start;
            for (var depth = 0; depth < 6 && !string.IsNullOrEmpty(cur); depth++)
            {
                var candidate = Path.Combine(cur, "native_libs");
                if (Directory.Exists(candidate)) return candidate;
                cur = Path.GetDirectoryName(cur);
            }
        }
        return null;
    }

    private static bool IsApkSignatureFile(string name)
    {
        if (!name.StartsWith("META-INF/", StringComparison.OrdinalIgnoreCase)) return false;
        return name.Equals("META-INF/MANIFEST.MF", StringComparison.OrdinalIgnoreCase) ||
               name.EndsWith(".SF", StringComparison.OrdinalIgnoreCase) ||
               name.EndsWith(".RSA", StringComparison.OrdinalIgnoreCase) ||
               name.EndsWith(".DSA", StringComparison.OrdinalIgnoreCase) ||
               name.EndsWith(".EC", StringComparison.OrdinalIgnoreCase);
    }

    private static bool IsImportedAudio(string name)
    {
        if (!name.StartsWith("assets/.godot/imported/", StringComparison.Ordinal)) return false;
        foreach (var suffix in ForceStoreSuffixes)
            if (name.EndsWith(suffix, StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    private static bool ShouldForceStoreInApk(string name) =>
        name.Equals("assets/android_game_fs.zip", StringComparison.Ordinal) ||
        name.EndsWith(".so", StringComparison.OrdinalIgnoreCase) ||
        IsImportedAudio(name);

    private readonly record struct ZipEntryInfo(ushort Method, long DataOffset);

    private static Dictionary<string, ushort> ReadCentralDirectoryMethods(string zipPath)
    {
        var entries = ReadCentralDirectoryEntries(zipPath);
        var result = new Dictionary<string, ushort>(entries.Count, StringComparer.Ordinal);
        foreach (var kv in entries) result[kv.Key] = kv.Value.Method;
        return result;
    }

    private static Dictionary<string, ZipEntryInfo> ReadCentralDirectoryEntries(string zipPath)
    {
        var result = new Dictionary<string, ZipEntryInfo>(StringComparer.Ordinal);
        using var fs = new FileStream(zipPath, FileMode.Open, FileAccess.Read, FileShare.Read);
        var tailLen = (int)Math.Min(65557, fs.Length);
        fs.Position = fs.Length - tailLen;
        var tail = new byte[tailLen];
        fs.ReadExactly(tail);

        var eocd = -1;
        for (var i = tailLen - 22; i >= 0; i--)
        {
            if (tail[i] == 0x50 && tail[i + 1] == 0x4B && tail[i + 2] == 0x05 && tail[i + 3] == 0x06)
            {
                eocd = i;
                break;
            }
        }
        if (eocd < 0) throw new InvalidDataException($"No ZIP EOCD found in {zipPath}");

        var cdSize = BitConverter.ToUInt32(tail, eocd + 12);
        var cdOffset = BitConverter.ToUInt32(tail, eocd + 16);
        fs.Position = cdOffset;
        var cd = new byte[cdSize];
        fs.ReadExactly(cd);

        var lh = new byte[30];
        var pos = 0;
        while (pos + 46 <= cd.Length)
        {
            if (cd[pos] != 0x50 || cd[pos + 1] != 0x4B || cd[pos + 2] != 0x01 || cd[pos + 3] != 0x02) break;
            var method = BitConverter.ToUInt16(cd, pos + 10);
            var nameLen = BitConverter.ToUInt16(cd, pos + 28);
            var extraLen = BitConverter.ToUInt16(cd, pos + 30);
            var commentLen = BitConverter.ToUInt16(cd, pos + 32);
            var relOffset = BitConverter.ToUInt32(cd, pos + 42);
            var name = Encoding.UTF8.GetString(cd, pos + 46, nameLen);
            pos += 46 + nameLen + extraLen + commentLen;

            long dataOffset = -1;
            if (relOffset + 30 <= fs.Length)
            {
                fs.Position = relOffset;
                fs.ReadExactly(lh);
                if (lh[0] == 0x50 && lh[1] == 0x4B && lh[2] == 0x03 && lh[3] == 0x04)
                {
                    var lhNameLen = BitConverter.ToUInt16(lh, 26);
                    var lhExtraLen = BitConverter.ToUInt16(lh, 28);
                    dataOffset = relOffset + 30L + lhNameLen + lhExtraLen;
                }
            }
            result[name] = new ZipEntryInfo(method, dataOffset);
        }
        return result;
    }
}
