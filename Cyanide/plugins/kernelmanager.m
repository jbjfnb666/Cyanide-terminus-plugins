//
//  kernelmanager.m
//  Cyanide
//
//  Built-in port of ios-kernel-manager (github.com/7775747/ios-kernel-manager,
//  GPL-3.0) onto Cyanide's Terminus kernel R/W session. The original boots its
//  own Terminus instance (krw_init); here the session is Cyanide's
//  (kexploit/kutils/offsets/terminus_backend), and the KM feature set is kept:
//  kernel status + self-test, process enumeration/lookup, credentials,
//  sandbox labels, kernel memory read/write/scan, pmap translation, PTE
//  scratch redirect, module list, injection shell, policy profiles, journal
//  with rollback, and the operation log.
//
//  Safety rails kept from the original: every kernel pointer is range-checked
//  before a read/write, the read-only switch refuses all writes, every write
//  is journaled with its original bytes (rollbackAll), and the process list
//  uses the kernel PID hash table instead of an allproc list walk (which the
//  Terminus/MTE kernels do not allow safely).
//

#import "kernelmanager.h"
#import "../LogTextView.h"
#import "../kexploit/krw.h"
#import "../kexploit/kutils.h"
#import "../kexploit/offsets.h"
#import "../kexploit/kernel_session.h"
#import "../kexploit/terminus_backend.h"
#import "../kexploit/terminus_proc_lookup.h"
#import "../kexploit/xpaci.h"
#import "../TaskRop/VM.h"
#import "../terminus/sources/krw/krw.h"
#import "../terminus/sources/krw/offsets_24a94425.h"

#include <sys/sysctl.h>
#include <sys/mman.h>
#include <unistd.h>
#include <string.h>

@implementation CYKMProcInfo
@end

@implementation CYKMTranslateResult
@end

static NSString * const kKMUidOffsetKey   = @"cykm.uidOffset";
static NSString * const kKMLabelOffsetKey = @"cykm.labelOffset";
static const NSUInteger kKMJournalCap     = 1024;
static const NSUInteger kKMLogCap         = 2000;
static const uint64_t kKMTableMask        = 0x0000FFFFFFFFC000ULL;
static const uint64_t kKMPageMask         = 0x3FFFULL;
static const int kKMLevelShifts[3]        = { 36, 25, 14 };

@interface CYKernelManager () {
    NSMutableArray<NSDictionary *> *_journal;
    NSMutableArray<NSString *> *_log;
    BOOL (^_injectHandler)(pid_t, NSString *, void (^)(NSString *));
    uint8_t *_scratch;
    uint64_t _scratchPTEAddr;
    uint64_t _scratchPTEOrig;
}
@end

@implementation CYKernelManager

+ (instancetype)shared
{
    static CYKernelManager *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [CYKernelManager new]; });
    return shared;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _journal = [NSMutableArray array];
        _log = [NSMutableArray array];
        _lastError = @"";
    }
    return self;
}

#pragma mark - Helpers

static bool km_krw_ready(void)
{
    if (terminus_backend_is_active()) return terminus_backend_is_ready();
    return kernel_session_ready();
}

- (void)setError:(NSString *)message
{
    self.lastError = message ?: @"";
    if (message.length) [self addLogLine:message];
}

static NSString *km_sysctl_string(const char *name)
{
    char buf[64] = {0};
    size_t sz = sizeof(buf);
    if (sysctlbyname(name, buf, &sz, NULL, 0) != 0) return @"?";
    return [NSString stringWithUTF8String:buf] ?: @"?";
}

+ (NSArray<NSString *> *)supportedTargets
{
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    char machine[32] = {0}, build[32] = {0};
    size_t sz = sizeof(machine);
    if (sysctlbyname("hw.machine", machine, &sz, NULL, 0) != 0) return out;
    sz = sizeof(build);
    if (sysctlbyname("kern.osversion", build, &sz, NULL, 0) != 0) return out;
    NSString *current = terminus_backend_profile_name()
        ? [NSString stringWithUTF8String:terminus_backend_profile_name()] : @"";
    [out addObject:[NSString stringWithFormat:@"%@ / %@%@", @(machine), @(build),
                    current.length ? [@"  (active profile: " stringByAppendingString:current] : @""]];
    // The Terminus RemoteCall offset rows are the exact machine/build targets
    // this build carries (see target_profile.m / offsets_24a94425.h).
    NSArray<NSString *> *rows = @[
        @"iPhone12,1 / 24B156", @"iPhone12,3 / 24B156", @"iPhone12,8 / 24A446", @"iPhone12,8 / 24B156",
        @"iPad16,1 / 24B156", @"iPhone15,4 / 24A446", @"iPhone15,5 / 24A446",
        @"iPhone16,1 / 24A446", @"iPhone16,2 / 24A446", @"iPhone17,1 / 24A446",
        @"iPhone17,2 / 24A446", @"iPhone17,3 / 24A446", @"iPhone17,4 / 24A446",
        @"iPhone17,5 / 24A446", @"iPhone18,1 / 24A446", @"iPhone18,2 / 24A446",
        @"iPhone18,3 / 24A446", @"iPhone18,5 / 24A446", @"iPhone19,2 / 24A446",
        @"iPhone19,7 / 24A446", @"iPhone19,4 / 24A94425",
    ];
    [out addObject:@"Terminus RemoteCall target rows:"];
    for (NSString *row in rows) [out addObject:[@"  " stringByAppendingString:row]];
    return out;
}

