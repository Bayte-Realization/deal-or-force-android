using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using DealOrForce.Platform;
using DealOrForce.Simulation;
using Godot;

namespace DealOrForce.AndroidShell;

/// <summary>
/// Android thin-shell entry point (Variant B).
/// Boots <see cref="GodotPlatformBridge"/>, applies safe-area insets dynamically, verifies
/// the shared pure-C# <see cref="Campaign"/> simulation core initializes cleanly, hosts the
/// top-corner 4-mode Tap-Mode Pill Bar (Select / Order / BoxSelect / Pan, >= 48dp targets)
/// with live marquee rectangle rendering, and previews <see cref="MobileTextAdapter"/> copy.
/// </summary>
public partial class AndroidShellEntry : Control
{
    private MarginContainer _safeMargin;
    private Label _headerLabel;
    private Label _profileLabel;
    private Label _simProbeLabel;
    private Label _touchTelemetryLabel;
    private Button _probeButton;
    private Button _tickButton;
    private Button _resetButton;

    private readonly Dictionary<TouchTapMode, Button> _modeButtons = new();
    private StyleBoxFlat _modeNormalStyle;
    private StyleBoxFlat _modeActiveStyle;

    private TouchCameraAdapter _touchAdapter;
    private Campaign _liveCampaign;
    private double _lastTickMs;
    private Vector2 _virtualPanOffset;
    private float _virtualZoom = 1.0f;
    private float _virtualTiltPx;
    private float _virtualRotateDeg;
    private bool _marqueeVisible;
    private Rect2 _marqueeRect;
    private string _lastGestureEvent = "None (touch screen to test pan / pinch / tilt / box / order)";
    private int _probeRuns;

    public override void _Ready()
    {
        var profile = GodotPlatformBridge.Refresh(GetViewportRect().Size.Y);
        EnsureAndroidBaseDirectory();
        BootCrashDiagnostics.BeginSession("AndroidShell", $"form={profile.FormFactor}");
        GD.Print(GodotPlatformBridge.DescribeRuntimeSummary());

        BuildModePillStyles();
        WireTouchAdapter(profile);
        BuildReadinessHud(profile);
        ApplySafeAreaLayout();
        RefreshModePillVisuals();
        RunCoreSimulationProbe();
    }

    /// <summary>
    /// On Android Mono inside an APK, <see cref="AppContext.BaseDirectory"/> can be an empty string,
    /// which causes <c>new DirectoryInfo(AppContext.BaseDirectory)</c> inside <see cref="GameDataLoader"/>
    /// to throw <see cref="ArgumentException"/>. Anchor both <c>APP_CONTEXT_BASE_DIRECTORY</c> and
    /// <see cref="Environment.CurrentDirectory"/> to the guaranteed writable app data directory.
    /// </summary>
    private static void EnsureAndroidBaseDirectory()
    {
        var writableRoot = GodotPlatformBridge.ResolveWritableDataRoot();
        if (string.IsNullOrWhiteSpace(writableRoot)) return;
        try
        {
            Directory.CreateDirectory(writableRoot);
            if (string.IsNullOrWhiteSpace(AppContext.BaseDirectory))
            {
                AppDomain.CurrentDomain.SetData("APP_CONTEXT_BASE_DIRECTORY", writableRoot);
            }
            if (string.IsNullOrWhiteSpace(System.Environment.CurrentDirectory) ||
                System.Environment.CurrentDirectory == "/")
            {
                System.Environment.CurrentDirectory = writableRoot;
            }
        }
        catch (Exception ex)
        {
            GD.PushWarning($"[android-shell] Unable to anchor base directory '{writableRoot}': {ex.Message}");
        }
    }

    public override void _Notification(int what)
    {
        if (what == NotificationResized && _safeMargin is not null)
        {
            var profile = GodotPlatformBridge.Refresh(GetViewportRect().Size.Y);
            ApplySafeAreaLayout();
            RefreshProfileReadout(profile);
        }
        else if (what == NotificationApplicationPaused)
        {
            _touchAdapter?.Cancel();
            ClearMarquee();
        }
    }

    public override void _GuiInput(InputEvent inputEvent)
    {
        if (_touchAdapter is not null && _touchAdapter.TryHandleInput(inputEvent))
        {
            AcceptEvent();
            RefreshTouchReadout();
        }
    }

    public override void _Process(double delta)
    {
        if (_touchAdapter is null) return;
        var prevPan = _virtualPanOffset;
        _touchAdapter.Tick(delta);
        if (_virtualPanOffset != prevPan)
        {
            RefreshTouchReadout();
        }
    }

