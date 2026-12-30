//
//  procmem.m
//  Cyanide
//
//  Process memory reader/writer for another app process via Terminus pmap
//  translation (port of yniu6921-Terminus / 老KFD.hpp + paged_io.hpp).
//
//  How it works on Cyanide's kernel layer:
//    proc -> task (proc_ro + pr_task) -> vm_map (task + task_map) ->
//    pmap (vm_map + vm_map_pmap). struct pmap holds the PAPT root pointer
//    (tte, +0x0) and its physical base (ttep, +0x8); the linear-map delta is
//    tte - ttep. Each user VA is walked through the three 16 KiB page-table
//    levels (shifts 36/25/14, 11-bit indices), and the resulting physical
//    address is read/written through its kernel alias pa + delta.
//

#import "procmem.h"
#import "kernelmanager.h"
#import "../LogTextView.h"
#import "../kexploit/kutils.h"
#import "../kexploit/xpaci.h"
#import "../TaskRop/VM.h"
#import "../TaskRop/RemoteCall.h"
#import "../terminus/sources/krw/krw_private.h"

static const uint64_t kPMPageSize    = 0x4000;       // 16 KiB
static const uint64_t kPMPageMask    = 0x3FFF;
static const uint64_t kPMTableMask   = 0x0000FFFFFFFFC000ULL;
static const int kPMLevelShifts[3]   = { 36, 25, 14 };

@interface CYProcMem () {
    BOOL _attached;
    pid_t _pid;
    uint64_t _procAddress;
    uint64_t _taskAddress;
    uint64_t _mapAddress;
    uint64_t _pmapAddress;
    uint64_t _tte;
    uint64_t _ttep;
    uint64_t _delta;
    BOOL _deltaReady;
    uint64_t _allImageInfoAddr;
    uint32_t _allImageInfoTaskOffset;
    BOOL _allImageInfoProbed;
    BOOL _allImageInfoFound;
}
@end

@implementation CYProcMem

+ (instancetype)shared
{
    static CYProcMem *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [CYProcMem new]; });
    return shared;
}

- (instancetype)init
{
    if ((self = [super init])) _lastError = @"";
    return self;
}

- (void)setError:(NSString *)msg { self.lastError = msg ?: @""; }

- (pid_t)pid { return _pid; }
- (uint64_t)taskAddress { return _taskAddress; }
- (uint64_t)mapAddress { return _mapAddress; }
- (uint64_t)pmapAddress { return _pmapAddress; }
- (BOOL)attached { return _attached; }

- (void)detach
{
    _attached = NO;
    _pid = 0;
    _procAddress = _taskAddress = _mapAddress = _pmapAddress = 0;
    _tte = _ttep = _delta = 0;
    _deltaReady = NO;
    _allImageInfoAddr = 0;
    _allImageInfoProbed = NO;
    _allImageInfoFound = NO;
}

- (BOOL)attachPid:(pid_t)pid
{
    [self detach];
    CYKernelManager *km = CYKernelManager.shared;
    CYKMProcInfo *info = [km lookupPid:pid];
    if (!info) {
        [self setError:[NSString stringWithFormat:@"process %d not found in the PID hash table", pid]];
        return NO;
    }
    [km resolveDetails:info];
    if (![km isKernelPointer:info.taskAddress] || ![km isKernelPointer:info.mapAddress] ||
        ![km isKernelPointer:info.pmapAddress]) {
        [self setError:[NSString stringWithFormat:@"pmap chain incomplete proc=%#llx task=%#llx map=%#llx pmap=%#llx",
                        info.procAddress, info.taskAddress, info.mapAddress, info.pmapAddress]];
        return NO;
    }
    _pid = pid;
    _procAddress = info.procAddress;
    _taskAddress = info.taskAddress;
    _mapAddress = info.mapAddress;
    _pmapAddress = info.pmapAddress;
    _attached = YES;
    printf("[PROCMEM] attached pid=%d comm=%s proc=%#llx task=%#llx map=%#llx pmap=%#llx\n",
           pid, info.name.UTF8String, _procAddress, _taskAddress, _mapAddress, _pmapAddress);
    return YES;
}

