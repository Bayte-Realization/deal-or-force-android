using System;
using System.Collections.Generic;
using DealOrForce.Platform;
using DealOrForce.Simulation;
using Godot;

namespace DealOrForce.AndroidShell;

/// <summary>
/// Autoload overlay hosting the AoH-style 4-button Tap-Mode Pill Bar
/// (<c>ЛКМ / Выбор</c>, <c>ПКМ / Приказ</c>, <c>Рамка</c>, <c>Карта</c>, <c>&gt;= 48dp</c> targets)
/// directly over the live <see cref="GlobePresentation"/> campaign map, safely inset inside
/// <see cref="PlatformProfile.SafeArea"/> and automatically hidden on menus/loading screens.
/// </summary>
public partial class AndroidCampaignOverlay : CanvasLayer
{
    private PanelContainer _pillFrame;
    private HBoxContainer _pillRow;
    private readonly Dictionary<TouchTapMode, Button> _buttons = new();
    private StyleBoxFlat _normalStyle;
    private StyleBoxFlat _activeStyle;

    private Node _lastScene;
    private GlobePresentation _globe;
    private TouchCameraAdapter _boundAdapter;
    private double _rescanCooldown;

    public override void _Ready()
    {
        Layer = 90;
        ProcessMode = ProcessModeEnum.Always;
        AndroidBootEntry.AnchorAndroidFileSystem();
        var profile = GodotPlatformBridge.EnsureInitialized(GetViewport()?.GetVisibleRect().Size.Y ?? 720f);

        BuildStyles();
        BuildOverlay(profile);
        _pillFrame.Visible = false;
    }

    public override void _Process(double delta)
    {
        var tree = GetTree();
        var currentScene = tree?.CurrentScene;
        if (!ReferenceEquals(currentScene, _lastScene))
        {
            _lastScene = currentScene;
            DetachAdapter();
            _globe = null;
            _rescanCooldown = 0.0;
        }

        if (_globe is null || !IsInstanceValid(_globe))
        {
            _rescanCooldown -= delta;
            if (_rescanCooldown <= 0.0 && currentScene is not null)
            {
                _rescanCooldown = 0.4;
                _globe = FindGlobe(currentScene);
                if (_globe is not null) BindToGlobe(_globe);
            }
        }
        else if (_boundAdapter is null && _globe.AndroidTouchAdapter is not null)
        {
            BindToGlobe(_globe);
        }

        var shouldShow = _globe is not null &&
                         IsInstanceValid(_globe) &&
                         _globe.Visible &&
                         _globe.MapReady &&
                         !_globe.AndroidInputBlocked &&
                         _boundAdapter is not null;

        if (_pillFrame is not null && _pillFrame.Visible != shouldShow)
        {
            _pillFrame.Visible = shouldShow;
            if (shouldShow)
            {
                PositionInsideSafeArea();
                RefreshButtonVisuals();
            }
        }
    }

    private void BindToGlobe(GlobePresentation globe)
    {
        globe.BindAndroidTapModeBoxSelection();
        var adapter = globe.AndroidTouchAdapter;
        if (adapter is null || ReferenceEquals(adapter, _boundAdapter)) return;

        DetachAdapter();
        _boundAdapter = adapter;
        _boundAdapter.ModeChanged += OnModeChanged;
        RefreshButtonVisuals();
        PositionInsideSafeArea();
    }

    private void DetachAdapter()
    {
        if (_boundAdapter is not null)
        {
            _boundAdapter.ModeChanged -= OnModeChanged;
            _boundAdapter = null;
        }
    }

    private void OnModeChanged(TouchTapMode _) => RefreshButtonVisuals();

    private void BuildStyles()
    {
        _normalStyle = new StyleBoxFlat
        {
            BgColor = new Color(0.11f, 0.13f, 0.17f, 0.94f),
            BorderColor = new Color(0.36f, 0.41f, 0.48f, 0.85f),
            BorderWidthLeft = 1,
            BorderWidthTop = 1,
            BorderWidthRight = 1,
            BorderWidthBottom = 1,
            CornerRadiusTopLeft = 6,
            CornerRadiusTopRight = 6,
            CornerRadiusBottomLeft = 6,
            CornerRadiusBottomRight = 6,
            ContentMarginLeft = 10,
            ContentMarginRight = 10,
            ContentMarginTop = 6,
            ContentMarginBottom = 6
        };

        _activeStyle = new StyleBoxFlat
        {
            BgColor = new Color(0.80f, 0.60f, 0.22f, 0.98f),
            BorderColor = new Color(0.98f, 0.88f, 0.56f, 1.0f),
            BorderWidthLeft = 2,
            BorderWidthTop = 2,
            BorderWidthRight = 2,
            BorderWidthBottom = 2,
            CornerRadiusTopLeft = 6,
            CornerRadiusTopRight = 6,
            CornerRadiusBottomLeft = 6,
            CornerRadiusBottomRight = 6,
            ContentMarginLeft = 10,
            ContentMarginRight = 10,
            ContentMarginTop = 6,
            ContentMarginBottom = 6
        };
    }

