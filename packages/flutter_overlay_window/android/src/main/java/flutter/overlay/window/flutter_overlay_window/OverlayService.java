package flutter.overlay.window.flutter_overlay_window;

import android.annotation.SuppressLint;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.drawable.Drawable;
import android.graphics.PixelFormat;
import android.app.PendingIntent;
import android.graphics.Point;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.IBinder;
import android.util.DisplayMetrics;
import android.util.Log;
import android.util.TypedValue;
import android.widget.ImageView;
import android.view.Display;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;

import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import androidx.core.app.NotificationCompat;

import java.util.HashMap;
import java.util.Map;
import java.util.Timer;
import java.util.TimerTask;
import android.content.SharedPreferences;

import io.flutter.embedding.android.FlutterTextureView;
import io.flutter.embedding.android.FlutterView;
import io.flutter.FlutterInjector;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineCache;
import io.flutter.embedding.engine.FlutterEngineGroup;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.plugin.common.BasicMessageChannel;
import io.flutter.plugin.common.JSONMessageCodec;
import io.flutter.plugin.common.MethodChannel;

public class OverlayService extends Service implements View.OnTouchListener {
    private final int DEFAULT_NAV_BAR_HEIGHT_DP = 48;
    private final int DEFAULT_STATUS_BAR_HEIGHT_DP = 25;
    private int mScreenHeight = -1;
    private float mDensity = -1;
    private Integer mStatusBarHeight = -1;
    private Integer mNavigationBarHeight = -1;
    private Resources mResources;
    public static final String INTENT_EXTRA_IS_CLOSE_WINDOW = "IsCloseWindow";
    private static OverlayService instance;
    public static boolean isRunning = false;
    private WindowManager windowManager = null;
    private FlutterView flutterView;
    private MethodChannel flutterChannel;
    private BasicMessageChannel<Object> overlayMessageChannel;
    private final WindowSetup windowSetup = WindowSetup.getInstance();
    private Handler mAnimationHandler = new Handler(Looper.getMainLooper());
    private float lastX, lastY;
    private float dragRemainderX, dragRemainderY; // accumulate sub-pixel drag deltas
    private int lastYPosition;
    private boolean dragging;
    private boolean isOverlayWindowVisible = true;
    private int dragSlopSquared = 576; // (24px)^2, overwritten by system touch slop in onCreate
    /** Sentinel used by the Dart API for "cover the whole display". */
    private static final int FULL_COVER = -1999;
    private Point szWindow = new Point();
    private Timer mTrayAnimationTimer;
    private TrayAnimationTimerTask mTrayTimerTask;