- (NSDictionary<NSString *, id> *)status
{
    BOOL ready = km_krw_ready();
    uint64_t base = terminus_backend_kernel_base();
    uint64_t slide = terminus_backend_kernel_slide();
    if (ready || terminus_backend_is_active()) {
        KRWInfo info = krw_info();
        if (!base) base = info.kernelBase;
        if (!slide) slide = info.kernelSlide;
    }
    const char *profileC = terminus_backend_profile_name();
    return @{
        @"ready": @(ready),
        @"active": @(terminus_backend_is_active()),
        @"machine": km_sysctl_string("hw.machine"),
        @"build": km_sysctl_string("kern.osversion"),
        @"osversion": km_sysctl_string("kern.osversion"),
        @"profile": profileC ? [NSString stringWithUTF8String:profileC] : @"",
        @"kernelBase": @(base),
        @"kernelSlide": @(slide),
        @"allproc": @(terminus_backend_allproc()),
        @"pidHash": @(terminus_backend_pid_hash_descriptor()),
        @"journalCount": @(_journal.count),
        @"readOnly": @(self.readOnly),
        @"scratchActive": @(_scratch != NULL),
        @"injection": @(_injectHandler != nil),
    };
}

#pragma mark - K: log

- (void)addLogLine:(NSString *)line
{
    if (!line) return;
    @synchronized (_log) {
        [_log addObject:[line copy]];
        if (_log.count > kKMLogCap) [_log removeObjectsInRange:NSMakeRange(0, _log.count - kKMLogCap)];
    }
}

- (NSArray<NSString *> *)logLines
{
    @synchronized (_log) { return [_log copy]; }
}

- (void)clearLog
{
    @synchronized (_log) { [_log removeAllObjects]; }
}

#pragma mark - Pointers + raw memory

- (BOOL)isKernelPointer:(uint64_t)value
{
    if (!value) return NO;
    uint64_t norm = value | 0x0F00000000000000ULL;   // fold an MTE tag nibble
    return (norm >> 48) == 0xFFFFULL;
}

- (uint64_t)kread64Value:(uint64_t)addr
{
    if (!km_krw_ready() || ![self isKernelPointer:addr]) return 0;
    uint64_t v = 0;
    kreadbuf(addr, &v, sizeof(v));
    return v;
}

- (uint32_t)kread32Value:(uint64_t)addr
{
    if (!km_krw_ready() || ![self isKernelPointer:addr]) return 0;
    uint32_t v = 0;
    kreadbuf(addr, &v, sizeof(v));
    return v;
}

- (uint64_t)kreadPtr:(uint64_t)addr
{
    uint64_t raw = [self kread64Value:addr];
    return raw ? kptr_strip(raw) : 0;
}

- (nullable NSData *)kread:(uint64_t)addr size:(size_t)size
{
    if (!km_krw_ready()) { self.lastError = @"kernel R/W is not ready"; return nil; }
    if (size == 0 || size > (16u << 20)) { self.lastError = @"invalid read size"; return nil; }
    if (![self isKernelPointer:addr] || addr + size - 1 < addr ||
        ![self isKernelPointer:addr + size - 1]) {
        self.lastError = [NSString stringWithFormat:@"not a kernel address: %#llx", addr];
        return nil;
    }
    NSMutableData *d = [NSMutableData dataWithLength:size];
    krw_op_error_clear();
    kreadbuf(addr, d.mutableBytes, size);
    if (krw_op_error()) {
        self.lastError = [NSString stringWithFormat:@"kread failed at %#llx (%zu bytes)", addr, size];
        return nil;
    }
    return d;
}

