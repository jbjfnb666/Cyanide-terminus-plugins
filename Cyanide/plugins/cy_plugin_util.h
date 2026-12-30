//
//  cy_plugin_util.h
//  Cyanide
//
//  Shared helpers for the built-in plugin suite. Every plugin runs inside the
//  app's normal SpringBoard RemoteCall session (the same Duo/remote_objc
//  channel Cyanide's own tweaks use); nothing here starts an exploit or opens
//  a second kernel session.
//

#ifndef cy_plugin_util_h
#define cy_plugin_util_h

#import <Foundation/Foundation.h>
#import <stdint.h>
#import <stdbool.h>
#import <math.h>
#import "../tweaks/remote_objc.h"

typedef struct { double x, y, w, h; } CYRect64;
typedef struct { double x, y; } CYPoint64;
typedef struct { double m[16]; } CYTransform3D64;

static inline bool cyp_valid_obj(uint64_t obj)
{
    return r_is_objc_ptr(obj);
}

// Main-thread message, only when the object responds to the selector.
static inline uint64_t cyp_safe_msg_main(uint64_t obj, const char *selName,
                                         uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    if (!r_is_objc_ptr(obj) || !selName) return 0;
    if (!r_responds_main(obj, selName)) return 0;
    return r_msg2_main(obj, selName, a0, a1, a2, a3);
}

static inline bool cyp_send_double_main(uint64_t obj, const char *selName, double value)
{
    if (!r_is_objc_ptr(obj) || !selName) return false;
    r_msg2_main_raw(obj, selName, &value, sizeof(value), NULL, 0, NULL, 0, NULL, 0);
    return true;
}

static inline bool cyp_send_float_main(uint64_t obj, const char *selName, float value)
{
    if (!r_is_objc_ptr(obj) || !selName) return false;
    r_msg2_main_raw(obj, selName, &value, sizeof(value), NULL, 0, NULL, 0, NULL, 0);
    return true;
}

static inline bool cyp_send_rect_main(uint64_t obj, const char *selName,
                                      double x, double y, double w, double h)
{
    if (!r_is_objc_ptr(obj) || !selName) return false;
    CYRect64 rect = { x, y, w, h };
    r_msg2_main_raw(obj, selName, &rect, sizeof(rect), NULL, 0, NULL, 0, NULL, 0);
    return true;
}

static inline bool cyp_read_rect_main(uint64_t obj, const char *selName, CYRect64 *out)
{
    if (!r_is_objc_ptr(obj) || !selName || !out) return false;
    CYRect64 rect = {0, 0, 0, 0};
    if (!r_msg2_main_struct_ret(obj, selName, &rect, sizeof(rect),
                                NULL, 0, NULL, 0, NULL, 0, NULL, 0)) return false;
    *out = rect;
    return true;
}

// SpringBoard icon-controller accessors (same chain Cyanide's own live tweaks
// and the L1ght/SileoJailed tweaks use).
static inline uint64_t cyp_icon_controller(void)
{
    uint64_t cls = r_class("SBIconController");
    if (!r_is_objc_ptr(cls)) return 0;
    return r_msg2(cls, "sharedInstance", 0, 0, 0, 0);
}

static inline uint64_t cyp_icon_manager(uint64_t ctrl)
{
    return cyp_safe_msg_main(ctrl, "iconManager", 0, 0, 0, 0);
}

static inline uint64_t cyp_root_folder_controller(uint64_t ctrl, uint64_t mgr)
{
    uint64_t roots[2] = { mgr, ctrl };
    static const char *const sels[] = { "rootFolderController", "_rootFolderController",
                                        "rootFolderViewController", NULL };
    for (int i = 0; i < 2; i++) {
        if (!r_is_objc_ptr(roots[i])) continue;
        for (int s = 0; sels[s]; s++) {
            uint64_t fc = cyp_safe_msg_main(roots[i], sels[s], 0, 0, 0, 0);
            if (r_is_objc_ptr(fc)) return fc;
        }
    }
    return 0;
}

static inline uint64_t cyp_dock_list_view(uint64_t ctrl, uint64_t mgr, uint64_t rootFC)
{
    uint64_t dock = cyp_safe_msg_main(mgr, "dockListView", 0, 0, 0, 0);
    if (!r_is_objc_ptr(dock)) dock = cyp_safe_msg_main(ctrl, "dockListView", 0, 0, 0, 0);
    if (!r_is_objc_ptr(dock)) dock = cyp_safe_msg_main(rootFC, "dockListView", 0, 0, 0, 0);
    return dock;
}

// Remote NSString (retained) from a C string.
static inline uint64_t cyp_nsstring(const char *s)
{
    if (!s) s = "";
    uint64_t buf = r_alloc_str(s);
    if (!buf) return 0;
    uint64_t cls = r_class("NSString");
    uint64_t alloc = r_is_objc_ptr(cls) ? r_msg2(cls, "alloc", 0, 0, 0, 0) : 0;
    uint64_t str = r_is_objc_ptr(alloc) ? r_msg2(alloc, "initWithUTF8String:", buf, 0, 0, 0) : 0;
    r_free(buf);
    return str;
}

// Identity of the SpringBoard process behind the current RemoteCall session.
// Cached remote pointers are only valid for this (pid, generation).
static inline BOOL cyp_remote_identity_matches(NSInteger savedPid, unsigned long long savedGen)
{
    if (savedPid <= 0 || savedPid != (NSInteger)remote_call_current_pid()) return NO;
    uint64_t gen = remote_call_current_process_generation();
    if (savedGen != 0 && gen != 0 && savedGen != gen) return NO;
    return YES;
}

#endif /* cy_plugin_util_h */
