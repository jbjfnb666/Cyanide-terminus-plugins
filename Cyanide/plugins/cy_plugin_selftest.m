//
//  cy_plugin_selftest.m
//  Cyanide
//

#import "cy_plugin_selftest.h"
#import "snowhelper.h"
#import "shibapet.h"
#import "cylinderreborn.h"
#import "dock3d.h"
#import "mobilegoose.h"
#import "kernelmanager.h"
#import "procmem.h"
#import "sileorepo.h"
#import "../LogTextView.h"
#import "../TaskRop/RemoteCall.h"

#include <zlib.h>
#include <string.h>

static BOOL gSelfTestAllOK = YES;

static void selftest_line(const char *tag, BOOL ok, NSString *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    NSString *detail = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!ok) gSelfTestAllOK = NO;
    log_user("[PLUGIN-SELFTEST] %s %s: %s\n", ok ? "PASS" : "FAIL", tag, detail.UTF8String);
    printf("[PLUGIN-SELFTEST] %s %s: %s\n", ok ? "PASS" : "FAIL", tag, detail.UTF8String);
    fflush(stdout);
    log_session_flush();
}

BOOL cy_plugins_self_test_locked(void)
{
    gSelfTestAllOK = YES;
    log_user("[PLUGIN-SELFTEST] ==== built-in plugin suite self-test (session open, pid=%d) ====\n",
             remote_call_current_pid());

    // ---- 1. Kernel Manager (ios-kernel-manager) ---------------------------
    {
        NSString *report = [CYKernelManager.shared selfTest];
        BOOL ok = report.length > 0 && [report rangeOfString:@"FAIL"].location == NSNotFound;
        fflush(stdout);
        log_session_flush();
        selftest_line("kernelmanager", ok, @"read-only self-test %@ (%lu lines)",
                      ok ? @"passed" : @"reported FAIL",
                      (unsigned long)[report componentsSeparatedByString:@"\n"].count);
    }

    // ---- 2. Process Memory (yniu6921-Terminus) ----------------------------
    {
        CYProcMem *pm = CYProcMem.shared;
        pid_t sbpid = remote_call_current_pid();
        BOOL attached = [pm attachPid:sbpid];
        uint64_t base = 0;
        BOOL headerOK = NO;
        NSData *hdr = nil;
        NSString *imagesNote = @"none";
        if (attached) {
            base = [pm mainExecutableBase];
            if (base) {
                hdr = [pm readVA:base length:32];
                if (hdr.length == 32) {
                    uint32_t magic = 0;
                    memcpy(&magic, hdr.bytes, 4);
                    headerOK = (magic == 0xFEEDFACFu || magic == 0xCFFAEDFEu);
                }
            }
            NSArray<NSDictionary<NSString *, id> *> *images = [pm images];
            if (images.count) {
                NSString *firstPath = images.firstObject[@"path"];
                imagesNote = [NSString stringWithFormat:@"%lu images (first: %@)", (unsigned long)images.count,
                              [firstPath lastPathComponent] ?: @"?"];
            } else {
                imagesNote = [NSString stringWithFormat:@"dyld list unavailable (%@)", pm.lastError];
            }
        }
        BOOL ok = attached && base != 0 && headerOK;
        selftest_line("procmem", ok, @"pid=%d %@ vm_map main-exe=%#llx macho=%d dyld=%@",
                      sbpid, attached ? @"attached" : [@"attach failed: " stringByAppendingString:pm.lastError],
                      base, headerOK ? 1 : 0, imagesNote);
        [pm detach];
    }

    // ---- 3. SnowHelper -----------------------------------------------------
    {
        BOOL applied = snowhelper_apply_in_session(0, 10.0, 50.0, 0.0, false, true);
        BOOL state = snowhelper_has_state();
        BOOL stopped = snowhelper_stop_in_session();
        BOOL cleared = !snowhelper_has_state();
        selftest_line("snowhelper", applied && state && stopped && cleared,
                      @"apply=%d state=%d stop=%d cleared=%d", applied, state, stopped, cleared);
    }

    // ---- 4. ShibaPet -------------------------------------------------------
    {
        int port = shibapet_sprite_port();
        NSUInteger blobs = shibapet_sprite_blob_count();
        BOOL applied = shibapet_apply_in_session();
        BOOL state = shibapet_has_state();
        BOOL stopped = shibapet_stop_in_session();
        BOOL cleared = !shibapet_has_state();
        selftest_line("shibapet", applied && state && stopped && cleared && port > 0 && blobs >= 34,
                      @"spritePort=%d blobs=%lu apply=%d state=%d stop=%d cleared=%d",
                      port, (unsigned long)blobs, applied, state, stopped, cleared);
    }

    // ---- 5. Cylinder Reborn (SileoJailed / L1ght) --------------------------
    {
        BOOL applied = cylinderreborn_apply_in_session(0);
        BOOL state = cylinderreborn_has_state();
        BOOL ticked = state ? cylinderreborn_tick_in_session() : false;
        BOOL stopped = cylinderreborn_stop_in_session();
        selftest_line("cylinderreborn", applied && state && ticked && stopped,
                      @"apply=%d state=%d tick=%d stop=%d", applied, state, ticked, stopped);
    }

    // ---- 6. Dock 3D (SileoJailed / L1ght) ----------------------------------
    {
        BOOL applied = dock3d_apply_in_session(0.65);
        BOOL state = dock3d_has_state();
        BOOL ticked = state ? dock3d_tick_in_session() : false;
        BOOL stopped = dock3d_stop_in_session();
        selftest_line("dock3d", applied && state && ticked && stopped,
                      @"apply=%d state=%d tick=%d stop=%d", applied, state, ticked, stopped);
    }

    // ---- 7. MobileGoose (SileoJailed / L1ght) ------------------------------
    {
        BOOL applied = mobilegoose_apply_in_session();
        BOOL state = mobilegoose_has_state();
        BOOL ticked = state ? mobilegoose_tick_in_session() : false;
        BOOL typped = ticked ? mobilegoose_tick_in_session() : false;
        BOOL stopped = mobilegoose_stop_in_session();
        selftest_line("mobilegoose", applied && state && ticked && typped && stopped,
                      @"apply=%d state=%d tick=%d stop=%d", applied, state, ticked, stopped);
    }

    // ---- 8. SileoJailed repo parser (offline) ------------------------------
    {
        NSString *sample =
            @"Package: com.example.alpha\n"
            @"Name: Alpha\n"
            @"Version: 1.0\n"
            @"Architecture: iphoneos-arm64\n"
            @"Author: Tester\n"
            @"Section: Tweaks\n"
            @"Description: Alpha summary\n"
            @" Long description line.\n"
            @"Depiction: https://example.com/alpha\n"
            @"\n"
            @"Package: com.example.beta\n"
            @"Name: Beta\n"
            @"Version: 2.0-1\n"
            @"Architecture: iphoneos-arm64\n"
            @"Description: Beta summary\n";
        NSData *plain = [sample dataUsingEncoding:NSUTF8StringEncoding];
        // gzip the payload in-process, then feed it through the same
        // decompress + parse path a repository refresh uses.
        z_stream zs;
        memset(&zs, 0, sizeof(zs));
        NSMutableData *gz = [NSMutableData dataWithLength:plain.length + 128];
        BOOL gzOK = NO;
        if (deflateInit2(&zs, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY) == Z_OK) {
            zs.next_in = (Bytef *)plain.bytes;
            zs.avail_in = (uInt)plain.length;
            zs.next_out = (Bytef *)gz.mutableBytes;
            zs.avail_out = (uInt)gz.length;
            int rc = deflate(&zs, Z_FINISH);
            if (rc == Z_STREAM_END) {
                gz.length = zs.total_out;
                gzOK = YES;
            }
            deflateEnd(&zs);
        }
        NSString *err = nil;
        NSData *round = gzOK ? [CYSileoBrowser decompressPackagesData:gz error:&err] : nil;
        NSString *text = round ? [[NSString alloc] initWithData:round encoding:NSUTF8StringEncoding] : nil;
        NSArray<CYSileoPackage *> *pkgs = text ? [CYSileoBrowser parsePackagesText:text] : @[];
        CYSileoPackage *a = pkgs.count > 0 ? pkgs[0] : nil;
        CYSileoPackage *b = pkgs.count > 1 ? pkgs[1] : nil;
        BOOL ok = gzOK && round.length == plain.length && pkgs.count == 2 &&
                  [a.packageID isEqualToString:@"com.example.alpha"] &&
                  [a.version isEqualToString:@"1.0"] &&
                  [a.detail rangeOfString:@"Long description line."].location != NSNotFound &&
                  [b.name isEqualToString:@"Beta"] &&
                  [b.version isEqualToString:@"2.0-1"];
        selftest_line("sileorepo-parser", ok, @"gzip-roundtrip=%d packages=%lu%@",
                      gzOK, (unsigned long)pkgs.count, err ? [@" err=" stringByAppendingString:err] : @"");
    }

    log_user("[PLUGIN-SELFTEST] ==== session part %s ====\n", gSelfTestAllOK ? "PASS" : "FAIL");
    return gSelfTestAllOK;
}