- (BOOL)kwrite:(NSData *)data to:(uint64_t)addr
{
    if (!km_krw_ready()) { self.lastError = @"kernel R/W is not ready"; return NO; }
    if (self.readOnly) { self.lastError = @"read-only mode is on"; return NO; }
    if (data.length == 0 || data.length > 0x10000) { self.lastError = @"invalid write size"; return NO; }
    if (![self isKernelPointer:addr] || addr + data.length - 1 < addr ||
        ![self isKernelPointer:addr + data.length - 1]) {
        self.lastError = [NSString stringWithFormat:@"not a kernel address: %#llx", addr];
        return NO;
    }
    NSData *old = [self kread:addr size:data.length];
    if (!old) return NO;

    krw_op_error_clear();
    kwritebuf(addr, data.bytes, data.length);
    if (krw_op_error()) {
        self.lastError = [NSString stringWithFormat:@"kwrite failed at %#llx (%lu bytes)",
                          addr, (unsigned long)data.length];
        return NO;
    }
    // Read back: the write is only reported as done when the bytes landed.
    NSMutableData *back = [NSMutableData dataWithLength:data.length];
    krw_op_error_clear();
    kreadbuf(addr, back.mutableBytes, data.length);
    if (krw_op_error() || memcmp(back.bytes, data.bytes, data.length) != 0) {
        self.lastError = [NSString stringWithFormat:@"kwrite readback mismatch at %#llx", addr];
        return NO;
    }
    [_journal addObject:@{ @"address": @(addr), @"length": @(data.length), @"original": old }];
    if (_journal.count > kKMJournalCap) [_journal removeObjectAtIndex:0];
    return YES;
}

- (BOOL)kwrite64Value:(uint64_t)value to:(uint64_t)addr
{
    return [self kwrite:[NSData dataWithBytes:&value length:sizeof(value)] to:addr];
}

- (BOOL)kwrite32Value:(uint32_t)value to:(uint64_t)addr
{
    return [self kwrite:[NSData dataWithBytes:&value length:sizeof(value)] to:addr];
}

- (NSArray<NSDictionary *> *)journal
{
    return [_journal copy];
}

- (void)clearJournal
{
    [_journal removeAllObjects];
}

- (BOOL)rollbackAll
{
    if (!km_krw_ready()) { self.lastError = @"kernel R/W is not ready"; return NO; }
    if (self.readOnly) { self.lastError = @"read-only mode is on"; return NO; }
    BOOL allOK = YES;
    for (NSDictionary *e in [_journal reverseObjectEnumerator]) {
        uint64_t addr = [e[@"address"] unsignedLongLongValue];
        NSData *orig = e[@"original"];
        if (!orig.length) continue;
        krw_op_error_clear();
        kwritebuf(addr, orig.bytes, orig.length);
        if (krw_op_error()) {
            allOK = NO;
            [self addLogLine:[NSString stringWithFormat:@"rollback %#llx/%lu failed",
                              addr, (unsigned long)orig.length]];
        }
    }
    [_journal removeAllObjects];
    [self addLogLine:allOK ? @"rollbackAll: OK" : @"rollbackAll: partial failure"];
    return allOK;
}

#pragma mark - B: processes (PID hash table)

typedef struct {
    bool descriptorReady;
    uint64_t table;
    uint64_t mask;
    uint32_t pidOffset;
} KMPidHashCache;

static KMPidHashCache gPIDHash;

static bool km_hash_read(uint64_t address, void *out, size_t size)
{
    return terminus_backend_read(address, out, size) == 0;
}

static bool km_hash_ptr_valid(uint64_t address)
{
    return address && ((address | 0x0F00000000000000ULL) >> 48) == 0xFFFFULL;
}

static uint64_t km_hash_pointer(uint64_t raw)
{
    return kptr_strip(raw);
}

static BOOL km_pid_hash_prepare(void)
{
    @synchronized ([CYKernelManager class]) {
        if (gPIDHash.descriptorReady) return YES;
        uint64_t descriptorAddress = terminus_backend_pid_hash_descriptor();
        if (!descriptorAddress || !km_hash_ptr_valid(descriptorAddress)) return NO;
        uint64_t descriptor = 0;
        if (!km_hash_read(descriptorAddress, &descriptor, sizeof(descriptor))) return NO;
        unsigned shift = (unsigned)((descriptor >> 48) & 0xff);
        if (shift < 32 || shift > 61) return NO;
        uint64_t table = km_hash_pointer(descriptor | 0x00FF000000000000ULL);
        if (!km_hash_ptr_valid(table) || (table & 7)) return NO;
        gPIDHash.mask = UINT64_MAX >> shift;
        gPIDHash.table = table;
        gPIDHash.pidOffset = off_proc_p_pid;
        gPIDHash.descriptorReady = true;
        return YES;
    }
}

static uint64_t km_proc_from_pid_hash(uint32_t pid)
{
    if (pid == 0 || !km_pid_hash_prepare()) return 0;
    uint64_t table = gPIDHash.table, mask = gPIDHash.mask;
    uint32_t pidOffset = gPIDHash.pidOffset;
    uint64_t index = terminus_pid_hash(pid) & mask;
    uint64_t raw = 0;
    if (!km_hash_read(table + index * 8, &raw, sizeof(raw))) return 0;
    for (unsigned i = 0; raw && i < TERMINUS_PROC_HASH_MAX_CHAIN; i++) {
        uint64_t link = km_hash_pointer(raw);
        if (!km_hash_ptr_valid(link) || (link & 7)) return 0;
        uint64_t proc = link - TERMINUS_PROC_PID_HASH_LINK;
        uint32_t found = 0;
        if (!km_hash_ptr_valid(proc) || !km_hash_read(proc + pidOffset, &found, sizeof(found))) return 0;
        if (found == pid) return proc;
        if (!km_hash_read(link, &raw, sizeof(raw))) return 0;
    }
    return 0;
}

