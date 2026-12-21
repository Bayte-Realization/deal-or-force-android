using System;
using DealOrForce.Platform;
using Godot;

namespace DealOrForce.AndroidShell;

/// <summary>
/// Lightweight, zero-UI autoload lifecycle bridge for the Android &amp; BlueStacks client.
/// Anchors the Android writable filesystem (<c>user://</c>), initializes <see cref="GodotPlatformBridge"/>,
/// installs release/debug fatal exception logging hooks, and binds <see cref="GlobePresentation.BindAndroidTapModeBoxSelection"/>
/// once per live globe so <see cref="TouchTapMode.BoxSelect"/> marquee selection and mobile shader
/// <c>quality_tier</c> work seamlessly without overlapping any menus, Country Picker, or HUD.
///
/// The compact Sovereign Brass 4-mode touch bar now lives natively inside <c>ShellMapBarView.cs</c>
/// (visible only during active campaigns).
/// </summary>
public partial class AndroidCampaignOverlay : Node
{
    private static volatile bool _bootSequenceComplete;

    private Node _lastScene;
    private GlobePresentation _globe;
    private double _rescanCooldown;
    private bool _campaignSceneLogged;

    public override void _EnterTree()
    {
        InstallGlobalCrashHooks();
        AndroidBootEntry.AnchorAndroidFileSystem();
        BootCrashDiagnostics.BeginSession("AndroidOverlay",
            $"os={OS.GetName()} user_root={ProjectSettings.GlobalizePath("user://")}");
        LogBootStage("overlay_enter_tree",
            $"os={OS.GetName()} user_root={ProjectSettings.GlobalizePath("user://")}");
    }

    public override void _Ready()
    {
        ProcessMode = ProcessModeEnum.Always;
        AndroidBootEntry.AnchorAndroidFileSystem();
        var vp = GetViewport();
        if (vp is not null) vp.PhysicsObjectPicking = false;
        GodotPlatformBridge.EnsureInitialized(vp?.GetVisibleRect().Size.Y ?? 720f);
        LogBootStage("overlay_ready",
            $"renderer={RenderingServer.GetCurrentRenderingMethod()} adapter={RenderingServer.GetVideoAdapterName()}");
    }

    internal static void EnsureCrashLogPath()
    {
        BootCrashDiagnostics.InstallCrashHooks();
        _ = BootCrashDiagnostics.AccessibleLogDirectory;
    }

    internal static void LogBootStage(string stage, string detail = "")
    {
        var msg = string.IsNullOrWhiteSpace(detail)
            ? $"[android-boot] stage={stage}"
            : $"[android-boot] stage={stage} {detail}";
        GD.Print(msg);
        BootCrashDiagnostics.Step(stage, detail);
    }

    internal static void AppendFatalLog(string kind, string detail)
    {
        BootCrashDiagnostics.RecordTextCrash(kind, detail, fatal: true);
    }

    private static void InstallGlobalCrashHooks()
    {
        BootCrashDiagnostics.InstallCrashHooks();
    }

    public override void _Notification(int what)
    {
        if (what == NotificationCrash)
        {
            BootCrashDiagnostics.RecordTextCrash("Godot.NotificationCrash",
                $"Engine crash notification received at stage={BootCrashDiagnostics.LastStage}", fatal: true);
            return;
        }
        if (what == NotificationApplicationFocusIn || what == NotificationApplicationFocusOut)
        {
            BootCrashDiagnostics.Step(what == NotificationApplicationFocusIn ? "app_focus_in" : "app_focus_out");
            return;
        }
        if (what == NotificationApplicationResumed)
        {
            BootCrashDiagnostics.Step("app_resumed");
            return;
        }
        if (what == NotificationApplicationPaused)
        {
            BootCrashDiagnostics.Step("app_paused",
                $"managed_mb={GC.GetTotalMemory(false) / (1024.0 * 1024.0):0.0}");
            try
            {
                GodotPlatformBridge.NotifyApplicationPaused();
            }
            catch (Exception ex)
            {
                BootCrashDiagnostics.Step("app_paused_err", ex.Message);
            }
            return;
        }
        if (what == NotificationOsMemoryWarning)
        {
            BootCrashDiagnostics.Step("os_memory_warning",
                $"managed_mb={GC.GetTotalMemory(false) / (1024.0 * 1024.0):0.0}");
            try
            {
                GodotPlatformBridge.NotifyLowMemory();
            }
            catch
            {
            }
            return;
        }
        if (what != NotificationWMGoBackRequest || !IsInsideTree()) return;

        // Reuse the menu's and campaign's Escape handling, including modal priority.
        Input.ParseInputEvent(new InputEventKey { Keycode = Key.Escape, Pressed = true });
        Input.ParseInputEvent(new InputEventKey { Keycode = Key.Escape, Pressed = false });
    }

    public override void _Process(double delta)
    {
        var tree = GetTree();
        var currentScene = tree?.CurrentScene;
        if (!ReferenceEquals(currentScene, _lastScene))
        {
            _lastScene = currentScene;
            _globe = null;
            _rescanCooldown = 0.0;
            if (!_campaignSceneLogged && currentScene is DealOrForceGame)
            {
                _campaignSceneLogged = true;
                LogBootStage("campaign_scene_entered", currentScene.Name);
            }
        }

        if (_globe is null || !IsInstanceValid(_globe))
        {
            _rescanCooldown -= delta;
            if (_rescanCooldown <= 0.0 && currentScene is not null)
            {
                _rescanCooldown = 0.4;
                _globe = FindGlobe(currentScene);
                if (_globe is not null)
                {
                    _globe.BindAndroidTapModeBoxSelection();
                    if (!_bootSequenceComplete)
                    {
                        LogBootStage("first_globe_bound",
                            $"renderer={RenderingServer.GetCurrentRenderingMethod()}");
                        _bootSequenceComplete = true;
                    }
                }
            }
        }
        else if (_globe.AndroidTouchAdapter is not null)
        {
            // Idempotent (guarded by _androidBoxBridgeBound inside GlobePresentation.AndroidBridge).
            _globe.BindAndroidTapModeBoxSelection();
        }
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