- (uint64_t)paptDelta
{
    if (!_attached) return 0;
    if (_deltaReady) return _delta;
    CYKernelManager *km = CYKernelManager.shared;
    _tte = [km kread64Value:_pmapAddress + 0x0];
    _ttep = [km kread64Value:_pmapAddress + 0x8];
    if (!_tte || !_ttep || _tte <= _ttep) {
        [self setError:[NSString stringWithFormat:@"pmap tte/ttep invalid tte=%#llx ttep=%#llx", _tte, _ttep]];
        return 0;
    }
    _delta = _tte - _ttep;
    if (![km isKernelPointer:_delta]) {
        [self setError:[NSString stringWithFormat:@"pmap delta is not a kernel pointer: %#llx", _delta]];
        return 0;
    }
    _deltaReady = YES;
    return _delta;
}

- (NSDictionary<NSString *, NSNumber *> *)translateVA:(uint64_t)va
{
    if (!_attached) { [self setError:@"not attached"]; return nil; }
    uint64_t delta = [self paptDelta];
    if (!delta) return nil;
    CYKernelManager *km = CYKernelManager.shared;
    // User VAs only: the kernel half is not mapped by this pmap walk.
    if (va < 0x10000ULL || va >= 0x0000800000000000ULL) {
        [self setError:[NSString stringWithFormat:@"not a user VA: %#llx", va]];
        return nil;
    }
    uint64_t table = _tte;
    uint64_t entries[3] = {0};
    for (int lv = 0; lv < 3; lv++) {
        uint64_t idx = (va >> kPMLevelShifts[lv]) & 0x7FF;
        uint64_t entryAddr = table + idx * 8;
        if (![km isKernelPointer:entryAddr]) return nil;
        uint64_t e = [km kread64Value:entryAddr];
        entries[lv] = e;
        if ((e & 3) != 3) {
            [self setError:[NSString stringWithFormat:@"L%d entry invalid va=%#llx entry=%#llx", lv + 1, va, e]];
            return nil;
        }
        if (lv < 2) {
            uint64_t nextPa = e & kPMTableMask;
            if (!nextPa) return nil;
            table = nextPa + delta;
            if (![km isKernelPointer:table]) return nil;
        }
    }
    uint64_t pa = (entries[2] & kPMTableMask) | (va & kPMPageMask);
    uint64_t alias = pa + delta;
    if (![km isKernelPointer:alias]) {
        [self setError:[NSString stringWithFormat:@"alias outside PAPT: %#llx", alias]];
        return nil;
    }
    return @{ @"va": @(va), @"pa": @(pa), @"alias": @(alias),
              @"delta": @(delta), @"l1": @(entries[0]), @"l2": @(entries[1]), @"l3": @(entries[2]) };
}

// Paged read of the attached process's memory.
//
// On the SPTM/MTE kernels SPTM PAPT mappings are per-pmap, so a physical page
// of another process is not reachable through a global (pa + delta) kernel
// alias. The native way to touch the RemoteCall target's memory is the
// session's own read/write primitive (remote_read / remote_write, backed by
// Terminus's Duo target-memory read). This method therefore:
//   * our own pid  -> plain local memory read
//   * session target (remote_call_current_pid() == pid and a Duo session is
//     active)       -> remote_read() through Cyanide's existing session
//   * anything else -> fails closed with an explanatory error; the pmap walk
//     (translateVA) stays available for VA -> PA inspection only
- (nullable NSData *)readVA:(uint64_t)va length:(size_t)length
{
    if (!_attached) { [self setError:@"not attached"]; return nil; }
    if (length == 0) return [NSData data];
    if (length > (4u << 20)) { [self setError:@"read too large (max 4 MiB)"]; return nil; }
    if (_pid == getpid()) {
        return [NSData dataWithBytes:(const void *)(uintptr_t)va length:length];
    }
    if (remote_call_duo_session_active() && remote_call_current_pid() == _pid) {
        NSMutableData *out = [NSMutableData dataWithLength:length];
        if (!remote_read(va, out.mutableBytes, length)) {
            [self setError:[NSString stringWithFormat:@"remote_read failed at %#llx (%zu bytes)", va, length]];
            return nil;
        }
        return out;
    }
    // Other processes: SPTM PAPT mappings are per-pmap, so the translated
    // physical page is not reachable through a global kernel alias from this
    // process. Fail closed with a clear message instead of issuing a read
    // that could panic the kernel.
    [self setError:[NSString stringWithFormat:
        @"pid %d is not the active RemoteCall target; on this SPTM kernel only the session target's memory (via remote_read) and Cyanide's own memory can be read",
        _pid]];
    return nil;
}

