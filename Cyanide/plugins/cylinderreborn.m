//
//  cylinderreborn.m
//  Cyanide
//
//  Port of SileoJailed's L1ghtLiveTweaks Cylinder Reborn engine (L1ght
//  original, GPL-3.0/L1ght license) onto Cyanide's remote_objc layer. The
//  engine code is unchanged from the original; only the session wrapper moved
//  to Cyanide's own SpringBoard session + live loop.
//

#import "cylinderreborn.h"
#import "cy_plugin_util.h"
#import "../LogTextView.h"
#import "../tweaks/sb_walk.h"

static int gCylStyle = 0;
static uint64_t gCylScrollView;
static uint64_t gCylPages[32];
static uint64_t gCylLayers[32];
static int gCylPageCount;
static double gCylPageWidth;
static int gCylPid;
static int gCylTicks;
static double gCylLastOffsetX;
static bool gCylHaveOffset;
static bool gCylStateActive;

static void cyl_identity(CYTransform3D64 *t)
{
    memset(t, 0, sizeof(*t));
    t->m[0] = t->m[5] = t->m[10] = t->m[15] = 1.0;
}

static void cyl_apply_transform(uint64_t layer, const CYTransform3D64 *t, double opacity)
{
    if (!r_is_objc_ptr(layer)) return;
    r_msg2_main_raw(layer, "setTransform:", t, sizeof(*t), NULL, 0, NULL, 0, NULL, 0);
    float op = (float)opacity;
    r_msg2_main_raw(layer, "setOpacity:", &op, sizeof(op), NULL, 0, NULL, 0, NULL, 0);
}

static void cyl_restore_layers_in_session(void)
{
    CYTransform3D64 ident;
    cyl_identity(&ident);
    for (int i = 0; i < gCylPageCount && i < 32; i++) {
        cyl_apply_transform(gCylLayers[i], &ident, 1.0);
    }
}

static void cyl_clear_cache(void)
{
    gCylScrollView = 0;
    gCylPageCount = 0;
    gCylPageWidth = 0;
    gCylPid = 0;
    gCylTicks = 0;
    gCylLastOffsetX = 0;
    gCylHaveOffset = false;
    memset(gCylPages, 0, sizeof(gCylPages));
    memset(gCylLayers, 0, sizeof(gCylLayers));
    gCylStateActive = false;
}

bool cylinderreborn_has_state(void)
{
    return gCylStateActive && gCylPageCount > 0 && r_is_objc_ptr(gCylScrollView);
}

void cylinderreborn_forget_remote_state(void)
{
    cyl_clear_cache();
}