    public override void _Draw()
    {
        if (!_marqueeVisible || _marqueeRect.Size.LengthSquared() < 4f) return;
        DrawRect(_marqueeRect, new Color(0.92f, 0.75f, 0.32f, 0.18f), filled: true);
        DrawRect(_marqueeRect, new Color(0.96f, 0.80f, 0.36f, 0.95f), filled: false, width: 2.5f);
    }

    private void BuildModePillStyles()
    {
        _modeNormalStyle = new StyleBoxFlat
        {
            BgColor = new Color(0.14f, 0.17f, 0.22f, 0.96f),
            BorderColor = new Color(0.36f, 0.41f, 0.48f, 0.90f),
            BorderWidthLeft = 1,
            BorderWidthTop = 1,
            BorderWidthRight = 1,
            BorderWidthBottom = 1,
            CornerRadiusTopLeft = 8,
            CornerRadiusTopRight = 8,
            CornerRadiusBottomLeft = 8,
            CornerRadiusBottomRight = 8,
            ContentMarginLeft = 14,
            ContentMarginRight = 14,
            ContentMarginTop = 8,
            ContentMarginBottom = 8
        };

        _modeActiveStyle = new StyleBoxFlat
        {
            BgColor = new Color(0.76f, 0.56f, 0.20f, 0.98f),
            BorderColor = new Color(0.98f, 0.88f, 0.56f, 1.0f),
            BorderWidthLeft = 2,
            BorderWidthTop = 2,
            BorderWidthRight = 2,
            BorderWidthBottom = 2,
            CornerRadiusTopLeft = 8,
            CornerRadiusTopRight = 8,
            CornerRadiusBottomLeft = 8,
            CornerRadiusBottomRight = 8,
            ContentMarginLeft = 14,
            ContentMarginRight = 14,
            ContentMarginTop = 8,
            ContentMarginBottom = 8
        };
    }

    private void WireTouchAdapter(PlatformProfile profile)
    {
        _touchAdapter = new TouchCameraAdapter(profile);
        _touchAdapter.PanRequested += delta =>
        {
            _virtualPanOffset += delta;
            _lastGestureEvent = string.Create(CultureInfo.InvariantCulture,
                $"Pan ({delta.X:+0.0;-0.0}, {delta.Y:+0.0;-0.0})");
            RefreshTouchReadout();
        };
        _touchAdapter.ZoomRequested += (anchor, direction, scale) =>
        {
            _virtualZoom = Math.Clamp(_virtualZoom * scale, 0.25f, 8.0f);
            _lastGestureEvent = string.Create(CultureInfo.InvariantCulture,
                $"Pinch x{scale:0.00} @ ({anchor.X:0},{anchor.Y:0}) dir={direction:+0.00;-0.00}");
            RefreshTouchReadout();
        };
        _touchAdapter.TiltRotateRequested += (tiltPx, rotRad) =>
        {
            _virtualTiltPx = Math.Clamp(_virtualTiltPx + tiltPx, -240f, 240f);
            _virtualRotateDeg += Mathf.RadToDeg(rotRad);
            _lastGestureEvent = string.Create(CultureInfo.InvariantCulture,
                $"2F Tilt {tiltPx:+0.0;-0.0}px / Twist {Mathf.RadToDeg(rotRad):+0.0;-0.0} deg");
            RefreshTouchReadout();
        };
        _touchAdapter.TapRequested += pos =>
        {
            ClearMarquee();
            _lastGestureEvent = string.Create(CultureInfo.InvariantCulture,
                $"Tap (LMB select) @ ({pos.X:0},{pos.Y:0})");
            RefreshTouchReadout();
        };
        _touchAdapter.LongPressContextRequested += pos =>
        {
            ClearMarquee();
            _lastGestureEvent = string.Create(CultureInfo.InvariantCulture,
                $"Order/Context (RMB) @ ({pos.X:0},{pos.Y:0})");
            RefreshTouchReadout();
        };
        _touchAdapter.BoxSelectUpdated += rect =>
        {
            _marqueeVisible = true;
            _marqueeRect = rect;
            _lastGestureEvent = string.Create(CultureInfo.InvariantCulture,
                $"Box Drag ({rect.Position.X:0},{rect.Position.Y:0}) {rect.Size.X:0}x{rect.Size.Y:0}");
            QueueRedraw();
            RefreshTouchReadout();
        };
        _touchAdapter.BoxSelectCompleted += rect =>
        {
            _marqueeVisible = false;
            _marqueeRect = rect;
            _lastGestureEvent = string.Create(CultureInfo.InvariantCulture,
                $"Box Select Done ({rect.Position.X:0},{rect.Position.Y:0}) {rect.Size.X:0}x{rect.Size.Y:0}");
            QueueRedraw();
            RefreshTouchReadout();
        };
        _touchAdapter.ModeChanged += _ =>
        {
            if (_touchAdapter.ActiveMode != TouchTapMode.BoxSelect) ClearMarquee();
            RefreshModePillVisuals();
            RefreshTouchReadout();
        };
    }

