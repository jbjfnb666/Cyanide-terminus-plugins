//
//  sileorepo.h
//  Cyanide
//
//  Built-in port of the SileoJailed repository browser
//  (github.com/jaycetheog081-ux/SileoJailed): browse and search APT/Sileo
//  repositories (Packages / Packages.gz / .bz2 / .xz and dists/stable layouts)
//  as a read-only jailed browser. Package installation is intentionally
//  disabled, exactly like the jailed Sileo build. Sources and parsed package
//  lists live in Cyanide's app container; no bootstrap or root access needed.
//

#ifndef sileorepo_h
#define sileorepo_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CYSileoPackage : NSObject
@property (nonatomic, copy) NSString *packageID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *architecture;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *section;
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, copy) NSString *detail;
@property (nonatomic, copy) NSString *depiction;
@property (nonatomic, copy) NSString *homepage;
@property (nonatomic, copy) NSString *filename;
@property (nonatomic, copy) NSString *icon;
@property (nonatomic, copy) NSString *repoURL;
@property (nonatomic, copy) NSString *repoName;
@property (nonatomic, assign) unsigned long long size;
@end

@interface CYSileoSource : NSObject
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) BOOL builtin;
@property (nonatomic, copy, nullable) NSString *lastError;
@property (nonatomic, assign) NSUInteger packageCount;
@property (nonatomic, assign) BOOL refreshed;
@end

@interface CYSileoBrowser : NSObject

@property (class, nonatomic, readonly) CYSileoBrowser *shared;

// Sources: three built-in Sileo-style repos plus any user-added HTTPS repo.
- (NSArray<CYSileoSource *> *)sources;
- (BOOL)addSourceURL:(NSString *)url name:(NSString *)name error:(NSString * _Nullable * _Nullable)error;
- (void)removeSourceURL:(NSString *)url;

// Blocking network fetch + parse (call off the main thread). Returns YES when
// the repository index was downloaded, decompressed and parsed. On failure
// *error explains why (HTTP status, unsupported compression, invalid index).
- (BOOL)refreshSource:(CYSileoSource *)source error:(NSString * _Nullable * _Nullable)error;

// Cached packages of one source (after a successful refresh) / all sources.
- (NSArray<CYSileoPackage *> *)packagesForSource:(CYSileoSource *)source;
- (NSArray<CYSileoPackage *> *)allPackages;
// Case-insensitive search over package id, name, summary, author, section.
- (NSArray<CYSileoPackage *> *)searchPackages:(NSString *)query;

// Exposed for self-tests: decompress a Packages payload of any supported
// encoding and parse control stanzas.
+ (nullable NSData *)decompressPackagesData:(NSData *)data error:(NSString * _Nullable * _Nullable)error;
+ (NSArray<CYSileoPackage *> *)parsePackagesText:(NSString *)text;

@end

NS_ASSUME_NONNULL_END

#endif /* sileorepo_h */
