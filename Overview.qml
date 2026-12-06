import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons // qmllint disable import
import qs.Commons as Commons // qmllint disable import
import qs.Ui as Ui // qmllint disable import
import "DisplayModel.js" as DisplayModel
import "GridLayout.js" as GridLayout
import "IconResolver.js" as IconResolver
import "WindowModel.js" as WindowModel
import "WorkspaceModel.js" as WorkspaceModel
import "ScreenLayout.js" as ScreenLayout
import "SettingsSchema.js" as SettingsSchema
import "HotCorners.js" as HotCorners
import "AppSearch.js" as AppSearch
import "LauncherSearch.js" as LauncherSearch

Item {
    id: root

    property var shell: null
    property var manifest: null
    readonly property alias windowBorders: compositorBorders
    WindowBorders { id: compositorBorders }
    ShowDesktop { id: showDesktop }
    readonly property string pluginId: String((root.manifest && root.manifest.id) || "gregoire.overview")
    readonly property string pluginDir: String((root.manifest && root.manifest.__sourceDir)
        || (Quickshell.env("HOME") + "/.config/omarchy/plugins/" + root.pluginId))
    readonly property var pluginEntry: pluginSettings.entry

    PluginSettings {
        id: pluginSettings
        pluginId: root.pluginId
        shell: root.shell
        onReloadRequested: Qt.callLater(pluginSettingsFile.reload)
    }

    FileView {
        id: pluginSettingsFile
        // Match the host's userConfigPath, which does not use XDG_CONFIG_HOME.
        path: Quickshell.env("HOME") + "/.config/omarchy/shell.json"
        watchChanges: true
        printErrors: false
        onLoaded: pluginSettings.load(text())
        onLoadFailed: function(error) {
            pluginSettings.loadFailed();
            console.warn(root.pluginId + ": could not load shell.json: " + error);
        }
        onFileChanged: Qt.callLater(pluginSettingsFile.reload)
    }
    readonly property string previewPlacement: SettingsSchema.read(root.pluginEntry, "previewPlacement")
    readonly property string windowFooterStyle: SettingsSchema.read(root.pluginEntry, "windowFooterStyle")
    readonly property string selectionStyle: SettingsSchema.read(root.pluginEntry, "selectionStyle")
    readonly property var animationStyles: SettingsSchema.values("animationStyle")
    readonly property string animationStyle: SettingsSchema.read(root.pluginEntry, "animationStyle")
    readonly property var defaultAnimationDurations: ({ original: 190, fade: 400, zoom: 320, slide: 320 })
    readonly property var animationTimings: {
        var configuredTimings = root.pluginEntry && root.pluginEntry.animationTimings
            && typeof root.pluginEntry.animationTimings === "object"
            ? root.pluginEntry.animationTimings
            : null;
        var configuredDurations = root.pluginEntry && root.pluginEntry.animationDurations
            && typeof root.pluginEntry.animationDurations === "object"
            ? root.pluginEntry.animationDurations
            : null;
        var configured = configuredTimings || configuredDurations || {};
        var legacyRaw = root.pluginEntry ? root.pluginEntry.animationDuration : undefined;
        var legacy = legacyRaw === null || legacyRaw === undefined ? NaN : Number(legacyRaw);
        function timingFor(style) {
            var raw = configured[style];
            var isObject = raw !== null && raw !== undefined && typeof raw === "object";
            var scalar = raw === null || raw === undefined ? NaN : Number(raw);
            var separate = isObject && raw.separate === true;
            var inValue = isObject ? Number(raw["in"]) : scalar;
            var outValue = isObject ? Number(raw["out"]) : scalar;
            if (!isFinite(inValue) && isFinite(legacy))
                inValue = legacy;
            if (!isFinite(outValue) && isFinite(legacy))
                outValue = legacy;
            if (!isFinite(inValue))
                inValue = root.defaultAnimationDurations[style];
            if (!isFinite(outValue))
                outValue = inValue;
            return {
                "in": root.clampAnimationDuration(inValue),
                "out": root.clampAnimationDuration(outValue),
                separate: separate
            };
        }
        return {
            original: timingFor("original"),
            fade: timingFor("fade"),
            zoom: timingFor("zoom"),
            slide: timingFor("slide")
        };
    }
    readonly property var slideVectors: ({
        left: {x: -1, y: 0},
        right: {x: 1, y: 0},
        up: {x: 0, y: -1},
        down: {x: 0, y: 1}
    })
    readonly property var slideDirections: Object.keys(root.slideVectors)
    // {"in", "out"}. A bare string in config is shorthand for both. The slide
    // timing's `separate` flag decides whether "out" is honored or mirrors "in".
    readonly property var slideDirection: {
        var raw = root.pluginEntry ? root.pluginEntry.slideDirection : undefined;
        var isObject = raw !== null && raw !== undefined && typeof raw === "object";
        var inValue = root.normalizeSlideDirection(isObject ? raw["in"] : raw);
        var outValue = root.animationTimingFor("slide").separate
            ? root.normalizeSlideDirection(isObject ? raw["out"] : raw)
            : inValue;
        return {"in": inValue, "out": outValue};
    }
    // Latched by animateMotionTo when a transition starts from rest, so reversing
    // mid-flight slides back out the side it came from instead of popping across.
    property string slideMotionDirection: ""
    readonly property var slideVector: root.slideVectors[root.slideMotionDirection] || root.slideVectors[root.slideDirection["in"]]
    readonly property real slideOffsetFraction: root.animationStyle === "slide"
        ? 0.11 * (1 - root.motionProgress)
        : 0
    readonly property real windowFooterHeight: root.windowFooterStyle === "overlay" ? 0 : Style.space(40)
    readonly property string backgroundMode: SettingsSchema.read(root.pluginEntry, "backgroundMode")
    readonly property int backgroundBlur: SettingsSchema.read(root.pluginEntry, "backgroundBlur")
    readonly property int backgroundDim: SettingsSchema.read(root.pluginEntry, "backgroundDim")
    // Off until settings load, so a saved "off" never flashes the corner on.
    readonly property bool hotCornerEnabled: pluginSettings.ready && SettingsSchema.read(root.pluginEntry, "hotCornerEnabled")
    // What each corner does: { "top-left": "all-windows", ... }. See HotCorners.js.
    readonly property var hotCornerActions: HotCorners.read(root.pluginEntry)
    readonly property var hotCornerCommands: {
        var commands = {};
        HotCorners.positions.forEach(function (position) {
            commands[position] = HotCorners.commandFor(root.pluginEntry, position);
        });
        return commands;
    }
    readonly property bool hotCornerAllDisplays: SettingsSchema.read(root.pluginEntry, "hotCornerAllDisplays")
    readonly property bool hotCornerIgnoreFullscreen: SettingsSchema.read(root.pluginEntry, "hotCornerIgnoreFullscreen")
    // Fullscreen events are only tracked while the setting is on.
    onHotCornerIgnoreFullscreenChanged: {
        if (root.hotCornerIgnoreFullscreen)
            Hyprland.refreshToplevels();
    }
    // One { position, action, screen } per corner that does something, on each
    // display that answers it: the outermost one on that side, or every display.
    readonly property var hotCornerSurfaces: {
        if (!root.hotCornerEnabled)
            return [];
        var screens = Quickshell.screens;
        var monitors = Hyprland.monitors ? Hyprland.monitors.values : [];
        var result = [];
        HotCorners.active(root.hotCornerActions).forEach(function (corner) {
            ScreenLayout.hotCornerScreens(screens, monitors, corner.position, root.hotCornerAllDisplays)
                .forEach(function (screen) {
                    // No action here: changing what a corner does keeps its
                    // surface, and the action is read when the corner fires.
                    result.push({ position: corner.position, screen: screen });
                });
        });
        return result;
    }
    onHotCornerSurfacesChanged: root.scheduleHotCornerRearm()
    // How long the pointer has to rest in the corner before it fires. Zero
    // keeps the original instant trip; longer dwells stop stray flings.
    readonly property int hotCornerDelay: SettingsSchema.read(root.pluginEntry, "hotCornerDelay")
    // Which windows the overview starts with. "all" keeps every workspace, as
    // before; "current" opens on the active workspace and leaves Tab to widen.
    readonly property string initialWorkspaceScope: SettingsSchema.read(root.pluginEntry, "initialWorkspaceScope")
    // How a workspace is named on the cards and in the scope indicator. Plugins
    // such as per-monitor-workspaces name a workspace "<monitor description>:<slot>",
    // which is far wider than a card footer; "slot" prints the trailing slot only.
    readonly property string workspaceLabelStyle: SettingsSchema.read(root.pluginEntry, "workspaceLabelStyle")
    // Reach farther along both screen edges than into the desktop. Fast flings
    // are easier to catch without stealing a large square from the bar below.
    readonly property int hotCornerReach: Style.space(48)
    readonly property int hotCornerDepth: Style.space(6)
    readonly property bool moveCursorToWindow: SettingsSchema.read(root.pluginEntry, "moveCursorToWindow")
    readonly property string multiMonitorMode: SettingsSchema.read(root.pluginEntry, "multiMonitorMode")
    readonly property bool showFooter: SettingsSchema.read(root.pluginEntry, "showFooter")
    readonly property bool closeButton: SettingsSchema.read(root.pluginEntry, "closeButton")
    readonly property string closeButtonSide: SettingsSchema.read(root.pluginEntry, "closeButtonSide")
    readonly property bool workspaceStrip: SettingsSchema.read(root.pluginEntry, "workspaceStrip")
    readonly property bool workspaceDrag: SettingsSchema.read(root.pluginEntry, "workspaceDrag")
    readonly property bool dragToWorkspaces: root.workspaceStrip && root.workspaceDrag
    property bool opened: false
    property bool surfaceMounted: false
    property bool hotCornerArmed: true
    property string filterText: ""
    // "all-windows", or "app-windows" for the windows of one app, named by
    // appKey (its app id in lower case), as macOS Application Windows does.
    // Set by every open() and by switchOverviewMode() only, always together
    // through applyOverviewMode(), so a mode is never paired with another
    // mode's key. They keep their last values once closed and mean nothing
    // then; anything reporting them checks `opened` first.
    property string overviewMode: "all-windows"
    property string appKey: ""
    // A deferred intent, set when Desktop fires with Exposé open: the desktop
    // is shown once the overview has gone, so the two never fight over focus.
    // Consumed by finishDismiss(); cleared by open(), so reopening before the
    // overview is gone cancels it and it can never fire on a later close.
    property bool desktopAfterDismiss: false
    property string workspaceScope: "all"
    // Selection state holds windows, not positions in filteredToplevels, so it
    // survives the list being rebuilt by filtering, scope, or windows closing.
    property var selectedToplevel: null
    property var hoveredToplevel: null
    property var previewToplevel: null
    property var previewExitToplevel: null
    // The window the overview was opened from. Hyprland's active window stops
    // matching any card once the overlay holds keyboard focus.
    property var originToplevel: null
    // Window to focus, or workspace to show ({ id, screen }), once the overlay
    // releases the keyboard.
    property var pendingActivation: null
    // Address kept until focus sticks after the overlay unmounts, so a
    // late Hyprland restore or pointer-enter cannot leave the previous window focused.
    property string pendingFocusAddress: ""
    property int pendingFocusAttempts: 0
    property var pendingWorkspace: null
    // The window whose card is being dragged toward the workspace strip.
    property var draggedToplevel: null
    readonly property var allWorkspaces: Hyprland.workspaces ? Hyprland.workspaces.values : []
    // Workspaces added with + that have no window yet; see WorkspaceModel.placeholder.
    property var addedWorkspaces: []
    // Omarchy's record of which block of ten workspace ids each monitor owns.
    property string workspaceBlocks: ""
    property bool previewSlowMotion: false
    property bool previewNavigationSlowMotion: false
    property bool openingPending: false
    property bool settingsOpen: false
    property int settingsCategoryIndex: 0
    property bool footerHideConfirmationOpen: false
    property bool footerHideAcknowledged: false
    property string animationDurationPreviewStyle: ""
    property real animationInDurationPreview: -1
    property real animationOutDurationPreview: -1
    property real backgroundBlurPreview: -1
    property real backgroundDimPreview: -1
    property real hotCornerDelayPreview: -1
    readonly property real effectiveBackgroundBlur: root.backgroundBlurPreview >= 0 ? root.backgroundBlurPreview : root.backgroundBlur
    readonly property real desktopBackgroundBlur: root.backgroundMode === "desktop" ? root.effectiveBackgroundBlur : 0
    readonly property real effectiveBackgroundDim: root.backgroundDimPreview >= 0 ? root.backgroundDimPreview : root.backgroundDim
    readonly property int effectiveHotCornerDelay: root.hotCornerDelayPreview >= 0 ? Math.round(root.hotCornerDelayPreview) : root.hotCornerDelay
    // gregoire.overview: no animations unless shell.json sets
    // "animations": true on this plugin's entry (or Omarchy's own reduce-motion is on).
    // Every duration in the overview goes through dur(), so this one switch
    // makes opening, closing, Quick Look, card moves, and drags instant.
    readonly property bool noMotion: Style.reduceMotion || !(root.pluginEntry && root.pluginEntry.animations === true)
    function dur(ms) { return root.noMotion ? 0 : Style.duration(ms); }
    readonly property int previewAnimationDuration: root.dur(root.previewSlowMotion || root.previewNavigationSlowMotion ? 4000 : 190)
    readonly property int previewFadeDuration: root.dur(root.previewSlowMotion || root.previewNavigationSlowMotion ? 4000 : 130)
    readonly property int previewAnimationEasing: root.previewNavigationSlowMotion ? Easing.InOutCubic : Easing.OutQuart
    property bool backgroundBlurPrimed: false
    property bool backgroundBlurFailed: false
    property bool dismissNotifyShell: false
    // 0 idle, 1 restoring the desktop blur while the surface is transparent.
    property int backgroundBlurReleasePhase: 0
    property real motionProgress: 0
    property real motionTarget: 0
    // Cards bind to this instead of motionProgress so the animation only
    // notifies them twice, not once per frame.
    readonly property bool motionSettled: root.motionProgress >= 0.999
    property int lastRequestedBlur: -1
    property var iconCache: ({})
    property int modelRevision: 0
    property var sessionToplevels: []
    property var sessionAspectRatios: []
    readonly property var allToplevels: Hyprland.toplevels ? Hyprland.toplevels.values : []
    readonly property string focusedMonitorName: Hyprland.focusedMonitor
        ? String(Hyprland.focusedMonitor.name || "")
        : ""
    property string overviewScreenName: ""
    property bool overviewScreenPinned: false
    readonly property var effectiveOverviewScreen: {
        var screens = Quickshell.screens;
        var wanted = String(root.overviewScreenName || "");
        var fallback = null;
        for (var index = 0; index < screens.length; index++) {
            var screen = screens[index];
            if (!screen)
                continue;
            if (!fallback)
                fallback = screen;
            if (wanted && String(screen.name || "") === wanted)
                return screen;
        }
        return fallback;
    }
    readonly property string effectiveOverviewScreenName: root.effectiveOverviewScreen
        ? String(root.effectiveOverviewScreen.name || "")
        : ""
    readonly property string keyboardScreenName: {
        if (root.effectiveOverviewScreenName && (root.surfaceMounted || root.overviewScreenName))
            return root.effectiveOverviewScreenName;
        if (root.overviewScreenName)
            return root.overviewScreenName;
        if (root.focusedMonitorName)
            return root.focusedMonitorName;
        var active = Hyprland.activeToplevel;
        if (active && active.monitor)
            return String(active.monitor.name || "");
        return Quickshell.screens.length ? String(Quickshell.screens[0].name || "") : "";
    }
    // Each display gets a grid in all-monitors mode. Per-display filtering
    // keeps each screencopy capture on exactly one surface.
    readonly property var mountedScreens: {
        return DisplayModel.mountedScreens(Quickshell.screens, root.effectiveOverviewScreen,
            root.multiMonitorMode, root.surfaceMounted);
    }
    readonly property var backdropScreens: {
        return DisplayModel.backdropScreens(Quickshell.screens, root.effectiveOverviewScreen,
            root.multiMonitorMode, root.surfaceMounted);
    }
    // gregoire.overview: the grid's window is created ahead of time and stays
    // mapped (transparent and click-through) while closed, so opening is a state
    // change, not a new window and first render. These are the screens it is
    // kept ready on.
    readonly property var surfaceScreens: {
        return DisplayModel.mountedScreens(Quickshell.screens, root.effectiveOverviewScreen,
            root.multiMonitorMode, true);
    }
    readonly property var overviewKeyboardTargets: {
        if (!root.surfaceMounted)
            return [];
        return DisplayModel.keyboardTargets(surfaceInstances.instances);
    }
    // Every listed window, which the selection is one of. Each display's grid
    // in all-monitors mode lists only its own windows, so a window is never
    // listed twice.
    readonly property var filteredToplevels: {
        var revision = root.modelRevision;
        if (root.multiMonitorMode !== "all-monitors")
            return root.toplevelsForScreen(root.keyboardScreenName);
        var result = [];
        for (var index = 0; index < root.mountedScreens.length; index++)
            result = result.concat(root.toplevelsForScreen(String(root.mountedScreens[index].name || "")));
        return result;
    }
    // What Enter opens.
    readonly property var selection: WindowModel.selectionFor(root.filteredToplevels, root.selectedToplevel, root.originToplevel)

    onMultiMonitorModeChanged: {
        root.hoveredToplevel = null;
        root.clearPreview();
        root.modelRevision++;
        root.selectedToplevel = root.originToplevel;
    }

    onDesktopBackgroundBlurChanged: {
        if (!root.surfaceMounted)
            return;
        if (!backgroundBlurSession.running && root.desktopBackgroundBlur > 0 && !root.backgroundBlurFailed) {
            root.backgroundBlurPrimed = false;
            backgroundBlurSession.running = true;
        } else {
            root.scheduleBackgroundBlurUpdate();
        }
    }

    function open(payload) {
        // Taken before the overlay takes keyboard focus. Right after a shell
        // restart the active window is not known yet; focus history may be.
        root.originToplevel = Hyprland.activeToplevel || WindowModel.mostRecent(root.allToplevels);
        // Reopening before the overlay is gone cancels the activation.
        root.pendingActivation = null;
        root.pendingWorkspace = null;
        root.pendingFocusAddress = "";
        root.pendingFocusAttempts = 0;
        root.draggedToplevel = null;
        root.addedWorkspaces = [];
        compositorBorders.refresh();
        var blurRestoreInFlight = root.backgroundBlurReleasePhase === 1 && backgroundBlurSession.running;
        if (!blurRestoreInFlight)
            root.backgroundBlurReleasePhase = 0;
        root.closeSettings();
        root.filterText = "";
        root.desktopAfterDismiss = false;
        root.applyOverviewMode(root.payloadMode(payload));
        root.workspaceScope = root.initialWorkspaceScope;
        root.dismissNotifyShell = false;
        if (root.surfaceMounted) {
            if (blurRestoreInFlight) {
                root.openingPending = true;
                return;
            }
            root.opened = true;
            root.animateMotionTo(1);
            root.refreshHyprlandState();
            Qt.callLater(root.focusKeyboardSurface);
            return;
        }
        if (root.openingPending)
            return;
        if (!root.overviewScreenPinned)
            root.overviewScreenName = root.keyboardScreenName;
        overviewMotionAnimation.stop();
        root.motionTarget = 0;
        root.motionProgress = 0;
        root.openingPending = true;
        root.refreshHyprlandState();
        root.resetSessionToplevels();
        root.selectedToplevel = root.originToplevel;
        root.hoveredToplevel = null;
        root.clearPreview();
        root.backgroundBlurPrimed = false;
        root.backgroundBlurFailed = false;
        if (root.desktopBackgroundBlur > 0 && !blurRestoreInFlight)
            backgroundBlurSession.running = true;
        if (!blurRestoreInFlight)
            root.prepareOpenSurface();
    }

    function close() {
        root.startDismiss(false);
    }

    // Openings without desktop blur (Wallpaper mode, or blur 0) skip the blur
    // session, so its layer rule is installed up front as well.
    function installLayerRule() {
        Quickshell.execDetached([root.pluginDir + "/background-blur-session", "--layer-rule"]);
    }
    Component.onCompleted: root.installLayerRule()

    function startDismiss(notifyShell) {
        root.openingPending = false;
        root.closeSettings();
        root.hoveredToplevel = null;
        root.clearPreview();
        root.opened = false;
        root.dismissNotifyShell = root.dismissNotifyShell || notifyShell;
        if (root.backgroundBlurReleasePhase > 0)
            return;
        if (root.surfaceMounted) {
            root.animateMotionTo(0);
            return;
        }
        overviewMotionAnimation.stop();
        root.motionTarget = 0;
        root.motionProgress = 0;
        root.backgroundBlurPrimed = false;
        root.backgroundBlurReleasePhase = 0;
        backgroundBlurSession.running = false;
        root.clearOverviewScreen();
        root.finishDismiss();
    }

    function dismiss() {
        root.startDismiss(true);
    }

    function toggle() {
        root.showOverview("all-windows", "");
    }

    // { "mode": "app-windows" } opens on the focused app's windows; anything
    // else, including no payload, opens on every window.
    function payloadMode(payload) {
        try {
            var options = typeof payload === "string" ? JSON.parse(payload || "{}") : (payload || {});
            return options && options.mode === "app-windows" ? "app-windows" : "all-windows";
        } catch (error) {
            return "all-windows";
        }
    }

    // App windows needs an app: with no window to take it from, it shows all.
    function applyOverviewMode(mode) {
        var key = mode === "app-windows" ? WindowModel.appKeyFor(root.originToplevel) : "";
        root.overviewMode = key ? "app-windows" : "all-windows";
        root.appKey = key;
    }

    // A corner or key for a mode: opens Exposé in that mode, closes it when it
    // is already showing that mode, and otherwise switches in place, as macOS
    // moves between Mission Control and Application Windows.
    function showOverview(mode, screenName) {
        if (root.opened || root.openingPending) {
            var wanted = mode === "app-windows" && WindowModel.appKeyFor(root.originToplevel)
                ? "app-windows" : "all-windows";
            if (wanted === root.overviewMode)
                root.dismiss();
            else
                root.switchOverviewMode(wanted);
            return;
        }
        var name = String(screenName || "");
        if (name) {
            root.overviewScreenPinned = true;
            root.overviewScreenName = name;
        }
        root.open(JSON.stringify({ mode: mode }));
    }

    function switchOverviewMode(mode) {
        root.applyOverviewMode(mode);
        root.filterText = "";
        root.hoveredToplevel = null;
        root.clearPreview();
        root.modelRevision++;
        root.selectedToplevel = root.originToplevel;
    }

    // The Desktop corner or key. With Exposé open it closes Exposé and shows
    // the desktop, as the macOS Desktop corner does from Mission Control.
    function toggleDesktop() {
        // A Desktop waiting for Exposé to close counts as shown, so a second
        // toggle cancels it.
        if (root.desktopAfterDismiss) {
            root.desktopAfterDismiss = false;
            return;
        }
        if (root.opened || root.openingPending) {
            root.desktopAfterDismiss = true;
            root.dismiss();
            return;
        }
        showDesktop.toggle();
    }

    function runCornerAction(action, screenName, position) {
        if (action === "desktop") {
            root.toggleDesktop();
            return;
        }
        if (action === "all-windows" || action === "app-windows") {
            root.showOverview(action, screenName);
            return;
        }
        var argv = HotCorners.argvFor(action, HotCorners.commandFor(root.pluginEntry, position));
        if (!argv)
            return;
        // What the corner opens should not land behind the overview.
        if (root.opened || root.openingPending)
            root.dismiss();
        Quickshell.execDetached(argv);
    }

    function requestedBackgroundBlur() {
        return Math.max(0, Math.round(root.desktopBackgroundBlur));
    }

    function writeBackgroundBlur(size) {
        backgroundBlurSession.write(String(size) + "\n");
    }

    function scheduleBackgroundBlurUpdate() {
        if (backgroundBlurSession.running && !backgroundBlurUpdate.running)
            backgroundBlurUpdate.start();
    }

    function prepareOpenSurface() {
        if (!root.openingPending || root.surfaceMounted)
            return;
        // gregoire.overview: the blur session (a few hyprctl calls, ~100 ms)
        // used to gate mounting the surface. It now runs alongside it: the
        // blur settings are applied while the first frame is being built.
        if (root.desktopBackgroundBlur > 0 && !root.backgroundBlurFailed && !backgroundBlurSession.running) {
            root.backgroundBlurPrimed = false;
            backgroundBlurSession.running = true;
        }
        // Instant mode: the first frame is the final frame, not an opacity-0 one.
        if (root.noMotion) {
            root.motionTarget = 1;
            root.motionProgress = 1;
        }
        if (!root.overviewScreenPinned)
            root.overviewScreenName = root.focusedMonitorName || root.keyboardScreenName;
        root.surfaceMounted = true;
        Qt.callLater(function () {
            if (!root.surfaceMounted || !root.openingPending)
                return;
            root.openingPending = false;
            root.opened = true;
            root.animateMotionTo(1);
            root.focusKeyboardSurface();
        });
    }

    function animateMotionTo(target) {
        var next = target >= 0.5 ? 1 : 0;
        overviewMotionAnimation.stop();
        root.motionTarget = next;
        var distance = Math.abs(next - root.motionProgress);
        // Omarchy's no-animations mode (`omarchy toggle animations`) skips the
        // transition and lands on the final frame.
        if (distance < 0.001 || root.noMotion) {
            root.motionProgress = next;
            root.completeMotion();
            return;
        }
        if (root.motionProgress <= 0.001 || root.motionProgress >= 0.999)
            root.slideMotionDirection = String(root.slideDirection[next > 0 ? "in" : "out"]);
        overviewMotionAnimation.from = root.motionProgress;
        overviewMotionAnimation.to = next;
        var configuredDuration = next > root.motionProgress
            ? root.animationInDurationFor(root.animationStyle)
            : root.animationOutDurationFor(root.animationStyle);
        overviewMotionAnimation.duration = Math.max(1, Math.round(configuredDuration * distance));
        overviewMotionAnimation.easing.type = root.animationStyle === "original"
            ? Easing.OutQuart
            : (next > root.motionProgress ? Easing.OutCubic : Easing.InCubic);
        overviewMotionAnimation.start();
    }

    function previewAnimation() {
        if (!root.surfaceMounted)
            return;
        overviewMotionAnimation.stop();
        root.motionTarget = 1;
        root.motionProgress = 0;
        root.animateMotionTo(1);
    }

    function completeMotion() {
        root.motionProgress = root.motionTarget;
        if (root.motionTarget > 0) {
            root.scheduleBackgroundBlurUpdate();
            Qt.callLater(root.focusKeyboardSurface);
            return;
        }
        backgroundBlurUpdate.stop();
        if (backgroundBlurSession.running) {
            root.backgroundBlurReleasePhase = 1;
            root.backgroundBlurPrimed = false;
            backgroundBlurSession.write("close\n");
            return;
        }
        root.releaseBlurredSurface();
    }

    function releaseBlurredSurface() {
        root.surfaceMounted = false;
        root.backgroundBlurPrimed = false;
        root.clearOverviewScreen();
        root.backgroundBlurReleasePhase = 0;
        root.finishDismiss();
        root.scheduleHotCornerRearm();
    }

    function finishDismiss() {
        if (root.pendingActivation || root.pendingWorkspace || root.pendingFocusAddress)
            root.schedulePendingActivation();
        if (root.desktopAfterDismiss) {
            root.desktopAfterDismiss = false;
            showDesktop.show();
        }
        var notifyShell = root.dismissNotifyShell;
        root.dismissNotifyShell = false;
        if (notifyShell && root.shell && typeof root.shell.hide === "function")
            root.shell.hide(root.pluginId);
    }

    function updatePluginSetting(name, value) {
        return pluginSettings.update(name, value);
    }

    // Stores a simple setting from the schema; returns the value it now has.
    function setSetting(name, value) {
        if (name === "hotCornerEnabled")
            return root.setHotCornerEnabled(value);
        if (name === "hotCornerPosition")
            return root.setHotCornerPosition(value);
        var corner = root.cornerForSetting(name);
        if (corner)
            return root.setHotCornerAction(corner, value);
        var next = SettingsSchema.normalize(name, value, root[name]);
        if (next !== root[name])
            root.updatePluginSetting(name, next);
        return next;
    }

    // IPC form of setSetting: rejects unlisted options and non on/off booleans
    // with a message, and answers with the stored value as text.
    function setSettingFromIpc(name, text) {
        var parsed = SettingsSchema.parseIpc(name, text);
        if (parsed.error)
            return parsed.error;
        var next = root.setSetting(name, parsed.value);
        return typeof next === "boolean" ? (next ? "on" : "off") : String(next);
    }

    function clampAnimationDuration(value) {
        var numeric = Number(value);
        if (!isFinite(numeric))
            return 320;
        var clamped = Math.max(100, Math.min(800, numeric));
        return Math.round(clamped / 10) * 10;
    }

    function animationTimingFor(style) {
        var mode = root.animationStyles.indexOf(style) !== -1 ? style : "original";
        return root.animationTimings[mode];
    }

    function animationInDurationFor(style) {
        if (root.animationInDurationPreview >= 0 && root.animationDurationPreviewStyle === style)
            return root.animationInDurationPreview;
        return Number(root.animationTimingFor(style)["in"]);
    }

    function animationOutDurationFor(style) {
        if (root.animationOutDurationPreview >= 0 && root.animationDurationPreviewStyle === style)
            return root.animationOutDurationPreview;
        return Number(root.animationTimingFor(style)["out"]);
    }

    function setAnimationTiming(style, inValue, outValue, separate) {
        var mode = root.animationStyles.indexOf(style) !== -1 ? style : "original";
        var nextIn = root.clampAnimationDuration(inValue);
        var nextOut = root.clampAnimationDuration(outValue);
        var nextSeparate = separate === true;
        if (mode === "slide" && !nextSeparate)
            root.setSlideDirection(root.slideDirection["in"]);
        var current = root.animationTimingFor(mode);
        if (nextIn !== Number(current["in"])
                || nextOut !== Number(current["out"])
                || nextSeparate !== (current.separate === true)) {
            var timings = {};
            for (var index = 0; index < root.animationStyles.length; index++) {
                var animationMode = root.animationStyles[index];
                var timing = root.animationTimingFor(animationMode);
                timings[animationMode] = animationMode === mode
                    ? {"in": nextIn, "out": nextOut, separate: nextSeparate}
                    : {"in": Number(timing["in"]), "out": Number(timing["out"]), separate: timing.separate === true};
            }
            root.updatePluginSetting("animationTimings", timings);
        }
        return {"in": nextIn, "out": nextOut, separate: nextSeparate};
    }

    function setAnimationDuration(style, value) {
        var next = root.clampAnimationDuration(value);
        root.setAnimationTiming(style, next, next, false);
        return next;
    }

    function setAnimationDurationIn(style, value) {
        var timing = root.animationTimingFor(style);
        var next = root.clampAnimationDuration(value);
        root.setAnimationTiming(style, next, timing["out"], true);
        return next;
    }

    function setAnimationDurationOut(style, value) {
        var timing = root.animationTimingFor(style);
        var next = root.clampAnimationDuration(value);
        root.setAnimationTiming(style, timing["in"], next, true);
        return next;
    }

    function setAnimationTimingSeparate(style, separate) {
        var timing = root.animationTimingFor(style);
        return separate
            ? root.setAnimationTiming(style, timing["in"], timing["out"], true)
            : root.setAnimationTiming(style, timing["in"], timing["in"], false);
    }

    function isSlideDirection(value) {
        var direction = String(value === null || value === undefined ? "" : value);
        return root.slideDirections.indexOf(direction) !== -1;
    }

    function normalizeSlideDirection(value) {
        var direction = String(value === null || value === undefined ? "" : value);
        return root.isSlideDirection(direction) ? direction : "left";
    }

    function setSlideDirections(inValue, outValue) {
        var nextIn = root.normalizeSlideDirection(inValue);
        var nextOut = root.normalizeSlideDirection(outValue);
        var current = root.slideDirection;
        if (nextIn !== String(current["in"]) || nextOut !== String(current["out"]))
            root.updatePluginSetting("slideDirection", {"in": nextIn, "out": nextOut});
    }

    function setSlideDirection(value) {
        var next = root.normalizeSlideDirection(value);
        root.setSlideDirections(next, next);
        return next;
    }

    // Splitting a side also splits slide timing: one toggle governs both.
    function setSlideDirectionIn(value) {
        var next = root.normalizeSlideDirection(value);
        root.setAnimationTimingSeparate("slide", true);
        root.setSlideDirections(next, root.slideDirection["out"]);
        return next;
    }

    function setSlideDirectionOut(value) {
        var next = root.normalizeSlideDirection(value);
        root.setAnimationTimingSeparate("slide", true);
        root.setSlideDirections(root.slideDirection["in"], next);
        return next;
    }

    function clearAnimationTimingPreview() {
        root.animationDurationPreviewStyle = "";
        root.animationInDurationPreview = -1;
        root.animationOutDurationPreview = -1;
    }

    function openSettings() {
        if (!root.surfaceMounted)
            root.open("{}");
        root.closeFooterHideConfirmation();
        root.clearAnimationTimingPreview();
        root.backgroundBlurPreview = -1;
        root.backgroundDimPreview = -1;
        root.hotCornerDelayPreview = -1;
        root.settingsCategoryIndex = 0;
        root.settingsOpen = true;
        Qt.callLater(root.focusKeyboardSurface);
    }

    function closeSettings() {
        var restoreKeyboardFocus = root.settingsOpen && root.opened;
        root.closeFooterHideConfirmation();
        root.settingsOpen = false;
        root.clearAnimationTimingPreview();
        root.backgroundBlurPreview = -1;
        root.backgroundDimPreview = -1;
        root.hotCornerDelayPreview = -1;
        if (restoreKeyboardFocus)
            Qt.callLater(function () {
                if (root.opened)
                    root.focusKeyboardSurface();
            });
    }

    function clearPreview() {
        previewExitTimer.stop();
        root.previewSlowMotion = false;
        root.previewNavigationSlowMotion = false;
        root.previewToplevel = null;
        root.previewExitToplevel = null;
    }

    function cornerForSetting(name) {
        for (var index = 0; index < HotCorners.positions.length; index++)
            if (HotCorners.keyFor(HotCorners.positions[index]) === name)
                return HotCorners.positions[index];
        return "";
    }

    function storeCornerSettings(settings) {
        for (var key in settings)
            root.updatePluginSetting(key, settings[key]);
    }

    // One corner's action; the other corners keep theirs.
    function setHotCornerAction(position, action) {
        if (!HotCorners.isPosition(position))
            return "";
        var next = HotCorners.isAction(action) ? action : "off";
        root.storeCornerSettings(HotCorners.withAction(root.pluginEntry, position, next));
        return next;
    }

    // The shell command a corner runs when its action is "command".
    function setHotCornerCommand(position, command) {
        if (!HotCorners.isPosition(position))
            return "";
        var next = String(command || "").trim();
        if (next !== root.hotCornerCommands[position])
            root.updatePluginSetting(HotCorners.commandKeyFor(position), next);
        return next;
    }

    // The single-corner setting: that corner opens all windows, alone.
    function setHotCornerPosition(position) {
        var next = HotCorners.isPosition(position) ? position : "top-left";
        root.storeCornerSettings(HotCorners.withAllWindowsAt(root.pluginEntry, next));
        return next;
    }

    function setHotCornerEnabled(enabled) {
        var next = enabled === true;
        // The corner is also disabled while settings load; an early "off"
        // command must still be queued even though the surface is inactive.
        root.updatePluginSetting("hotCornerEnabled", next);
        return next;
    }

    function requestFooterHide() {
        if (!root.showFooter)
            return;
        root.footerHideAcknowledged = false;
        root.footerHideConfirmationOpen = true;
    }

    function closeFooterHideConfirmation() {
        root.footerHideConfirmationOpen = false;
        root.footerHideAcknowledged = false;
    }

    function confirmFooterHide() {
        if (!root.footerHideConfirmationOpen || !root.footerHideAcknowledged || !root.showFooter)
            return;
        root.updatePluginSetting("showFooter", false);
        root.closeFooterHideConfirmation();
    }

    function hotCornerHovered() {
        var groups = [hotCornerInstances, surfaceInstances, backdropInstances];
        for (var groupIndex = 0; groupIndex < groups.length; groupIndex++) {
            var instances = groups[groupIndex].instances;
            for (var index = 0; index < instances.length; index++)
                if (instances[index] && instances[index].cornerHovered())
                    return true;
        }
        return false;
    }

    // A freshly mapped overview gets no pointer enter until the pointer moves,
    // so until one of its surfaces has seen the pointer it may still be resting
    // in the corner underneath.
    function overviewPointerSeen() {
        var groups = [surfaceInstances, backdropInstances];
        for (var groupIndex = 0; groupIndex < groups.length; groupIndex++) {
            var instances = groups[groupIndex].instances;
            for (var index = 0; index < instances.length; index++)
                if (instances[index] && instances[index].pointerInside)
                    return true;
        }
        return false;
    }

    // Every corner shares one latch: after any corner fires, none fires again
    // until the pointer has left the corners (see hotCornerRearm).
    function triggerHotCorner(screenName, position) {
        if (!root.hotCornerEnabled || !root.hotCornerArmed)
            return;
        // Corners still close whatever they opened.
        var idle = !root.opened && !root.openingPending && showDesktop.phase === "idle";
        if (idle && root.hotCornerIgnoreFullscreen && HotCorners.showsFullscreen(Hyprland.monitors ? Hyprland.monitors.values : [], screenName))
            return;
        root.hotCornerArmed = false;
        root.runCornerAction(root.hotCornerActions[position], screenName, position);
    }

    function clearOverviewScreen() {
        root.overviewScreenPinned = false;
        root.overviewScreenName = "";
    }

    function scheduleHotCornerRearm() {
        hotCornerRearm.restart();
    }

    onHotCornerEnabledChanged: {
        if (!root.hotCornerEnabled) {
            hotCornerRearm.stop();
            root.hotCornerArmed = true;
        }
    }

    // Keyboard focus goes wherever it belongs now: the settings when they are
    // open, the window grid otherwise. Every request asks the same question, so
    // a late one from the open sequence cannot pull focus out of settings.
    function focusKeyboardSurface() {
        var surface = root.keyboardSurface();
        if (!surface)
            return;
        if (root.settingsOpen)
            surface.focusSettings();
        else
            surface.keyboardItem.forceActiveFocus();
    }

    // The mounted surface that takes the keyboard, or null while unmounted.
    function keyboardSurface() {
        if (!root.surfaceMounted)
            return null;
        var surfaces = surfaceInstances.instances;
        for (var index = 0; index < surfaces.length; index++)
            if (surfaces[index] && surfaces[index].acceptsKeyboard)
                return surfaces[index];
        return null;
    }

    // How IPC names a window: its title, or its application when untitled.
    function windowLabel(top) {
        return String(top.title || WindowModel.appIdFor(top));
    }

    // An arrow key's move, for IPC.
    function moveFromIpc(dx, dy) {
        root.moveDirectional(dx, dy, false);
    }

    function focusSettingsItem(item) {
        if (!item || !item.visible || !item.enabled)
            return false;
        item.forceActiveFocus();
        return true;
    }

    // Tab/Shift+Tab wrap through every focusable item. Up/Down (and Left/Right
    // inside the confirmation dialog) step without wrapping, so arrow keys never
    // jump from the last control back to the sidebar.
    function handleSettingsNavigation(event) {
        if (!root.settingsOpen)
            return false;
        var isTab = event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab;
        var isStep = event.key === Qt.Key_Up || event.key === Qt.Key_Down
            || (root.footerHideConfirmationOpen && (event.key === Qt.Key_Left || event.key === Qt.Key_Right));
        if (!isTab && !isStep)
            return false;
        var forward = isTab
            ? event.key !== Qt.Key_Backtab && !(event.modifiers & Qt.ShiftModifier)
            : event.key === Qt.Key_Down || event.key === Qt.Key_Right;
        var surface = root.keyboardSurface();
        if (!surface)
            return false;
        if (root.footerHideConfirmationOpen)
            surface.moveFooterConfirmationFocus(forward, isTab);
        else
            surface.moveSettingsFocus(forward, isTab);
        event.accepted = true;
        return true;
    }

    function handleSettingsTab(event) {
        if (event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab)
            return false;
        return root.handleSettingsNavigation(event);
    }

    function setFilter(value) {
        root.filterText = value;
        root.hoveredToplevel = null;
        root.clearPreview();
        root.modelRevision++;
    }

    function setWorkspaceScope(value) {
        var next = value === "current" ? "current" : "all";
        if (next === "current" && !root.workspaceForScreen(root.keyboardScreenName))
            return;
        if (next === root.workspaceScope)
            return;
        root.workspaceScope = next;
        root.hoveredToplevel = null;
        root.clearPreview();
        root.modelRevision++;
        root.selectedToplevel = root.originToplevel;
    }

    function toggleWorkspaceScope() {
        root.setWorkspaceScope(root.workspaceScope === "all" ? "current" : "all");
    }

    function refreshHyprlandState() {
        Hyprland.refreshMonitors();
        Hyprland.refreshWorkspaces();
        Hyprland.refreshToplevels();
    }

    function handleDisplayStateChanged() {
        if (!root.surfaceMounted && !root.openingPending)
            return;
        if (!root.overviewScreenPinned && (!root.surfaceMounted || root.openingPending))
            root.overviewScreenName = root.focusedMonitorName || root.keyboardScreenName;
        root.hoveredToplevel = null;
        root.clearPreview();
        root.modelRevision++;
    }

    function handleToplevelMetadataChanged(top) {
        if (!root.surfaceMounted && !root.openingPending)
            return;
        // Focus history arrives with the first refresh after a shell restart.
        if (!root.originToplevel)
            root.originToplevel = WindowModel.mostRecent(root.allToplevels);
        var membershipChanged = root.syncSessionToplevels();
        // A card takes the window's new shape, such as when closing a window
        // lets its neighbour grow. A refresh without a size keeps the old one.
        var sessionIndex = root.sessionToplevels.indexOf(top);
        var size = WindowModel.ipcFor(top).size || [];
        if (sessionIndex >= 0 && Number(size[0]) > 0 && Number(size[1]) > 0) {
            var live = root.liveAspectRatioFor(top);
            if (Math.abs(live - (root.sessionAspectRatios[sessionIndex] || 0)) > 0.01) {
                var ratios = root.sessionAspectRatios.slice();
                ratios[sessionIndex] = live;
                root.sessionAspectRatios = ratios;
            }
        }
        if (!membershipChanged)
            root.modelRevision++;
        root.clearUnlistedPreview();
    }

    function clearUnlistedPreview() {
        var listed = root.filteredToplevels;
        if ((root.previewToplevel && listed.indexOf(root.previewToplevel) === -1)
                || (root.previewExitToplevel && listed.indexOf(root.previewExitToplevel) === -1))
            root.clearPreview();
    }

    function handleToplevelCollectionChanged() {
        if (!root.surfaceMounted && !root.openingPending)
            return;
        var previous = root.filteredToplevels;
        var selected = root.selection;
        var membershipChanged = root.syncSessionToplevels();
        if (!membershipChanged && root.filterText.length > 0)
            root.modelRevision++;
        root.selectedToplevel = WindowModel.successorFor(previous, root.filteredToplevels, selected);
        root.clearUnlistedPreview();
    }

    function activate(top) {
        if (!top)
            return;
        root.pendingWorkspace = null;
        root.pendingActivation = top;
        root.pendingFocusAddress = WindowModel.addressFor(top);
        root.pendingFocusAttempts = 0;
        root.dismiss();
    }

    // Normalize a Hyprland address from IPC or a toplevel, as "0x...".
    function focusAddressOf(value) {
        if (value && typeof value === "object")
            return WindowModel.addressFor(value);
        var text = String(value || "").replace(/^address:/i, "");
        if (text.indexOf("0x") === 0 || text.indexOf("0X") === 0)
            text = text.slice(2);
        return /^[0-9a-fA-F]+$/.test(text) ? "0x" + text : "";
    }

    function toplevelForAddress(address) {
        var addr = root.focusAddressOf(address);
        if (!addr)
            return null;
        var lists = [root.sessionToplevels, root.allToplevels];
        for (var listIndex = 0; listIndex < lists.length; listIndex++) {
            var list = lists[listIndex] || [];
            for (var index = 0; index < list.length; index++) {
                if (WindowModel.addressFor(list[index]) === addr)
                    return list[index];
            }
        }
        return null;
    }

    // A connector name that is safe to put in a Lua string.
    function luaMonitorName(screenName) {
        var name = String(screenName || "");
        return /^[A-Za-z0-9_.-]+$/.test(name) ? name : "";
    }

    function stripWorkspacesForScreen(screenName) {
        return WorkspaceModel.withPlaceholders(WorkspaceModel.stripWorkspaces(root.allWorkspaces, screenName),
            root.addedWorkspaces, screenName);
    }

    // + adds an empty workspace to the strip and keeps the overview open.
    function addWorkspace(screenName) {
        var id = root.newWorkspaceIdForScreen(screenName);
        if (id > 0)
            root.addedWorkspaces = root.addedWorkspaces.concat([WorkspaceModel.placeholder(id, screenName)]);
    }

    function activeWorkspaceIdForScreen(screenName) {
        var monitor = root.monitorForScreen(screenName);
        return monitor && monitor.activeWorkspace ? Number(monitor.activeWorkspace.id) : 0;
    }

    function blockForScreen(screenName) {
        return WorkspaceModel.blockFor(root.workspaceBlocks, screenName, root.activeWorkspaceIdForScreen(screenName));
    }

    function newWorkspaceIdForScreen(screenName) {
        var ids = root.allWorkspaces.concat(root.addedWorkspaces).map(function (workspace) { return Number(workspace.id); });
        return WorkspaceModel.newWorkspaceId(ids, root.blockForScreen(screenName));
    }

    // Closes the overview onto a workspace of a display.
    function switchToWorkspace(id, screenName) {
        if (!(id >= 1))
            return;
        root.pendingActivation = null;
        root.pendingFocusAddress = "";
        root.pendingFocusAttempts = 0;
        root.pendingWorkspace = { id: id, screen: String(screenName || "") };
        root.dismiss();
    }

    // Number keys pick a slot of the display taking the keyboard, as Super+N does.
    function switchToSlot(slot) {
        var screenName = root.keyboardScreenName;
        root.switchToWorkspace(WorkspaceModel.slotId(root.blockForScreen(screenName), slot), screenName);
    }

    // Slot 1–10 if this key should jump to a workspace, otherwise 0.
    // Only Alt+1–0 jumps; plain digits always type into the search.
    function workspaceSlotForEvent(key, scanCode, modifiers) {
        if (!root.workspaceStrip)
            return 0;
        if (!(modifiers & Qt.AltModifier))
            return 0;
        if (modifiers & (Qt.ControlModifier | Qt.MetaModifier))
            return 0;
        return WorkspaceModel.slotForKey(key, scanCode);
    }

    // Moves a window to a workspace of a display, or to a new one ("new"),
    // without following it. The overview stays open.
    function moveToWorkspace(top, target, screenName) {
        var id = target === "new" ? root.newWorkspaceIdForScreen(screenName) : Number(target);
        var address = WindowModel.addressFor(top);
        var workspace = top && top.workspace ? top.workspace : null;
        if (!address || !(id >= 1) || WindowModel.isPinned(top) || (workspace && Number(workspace.id) === id))
            return;
        var lua = "hl.dispatch(hl.dsp.window.move({ workspace = '" + id + "', follow = false, window = 'address:" + address + "' }))";
        // A workspace that does not exist yet opens on the window's display;
        // bring it to this one.
        var exists = root.allWorkspaces.some(function (existing) { return Number(existing.id) === id; });
        var monitor = root.luaMonitorName(screenName);
        var windowMonitor = top.monitor ? String(top.monitor.name || "") : "";
        if (!exists && monitor && windowMonitor !== monitor)
            lua += "; hl.dispatch(hl.dsp.workspace.move({ workspace = '" + id + "', monitor = '" + monitor + "' }))";
        Hyprland.dispatch("(function() " + lua + " end)");
        // Hyprland reports where the window now sits on the next refresh.
        movedWindowRefresh.restart();
    }

    // Also restarted when the session's windows change.
    Timer {
        id: movedWindowRefresh
        interval: 100
        onTriggered: root.refreshHyprlandState()
    }

    FileView {
        id: workspaceBlocksFile
        path: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/omarchy/monitors/workspaces"
        watchChanges: true
        printErrors: false
        onLoaded: root.workspaceBlocks = text()
        onLoadFailed: root.workspaceBlocks = ""
        onFileChanged: Qt.callLater(workspaceBlocksFile.reload)
    }

    // When the exclusive-keyboard layer lets go, Hyprland first returns
    // focus to the window that had it before the overview opened. The
    // overlay can still be fading out (fade is 400 ms by default), and
    // unmounting it restores that window again — or pointer-enters the
    // window under the cursor, often a Super+Alt+F maximized one filling
    // the viewport. Focus is dispatched only after the surfaces are gone,
    // then retried briefly if it does not stick.
    function schedulePendingActivation() {
        if (!(root.pendingActivation || root.pendingWorkspace || root.pendingFocusAddress))
            return;
        if (root.opened || root.openingPending || root.surfaceMounted)
            return;
        pendingActivationTimer.restart();
    }

    Timer {
        id: pendingActivationTimer
        interval: 32
        onTriggered: {
            if (root.opened || root.openingPending || root.surfaceMounted)
                return;
            if (!(root.pendingActivation || root.pendingWorkspace || root.pendingFocusAddress))
                return;
            root.dispatchPendingActivation();
        }
    }

    // If Hyprland restores the previous window (or a fullscreen neighbour)
    // after the first dispatch, try again a few times, then give up.
    Timer {
        id: pendingFocusRetryTimer
        interval: 100
        onTriggered: {
            if (root.opened || root.openingPending || root.surfaceMounted) {
                root.pendingFocusAddress = "";
                root.pendingFocusAttempts = 0;
                return;
            }
            var address = root.pendingFocusAddress;
            if (!address) {
                root.pendingFocusAttempts = 0;
                return;
            }
            if (WindowModel.addressFor(Hyprland.activeToplevel) === address) {
                root.pendingFocusAddress = "";
                root.pendingFocusAttempts = 0;
                return;
            }
            root.schedulePendingActivation();
        }
    }

    // Lua that focuses, raises, and if needed uncovers the target.
    // Choice when another window on the same workspace is maximized or
    // fullscreen: leave that state alone if the target already has focus
    // (layout-aware Super+Alt+F can stay full-width while the tape moves).
    // If focus did not stick, unset those neighbours so the chosen window
    // can be shown, then focus it again. If the target itself is
    // maximized/fullscreen and a floating window covers it, unset and set
    // its state so it returns to the top, as before.
    function focusAddressScript(address, top) {
        var target = "window = 'address:" + address + "'";
        var raise = "hl.dispatch(hl.dsp.window.alter_zorder({ mode = 'top', " + target + " }))";
        raise += "; local w = hl.get_window('address:" + address + "')"
            + "; if w and (w.fullscreen == 1 or w.fullscreen == 2) and w.workspace then"
            + " local covered = false"
            + " for _, other in ipairs(hl.get_workspace_windows(tostring(w.workspace.id))) do"
            + " if other.address ~= w.address and other.floating and (other.fullscreen or 0) == 0 then covered = true end"
            + " end"
            + " if covered then"
            + " local mode = w.fullscreen == 1 and 'maximized' or 'fullscreen'"
            + "; hl.dispatch(hl.dsp.window.fullscreen({ mode = mode, action = 'unset', window = w }))"
            + "; hl.dispatch(hl.dsp.window.fullscreen({ mode = mode, action = 'set', window = w }))"
            + " end end";
        var focus = "hl.dispatch(hl.dsp.focus({ " + target + " })); " + raise;
        var monitor = Hyprland.focusedMonitor;
        var workspaceId = monitor && monitor.activeWorkspace ? Number(monitor.activeWorkspace.id) : -1;
        if (top && WindowModel.isMinimized(top) && workspaceId >= 1) {
            focus = "hl.dispatch(hl.dsp.window.set_prop({ prop = 'no_anim', value = '1', " + target + " })); "
                + "hl.dispatch(hl.dsp.window.move({ workspace = '" + workspaceId + "', follow = false, " + target + " })); "
                + focus;
            restoredAnimationTimer.targets.push(target);
            restoredAnimationTimer.restart();
        }
        var ensure = "local w = hl.get_window('address:" + address + "'); local a = hl.get_active_window(); "
            + "if w and (not a or a.address ~= w.address) then "
            + "if w.workspace then for _, other in ipairs(hl.get_workspace_windows(tostring(w.workspace.id))) do "
            + "if other.address ~= w.address and (other.fullscreen or 0) > 0 then "
            + "local mode = other.fullscreen == 1 and 'maximized' or 'fullscreen'; "
            + "hl.dispatch(hl.dsp.window.fullscreen({ mode = mode, action = 'unset', window = other })) "
            + "end end end; "
            + "hl.dispatch(hl.dsp.focus({ " + target + " })); "
            + "hl.dispatch(hl.dsp.window.alter_zorder({ mode = 'top', " + target + " })) end";
        if (root.moveCursorToWindow)
            return "(function() " + focus + "; " + ensure + " end)";
        return "(function() local p = hl.get_cursor_pos(); " + focus
            + "; hl.dispatch(hl.dsp.cursor.move({ x = p.x, y = p.y })); " + ensure + " end)";
    }

    // Runs once the overlay surfaces are gone. Keyboard loss alone is too
    // early: Hyprland also restores the previous window when the layer
    // unmaps, and a maximized neighbour can take the pointer.
    function dispatchPendingActivation() {
        if (root.opened || root.openingPending || root.surfaceMounted)
            return;
        var workspace = root.pendingWorkspace;
        if (workspace) {
            root.pendingWorkspace = null;
            root.pendingActivation = null;
            root.pendingFocusAddress = "";
            root.pendingFocusAttempts = 0;
            pendingFocusRetryTimer.stop();
            var monitor = root.luaMonitorName(workspace.screen);
            var show = "hl.dispatch(hl.dsp.focus({ workspace = '" + workspace.id + "' }))";
            // A workspace that does not exist yet opens on the focused display.
            if (monitor)
                show = "local m = hl.get_monitor('" + monitor + "'); if m and not m.focused then "
                    + "hl.dispatch(hl.dsp.focus({ monitor = '" + monitor + "' })) end; " + show;
            Hyprland.dispatch("(function() " + show + " end)");
            return;
        }
        var top = root.pendingActivation;
        var address = WindowModel.addressFor(top) || root.pendingFocusAddress;
        root.pendingActivation = null;
        if (!address) {
            root.pendingFocusAddress = "";
            root.pendingFocusAttempts = 0;
            return;
        }
        if (root.pendingFocusAttempts >= 4) {
            root.pendingFocusAddress = "";
            root.pendingFocusAttempts = 0;
            pendingFocusRetryTimer.stop();
            return;
        }
        root.pendingFocusAddress = address;
        root.pendingFocusAttempts += 1;
        Hyprland.dispatch(root.focusAddressScript(address, top));
        pendingFocusRetryTimer.restart();
    }

    // Keep every restore target when rapid activations restart the delay.
    Timer {
        id: restoredAnimationTimer
        property var targets: []
        interval: 400
        onTriggered: {
            for (var index = 0; index < targets.length; index++)
                Hyprland.dispatch("hl.dsp.window.set_prop({ prop = 'no_anim', value = 'unset', " + targets[index] + " })");
            targets = [];
        }
    }

    // Windows the overview asked to close. Their captures stop first:
    // Hyprland drops the shell's whole Wayland connection when it is asked to
    // capture a window that has just been destroyed.
    property var closingToplevels: []

    function captureSourceFor(top) {
        return root.closingToplevels.indexOf(top) === -1 ? WindowModel.waylandFor(top) : null;
    }

    function requestClose(top) {
        var wayland = WindowModel.waylandFor(top);
        if (!wayland || typeof wayland.close !== "function")
            return;
        root.closingToplevels = root.closingToplevels.concat([top]);
        closingRelease.restart();
        // Sent after the captures have let go of the window.
        Qt.callLater(function () { wayland.close(); });
    }

    // A window that is still open, such as one asking to save first, gets its
    // capture back.
    Timer {
        id: closingRelease
        interval: 2000
        onTriggered: root.closingToplevels = []
    }

    function resetSessionToplevels() {
        var next = [];
        for (var index = 0; index < root.allToplevels.length; index++)
            if (WindowModel.isEligible(root.allToplevels[index]))
                next.push(root.allToplevels[index]);
        root.sessionToplevels = next;
        root.captureSessionAspectRatios();
        root.modelRevision++;
    }

    function syncSessionToplevels() {
        if (!root.surfaceMounted && !root.openingPending)
            return false;
        var current = [];
        for (var currentIndex = 0; currentIndex < root.allToplevels.length; currentIndex++)
            if (WindowModel.isEligible(root.allToplevels[currentIndex]))
                current.push(root.allToplevels[currentIndex]);

        var next = [];
        var nextRatios = [];
        for (var oldIndex = 0; oldIndex < root.sessionToplevels.length; oldIndex++) {
            var existing = root.sessionToplevels[oldIndex];
            if (current.indexOf(existing) === -1)
                continue;
            next.push(existing);
            nextRatios.push(root.sessionAspectRatios[oldIndex] || root.liveAspectRatioFor(existing));
        }
        for (var newIndex = 0; newIndex < current.length; newIndex++) {
            var candidate = current[newIndex];
            if (next.indexOf(candidate) !== -1)
                continue;
            next.push(candidate);
            nextRatios.push(root.liveAspectRatioFor(candidate));
        }

        var changed = next.length !== root.sessionToplevels.length;
        for (var compareIndex = 0; !changed && compareIndex < next.length; compareIndex++)
            changed = next[compareIndex] !== root.sessionToplevels[compareIndex];
        if (!changed)
            return false;
        root.sessionToplevels = next;
        root.sessionAspectRatios = nextRatios;
        root.modelRevision++;
        // A window opening or closing retiles its neighbours, and Hyprland
        // reports their new sizes on the next refresh.
        movedWindowRefresh.restart();
        return true;
    }

    function captureSessionAspectRatios() {
        var ratios = [];
        for (var index = 0; index < root.sessionToplevels.length; index++)
            ratios.push(root.liveAspectRatioFor(root.sessionToplevels[index]));
        root.sessionAspectRatios = ratios;
    }

    function formatWorkspaceLabel(name) {
        return WindowModel.formatWorkspaceLabel(name, root.workspaceLabelStyle);
    }

    function workspaceName(top) {
        return root.formatWorkspaceLabel(WindowModel.workspaceName(top));
    }

    function workspaceLabel(top) {
        return "Workspace " + root.workspaceName(top);
    }

    function monitorForScreen(screenName) {
        var wanted = String(screenName || "");
        var monitors = Hyprland.monitors ? Hyprland.monitors.values : [];
        for (var index = 0; index < monitors.length; index++) {
            var monitor = monitors[index];
            if (monitor && monitor.name === wanted)
                return monitor;
        }
        return null;
    }

    function workspaceForScreen(screenName) {
        if (DisplayModel.usesOwnWindows(root.multiMonitorMode)) {
            var monitor = root.monitorForScreen(screenName);
            if (monitor && monitor.activeWorkspace)
                return monitor.activeWorkspace;
        }
        return Hyprland.focusedWorkspace || null;
    }

    function activeWorkspaceLabelForScreen(screenName) {
        var workspace = root.workspaceForScreen(screenName);
        if (!workspace)
            return "—";
        return root.formatWorkspaceLabel(String(workspace.name || workspace.id || "—"));
    }

    function workspaceScopeLabelForScreen(screenName) {
        return root.workspaceScope === "current"
            ? "Workspace " + root.activeWorkspaceLabelForScreen(screenName)
            : "All workspaces";
    }

    function isOnScreen(top, screenName) {
        return WindowModel.isOnScreen(top, screenName, DisplayModel.usesOwnWindows(root.multiMonitorMode));
    }

    function isOnWorkspace(top, workspace) {
        return WindowModel.isOnWorkspace(top, workspace);
    }

    function toplevelsOnScreen(screenName) {
        var result = [];
        var source = root.surfaceMounted || root.openingPending ? root.sessionToplevels : root.allToplevels;
        for (var index = 0; index < source.length; index++) {
            var top = source[index];
            if (top && root.isOnScreen(top, screenName))
                result.push(top);
        }
        return result;
    }

    function toplevelsForScreen(screenName) {
        // gregoire.overview: the search field drives the omacast panel only;
        // the grid always shows every window.
        var needle = "";
        var currentWorkspace = root.workspaceForScreen(screenName);
        var candidates = root.toplevelsOnScreen(screenName);
        var result = [];
        for (var index = 0; index < candidates.length; index++) {
            var top = candidates[index];
            if (root.workspaceScope === "current" && !root.isOnWorkspace(top, currentWorkspace))
                continue;
            if (root.overviewMode === "app-windows" && !WindowModel.matchesApp(top, root.appKey))
                continue;
            var haystack = WindowModel.searchTextFor(top);
            if (!needle || haystack.indexOf(needle) !== -1)
                result.push(top);
        }
        return result;
    }

    function toplevelListsEqual(left, right) {
        if (left.length !== right.length)
            return false;
        for (var index = 0; index < left.length; index++)
            if (left[index] !== right[index])
                return false;
        return true;
    }

    function liveAspectRatioFor(top) {
        return WindowModel.aspectRatioFor(top);
    }

    function aspectRatioFor(top) {
        if (root.surfaceMounted) {
            var index = root.sessionToplevels.indexOf(top);
            if (index >= 0 && root.sessionAspectRatios[index] > 0)
                return root.sessionAspectRatios[index];
        }
        return root.liveAspectRatioFor(top);
    }

    function previewRectFor(top, sourceRect, width, height, padding, footerHeight) {
        return GridLayout.previewRect(root.aspectRatioFor(top), root.previewPlacement === "centered",
            sourceRect, width, height, padding, footerHeight);
    }

    // Steps to the nearest card in a direction, across every mounted grid.
    function moveDirectional(dx, dy, slowMotion) {
        if (!root.surfaceMounted)
            return;
        var rects = [];
        var tops = [];
        var surfaces = surfaceInstances.instances;
        for (var index = 0; index < surfaces.length; index++) {
            if (!surfaces[index])
                continue;
            rects = rects.concat(surfaces[index].navigationRects());
            tops = tops.concat(surfaces[index].screenToplevels);
        }
        var bestIndex = GridLayout.neighbourIndex(rects, tops.indexOf(root.selection), dx, dy);
        if (bestIndex < 0)
            return;

        var previousPreview = root.previewToplevel;
        var next = tops[bestIndex];
        root.selectedToplevel = next;
        if (previousPreview) {
            root.previewSlowMotion = false;
            root.previewNavigationSlowMotion = slowMotion === true;
            previewExitTimer.stop();
            root.previewExitToplevel = previousPreview;
            root.previewToplevel = next;
            previewExitTimer.restart();
        }
    }

    function togglePreview(slowMotion) {
        root.previewNavigationSlowMotion = false;
        root.previewSlowMotion = slowMotion === true;
        if (root.previewToplevel) {
            root.previewExitToplevel = root.previewToplevel;
            root.previewToplevel = null;
            previewExitTimer.restart();
            return;
        }
        previewExitTimer.stop();
        root.previewExitToplevel = null;
        var target = root.hoveredToplevel || root.selection;
        if (target && root.filteredToplevels.indexOf(target) !== -1) {
            root.selectedToplevel = target;
            root.previewToplevel = target;
        }
    }

    // The app's name from its desktop entry, else its app id.
    function appNameFor(top) {
        var identity = IconResolver.identityFor(top);
        var entries = DesktopEntries.applications ? DesktopEntries.applications.values : [];
        var entry = IconResolver.findEntry(entries, identity.candidates);
        return String((entry && entry.name) || WindowModel.appIdFor(top) || "App");
    }

    function iconFor(top) {
        var identity = IconResolver.identityFor(top);
        if (Object.prototype.hasOwnProperty.call(root.iconCache, identity.key))
            return root.iconCache[identity.key];
        var entries = DesktopEntries.applications ? DesktopEntries.applications.values : [];
        var entry = IconResolver.findEntry(entries, identity.candidates);
        var iconName = entry
            ? String(entry.icon || "application-x-executable")
            : String(identity.candidates[0] || "application-x-executable");
        var appLibrary = root.shell && root.shell.appLibrary ? root.shell.appLibrary : null;
        var result = appLibrary && typeof appLibrary.iconSource === "function"
            ? String(appLibrary.iconSource(iconName) || "")
            : "";
        if (!result)
            result = root.appIconSource(iconName);
        // Drop identities no open window has, so closed or renamed windows do
        // not pile up: after each miss the cache holds only open windows.
        var live = {};
        for (var index = 0; index < root.allToplevels.length; index++)
            live[IconResolver.identityFor(root.allToplevels[index]).key] = true;
        for (var key in root.iconCache)
            if (!live[key])
                delete root.iconCache[key];
        root.iconCache[identity.key] = result;
        return result;
    }

    function handleKey(event) {
        if (root.settingsOpen) {
            if (event.key === Qt.Key_Escape) {
                if (root.footerHideConfirmationOpen)
                    root.closeFooterHideConfirmation();
                else
                    root.closeSettings();
                event.accepted = true;
            } else {
                event.accepted = false;
            }
            return;
        }
        if (root.handleAppPanelKey(event)) {
            event.accepted = true;
            return;
        }
        if (event.key === Qt.Key_Escape) {
            if (root.draggedToplevel)
                root.draggedToplevel = null;
            else if (root.previewToplevel || root.previewExitToplevel)
                root.clearPreview();
            else
                root.dismiss();
        } else if (event.key === Qt.Key_Space || event.text === " ") {
            if (!event.isAutoRepeat)
                root.togglePreview(Boolean(event.modifiers & Qt.ShiftModifier));
        }
        else if (event.key === Qt.Key_Tab
                && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
            if (!event.isAutoRepeat)
                root.toggleWorkspaceScope();
        }
        else if (event.key === Qt.Key_Left)
            root.moveDirectional(-1, 0, Boolean(event.modifiers & Qt.ShiftModifier));
        else if (event.key === Qt.Key_Right)
            root.moveDirectional(1, 0, Boolean(event.modifiers & Qt.ShiftModifier));
        else if (event.key === Qt.Key_Up)
            root.moveDirectional(0, -1, Boolean(event.modifiers & Qt.ShiftModifier));
        else if (event.key === Qt.Key_Down)
            root.moveDirectional(0, 1, Boolean(event.modifiers & Qt.ShiftModifier));
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
            root.activate(root.selection);
        else if (event.key === Qt.Key_Q
                && Boolean(event.modifiers & Qt.ShiftModifier)
                && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
            if (!event.isAutoRepeat)
                root.requestClose(root.selection);
        }
        // Alt+1–0 jumps to a workspace. Plain digits always type into the search,
        // even when the field is still empty.
        else if (root.workspaceSlotForEvent(event.key, event.nativeScanCode, event.modifiers) > 0) {
            if (!event.isAutoRepeat)
                root.switchToSlot(root.workspaceSlotForEvent(event.key, event.nativeScanCode, event.modifiers));
        }
        else if (Util.editsFilter(event, root.filterText))
            root.setFilter(Util.editedFilter(event, root.filterText));
        else if (event.text && event.text.length === 1 && event.text.charCodeAt(0) >= 32 && !(event.modifiers & (Qt.AltModifier | Qt.MetaModifier)))
            root.setFilter(root.filterText + event.text);
        else
            return;
        event.accepted = true;
    }

    Connections {
        target: Hyprland.toplevels
        function onValuesChanged() { root.handleToplevelCollectionChanged(); }
    }

    Instantiator {
        model: Hyprland.toplevels

        delegate: Connections {
            required property var modelData
            target: modelData
            function onWorkspaceChanged() { root.handleDisplayStateChanged(); }
            function onMonitorChanged() { root.handleDisplayStateChanged(); }
            function onLastIpcObjectChanged() { root.handleToplevelMetadataChanged(modelData); }
            function onWaylandHandleChanged() { root.handleToplevelCollectionChanged(); }
        }
    }

    Instantiator {
        model: Hyprland.monitors

        delegate: Connections {
            required property var modelData
            target: modelData
            function onActiveWorkspaceChanged() { root.handleDisplayStateChanged(); }
        }
    }

    Connections {
        target: DesktopEntries.applications
        function onValuesChanged() {
            root.iconCache = {};
        }
    }

    Connections {
        target: root.shell && root.shell.appLibrary ? root.shell.appLibrary : null
        function onIconIndexChanged() { root.iconCache = {}; }
    }

    Timer {
        id: previewExitTimer
        interval: root.previewAnimationDuration
        onTriggered: {
            root.previewExitToplevel = null;
            root.previewNavigationSlowMotion = false;
            if (!root.previewToplevel)
                root.previewSlowMotion = false;
        }
    }

    NumberAnimation {
        id: overviewMotionAnimation
        target: root
        property: "motionProgress"
        onFinished: root.completeMotion()
    }

    WallpaperSource {
        id: wallpaperSource
        active: (root.backgroundMode === "wallpaper" || root.workspaceStrip) && (root.openingPending || root.surfaceMounted)
        retained: root.backgroundMode === "wallpaper"
    }

    // A hidden copy of each display's wallpaper backdrop keeps its decoded
    // image referenced while the overview is closed. Qt drops an unreferenced
    // image this large from its cache at once, so every opening would decode
    // it again and show the base colour until it was ready.
    Variants {
        model: root.backgroundMode === "wallpaper" ? Quickshell.screens : []

        WallpaperBackdrop {
            required property var modelData
            visible: false
            width: modelData.width
            height: modelData.height
            pixelRatio: modelData.devicePixelRatio
            source: wallpaperSource.source
            blur: root.effectiveBackgroundBlur
        }
    }

    Timer {
        id: backgroundBlurUpdate
        interval: 16
        onTriggered: {
            if (!backgroundBlurSession.running)
                return;
            var requested = root.requestedBackgroundBlur();
            if (requested === root.lastRequestedBlur)
                return;
            root.lastRequestedBlur = requested;
            root.writeBackgroundBlur(requested);
        }
    }

    Timer {
        id: hotCornerRearm
        interval: 100
        onTriggered: {
            // Hiding the closed corner under the overview reports an exit
            // even though the pointer never moved. Arming then would let the
            // first motion out of the corner dismiss the overview again.
            if (root.surfaceMounted && !root.overviewPointerSeen())
                return;
            if (!root.hotCornerHovered())
                root.hotCornerArmed = true;
        }
    }

    Process {
        id: backgroundBlurSession
        command: [root.pluginDir + "/background-blur-session"]
        stdinEnabled: true
        onStarted: {
            var initialBlur = root.requestedBackgroundBlur();
            root.lastRequestedBlur = initialBlur;
            root.writeBackgroundBlur(initialBlur);
        }
        stdout: SplitParser {
            onRead: function (line) {
                var applied = Number(line);
                if (!isFinite(applied))
                    return;
                if (applied < 0) {
                    if (root.backgroundBlurReleasePhase > 0) {
                        root.backgroundBlurReleasePhase = 0;
                        backgroundBlurSession.running = false;
                        if (root.surfaceMounted) {
                            root.surfaceMounted = false;
                            root.backgroundBlurPrimed = false;
                            root.clearOverviewScreen();
                        }
                        if (root.openingPending) {
                            root.backgroundBlurFailed = true;
                            root.prepareOpenSurface();
                        } else {
                            root.finishDismiss();
                        }
                        return;
                    }
                    root.backgroundBlurFailed = true;
                    root.prepareOpenSurface();
                    return;
                }
                if (applied === 0 && root.backgroundBlurReleasePhase === 1) {
                    root.backgroundBlurReleasePhase = 0;
                    if (root.openingPending) {
                        root.lastRequestedBlur = root.requestedBackgroundBlur();
                        root.writeBackgroundBlur(root.lastRequestedBlur);
                    } else {
                        backgroundBlurSession.running = false;
                        root.releaseBlurredSurface();
                    }
                    return;
                }
                if (root.openingPending) {
                    root.backgroundBlurReleasePhase = 0;
                    root.backgroundBlurPrimed = true;
                    root.prepareOpenSurface();
                }
            }
        }
        onExited: function (exitCode, exitStatus) { // qmllint disable signal-handler-parameters
            root.backgroundBlurPrimed = false;
            root.lastRequestedBlur = -1;
            if (root.backgroundBlurReleasePhase > 0) {
                root.backgroundBlurReleasePhase = 0;
                if (root.surfaceMounted) {
                    root.surfaceMounted = false;
                    root.clearOverviewScreen();
                }
                if (!root.surfaceMounted && !root.openingPending)
                    root.finishDismiss();
            }
            if (root.openingPending) {
                root.backgroundBlurFailed = true;
                root.prepareOpenSurface();
            }
        }
    }

    // Let compositor keybinds reach the resident shell without spawning a CLI.
    Connections {
        target: Hyprland
        function onFocusedMonitorChanged() { root.handleDisplayStateChanged(); }
        function onFocusedWorkspaceChanged() { root.handleDisplayStateChanged(); }
        function onActiveToplevelChanged() {
            // While the overview is open it owns the selection (hover and
            // arrows). Hyprland's active window is still the one that had
            // focus when we opened, and syncing it here stole the highlight
            // back from the hovered card.
            if (root.opened)
                return;
            if (root.pendingActivation || root.pendingWorkspace || root.pendingFocusAddress)
                root.schedulePendingActivation();
        }
        function onRawEvent(event) {
            if (event && event.name === "configreloaded") {
                compositorBorders.refresh();
                root.installLayerRule();
            }
            if (event && event.name === "custom" && event.data === "gregoire.overview:toggle")
                root.toggle();
            if (event && event.name === "fullscreen" && root.hotCornerIgnoreFullscreen)
                Hyprland.refreshToplevels();
        }
    }

    // ---- gregoire.overview: launcher results inside the overview ----------
    // Typing shows desktop entries at once, then asks the chosen launcher for
    // ranked apps and Omarchy commands. "auto" (default) uses omacast when it
    // is loaded, or a running omarchycast daemon, and otherwise stays on
    // desktop entries. Set appSource to force one source.
    readonly property string appSource: SettingsSchema.read(root.pluginEntry, "appSource")
    property var launcherDetect: null
    property int launcherFailCount: 0
    property bool launcherUnhealthy: false
    readonly property string effectiveSource: {
        var picked = LauncherSearch.pickSource(root.appSource, root.launcherDetect);
        if (root.launcherUnhealthy && (picked === "omacast" || picked === "omarchycast"))
            return "omarchy";
        return picked || "omarchy";
    }
    readonly property bool launcherReady: !!LauncherSearch.pickSource(root.appSource, root.launcherDetect)
    readonly property string appSourceStatus: LauncherSearch.usingLabel(root.appSource, root.effectiveSource, root.launcherDetect, !root.launcherUnhealthy)
    property var appResults: []
    property int appIndex: 0
    property bool appPanelFocused: false
    property string appResultsQuery: ""
    property string pendingLauncherQuery: ""
    property var omacastFrecency: ({})
    readonly property bool appPanelVisible: root.opened && root.filterText.trim().length > 0 && root.appResults.length > 0
    // The panel's selection is live when it has focus, or when no window matches.
    readonly property bool appPanelActive: root.appPanelVisible && root.appPanelFocused

    onFilterTextChanged: root.refreshAppResults()
    onAppSourceChanged: {
        root.launcherUnhealthy = false;
        root.launcherFailCount = 0;
        if (root.opened)
            launcherDetectTimer.restart();
        root.refreshAppResults();
    }
    onOpenedChanged: {
        if (!root.opened) {
            root.appPanelFocused = false;
            root.appResults = [];
            launcherSearchTimer.stop();
            launcherDetectTimer.stop();
        } else {
            root.launcherUnhealthy = false;
            root.launcherFailCount = 0;
            // After the surface is up: detect calls back into this shell, so
            // starting it in the same turn as open would stretch the open path.
            launcherDetectTimer.restart();
            root.refreshFrameIndex();
            root.refreshIconIndex();
        }
    }

    FileView {
        id: omacastFrecencyFile
        path: (Quickshell.env("XDG_DATA_HOME") || (Quickshell.env("HOME") + "/.local/share")) + "/omacast/db/frecency.json"
        watchChanges: true
        printErrors: false
        onLoaded: {
            try {
                var doc = JSON.parse(text());
                root.omacastFrecency = doc && doc.items && typeof doc.items === "object" ? doc.items : ({});
            } catch (error) {
                root.omacastFrecency = ({});
            }
        }
        onFileChanged: Qt.callLater(omacastFrecencyFile.reload)
    }

    // omacast's own frecency formula (core/Frecency.js): 1 for never opened.
    function frecencyScore(id) {
        var entry = root.omacastFrecency[id];
        var anchor = entry ? Number(entry.anchor) : NaN;
        if (!isFinite(anchor))
            return 1;
        var lambda = Math.LN2 / 10;
        return Math.max(1, Math.exp(Math.min(709, lambda * (anchor - Date.now() / 1000) / 86400)));
    }

    function plainLine(value, limit) {
        return String(value === undefined || value === null ? "" : value).replace(/[\r\n\t]+/g, " ").slice(0, limit || 120);
    }

    // App icons resolved the way Omarchy's app library does, which is what
    // omacast's rows use: absolute paths, then an index of app/device icons in
    // the XDG icon dirs and pixmaps, then the icon theme.
    property var iconIndex: ({})
    property double iconIndexAt: 0

    function appIconSource(name) {
        var value = String(name || "");
        if (!value)
            return Quickshell.iconPath("application-x-executable", true);
        if (value.indexOf("file://") === 0 || value.indexOf("image://") === 0)
            return value;
        if (value.charAt(0) === "/")
            return "file://" + value;
        var found = root.iconIndex[value];
        if (found)
            return "file://" + found;
        var themed = Quickshell.iconPath(value, true);
        return themed.length > 0 ? themed : Quickshell.iconPath("application-x-executable", true);
    }

    function refreshIconIndex() {
        if (iconIndexScan.running || Date.now() - root.iconIndexAt < 600000)
            return;
        iconIndexScan.running = true;
    }

    Process {
        id: iconIndexScan
        command: ["bash", "-c", [
            'dirs="$HOME/.icons $HOME/.local/share/icons";',
            'IFS=":"; for d in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do dirs="$dirs $d/icons"; done; unset IFS;',
            '{',
            '  for base in $dirs; do',
            '    [[ -d $base ]] && find "$base" \\( -path "*/apps/*" -o -path "*/devices/*" \\) \\( -name "*.svg" -o -name "*.png" \\) 2>/dev/null;',
            '  done;',
            '  find /usr/share/pixmaps -maxdepth 1 \\( -name "*.svg" -o -name "*.png" \\) 2>/dev/null;',
            '} | awk \'/\\.svg$/ { print; next } { png[++n] = $0 } END { for (i = 1; i <= n; i++) print png[i] }\''
        ].join(" ")]
        stdout: StdioCollector {
            id: iconIndexOutput
            onStreamFinished: {
                var next = {};
                var lines = String(iconIndexOutput.text || "").split("\n");
                for (var i = 0; i < lines.length && i < 200000; i++) {
                    var path = lines[i].trim();
                    if (!path || path.charAt(0) !== "/")
                        continue;
                    var file = path.slice(path.lastIndexOf("/") + 1);
                    var dot = file.lastIndexOf(".");
                    var name = dot > 0 ? file.slice(0, dot) : file;
                    if (name && next[name] === undefined)
                        next[name] = path;
                }
                root.iconIndex = next;
                root.iconIndexAt = Date.now();
            }
        }
    }

    Timer {
        interval: 4000
        running: true
        onTriggered: root.refreshIconIndex()
    }

    // Instant results from the desktop entries, ranked like Omarchy's own app
    // search and nudged by what omacast has seen you open.
    function libraryAppRows(query) {
        var values = DesktopEntries.applications ? (DesktopEntries.applications.values || []) : [];
        var ranked = AppSearch.sortedEntries(values, query, null);
        var rows = [];
        for (var i = 0; i < ranked.length && i < 24; i++) {
            var entry = ranked[i].entry;
            var bare = String(entry.id || "").replace(/\.desktop$/, "");
            if (!bare)
                continue;
            var boost = Math.log(root.frecencyScore("app:" + bare)) / Math.LN10;
            rows.push({
                source: "omarchy",
                kind: "app",
                id: "app:" + bare,
                desktopId: bare,
                title: root.plainLine(AppSearch.entryName(entry)),
                subtitle: root.plainLine(AppSearch.entrySubtext(entry)),
                typeLabel: "Application",
                glyph: "",
                glyphFont: "",
                iconName: String(entry.icon || ""),
                rank: i - 2.5 * boost
            });
        }
        rows.sort(function (a, b) { return a.rank - b.rank; });
        return rows.slice(0, 7);
    }

    // Starts a new window of an app the way Omarchy's launcher does.
    function launchDesktopEntry(desktopId) {
        var id = String(desktopId || "").replace(/\.desktop$/, "");
        if (!/^[A-Za-z0-9._@+-]+$/.test(id))
            return;
        var entry = DesktopEntries.byId(id);
        if (entry && entry.runInTerminal) {
            var words = (entry.command || []).filter(function (word) { return !/^%[a-zA-Z]$/.test(String(word)); });
            if (words.length) {
                Quickshell.execDetached(["omarchy-launch-tui"].concat(words.map(String)));
                return;
            }
        }
        Quickshell.execDetached(["uwsm-app", "--", "gtk-launch", id + ".desktop"]);
    }

    function startLauncherDetect() {
        if (launcherDetectProc.running)
            return;
        launcherDetectProc.command = ["env", "OMARCHY_SHELL_IPC_TIMEOUT=0.6s", root.pluginDir + "/detect-launcher"];
        launcherDetectProc.running = true;
    }

    Timer {
        id: launcherDetectTimer
        interval: 80
        onTriggered: root.startLauncherDetect()
    }

    Process {
        id: launcherDetectProc
        stdout: StdioCollector {
            id: launcherDetectOutput
        }
        onExited: {
            var parsed = LauncherSearch.parseDetect(launcherDetectOutput.text);
            root.launcherDetect = parsed || { complete: true, omacastPing: false, omacastEnabled: false, omarchycastSocket: false };
            if (root.opened && root.filterText.trim())
                root.refreshAppResults();
        }
    }

    function refreshAppResults() {
        var query = root.filterText.trim();
        if (!query) {
            root.appResults = [];
            root.appIndex = 0;
            root.appPanelFocused = false;
            root.appResultsQuery = "";
            launcherSearchTimer.stop();
            return;
        }
        if (query !== root.appResultsQuery)
            root.appIndex = 0;
        // Typing hands the keyboard to the panel; Tab gives it back to the grid.
        if (!root.appResultsQuery)
            root.appPanelFocused = true;
        root.appResultsQuery = query;
        root.appResults = root.libraryAppRows(query);
        if (root.shouldQueryLauncher())
            launcherSearchTimer.restart();
        else
            launcherSearchTimer.stop();
    }

    function shouldQueryLauncher() {
        if (root.launcherUnhealthy)
            return false;
        var source = LauncherSearch.pickSource(root.appSource, root.launcherDetect);
        return source === "omacast" || source === "omarchycast";
    }

    // Waits for a pause in typing: launcher searches run on the shell's thread
    // or over a socket, so we do not start one on every key.
    Timer {
        id: launcherSearchTimer
        interval: 220
        onTriggered: root.runLauncherSearch()
    }

    function runLauncherSearch() {
        var query = root.filterText.trim();
        if (!query || !root.opened || !root.shouldQueryLauncher())
            return;
        if (launcherSearch.running) {
            root.pendingLauncherQuery = query;
            return;
        }
        root.pendingLauncherQuery = "";
        var source = LauncherSearch.pickSource(root.appSource, root.launcherDetect);
        launcherSearch.source = source;
        launcherSearch.query = query;
        if (source === "omarchycast")
            launcherSearch.command = [root.pluginDir + "/query-omarchycast", "query", query];
        else
            launcherSearch.command = ["env", "OMARCHY_SHELL_IPC_TIMEOUT=0.6s", "omarchy-shell", "omacast", "call", "rootSearch.search", JSON.stringify({ query: query })];
        launcherSearch.running = true;
    }

    Process {
        id: launcherSearch
        property string query: ""
        property string source: ""
        stdout: StdioCollector {
            id: launcherSearchOutput
        }
        onExited: function (code) {
            var query = launcherSearch.query;
            var stale = !root.opened || query !== root.filterText.trim();
            if (!stale) {
                var ok = code === 0 && root.applyLauncherResults(launcherSearch.source, query, launcherSearchOutput.text);
                if (ok)
                    root.launcherFailCount = 0;
                else
                    root.recordLauncherFailure();
            }
            if (root.pendingLauncherQuery && root.shouldQueryLauncher())
                Qt.callLater(root.runLauncherSearch);
        }
    }

    function recordLauncherFailure() {
        root.launcherFailCount += 1;
        if (root.launcherFailCount >= LauncherSearch.FAIL_LIMIT)
            root.launcherUnhealthy = true;
    }

    function applyLauncherResults(source, query, text) {
        if (!root.opened || query !== root.filterText.trim())
            return false;
        var parsed = source === "omarchycast"
            ? LauncherSearch.parseOmarchycast(text, root.plainLine)
            : LauncherSearch.parseOmacast(text, root.plainLine);
        if (!parsed || !parsed.ok)
            return false;
        var rows = parsed.rows || [];
        if (!rows.length)
            return true;
        // Keep a row the user moved to; otherwise start at the top.
        var selectedId = root.appPanelFocused && root.appResults[root.appIndex] ? root.appResults[root.appIndex].id : "";
        root.appResults = rows;
        var keep = 0;
        for (var i = 0; i < rows.length; i++)
            if (rows[i].id === selectedId)
                keep = i;
        root.appIndex = keep;
        return true;
    }

    // Opens an app or runs a command from the panel. omacast's own action
    // focuses an app's open window, records frecency, and runs Omarchy
    // commands; Shift+Enter always starts a new app window.
    function launchAppResult(row, newWindow) {
        if (!row)
            return false;
        var query = root.filterText.trim();
        root.dismiss();
        var source = row.source || root.effectiveSource;
        if (row.kind === "app" && newWindow) {
            root.launchDesktopEntry(row.desktopId);
            return true;
        }
        if (source === "omarchycast") {
            Quickshell.execDetached([root.pluginDir + "/query-omarchycast", "activate", String(row.id)]);
            return true;
        }
        // A desktop-entry row omacast has not answered yet still goes through
        // omacast, which knows the same app ids, unless omacast is not in use.
        if (row.kind === "app" && source !== "omacast" && root.effectiveSource !== "omacast") {
            root.launchDesktopEntry(row.desktopId);
            return true;
        }
        if (source === "omacast" || root.effectiveSource === "omacast") {
            Quickshell.execDetached(["omarchy-shell", "-q", "omacast", "call", "rootSearch.performAction",
                JSON.stringify({ id: row.id, action: "open", query: query })]);
            return true;
        }
        if (row.kind === "app")
            root.launchDesktopEntry(row.desktopId);
        return true;
    }

        function moveAppSelection(step) {
        if (!root.appResults.length)
            return;
        root.appIndex = Math.max(0, Math.min(root.appResults.length - 1, root.appIndex + step));
    }

    // Keys while something is typed. Returns true when the key was used.
    // Empty query: nothing here, the grid works exactly like Exposé.
    function handleAppPanelKey(event) {
        if (!root.filterText)
            return false;
        var plain = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
        var shift = Boolean(event.modifiers & Qt.ShiftModifier);
        if ((event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) && plain) {
            if (!event.isAutoRepeat && root.appPanelVisible)
                root.appPanelFocused = !root.appPanelFocused;
            return true;
        }
        if (event.key === Qt.Key_Escape) {
            if (root.previewToplevel || root.previewExitToplevel)
                return false;
            root.setFilter("");
            return true;
        }
        if ((event.key === Qt.Key_Space || event.text === " ") && plain) {
            if (root.appPanelActive || !root.appPanelVisible) {
                root.setFilter(root.filterText + " ");
                return true;
            }
            return false;
        }
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (root.appPanelActive)
                root.launchAppResult(root.appResults[root.appIndex], shift);
            else if (!root.appPanelVisible)
                return true; // results still on their way: never open a window by accident
            else
                return false; // grid has the keyboard: open the selected window
            return true;
        }
        if (!root.appPanelActive)
            return false;
        if (event.key === Qt.Key_Up) {
            root.moveAppSelection(-1);
            return true;
        }
        if (event.key === Qt.Key_Down) {
            root.moveAppSelection(1);
            return true;
        }
        if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            root.appPanelFocused = false;
            return false;
        }
        return false;
    }

    // ---- gregoire.overview: last-frame cache ------------------------------
    // Hyprland 0.56 refuses window captures for windows that do not overlap a
    // monitor, so scrolled-away columns and other workspaces get no live
    // preview. snapshot-windows keeps a small still of each window while it
    // is on screen (event-driven, throttled); cards fall back to it.
    readonly property string frameCacheDir: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/gregoire-overview/frames"
    property var frameIndex: ({})
    property double lastWindowEventAt: Date.now()
    readonly property var snapshotEvents: ["activewindowv2", "workspacev2", "openwindow", "movewindowv2",
        "fullscreen", "changefloatingmode", "focusedmonv2", "closewindow", "windowtitlev2", "minimized"]

    function cachedFrameUrl(top) {
        var address = WindowModel.addressFor(top);
        var stamp = address ? root.frameIndex[address] : undefined;
        return stamp ? "file://" + root.frameCacheDir + "/" + address + ".jpg?v=" + stamp : "";
    }

    function requestSnapshot(delay) {
        if (root.opened || root.openingPending || root.surfaceMounted)
            return;
        // A throttle, not a debounce: a busy window title must not starve it.
        if (snapshotDelay.running)
            return;
        snapshotDelay.interval = delay;
        snapshotDelay.start();
    }

    function runSnapshot() {
        if (root.opened || root.openingPending || root.surfaceMounted)
            return;
        if (snapshotProcess.running) {
            root.requestSnapshot(1500);
            return;
        }
        snapshotProcess.command = [root.pluginDir + "/snapshot-windows"];
        snapshotProcess.running = true;
    }

    function refreshFrameIndex() {
        if (!snapshotProcess.running) {
            snapshotProcess.command = [root.pluginDir + "/snapshot-windows", "list"];
            snapshotProcess.running = true;
        }
    }

    function loadFrameIndex(text) {
        var next = {};
        var lines = String(text || "").split("\n");
        for (var i = 0; i < lines.length && i < 500; i++) {
            var parts = lines[i].split("\t");
            if (parts.length === 2 && /^0x[0-9a-fA-F]+$/.test(parts[0]) && /^[0-9]+$/.test(parts[1]))
                next[parts[0]] = parts[1];
        }
        root.frameIndex = next;
    }

    Timer {
        id: openedWindowSnapshot
        interval: 3000
        onTriggered: root.requestSnapshot(10)
    }

    Timer {
        id: snapshotDelay
        interval: 800
        onTriggered: root.runSnapshot()
    }

    // A slow refresh while the desktop is in use, so long-lived windows stay
    // current without any window event. Idle desktops are left alone.
    Timer {
        interval: 45000
        running: true
        repeat: true
        onTriggered: {
            if (Date.now() - root.lastWindowEventAt < 600000)
                root.requestSnapshot(10);
        }
    }

    Timer {
        interval: 1500
        running: true
        onTriggered: root.runSnapshot()
    }

    Process {
        id: snapshotProcess
        stdout: StdioCollector {
            id: snapshotOutput
            onStreamFinished: root.loadFrameIndex(snapshotOutput.text)
        }
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            var name = event ? String(event.name || "") : "";
            if (root.snapshotEvents.indexOf(name) === -1)
                return;
            root.lastWindowEventAt = Date.now();
            root.requestSnapshot(name === "windowtitlev2" ? 2500 : 800);
            // A new window can take a moment to draw its first real frame.
            if (name === "openwindow")
                openedWindowSnapshot.restart();
        }
    }

    IpcHandler {
        target: "goverview"
        function open(): string {
            // Must not be root.toggle(): that makes "open" a duplicate of
            // "toggle", so calling open on an already-open overview closes it.
            // Mirrors close(), which correctly calls dismiss(). An overview
            // showing one app's windows widens to all of them.
            if (!root.opened && !root.openingPending)
                root.open("{}");
            else if (root.overviewMode !== "all-windows")
                root.switchOverviewMode("all-windows");
            return "ok";
        }
        // App windows (macOS Application Windows): the focused app's windows,
        // minimized ones included. Same toggle rules as toggle().
        function toggleApplication(): string {
            root.showOverview("app-windows", "");
            return "ok";
        }
        function openApplication(): string {
            if (!root.opened && !root.openingPending)
                root.open(JSON.stringify({ mode: "app-windows" }));
            else if (root.overviewMode !== "app-windows")
                root.switchOverviewMode("app-windows");
            return root.overviewMode;
        }
        // Desktop (macOS Show Desktop): a temporary peek at the desktop that
        // ends when a window is focused or the workspace changes.
        function toggleDesktop(): string {
            root.toggleDesktop();
            return "ok";
        }
        function desktop(mode: string): string {
            if (mode === "show") {
                // A Desktop already waiting for Exposé to close stays queued.
                if (root.desktopAfterDismiss)
                    return showDesktop.phase;
                if (root.opened || root.openingPending)
                    root.toggleDesktop();
                else
                    showDesktop.show();
            } else if (mode === "hide") {
                // A show waiting for Exposé to close is cancelled too.
                root.desktopAfterDismiss = false;
                showDesktop.restore(true);
            } else if (mode === "toggle") {
                root.toggleDesktop();
            } else if (mode !== "state") {
                return "expected show, hide, toggle, or state";
            }
            return showDesktop.phase;
        }
        function close(): string {
            root.dismiss();
            return "ok";
        }
        function toggle(): string {
            root.toggle();
            return "ok";
        }
        // JSON: the app panel's rows and selection, for scripts and tests.
        function apps(): string {
            return JSON.stringify({ visible: root.appPanelVisible, focused: root.appPanelFocused, active: root.appPanelActive,
                index: root.appIndex, rows: root.appResults.map(function (r) { return { id: r.id, title: r.title, source: r.source }; }) });
        }
        function version(): string {
            return "0.2.5";
        }
        function launchApp(): string {
            return root.launchAppResult(root.appResults[root.appIndex], false) ? "ok" : "no app selected";
        }
        function snapshot(): string {
            root.runSnapshot();
            return "ok";
        }
        function frames(): string {
            return JSON.stringify(root.frameIndex);
        }
        function animationDuration(style: string, value: real): string {
            return SettingsSchema.parseIpc("animationStyle", style).error || String(root.setAnimationDuration(style, value));
        }
        function animationDurationIn(style: string, value: real): string {
            return SettingsSchema.parseIpc("animationStyle", style).error || String(root.setAnimationDurationIn(style, value));
        }
        function animationDurationOut(style: string, value: real): string {
            return SettingsSchema.parseIpc("animationStyle", style).error || String(root.setAnimationDurationOut(style, value));
        }
        function slideDirection(direction: string): string {
            if (!root.isSlideDirection(direction))
                return SettingsSchema.expectedOneOf(root.slideDirections);
            return root.setSlideDirection(direction);
        }
        function slideDirectionIn(direction: string): string {
            if (!root.isSlideDirection(direction))
                return SettingsSchema.expectedOneOf(root.slideDirections);
            return root.setSlideDirectionIn(direction);
        }
        function slideDirectionOut(direction: string): string {
            if (!root.isSlideDirection(direction))
                return SettingsSchema.expectedOneOf(root.slideDirections);
            return root.setSlideDirectionOut(direction);
        }
        function previewPlacement(mode: string): string { return root.setSettingFromIpc("previewPlacement", mode); }
        function windowFooterStyle(style: string): string { return root.setSettingFromIpc("windowFooterStyle", style); }
        function selectionStyle(style: string): string { return root.setSettingFromIpc("selectionStyle", style); }
        function animationStyle(style: string): string { return root.setSettingFromIpc("animationStyle", style); }
        function backgroundMode(mode: string): string { return root.setSettingFromIpc("backgroundMode", mode); }
        function backgroundBlur(value: real): string { return root.setSettingFromIpc("backgroundBlur", value); }
        function backgroundDim(value: real): string { return root.setSettingFromIpc("backgroundDim", value); }
        function showFooter(mode: string): string { return root.setSettingFromIpc("showFooter", mode); }
        function closeButton(mode: string): string { return root.setSettingFromIpc("closeButton", mode); }
        function closeButtonSide(side: string): string { return root.setSettingFromIpc("closeButtonSide", side); }
        function initialWorkspaceScope(scope: string): string { return root.setSettingFromIpc("initialWorkspaceScope", scope); }
        function workspaceLabelStyle(style: string): string { return root.setSettingFromIpc("workspaceLabelStyle", style); }
        function workspaceStrip(mode: string): string { return root.setSettingFromIpc("workspaceStrip", mode); }
        function workspaceDrag(mode: string): string { return root.setSettingFromIpc("workspaceDrag", mode); }
        function appSource(mode: string): string { return root.setSettingFromIpc("appSource", mode); }
        // What the overview is doing now, as JSON, for scripts and live checks.
        // The filter, windows, and selection describe the open overview only.
        function state(): string {
            var open = root.opened;
            var top = open ? root.selection : null;
            return JSON.stringify({
                opened: open,
                opening: root.openingPending,
                mounted: root.surfaceMounted,
                settingsOpen: root.settingsOpen,
                scope: root.workspaceScope,
                filter: open ? root.filterText : "",
                mode: open ? root.overviewMode : null,
                app: open && root.overviewMode === "app-windows" ? root.appKey : null,
                desktop: showDesktop.phase,
                windows: open ? root.filteredToplevels.length : 0,
                selection: top ? root.windowLabel(top) : null,
                selectionAddress: top ? WindowModel.addressFor(top) : null,
                preview: root.previewToplevel !== null,
                appSource: root.appSource,
                effectiveSource: root.effectiveSource,
                using: root.appSourceStatus,
                launcherReady: root.launcherReady,
                launcherUnhealthy: root.launcherUnhealthy
            });
        }
        function get(name: string): string {
            for (var index = 0; index < HotCorners.positions.length; index++)
                if (HotCorners.commandKeyFor(HotCorners.positions[index]) === name)
                    return root.hotCornerCommands[HotCorners.positions[index]];
            if (!Object.prototype.hasOwnProperty.call(SettingsSchema.specs, name))
                return SettingsSchema.expectedOneOf(Object.keys(SettingsSchema.specs));
            var corner = root.cornerForSetting(name);
            if (corner)
                return root.hotCornerActions[corner];
            var value = SettingsSchema.read(root.pluginEntry, name);
            return typeof value === "boolean" ? (value ? "on" : "off") : String(value);
        }
        // The overview's own keys. Each answers "closed" unless it is open.
        function move(direction: string): string {
            var step = ({ left: [-1, 0], right: [1, 0], up: [0, -1], down: [0, 1] })[direction];
            if (!step)
                return SettingsSchema.expectedOneOf(["left", "right", "up", "down"]);
            if (!root.opened)
                return "closed";
            root.moveFromIpc(step[0], step[1]);
            return root.selection ? root.windowLabel(root.selection) : "";
        }
        function filter(text: string): string {
            if (!root.opened)
                return "closed";
            root.setFilter(text);
            return String(root.filteredToplevels.length);
        }
        // Type characters as the keyboard would. Plain digits always append
        // to the search; they never jump to a workspace (that is Alt+1–0).
        function typeKeys(text: string): string {
            if (!root.opened)
                return "closed";
            var value = String(text || "");
            for (var i = 0; i < value.length; i++) {
                var code = value.charCodeAt(i);
                var slot = root.workspaceSlotForEvent(code, 0, 0);
                if (slot > 0) {
                    root.switchToSlot(slot);
                    return "workspace " + slot;
                }
                root.setFilter(root.filterText + value.charAt(i));
            }
            return root.filterText;
        }
        function preview(): string {
            if (!root.opened)
                return "closed";
            root.togglePreview(false);
            return root.previewToplevel ? "on" : "off";
        }
        function activate(): string {
            if (!root.opened)
                return "closed";
            if (!root.selection)
                return "no selection";
            root.activate(root.selection);
            return "ok";
        }
        // Test hook: activate a window by Hyprland address (0x... or bare hex).
        function activateAddress(address: string): string {
            if (!root.opened)
                return "closed";
            var addr = root.focusAddressOf(address);
            if (!addr)
                return "no address";
            var top = root.toplevelForAddress(addr);
            if (top) {
                root.activate(top);
                return "ok";
            }
            root.pendingWorkspace = null;
            root.pendingActivation = null;
            root.pendingFocusAddress = addr;
            root.pendingFocusAttempts = 0;
            root.dismiss();
            return "ok";
        }
        function settings(mode: string): string {
            if (mode === "open")
                root.openSettings();
            else if (mode === "close")
                root.closeSettings();
            else if (mode === "toggle")
                root.settingsOpen ? root.closeSettings() : root.openSettings();
            else
                return "expected open, close, or toggle";
            return mode;
        }
        function hotCorner(mode: string): string { return root.setSettingFromIpc("hotCornerEnabled", mode); }
        function hotCornerPosition(position: string): string { return root.setSettingFromIpc("hotCornerPosition", position); }
        // What a corner does: off, all-windows, app-windows, or desktop.
        function hotCornerAction(position: string, action: string): string {
            if (!HotCorners.isPosition(position))
                return SettingsSchema.expectedOneOf(HotCorners.positions);
            if (!HotCorners.isAction(action))
                return SettingsSchema.expectedOneOf(HotCorners.actions);
            return root.setHotCornerAction(position, action);
        }
        // The command a corner runs with the "command" action; "" clears it.
        function hotCornerCommand(position: string, command: string): string {
            if (!HotCorners.isPosition(position))
                return SettingsSchema.expectedOneOf(HotCorners.positions);
            return root.setHotCornerCommand(position, command);
        }
        // Every corner at once, as JSON: { "top-left": "all-windows", ... }.
        function hotCorners(): string { return JSON.stringify(root.hotCornerActions); }
        function hotCornerDelay(value: real): string { return root.setSettingFromIpc("hotCornerDelay", value); }
        function hotCornerAllDisplays(mode: string): string { return root.setSettingFromIpc("hotCornerAllDisplays", mode); }
        function hotCornerIgnoreFullscreen(mode: string): string { return root.setSettingFromIpc("hotCornerIgnoreFullscreen", mode); }
        function moveCursorToWindow(mode: string): string { return root.setSettingFromIpc("moveCursorToWindow", mode); }
        function multiMonitorMode(mode: string): string { return root.setSettingFromIpc("multiMonitorMode", mode); }
    }

    component HotCornerTarget: Item {
        id: cornerTarget
        required property bool onTop
        required property bool onLeft
        readonly property bool hovered: enabled && (horizontalTarget.containsMouse || verticalTarget.containsMouse)
        signal entered()
        signal exited()

        implicitWidth: root.hotCornerReach
        implicitHeight: root.hotCornerReach

        // The two strips overlap in the corner square, so hovering is tracked
        // across both: sliding from one into the other must not restart the
        // dwell or report a spurious exit.
        onHoveredChanged: {
            if (cornerTarget.hovered) {
                if (root.effectiveHotCornerDelay > 0)
                    dwellTimer.restart();
                else
                    cornerTarget.entered();
            } else {
                dwellTimer.stop();
                cornerTarget.exited();
            }
        }

        Timer {
            id: dwellTimer
            interval: root.effectiveHotCornerDelay
            onTriggered: {
                if (cornerTarget.hovered)
                    cornerTarget.entered();
            }
        }

        MouseArea {
            id: horizontalTarget
            x: 0
            y: cornerTarget.onTop ? 0 : parent.height - height
            width: parent.width
            height: root.hotCornerDepth
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
        }

        MouseArea {
            id: verticalTarget
            x: cornerTarget.onLeft ? 0 : parent.width - width
            y: 0
            width: root.hotCornerDepth
            height: parent.height
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
        }
    }

    // One small surface per corner that does something, on each display that
    // answers it. Full-screen surfaces take over corner handling while Exposé
    // is mounted, so every corner keeps working with the overview open.
    Variants {
        id: hotCornerInstances
        model: root.hotCornerSurfaces

        PanelWindow { // qmllint disable uncreatable-type
            id: cornerSurface
            required property var modelData
            readonly property bool cornerOnTop: HotCorners.onTop(modelData.position)
            readonly property bool cornerOnLeft: HotCorners.onLeft(modelData.position)
            screen: modelData.screen
            visible: !root.surfaceMounted
            anchors {
                top: cornerSurface.cornerOnTop
                right: !cornerSurface.cornerOnLeft
                bottom: !cornerSurface.cornerOnTop
                left: cornerSurface.cornerOnLeft
            }
            implicitWidth: root.hotCornerReach
            implicitHeight: root.hotCornerReach
            color: "#02000000"
            mask: Region {
                Region {
                    x: 0
                    y: cornerSurface.cornerOnTop ? 0 : root.hotCornerReach - root.hotCornerDepth
                    width: root.hotCornerReach
                    height: root.hotCornerDepth
                }
                Region {
                    x: cornerSurface.cornerOnLeft ? 0 : root.hotCornerReach - root.hotCornerDepth
                    y: 0
                    width: root.hotCornerDepth
                    height: root.hotCornerReach
                }
            }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "goverview-hot-corner"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.exclusiveZone: -1
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            function cornerHovered() { return closedHotCorner.hovered; }

            HotCornerTarget {
                id: closedHotCorner
                anchors.fill: parent
                enabled: !root.surfaceMounted
                onTop: cornerSurface.cornerOnTop
                onLeft: cornerSurface.cornerOnLeft
                onEntered: root.triggerHotCorner(String(cornerSurface.modelData.screen.name || ""), cornerSurface.modelData.position)
                onExited: root.scheduleHotCornerRearm()
            }
        }
    }

    component OverviewSurface: PanelWindow { // qmllint disable uncreatable-type
        id: surface
        required property var modelData
        screen: modelData
        visible: true
        anchors {
            top: true
            right: true
            bottom: true
            left: true
        }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "gregoire-overview"
        WlrLayershell.layer: WlrLayer.Overlay
        // Hyprland restricts pointer hit testing to exclusive surfaces too.
        // Every backdrop must participate so clicks on other displays arrive.
        WlrLayershell.keyboardFocus: root.opened ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
        HyprlandWindow.opacity: root.motionProgress
        // gregoire.overview: closed means click-through (see surfaceInstances).
        mask: root.surfaceMounted ? null : emptyInputRegion
        BackgroundEffect.blurRegion: root.desktopBackgroundBlur > 0 // qmllint disable missing-type
                && !root.backgroundBlurFailed && root.surfaceMounted
            ? backgroundBlurRegion
            : null
        readonly property bool pointerInside: overviewPointer.hovered
        // The configured corners on this display.
        readonly property var openCorners: root.hotCornerSurfaces.filter(function (corner) {
            return corner.screen === surface.modelData;
        })
        function cornerHovered() {
            for (var index = 0; index < openCornerTargets.count; index++) {
                var target = openCornerTargets.itemAt(index) as HotCornerTarget;
                if (target && target.hovered)
                    return true;
            }
            return false;
        }

        Region {
            id: backgroundBlurRegion
            item: surface.contentItem
        }
        Region { id: emptyInputRegion }

        Loader {
            anchors.fill: parent
            active: root.backgroundMode === "wallpaper"
            sourceComponent: WallpaperBackdrop {
                source: wallpaperSource.source
                blur: root.effectiveBackgroundBlur
                // The screen's ratio, as the cached copy above uses: the window's can
                // start at 1 and change once the compositor sends its scale.
                pixelRatio: surface.modelData.devicePixelRatio
                color: Qt.rgba(Commons.Color.background.r, Commons.Color.background.g, Commons.Color.background.b, 1)
            }
        }

        Rectangle {
            anchors.fill: parent
            color: "black"
            opacity: root.effectiveBackgroundDim / 100
        }

        // Keyboard loss is only a hint: schedulePendingActivation waits
        // until the surfaces have unmounted before dispatching focus.
        Item {
            Window.onActiveChanged: {
                if (surface.modelData === root.effectiveOverviewScreen
                        && !Window.active && (root.pendingActivation || root.pendingWorkspace || root.pendingFocusAddress))
                    root.schedulePendingActivation();
            }
        }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onClicked: {
                // A click beside Quick Look closes the preview, on the display
                // showing it; anywhere else it dismisses the overview.
                var preview = root.previewToplevel || root.previewExitToplevel;
                var previewHere = root.multiMonitorMode === "all-monitors"
                    ? root.toplevelsForScreen(String(surface.modelData.name || "")).indexOf(preview) !== -1
                    : surface.modelData === root.effectiveOverviewScreen;
                if (preview && previewHere)
                    root.clearPreview();
                else
                    root.dismiss();
            }
            onWheel: function (wheel) { wheel.accepted = true; }
        }

        HoverHandler {
            id: overviewPointer
            onHoveredChanged: {
                if (hovered)
                    root.scheduleHotCornerRearm();
            }
        }

        Repeater {
            id: openCornerTargets
            model: surface.openCorners

            HotCornerTarget {
                required property var modelData
                width: root.hotCornerReach
                height: root.hotCornerReach
                x: onLeft ? 0 : surface.width - width
                y: onTop ? 0 : surface.height - height
                z: 100
                enabled: root.surfaceMounted
                onTop: HotCorners.onTop(modelData.position)
                onLeft: HotCorners.onLeft(modelData.position)
                onEntered: root.triggerHotCorner(String(surface.modelData.name || ""), modelData.position)
                onExited: root.scheduleHotCornerRearm()
            }
        }
    }

    Variants {
        id: backdropInstances
        model: root.backdropScreens
        OverviewSurface {
            Item {
                anchors.fill: parent
                focus: true
                Keys.forwardTo: root.opened ? root.overviewKeyboardTargets : []
            }
        }
    }

    Variants {
        id: surfaceInstances
        model: root.surfaceScreens

        OverviewSurface {
            id: overviewWindow
            // Kept mapped but invisible and click-through while closed, so
            // opening is a state change, not a new window.
            visible: true
            readonly property string screenName: String(modelData.name || "")
            readonly property var monitor: root.monitorForScreen(overviewWindow.screenName)
            // Window positions are in the desktop's logical coordinates.
            readonly property real monitorX: overviewWindow.monitor ? Number(overviewWindow.monitor.x) : 0
            readonly property real monitorY: overviewWindow.monitor ? Number(overviewWindow.monitor.y) : 0
            readonly property bool acceptsKeyboard: {
                var wanted = root.effectiveOverviewScreenName;
                if (wanted)
                    return String(modelData.name || "") === wanted;
                return true;
            }
            property alias keyboardItem: keyCatcher
            readonly property alias windowLayout: overviewArea.windowLayout
            // Forwarded events don't bubble through the target's parents.
            // Settings controls (including popups) handle keys before page shortcuts.
            readonly property var keyboardTargets: {
                var focused = keyCatcher.Window.window ? keyCatcher.Window.window.activeFocusItem : null;
                if (root.settingsOpen && focused && focused !== keyCatcher)
                    return [focused, keyCatcher];
                return focused && focused !== keyCatcher ? [keyCatcher, focused] : [keyCatcher];
            }
            readonly property var screenToplevels: {
                var revision = root.modelRevision;
                return root.toplevelsForScreen(String(modelData.name || ""));
            }
            // The grid's cards in desktop coordinates, alongside screenToplevels,
            // so arrow keys can cross from one display's grid to the next.
            function navigationRects() {
                var monitor = root.monitorForScreen(overviewWindow.screenName);
                var origin = overviewArea.mapToItem(keyCatcher, 0, 0);
                var offsetX = (monitor ? monitor.x : 0) + origin.x;
                var offsetY = (monitor ? monitor.y : 0) + origin.y;
                // One entry per listed window, so concatenated grids stay paired
                // with their windows even when a crowded grid has no layout.
                var layout = overviewArea.windowLayout;
                return overviewWindow.screenToplevels.map(function (top, index) {
                    var rect = layout[index];
                    return rect ? Qt.rect(offsetX + rect.x, offsetY + rect.y, rect.width, rect.height) : null;
                });
            }
            // A Repeater over a JS array rebuilds every delegate when the array
            // is reassigned, and with it every screencopy capture and layer
            // texture. Cards are therefore created from every window on this
            // screen and only hidden by the filter, and the list is reassigned
            // solely when its membership changes.
            readonly property var cardToplevelsSource: {
                var revision = root.modelRevision;
                if (!root.surfaceMounted)
                    return [];
                return root.toplevelsOnScreen(String(modelData.name || ""));
            }
            property var cardToplevels: []

            function syncCardToplevels() {
                if (!root.toplevelListsEqual(overviewWindow.cardToplevels, overviewWindow.cardToplevelsSource))
                    overviewWindow.cardToplevels = overviewWindow.cardToplevelsSource;
            }

            onCardToplevelsSourceChanged: overviewWindow.syncCardToplevels()
            Component.onCompleted: overviewWindow.syncCardToplevels()
            // A window's card capture, which its workspace thumbnail draws
            // instead of capturing the window a second time.
            property int cardsRevision: 0
            function captureItemFor(top) {
                var revision = overviewWindow.cardsRevision;
                for (var index = 0; index < cardRepeater.count; index++) {
                    var card = cardRepeater.itemAt(index);
                    // A card outside the layout has no size to draw from.
                    if (card && card.modelData === top) // qmllint disable missing-property
                        return card.inLayout ? card.captureItem : null; // qmllint disable missing-property
                }
                return null;
            }
            readonly property string screenWorkspaceLabel: root.activeWorkspaceLabelForScreen(String(modelData.name || ""))
            readonly property string screenScopeLabel: root.workspaceScopeLabelForScreen(String(modelData.name || ""))

            function focusSettingsCategory() {
                var settings = settingsLayerLoader.item;
                if (settings)
                    settings.focusSettingsCategory(); // qmllint disable missing-property
            }

            // Keeps focus already on a visible settings control; otherwise the category.
            function focusSettings() {
                var settings = settingsLayerLoader.item;
                if (settings && !settings.holdsFocus()) // qmllint disable missing-property
                    settings.focusSettingsCategory(); // qmllint disable missing-property
            }

            function moveSettingsFocus(forward, wrap) {
                var settings = settingsLayerLoader.item;
                if (settings)
                    settings.moveSettingsFocus(forward, wrap); // qmllint disable missing-property
            }

            function focusFirstSettingsControl() {
                var settings = settingsLayerLoader.item;
                if (settings)
                    settings.focusFirstSettingsControl(); // qmllint disable missing-property
            }

            function moveFooterConfirmationFocus(forward, wrap) {
                var settings = settingsLayerLoader.item;
                if (settings)
                    settings.moveFooterConfirmationFocus(forward, wrap); // qmllint disable missing-property
            }

            onAcceptsKeyboardChanged: {
                if (acceptsKeyboard && root.opened)
                    Qt.callLater(root.focusKeyboardSurface);
                if (acceptsKeyboard && root.settingsOpen)
                    Qt.callLater(overviewWindow.focusSettingsCategory);
            }

            Item {
                anchors.fill: parent
                focus: !overviewWindow.acceptsKeyboard
                Keys.forwardTo: root.opened ? root.overviewKeyboardTargets : []
            }

            Item {
                id: keyCatcher
                anchors.fill: parent
                focus: overviewWindow.acceptsKeyboard
                enabled: root.opened
                scale: root.animationStyle === "zoom"
                    ? 0.82 + 0.18 * root.motionProgress
                    : (root.animationStyle === "slide"
                        ? 0.97 + 0.03 * root.motionProgress
                        : (root.animationStyle === "original"
                            ? 0.96 + 0.04 * root.motionProgress
                            : 1))
                transformOrigin: Item.Center
                transform: Translate {
                    x: overviewWindow.width * root.slideOffsetFraction * root.slideVector.x
                    y: overviewWindow.height * root.slideOffsetFraction * root.slideVector.y
                }
                Keys.priority: Keys.BeforeItem
                Keys.onPressed: function (event) {
                    if (root.settingsOpen
                            && !root.footerHideConfirmationOpen
                            && event.key >= Qt.Key_1
                            && event.key <= Qt.Key_7) {
                        root.settingsCategoryIndex = event.key - Qt.Key_1;
                        Qt.callLater(overviewWindow.focusSettingsCategory);
                        event.accepted = true;
                        return;
                    }
                    if (root.handleSettingsNavigation(event))
                        return;
                    root.handleKey(event);
                }

                // gregoire.overview: omacast's apps and commands for the typed
                // filter, under the search field. Tab moves between it and
                // the window grid; Enter opens; Shift+Enter starts a new window.
                Ui.BorderSurface {
                    id: appPanel
                    z: 150
                    visible: root.appPanelVisible && overviewWindow.acceptsKeyboard
                    x: contentColumn.x + searchBar.x
                    y: contentColumn.y + searchBar.y + searchBar.height + Style.spacing.sm
                    width: searchBar.width
                    height: appPanelColumn.implicitHeight + Style.spacing.md * 2
                    radius: Style.cornerRadius
                    color: Commons.Color.menu.background
                    borderSpec: Border.surfaceSpec("menu", "border",
                        root.appPanelActive ? Commons.Color.accent : Commons.Color.foreground, Style.normalBorderWidth)

                    ColumnLayout {
                        id: appPanelColumn
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: Style.spacing.md
                        spacing: Style.space(2)

                        // Section title and key hints styled like omacast's
                        // ("Results": caption, demi-bold, half opacity; keycaps
                        // like its KeyHint).
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Style.space(30)
                            Layout.leftMargin: Style.space(12)
                            Layout.rightMargin: Style.space(12)
                            spacing: Style.space(10)
                            Text {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignBottom
                                Layout.bottomMargin: Style.space(6)
                                text: "Results"
                                textFormat: Text.PlainText
                                color: Commons.Color.menu.text
                                opacity: 0.5
                                font.family: Style.font.menuFamily
                                font.pixelSize: Style.font.caption
                                font.weight: Font.DemiBold
                            }
                            Repeater {
                                model: root.appPanelActive
                                    ? [["↵", "Open"], ["⇧ ↵", "New window"], ["Tab", "Windows"]]
                                    : [["Tab", "Results"], ["↵", "Open window"]]
                                delegate: Row {
                                    required property var modelData
                                    Layout.alignment: Qt.AlignBottom
                                    Layout.bottomMargin: Style.space(4)
                                    spacing: Style.space(6)
                                    Row {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: Math.max(2, Style.space(3))
                                        Repeater {
                                            model: String(modelData[0]).split(" ")
                                            delegate: Rectangle {
                                                required property string modelData
                                                height: keyLabel.implicitHeight + Style.space(4)
                                                width: Math.max(height, keyLabel.implicitWidth + Style.space(10))
                                                radius: Style.space(4)
                                                color: Qt.rgba(Commons.Color.menu.text.r, Commons.Color.menu.text.g, Commons.Color.menu.text.b, 0.1)
                                                Text {
                                                    id: keyLabel
                                                    anchors.centerIn: parent
                                                    textFormat: Text.PlainText
                                                    text: parent.modelData
                                                    color: Commons.Color.menu.text
                                                    opacity: 0.75
                                                    font.family: Style.font.menuFamily
                                                    font.pixelSize: Style.font.caption
                                                }
                                            }
                                        }
                                    }
                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        textFormat: Text.PlainText
                                        text: modelData[1]
                                        color: Commons.Color.menu.text
                                        opacity: 0.6
                                        font.family: Style.font.menuFamily
                                        font.pixelSize: Style.font.bodySmall
                                    }
                                }
                            }
                        }

                        Repeater {
                            model: root.appResults

                            // Mirrors omacast's ui/ResultRow.qml: 42 px rows, a 22 px
                            // icon box 12 px in, the glyph or app icon, title,
                            // dimmed subtitle on its baseline, type label right.
                            delegate: Rectangle {
                                id: appRow
                                required property var modelData
                                required property int index
                                readonly property bool current: root.appPanelActive && index === root.appIndex
                                readonly property string glyph: String(modelData.glyph || "")
                                readonly property string glyphFont: String(modelData.glyphFont || "")
                                readonly property string iconName: String(modelData.iconName || "")
                                Layout.fillWidth: true
                                Layout.preferredHeight: Style.space(42)
                                radius: Style.cornerRadius
                                color: appRow.current
                                    ? Commons.Color.menu.selectedBackground
                                    : (appRowMouse.containsMouse
                                        ? Qt.rgba(Commons.Color.menu.text.r, Commons.Color.menu.text.g, Commons.Color.menu.text.b, 0.06)
                                        : "transparent")

                                Item {
                                    id: appIconBox
                                    width: Style.space(22)
                                    height: Style.space(22)
                                    anchors.left: parent.left
                                    anchors.leftMargin: Style.space(12)
                                    anchors.verticalCenter: parent.verticalCenter

                                    Image {
                                        readonly property bool wanted: appRow.glyph.length === 0
                                        anchors.fill: parent
                                        visible: wanted
                                        fillMode: Image.PreserveAspectFit
                                        asynchronous: true
                                        retainWhileLoading: true
                                        sourceSize.width: width * Screen.devicePixelRatio
                                        sourceSize.height: height * Screen.devicePixelRatio
                                        source: wanted ? root.appIconSource(appRow.iconName) : ""
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        visible: appRow.glyph.length > 0
                                        textFormat: Text.PlainText
                                        text: appRow.glyph
                                        color: appRow.current ? Commons.Color.menu.selectedText : Commons.Color.menu.text
                                        font.family: appRow.glyphFont || Style.font.menuFamily
                                        font.pixelSize: appRow.glyphFont === "omarchy" ? Style.space(14) : Style.space(17)
                                    }
                                }

                                Text {
                                    id: appTypeLabel
                                    anchors.right: parent.right
                                    anchors.rightMargin: Style.space(12)
                                    anchors.verticalCenter: parent.verticalCenter
                                    textFormat: Text.PlainText
                                    text: appRow.modelData.typeLabel
                                    color: Commons.Color.menu.text
                                    opacity: 0.45
                                    font.family: Style.font.menuFamily
                                    font.pixelSize: Style.font.bodySmall
                                }

                                Row {
                                    anchors.left: appIconBox.right
                                    anchors.leftMargin: Style.space(10)
                                    anchors.right: appTypeLabel.left
                                    anchors.rightMargin: Style.space(10)
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: Style.space(8)
                                    clip: true

                                    Text {
                                        id: appTitle
                                        textFormat: Text.PlainText
                                        text: appRow.modelData.title
                                        color: appRow.current ? Commons.Color.menu.selectedText : Commons.Color.menu.text
                                        font.family: Style.font.menuFamily
                                        font.pixelSize: Style.font.title
                                        elide: Text.ElideRight
                                        width: Math.min(implicitWidth, parent.width)
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        text: appRow.modelData.subtitle
                                        visible: text.length > 0
                                        color: Commons.Color.menu.text
                                        opacity: 0.5
                                        font.family: Style.font.menuFamily
                                        font.pixelSize: Style.font.body
                                        anchors.baseline: appTitle.baseline
                                        elide: Text.ElideRight
                                        width: Math.max(0, Math.min(implicitWidth, parent.width - appTitle.width - parent.spacing))
                                    }
                                }

                                MouseArea {
                                    id: appRowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    acceptedButtons: Qt.LeftButton
                                    onClicked: function (mouse) {
                                        root.appIndex = appRow.index;
                                        root.launchAppResult(appRow.modelData, Boolean(mouse.modifiers & Qt.ShiftModifier));
                                    }
                                }
                            }
                        }
                    }
                }

                ColumnLayout {
                    id: contentColumn
                    anchors.fill: parent
                    anchors.margins: Style.spacing.sm
                    spacing: Style.spacing.md

                    Ui.BorderSurface {
                        id: searchBar
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: Math.min(Style.space(760), overviewWindow.width - Style.space(48))
                        Layout.preferredHeight: Style.space(48)
                        radius: Style.cornerRadius
                        color: Commons.Color.menu.background
                        borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.foreground, Style.normalBorderWidth)

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Style.spacing.xl
                            anchors.rightMargin: Style.spacing.xl
                            spacing: Style.spacing.md
                            Text {
                                text: "⌕"
                                textFormat: Text.PlainText
                                color: Commons.Color.menu.text
                                font.family: Style.font.menuFamily
                                font.pixelSize: Style.font.heading
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.filterText || (root.overviewMode === "app-windows"
                                    ? root.appNameFor(root.originToplevel) + " windows · type to filter…"
                                    : "Search apps and commands…")
                                textFormat: Text.PlainText
                                color: Commons.Color.menu.text
                                opacity: root.filterText ? 1 : 0.6
                                font.family: Style.font.menuFamily
                                font.pixelSize: Style.font.heading
                                elide: Text.ElideRight
                            }
                            Text {
                                text: overviewWindow.screenToplevels.length + " windows"
                                textFormat: Text.PlainText
                                color: Commons.Color.menu.text
                                opacity: 0.55
                                font.family: Style.font.menuFamily
                                font.pixelSize: Style.font.bodySmall
                            }

                            ThemeDivider {
                                vertical: true
                                Layout.preferredWidth: implicitWidth
                                Layout.preferredHeight: Style.space(24)
                            }

                            Text {
                                Layout.maximumWidth: Style.space(176)
                                text: searchBar.width < Style.space(640)
                                    ? (root.workspaceScope === "all" ? "All" : "WS " + overviewWindow.screenWorkspaceLabel)
                                    : overviewWindow.screenScopeLabel
                                textFormat: Text.PlainText
                                color: Commons.Color.accent
                                font.family: Style.font.menuFamily
                                font.pixelSize: Style.font.bodySmall
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            ThemedControl {
                                Layout.preferredWidth: Style.space(34)
                                Layout.preferredHeight: Style.space(24)
                                radius: Math.max(0, Style.cornerRadius - Style.spacing.sm)
                                color: "transparent"

                                Text {
                                    anchors.centerIn: parent
                                    text: "Tab"
                                    textFormat: Text.PlainText
                                    color: Commons.Color.menu.text
                                    font.family: Style.font.menuFamily
                                    font.pixelSize: Style.font.caption
                                }
                            }
                        }
                    }

                    Loader {
                        id: workspaceStripLoader
                        Layout.fillWidth: true
                        Layout.leftMargin: Style.space(64)
                        Layout.rightMargin: Style.space(64)
                        Layout.preferredHeight: item ? item.implicitHeight : 0 // qmllint disable missing-property
                        active: root.workspaceStrip
                        visible: active

                        sourceComponent: WorkspaceStrip {
                            controller: root
                            screenName: overviewWindow.screenName
                            screenWidth: overviewWindow.width
                            screenHeight: overviewWindow.height
                            screenX: overviewWindow.monitorX
                            screenY: overviewWindow.monitorY
                            wallpaper: wallpaperSource.source
                            captureItemFor: overviewWindow.captureItemFor
                        }
                    }

                    Item {
                        id: overviewArea
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        readonly property var windowLayout: {
                            var revision = root.modelRevision;
                            var ratios = overviewWindow.screenToplevels.map(function (top) { return root.aspectRatioFor(top); });
                            // The gap leaves room for a hovered card's lift and outline;
                            // more only shrinks the cards on a short display.
                            return GridLayout.computeLayout(ratios, width, height, Style.space(32), Style.spacing.sm, root.windowFooterHeight);
                        }

                        Item {
                            id: cardLayer
                            anchors.fill: parent
                            // The original style grows the whole arrangement out of the
                            // top-left corner. A single transform does that without
                            // resizing any card, so no layout, text elision, or layer
                            // texture is redone per frame.
                            scale: root.animationStyle === "original" && root.motionTarget > 0
                                ? root.motionProgress
                                : 1
                            transformOrigin: Item.TopLeft

                            Repeater {
                                id: cardRepeater
                                model: overviewWindow.cardToplevels
                                onItemAdded: overviewWindow.cardsRevision++
                                onItemRemoved: overviewWindow.cardsRevision++

                                delegate: WindowCard {
                                    controller: root
                                    screenToplevels: overviewWindow.screenToplevels
                                    acceptsKeyboard: overviewWindow.acceptsKeyboard || root.multiMonitorMode === "all-monitors"
                                    workspaceStrip: workspaceStripLoader.item
                                    windowLayout: overviewArea.windowLayout
                                    layoutAreaWidth: overviewArea.width
                                    layoutAreaHeight: overviewArea.height
                                }
                                }
                        }

                        Text {
                            anchors.centerIn: parent
                            visible: overviewWindow.screenToplevels.length === 0
                            text: (root.workspaceScope === "current"
                                    ? "No windows on Workspace " + overviewWindow.screenWorkspaceLabel
                                    : "No open windows")
                            textFormat: Text.PlainText
                            color: Commons.Color.menu.text
                            opacity: 0.7
                            font.family: Style.font.menuFamily
                            font.pixelSize: Style.font.display
                            layer.enabled: true
                            layer.effect: BackdropShadow {}
                        }
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        spacing: Style.spacing.xl
                        visible: root.showFooter && overviewWindow.acceptsKeyboard
                        // The hints sit on the backdrop, like the floating card footers.
                        layer.enabled: true
                        layer.effect: BackdropShadow {}

                        Text {
                            text: "← ↑ ↓ → navigate   Space preview   " + (root.appPanelVisible ? "Tab apps   " : "Tab scope   ")
                                + (root.workspaceStrip ? "Alt+1–0 workspace   " : "")
                                + "Shift+Q close   Enter open   Esc close"
                            textFormat: Text.PlainText
                            color: Commons.Color.menu.text
                            opacity: 0.55
                            font.family: Style.font.menuFamily
                            font.pixelSize: Style.font.bodySmall
                        }

                        Text {
                            id: settingsControl
                            property bool hovered: false
                            text: "Settings"
                            textFormat: Text.PlainText
                            color: settingsControl.hovered ? Style.hoverStateColor(Commons.Color.menu.text, Commons.Color.accent) : Commons.Color.menu.text
                            font.family: Style.font.menuFamily
                            font.pixelSize: Style.font.bodySmall
                            font.bold: true

                            MouseArea {
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: settingsControl.hovered = true
                                onExited: settingsControl.hovered = false
                                onClicked: root.openSettings()
                            }
                        }
                    }
                }

                Loader {
                    id: settingsLayerLoader
                    anchors.fill: parent
                    active: root.settingsOpen && overviewWindow.acceptsKeyboard
                    z: 200
                    onLoaded: {
                        if (overviewWindow.acceptsKeyboard)
                            Qt.callLater(overviewWindow.focusSettingsCategory);
                    }

                    sourceComponent: Component {
                        SettingsView {
                            controller: root
                            hostWindow: overviewWindow
                        }
                    }
                }
            }
        }
    }
}