- (NSString *)commOfProc:(uint64_t)proc
{
    if (![self isKernelPointer:proc] || !off_proc_p_name) return @"?";
    char buf[33] = {0};
    krw_op_error_clear();
    kreadbuf(proc + off_proc_p_name, buf, 32);
    if (krw_op_error()) return @"?";
    buf[32] = 0;
    NSString *s = [NSString stringWithUTF8String:buf];
    return s.length ? s : @"?";
}

- (void)fillInfo:(CYKMProcInfo *)info proc:(uint64_t)proc
{
    info.procAddress = proc;
    info.pid = (pid_t)[self kread32Value:proc + off_proc_p_pid];
    info.name = [self commOfProc:proc];
}

- (nullable CYKMProcInfo *)lookupPid:(pid_t)pid
{
    if (pid <= 0 || !km_krw_ready()) return nil;
    uint64_t proc = km_proc_from_pid_hash((uint32_t)pid);
    if (!proc) return nil;
    CYKMProcInfo *info = [CYKMProcInfo new];
    [self fillInfo:info proc:proc];
    if (info.pid != pid) return nil;
    return info;
}

- (nullable CYKMProcInfo *)lookupName:(NSString *)name
{
    if (name.length == 0 || !km_krw_ready()) return nil;
    // Prefer the live RemoteCall target (PID-hash lookup, no allproc walk):
    // it is the process RemoteCall sessions actually address.
    pid_t sessionPid = (pid_t)remote_call_current_pid();
    if (sessionPid > 1) {
        CYKMProcInfo *cand = [self lookupPid:sessionPid];
        if (cand && [cand.name isEqualToString:name]) return cand;
    }
    uint64_t proc = proc_find_by_name(name.UTF8String);
    if (!proc) return nil;
    CYKMProcInfo *info = [CYKMProcInfo new];
    [self fillInfo:info proc:proc];
    return info;
}

- (NSArray<CYKMProcInfo *> *)snapshotWithMaxPid:(NSInteger)maxPid
                                       progress:(void (^)(NSInteger pid))progress
{
    NSMutableArray<CYKMProcInfo *> *out = [NSMutableArray array];
    if (!km_krw_ready()) { self.lastError = @"kernel R/W is not ready"; return out; }
    if (maxPid < 16) maxPid = 16;
    if (maxPid > 2048) maxPid = 2048;
    BOOL canHash = km_pid_hash_prepare();
    BOOL batched = krw_batch_begin();
    for (NSInteger pid = 1; pid <= maxPid; pid++) {
        uint64_t proc = canHash ? km_proc_from_pid_hash((uint32_t)pid)
                                : (proc_find((pid_t)pid));
        if (proc && [self isKernelPointer:proc]) {
            uint32_t foundPid = [self kread32Value:proc + off_proc_p_pid];
            if (foundPid == (uint32_t)pid) {
                CYKMProcInfo *info = [CYKMProcInfo new];
                info.procAddress = proc;
                info.pid = (pid_t)pid;
                info.name = [self commOfProc:proc];
                [out addObject:info];
            }
        }
        if (progress && (pid % 32) == 0) progress(pid);
    }
    if (batched) krw_batch_end();
    return out;
}

- (void)resolveDetails:(CYKMProcInfo *)info
{
    if (!info || !info.procAddress || !km_krw_ready()) return;
    uint64_t proc = info.procAddress;
    uint64_t p_ro = [self kreadPtr:proc + off_proc_p_proc_ro];
    if ([self isKernelPointer:p_ro]) {
        if (off_proc_ro_pr_task) info.taskAddress = [self kreadPtr:p_ro + off_proc_ro_pr_task];
        if (!info.taskAddress) info.taskAddress = proc_task(proc);
        if (off_proc_ro_p_ucred) info.ucredAddress = [self kreadPtr:p_ro + off_proc_ro_p_ucred];
    }
    if ([self isKernelPointer:info.taskAddress]) {
        info.mapAddress = task_get_vm_map(info.taskAddress);
    }
    if ([self isKernelPointer:info.mapAddress]) {
        const KRWDuoRemoteCallOffsets *duo = KRWDuoRemoteCallOffsetsForCurrentTarget();
        uint32_t pmapOff = (duo && duo->vm_map_pmap) ? duo->vm_map_pmap : 0x58;
        info.pmapAddress = [self kreadPtr:info.mapAddress + pmapOff];
    }
}

