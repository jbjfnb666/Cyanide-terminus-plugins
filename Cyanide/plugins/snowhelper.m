//
//  snowhelper.m
//  Cyanide
//
//  Port of SnowHelper's Stella snowfall (github.com/jiuyi155/SnowHelper,
//  GPL-3.0) onto Cyanide's remote_objc layer. The original drives its own
//  TaskRop session and plants argument buffers in SpringBoard's heap; here
//  every object is created through r_msg2_main* with arguments passed by value
//  (doubles, floats, CGSize/CGPoint structs), so no heap buffer is planted and
//  the tweak runs inside Cyanide's standard SpringBoard session.
//

#import "snowhelper.h"
#import "cy_plugin_util.h"
#import "../LogTextView.h"
#import "../SettingsViewController.h"

// State keys (remote layer addresses are only valid for one SpringBoard pid
// and process generation; both are stored alongside the addresses).
static NSString * const kSnowPidKey   = @"SnowHelperPid";
static NSString * const kSnowGenKey   = @"SnowHelperGen";
static NSString * const kSnowHomeKey  = @"SnowHelperLayerAddr";
static NSString * const kSnowLockKey  = @"SnowHelperLockLayerAddr";
static NSString * const kSnowDockKey  = @"SnowHelperDockLayerAddr";

// The original Stella snowflake texture (20x20 RGBA PNG, 628 bytes).
static const char * const kSnowflakePNGBase64 =
    "iVBORw0KGgoAAAANSUhEUgAAABQAAAAUEAYAAADdGcFOAAAACXBIWXMAAATsAAAE7AGKbv1yAAAAIGNIUk0AAHol"
    "AACAgwAA+f8AAIDpAAB1MAAA6mAAADqYAAAXb5JfxUYAAAH6SURBVHja7JbPKwRhGMff1ZDCJgfWwRInJUlIKRzE2oOD"
    "HCQ5Okr+AidnOUuS5CAnB+HgIDlIDoqT7Casw6ZtV1rTvg7v51XPlLbZpfZgLp/mned95vs+v2YCWmuttSrZq0yV"
    "+FXyAp0i94fhCOzxPL+EJzDu9wUBnzVYBxfYnob98FWa63p4DoM8WIPJ30qxFbbNti7D8ifDygnDqjN4ynoUu0f2"
    "deJny+O3aIGLmLuGFQit2TOs/zBsuoZXrBOhauwrNvCTlZkovAapsUAK810idGAYGjRsJnKhe1KJfWLdMLZq+MwB"
    "crOGny3Yh3+q0XwRHJU15mwSOWqtecmwb8BwbNwwMsR6G3YICnIAZ136/W4y3xHslsXvzBFBIhF6MGxHWG+IfaRc"
    "UZuxY9iBnwh+o/I9aqPYOZiDWZlK9QIRrGyq7Tp2Ouvxkyu2BpljmpO6pDiTlDV2uywjZoXdMU4SMcP3WvzQxZp"
    "uV4eFzkHbJFNyXNiubOyQNdYwLCOW2Ce1OzQJEU7P0yStCGUaqEe/EYzLAetOE4lJXsg4yTzIGrOptBFLrXDPQVw"
    "E6pufhPn9kngHNU3gbMuudGZkbdlUWkEuTZarxA7B6u2vPnUpz6fuRQrUdLW+gERUreYTVqjAfD8L3Z7nlIA6ypf"
    "KvxL4/z9Y8gK/BgB4cbzmKIMijwAAAABJRU5ErkJggg==";

// SnowHelper's Stella parameter set (0.6 / 1.0 distances, 20 s lifetime).
static const double kSnowLifetime       = 20.0;
static const double kSnowLifetimeRange  = 5.0;
static const double kSnowEmissionRange  = 0.7853981633974483;
static const double kSnowSpin           = -0.5;
static const double kSnowSpinRange      = 1.0;
static const double kSnowScale          = 0.06;
static const double kSnowScaleRange     = 3.141592653589793;