BOOL cy_plugins_network_self_test(void)
{
    BOOL all = YES;
    // ---- SileoJailed repo browser: live HTTPS refresh of one real repo -----
    {
        CYSileoSource *src = [CYSileoSource new];
        src.url = @"https://repo.chariz.com/";
        src.name = @"Chariz";
        NSString *err = nil;
        BOOL ok = [CYSileoBrowser.shared refreshSource:src error:&err];
        NSArray<CYSileoPackage *> *list = ok ? [CYSileoBrowser.shared packagesForSource:src] : @[];
        CYSileoPackage *first = list.count ? list.firstObject : nil;
        NSString *needle = first.packageID.length ? first.packageID : @"";
        NSArray<CYSileoPackage *> *found = needle.length ? [CYSileoBrowser.shared searchPackages:needle] : @[];
        BOOL passed = ok && src.packageCount > 0 && found.count > 0;
        selftest_line("sileorepo-network", passed, @"chariz refresh=%d packages=%lu search(%@)=%lu first=%@%@",
                      ok, (unsigned long)src.packageCount, needle, (unsigned long)found.count,
                      first.name ?: @"?", ok ? @"" : [@" err=" stringByAppendingString:err ?: @"?"]);
        if (!passed) all = NO;
    }
    log_user("[PLUGIN-SELFTEST] ==== network part %s ====\n", all ? "PASS" : "FAIL");
    return all;
}