- (BOOL)writeVA:(uint64_t)va data:(NSData *)data
{
    if (!_attached) { [self setError:@"not attached"]; return NO; }
    if (data.length == 0) return YES;
    if (data.length > (1u << 20)) { [self setError:@"write too large (max 1 MiB)"]; return NO; }
    if (_pid == getpid()) {
        memcpy((void *)(uintptr_t)va, data.bytes, data.length);
        return YES;
    }
    if (remote_call_duo_session_active() && remote_call_current_pid() == _pid) {
        if (!remote_write(va, data.bytes, data.length)) {
            [self setError:[NSString stringWithFormat:@"remote_write failed at %#llx (%lu bytes)",
                            va, (unsigned long)data.length]];
            return NO;
        }
        return YES;
    }
    [self setError:[NSString stringWithFormat:
        @"pid %d is not the active RemoteCall target; on this SPTM kernel only the session target's memory (via remote_write) and Cyanide's own memory can be written",
        _pid]];
    return NO;
}

- (BOOL)readU64:(uint64_t)va out:(uint64_t *)out
{
    if (!out) return NO;
    NSData *d = [self readVA:va length:sizeof(uint64_t)];
    if (d.length != sizeof(uint64_t)) return NO;
    memcpy(out, d.bytes, sizeof(uint64_t));
    return YES;
}

- (nullable NSString *)readCString:(uint64_t)va maxLength:(size_t)maxLength
{
    if (maxLength == 0) maxLength = 256;
    if (maxLength > 4096) maxLength = 4096;
    NSMutableData *buf = [NSMutableData dataWithLength:maxLength];
    uint8_t *dst = buf.mutableBytes;
    size_t done = 0;
    while (done < maxLength) {
        // Read page-by-page so a string near the end of a mapped page never
        // forces a read of the next (possibly unmapped) page.
        uint64_t cur = va + done;
        uint64_t pageOff = cur & kPMPageMask;
        size_t chunk = (size_t)(kPMPageSize - pageOff);
        if (chunk > maxLength - done) chunk = maxLength - done;
        NSData *piece = [self readVA:cur length:chunk];
        if (!piece) {
            if (done == 0) return nil;
            break;
        }
        const uint8_t *p = piece.bytes;
        for (size_t i = 0; i < piece.length; i++) {
            if (p[i] == 0) {
                dst[done + i] = 0;
                return [NSString stringWithUTF8String:(const char *)dst] ?: @"";
            }
            dst[done + i] = p[i];
        }
        done += piece.length;
    }
    dst[maxLength - 1] = 0;
    return [NSString stringWithUTF8String:(const char *)dst] ?: @"";
}

- (NSArray<NSDictionary<NSString *, NSNumber *> *> *)mapEntries
{
    NSMutableArray<NSDictionary<NSString *, NSNumber *> *> *out = [NSMutableArray array];
    if (!_attached) return out;
    __block int count = 0;
    CYKernelManager *km = CYKernelManager.shared;
    vm_map_iterate_entries(_mapAddress, ^(uint64_t start, uint64_t end, uint64_t entry, BOOL *stop) {
        (void)entry;
        if (count >= 512) { *stop = YES; return; }
        // Only user-space mappings with a sane range are interesting here.
        if (end > start && start < 0x0000800000000000ULL) {
            [out addObject:@{ @"start": @(start), @"end": @(end) }];
            count++;
        }
    });
    (void)km;
    return out;
}

