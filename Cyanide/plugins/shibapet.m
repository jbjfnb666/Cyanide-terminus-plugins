//
//  shibapet.m
//  Cyanide
//
//  Port of ShibaPet v3.1 (github.com/fucknima/ShibaPet, GPL-3.0) onto
//  Cyanide's remote_objc layer. The original installer runs inside its own Duo
//  RemoteCall session and builds the pet with raw objc_msgSend dispatches;
//  this port builds the same object graph with r_msg2_main* calls inside
//  Cyanide's standard SpringBoard session:
//
//    * one 160x160 pt transparent UIWindow (tag 'SHIB'), windowLevel 1000000
//    * one UIImageView playing the 6-frame Mugi shiba walk cycle
//    * seven one-shot effect views (hearts / bark / Zzz / jump / run left /
//      run right / spin), each ending on a transparent frame
//    * gesture recognizers whose action is the effect view's own 0-argument
//      -startAnimating, so each interaction replays its effect
//
//  Sprites are fetched from Cyanide's loopback sprite server (127.0.0.1) as
//  one binary plist, because SpringBoard cannot read the app container.
//

#import "shibapet.h"
#import "cy_plugin_util.h"
#import "../LogTextView.h"

#import <arpa/inet.h>
#import <errno.h>
#import <netinet/in.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <unistd.h>

#define SHIBA_WINDOW_TAG   0x53484942u   /* 'SHIB' */
#define SHIBA_WINDOW_SIDE  160.0
#define SHIBA_PET_FRAMES   6
#define SHIBA_FX_COUNT     7
#define SHIBA_FX_FRAMES    4
#define SHIBA_SPRITE_BLOBS (SHIBA_PET_FRAMES + SHIBA_FX_COUNT * SHIBA_FX_FRAMES)

static NSString * const kShibaWindowKey = @"ShibaPetWindowAddr";
static NSString * const kShibaPidKey    = @"ShibaPetPid";
static NSString * const kShibaGenKey    = @"ShibaPetGen";

// Effect views, in the order their blobs appear in the sprite plist.
enum {
    kShibaFxPet = 0,     /* single tap    -> hearts   */
    kShibaFxBark,        /* double tap    -> "汪!"    */
    kShibaFxSleep,       /* long press    -> Zzz      */
    kShibaFxJump,        /* swipe up      -> jump     */
    kShibaFxRunLeft,     /* swipe left    -> run left */
    kShibaFxRunRight,    /* swipe right   -> run right*/
    kShibaFxSpin,        /* two-finger tap-> spin     */
};

#pragma mark - Sprite server

static int gShibaListenFD = -1;
static int gShibaPort = 0;
static NSData *gShibaPlist = nil;
static dispatch_once_t gShibaServerOnce;

static void shiba_send_all(int fd, const void *bytes, size_t total)
{
    const uint8_t *p = bytes;
    size_t done = 0;
    while (done < total) {
        ssize_t n = send(fd, p + done, total - done, 0);
        if (n <= 0) break;
        done += (size_t)n;
    }
}

static void shiba_server_loop(void)
{
    for (;;) {
        int fd = accept(gShibaListenFD, NULL, NULL);
        if (fd < 0) {
            if (errno == EINTR) continue;
            break;
        }
        int one = 1;
        struct timeval tv = { .tv_sec = 3, .tv_usec = 0 };
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        char req[1024];
        ssize_t n = recv(fd, req, sizeof(req) - 1, 0);
        if (n <= 0) { close(fd); continue; }
        req[n] = '\0';
        char name[160] = {0};
        if (sscanf(req, "GET /%159s HTTP/", name) != 1) { close(fd); continue; }
        char *query = strchr(name, '?');
        if (query) *query = '\0';
        NSData *data = nil;
        if (strcmp(name, "sprites.bplist") == 0) {
            data = gShibaPlist;
        } else if (strcmp(name, "ping") == 0) {
            static const char pong[] = "pong";
            const char *hdr = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\n";
            shiba_send_all(fd, hdr, strlen(hdr));
            shiba_send_all(fd, pong, 4);
            close(fd);
            continue;
        }
        if (data.length == 0) {
            const char *notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            shiba_send_all(fd, notFound, strlen(notFound));
            close(fd);
            continue;
        }
        char header[256];
        int hlen = snprintf(header, sizeof(header),
            "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
            "Content-Length: %lu\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",
            (unsigned long)data.length);
        shiba_send_all(fd, header, (size_t)hlen);
        shiba_send_all(fd, data.bytes, data.length);
        close(fd);
    }
}