    private ImageView dismissView;
    private DismissDrawable dismissDrawable;
    private boolean dismissHovered;

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @RequiresApi(api = Build.VERSION_CODES.M)
    @Override
    public void onDestroy() {
        Log.d("OverLay", "Destroying the overlay window service");
        if (mTrayAnimationTimer != null) {
            mTrayAnimationTimer.cancel();
            mTrayAnimationTimer = null;
        }
        if (mTrayTimerTask != null) {
            mTrayTimerTask.cancel();
            mTrayTimerTask = null;
        }
        removeDismissView();
        removeOverlayView();
        isRunning = false;
        NotificationManager notificationManager = (NotificationManager) getApplicationContext().getSystemService(Context.NOTIFICATION_SERVICE);
        if (notificationManager != null) {
            notificationManager.cancel(OverlayConstants.NOTIFICATION_ID);
        }
        // The engine stays cached so reopening the overlay is instant. Pause it so the
        // detached isolate stops requesting frames (tickers, grain animation timers)
        // while the overlay is closed.
        FlutterEngine engine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);
        if (engine != null) {
            engine.getLifecycleChannel().appIsPaused();
        }
        instance = null;
    }

    @RequiresApi(api = Build.VERSION_CODES.JELLY_BEAN_MR1)
    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        mResources = getApplicationContext().getResources();
        if (intent == null) {
            return START_STICKY;
        }

        boolean isCloseWindow = intent.getBooleanExtra(INTENT_EXTRA_IS_CLOSE_WINDOW, false);
        if (isCloseWindow) {
            cleanupAndStopSelf();
            return START_NOT_STICKY;
        }

        // A second start request (tile tapped twice, showOverlay called again while
        // the overlay is alive) must reuse the attached view instead of adding a
        // second FlutterView to the same engine.
        if (flutterView != null && windowManager != null) {
            Log.d("OverlayService", "Overlay already attached, reusing existing view");
            applyOverlayVisible(true);
            return START_STICKY;
        }

        FlutterEngine engine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);
        if (engine == null) {
            Log.e("OverlayService", "Overlay engine is not available, stopping service");
            stopSelf(startId);
            return START_NOT_STICKY;
        }

        isRunning = true;
        Log.d("onStartCommand", "Service started");
        engine.getLifecycleChannel().appIsResumed();
        flutterView = new FlutterView(getApplicationContext(), new FlutterTextureView(getApplicationContext()));
        flutterView.attachToFlutterEngine(engine);
        // This view is a display filter, so Android must not inset its Flutter
        // viewport around the status/navigation bars.
        flutterView.setFitsSystemWindows(false);
        boolean wantsFocus = (windowSetup.getFlag() & WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE) == 0;
        flutterView.setFocusable(wantsFocus);
        flutterView.setFocusableInTouchMode(wantsFocus);
        flutterView.setBackgroundColor(Color.TRANSPARENT);
        flutterChannel.setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "updateFlag":
                    String flag = call.argument("flag");
                    updateOverlayFlag(result, flag);
                    break;
                case "updateOverlayPosition":
                    int x = call.<Integer>argument("x");
                    int y = call.<Integer>argument("y");
                    moveOverlay(x, y, result);
                    break;
                case "resizeOverlay":
                    int width = call.argument("width");
                    int height = call.argument("height");
                    boolean enableDrag = call.argument("enableDrag");
                    resizeOverlay(width, height, enableDrag, result);
                    break;
                case "shouldShowOverlay":
                    // Check app exclusion via SharedPreferences (written by ExcludedAppsService)
                    boolean excluded = isCurrentAppExcluded();
                    result.success(!excluded);
                    break;
            }
        });
        overlayMessageChannel.setMessageHandler((message, reply) -> {
            windowSetup.getMessenger().send(message);
        });
        windowManager = (WindowManager) getSystemService(WINDOW_SERVICE);
        if (windowManager == null) {
            Log.e("OverlayService", "WindowManager unavailable, stopping service");
            cleanupAndStopSelf();
            return START_NOT_STICKY;
        }

        refreshWindowMetrics();

        int startX = intent.getIntExtra("startX", OverlayConstants.DEFAULT_XY);
        int startY = intent.getIntExtra("startY", OverlayConstants.DEFAULT_XY);
        WindowManager.LayoutParams params = buildLayoutParams(startX, startY);
        flutterView.setOnTouchListener(this);
        try {
            windowManager.addView(flutterView, params);
        } catch (RuntimeException e) {
            Log.e("OverlayService", "Unable to add overlay window", e);
            cleanupAndStopSelf();
            return START_NOT_STICKY;
        }
        isOverlayWindowVisible = true;
        refreshVisibility();
        return START_STICKY;
    }

    /**
     * Builds the window layout used at startup. Full-cover overlays are anchored to
     * the top-left of the real display with MATCH_PARENT bounds so the window and
     * the Flutter viewport always describe the same rectangle, in any orientation.
     */
    private WindowManager.LayoutParams buildLayoutParams(int startX, int startY) {
        boolean fullCover = isFullCover();
        int width = fullCover
                ? WindowManager.LayoutParams.MATCH_PARENT
                : resolveDimension(windowSetup.getWidth());
        int height = fullCover
                ? WindowManager.LayoutParams.MATCH_PARENT
                : resolveDimension(windowSetup.getHeight());

        int x = 0;
        int y = 0;
        int gravity = Gravity.TOP | Gravity.START;
        if (!fullCover) {
            x = startX == OverlayConstants.DEFAULT_XY ? 0 : dpToPx(startX);
            y = startY == OverlayConstants.DEFAULT_XY ? 0 : dpToPx(startY);
            gravity = windowSetup.getGravity();
        }

        int type = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                : WindowManager.LayoutParams.TYPE_PHONE;
        WindowManager.LayoutParams params = new WindowManager.LayoutParams(
                width,
                height,
                x,
                y,
                type,
                buildWindowFlags(),
                PixelFormat.TRANSLUCENT
        );
        params.gravity = gravity;
        // Never dim the whole window: opacity is expressed per pixel by Flutter so
        // the sliders match what the user actually sees.
        params.alpha = 1f;
        applyEdgeToEdgeParams(params);
        applyCutoutMode(params);
        if (!fullCover) {
            clampParamsToScreen(params);
        }
        return params;
    }

    private boolean isFullCover() {
        return windowSetup.getHeight() == FULL_COVER;
    }

    private static int resolveDimension(int value) {
        if (value == -1 || value == FULL_COVER) {
            return WindowManager.LayoutParams.MATCH_PARENT;
        }
        return value;
    }

    private int buildWindowFlags() {
        return windowSetup.getFlag()
                | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                | WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED;
    }

    private static void applyCutoutMode(WindowManager.LayoutParams params) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            params.layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS;
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            params.layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
        }
    }

    private void refreshWindowMetrics() {
        if (windowManager == null) return;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            android.graphics.Rect bounds = windowManager.getMaximumWindowMetrics().getBounds();
            szWindow.set(bounds.width(), bounds.height());
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.JELLY_BEAN_MR1) {
            Display display = windowManager.getDefaultDisplay();
            DisplayMetrics dm = new DisplayMetrics();
            display.getRealMetrics(dm);
            szWindow.set(dm.widthPixels, dm.heightPixels);
        } else {
            Display display = windowManager.getDefaultDisplay();
            DisplayMetrics dm = new DisplayMetrics();
            display.getMetrics(dm);
            szWindow.set(dm.widthPixels, dm.heightPixels);
        }
    }

    /**
     * The service and its Flutter engine outlive activity configuration changes.
     * Full-cover windows use MATCH_PARENT so the framework relayouts them; floating
     * windows are re-clamped to the new display bounds.
     */
    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        if (windowManager == null || flutterView == null) return;

        mScreenHeight = -1;
        mStatusBarHeight = -1;
        mNavigationBarHeight = -1;
        refreshWindowMetrics();

        WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
        if (isFullCover()) {
            params.width = WindowManager.LayoutParams.MATCH_PARENT;
            params.height = WindowManager.LayoutParams.MATCH_PARENT;
            params.x = 0;
            params.y = 0;
            params.gravity = Gravity.TOP | Gravity.START;
            applyEdgeToEdgeParams(params);
            applyCutoutMode(params);
        } else {
            clampParamsToScreen(params);
        }
        windowManager.updateViewLayout(flutterView, params);
        refreshVisibility();
    }


    private void cleanupAndStopSelf() {
        removeOverlayView();
        isRunning = false;
        stopSelf();
    }

    /**
     * Detaches the overlay view from the window manager and the shared engine.
     * Safe to call more than once and when startup failed halfway through.
     */
    private void removeOverlayView() {
        FlutterView view = flutterView;
        WindowManager manager = windowManager;
        flutterView = null;
        windowManager = null;
        if (manager != null && view != null) {
            try {
                manager.removeViewImmediate(view);
            } catch (IllegalArgumentException e) {
                Log.w("OverlayService", "Overlay view was not attached", e);
            }
        }
        if (view != null) {
            try {
                view.detachFromFlutterEngine();
            } catch (RuntimeException e) {
                Log.w("OverlayService", "Unable to detach overlay view", e);
            }
        }
        isOverlayWindowVisible = true;
    }


    private int screenHeight() {
        if (mScreenHeight == -1) {
            // Use the full physical display height, including the system bars, so
            // the overlay can extend edge-to-edge behind them.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                mScreenHeight = windowManager.getMaximumWindowMetrics().getBounds().height();
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.JELLY_BEAN_MR1) {
                Display display = windowManager.getDefaultDisplay();
                DisplayMetrics dm = new DisplayMetrics();
                display.getRealMetrics(dm);
                mScreenHeight = dm.heightPixels;
            } else {
                Display display = windowManager.getDefaultDisplay();
                DisplayMetrics dm = new DisplayMetrics();
                display.getMetrics(dm);
                mScreenHeight = dm.heightPixels;
            }
        }
        return mScreenHeight;
    }

    private int statusBarHeightPx() {
        if (mStatusBarHeight == -1) {
            int statusBarHeightId = mResources.getIdentifier("status_bar_height", "dimen", "android");

            if (statusBarHeightId > 0) {
                mStatusBarHeight = mResources.getDimensionPixelSize(statusBarHeightId);
            } else {
                mStatusBarHeight = dpToPx(DEFAULT_STATUS_BAR_HEIGHT_DP);
            }
        }

        return mStatusBarHeight;
    }

    int navigationBarHeightPx() {
        if (mNavigationBarHeight == -1) {
            int navBarHeightId = mResources.getIdentifier("navigation_bar_height", "dimen", "android");

            if (navBarHeightId > 0) {
                mNavigationBarHeight = mResources.getDimensionPixelSize(navBarHeightId);
            } else {
                mNavigationBarHeight = dpToPx(DEFAULT_NAV_BAR_HEIGHT_DP);
            }
        }

        return mNavigationBarHeight;
    }

    /**
     * Full display boundaries. The overlay is drawn edge-to-edge, so it is not
     * constrained to the area left over after the status and navigation bars.
     */
    private int[] getSafeBoundaries() {
        return new int[]{0, 0, szWindow.x, szWindow.y};
    }

    /**
     * Apply soft boundary constraints during dragging - allows more freedom while keeping overlay visible
     */
    private void applySoftBoundaryConstraints(WindowManager.LayoutParams params, int overlayWidth, int overlayHeight) {
        int[] bounds = getSafeBoundaries();
        int leftBound = bounds[0];
        int topBound = bounds[1];
        int rightBound = bounds[2];
        int bottomBound = bounds[3];

        // During dragging, allow the overlay to go partially off-screen but keep at least 20% visible
        // Keep 50% of the icon on-screen (only 50% can go past the edge)
        int minVisibleWidth = (int) (overlayWidth * 0.50f);
        int minVisibleHeight = (int) (overlayHeight * 0.50f);
        int allowedOffscreenX = overlayWidth - minVisibleWidth;
        int allowedOffscreenY = overlayHeight - minVisibleHeight;

        if ((windowSetup.getGravity() & Gravity.RIGHT) == Gravity.RIGHT) {
            // Right-based coordinate system - allow going off edges symmetrically
            int originalX = params.x;
            int minX = -allowedOffscreenX;
            int maxX = rightBound - minVisibleWidth;
            params.x = Math.max(minX, Math.min(params.x, maxX));
            if (originalX != params.x) {
                Log.d("OverlayService", "SOFT RIGHT gravity: X constrained from " + originalX + " to " + params.x);
            }
        } else if ((windowSetup.getGravity() & Gravity.LEFT) == Gravity.LEFT) {
            // Left-based coordinate system - allow going off edges symmetrically
            int originalX = params.x;
            int minX = leftBound - allowedOffscreenX;
            int maxX = rightBound - minVisibleWidth;
            params.x = Math.max(minX, Math.min(params.x, maxX));
            if (originalX != params.x) {
                Log.d("OverlayService", "SOFT LEFT gravity: X constrained from " + originalX + " to " + params.x);
            }
        } else {
            // Center-based coordinate system - allow going off edges symmetrically
            int originalX = params.x;
            int minX = leftBound - (szWindow.x / 2) + (overlayWidth / 2) - allowedOffscreenX;
            int maxX = rightBound - (szWindow.x / 2) - (overlayWidth / 2) + allowedOffscreenX;
            params.x = Math.max(minX, Math.min(params.x, maxX));
            if (originalX != params.x) {
                Log.d("OverlayService", "SOFT CENTER gravity: X constrained from " + originalX + " to " + params.x);
            }
        }

        if ((windowSetup.getGravity() & Gravity.BOTTOM) == Gravity.BOTTOM) {
            // Bottom-based coordinate system - allow going off edges symmetrically
            int originalY = params.y;
            int minY = -allowedOffscreenY;
            int maxY = bottomBound - minVisibleHeight;
            params.y = Math.max(minY, Math.min(params.y, maxY));
            if (originalY != params.y) {
                Log.d("OverlayService", "SOFT BOTTOM gravity: Y constrained from " + originalY + " to " + params.y);
            }
        } else if ((windowSetup.getGravity() & Gravity.TOP) == Gravity.TOP) {
            // Top-based coordinate system - allow going off edges symmetrically
            int originalY = params.y;
            int minY = topBound - allowedOffscreenY;
            int maxY = bottomBound - minVisibleHeight;
            params.y = Math.max(minY, Math.min(params.y, maxY));
            if (originalY != params.y) {
                Log.d("OverlayService", "SOFT TOP gravity: Y constrained from " + originalY + " to " + params.y);
            }
        } else {
            // Center-based coordinate system - allow going off edges symmetrically
            int originalY = params.y;
            int minY = topBound - (szWindow.y / 2) + (overlayHeight / 2) - allowedOffscreenY;
            int maxY = bottomBound - (szWindow.y / 2) - (overlayHeight / 2) + allowedOffscreenY;
            params.y = Math.max(minY, Math.min(params.y, maxY));
            if (originalY != params.y) {
                Log.d("OverlayService", "SOFT CENTER gravity: Y constrained from " + originalY + " to " + params.y);
            }
        }
    }

    /**
     * Apply safe boundary constraints to position based on gravity
     */
    private void constrainToSafeBoundaries(WindowManager.LayoutParams params, int overlayWidth, int overlayHeight) {
        int[] bounds = getSafeBoundaries();
        int leftBound = bounds[0];
        int topBound = bounds[1];
        int rightBound = bounds[2];
        int bottomBound = bounds[3];

        if ((windowSetup.getGravity() & Gravity.RIGHT) == Gravity.RIGHT) {
            // Right-based coordinate system
            // params.x is offset from right edge, 0 = right edge, positive = left of right edge
            int originalX = params.x;
            params.x = Math.max(0, Math.min(params.x, rightBound - overlayWidth));
            if (originalX != params.x) {
                Log.d("OverlayService", "RIGHT gravity: X constrained from " + originalX + " to " + params.x);
            }
        } else if ((windowSetup.getGravity() & Gravity.LEFT) == Gravity.LEFT) {
            // Left-based coordinate system
            // params.x is offset from left edge, 0 = left edge, positive = right of left edge
            int originalX = params.x;
            params.x = Math.max(leftBound, Math.min(params.x, rightBound - overlayWidth));
            if (originalX != params.x) {
                Log.d("OverlayService", "LEFT gravity: X constrained from " + originalX + " to " + params.x);
            }
        } else {
            // Center-based coordinate system
            // params.x is offset of window's center from screen's center
            // Ensure window's left edge >= leftBound and right edge <= rightBound
            int originalX = params.x;
            int minX_center_offset = leftBound - (szWindow.x / 2) + (overlayWidth / 2);
            int maxX_center_offset = rightBound - (szWindow.x / 2) - (overlayWidth / 2);
            params.x = Math.max(minX_center_offset, Math.min(params.x, maxX_center_offset));
            if (originalX != params.x) {
                Log.d("OverlayService", "CENTER gravity: X constrained from " + originalX + " to " + params.x +
                      " (min: " + minX_center_offset + ", max: " + maxX_center_offset + ")");
            }
        }

        if ((windowSetup.getGravity() & Gravity.BOTTOM) == Gravity.BOTTOM) {
            // Bottom-based coordinate system
            // params.y is offset from bottom edge, 0 = bottom edge, positive = above bottom edge
            int originalY = params.y;
            params.y = Math.max(0, Math.min(params.y, bottomBound - overlayHeight));
            if (originalY != params.y) {
                Log.d("OverlayService", "BOTTOM gravity: Y constrained from " + originalY + " to " + params.y);
            }
        } else if ((windowSetup.getGravity() & Gravity.TOP) == Gravity.TOP) {
            // Top-based coordinate system
            // params.y is offset from top edge, 0 = top edge, positive = below top edge
            int originalY = params.y;
            params.y = Math.max(topBound, Math.min(params.y, bottomBound - overlayHeight));
            if (originalY != params.y) {
                Log.d("OverlayService", "TOP gravity: Y constrained from " + originalY + " to " + params.y);
            }
        } else {
            // Center-based coordinate system
            // params.y is offset of window's center from screen's center
            // Ensure window's top edge >= topBound and bottom edge <= bottomBound
            int originalY = params.y;
            int minY_center_offset = topBound - (szWindow.y / 2) + (overlayHeight / 2);
            int maxY_center_offset = bottomBound - (szWindow.y / 2) - (overlayHeight / 2);
            params.y = Math.max(minY_center_offset, Math.min(params.y, maxY_center_offset));
            if (originalY != params.y) {
                Log.d("OverlayService", "CENTER gravity: Y constrained from " + originalY + " to " + params.y +
                      " (min: " + minY_center_offset + ", max: " + maxY_center_offset + ")");
            }
        }
    }


    private void clampParamsToScreen(WindowManager.LayoutParams params) {
        int[] bounds = getSafeBoundaries();
        // Size against the full physical display, never the system-bar-safe area.
        int width = OverlayBounds.resolveSize(params.width, flutterView.getWidth(), szWindow.x);
        int height = OverlayBounds.resolveSize(params.height, flutterView.getHeight(), szWindow.y);
        if (params.width != WindowManager.LayoutParams.WRAP_CONTENT) params.width = width;
        if (params.height != WindowManager.LayoutParams.WRAP_CONTENT) params.height = height;
        int gravity = windowSetup.getGravity();
        int horizontal = (gravity & Gravity.HORIZONTAL_GRAVITY_MASK) == Gravity.RIGHT ? 1
                : (gravity & Gravity.HORIZONTAL_GRAVITY_MASK) == Gravity.LEFT ? -1 : 0;
        int vertical = (gravity & Gravity.VERTICAL_GRAVITY_MASK) == Gravity.BOTTOM ? 1
                : (gravity & Gravity.VERTICAL_GRAVITY_MASK) == Gravity.TOP ? -1 : 0;
        params.x = OverlayBounds.constrainPosition(params.x, width, szWindow.x, bounds[0], bounds[2], horizontal);
        params.y = OverlayBounds.constrainPosition(params.y, height, szWindow.y, bounds[1], bounds[3], vertical);
    }

    /**
     * Lets the overlay extend under the status and navigation bars. Without
     * FLAG_LAYOUT_NO_LIMITS the system keeps the window inside the safe area.
     */
    private void applyEdgeToEdgeParams(WindowManager.LayoutParams params) {
        params.flags |= WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN;
        params.flags |= WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // Do not let the system inset the window for system bars.
            params.setFitInsetsTypes(0);
            params.setFitInsetsSides(0);
        }
    }

    private void updateOverlayFlag(MethodChannel.Result result, String flag) {
        if (windowManager != null && flutterView != null) {
            windowSetup.setFlag(flag);
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            params.flags = buildWindowFlags();
            applyEdgeToEdgeParams(params);
            params.alpha = isOverlayWindowVisible ? 1f : 0f;
            windowManager.updateViewLayout(flutterView, params);
            result.success(true);
        } else {
            result.success(false);
        }
    }

    private void resizeOverlay(int width, int height, boolean enableDrag, MethodChannel.Result result) {
        if (windowManager != null && flutterView != null) {
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            windowSetup.setWidth(width);
            windowSetup.setHeight(height);
            params.width = resolveDimension(width);
            params.height = resolveDimension(height);
            windowSetup.setEnableDrag(enableDrag);
            if (isFullCover()) {
                params.x = 0;
                params.y = 0;
                params.gravity = Gravity.TOP | Gravity.START;
            } else if (isOverlayWindowVisible) {
                clampParamsToScreen(params);
            }
            windowManager.updateViewLayout(flutterView, params);
            result.success(true);
        } else {
            result.success(false);
        }
    }

    private void moveOverlay(int x, int y, MethodChannel.Result result) {
        if (windowManager != null && flutterView != null) {
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            params.x = (x == -1999 || x == -1) ? 0 : dpToPx(x);
            params.y = (y == -1999 || y == -1) ? 0 : dpToPx(y);
            if (isFullCover()) {
                params.x = 0;
                params.y = 0;
            } else if (isOverlayWindowVisible) {
                clampParamsToScreen(params);
            }
            windowManager.updateViewLayout(flutterView, params);
            if (result != null)
                result.success(true);
        } else {
            if (result != null)
                result.success(false);
        }
    }


    public static Map<String, Double> getCurrentPosition() {
        if (instance != null && instance.flutterView != null) {
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) instance.flutterView.getLayoutParams();
            Map<String, Double> position = new HashMap<>();
            position.put("x", instance.pxToDp(params.x));
            position.put("y", instance.pxToDp(params.y));
            return position;
        }
        return null;
    }

    public static boolean updateOverlay(int x, int y, int width, int height, boolean enableDrag) {
        if (instance != null && instance.flutterView != null && instance.windowManager != null) {
            if (instance.mTrayAnimationTimer != null) {
                instance.mTrayAnimationTimer.cancel();
                instance.mTrayAnimationTimer = null;
            }
            if (instance.mTrayTimerTask != null) {
                instance.mTrayTimerTask.cancel();
                instance.mTrayTimerTask = null;
            }
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) instance.flutterView.getLayoutParams();
            instance.windowSetup.setWidth(width);
            instance.windowSetup.setHeight(height);
            params.x = width == -1 ? 0 : instance.dpToPx(x);
            params.y = height == -1 ? 0 : instance.dpToPx(y);
            params.width = instance.resolveDimension(width);
            params.height = instance.resolveDimension(height);
            instance.windowSetup.setEnableDrag(enableDrag);
            if (instance.isFullCover()) {
                params.x = 0;
                params.y = 0;
                params.gravity = Gravity.TOP | Gravity.START;
            } else if (instance.isOverlayWindowVisible) {
                instance.clampParamsToScreen(params);
            }
            instance.windowManager.updateViewLayout(instance.flutterView, params);
            return true;
        }
        return false;
    }

    public static Map<String, Double> getScreenSize() {
        if (instance != null && instance.szWindow.x > 0 && instance.szWindow.y > 0) {
            Map<String, Double> size = new HashMap<>();
            size.put("width", instance.pxToDp(instance.szWindow.x));
            size.put("height", instance.pxToDp(instance.szWindow.y));
            return size;
        }
        return null;
    }

    public static boolean moveOverlay(int x, int y) {
        if (instance != null && instance.flutterView != null) {
            if (instance.windowManager != null) {
                WindowManager.LayoutParams params = (WindowManager.LayoutParams) instance.flutterView.getLayoutParams();
                params.x = (x == -1999 || x == -1) ? -1 : instance.dpToPx(x);
                params.y = instance.dpToPx(y);
                if (instance.isOverlayWindowVisible) instance.clampParamsToScreen(params);
                instance.windowManager.updateViewLayout(instance.flutterView, params);
                return true;
            } else {
                return false;
            }
        } else {
            return false;
        }
    }


    public static boolean setOverlayVisible(boolean visible) {
        if (instance == null || instance.flutterView == null || instance.windowManager == null) {
            return false;
        }
        return instance.applyOverlayVisible(visible);
    }

    /**
     * Re-applies the exclusion rules to the live overlay window, without tearing the
     * Flutter engine down. Called by the accessibility service whenever the
     * foreground app changes and after the exclusion list is edited.
     */
    public static boolean refreshVisibility() {
        if (instance == null || instance.flutterView == null) {
            return false;
        }
        return instance.applyOverlayVisible(!instance.isCurrentAppExcluded());
    }

    private boolean applyOverlayVisible(boolean visible) {
        WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
        if (visible == isOverlayWindowVisible) {
            return true;
        }
        Log.d("OverlayService", "Overlay visibility -> " + visible);

        if (!visible) {
            if (mTrayAnimationTimer != null) {
                mTrayAnimationTimer.cancel();
                mTrayAnimationTimer = null;
            }
            if (mTrayTimerTask != null) {
                mTrayTimerTask.cancel();
                mTrayTimerTask = null;
            }
            removeDismissView();
            // Keep the window geometry untouched: resizing a live window while it is
            // hidden causes the next frame to be composited at the wrong size.
            params.alpha = 0f;
            flutterView.setVisibility(View.GONE);
            pauseOverlayEngine();
            isOverlayWindowVisible = false;
        } else {
            flutterView.setVisibility(View.VISIBLE);
            params.alpha = 1f;
            params.flags = buildWindowFlags();
            if (isFullCover()) {
                params.width = WindowManager.LayoutParams.MATCH_PARENT;
                params.height = WindowManager.LayoutParams.MATCH_PARENT;
                params.x = 0;
                params.y = 0;
                params.gravity = Gravity.TOP | Gravity.START;
            }
            applyEdgeToEdgeParams(params);
            resumeOverlayEngine();
            isOverlayWindowVisible = true;
        }

        windowManager.updateViewLayout(flutterView, params);
        return true;
    }

    private static void pauseOverlayEngine() {
        FlutterEngine engine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);
        if (engine != null) {
            engine.getLifecycleChannel().appIsPaused();
        }
    }

    private static void resumeOverlayEngine() {
        FlutterEngine engine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);
        if (engine != null) {
            engine.getLifecycleChannel().appIsResumed();
        }
    }

    @Override
    public void onCreate() {
        int slop = android.view.ViewConfiguration.get(this).getScaledTouchSlop();
        dragSlopSquared = slop * slop;

        // Get the cached FlutterEngine
        FlutterEngine flutterEngine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);

        if (flutterEngine == null) {
            // Handle the error if engine is not found
            Log.e("OverlayService", "Flutter engine not found, hence creating new flutter engine");
            FlutterEngineGroup engineGroup = new FlutterEngineGroup(this);
            DartExecutor.DartEntrypoint entryPoint = new DartExecutor.DartEntrypoint(
                FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                "overlayMain"
            );  // "overlayMain" is custom entry point

            flutterEngine = engineGroup.createAndRunEngine(this, entryPoint);

            // Cache the created FlutterEngine for future use
            FlutterEngineCache.getInstance().put(OverlayConstants.CACHED_TAG, flutterEngine);
        }


        // Create the MethodChannel with the properly initialized FlutterEngine
        if (flutterEngine != null) {
            flutterChannel = new MethodChannel(flutterEngine.getDartExecutor(), OverlayConstants.OVERLAY_TAG);
            overlayMessageChannel = new BasicMessageChannel(flutterEngine.getDartExecutor(), OverlayConstants.MESSENGER_TAG, JSONMessageCodec.INSTANCE);
        }

        createNotificationChannel();
        startForeground(OverlayConstants.NOTIFICATION_ID, buildNotification());
        instance = this;
    }

    public static boolean updateNotification() {
        if (instance == null) {
            return false;
        }
        NotificationManager manager = (NotificationManager) instance.getSystemService(Context.NOTIFICATION_SERVICE);
        manager.notify(OverlayConstants.NOTIFICATION_ID, instance.buildNotification());
        return true;
    }

    private Notification buildNotification() {
        Intent notificationIntent = new Intent(this, FlutterOverlayWindowPlugin.class);
        int pendingFlags = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ?
                PendingIntent.FLAG_IMMUTABLE : PendingIntent.FLAG_UPDATE_CURRENT;
        PendingIntent pendingIntent = PendingIntent.getActivity(this, 0, notificationIntent, pendingFlags);

        return new NotificationCompat.Builder(this, OverlayConstants.CHANNEL_ID)
                .setContentTitle(windowSetup.getOverlayTitle())
                .setContentText(windowSetup.getOverlayContent())
                .setSmallIcon(resolveNotificationIcon())
                .setContentIntent(pendingIntent)
                .setVisibility(windowSetup.getNotificationVisibility())
                .setSilent(true)
                .setOnlyAlertOnce(true)
                .setOngoing(true)
                .setPriority(NotificationCompat.PRIORITY_MIN)
                .setCategory(NotificationCompat.CATEGORY_SERVICE)
                .setShowWhen(false)
                .setSound(null)
                .setVibrate(new long[]{0L})
                .build();
    }

    private int resolveNotificationIcon() {
        String custom = windowSetup.getNotificationIcon();
        if (custom != null && !custom.isEmpty()) {
            int id = getDrawableResourceId("drawable", custom);
            if (id == 0) {
                id = getDrawableResourceId("mipmap", custom);
            }
            if (id != 0) {
                return id;
            }
            Log.w("OverlayService", "Notification icon '" + custom + "' not found in drawable or mipmap, using default");
        }
        int id = getDrawableResourceId("mipmap", "ic_launcher");
        return id != 0 ? id : R.drawable.notification_icon;
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel serviceChannel = new NotificationChannel(
                    OverlayConstants.CHANNEL_ID,
                    "Foreground Service Channel",
                    NotificationManager.IMPORTANCE_MIN
            );
            serviceChannel.setSound(null, null);
            serviceChannel.enableVibration(false);
            serviceChannel.setVibrationPattern(new long[]{0L});
            serviceChannel.setLockscreenVisibility(Notification.VISIBILITY_SECRET);
            serviceChannel.setShowBadge(false);
            NotificationManager manager = getSystemService(NotificationManager.class);
            assert manager != null;
            manager.createNotificationChannel(serviceChannel);
        }
    }

    private int getDrawableResourceId(String resType, String name) {
        return getApplicationContext().getResources().getIdentifier(name, resType, getApplicationContext().getPackageName());
    }

    private int dpToPx(float dp) {
        if (mDensity == -1) {
            mDensity = mResources.getDisplayMetrics().density;
        }
        return Math.round(dp * mDensity);
    }

    private double pxToDp(int px) {
        if (mDensity == -1) {
            mDensity = mResources.getDisplayMetrics().density;
        }
        return (double) px / mDensity;
    }

    private boolean inPortrait() {
        return mResources.getConfiguration().orientation == Configuration.ORIENTATION_PORTRAIT;
    }

    private void createDismissView() {
        DismissConfig config = windowSetup.getDismissConfig();
        if (config == null || dismissView != null || windowManager == null) return;
        int sizePx = dpToPx(config.size);
        // The window is enlarged to fit the target at activeScale; padding keeps it drawn at sizePx.
        int windowSizePx = Math.round(sizePx * config.activeScale);
        int padding = (windowSizePx - sizePx) / 2;
        dismissView = new ImageView(this);
        dismissView.setScaleType(ImageView.ScaleType.FIT_CENTER);
        dismissView.setPadding(padding, padding, padding, padding);
        Drawable resolved = null;
        if (config.icon != null && !config.icon.isEmpty()) {
            int id = getDrawableResourceId("drawable", config.icon);
            if (id == 0) id = getDrawableResourceId("mipmap", config.icon);
            if (id != 0) resolved = getResources().getDrawable(id, getTheme());
        }
        if (resolved != null) {
            dismissDrawable = null;
            dismissView.setImageDrawable(resolved);
        } else {
            dismissDrawable = new DismissDrawable(config, mResources.getDisplayMetrics().density);
            dismissView.setImageDrawable(dismissDrawable);
        }

        WindowManager.LayoutParams dismissParams = new WindowManager.LayoutParams(
                windowSizePx, windowSizePx,
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                        ? WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                        : WindowManager.LayoutParams.TYPE_PHONE,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                        | WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                        | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                        | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT);
        dismissParams.gravity = Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL;
        dismissParams.y = dpToPx(config.bottomMargin) - padding;
        dismissHovered = false;
        dismissView.setAlpha(0f);
        windowManager.addView(dismissView, dismissParams);
        dismissView.animate().alpha(1f).setDuration(150).start();
    }

    private void removeDismissView() {
        if (dismissView != null && windowManager != null) {
            windowManager.removeView(dismissView);
        }
        dismissView = null;
        dismissDrawable = null;
        dismissHovered = false;
    }

    private void updateDismissHover(MotionEvent event) {
        if (dismissView == null) return;
        boolean hovered = isOverDismissZone(event);
        if (hovered == dismissHovered) return;
        dismissHovered = hovered;
        DismissConfig config = windowSetup.getDismissConfig();
        if (dismissDrawable != null) dismissDrawable.setActive(hovered);
        float scale = hovered ? config.activeScale : 1f;
        dismissView.animate().scaleX(scale).scaleY(scale).setDuration(120).start();
        if (hovered && config.hapticFeedback && flutterView != null) {
            flutterView.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
        }
    }

    private boolean isOverDismissZone(MotionEvent event) {
        DismissConfig config = windowSetup.getDismissConfig();
        if (dismissView == null || config == null) return false;
        int sizePx = dpToPx(config.size);
        int centerX = szWindow.x / 2;
        int centerY = szWindow.y - dpToPx(config.bottomMargin) - sizePx / 2;
        return Math.abs(event.getRawX() - centerX) < sizePx
                && Math.abs(event.getRawY() - centerY) < sizePx;
    }

    @SuppressLint("ClickableViewAccessibility")
    @Override
    public boolean onTouch(View view, MotionEvent event) {
        if (windowManager == null || !isOverlayWindowVisible || !windowSetup.isEnableDrag()) {
            return false;
        }
        WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
        switch (event.getAction()) {
            case MotionEvent.ACTION_DOWN:
                // Cancel any ongoing tray animation to prevent interference
                if (mTrayAnimationTimer != null) {
                    mTrayAnimationTimer.cancel();
                    mTrayAnimationTimer = null;
                }
                if (mTrayTimerTask != null) {
                    mTrayTimerTask.cancel();
                    mTrayTimerTask = null;
                }

                dragging = false;
                lastX = event.getRawX();
                lastY = event.getRawY();
                dragRemainderX = 0f;
                dragRemainderY = 0f;
                return false;
            case MotionEvent.ACTION_MOVE:
                if (!dragging) {
                    float totalDx = event.getRawX() - lastX;
                    float totalDy = event.getRawY() - lastY;
                    if (totalDx * totalDx + totalDy * totalDy < dragSlopSquared) {
                        return false;
                    }
                    // Threshold crossed: begin drag smoothly from current position without a sudden jump
                    dragging = true;
                    lastX = event.getRawX();
                    lastY = event.getRawY();
                    // Cancel the pointer sequence Flutter already started tracking
                    MotionEvent cancel = MotionEvent.obtain(event);
                    cancel.setAction(MotionEvent.ACTION_CANCEL);
                    flutterView.onTouchEvent(cancel);
                    cancel.recycle();
                    return true;
                }
                float dx = event.getRawX() - lastX;
                float dy = event.getRawY() - lastY;
                lastX = event.getRawX();
                lastY = event.getRawY();
                updateOverlayPosition(params, dx, dy);
                dragging = true;
                createDismissView();
                updateDismissHover(event);
                return true;
            // case MotionEvent.ACTION_MOVE:
            //     float dx = event.getRawX() - lastX;
            //     float dy = event.getRawY() - lastY;
            //     if (!dragging && dx * dx + dy * dy < dragSlopSquared) {
            //         return false;
            //     }
            //     updateOverlayPosition(params, dx, dy);
            //     lastX = event.getRawX();
            //     lastY = event.getRawY();
            //     dragging = true;
            //     return true;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_CANCEL:
                if (dragging && isOverDismissZone(event)) {
                    removeDismissView();
                    cleanupAndStopSelf();
                    return true;
                }
                removeDismissView();
                lastYPosition = params.y;
                boolean wasDragging = dragging;
                dragging = false;  // Reset dragging state for next touch sequence

                if (wasDragging && !windowSetup.getPositionGravity().equals("none")) {
                    if (windowManager != null) {
                        startTrayAnimation(params);
                    }
                }
                return wasDragging;
        }
        return false;
    }

    private void updateOverlayPosition(WindowManager.LayoutParams params, float dx, float dy) {
        // During dragging, allow free movement but constrain to safe boundaries
        boolean invertX = windowSetup.getGravity() == (Gravity.TOP | Gravity.RIGHT)
                || windowSetup.getGravity() == (Gravity.CENTER | Gravity.RIGHT)
                || windowSetup.getGravity() == (Gravity.BOTTOM | Gravity.RIGHT);
        boolean invertY = windowSetup.getGravity() == (Gravity.BOTTOM | Gravity.LEFT)
                || windowSetup.getGravity() == Gravity.BOTTOM
                || windowSetup.getGravity() == (Gravity.BOTTOM | Gravity.RIGHT);

        // Accumulate float deltas (including leftover fractions from previous frame)
        // to prevent sub-pixel loss when dragging slowly
        float effectiveDx = dx * (invertX ? -1 : 1) + dragRemainderX;
        float effectiveDy = dy * (invertY ? -1 : 1) + dragRemainderY;
        int moveX = (int) effectiveDx;
        int moveY = (int) effectiveDy;
        dragRemainderX = effectiveDx - moveX;
        dragRemainderY = effectiveDy - moveY;

        // Apply movement
        int oldX = params.x;
        int oldY = params.y;
        params.x += moveX;
        params.y += moveY;

        Log.d("OverlayService", "Position after movement - X: " + oldX + " -> " + params.x +
              ", Y: " + oldY + " -> " + params.y);

        // Keep the complete overlay on screen while preserving upstream drag precision.
        clampParamsToScreen(params);

        Log.d("OverlayService", "Position after constraints - X: " + params.x + ", Y: " + params.y);



        if (windowManager != null) {
            windowManager.updateViewLayout(flutterView, params);
        }
    }

    private void startTrayAnimation(WindowManager.LayoutParams params) {
        windowManager.updateViewLayout(flutterView, params);

        if (mTrayAnimationTimer != null) {
            mTrayAnimationTimer.cancel();
            mTrayAnimationTimer = null;
        }

        mTrayTimerTask = new TrayAnimationTimerTask();
        mTrayAnimationTimer = new Timer();
        mTrayAnimationTimer.schedule(mTrayTimerTask, 0, 25);
    }

    private class TrayAnimationTimerTask extends TimerTask {
        int mDestX;
        int mDestY;
        float mAnimationSpeed = 3.0f; // Configurable animation speed
        float mStopThreshold = 2.0f;  // When to stop the animation
        WindowManager.LayoutParams params;

        public TrayAnimationTimerTask() {
            super();
            params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            mDestY = lastYPosition;

            calculateDestinationX();
        }

        private void calculateDestinationX() {
            // Calculate destination X based on position gravity using safe boundaries
            int leftEdgeX, rightEdgeX;
            int[] bounds = getSafeBoundaries();
            int leftBound = bounds[0];
            int rightBound = bounds[2];
            int overlayWidth = flutterView.getWidth();

            // Calculate safe edge positions based on window gravity coordinate system
            if ((windowSetup.getGravity() & Gravity.RIGHT) == Gravity.RIGHT) {
                // Right-based coordinate system: x=0 is right edge of screen
                rightEdgeX = 0;                          // Right edge
                leftEdgeX = rightBound - overlayWidth;   // Left edge (within safe bounds)
            } else if ((windowSetup.getGravity() & Gravity.LEFT) == Gravity.LEFT) {
                // Left-based coordinate system: x=0 is left edge of screen
                leftEdgeX = leftBound;                   // Left edge (respecting safe area)
                rightEdgeX = rightBound - overlayWidth;  // Right edge (within safe bounds)
            } else {
                // Center-based coordinate system: x=0 is center of screen
                // Calculate positions within safe boundaries
                int screenCenterX = szWindow.x / 2;
                // For left edge: overlay's center should be at leftBound + overlayWidth/2
                leftEdgeX = (leftBound + overlayWidth / 2) - screenCenterX;
                // For right edge: overlay's center should be at rightBound - overlayWidth/2
                rightEdgeX = (rightBound - overlayWidth / 2) - screenCenterX;
            }

            switch (windowSetup.getPositionGravity()) {
                case "auto":
                    // For auto, choose left or right based on current position
                    int currentAbsoluteX;
                    if ((windowSetup.getGravity() & Gravity.RIGHT) == Gravity.RIGHT) {
                        // In right-based system, convert to absolute position
                        currentAbsoluteX = rightBound - params.x - (overlayWidth / 2);
                    } else if ((windowSetup.getGravity() & Gravity.LEFT) == Gravity.LEFT) {
                        // In left-based system, convert to absolute position
                        currentAbsoluteX = params.x + (overlayWidth / 2);
                    } else {
                        // In center-based system, convert params.x (offset from screen center) to absolute position
                        int screenCenterX = szWindow.x / 2;
                        currentAbsoluteX = screenCenterX + params.x;
                    }

                    // Choose left if overlay center is on left half of safe area, right otherwise
                    int safeAreaCenterX = (leftBound + rightBound) / 2;
                    boolean isOnLeftSide = currentAbsoluteX <= safeAreaCenterX;
                    mDestX = isOnLeftSide ? leftEdgeX : rightEdgeX;

                    Log.d("OverlayService", "Auto positioning - currentAbsoluteX: " + currentAbsoluteX +
                          ", safeAreaCenterX: " + safeAreaCenterX + ", isOnLeftSide: " + isOnLeftSide +
                          ", leftEdgeX: " + leftEdgeX + ", rightEdgeX: " + rightEdgeX + ", destX: " + mDestX);
                    break;
                case "left":
                    mDestX = leftEdgeX;
                    break;
                case "right":
                    mDestX = rightEdgeX;
                    break;
                default:
                    mDestX = params.x;
                    mDestY = params.y;
                    break;
            }
        }

        @Override
        public void run() {
            mAnimationHandler.post(() -> {
                if (mTrayTimerTask != this || !isOverlayWindowVisible || windowManager == null || flutterView == null) {
                    cancel();
                    return;
                }
                // Use improved easing function
                params.x = (int)((params.x - mDestX) / mAnimationSpeed) + mDestX;
                params.y = (int)((params.y - mDestY) / mAnimationSpeed) + mDestY;

                // Apply safe boundary constraints during animation to ensure final position is within bounds
                clampParamsToScreen(params);

                if (windowManager != null) {
                    windowManager.updateViewLayout(flutterView, params);
                }

                // Stop when close enough
                if (Math.abs(params.x - mDestX) < mStopThreshold &&
                        Math.abs(params.y - mDestY) < mStopThreshold) {
                    params.x = mDestX;
                    params.y = mDestY;

                    // Final safe boundary check before setting final position
                    clampParamsToScreen(params);

                    if (windowManager != null) {
                        windowManager.updateViewLayout(flutterView, params);
                    }
                    cancel();
                    if (mTrayAnimationTimer != null) {
                        mTrayAnimationTimer.cancel();
                        mTrayAnimationTimer = null;
                    }
                }
            });
        }
    }

    private static class DismissDrawable extends Drawable {
        private final Paint fillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint borderPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint xPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF rect = new RectF();
        private final DismissConfig config;
        private final float density;
        private final int size;
        private boolean active;

        DismissDrawable(DismissConfig config, float density) {
            this.config = config;
            this.density = density;
            this.size = Math.round(config.size * density);
            fillPaint.setStyle(Paint.Style.FILL);
            borderPaint.setStyle(Paint.Style.STROKE);
            borderPaint.setStrokeWidth(config.borderWidth * density);
            xPaint.setStyle(Paint.Style.STROKE);
            xPaint.setStrokeWidth(config.iconStrokeWidth * density);
            xPaint.setStrokeCap(Paint.Cap.ROUND);
            applyColors();
        }

        void setActive(boolean active) {
            if (this.active == active) return;
            this.active = active;
            applyColors();
            invalidateSelf();
        }

        private void applyColors() {
            fillPaint.setColor(active ? config.activeBackgroundColor : config.backgroundColor);
            borderPaint.setColor(active ? config.activeBorderColor : config.borderColor);
            xPaint.setColor(active ? config.activeIconColor : config.iconColor);
        }

        @Override
        public void draw(Canvas canvas) {
            Rect bounds = getBounds();
            float cx = bounds.exactCenterX();
            float cy = bounds.exactCenterY();
            float half = Math.min(bounds.width(), bounds.height()) / 2f;
            float borderWidth = config.borderWidth * density;
            boolean hasBorder = borderWidth > 0;

            if (DismissConfig.SHAPE_RECTANGLE.equals(config.shape)) {
                float radius = config.borderRadius * density;
                rect.set(cx - half, cy - half, cx + half, cy + half);
                canvas.drawRoundRect(rect, radius, radius, fillPaint);
                if (hasBorder) {
                    float inset = borderWidth / 2f;
                    rect.inset(inset, inset);
                    float innerRadius = Math.max(0f, radius - inset);
                    canvas.drawRoundRect(rect, innerRadius, innerRadius, borderPaint);
                }
            } else {
                canvas.drawCircle(cx, cy, half, fillPaint);
                if (hasBorder) canvas.drawCircle(cx, cy, half - borderWidth / 2f, borderPaint);
            }

            float arm = config.iconSize * density / 2f;
            if (arm > 0) {
                canvas.drawLine(cx - arm, cy - arm, cx + arm, cy + arm, xPaint);
                canvas.drawLine(cx + arm, cy - arm, cx - arm, cy + arm, xPaint);
            }
        }

        @Override
        public void setAlpha(int alpha) {
            fillPaint.setAlpha(alpha);
            borderPaint.setAlpha(alpha);
            xPaint.setAlpha(alpha);
        }

        @Override public void setColorFilter(android.graphics.ColorFilter cf) {}
        @Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
        @Override public int getIntrinsicWidth() { return size; }
        @Override public int getIntrinsicHeight() { return size; }
    }

    private static final String EXCLUSION_PREFS_NAME = "animetint_exclusion_prefs";

    private static final String KEY_EXCLUDED_PACKAGES = "excluded_packages";
    private static final String KEY_CURRENT_PACKAGE = "current_foreground_package";
    private static final String KEY_EXCLUSION_SERVICE_ENABLED = "service_enabled";

    /**
     * Checks if the current foreground app is in the exclusion list.
     */
    private boolean isCurrentAppExcluded() {
        try {
            SharedPreferences prefs = getSharedPreferences(EXCLUSION_PREFS_NAME, Context.MODE_PRIVATE);
            // Foreground detection is only trustworthy while the accessibility
            // service is enabled; otherwise the last known package is stale and
            // hiding based on it would leave the overlay stuck invisible.
            if (!prefs.getBoolean(KEY_EXCLUSION_SERVICE_ENABLED, false)) {
                return false;
            }
            String currentPackage = prefs.getString(KEY_CURRENT_PACKAGE, null);
            if (currentPackage == null) return false;

            String excludedJson = prefs.getString(KEY_EXCLUDED_PACKAGES, "[]");
            if (excludedJson == null || excludedJson.isEmpty()) return false;

            // Simple JSON array parsing: ["pkg1","pkg2"]
            if (excludedJson.startsWith("[") && excludedJson.endsWith("]")) {
                String content = excludedJson.substring(1, excludedJson.length() - 1).trim();
                if (content.isEmpty()) return false;

                for (String item : content.split(",")) {
                    String pkg = item.trim().replaceAll("\"", "");
                    if (pkg.equals(currentPackage)) {
                        return true;
                    }
                }
            }
            return false;
        } catch (Exception e) {
            Log.w("OverlayService", "Failed to check exclusion", e);
            return false;
        }
    }

}