    private void ClearMarquee()
    {
        if (!_marqueeVisible) return;
        _marqueeVisible = false;
        _marqueeRect = new Rect2();
        QueueRedraw();
    }

    private void BuildReadinessHud(PlatformProfile profile)
    {
        var backdrop = new ColorRect
        {
            Name = "Backdrop",
            Color = new Color(0.08f, 0.10f, 0.13f, 1.0f),
            MouseFilter = MouseFilterEnum.Ignore
        };
        backdrop.SetAnchorsPreset(LayoutPreset.FullRect);
        AddChild(backdrop);

        _safeMargin = new MarginContainer
        {
            Name = "SafeAreaRoot",
            MouseFilter = MouseFilterEnum.Pass
        };
        _safeMargin.SetAnchorsPreset(LayoutPreset.FullRect);
        AddChild(_safeMargin);

        var rootBox = new VBoxContainer
        {
            Name = "ShellColumn",
            MouseFilter = MouseFilterEnum.Pass
        };
        rootBox.AddThemeConstantOverride("separation", 12);
        _safeMargin.AddChild(rootBox);

        var fontScale = Math.Clamp(profile.UiScaleFactor, 1.0f, 1.45f);
        var minTouchPx = MathF.Max(48f, PlatformProfile.ClampTouchTarget(48f, profile));

        // Top bar: title on left, AoH-style 4-button Tap-Mode Pill Bar anchored top-right inside SafeArea
        var topRow = new HBoxContainer
        {
            Name = "TopHeaderRow",
            MouseFilter = MouseFilterEnum.Pass
        };
        topRow.AddThemeConstantOverride("separation", 12);
        rootBox.AddChild(topRow);

        _headerLabel = new Label
        {
            Name = "HeaderLabel",
            Text = "DEAL OR FORCE  —  ANDROID THIN-SHELL (VARIANT B)",
            SizeFlagsHorizontal = SizeFlags.ExpandFill,
            VerticalAlignment = VerticalAlignment.Center,
            AutowrapMode = TextServer.AutowrapMode.WordSmart
        };
        _headerLabel.AddThemeFontSizeOverride("font_size", (int)MathF.Round(20f * fontScale));
        _headerLabel.AddThemeColorOverride("font_color", new Color(0.93f, 0.87f, 0.72f));
        topRow.AddChild(_headerLabel);

        var pillBar = new HBoxContainer
        {
            Name = "TapModePillBar",
            MouseFilter = MouseFilterEnum.Pass
        };
        pillBar.AddThemeConstantOverride("separation", 8);
        topRow.AddChild(pillBar);

        AddModePill(pillBar, TouchTapMode.Select, "ЛКМ / Выбор", fontScale, minTouchPx, () => _touchAdapter.SetTapMode(TouchTapMode.Select));
        AddModePill(pillBar, TouchTapMode.Order, "ПКМ / Приказ", fontScale, minTouchPx, () => _touchAdapter.PressOrderModeButton());
        AddModePill(pillBar, TouchTapMode.BoxSelect, "Рамка", fontScale, minTouchPx, () => _touchAdapter.SetTapMode(TouchTapMode.BoxSelect));
        AddModePill(pillBar, TouchTapMode.Pan, "Карта", fontScale, minTouchPx, () => _touchAdapter.SetTapMode(TouchTapMode.Pan));

        var cardRow = new HBoxContainer { Name = "CardRow", MouseFilter = MouseFilterEnum.Pass };
        cardRow.AddThemeConstantOverride("separation", 12);
        cardRow.SizeFlagsVertical = SizeFlags.ExpandFill;
        rootBox.AddChild(cardRow);

        _profileLabel = AddReadoutCard(cardRow, "PlatformProfileCard", "Platform, Safe-Area & Mobile Copy", fontScale);
        _simProbeLabel = AddReadoutCard(cardRow, "SimProbeCard", "Shared Pure-C# Simulation Core", fontScale);
        _touchTelemetryLabel = AddReadoutCard(cardRow, "TouchCard", "TouchCameraAdapter & Tap-Mode Telemetry", fontScale);

        var actions = new HBoxContainer { Name = "ActionBar", MouseFilter = MouseFilterEnum.Pass };
        actions.AddThemeConstantOverride("separation", 12);
        rootBox.AddChild(actions);

        _probeButton = new Button
        {
            Name = "RunSimProbeButton",
            Text = "Re-run Core Sim Probe",
            CustomMinimumSize = new Vector2(200f * fontScale, minTouchPx)
        };
        _probeButton.AddThemeFontSizeOverride("font_size", (int)MathF.Round(14f * fontScale));
        _probeButton.Pressed += RunCoreSimulationProbe;
        actions.AddChild(_probeButton);

        _tickButton = new Button
        {
            Name = "TestThreeDayTickButton",
            Text = "Test 3-Day Sim Tick",
            CustomMinimumSize = new Vector2(190f * fontScale, minTouchPx)
        };
        _tickButton.AddThemeFontSizeOverride("font_size", (int)MathF.Round(14f * fontScale));
        _tickButton.Pressed += RunThreeDaySimTick;
        actions.AddChild(_tickButton);

        _resetButton = new Button
        {
            Name = "ResetTouchButton",
            Text = "Reset Touch View",
            CustomMinimumSize = new Vector2(165f * fontScale, minTouchPx)
        };
        _resetButton.AddThemeFontSizeOverride("font_size", (int)MathF.Round(14f * fontScale));
        _resetButton.Pressed += () =>
        {
            _touchAdapter?.Cancel();
            ClearMarquee();
            _virtualPanOffset = Vector2.Zero;
            _virtualZoom = 1.0f;
            _virtualTiltPx = 0f;
            _virtualRotateDeg = 0f;
            _lastGestureEvent = "Reset";
            RefreshTouchReadout();
        };
        actions.AddChild(_resetButton);

        RefreshProfileReadout(profile);
        RefreshTouchReadout();
    }