static void snow_clear_layer_for_key(NSUserDefaults *d, NSString *key, NSInteger pid,
                                     unsigned long long gen)
{
    id stored = [d objectForKey:key];
    if (![stored isKindOfClass:NSNumber.class]) { [d removeObjectForKey:key]; return; }
    uint64_t layer = [(NSNumber *)stored unsignedLongLongValue];
    NSInteger savedPid = [d integerForKey:kSnowPidKey];
    id genObj = [d objectForKey:kSnowGenKey];
    unsigned long long savedGen = [genObj isKindOfClass:NSNumber.class]
        ? [(NSNumber *)genObj unsignedLongLongValue] : 0;
    if (layer && savedPid == pid &&
        (savedGen == 0 || gen == 0 || savedGen == gen)) {
        r_msg2_main(layer, "removeFromSuperlayer", 0, 0, 0, 0);
    }
    [d removeObjectForKey:key];
}

static void snow_clear_all_layers(NSUserDefaults *d)
{
    NSInteger pid = (NSInteger)remote_call_current_pid();
    unsigned long long gen = remote_call_current_process_generation();
    snow_clear_layer_for_key(d, kSnowHomeKey, pid, gen);
    snow_clear_layer_for_key(d, kSnowLockKey, pid, gen);
    snow_clear_layer_for_key(d, kSnowDockKey, pid, gen);
    [d removeObjectForKey:kSnowPidKey];
    [d removeObjectForKey:kSnowGenKey];
}

// Remove cached layer pointers without any remote call (SpringBoard is gone).
void snowhelper_forget_remote_state(void)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d removeObjectForKey:kSnowHomeKey];
    [d removeObjectForKey:kSnowLockKey];
    [d removeObjectForKey:kSnowDockKey];
    [d removeObjectForKey:kSnowPidKey];
    [d removeObjectForKey:kSnowGenKey];
}

bool snowhelper_has_state(void)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger savedPid = [d integerForKey:kSnowPidKey];
    id genObj = [d objectForKey:kSnowGenKey];
    unsigned long long savedGen = [genObj isKindOfClass:NSNumber.class]
        ? [(NSNumber *)genObj unsignedLongLongValue] : 0;
    if (!cyp_remote_identity_matches(savedPid, savedGen)) return false;
    id home = [d objectForKey:kSnowHomeKey];
    id lock = [d objectForKey:kSnowLockKey];
    id dock = [d objectForKey:kSnowDockKey];
    uint64_t homeAddr = [home isKindOfClass:NSNumber.class] ? [(NSNumber *)home unsignedLongLongValue] : 0;
    uint64_t lockAddr = [lock isKindOfClass:NSNumber.class] ? [(NSNumber *)lock unsignedLongLongValue] : 0;
    uint64_t dockAddr = [dock isKindOfClass:NSNumber.class] ? [(NSNumber *)dock unsignedLongLongValue] : 0;
    return homeAddr != 0 || lockAddr != 0 || dockAddr != 0;
}

// Build the five CAEmitterCell parameters shared by every emitter.
static bool snow_configure_cell(uint64_t cell, uint64_t cgImage, uint64_t cgColor,
                                double density, double speed, double wind)
{
    if (!r_is_objc_ptr(cell) || !r_is_objc_ptr(cgImage) || !r_is_objc_ptr(cgColor)) return false;

    double vel = -30.0 * (speed / 50.0);
    double velRange = vel * (2.0 / 3.0);
    double xAccel = wind * 1.5;

    r_msg2_main(cell, "setContents:", cgImage, 0, 0, 0);
    r_msg2_main(cell, "setColor:", cgColor, 0, 0, 0);
    // float properties
    cyp_send_float_main(cell, "setBirthRate:", (float)density);
    cyp_send_float_main(cell, "setLifetime:", (float)kSnowLifetime);
    cyp_send_float_main(cell, "setLifetimeRange:", (float)kSnowLifetimeRange);
    // CGFloat (double) properties
    cyp_send_double_main(cell, "setVelocity:", vel);
    cyp_send_double_main(cell, "setVelocityRange:", velRange);
    cyp_send_double_main(cell, "setEmissionRange:", kSnowEmissionRange);
    cyp_send_double_main(cell, "setEmissionLongitude:", 0.0);
    cyp_send_double_main(cell, "setSpin:", kSnowSpin);
    cyp_send_double_main(cell, "setSpinRange:", kSnowSpinRange);
    cyp_send_double_main(cell, "setScale:", kSnowScale);
    cyp_send_double_main(cell, "setScaleRange:", kSnowScaleRange);
    // float properties
    cyp_send_float_main(cell, "setAlphaRange:", 0.5f);
    cyp_send_float_main(cell, "setAlphaSpeed:", -0.05f);
    cyp_send_double_main(cell, "setXAcceleration:", xAccel);
    cyp_send_double_main(cell, "setYAcceleration:", 0.0);
    return true;
}

