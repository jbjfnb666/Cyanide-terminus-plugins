//
//  mobilegoose.m
//  Cyanide
//
//  Port of SileoJailed's L1ghtLiveTweaks MobileGoose engine (L1ght original,
//  after pixelomer's MobileGoose) onto Cyanide's remote_objc layer.
//

#import "mobilegoose.h"
#import "cy_plugin_util.h"
#import "../LogTextView.h"

static bool gGooseStateActive;
static uint64_t gGooseWindow;
static uint64_t gGooseRootView;
static uint64_t gGooseLabel;
static uint64_t gGooseBubble;
static uint64_t gGooseHonks[4];
static int gGoosePid;
static double gGooseX, gGooseY, gGooseVX, gGooseVY;
static double gGooseW = 402.0, gGooseH = 874.0;
static int gGooseTicks;
static bool gGooseHonking;

static uint64_t goose_nsstring(const char *s)
{
    uint64_t buf = r_alloc_str(s ?: "");
    if (!buf) return 0;
    uint64_t cls = r_class("NSString");
    uint64_t alloc = r_is_objc_ptr(cls) ? r_msg2(cls, "alloc", 0, 0, 0, 0) : 0;
    uint64_t str = r_is_objc_ptr(alloc) ? r_msg2(alloc, "initWithUTF8String:", buf, 0, 0, 0) : 0;
    r_free(buf);
    return str;
}

static bool goose_set_center(uint64_t obj, double x, double y)
{
    if (!r_is_objc_ptr(obj)) return false;
    CYPoint64 p = { x, y };
    r_msg2_main_raw(obj, "setCenter:", &p, sizeof(p), NULL, 0, NULL, 0, NULL, 0);
    return true;
}

static void goose_clear_cache(void)
{
    gGooseWindow = 0;
    gGooseRootView = 0;
    gGooseLabel = 0;
    gGooseBubble = 0;
    gGoosePid = 0;
    gGooseTicks = 0;
    gGooseHonking = false;
    for (int i = 0; i < 4; i++) gGooseHonks[i] = 0;
    gGooseStateActive = false;
}

bool mobilegoose_has_state(void)
{
    return gGooseStateActive && r_is_objc_ptr(gGooseWindow);
}

void mobilegoose_forget_remote_state(void)
{
    goose_clear_cache();
}