    private void AddModePill(
        HBoxContainer parent,
        TouchTapMode mode,
        string label,
        float fontScale,
        float minTouchPx,
        Action onPressed)
    {
        var btn = new Button
        {
            Name = "TapMode_" + mode,
            Text = label,
            CustomMinimumSize = new Vector2(MathF.Max(92f * fontScale, minTouchPx), minTouchPx),
            FocusMode = FocusModeEnum.None
        };
        btn.AddThemeFontSizeOverride("font_size", (int)MathF.Round(14f * fontScale));
        btn.Pressed += () => onPressed?.Invoke();
        parent.AddChild(btn);
        _modeButtons[mode] = btn;
    }

    private void RefreshModePillVisuals()
    {
        if (_touchAdapter is null) return;
        foreach (var pair in _modeButtons)
        {
            var active = pair.Key == _touchAdapter.ActiveMode;
            var btn = pair.Value;
            var style = active ? _modeActiveStyle : _modeNormalStyle;
            btn.AddThemeStyleboxOverride("normal", style);
            btn.AddThemeStyleboxOverride("hover", style);
            btn.AddThemeStyleboxOverride("pressed", style);
            btn.AddThemeColorOverride("font_color", active ? new Color(0.08f, 0.08f, 0.09f) : new Color(0.90f, 0.92f, 0.95f));

            if (pair.Key == TouchTapMode.Order)
            {
                btn.Text = active
                    ? (_touchAdapter.IsStickyOrder ? "ПКМ · Фикс." : "ПКМ · 1×")
                    : "ПКМ / Приказ";
            }
        }
    }