static NSData *shiba_build_plist(void)
{
    NSMutableArray<NSData *> *blobs = [NSMutableArray arrayWithCapacity:SHIBA_SPRITE_BLOBS];
    NSBundle *bundle = [NSBundle mainBundle];
    for (NSUInteger i = 0; i < SHIBA_SPRITE_BLOBS; i++) {
        NSString *name = [NSString stringWithFormat:@"cy_shiba_%02lu", (unsigned long)i];
        NSString *path = [bundle pathForResource:name ofType:@"png"];
        NSData *data = path.length ? [NSData dataWithContentsOfFile:path] : nil;
        if (data.length == 0) {
            printf("[SHIBA] bundled sprite %s missing\n", name.UTF8String);
            return nil;
        }
        [blobs addObject:data];
    }
    NSError *err = nil;
    NSData *plist = [NSPropertyListSerialization dataWithPropertyList:blobs
                                                               format:NSPropertyListBinaryFormat_v1_0
                                                              options:0
                                                                error:&err];
    if (plist.length == 0) {
        printf("[SHIBA] sprite plist build failed: %s\n", err.localizedDescription.UTF8String ?: "unknown");
        return nil;
    }
    printf("[SHIBA] sprite plist ready (%lu bytes, %lu blobs)\n",
           (unsigned long)plist.length, (unsigned long)blobs.count);
    return plist;
}

static bool shiba_ensure_server(void)
{
    dispatch_once(&gShibaServerOnce, ^{
        gShibaPlist = shiba_build_plist();
        if (!gShibaPlist) return;
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) return;
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_len = sizeof(addr);
        addr.sin_family = AF_INET;
        addr.sin_port = 0;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 || listen(fd, 16) < 0) {
            close(fd);
            return;
        }
        socklen_t alen = sizeof(addr);
        if (getsockname(fd, (struct sockaddr *)&addr, &alen) != 0) {
            close(fd);
            return;
        }
        gShibaListenFD = fd;
        gShibaPort = (int)ntohs(addr.sin_port);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            shiba_server_loop();
        });
        printf("[SHIBA] sprite server listening on 127.0.0.1:%d\n", gShibaPort);
    });
    return gShibaPlist.length > 0 && gShibaPort > 0;
}

int shibapet_sprite_port(void)
{
    if (!shiba_ensure_server()) return 0;
    return gShibaPort;
}

NSUInteger shibapet_sprite_blob_count(void)
{
    if (!shiba_ensure_server()) return 0;
    id arr = [NSPropertyListSerialization propertyListWithData:gShibaPlist
                                                       options:NSPropertyListImmutable
                                                        format:NULL error:nil];
    return [arr isKindOfClass:NSArray.class] ? [(NSArray *)arr count] : 0;
}

#pragma mark - Remote state

static uint64_t shiba_saved_window(NSInteger *pidOut, unsigned long long *genOut, BOOL identityChecked)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    id stored = [d objectForKey:kShibaWindowKey];
    NSInteger pid = [d integerForKey:kShibaPidKey];
    id genObj = [d objectForKey:kShibaGenKey];
    unsigned long long gen = [genObj isKindOfClass:NSNumber.class]
        ? [(NSNumber *)genObj unsignedLongLongValue] : 0;
    if (pidOut) *pidOut = pid;
    if (genOut) *genOut = gen;
    if (![stored isKindOfClass:NSNumber.class]) return 0;
    if (identityChecked && !cyp_remote_identity_matches(pid, gen)) return 0;
    return [(NSNumber *)stored unsignedLongLongValue];
}

void shibapet_forget_remote_state(void)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d removeObjectForKey:kShibaWindowKey];
    [d removeObjectForKey:kShibaPidKey];
    [d removeObjectForKey:kShibaGenKey];
}

bool shibapet_has_state(void)
{
    uint64_t win = shiba_saved_window(NULL, NULL, YES);
    return win != 0;
}

static void shiba_hide_saved_window(void)
{
    uint64_t old = shiba_saved_window(NULL, NULL, YES);
    if (r_is_objc_ptr(old)) {
        r_msg2_main(old, "setHidden:", 1, 0, 0, 0);
        printf("[SHIBA] removed previous pet window=0x%llx\n", (unsigned long long)old);
    }
    shibapet_forget_remote_state();
}