static bool cyl_resolve_in_session(void)
{
    cyl_clear_cache();
    uint64_t ctrl = cyp_icon_controller();
    if (!r_is_objc_ptr(ctrl)) return false;
    uint64_t mgr = cyp_icon_manager(ctrl);
    uint64_t rootFC = cyp_root_folder_controller(ctrl, mgr);
    if (!r_is_objc_ptr(rootFC)) return false;
    uint64_t rootView = cyp_safe_msg_main(rootFC, "rootFolderView", 0, 0, 0, 0);
    if (!r_is_objc_ptr(rootView)) rootView = cyp_safe_msg_main(rootFC, "folderView", 0, 0, 0, 0);
    if (!r_is_objc_ptr(rootView)) rootView = cyp_safe_msg_main(rootFC, "view", 0, 0, 0, 0);
    if (!r_is_objc_ptr(rootView)) return false;

    uint64_t clsListView = r_class("SBIconListView");
    uint64_t dockLV = cyp_dock_list_view(ctrl, mgr, rootFC);
    uint64_t rawPages[40] = {0};
    int rawCount = 0;
    uint64_t lists = r_msg2_main_retained(rootView, "iconListViews");
    if (r_is_objc_ptr(lists)) {
        rawCount = r_array_items_of_class(lists, clsListView, rawPages, 40);
        r_release(lists);
    }
    if (rawCount <= 0) rawCount = sb_collect_views_main(rootView, clsListView, rawPages, 40);
    if (rawCount <= 0) rawCount = sb_collect_views_in_windows_main(clsListView, rawPages, 40);
    int n = 0;
    for (int i = 0; i < rawCount && n < 32; i++) {
        uint64_t page = rawPages[i];
        if (!r_is_objc_ptr(page)) continue;
        if (r_is_objc_ptr(dockLV) && page == dockLV) continue;
        uint64_t layer = r_msg2_main(page, "layer", 0, 0, 0, 0);
        if (!r_is_objc_ptr(layer)) continue;
        gCylPages[n] = page;
        gCylLayers[n] = layer;
        n++;
    }
    if (n <= 0) return false;

    uint64_t scroll = 0;
    const char *scrollSels[] = { "scrollView", "_scrollView", "iconScrollView", "contentScrollView", NULL };
    for (int s = 0; scrollSels[s] && !r_is_objc_ptr(scroll); s++) {
        scroll = cyp_safe_msg_main(rootView, scrollSels[s], 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(scroll)) {
        uint64_t clsScroll = r_class("UIScrollView");
        uint64_t scrolls[8] = {0};
        int sc = sb_collect_views_main(rootView, clsScroll, scrolls, 8);
        if (sc <= 0) sc = sb_collect_views_in_windows_main(clsScroll, scrolls, 8);
        for (int i = 0; i < sc; i++) {
            CYRect64 b = {0};
            if (!r_is_objc_ptr(scrolls[i])) continue;
            if (!cyp_read_rect_main(scrolls[i], "bounds", &b)) continue;
            if (b.w >= 120.0 && b.h >= 120.0) {
                scroll = scrolls[i];
                break;
            }
        }
    }
    if (!r_is_objc_ptr(scroll)) return false;

    CYRect64 pb = {0};
    double width = 0;
    if (cyp_read_rect_main(gCylPages[0], "bounds", &pb)) width = pb.w;
    if (!(width > 0)) {
        CYRect64 sb = {0};
        if (cyp_read_rect_main(scroll, "bounds", &sb)) width = sb.w;
    }
    if (!(width > 0)) return false;

    gCylScrollView = scroll;
    gCylPageCount = n;
    gCylPageWidth = width;
    gCylPid = remote_call_current_pid();
    gCylStateActive = true;
    printf("[CYLINDER] pages=%d width=%.1f scroll=0x%llx\n", n, width,
           (unsigned long long)scroll);
    return true;
}

bool cylinderreborn_tick_in_session(void)
{
    if (!gCylStateActive) return true;
    int style = gCylStyle;
    int pid = remote_call_current_pid();
    if (pid != gCylPid || gCylPageCount <= 0 || !r_is_objc_ptr(gCylScrollView)) {
        if (!cyl_resolve_in_session()) return true;
    }
    gCylTicks++;
    if (gCylTicks > 1 && (gCylTicks % 240) == 0) {
        // Periodically drop cached views so SpringBoard layout changes
        // (rotation, respring, icon move) are picked up. Restore first.
        cyl_restore_layers_in_session();
        if (!cyl_resolve_in_session()) return true;
    }

    CYPoint64 offset = {0, 0};
    if (!r_msg2_main_struct_ret(gCylScrollView, "contentOffset", &offset, sizeof(offset),
                                NULL, 0, NULL, 0, NULL, 0, NULL, 0)) {
        cyl_clear_cache();
        return false;
    }
    if (gCylHaveOffset && fabs(offset.x - gCylLastOffsetX) < 0.01) return true;
    gCylHaveOffset = true;
    gCylLastOffsetX = offset.x;

    const double width = gCylPageWidth;
    for (int i = 0; i < gCylPageCount && i < 32; i++) {
        double p = (offset.x - (double)i * width) / width;
        if (p > 1.5) p = 1.5;
        if (p < -1.5) p = -1.5;
        double ap = fabs(p);
        CYTransform3D64 t;
        cyl_identity(&t);
        double opacity = 1.0;

        if (style == 0) { // Cube
            if (ap > 1.02) {
                opacity = 0.0;
            } else {
                double angle = p * (M_PI_2);
                double c = cos(angle), s = sin(angle);
                t.m[0] = c;
                t.m[2] = -s;
                t.m[8] = s;
                t.m[10] = c;
                t.m[11] = -1.0 / 900.0;
                t.m[12] = p * width * 0.5;
            }
        } else if (style == 1) { // Page Turn
            if (ap > 1.08) {
                opacity = 0.0;
            } else {
                double angle = p * 1.30;
                double c = cos(angle), s = sin(angle);
                t.m[0] = c;
                t.m[2] = -s;
                t.m[8] = s;
                t.m[10] = c;
                t.m[11] = -1.0 / 1100.0;
                t.m[12] = p * width * 0.28;
                opacity = 1.0 - 0.30 * ap;
            }
        } else if (style == 2) { // Fade
            if (ap > 1.05) {
                opacity = 0.0;
            } else {
                double scale = 1.0 - 0.06 * ap;
                t.m[0] = scale;
                t.m[5] = scale;
                t.m[12] = p * width * 0.05;
                opacity = 1.0 - 0.85 * ap;
            }
        } else if (style == 3) { // Zoom
            if (ap > 1.05) {
                opacity = 0.0;
            } else {
                double scale = 1.0 - 0.18 * ap;
                t.m[0] = scale;
                t.m[5] = scale;
                t.m[12] = p * width * 0.18;
                opacity = 1.0 - 0.55 * ap;
            }
        } else { // Wave
            if (ap > 1.08) {
                opacity = 0.0;
            } else {
                double a = p * 0.22;
                double c = cos(a), s = sin(a);
                double scaleY = 1.0 - 0.08 * ap;
                t.m[0] = c;
                t.m[1] = s;
                t.m[4] = -s;
                t.m[5] = c * scaleY;
                t.m[11] = -1.0 / 1000.0;
                t.m[12] = p * width * 0.10;
                opacity = 1.0 - 0.25 * ap;
            }
        }
        if (opacity < 0.0) opacity = 0.0;
        cyl_apply_transform(gCylLayers[i], &t, opacity);
    }
    return true;
}

bool cylinderreborn_apply_in_session(int style)
{
    if (style < 0 || style > 4) style = 0;
    // Restore whatever a previous style left on the pages.
    if (gCylStateActive) cyl_restore_layers_in_session();
    cyl_clear_cache();
    gCylStyle = style;
    gCylStateActive = true;
    bool ok = cyl_resolve_in_session();
    if (ok) ok = cylinderreborn_tick_in_session();
    if (!ok) {
        cyl_clear_cache();
        printf("[CYLINDER] apply failed (style=%d)\n", style);
        return false;
    }
    printf("[CYLINDER] active style=%d pages=%d\n", style, gCylPageCount);
    return true;
}

bool cylinderreborn_stop_in_session(void)
{
    bool had = gCylStateActive;
    if (gCylStateActive && gCylPageCount > 0) cyl_restore_layers_in_session();
    cyl_clear_cache();
    if (had) printf("[CYLINDER] stopped; page layers restored\n");
    return true;
}