    private static Label AddReadoutCard(HBoxContainer parent, string name, string title, float fontScale)
    {
        var panel = new PanelContainer
        {
            Name = name,
            SizeFlagsHorizontal = SizeFlags.ExpandFill,
            SizeFlagsVertical = SizeFlags.ExpandFill,
            MouseFilter = MouseFilterEnum.Pass
        };
        var style = new StyleBoxFlat
        {
            BgColor = new Color(0.12f, 0.14f, 0.18f, 0.96f),
            BorderColor = new Color(0.32f, 0.36f, 0.42f, 0.90f),
            BorderWidthLeft = 1,
            BorderWidthTop = 1,
            BorderWidthRight = 1,
            BorderWidthBottom = 1,
            CornerRadiusTopLeft = 6,
            CornerRadiusTopRight = 6,
            CornerRadiusBottomLeft = 6,
            CornerRadiusBottomRight = 6,
            ContentMarginLeft = 14,
            ContentMarginRight = 14,
            ContentMarginTop = 12,
            ContentMarginBottom = 12
        };
        panel.AddThemeStyleboxOverride("panel", style);
        parent.AddChild(panel);

        var box = new VBoxContainer { MouseFilter = MouseFilterEnum.Pass };
        box.AddThemeConstantOverride("separation", 8);
        panel.AddChild(box);

        var titleLbl = new Label
        {
            Text = title,
            AutowrapMode = TextServer.AutowrapMode.WordSmart
        };
        titleLbl.AddThemeFontSizeOverride("font_size", (int)MathF.Round(16f * fontScale));
        titleLbl.AddThemeColorOverride("font_color", new Color(0.90f, 0.84f, 0.68f));
        box.AddChild(titleLbl);

        var body = new Label
        {
            Text = "...",
            AutowrapMode = TextServer.AutowrapMode.WordSmart,
            SizeFlagsVertical = SizeFlags.ExpandFill
        };
        body.AddThemeFontSizeOverride("font_size", (int)MathF.Round(13f * fontScale));
        body.AddThemeColorOverride("font_color", new Color(0.86f, 0.89f, 0.93f));
        box.AddChild(body);
        return body;
    }

    private void ApplySafeAreaLayout()
    {
        if (_safeMargin is null) return;
        var vp = GetViewportRect().Size;
        var usable = PlatformProfile.Current.SafeArea.ApplyToViewport(vp.X, vp.Y);
        var pad = 16;
        _safeMargin.AddThemeConstantOverride("margin_left", Math.Max(pad, (int)MathF.Ceiling(usable.X) + pad));
        _safeMargin.AddThemeConstantOverride("margin_top", Math.Max(pad, (int)MathF.Ceiling(usable.Y) + pad));
        _safeMargin.AddThemeConstantOverride("margin_right", Math.Max(pad, (int)MathF.Ceiling(vp.X - (usable.X + usable.Width)) + pad));
        _safeMargin.AddThemeConstantOverride("margin_bottom", Math.Max(pad, (int)MathF.Ceiling(vp.Y - (usable.Y + usable.Height)) + pad));
    }

    private void RefreshProfileReadout(PlatformProfile p)
    {
        if (_profileLabel is null) return;
        var writableRoot = GodotPlatformBridge.ResolveWritableDataRoot();
        var mobileExit = MobileTextAdapter.Adapt("Выход на рабочий стол", isTouchPrimary: true);
        var mobileObs = MobileTextAdapter.Adapt("Observer mode  [F7]", isTouchPrimary: true);
        _profileLabel.Text = string.Create(CultureInfo.InvariantCulture,
            $"OS: {OS.GetName()} ({RenderingServer.GetCurrentRenderingMethod()})\n" +
            $"Form Factor: {p.FormFactor} ({p.ScreenDiagonalInches:0.0} in) | Touch: {p.IsTouchPrimary}\n" +
            $"UI Scale: {p.UiScaleFactor:0.00}x  |  Min Target: {p.MinimumTouchTargetDp:0}dp ({p.MinimumTouchTargetPx:0}px)\n" +
            $"Graphics Tier: {p.GraphicsQualityTier} (CompactTex={p.ShouldUseCompactTextureBudget})\n" +
            $"SafeArea: L={p.SafeArea.Left:0} T={p.SafeArea.Top:0} R={p.SafeArea.Right:0} B={p.SafeArea.Bottom:0}\n" +
            $"Guards: Steam={p.IsSteamSupported}, FileDialog={p.IsDesktopFileDialogSupported}, WorkerMods={p.IsExternalWorkerModSupported}\n" +
            $"Mobile Copy: \"{mobileExit}\" | \"{mobileObs}\"\n" +
            $"Data Root: {writableRoot}\n" +
            $"Logs: {BootCrashDiagnostics.DescribeAccessiblePathsForUi()}");
    }