bool shibapet_stop_in_session(void)
{
    shiba_hide_saved_window();
    [[NSUserDefaults standardUserDefaults] synchronize];
    return true;
}

#pragma mark - Installer

static uint64_t shiba_new_image_view(uint64_t imgViewCls, uint64_t framesArray)
{
    uint64_t alloc = r_msg2_main(imgViewCls, "alloc", 0, 0, 0, 0);
    uint64_t view = r_is_objc_ptr(alloc) ? r_msg2_main(alloc, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(view)) return 0;
    r_msg2_main(view, "setAnimationImages:", framesArray, 0, 0, 0);
    cyp_send_rect_main(view, "setFrame:", 0.0, 0.0, SHIBA_WINDOW_SIDE, SHIBA_WINDOW_SIDE);
    return view;
}

static uint64_t shiba_add_gesture(uint64_t allocClass, uint64_t target, uint64_t action,
                                  uint64_t mainView)
{
    uint64_t alloc = r_msg2_main(allocClass, "alloc", 0, 0, 0, 0);
    uint64_t rec = r_is_objc_ptr(alloc) ? r_msg2_main(alloc, "initWithTarget:action:", target, action, 0, 0) : 0;
    if (!r_is_objc_ptr(rec)) return 0;
    r_msg2_main(mainView, "addGestureRecognizer:", rec, 0, 0, 0);
    return rec;
}

