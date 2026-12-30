//
//  dock3d.m
//  Cyanide
//
//  Port of SileoJailed's L1ghtLiveTweaks Dock 3D engine (L1ght original) onto
//  Cyanide's remote_objc layer.
//

#import "dock3d.h"
#import "cy_plugin_util.h"
#import "../LogTextView.h"

static double gDock3DIntensity = 0.65;
static uint64_t gDock3DLayer;
static int gDock3DPid;
static int gDock3DTicks;
static bool gDock3DStateActive;

static void dock3d_identity(CYTransform3D64 *t)
{
    memset(t, 0, sizeof(*t));
    t->m[0] = t->m[5] = t->m[10] = t->m[15] = 1.0;
}

bool dock3d_has_state(void)
{
    return gDock3DStateActive && r_is_objc_ptr(gDock3DLayer);
}

void dock3d_forget_remote_state(void)
{
    gDock3DLayer = 0;
    gDock3DPid = 0;
    gDock3DTicks = 0;
    gDock3DStateActive = false;
}

static bool dock3d_resolve_in_session(void)
{
    gDock3DLayer = 0;
    gDock3DPid = remote_call_current_pid();
    uint64_t ctrl = cyp_icon_controller();
    if (!r_is_objc_ptr(ctrl)) return false;
    uint64_t mgr = cyp_icon_manager(ctrl);
    uint64_t rootFC = cyp_root_folder_controller(ctrl, mgr);
    uint64_t dock = cyp_dock_list_view(ctrl, mgr, rootFC);
    if (!r_is_objc_ptr(dock)) return false;
    uint64_t layer = r_msg2_main(dock, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return false;
    gDock3DLayer = layer;
    return true;
}

bool dock3d_tick_in_session(void)
{
    if (!gDock3DStateActive) return true;
    int pid = remote_call_current_pid();
    if (pid != gDock3DPid || !r_is_objc_ptr(gDock3DLayer)) {
        if (!dock3d_resolve_in_session()) return true;
    }
    gDock3DTicks++;
    if (gDock3DTicks > 1 && (gDock3DTicks % 6) == 0) {
        // Re-resolve periodically; SpringBoard rebuilds the dock view on
        // layout changes and drops our transform with the old layer.
        gDock3DLayer = 0;
        if (!dock3d_resolve_in_session()) return true;
    }
    if (!r_is_objc_ptr(gDock3DLayer)) return true;
    double intensity = gDock3DIntensity;
    if (intensity < 0.2) intensity = 0.2;
    if (intensity > 1.0) intensity = 1.0;
    double angle = 0.32 * intensity; // ~18 degrees at 1.0
    double c = cos(angle);
    double s = sin(angle);
    double scale = 1.0 - 0.06 * intensity;
    CYTransform3D64 t;
    dock3d_identity(&t);
    t.m[0] = scale;
    t.m[5] = c * scale;
    t.m[6] = -s * scale;
    t.m[9] = s * scale;
    t.m[10] = c * scale;
    t.m[11] = -1.0 / 800.0;
    t.m[13] = -6.0 * intensity;
    r_msg2_main_raw(gDock3DLayer, "setTransform:", &t, sizeof(t), NULL, 0, NULL, 0, NULL, 0);
    return true;
}

bool dock3d_apply_in_session(double intensity)
{
    if (intensity < 0.2) intensity = 0.2;
    if (intensity > 1.0) intensity = 1.0;
    gDock3DIntensity = intensity;
    gDock3DStateActive = true;
    gDock3DTicks = 0;
    bool ok = dock3d_resolve_in_session();
    if (ok) ok = dock3d_tick_in_session() && r_is_objc_ptr(gDock3DLayer);
    if (!ok) {
        dock3d_forget_remote_state();
        printf("[DOCK3D] Dock layer not found; Dock 3D not applied\n");
        return false;
    }
    printf("[DOCK3D] active intensity=%.2f dockLayer=0x%llx\n",
           intensity, (unsigned long long)gDock3DLayer);
    return true;
}

bool dock3d_stop_in_session(void)
{
    bool had = gDock3DStateActive;
    if (gDock3DStateActive && r_is_objc_ptr(gDock3DLayer)) {
        CYTransform3D64 ident;
        dock3d_identity(&ident);
        float op = 1.0f;
        r_msg2_main_raw(gDock3DLayer, "setTransform:", &ident, sizeof(ident), NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main_raw(gDock3DLayer, "setOpacity:", &op, sizeof(op), NULL, 0, NULL, 0, NULL, 0);
    }
    dock3d_forget_remote_state();
    if (had) printf("[DOCK3D] stopped; Dock layer restored\n");
    return true;
}