    private void RunCoreSimulationProbe()
    {
        if (_simProbeLabel is null) return;
        _probeRuns++;
        try
        {
            EnsureAndroidBaseDirectory();
            // If Mono Android leaves AppContext.BaseDirectory read-only/empty, pass default Defines directly.
            var rules = string.IsNullOrWhiteSpace(AppContext.BaseDirectory) ? new Defines() : null;
            _liveCampaign = new Campaign(seed: 42, scenarioRules: rules);
            _liveCampaign.IsPaused = false;
            _lastTickMs = 0.0;
            RenderSimProbeOk("Boot OK");
        }
        catch (Exception ex)
        {
            RenderSimProbeError("Boot probe", ex);
        }
    }

    private void RunThreeDaySimTick()
    {
        if (_simProbeLabel is null) return;
        try
        {
            EnsureAndroidBaseDirectory();
            if (_liveCampaign is null)
            {
                var rules = string.IsNullOrWhiteSpace(AppContext.BaseDirectory) ? new Defines() : null;
                _liveCampaign = new Campaign(seed: 42, scenarioRules: rules);
            }
            _liveCampaign.IsPaused = false;
            var sw = Stopwatch.StartNew();
            for (var day = 0; day < 3; day++)
            {
                _liveCampaign.TickDay();
            }
            sw.Stop();
            _lastTickMs = sw.Elapsed.TotalMilliseconds;
            RenderSimProbeOk($"+3d Tick OK ({_lastTickMs:0.0} ms)");
        }
        catch (Exception ex)
        {
            RenderSimProbeError("3-Day tick", ex);
        }
    }

    private void RenderSimProbeOk(string statusLabel)
    {
        var c = _liveCampaign;
        var fp = CampaignFingerprint.Of(c);
        var baseDirDisplay = string.IsNullOrWhiteSpace(AppContext.BaseDirectory) ? "<empty-fallback>" : AppContext.BaseDirectory;
        _simProbeLabel.Text = string.Create(CultureInfo.InvariantCulture,
            $"Status: {statusLabel} (Probe #{_probeRuns})\n" +
            $"Campaign Seed: {c.Seed} | Elapsed: {c.ElapsedDays} d\n" +
            $"Sim Date: {c.Date.Year}-{c.Date.Month:00}-{c.Date.Day:00}\n" +
            $"Fingerprint: 0x{fp:X16}\n" +
            $"GC Mode: {(System.Runtime.GCSettings.IsServerGC ? "Server" : "Workstation")} | Kernels: {(DealOrForce.Simulation.Kernels.NativeKernelsLoader.IsAvailable ? $"Native (abi={DealOrForce.Simulation.Kernels.NativeKernelsLoader.AbiVersion}, simd={DealOrForce.Simulation.Kernels.NativeKernelsLoader.SimdLevel}, caps=0x{DealOrForce.Simulation.Kernels.NativeKernelsLoader.Capabilities:X})" : $"Managed C# ({DealOrForce.Simulation.Kernels.NativeKernelsLoader.Diagnostic})")}\n" +
            $"BaseDir: {baseDirDisplay}");
    }

    private void RenderSimProbeError(string context, Exception ex)
    {
        BootCrashDiagnostics.RecordException($"AndroidShellEntry.{context}", ex, context, fatal: false);
        var formatted = DealOrForce.Simulation.SupportReport.FormatExceptionDemystified(ex);
        var lines = formatted.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var frames = lines.Length == 0
            ? "(no stack trace)"
            : string.Join("\n", lines[..Math.Min(4, lines.Length)]);
        _simProbeLabel.Text = $"Status: ERROR ({context})\n{frames}\nLogs: {BootCrashDiagnostics.AccessibleLogDirectory}";
        GD.PushError($"[android-shell] {context} failed: {ex}");
    }

    private void RefreshTouchReadout()
    {
        if (_touchTelemetryLabel is null || _touchAdapter is null) return;
        var orderKind = _touchAdapter.IsStickyOrder ? "Sticky" : "OneShot";
        _touchTelemetryLabel.Text = string.Create(CultureInfo.InvariantCulture,
            $"Tap Mode: {_touchAdapter.ActiveMode} (Order={orderKind})\n" +
            $"State: {_touchAdapter.CurrentState} (Fingers: {_touchAdapter.ActiveFingerCount})\n" +
            $"Virtual Pan: ({_virtualPanOffset.X:0.0}, {_virtualPanOffset.Y:0.0}) px\n" +
            $"Virtual Zoom: {_virtualZoom:0.00}x\n" +
            $"3D Tilt / Twist: {_virtualTiltPx:0.0} px / {_virtualRotateDeg:0.0} deg\n" +
            $"Last Event:\n{_lastGestureEvent}");
    }
}