    private void BuildOverlay(PlatformProfile profile)
    {
        _pillFrame = new PanelContainer
        {
            Name = "AndroidTapModePillFrame",
            MouseFilter = Control.MouseFilterEnum.Stop
        };
        _pillFrame.AddThemeStyleboxOverride("panel", new StyleBoxFlat
        {
            BgColor = new Color(0.06f, 0.08f, 0.10f, 0.84f),
            BorderColor = new Color(0.45f, 0.39f, 0.26f, 0.80f),
            BorderWidthLeft = 1,
            BorderWidthTop = 1,
            BorderWidthRight = 1,
            BorderWidthBottom = 1,
            CornerRadiusTopLeft = 8,
            CornerRadiusTopRight = 8,
            CornerRadiusBottomLeft = 8,
            CornerRadiusBottomRight = 8,
            ContentMarginLeft = 6,
            ContentMarginRight = 6,
            ContentMarginTop = 5,
            ContentMarginBottom = 5
        });
        AddChild(_pillFrame);

        _pillRow = new HBoxContainer { Name = "AndroidTapModeRow" };
        _pillRow.AddThemeConstantOverride("separation", 6);
        _pillFrame.AddChild(_pillRow);

        var minH = MathF.Max(48f, PlatformProfile.ClampTouchTarget(48f, profile));
        var fontSize = (int)MathF.Round(13f * Math.Clamp(profile.UiScaleFactor, 1.0f, 1.35f));

        AddPill(TouchTapMode.Select, "Выбор", minH, fontSize, () => _boundAdapter?.SetTapMode(TouchTapMode.Select));
        AddPill(TouchTapMode.Order, "Приказ", minH, fontSize, () => _boundAdapter?.PressOrderModeButton());
        AddPill(TouchTapMode.BoxSelect, "Рамка", minH, fontSize, () => _boundAdapter?.SetTapMode(TouchTapMode.BoxSelect));
        AddPill(TouchTapMode.Pan, "Карта", minH, fontSize, () => _boundAdapter?.SetTapMode(TouchTapMode.Pan));
    }

    private void AddPill(TouchTapMode mode, string fallback, float minH, int fontSize, Action onClick)
    {
        var btn = new Button
        {
            Name = "MobileTapMode_" + mode,
            Text = fallback,
            FocusMode = Control.FocusModeEnum.None,
            CustomMinimumSize = new Vector2(MathF.Max(74f, minH), minH)
        };
        btn.AddThemeFontSizeOverride("font_size", fontSize);
        btn.Pressed += () => onClick?.Invoke();
        _pillRow.AddChild(btn);
        _buttons[mode] = btn;
    }

    private void RefreshButtonVisuals()
    {
        if (_boundAdapter is null) return;
        foreach (var pair in _buttons)
        {
            var mode = pair.Key;
            var btn = pair.Value;
            var active = mode == _boundAdapter.ActiveMode;
            var style = active ? _activeStyle : _normalStyle;
            btn.AddThemeStyleboxOverride("normal", style);
            btn.AddThemeStyleboxOverride("hover", style);
            btn.AddThemeStyleboxOverride("pressed", style);
            btn.AddThemeColorOverride("font_color", active ? new Color(0.08f, 0.08f, 0.09f) : new Color(0.92f, 0.94f, 0.96f));

            if (mode == TouchTapMode.Order && active)
            {
                btn.Text = _boundAdapter.IsStickyOrder
                    ? LocOr("mobile.mode.order.sticky", "Приказ (фикс.)")
                    : LocOr("mobile.mode.order.oneshot", "Приказ (1×)");
            }
            else
            {
                btn.Text = LocOr(TouchTapModeController.ShortLocalizationKey(mode), mode switch
                {
                    TouchTapMode.Select => "Выбор",
                    TouchTapMode.Order => "Приказ",
                    TouchTapMode.BoxSelect => "Рамка",
                    TouchTapMode.Pan => "Карта",
                    _ => "Выбор"
                });
            }
            btn.TooltipText = LocOr(TouchTapModeController.TooltipLocalizationKey(mode), "");
        }
    }

    private static string LocOr(string key, string fallback)
    {
        try
        {
            var resolved = Loc.Get(key);
            return string.IsNullOrWhiteSpace(resolved) || resolved == key ? fallback : resolved;
        }
        catch
        {
            return fallback;
        }
    }

    private void PositionInsideSafeArea()
    {
        if (_pillFrame is null) return;
        var vp = GetViewport()?.GetVisibleRect().Size ?? new Vector2(1280f, 720f);
        var profile = GodotPlatformBridge.Refresh(vp.Y);
        var usable = profile.SafeArea.ApplyToViewport(vp.X, vp.Y);
        _pillFrame.ResetSize();
        var size = _pillFrame.GetCombinedMinimumSize();
        // Top-right corner inside SafeArea, tucked just below top date/resource bar (~64px)
        var x = MathF.Max(usable.X + 12f, usable.X + usable.Width - size.X - 12f);
        var y = usable.Y + 66f;
        _pillFrame.Position = new Vector2(x, y);
    }

    private static GlobePresentation FindGlobe(Node root)
    {
        if (root is GlobePresentation g) return g;
        foreach (var child in root.GetChildren())
        {
            var found = FindGlobe(child);
            if (found is not null) return found;
        }
        return null;
    }
}
