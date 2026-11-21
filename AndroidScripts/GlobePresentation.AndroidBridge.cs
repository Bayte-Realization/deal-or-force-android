using DealOrForce.Platform;
using Godot;

namespace DealOrForce;

/// <summary>
/// Android thin-shell partial extension of <see cref="GlobePresentation"/> (compiled only in
/// <c>DealOrForceAndroid.csproj</c>, zero main-repo edits). Exposes the globe's
/// <see cref="TouchCameraAdapter"/> to the top-corner 4-mode Tap-Mode Pill Bar and connects
/// <see cref="TouchTapMode.BoxSelect"/> marquee drags directly into <see cref="DispatchBoxUnitSelection"/>.
/// </summary>
public sealed partial class GlobePresentation
{
    private bool _androidBoxBridgeBound;

    /// <summary>Desktop ExportVerification stub so GlobeWeather compiles cleanly without Tools/ExportVerification.</summary>
    private double? VerificationWeatherTime => null;

    internal TouchCameraAdapter AndroidTouchAdapter => _touchAdapter;
    internal bool AndroidInputBlocked => LoadingInputBlocked || MediaLibraryInputBlocked || MapLayerDrawerInputBlocked;

    internal void BindAndroidTapModeBoxSelection()
    {
        if (_androidBoxBridgeBound || _touchAdapter is null) return;
        _androidBoxBridgeBound = true;

        _touchAdapter.BoxSelectUpdated += rect =>
        {
            _boxSelecting = true;
            _boxRegions = false;
            _boxStart = rect.Position;
            _boxCurrent = rect.Position + rect.Size;
            QueueRedraw();
        };

        _touchAdapter.BoxSelectCompleted += rect =>
        {
            _boxSelecting = false;
            _boxRegions = false;
            _boxStart = rect.Position;
            _boxCurrent = rect.Position + rect.Size;
            if (rect.Size.Length() >= 12f)
                DispatchBoxUnitSelection(rect);
            QueueRedraw();
        };

        // Ensure mobile shader quality_tier (MobileMedium/MobileLow) is pushed immediately.
        ApplyShaderQualityTier(force: true);
    }
}
