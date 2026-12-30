//
//  procmem.h
//  Cyanide
//
//  Built-in port of yniu6921-Terminus (github.com/yniu6921-cloud/yniu6921-Terminus)
//  onto Cyanide's Terminus kernel R/W session: read any app process's memory
//  through its pmap page tables (PAPT alias), 16 KiB paged buffer I/O, u64 /
//  C-string reads, vm_map main-executable lookup and dyld image base lookup by
//  name (the 老KFD.hpp / paged_io.hpp feature set, with Cyanide's kernel
//  layer replacing the libjailbreak dlsym hooks the original expects).
//

#ifndef procmem_h
#define procmem_h

#import <Foundation/Foundation.h>
#import <stdint.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

@interface CYProcMem : NSObject

@property (class, nonatomic, readonly) CYProcMem *shared;

@property (nonatomic, readonly) pid_t pid;
@property (nonatomic, readonly) uint64_t taskAddress;
@property (nonatomic, readonly) uint64_t mapAddress;
@property (nonatomic, readonly) uint64_t pmapAddress;
@property (nonatomic, readonly) BOOL attached;
@property (nonatomic, copy) NSString *lastError;

// Resolve pid -> proc -> task -> vm_map -> pmap (16 KiB page-table walk base).
- (BOOL)attachPid:(pid_t)pid;
- (void)detach;

// 16 KiB paged reads/writes of a user VA in the attached process. The read
// goes through translateVA -> PAPT alias -> kernel read, so it works for any
// mapped user range of the target. Writes are journaled by CYKernelManager.
- (nullable NSData *)readVA:(uint64_t)va length:(size_t)length;
- (BOOL)writeVA:(uint64_t)va data:(NSData *)data;
- (BOOL)readU64:(uint64_t)va out:(uint64_t *)out;
- (nullable NSString *)readCString:(uint64_t)va maxLength:(size_t)maxLength;

// vm_map entry walk of the attached process (start/end per entry).
- (NSArray<NSDictionary<NSString *, NSNumber *> *> *)mapEntries;
- (BOOL)looksLikeMachOExecAtVA:(uint64_t)va;
// First executable region found in vm_map (老KFD find_main_exe_base_from_vm_map).
- (uint64_t)mainExecutableBase;

// dyld_all_image_infos based image lookup (老KFD read_dyld_header /
// find_image_base_by_name). Returns @{@"name":..., @"base":...} entries.
- (NSArray<NSDictionary<NSString *, id> *> *)images;
- (uint64_t)findImageBaseContaining:(NSString *)needle;

// Diagnostics: the pmap PAPT delta and a given VA's translation.
- (uint64_t)paptDelta;
- (NSDictionary<NSString *, NSNumber *> *)translateVA:(uint64_t)va;

@end

NS_ASSUME_NONNULL_END

#endif /* procmem_h */
