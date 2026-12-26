// SPDX-License-Identifier: GPL-3.0-or-later
package com.godot.game;

import android.content.Context;
import android.os.Bundle;
import android.os.PowerManager;
import android.util.Log;
import android.view.LayoutInflater;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;

import org.godotengine.godot.GodotFragment;

/**
 * An activity launched while the display sleeps may resume, pause and stop
 * before the renderer presents its first buffer. In that case the first
 * surface can be destroyed while the engine is still starting. Attach the
 * engine view to the window only on an interactive resume. Subsequent
 * lifecycle calls always belong to Godot.
 */
public final class FirstSurfaceFragment extends GodotFragment {
    private FrameLayout host;
    private View pending;
    private final Runnable attachWhenReady = this::attachEngine;

    @Override public View onCreateView(LayoutInflater inflater, ViewGroup parent, Bundle state) {
        View engine = super.onCreateView(inflater, parent, state);
        if (engine == null || interactive(engine.getContext())) return engine;
        host = new FrameLayout(engine.getContext());
        pending = engine;
        Log.i("DoFSurface", "Waiting for an interactive display before first attach");
        return host;
    }

    private static boolean interactive(Context context) {
        PowerManager power = (PowerManager) context.getSystemService(Context.POWER_SERVICE);
        return power == null || power.isInteractive();
    }

    @Override public void onResume() {
        super.onResume();
        if (pending != null) host.postOnAnimation(attachWhenReady);
    }

    private void attachEngine() {
        if (pending == null || !isResumed()) return;
        if (!interactive(host.getContext()) || !host.isAttachedToWindow() ||
                host.getWindowVisibility() != View.VISIBLE) {
            host.postDelayed(attachWhenReady, 80);
            return;
        }
        View engine = pending;
        pending = null;
        host.addView(engine, FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT);
        Log.i("DoFSurface", "Engine view attached after resume");
    }

    @Override public void onPause() {
        if (host != null) host.removeCallbacks(attachWhenReady);
        super.onPause();
    }

    @Override public void onDestroyView() {
        if (host != null) host.removeCallbacks(attachWhenReady);
        pending = null;
        host = null;
        super.onDestroyView();
    }
}
