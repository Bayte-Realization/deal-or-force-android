using DealOrForce.Platform;
using Godot;

namespace DealOrForce.AndroidShell;

/// <summary>
/// Lightweight, zero-UI autoload lifecycle bridge for the Android &amp; BlueStacks client.
/// Anchors the Android writable filesystem (<c>user://</c>), initializes <see cref="GodotPlatformBridge"/>,
/// and binds <see cref="GlobePresentation.BindAndroidTapModeBoxSelection"/> once per live globe so
/// <see cref="TouchTapMode.BoxSelect"/> marquee selection and mobile shader <c>quality_tier</c> work
/// seamlessly without overlapping any menus, Country Picker, or HUD.
///
/// The compact Sovereign Brass 4-mode touch bar now lives natively inside <c>ShellMapBarView.cs</c>
/// (visible only during active campaigns).
/// </summary>
public partial class AndroidCampaignOverlay : Node
{
    private Node _lastScene;
    private GlobePresentation _globe;
    private double _rescanCooldown;

    public override void _Ready()
    {
        ProcessMode = ProcessModeEnum.Always;
        AndroidBootEntry.AnchorAndroidFileSystem();
        var vp = GetViewport();
        if (vp is not null) vp.PhysicsObjectPicking = false;
        GodotPlatformBridge.EnsureInitialized(vp?.GetVisibleRect().Size.Y ?? 720f);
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
        }

        if (_globe is null || !IsInstanceValid(_globe))
        {
            _rescanCooldown -= delta;
            if (_rescanCooldown <= 0.0 && currentScene is not null)
            {
                _rescanCooldown = 0.4;
                _globe = FindGlobe(currentScene);
                if (_globe is not null)
                    _globe.BindAndroidTapModeBoxSelection();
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