bool shibapet_apply_in_session(void)
{
    if (!shiba_ensure_server()) {
        printf("[SHIBA] sprite server unavailable; pet not installed\n");
        return false;
    }

    // Never stack two pets: hide the previous window first.
    shiba_hide_saved_window();

    uint64_t scene = r_main_window_scene();
    if (!r_is_objc_ptr(scene)) {
        uint64_t appCls = r_class("UIApplication");
        uint64_t app = r_is_objc_ptr(appCls) ? r_msg2_main(appCls, "sharedApplication", 0, 0, 0, 0) : 0;
        uint64_t wins = r_is_objc_ptr(app) ? r_msg2_main(app, "windows", 0, 0, 0, 0) : 0;
        uint64_t host = r_is_objc_ptr(wins) ? r_msg2_main(wins, "firstObject", 0, 0, 0, 0) : 0;
        scene = r_is_objc_ptr(host) ? r_msg2_main(host, "windowScene", 0, 0, 0, 0) : 0;
    }
    if (!r_is_objc_ptr(scene)) {
        printf("[SHIBA] SpringBoard window scene unavailable\n");
        return false;
    }

    // Screen size for the pet position.
    CYRect64 bounds = { 0, 0, 402, 874 };
    uint64_t screenCls = r_class("UIScreen");
    uint64_t screen = r_is_objc_ptr(screenCls) ? r_msg2_main(screenCls, "mainScreen", 0, 0, 0, 0) : 0;
    CYRect64 sb = {0};
    if (r_is_objc_ptr(screen) && cyp_read_rect_main(screen, "bounds", &sb) && sb.w > 80 && sb.h > 80) {
        bounds = sb;
    }

    uint64_t strCls   = r_class("NSString");
    uint64_t dataCls  = r_class("NSData");
    uint64_t urlCls   = r_class("NSURL");
    uint64_t imgCls   = r_class("UIImage");
    uint64_t imgViewCls = r_class("UIImageView");
    uint64_t colorCls = r_class("UIColor");
    uint64_t winCls   = r_class("UIWindow");
    uint64_t tapCls   = r_class("UITapGestureRecognizer");
    uint64_t swipeCls = r_class("UISwipeGestureRecognizer");
    uint64_t longCls  = r_class("UILongPressGestureRecognizer");
    uint64_t arrCls   = r_class("NSArray");
    uint64_t mutArrCls = r_class("NSMutableArray");
    uint64_t plistCls = r_class("NSPropertyListSerialization");
    if (!r_is_objc_ptr(strCls) || !r_is_objc_ptr(dataCls) || !r_is_objc_ptr(urlCls) ||
        !r_is_objc_ptr(imgCls) || !r_is_objc_ptr(imgViewCls) || !r_is_objc_ptr(colorCls) ||
        !r_is_objc_ptr(winCls) || !r_is_objc_ptr(tapCls) || !r_is_objc_ptr(swipeCls) ||
        !r_is_objc_ptr(longCls) || !r_is_objc_ptr(arrCls) || !r_is_objc_ptr(mutArrCls) ||
        !r_is_objc_ptr(plistCls)) {
        printf("[SHIBA] required UIKit/Foundation classes unavailable\n");
        return false;
    }

    double side = SHIBA_WINDOW_SIDE;
    double winX = floor(bounds.w * 0.5 - side * 0.5);
    double winY = floor(bounds.h * 0.595);
    if (winY + side > bounds.h - 90.0) winY = MAX(70.0, bounds.h - side - 150.0);

    uint64_t winAlloc = r_msg2_main(winCls, "alloc", 0, 0, 0, 0);
    uint64_t win = r_is_objc_ptr(winAlloc) ? r_msg2_main(winAlloc, "initWithWindowScene:", scene, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(win)) {
        printf("[SHIBA] UIWindow creation failed\n");
        return false;
    }
    cyp_send_rect_main(win, "setFrame:", winX, winY, side, side);
    uint64_t clear = r_msg2_main(colorCls, "clearColor", 0, 0, 0, 0);
    if (r_is_objc_ptr(clear)) r_msg2_main(win, "setBackgroundColor:", clear, 0, 0, 0);
    r_msg2_main(win, "setOpaque:", 0, 0, 0, 0);
    cyp_send_double_main(win, "setWindowLevel:", 1000000.0);
    r_msg2_main(win, "setTag:", (uint64_t)SHIBA_WINDOW_TAG, 0, 0, 0);
    r_msg2_main(win, "setUserInteractionEnabled:", 1, 0, 0, 0);
    r_msg2_main(win, "setHidden:", 1, 0, 0, 0);

    // Fetch the sprite plist over the loopback server.
    char url[128];
    snprintf(url, sizeof(url), "http://127.0.0.1:%d/sprites.bplist", gShibaPort);
    uint64_t urlString = cyp_nsstring(url);
    uint64_t nsurl = r_is_objc_ptr(urlString) ? r_msg2_main(urlCls, "URLWithString:", urlString, 0, 0, 0) : 0;
    uint64_t data = r_is_objc_ptr(nsurl) ? r_msg2_main(dataCls, "dataWithContentsOfURL:", nsurl, 0, 0, 0) : 0;
    uint64_t plistArray = r_is_objc_ptr(data) ?
        r_msg2_main(plistCls, "propertyListWithData:options:format:error:", data, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(plistArray)) {
        printf("[SHIBA] SpringBoard could not fetch the sprite plist from 127.0.0.1:%d\n", gShibaPort);
        return false;
    }
    uint64_t count = r_msg2_main(plistArray, "count", 0, 0, 0, 0);
    if (count < SHIBA_SPRITE_BLOBS) {
        printf("[SHIBA] sprite plist has only %llu blobs (need %d)\n",
               (unsigned long long)count, SHIBA_SPRITE_BLOBS);
        return false;
    }

    // Main walk-cycle view.
    uint64_t mainFrames = r_msg2_main(mutArrCls, "array", 0, 0, 0, 0);
    if (!r_is_objc_ptr(mainFrames)) { printf("[SHIBA] frame array allocation failed\n"); return false; }
    for (int i = 0; i < SHIBA_PET_FRAMES; i++) {
        uint64_t blob = r_msg2_main(plistArray, "objectAtIndex:", (uint64_t)i, 0, 0, 0);
        uint64_t img = r_is_objc_ptr(blob) ? r_msg2_main(imgCls, "imageWithData:", blob, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(img)) { printf("[SHIBA] pet frame %d unreadable\n", i); return false; }
        r_msg2_main(mainFrames, "addObject:", img, 0, 0, 0);
    }
    uint64_t mainView = shiba_new_image_view(imgViewCls, mainFrames);
    if (!r_is_objc_ptr(mainView)) { printf("[SHIBA] pet view creation failed\n"); return false; }
    cyp_send_double_main(mainView, "setAnimationDuration:", 0.9);
    r_msg2_main(win, "addSubview:", mainView, 0, 0, 0);
    r_msg2_main(mainView, "startAnimating", 0, 0, 0, 0);

    // Effect views (4 frames each, last one transparent).
    uint64_t fxViews[SHIBA_FX_COUNT] = {0};
    for (int t = 0; t < SHIBA_FX_COUNT; t++) {
        uint64_t frames = r_msg2_main(mutArrCls, "array", 0, 0, 0, 0);
        if (!r_is_objc_ptr(frames)) return false;
        for (int i = 0; i < SHIBA_FX_FRAMES; i++) {
            NSUInteger blobIndex = SHIBA_PET_FRAMES + (NSUInteger)t * SHIBA_FX_FRAMES + (NSUInteger)i;
            uint64_t blob = r_msg2_main(plistArray, "objectAtIndex:", (uint64_t)blobIndex, 0, 0, 0);
            uint64_t img = r_is_objc_ptr(blob) ? r_msg2_main(imgCls, "imageWithData:", blob, 0, 0, 0) : 0;
            if (!r_is_objc_ptr(img)) { printf("[SHIBA] fx %d frame %d unreadable\n", t, i); return false; }
            r_msg2_main(frames, "addObject:", img, 0, 0, 0);
        }
        fxViews[t] = shiba_new_image_view(imgViewCls, frames);
        if (!r_is_objc_ptr(fxViews[t])) { printf("[SHIBA] fx view %d creation failed\n", t); return false; }
        cyp_send_double_main(fxViews[t], "setAnimationDuration:", 0.45);
        r_msg2_main(fxViews[t], "setAnimationRepeatCount:", 1, 0, 0, 0);
        r_msg2_main(win, "addSubview:", fxViews[t], 0, 0, 0);
    }

    // Gestures: every recognizer invokes the effect view's -startAnimating.
    uint64_t startSel = r_sel("startAnimating");
    if (!startSel) { printf("[SHIBA] startAnimating selector unavailable\n"); return false; }

    uint64_t doubleTap = shiba_add_gesture(tapCls, fxViews[kShibaFxBark], startSel, mainView);
    if (r_is_objc_ptr(doubleTap)) r_msg2_main(doubleTap, "setNumberOfTapsRequired:", 2, 0, 0, 0);
    uint64_t singleTap = shiba_add_gesture(tapCls, fxViews[kShibaFxPet], startSel, mainView);
    if (r_is_objc_ptr(singleTap) && r_is_objc_ptr(doubleTap)) {
        r_msg2_main(singleTap, "requireGestureRecognizerToFail:", doubleTap, 0, 0, 0);
    }
    uint64_t longPress = shiba_add_gesture(longCls, fxViews[kShibaFxSleep], startSel, mainView);
    if (r_is_objc_ptr(longPress)) cyp_send_double_main(longPress, "setMinimumPressDuration:", 0.45);

    uint64_t swipeUp = shiba_add_gesture(swipeCls, fxViews[kShibaFxJump], startSel, mainView);
    if (r_is_objc_ptr(swipeUp)) r_msg2_main(swipeUp, "setDirection:", 4, 0, 0, 0);       /* up */
    uint64_t swipeLeft = shiba_add_gesture(swipeCls, fxViews[kShibaFxRunLeft], startSel, mainView);
    if (r_is_objc_ptr(swipeLeft)) r_msg2_main(swipeLeft, "setDirection:", 2, 0, 0, 0);   /* left */
    uint64_t swipeRight = shiba_add_gesture(swipeCls, fxViews[kShibaFxRunRight], startSel, mainView);
    if (r_is_objc_ptr(swipeRight)) r_msg2_main(swipeRight, "setDirection:", 1, 0, 0, 0); /* right */

    uint64_t twoFingerTap = shiba_add_gesture(tapCls, fxViews[kShibaFxSpin], startSel, mainView);
    if (r_is_objc_ptr(twoFingerTap)) r_msg2_main(twoFingerTap, "setNumberOfTouchesRequired:", 2, 0, 0, 0);

    // Show the pet window above the Home Screen.
    r_msg2_main(win, "setHidden:", 0, 0, 0, 0);

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setObject:@((unsigned long long)win) forKey:kShibaWindowKey];
    [d setInteger:(NSInteger)remote_call_current_pid() forKey:kShibaPidKey];
    [d setObject:@(remote_call_current_process_generation()) forKey:kShibaGenKey];
    [d synchronize];

    printf("[SHIBA] INSTALL PASS window=0x%llx main=0x%llx fx=%d frame=%.0f,%.0f,%.0f,%.0f screen=%.0fx%.0f\n",
           (unsigned long long)win, (unsigned long long)mainView, SHIBA_FX_COUNT,
           winX, winY, side, side, bounds.w, bounds.h);
    return true;
}
