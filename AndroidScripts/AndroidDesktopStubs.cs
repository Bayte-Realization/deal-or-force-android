using Godot;

namespace DealOrForce;

/// <summary>
/// Minimal Android-only no-op stub for the desktop release-gate probe (<c>Tools/ExportVerification</c>),
/// keeping the Android thin-shell free of desktop test-probe code while compiling <c>MainMenuScene.cs</c> unchanged.
/// </summary>
public static class ExportVerification
{
    public static void AttachIfRequested(Node host) { }
}