- (BOOL)looksLikeMachOExecAtVA:(uint64_t)va
{
    NSData *hdr = [self readVA:va length:32];
    if (hdr.length < 32) return NO;
    const uint32_t *w = (const uint32_t *)hdr.bytes;
    uint32_t magic = w[0];
    uint32_t filetype = 0;
    if (magic == 0xFEEDFACFu) filetype = w[3];                    // MH_MAGIC_64 (LE)
    else if (magic == 0xCFFAEDFEu) {                              // MH_CIGAM_64 (BE)
        uint32_t v = w[3];
        filetype = (v >> 24) | ((v >> 8) & 0xFF00) | ((v << 8) & 0xFF0000) | (v << 24);
    } else {
        return NO;
    }
    return filetype == 2;                                         // MH_EXECUTE
}

- (uint64_t)mainExecutableBase
{
    if (!_attached) return 0;
    __block uint64_t fallback = 0;
    __block uint64_t found = 0;
    vm_map_iterate_entries(_mapAddress, ^(uint64_t start, uint64_t end, uint64_t entry, BOOL *stop) {
        (void)entry;
        if (found || end <= start) return;
        if (start >= 0x100000000ULL && start < 0x200000000ULL) {
            if ([self looksLikeMachOExecAtVA:start]) { found = start; *stop = YES; return; }
            if (!fallback) fallback = start;
        }
    });
    // Fallback: some processes keep the main image outside the 4-8 GB window;
    // scan the first user mappings for an MH_EXECUTE header.
    if (!found && fallback) {
        NSArray<NSDictionary<NSString *, NSNumber *> *> *entries = [self mapEntries];
        for (NSDictionary *e in entries) {
            uint64_t start = [e[@"start"] unsignedLongLongValue];
            if (start >= 0x100000000ULL && start < 0x2000000000000ULL) {
                if ([self looksLikeMachOExecAtVA:start]) { found = start; break; }
            }
        }
    }
    return found ?: fallback;
}

#pragma mark - dyld_all_image_infos

struct PMDyldImageInfo {
    uint64_t imageLoadAddress;
    uint64_t imageFilePath;
    uint64_t imageFileModDate;
};

struct PMDyldAllImageInfos {
    uint32_t version;
    uint32_t infoArrayCount;
    uint64_t infoArray;
};

// Validate a candidate dyld_all_image_infos address in the target: version,
// count, info-array pointer and a first entry whose load address is a Mach-O
// executable and whose path is an absolute C string.
- (BOOL)validateDyldInfoAtVA:(uint64_t)aiAddr
{
    if (aiAddr < 0x100000000ULL || aiAddr >= 0x0000800000000000ULL) return NO;
    NSData *head = [self readVA:aiAddr length:sizeof(struct PMDyldAllImageInfos)];
    if (head.length < sizeof(struct PMDyldAllImageInfos)) return NO;
    struct PMDyldAllImageInfos ai;
    memcpy(&ai, head.bytes, sizeof(ai));
    if (ai.version > 0x100 || ai.infoArrayCount == 0 || ai.infoArrayCount > 10000) return NO;
    if (ai.infoArray < 0x100000000ULL || ai.infoArray >= 0x0000800000000000ULL) return NO;
    NSData *first = [self readVA:ai.infoArray length:sizeof(struct PMDyldImageInfo)];
    if (first.length < sizeof(struct PMDyldImageInfo)) return NO;
    struct PMDyldImageInfo info;
    memcpy(&info, first.bytes, sizeof(info));
    if (info.imageLoadAddress < 0x100000000ULL) return NO;
    if ((info.imageLoadAddress & 0xFFF) != 0) return NO;
    NSString *path = [self readCString:info.imageFilePath maxLength:256];
    if (path.length == 0 || ![path hasPrefix:@"/"]) return NO;
    if (![self looksLikeMachOExecAtVA:info.imageLoadAddress]) return NO;
    return YES;
}