#pragma mark - C: credentials

- (int32_t)uidOffset
{
    NSNumber *n = [[NSUserDefaults standardUserDefaults] objectForKey:kKMUidOffsetKey];
    return n ? n.intValue : -1;
}

- (void)setUidOffset:(int32_t)offset
{
    [[NSUserDefaults standardUserDefaults] setInteger:offset forKey:kKMUidOffsetKey];
    [self addLogLine:[NSString stringWithFormat:@"uidOffset = %d", offset]];
}

- (int32_t)labelOffset
{
    NSNumber *n = [[NSUserDefaults standardUserDefaults] objectForKey:kKMLabelOffsetKey];
    return n ? n.intValue : 0x78;   // ucred_cr_label on all documented iOS 27 rows
}

- (void)setLabelOffset:(int32_t)offset
{
    [[NSUserDefaults standardUserDefaults] setInteger:offset forKey:kKMLabelOffsetKey];
    [self addLogLine:[NSString stringWithFormat:@"labelOffset = %d", offset]];
}

- (NSArray<NSNumber *> *)uidCandidatesForProc:(CYKMProcInfo *)p
{
    NSMutableArray<NSNumber *> *out = [NSMutableArray array];
    if (![self isKernelPointer:p.ucredAddress]) return out;
    NSData *d = [self kread:p.ucredAddress size:0x100];
    if (d.length < 0x20) return out;
    const uint32_t *w = (const uint32_t *)d.bytes;
    NSUInteger n = d.length / 4;
    // cr_uid / cr_ruid / cr_svuid are three consecutive equal u32 values.
    for (NSUInteger i = 0; i + 2 < n; i++) {
        if (w[i] != 0 && w[i] == w[i + 1] && w[i] == w[i + 2]) [out addObject:@(i * 4)];
    }
    return out;
}

- (nullable NSData *)dumpUcred:(CYKMProcInfo *)p
{
    if (![self isKernelPointer:p.ucredAddress]) {
        self.lastError = @"ucred address is 0 (resolve the process first)";
        return nil;
    }
    return [self kread:p.ucredAddress size:0x100];
}

- (BOOL)grantRootTo:(CYKMProcInfo *)p
{
    if (!km_krw_ready()) { self.lastError = @"kernel R/W is not ready"; return NO; }
    if (![self isKernelPointer:p.ucredAddress]) { self.lastError = @"invalid ucred address"; return NO; }
    int32_t off = [self uidOffset];
    if (off < 0) { self.lastError = @"no uid offset saved yet: scan the ucred candidates first"; return NO; }
    uint32_t zero = 0;
    NSData *z = [NSData dataWithBytes:&zero length:sizeof(zero)];
    if (![self kwrite:z to:p.ucredAddress + (uint32_t)off]) return NO;
    if (![self kwrite:z to:p.ucredAddress + (uint32_t)off + 4]) return NO;
    if (![self kwrite:z to:p.ucredAddress + (uint32_t)off + 8]) return NO;
    [self addLogLine:[NSString stringWithFormat:@"grantRoot pid=%d ucred=%#llx uidOff=%d",
                      p.pid, p.ucredAddress, off]];
    return YES;
}

#pragma mark - D: sandbox labels

- (uint64_t)labelOfProc:(CYKMProcInfo *)p
{
    int32_t off = [self labelOffset];
    if (off < 0 || ![self isKernelPointer:p.ucredAddress]) return 0;
    return [self kreadPtr:p.ucredAddress + (uint32_t)off];
}

- (BOOL)copyLabelFromPid:(pid_t)donor toProc:(CYKMProcInfo *)p
{
    if (!km_krw_ready()) { self.lastError = @"kernel R/W is not ready"; return NO; }
    int32_t off = [self labelOffset];
    if (off < 0) { self.lastError = @"no label offset"; return NO; }
    CYKMProcInfo *d = [self lookupPid:donor];
    if (!d) { self.lastError = [NSString stringWithFormat:@"donor pid %d does not exist", donor]; return NO; }
    [self resolveDetails:d];
    [self resolveDetails:p];
    uint64_t label = [self labelOfProc:d];
    if (![self isKernelPointer:label]) { self.lastError = @"donor label is not a kernel pointer"; return NO; }
    if (![self isKernelPointer:p.ucredAddress]) { self.lastError = @"target ucred address invalid"; return NO; }
    if (![self kwrite64Value:label to:p.ucredAddress + (uint32_t)off]) return NO;
    [self addLogLine:[NSString stringWithFormat:@"copyLabel pid=%d <- donor %d label=%#llx",
                      p.pid, donor, label]];
    return YES;
}