static uint64_t snow_make_emitter(uint64_t emClass, uint64_t emitterShape, uint64_t cellArray,
                                  double width, bool behind, uint64_t targetLayer,
                                  const char *name)
{
    if (!r_is_objc_ptr(emClass) || !r_is_objc_ptr(targetLayer)) return 0;
    uint64_t alloc = r_msg2_main(emClass, "alloc", 0, 0, 0, 0);
    uint64_t em = r_is_objc_ptr(alloc) ? r_msg2_main(alloc, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(em)) return 0;

    if (r_is_objc_ptr(emitterShape)) r_msg2_main(em, "setEmitterShape:", emitterShape, 0, 0, 0);
    double w = width * 0.9;
    double h = 0.0;
    r_msg2_main_raw(em, "setEmitterSize:", &w, sizeof(w), &h, sizeof(h), NULL, 0, NULL, 0);
    double px = width * 0.5;
    double py = 0.0;
    r_msg2_main_raw(em, "setEmitterPosition:", &px, sizeof(px), &py, sizeof(py), NULL, 0, NULL, 0);
    if (r_is_objc_ptr(cellArray)) r_msg2_main(em, "setEmitterCells:", cellArray, 0, 0, 0);
    if (name) {
        uint64_t ns = cyp_nsstring(name);
        if (r_is_objc_ptr(ns)) r_msg2_main(em, "setName:", ns, 0, 0, 0);
    }
    if (behind) {
        r_msg2_main(targetLayer, "insertSublayer:atIndex:", em, 0, 0, 0);
    } else {
        r_msg2_main(targetLayer, "addSublayer:", em, 0, 0, 0);
    }
    return em;
}

// Home Screen window layer through SBIconController -> iconManager ->
// rootFolderController -> rootFolderView -> window -> layer (with the
// UIApplication windows fallback the original uses).
static uint64_t snow_home_layer(uint64_t *winOut, uint64_t *mgrOut)
{
    if (mgrOut) *mgrOut = 0;
    if (winOut) *winOut = 0;

    uint64_t ctrl = cyp_icon_controller();
    uint64_t mgr = cyp_icon_manager(ctrl);
    uint64_t rfc = cyp_root_folder_controller(ctrl, mgr);
    uint64_t rfv = cyp_safe_msg_main(rfc, "rootFolderView", 0, 0, 0, 0);
    uint64_t win = cyp_safe_msg_main(rfv, "window", 0, 0, 0, 0);
    if (!r_is_objc_ptr(win)) {
        uint64_t appCls = r_class("UIApplication");
        uint64_t app = r_is_objc_ptr(appCls) ? r_msg2_main(appCls, "sharedApplication", 0, 0, 0, 0) : 0;
        uint64_t wins = r_is_objc_ptr(app) ? r_msg2_main(app, "windows", 0, 0, 0, 0) : 0;
        win = r_is_objc_ptr(wins) ? r_msg2_main(wins, "firstObject", 0, 0, 0, 0) : 0;
    }
    if (mgrOut) *mgrOut = mgr;
    if (winOut) *winOut = win;
    if (!r_is_objc_ptr(win)) return 0;
    return r_msg2_main(win, "layer", 0, 0, 0, 0);
}

// Lock Screen window layer: SBLockScreenManager sharedInstance ->
// lockScreenViewController / coverSheetViewController -> view -> window ->
// layer, as in the original.
static uint64_t snow_lock_layer(uint64_t homeLayer)
{
    uint64_t lockCls = r_class("SBLockScreenManager");
    if (!r_is_objc_ptr(lockCls)) return 0;
    uint64_t lsm = cyp_safe_msg_main(lockCls, "sharedInstance", 0, 0, 0, 0);
    uint64_t lsvc = cyp_safe_msg_main(lsm, "lockScreenViewController", 0, 0, 0, 0);
    if (!r_is_objc_ptr(lsvc)) lsvc = cyp_safe_msg_main(lsm, "coverSheetViewController", 0, 0, 0, 0);
    uint64_t lview = cyp_safe_msg_main(lsvc, "view", 0, 0, 0, 0);
    uint64_t lwin = cyp_safe_msg_main(lview, "window", 0, 0, 0, 0);
    uint64_t llayer = r_is_objc_ptr(lwin) ? r_msg2_main(lwin, "layer", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(llayer) || llayer == homeLayer) return 0;
    return llayer;
}