// Locate task->all_image_info_addr: scan the documented prefix of the task
// struct for a user-space pointer whose target validates as
// dyld_all_image_info.
//
// MTE boundary: the task zone element on this kernel is 0x6d8 bytes, so a
// read of task + 0x6d8 (or any larger bulk read like the old 0x800) lands on
// the next granule, whose memory tag differs, and the kernel panics with a
// tag check fault. Only the first 0x6d0 bytes (last documented field
// task_map_access_flags at +0x6c8) are ever read here: offsets 0..0x6d7,
// i.e. the last 8-byte read starts at +0x6d0.
static const NSUInteger kPMTaskScanBytes = 0x6d8;

- (BOOL)probeAllImageInfo
{
    if (_allImageInfoProbed) return _allImageInfoFound;
    _allImageInfoProbed = YES;
    _allImageInfoFound = NO;
    if (!_attached) return NO;
    CYKernelManager *km = CYKernelManager.shared;
    // The task-struct scan is many reads; only do it while a fast carrier
    // (socket or acknowledged bulk session) is active, never through the slow
    // per-read ANE fallback inside a SpringBoard session.
    if (!krw_uses_socket_carrier() && !krw_kread_bulk_session_active()) {
        [self setError:@"fast read carrier not active; dyld image probe skipped"];
        return NO;
    }
    NSMutableData *slow = [NSMutableData dataWithLength:kPMTaskScanBytes];
    for (NSUInteger off = 0; off < kPMTaskScanBytes; off += 8) {
        uint64_t v = [km kread64Value:_taskAddress + off];
        memcpy((uint8_t *)slow.mutableBytes + off, &v, 8);
    }
    NSData *taskData = slow;
    const uint64_t *vals = (const uint64_t *)taskData.bytes;
    for (NSUInteger off = 0; off + 8 <= kPMTaskScanBytes; off += 8) {
        uint64_t cand = vals[off / 8];
        if (cand < 0x100000000ULL || cand >= 0x0000800000000000ULL) continue;
        if ((cand & 7) != 0) continue;
        if ([self validateDyldInfoAtVA:cand]) {
            _allImageInfoAddr = cand;
            _allImageInfoTaskOffset = (uint32_t)off;
            _allImageInfoFound = YES;
            printf("[PROCMEM] dyld_all_image_infos at task+%#x -> %#llx\n", (unsigned)off, cand);
            return YES;
        }
    }
    return NO;
}

- (NSArray<NSDictionary<NSString *, id> *> *)images
{
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    if (![self probeAllImageInfo]) return out;
    NSData *head = [self readVA:_allImageInfoAddr length:sizeof(struct PMDyldAllImageInfos)];
    if (head.length < sizeof(struct PMDyldAllImageInfos)) return out;
    struct PMDyldAllImageInfos ai;
    memcpy(&ai, head.bytes, sizeof(ai));
    NSUInteger count = ai.infoArrayCount > 2000 ? 2000 : ai.infoArrayCount;
    for (NSUInteger i = 0; i < count; i++) {
        uint64_t entryVA = ai.infoArray + (uint64_t)i * sizeof(struct PMDyldImageInfo);
        NSData *entry = [self readVA:entryVA length:sizeof(struct PMDyldImageInfo)];
        if (entry.length < sizeof(struct PMDyldImageInfo)) break;
        struct PMDyldImageInfo info;
        memcpy(&info, entry.bytes, sizeof(info));
        NSString *path = [self readCString:info.imageFilePath maxLength:512] ?: @"";
        [out addObject:@{ @"name": path.lastPathComponent ?: @"",
                          @"path": path.length ? path : @"?",
                          @"base": @(info.imageLoadAddress) }];
    }
    return out;
}

- (uint64_t)findImageBaseContaining:(NSString *)needle
{
    if (needle.length == 0) return 0;
    for (NSDictionary<NSString *, id> *img in [self images]) {
        NSString *path = img[@"path"];
        if ([path isKindOfClass:NSString.class] &&
            [path rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound) {
            uint64_t base = [img[@"base"] unsignedLongLongValue];
            if ([self looksLikeMachOExecAtVA:base]) return base;
        }
    }
    return 0;
}

@end