- (BOOL)clearLabelOfProc:(CYKMProcInfo *)p
{
    if (!km_krw_ready()) { self.lastError = @"kernel R/W is not ready"; return NO; }
    int32_t off = [self labelOffset];
    if (off < 0 || ![self isKernelPointer:p.ucredAddress]) { self.lastError = @"invalid ucred address"; return NO; }
    if (![self kwrite64Value:0 to:p.ucredAddress + (uint32_t)off]) return NO;
    [self addLogLine:[NSString stringWithFormat:@"clearLabel pid=%d", p.pid]];
    return YES;
}

#pragma mark - E: kernel memory

- (nullable CYKMTranslateResult *)translateVA:(uint64_t)va inPmap:(uint64_t)pmap
{
    if (!km_krw_ready() || ![self isKernelPointer:pmap]) return nil;
    uint64_t root = [self kread64Value:pmap + 0x0];    // pmap->tte
    uint64_t rootpa = [self kread64Value:pmap + 0x8];  // pmap->ttep
    if (!root || !rootpa || root <= rootpa) return nil;
    uint64_t delta = root - rootpa;                    // PAPT linear-map delta
    if (![self isKernelPointer:delta]) return nil;

    uint64_t table = root;
    for (int lv = 0; lv < 3; lv++) {
        uint64_t idx = (va >> kKMLevelShifts[lv]) & 0x7FF;
        uint64_t entryAddr = table + idx * 8;
        if (![self isKernelPointer:entryAddr]) return nil;
        uint64_t e = [self kread64Value:entryAddr];
        if ((e & 3) != 3) return nil;                  // invalid or block descriptor
        uint64_t nextPa = e & kKMTableMask;
        if (lv == 2) {
            CYKMTranslateResult *r = [CYKMTranslateResult new];
            r.va = va;
            r.pa = nextPa | (va & kKMPageMask);
            r.pteAddress = entryAddr;
            r.pteValue = e;
            r.alias = r.pa + delta;
            return r;
        }
        if (!nextPa) return nil;
        table = nextPa + delta;
        if (![self isKernelPointer:table]) return nil;
    }
    return nil;
}

- (NSArray<NSNumber *> *)scanPattern:(NSData *)pattern
                                from:(uint64_t)base
                              length:(uint64_t)length
                               limit:(NSUInteger)limit
{
    NSMutableArray<NSNumber *> *out = [NSMutableArray array];
    if (!km_krw_ready() || pattern.length == 0 || length < pattern.length) return out;
    const uint64_t chunk = 1ULL << 16;   // 64 KiB per pass; kread is 8 bytes/op on ANE
    uint64_t end = base + length;
    for (uint64_t a = base; a + pattern.length <= end; a += chunk) {
        uint64_t n = chunk + pattern.length - 1;
        if (n > end - a) n = end - a;
        NSData *d = [self kread:a size:(size_t)n];
        if (!d) continue;
        NSRange s = [d rangeOfData:pattern options:0 range:NSMakeRange(0, d.length)];
        while (s.location != NSNotFound) {
            [out addObject:@(a + (uint64_t)s.location)];
            if (out.count >= limit) return out;
            NSUInteger start = s.location + 1;
            if (start >= d.length) break;
            s = [d rangeOfData:pattern options:0 range:NSMakeRange(start, d.length - start)];
        }
    }
    return out;
}

- (BOOL)prepareScratch
{
    if (_scratch) return YES;
    if (!km_krw_ready()) { self.lastError = @"kernel R/W is not ready"; return NO; }
    void *p = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) { self.lastError = @"mmap failed"; return NO; }
    memset(p, 0, 0x4000);
    CYKMProcInfo *me = [self lookupPid:getpid()];
    if (!me) { self.lastError = @"self process not found"; munmap(p, 0x4000); return NO; }
    [self resolveDetails:me];
    if (![self isKernelPointer:me.pmapAddress]) {
        self.lastError = @"self pmap not resolved"; munmap(p, 0x4000); return NO;
    }
    CYKMTranslateResult *t = [self translateVA:(uint64_t)p inPmap:me.pmapAddress];
    if (!t) { self.lastError = @"scratch page-table translation failed"; munmap(p, 0x4000); return NO; }
    _scratch = (uint8_t *)p;
    _scratchPTEAddr = t.pteAddress;
    _scratchPTEOrig = t.pteValue;
    [self addLogLine:[NSString stringWithFormat:@"scratch %p pte=%#llx val=%#llx", p, _scratchPTEAddr, _scratchPTEOrig]];
    return YES;
}

- (nullable uint8_t *)mapScratchToPA:(uint64_t)pa
{
    if (!_scratch) return NULL;
    uint64_t nv = (_scratchPTEOrig & ~kKMTableMask) | (pa & kKMTableMask);
    if (![self kwrite64Value:nv to:_scratchPTEAddr]) return NULL;
    mprotect(_scratch, 0x4000, PROT_READ);
    mprotect(_scratch, 0x4000, PROT_READ | PROT_WRITE);
    return _scratch;
}