static bool goose_resolve_in_session(void)
{
    goose_clear_cache();
    gGoosePid = remote_call_current_pid();
    if (gGoosePid <= 0) return false;

    CYRect64 bounds = { 0, 0, gGooseW, gGooseH };
    uint64_t keyWin = 0;
    uint64_t appCls = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(appCls) ? r_msg2_main(appCls, "sharedApplication", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(app)) keyWin = cyp_safe_msg_main(app, "keyWindow", 0, 0, 0, 0);
    if (r_is_objc_ptr(keyWin)) {
        CYRect64 b = {0};
        if (cyp_read_rect_main(keyWin, "bounds", &b) && b.w > 80 && b.h > 80) bounds = b;
    }
    uint64_t scene = r_main_window_scene();
    if (!r_is_objc_ptr(scene)) {
        uint64_t screenCls = r_class("UIScreen");
        uint64_t screen = r_is_objc_ptr(screenCls) ? r_msg2_main(screenCls, "mainScreen", 0, 0, 0, 0) : 0;
        CYRect64 b = {0};
        if (r_is_objc_ptr(screen) && cyp_read_rect_main(screen, "bounds", &b) && b.w > 80 && b.h > 80) {
            bounds = b;
        }
    }
    if (!r_is_objc_ptr(scene)) {
        printf("[GOOSE] SpringBoard window scene unavailable\n");
        return false;
    }
    gGooseW = bounds.w;
    gGooseH = bounds.h;

    uint64_t windowClass = r_class("UIWindow");
    if (!r_is_objc_ptr(windowClass)) return false;
    uint64_t winAlloc = r_msg2_main(windowClass, "alloc", 0, 0, 0, 0);
    uint64_t win = r_is_objc_ptr(winAlloc) ? r_msg2_main(winAlloc, "initWithWindowScene:", scene, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(win)) return false;
    cyp_send_rect_main(win, "setFrame:", bounds.x, bounds.y, bounds.w, bounds.h);
    uint64_t colorCls = r_class("UIColor");
    uint64_t clear = r_is_objc_ptr(colorCls) ? r_msg2_main(colorCls, "clearColor", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(clear)) r_msg2_main(win, "setBackgroundColor:", clear, 0, 0, 0);
    cyp_send_double_main(win, "setWindowLevel:", 100000.0);
    r_msg2_main(win, "setUserInteractionEnabled:", 0, 0, 0, 0);

    uint64_t vcCls = r_class("UIViewController");
    uint64_t vcAlloc = r_is_objc_ptr(vcCls) ? r_msg2_main(vcCls, "alloc", 0, 0, 0, 0) : 0;
    uint64_t vc = r_is_objc_ptr(vcAlloc) ? r_msg2_main(vcAlloc, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(vc)) return false;
    r_msg2_main(win, "setRootViewController:", vc, 0, 0, 0);
    uint64_t rootView = r_msg2_main(vc, "view", 0, 0, 0, 0);
    if (!r_is_objc_ptr(rootView)) return false;
    if (r_is_objc_ptr(clear)) r_msg2_main(rootView, "setBackgroundColor:", clear, 0, 0, 0);

    uint64_t labelClass = r_class("UILabel");
    if (!r_is_objc_ptr(labelClass)) return false;
    // Goose label: 76x76 frame, 54 pt emoji.
    CYRect64 gooseFrame = { 0, 0, 76, 76 };
    uint64_t gAlloc = r_msg2_main(labelClass, "alloc", 0, 0, 0, 0);
    uint64_t goose = r_is_objc_ptr(gAlloc) ? r_msg2_main_raw(gAlloc, "initWithFrame:", &gooseFrame, sizeof(gooseFrame),
                                                             NULL, 0, NULL, 0, NULL, 0) : 0;
    if (!r_is_objc_ptr(goose)) return false;
    uint64_t emoji = goose_nsstring("\xF0\x9F\xAA\xBF");
    if (emoji) r_msg2_main(goose, "setText:", emoji, 0, 0, 0);
    double gooseFontSize = 54.0;
    uint64_t fontCls = r_class("UIFont");
    uint64_t font = r_is_objc_ptr(fontCls) ?
        r_msg2_main_raw(fontCls, "systemFontOfSize:", &gooseFontSize, sizeof(gooseFontSize),
                        NULL, 0, NULL, 0, NULL, 0) : 0;
    if (r_is_objc_ptr(font)) r_msg2_main(goose, "setFont:", font, 0, 0, 0);
    if (r_is_objc_ptr(clear)) r_msg2_main(goose, "setBackgroundColor:", clear, 0, 0, 0);
    r_msg2_main(goose, "setTextAlignment:", 1, 0, 0, 0);
    r_msg2_main(goose, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(rootView, "addSubview:", goose, 0, 0, 0);

    // HONK bubble: 130x30, hidden until the honk phase.
    CYRect64 bubbleFrame = { 0, 0, 130, 30 };
    uint64_t bAlloc = r_msg2_main(labelClass, "alloc", 0, 0, 0, 0);
    uint64_t bubble = r_is_objc_ptr(bAlloc) ? r_msg2_main_raw(bAlloc, "initWithFrame:", &bubbleFrame, sizeof(bubbleFrame),
                                                              NULL, 0, NULL, 0, NULL, 0) : 0;
    if (r_is_objc_ptr(bubble)) {
        const char *honkTexts[4] = { "HONK!", "honk honk", "quack!", "goose!" };
        for (int i = 0; i < 4; i++) gGooseHonks[i] = goose_nsstring(honkTexts[i]);
        if (gGooseHonks[0]) r_msg2_main(bubble, "setText:", gGooseHonks[0], 0, 0, 0);
        double fs = 15.0;
        uint64_t bfont = r_is_objc_ptr(fontCls) ?
            r_msg2_main_raw(fontCls, "boldSystemFontOfSize:", &fs, sizeof(fs), NULL, 0, NULL, 0, NULL, 0) : 0;
        if (r_is_objc_ptr(bfont)) r_msg2_main(bubble, "setFont:", bfont, 0, 0, 0);
        uint64_t black = r_is_objc_ptr(colorCls) ? r_msg2_main(colorCls, "blackColor", 0, 0, 0, 0) : 0;
        uint64_t white = r_is_objc_ptr(colorCls) ? r_msg2_main(colorCls, "whiteColor", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(black)) r_msg2_main(bubble, "setTextColor:", black, 0, 0, 0);
        if (r_is_objc_ptr(white)) r_msg2_main(bubble, "setBackgroundColor:", white, 0, 0, 0);
        r_msg2_main(bubble, "setTextAlignment:", 1, 0, 0, 0);
        r_msg2_main(bubble, "setNumberOfLines:", 1, 0, 0, 0);
        r_msg2_main(bubble, "setUserInteractionEnabled:", 0, 0, 0, 0);
        r_msg2_main(bubble, "setHidden:", 1, 0, 0, 0);
        r_msg2_main(rootView, "addSubview:", bubble, 0, 0, 0);
    }

    gGooseWindow = win;
    gGooseRootView = rootView;
    gGooseLabel = goose;
    gGooseBubble = bubble;
    gGooseX = 40.0 + (double)(arc4random_uniform((uint32_t)fmax(1.0, gGooseW - 150.0)));
    gGooseY = 90.0 + (double)(arc4random_uniform((uint32_t)fmax(1.0, gGooseH - 240.0)));
    double angle = (double)(arc4random_uniform(360)) * M_PI / 180.0;
    gGooseVX = cos(angle) * 46.0;
    gGooseVY = sin(angle) * 46.0;
    gGooseTicks = 0;
    gGooseHonking = false;
    gGooseStateActive = true;
    goose_set_center(goose, gGooseX, gGooseY);
    if (r_is_objc_ptr(bubble)) goose_set_center(bubble, gGooseX, gGooseY - 58.0);
    r_msg2_main(win, "setHidden:", 0, 0, 0, 0);
    if (r_responds_main(win, "orderFront:")) r_msg2_main(win, "orderFront:", 0, 0, 0, 0);
    printf("[GOOSE] MobileGoose overlay created pid=%d screen=%.0fx%.0f\n", gGoosePid, gGooseW, gGooseH);
    return true;
}

bool mobilegoose_tick_in_session(void)
{
    if (!gGooseStateActive) return true;
    int pid = remote_call_current_pid();
    if (pid <= 0 || pid != gGoosePid || !r_is_objc_ptr(gGooseLabel) || !r_is_objc_ptr(gGooseWindow)) {
        if (!goose_resolve_in_session()) return true;
    }
    gGooseTicks++;
    if ((gGooseTicks % 23) == 0) {
        // New random direction, like MobileGoose's turnToRandomAngle.
        double angle = (double)(arc4random_uniform(360)) * M_PI / 180.0;
        double speed = 36.0 + (double)(arc4random_uniform(30));
        gGooseVX = cos(angle) * speed;
        gGooseVY = sin(angle) * speed;
    }
    double dt = 0.25;
    gGooseX += gGooseVX * dt;
    gGooseY += gGooseVY * dt;
    double maxX = gGooseW - 78.0;
    double maxY = gGooseH - 180.0;
    if (gGooseX < 8.0) { gGooseX = 8.0; gGooseVX = fabs(gGooseVX); }
    if (gGooseX > maxX) { gGooseX = maxX; gGooseVX = -fabs(gGooseVX); }
    if (gGooseY < 70.0) { gGooseY = 70.0; gGooseVY = fabs(gGooseVY); }
    if (gGooseY > maxY) { gGooseY = maxY; gGooseVY = -fabs(gGooseVY); }
    goose_set_center(gGooseLabel, gGooseX, gGooseY);
    if (r_is_objc_ptr(gGooseBubble)) {
        goose_set_center(gGooseBubble, gGooseX, gGooseY - 58.0);
        int phase = gGooseTicks % 36;
        bool show = (phase >= 18 && phase < 26); // honk for ~2 seconds every 9s
        if (show != gGooseHonking) {
            gGooseHonking = show;
            if (show) {
                int idx = (int)(arc4random_uniform(4));
                if (gGooseHonks[idx]) r_msg2_main(gGooseBubble, "setText:", gGooseHonks[idx], 0, 0, 0);
            }
            r_msg2_main(gGooseBubble, "setHidden:", show ? 0 : 1, 0, 0, 0);
        }
    }
    return true;
}

bool mobilegoose_apply_in_session(void)
{
    goose_clear_cache();
    bool ok = goose_resolve_in_session();
    if (!ok) {
        goose_clear_cache();
        printf("[GOOSE] apply failed\n");
        return false;
    }
    return true;
}

bool mobilegoose_stop_in_session(void)
{
    bool had = gGooseStateActive;
    if (gGooseStateActive && r_is_objc_ptr(gGooseWindow)) {
        r_msg2_main(gGooseWindow, "setHidden:", 1, 0, 0, 0);
    }
    goose_clear_cache();
    if (had) printf("[GOOSE] stopped; overlay hidden\n");
    return true;
}