bool snowhelper_apply_in_session(int colorIdx, double density, double speed,
                                 double wind, bool behind, bool dockSnow)
{
    if (colorIdx < 0 || colorIdx > 3) colorIdx = 0;
    if (density < 1) density = 1;
    if (density > 80) density = 80;
    if (speed < 5) speed = 5;
    if (speed > 100) speed = 100;
    if (wind < -80) wind = -80;
    if (wind > 80) wind = 80;

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    // Hot update: drop the previous layers in this SpringBoard first.
    snow_clear_all_layers(d);

    uint64_t win = 0, mgr = 0;
    uint64_t homeLayer = snow_home_layer(&win, &mgr);
    if (!r_is_objc_ptr(homeLayer)) {
        printf("[SNOW] Home Screen layer not found; snowfall not installed\n");
        return false;
    }

    CYRect64 homeBounds = {0, 0, 402, 874};
    if (!cyp_read_rect_main(win, "bounds", &homeBounds)) homeBounds.w = 0;
    int64_t W = (int64_t)lround(homeBounds.w);
    if (W < 200 || W > 2000) W = 390;

    // Classes.
    uint64_t strCls  = r_class("NSString");
    uint64_t dataCls = r_class("NSData");
    uint64_t imgCls  = r_class("UIImage");
    uint64_t emCls   = r_class("CAEmitterLayer");
    uint64_t cellCls = r_class("CAEmitterCell");
    uint64_t colorCls = r_class("UIColor");
    uint64_t arrCls  = r_class("NSArray");
    if (!r_is_objc_ptr(strCls) || !r_is_objc_ptr(dataCls) || !r_is_objc_ptr(imgCls) ||
        !r_is_objc_ptr(emCls) || !r_is_objc_ptr(cellCls) || !r_is_objc_ptr(colorCls) ||
        !r_is_objc_ptr(arrCls)) {
        printf("[SNOW] required classes unavailable\n");
        return false;
    }

    // Snowflake image: base64 NSString -> NSData -> UIImage -> CGImage. This
    // keeps the texture inside the RemoteCall channel (no sandbox extension,
    // no file the SpringBoard process would have to be allowed to read).
    uint64_t b64 = cyp_nsstring(kSnowflakePNGBase64);
    if (!r_is_objc_ptr(b64)) { printf("[SNOW] base64 string allocation failed\n"); return false; }
    uint64_t dataAlloc = r_msg2_main(dataCls, "alloc", 0, 0, 0, 0);
    uint64_t data = r_is_objc_ptr(dataAlloc) ?
        r_msg2_main(dataAlloc, "initWithBase64EncodedString:options:", b64, 0, 0, 0) : 0;
    uint64_t img = r_is_objc_ptr(data) ? r_msg2_main(imgCls, "imageWithData:", data, 0, 0, 0) : 0;
    uint64_t cgImage = r_is_objc_ptr(img) ? r_msg2_main(img, "CGImage", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(cgImage)) {
        printf("[SNOW] snowflake texture could not be decoded (data=%d)\n", r_is_objc_ptr(data) ? 1 : 0);
        return false;
    }

    // CGColor preset (white / ice blue / cherry pink / gold).
    static const double kColors[4][4] = {
        {1.0, 1.0, 1.0, 1.0},
        {0.62, 0.85, 1.0, 1.0},
        {1.0, 0.72, 0.86, 1.0},
        {1.0, 0.84, 0.45, 1.0},
    };
    double cr = kColors[colorIdx][0], cg = kColors[colorIdx][1];
    double cb = kColors[colorIdx][2], ca = kColors[colorIdx][3];
    uint64_t uiColor = r_msg2_main_raw(colorCls, "colorWithRed:green:blue:alpha:",
                                       &cr, sizeof(cr), &cg, sizeof(cg),
                                       &cb, sizeof(cb), &ca, sizeof(ca));
    uint64_t cgColor = r_is_objc_ptr(uiColor) ? r_msg2_main(uiColor, "CGColor", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(cgColor)) {
        printf("[SNOW] CGColor creation failed\n");
        return false;
    }

    // Emitter cell.
    uint64_t cellAlloc = r_msg2_main(cellCls, "alloc", 0, 0, 0, 0);
    uint64_t cell = r_is_objc_ptr(cellAlloc) ? r_msg2_main(cellAlloc, "init", 0, 0, 0, 0) : 0;
    if (!snow_configure_cell(cell, cgImage, cgColor, density, speed, wind)) {
        printf("[SNOW] emitter cell setup failed\n");
        return false;
    }

    uint64_t shapeStr = cyp_nsstring("line");
    uint64_t cellArray = r_msg2_main(arrCls, "arrayWithObject:", cell, 0, 0, 0);
    if (!r_is_objc_ptr(shapeStr) || !r_is_objc_ptr(cellArray)) {
        printf("[SNOW] cell array / emitter shape unavailable\n");
        return false;
    }

    int64_t pid = (int64_t)remote_call_current_pid();
    unsigned long long gen = remote_call_current_process_generation();

    // Home Screen emitter.
    uint64_t home = snow_make_emitter(emCls, shapeStr, cellArray, (double)W, behind, homeLayer, "snowhelper");
    if (!r_is_objc_ptr(home)) {
        printf("[SNOW] Home Screen emitter could not be attached\n");
        return false;
    }
    [d setObject:@((unsigned long long)home) forKey:kSnowHomeKey];
    printf("[SNOW] Home Screen emitter=0x%llx W=%lld density=%.1f speed=%.1f wind=%.1f behind=%d color=%d\n",
           (unsigned long long)home, (long long)W, density, speed, wind, behind ? 1 : 0, colorIdx);

    // Lock Screen emitter.
    uint64_t llayer = snow_lock_layer(homeLayer);
    if (r_is_objc_ptr(llayer)) {
        CYRect64 lb = {0};
        double Wl = (double)W;
        if (cyp_read_rect_main(llayer, "bounds", &lb) && lb.w >= 200 && lb.w <= 2000) Wl = lb.w;
        uint64_t lockEm = snow_make_emitter(emCls, shapeStr, cellArray, Wl, false, llayer, "snowhelper");
        if (r_is_objc_ptr(lockEm)) {
            [d setObject:@((unsigned long long)lockEm) forKey:kSnowLockKey];
            printf("[SNOW] Lock Screen emitter=0x%llx W=%.0f\n", (unsigned long long)lockEm, Wl);
        }
    } else {
        printf("[SNOW] Lock Screen layer not available (Home Screen snow still active)\n");
    }

    // Dock emitter.
    if (dockSnow && r_is_objc_ptr(mgr)) {
        uint64_t dockView = cyp_safe_msg_main(mgr, "dockListView", 0, 0, 0, 0);
        uint64_t dockLayer = r_is_objc_ptr(dockView) ? r_msg2_main(dockView, "layer", 0, 0, 0, 0) : 0;
        CYRect64 db = {0};
        double Wd = 0;
        if (r_is_objc_ptr(dockLayer) && cyp_read_rect_main(dockView, "bounds", &db)) Wd = db.w;
        if (r_is_objc_ptr(dockLayer) && Wd > 40 && Wd < 2000) {
            uint64_t dockEm = snow_make_emitter(emCls, shapeStr, cellArray, Wd, false, dockLayer, "snowhelper");
            if (r_is_objc_ptr(dockEm)) {
                [d setObject:@((unsigned long long)dockEm) forKey:kSnowDockKey];
                printf("[SNOW] Dock emitter=0x%llx W=%.0f\n", (unsigned long long)dockEm, Wd);
            }
        } else {
            printf("[SNOW] Dock view not available (dock snow skipped)\n");
        }
    }

    [d setInteger:(NSInteger)pid forKey:kSnowPidKey];
    [d setObject:@(gen) forKey:kSnowGenKey];
    [d synchronize];
    return true;
}

bool snowhelper_stop_in_session(void)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    bool had = snowhelper_has_state();
    snow_clear_all_layers(d);
    [d synchronize];
    if (had) printf("[SNOW] snow layers removed\n");
    return true;
}