- (void)unmapScratch
{
    if (!_scratch) return;
    (void)[self kwrite64Value:_scratchPTEOrig to:_scratchPTEAddr];
    mprotect(_scratch, 0x4000, PROT_READ | PROT_WRITE);
}

- (void)releaseScratch
{
    if (!_scratch) return;
    [self unmapScratch];
    munmap(_scratch, 0x4000);
    _scratch = NULL;
}

#pragma mark - F/G: injection shell + modules

- (BOOL)injectionAvailable { return _injectHandler != nil; }

- (BOOL)registerInjectionHandler:(BOOL (^)(pid_t, NSString *, void (^)(NSString *)))handler
{
    _injectHandler = [handler copy];
    [self addLogLine:_injectHandler ? @"inject handler registered" : @"inject handler cleared"];
    return _injectHandler != nil;
}

- (BOOL)injectDylib:(NSString *)path intoPid:(pid_t)pid
{
    if (!_injectHandler) { self.lastError = @"inject handler not registered"; return NO; }
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        self.lastError = [NSString stringWithFormat:@"file does not exist: %@", path];
        return NO;
    }
    __weak typeof(self) weakSelf = self;
    BOOL ok = _injectHandler(pid, path, ^(NSString *message) {
        [weakSelf addLogLine:[NSString stringWithFormat:@"[inject] %@", message ?: @""]];
    });
    [self addLogLine:[NSString stringWithFormat:@"inject %@ -> pid %d : %@", path, pid, ok ? @"OK" : @"FAIL"]];
    return ok;
}

- (NSArray<NSString *> *)modules
{
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Modules"];
    NSArray<NSString *> *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *n in items) {
        if ([n.pathExtension.lowercaseString isEqualToString:@"dylib"]) [out addObject:n];
    }
    [out sortUsingSelector:@selector(compare:)];
    return out;
}

#pragma mark - H: policy profiles

static NSString *km_profiles_path(void)
{
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/KernelManager"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"profiles.json"];
}

- (NSArray<NSDictionary<NSString *, id> *> *)profiles
{
    NSData *d = [NSData dataWithContentsOfFile:km_profiles_path()];
    if (!d) return @[];
    id json = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    return [json isKindOfClass:NSArray.class] ? (NSArray *)json : @[];
}

- (void)writeProfiles:(NSArray *)list
{
    NSData *d = [NSJSONSerialization dataWithJSONObject:list options:NSJSONWritingPrettyPrinted error:nil];
    [d writeToFile:km_profiles_path() atomically:YES];
}

- (void)upsertProfileName:(NSString *)name grantRoot:(BOOL)grantRoot escapeSandbox:(BOOL)escapeSandbox
{
    if (name.length == 0) return;
    NSMutableArray *list = [[self profiles] mutableCopy] ?: [NSMutableArray array];
    NSDictionary *entry = @{ @"processName": name, @"grantRoot": @(grantRoot), @"escapeSandbox": @(escapeSandbox) };
    BOOL found = NO;
    for (NSUInteger i = 0; i < list.count; i++) {
        if ([list[i] isKindOfClass:NSDictionary.class] && [list[i][@"processName"] isEqual:name]) {
            list[i] = entry; found = YES; break;
        }
    }
    if (!found) [list addObject:entry];
    [self writeProfiles:list];
}

- (void)removeProfileNamed:(NSString *)name
{
    NSMutableArray *list = [[self profiles] mutableCopy] ?: [NSMutableArray array];
    NSIndexSet *idx = [list indexesOfObjectsPassingTest:^BOOL(id obj, NSUInteger i, BOOL *stop) {
        return [obj isKindOfClass:NSDictionary.class] && [obj[@"processName"] isEqual:name];
    }];
    [list removeObjectsAtIndexes:idx];
    [self writeProfiles:list];
}

#pragma mark - Self-test

