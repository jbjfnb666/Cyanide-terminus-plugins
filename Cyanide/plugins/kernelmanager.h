//
//  kernelmanager.h
//  Cyanide
//
//  Built-in port of ios-kernel-manager (github.com/7775747/ios-kernel-manager)
//  onto Cyanide's Terminus kernel R/W session. Covers the project's feature
//  categories:
//    A session/kernel   B processes        C credentials      D sandbox
//    E kernel memory    F injection shell  G modules          H policy profiles
//    I offsets          J write journal    K log
//  Every kernel write goes through the journal (and the read-only switch);
//  nothing here starts or stops the kernel primitive itself.
//

#ifndef kernelmanager_h
#define kernelmanager_h

#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

@interface CYKMProcInfo : NSObject
@property (nonatomic) pid_t pid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint64_t procAddress;
@property (nonatomic) uint64_t taskAddress;
@property (nonatomic) uint64_t ucredAddress;
@property (nonatomic) uint64_t mapAddress;
@property (nonatomic) uint64_t pmapAddress;
@end

@interface CYKMTranslateResult : NSObject
@property (nonatomic) uint64_t va;
@property (nonatomic) uint64_t pa;
@property (nonatomic) uint64_t pteAddress;
@property (nonatomic) uint64_t pteValue;
@property (nonatomic) uint64_t alias;       // PAPT alias = pa + (tte - ttep)
@end

@interface CYKernelManager : NSObject

@property (class, nonatomic, readonly) CYKernelManager *shared;

@property (nonatomic) BOOL readOnly;            // YES = refuse every write
@property (nonatomic, copy) NSString *lastError;

// ---- A: session / kernel status -------------------------------------------
- (NSDictionary<NSString *, id> *)status;
+ (NSArray<NSString *> *)supportedTargets;
// Read-only on-device self-test (kernel header, PID-hash lookup, process
// fields, kernel memory read, pmap translation of our own VA). Returns the
// report text; each line is also logged.
- (NSString *)selfTest;

// ---- B: processes ----------------------------------------------------------
// Enumerates live processes through the kernel PID hash table (the same
// lookup Terminus RemoteCall uses; no allproc list walk, which is unsafe on
// MTE/Terminus kernels). Scans PIDs 1..maxPid.
- (NSArray<CYKMProcInfo *> *)snapshotWithMaxPid:(NSInteger)maxPid
                                       progress:(nullable void (^)(NSInteger pid))progress;
- (nullable CYKMProcInfo *)lookupPid:(pid_t)pid;
- (nullable CYKMProcInfo *)lookupName:(NSString *)name;
- (void)resolveDetails:(CYKMProcInfo *)info;
- (NSString *)commOfProc:(uint64_t)proc;

// ---- Raw kernel memory -----------------------------------------------------
- (BOOL)isKernelPointer:(uint64_t)value;
- (nullable NSData *)kread:(uint64_t)addr size:(size_t)size;
- (uint64_t)kread64Value:(uint64_t)addr;
- (uint32_t)kread32Value:(uint64_t)addr;
- (uint64_t)kreadPtr:(uint64_t)addr;
- (BOOL)kwrite:(NSData *)data to:(uint64_t)addr;
- (BOOL)kwrite64Value:(uint64_t)value to:(uint64_t)addr;
- (BOOL)kwrite32Value:(uint32_t)value to:(uint64_t)addr;
- (NSArray<NSDictionary *> *)journal;        // @{address, length, original NSData}
- (BOOL)rollbackAll;
- (void)clearJournal;

// ---- C: credentials --------------------------------------------------------
- (int32_t)uidOffset;
- (void)setUidOffset:(int32_t)offset;
- (int32_t)labelOffset;
- (void)setLabelOffset:(int32_t)offset;
- (NSArray<NSNumber *> *)uidCandidatesForProc:(CYKMProcInfo *)p;
- (nullable NSData *)dumpUcred:(CYKMProcInfo *)p;
- (BOOL)grantRootTo:(CYKMProcInfo *)p;

// ---- D: sandbox labels -----------------------------------------------------
- (uint64_t)labelOfProc:(CYKMProcInfo *)p;
- (BOOL)copyLabelFromPid:(pid_t)donor toProc:(CYKMProcInfo *)p;
- (BOOL)clearLabelOfProc:(CYKMProcInfo *)p;

// ---- E: kernel memory ------------------------------------------------------
- (nullable CYKMTranslateResult *)translateVA:(uint64_t)va inPmap:(uint64_t)pmap;
- (NSArray<NSNumber *> *)scanPattern:(NSData *)pattern
                                from:(uint64_t)base
                              length:(uint64_t)length
                               limit:(NSUInteger)limit;
- (BOOL)prepareScratch;
- (nullable uint8_t *)mapScratchToPA:(uint64_t)pa;
- (void)unmapScratch;
- (void)releaseScratch;

// ---- F/G: injection shell + modules ----------------------------------------
- (BOOL)injectionAvailable;
- (BOOL)registerInjectionHandler:(BOOL (^)(pid_t pid, NSString *dylibPath, void (^log)(NSString *)))handler;
- (BOOL)injectDylib:(NSString *)path intoPid:(pid_t)pid;
- (NSArray<NSString *> *)modules;

// ---- H: policy profiles ----------------------------------------------------
- (NSArray<NSDictionary<NSString *, id> *> *)profiles;
- (void)upsertProfileName:(NSString *)name grantRoot:(BOOL)grantRoot escapeSandbox:(BOOL)escapeSandbox;
- (void)removeProfileNamed:(NSString *)name;

// ---- K: log -----------------------------------------------------------------
- (void)addLogLine:(NSString *)line;
- (NSArray<NSString *> *)logLines;
- (void)clearLog;

@end

NS_ASSUME_NONNULL_END

#endif /* kernelmanager_h */