- (NSString *)selfTest
{
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    void (^add)(NSString *, ...) = ^(NSString *fmt, ...) {
        va_list ap;
        va_start(ap, fmt);
        NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
        va_end(ap);
        [lines addObject:line];
        printf("[KM] %s\n", line.UTF8String);
    };
    add(@"Kernel Manager self-test (read-only)");
    NSDictionary *st = [self status];
    add(@"target: %@ / %@  profile=%@  ready=%d", st[@"machine"], st[@"build"], st[@"profile"], [st[@"ready"] boolValue]);
    add(@"kernel base=%#llx slide=%#llx allproc=%#llx pidHash=%#llx",
        [st[@"kernelBase"] unsignedLongLongValue], [st[@"kernelSlide"] unsignedLongLongValue],
        [st[@"allproc"] unsignedLongLongValue], [st[@"pidHash"] unsignedLongLongValue]);
    if (!km_krw_ready()) { add(@"FAIL: kernel R/W is not ready"); return [lines componentsJoinedByString:@"\n"]; }

    // 1) kernel header probe
    uint64_t base = [st[@"kernelBase"] unsignedLongLongValue];
    uint64_t magic = [self kread64Value:base];
    add(@"%@ kernel header magic=%#llx (expect 0x100000cfeedfacf)", magic == 0x100000cfeedfacfULL ? @"PASS" : @"FAIL", magic);

    // 2) PID hash lookup: self + SpringBoard
    uint64_t selfProc = km_proc_from_pid_hash((uint32_t)getpid());
    uint32_t selfPidRead = selfProc ? [self kread32Value:selfProc + off_proc_p_pid] : 0;
    add(@"%@ pid-hash self pid=%d proc=%#llx readPid=%u comm=%s",
        (selfProc && selfPidRead == (uint32_t)getpid()) ? @"PASS" : @"FAIL",
        getpid(), selfProc, selfPidRead, selfProc ? [self commOfProc:selfProc].UTF8String : "?");
    pid_t targetPid = (pid_t)remote_call_current_pid();
    if (targetPid <= 1) targetPid = 37;
    CYKMProcInfo *sb = [self lookupPid:targetPid];
    add(@"%@ target process lookup (PID hash): %@", sb ? @"PASS" : @"FAIL",
        sb ? [NSString stringWithFormat:@"pid=%d proc=%#llx comm=%@", sb.pid, sb.procAddress, sb.name] : @"not found");

    // 3) process details of self: task / map / pmap
    CYKMProcInfo *me = [self lookupPid:getpid()];
    if (me) {
        [self resolveDetails:me];
        add(@"%@ self details proc=%#llx task=%#llx map=%#llx pmap=%#llx ucred=%#llx",
            ([self isKernelPointer:me.taskAddress] && [self isKernelPointer:me.mapAddress] &&
             [self isKernelPointer:me.pmapAddress]) ? @"PASS" : @"FAIL",
            me.procAddress, me.taskAddress, me.mapAddress, me.pmapAddress, me.ucredAddress);
        add(@"INFO self comm=%@", me.name);

        // 4) pmap translation of a local page. Pure address computation: on
        // SPTM/MTE kernels PAPT mappings are per-pmap, so the computed
        // (pa + delta) alias is NOT read here (an unmapped alias read panics
        // the kernel in copy_validate_kernel_addr).
        uint8_t *page = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (page != MAP_FAILED) {
            for (int i = 0; i < 0x40; i++) page[i] = (uint8_t)(0xA0 + i);
            CYKMTranslateResult *t = [self translateVA:(uint64_t)page inPmap:me.pmapAddress];
            BOOL innerOK = NO;
            if (t) {
                // Cross-check without touching the alias: the inputs are
                // mapped in our own address space, so verify the walk's
                // structural invariants (16 KiB alignment, present bits,
                // page offset preserved, kernel-shaped alias).
                innerOK = ((t.pa & kKMPageMask) == ((uint64_t)page & kKMPageMask)) &&
                          ((t.pteValue & 3) == 3) &&
                          [self isKernelPointer:t.pteAddress] &&
                          [self isKernelPointer:t.alias];
                add(@"%@ pmap translate va=%#llx -> pa=%#llx pte=%#llx (pure walk%@)",
                    innerOK ? @"PASS" : @"FAIL", t.va, t.pa, t.pteAddress,
                    innerOK ? @", invariants ok" : @", invariant mismatch");
            } else {
                add(@"FAIL pmap translation of local page (pmap=%#llx)", me.pmapAddress);
            }
            munmap(page, 0x4000);
        }

        // 5) ucred read (read-only): dump first bytes + uid candidates
        if ([self isKernelPointer:me.ucredAddress]) {
            NSData *u = [self dumpUcred:me];
            NSArray<NSNumber *> *cands = [self uidCandidatesForProc:me];
            add(@"%@ ucred read %lu bytes, uid candidates=%ld, labelOffset=%d",
                u.length == 0x100 ? @"PASS" : @"FAIL", (unsigned long)u.length,
                (long)cands.count, [self labelOffset]);
        } else {
            add(@"SKIP ucred not resolved");
        }
    } else {
        add(@"FAIL self process lookup");
    }

    // 6) kernel text read (32 bytes at base+0x1000)
    NSData *text = [self kread:base + 0x1000 size:32];
    add(@"%@ kernel text read %lu bytes", text.length == 32 ? @"PASS" : @"FAIL", (unsigned long)text.length);

    // 7) journal sanity (no writes were made)
    add(@"INFO journal entries=%lu readOnly=%d", (unsigned long)_journal.count, self.readOnly ? 1 : 0);
    return [lines componentsJoinedByString:@"\n"];
}

@end
