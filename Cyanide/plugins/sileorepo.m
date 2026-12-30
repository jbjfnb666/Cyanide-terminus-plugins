//
//  sileorepo.m
//  Cyanide
//
//  Jailed Sileo-style repository browser (read-only). Fetches APT indexes
//  (flat Packages / Packages.gz / Packages.bz2 and the
//  dists/stable/main/binary-iphoneos-arm64 layout) over HTTPS, decompresses
//  them with zlib / libbz2, and parses the control stanzas. No
//  package installation, no bootstrap, no files outside Cyanide's container.
//

#import "sileorepo.h"
#import "../LogTextView.h"
#import <zlib.h>
#import <bzlib.h>

static NSString * const kSileoCustomSourcesKey = @"SileoJailedCustomSources";
static const NSUInteger kSileoMaxIndexBytes    = 48u << 20;   // decompressed cap
static const NSUInteger kSileoMaxDownloadBytes = 24u << 20;

@implementation CYSileoPackage
@end

@implementation CYSileoSource
@end

@interface CYSileoBrowser ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<CYSileoPackage *> *> *cache;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *errors;
@end

@implementation CYSileoBrowser

+ (instancetype)shared
{
    static CYSileoBrowser *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [CYSileoBrowser new]; });
    return shared;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _cache = [NSMutableDictionary dictionary];
        _errors = [NSMutableDictionary dictionary];
    }
    return self;
}

#pragma mark - Sources

- (NSArray<NSDictionary<NSString *, NSString *> *> *)builtinSourceDefs
{
    // The repositories SileoJailed's RepoManager seeds for a jailed install.
    return @[
        @{ @"url": @"https://havoc.app/",             @"name": @"Havoc" },
        @{ @"url": @"https://repo.chariz.com/",       @"name": @"Chariz" },
        @{ @"url": @"https://repo.getsileo.app/",     @"name": @"Sileo Repo" },
    ];
}

static NSString *sileo_normalize_url(NSString *url)
{
    NSString *u = [url stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (u.length == 0) return @"";
    NSURLComponents *c = [NSURLComponents componentsWithString:u];
    if (!c || !c.scheme || !c.host) return @"";
    if (![c.scheme.lowercaseString isEqualToString:@"https"]) return @"";
    if (c.path.length == 0) c.path = @"/";
    if (![c.path hasSuffix:@"/"]) c.path = [c.path stringByAppendingString:@"/"];
    c.query = nil;
    c.fragment = nil;
    return c.string ?: @"";
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)customSourceDefs
{
    id raw = [[NSUserDefaults standardUserDefaults] objectForKey:kSileoCustomSourcesKey];
    if (![raw isKindOfClass:NSArray.class]) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (id item in (NSArray *)raw) {
        if ([item isKindOfClass:NSDictionary.class] &&
            [item[@"url"] isKindOfClass:NSString.class] && [item[@"name"] isKindOfClass:NSString.class]) {
            [out addObject:item];
        }
    }
    return out;
}

- (NSArray<CYSileoSource *> *)sources
{
    NSMutableArray<CYSileoSource *> *out = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *def in [self builtinSourceDefs]) {
        CYSileoSource *s = [CYSileoSource new];
        s.url = def[@"url"];
        s.name = def[@"name"];
        s.builtin = YES;
        NSArray<CYSileoPackage *> *cached = self.cache[s.url];
        s.packageCount = cached.count;
        s.refreshed = cached != nil;
        s.lastError = self.errors[s.url];
        [out addObject:s];
    }
    for (NSDictionary<NSString *, NSString *> *def in [self customSourceDefs]) {
        CYSileoSource *s = [CYSileoSource new];
        s.url = def[@"url"];
        s.name = def[@"name"];
        s.builtin = NO;
        NSArray<CYSileoPackage *> *cached = self.cache[s.url];
        s.packageCount = cached.count;
        s.refreshed = cached != nil;
        s.lastError = self.errors[s.url];
        [out addObject:s];
    }
    return out;
}

- (BOOL)addSourceURL:(NSString *)url name:(NSString *)name error:(NSString * _Nullable * _Nullable)error
{
    NSString *normalized = sileo_normalize_url(url ?: @"");
    if (normalized.length == 0) {
        if (error) *error = @"Repository URL must be a valid HTTPS URL.";
        return NO;
    }
    for (NSDictionary *def in [self builtinSourceDefs]) {
        if ([def[@"url"] isEqualToString:normalized]) {
            if (error) *error = @"That repository is already a built-in source.";
            return NO;
        }
    }
    NSMutableArray *custom = [[self customSourceDefs] mutableCopy];
    for (NSDictionary *def in custom) {
        if ([def[@"url"] isEqualToString:normalized]) {
            if (error) *error = @"That repository is already in the sources list.";
            return NO;
        }
    }
    NSString *display = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (display.length == 0) display = [NSURL URLWithString:normalized].host ?: normalized;
    [custom addObject:@{ @"url": normalized, @"name": display }];
    [[NSUserDefaults standardUserDefaults] setObject:custom forKey:kSileoCustomSourcesKey];
    return YES;
}

- (void)removeSourceURL:(NSString *)url
{
    NSString *normalized = sileo_normalize_url(url ?: @"");
    NSMutableArray *custom = [[self customSourceDefs] mutableCopy];
    NSIndexSet *idx = [custom indexesOfObjectsPassingTest:^BOOL(id obj, NSUInteger i, BOOL *stop) {
        return [obj isKindOfClass:NSDictionary.class] && [obj[@"url"] isEqual:normalized];
    }];
    [custom removeObjectsAtIndexes:idx];
    [[NSUserDefaults standardUserDefaults] setObject:custom forKey:kSileoCustomSourcesKey];
    [self.cache removeObjectForKey:normalized];
    [self.errors removeObjectForKey:normalized];
}

#pragma mark - Decompression

static NSData *sileo_gunzip(NSData *data)
{
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    if (inflateInit2(&strm, 15 + 32) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData data];
    uint8_t buf[32768];
    strm.next_in = (Bytef *)data.bytes;
    strm.avail_in = (uInt)MIN(data.length, (NSUInteger)UINT_MAX);
    int status = Z_OK;
    while (status == Z_OK) {
        strm.next_out = buf;
        strm.avail_out = sizeof(buf);
        status = inflate(&strm, Z_NO_FLUSH);
        if (status != Z_OK && status != Z_STREAM_END) break;
        size_t have = sizeof(buf) - strm.avail_out;
        if (have) [out appendBytes:buf length:have];
        if (out.length > kSileoMaxIndexBytes) break;
        if (strm.avail_in == 0 && status != Z_STREAM_END) {
            // All input consumed and no stream end: truncated/corrupt gzip.
            status = Z_DATA_ERROR;
            break;
        }
    }
    inflateEnd(&strm);
    if (status != Z_STREAM_END && status != Z_OK) return nil;
    if (out.length == 0) return nil;
    return out;
}

static NSData *sileo_bunzip2(NSData *data)
{
    if (data.length > UINT_MAX) return nil;
    unsigned int cap = 1u << 20;
    for (int attempt = 0; attempt < 8 && cap <= kSileoMaxIndexBytes; attempt++, cap <<= 1) {
        char *dst = malloc(cap);
        if (!dst) return nil;
        unsigned int destLen = cap;
        int rc = BZ2_bzBuffToBuffDecompress(dst, &destLen, (char *)data.bytes,
                                            (unsigned int)data.length, 0, 0);
        if (rc == BZ_OK) {
            return [NSData dataWithBytesNoCopy:dst length:destLen freeWhenDone:YES];
        }
        free(dst);
        if (rc != BZ_OUTBUFF_FULL) return nil;
    }
    return nil;
}

+ (nullable NSData *)decompressPackagesData:(NSData *)data error:(NSString * _Nullable * _Nullable)error
{
    if (data.length < 4) {
        if (error) *error = @"Repository index is empty or too small.";
        return nil;
    }
    const uint8_t *b = data.bytes;
    // gzip: 1f 8b
    if (b[0] == 0x1f && b[1] == 0x8b) {
        NSData *out = sileo_gunzip(data);
        if (!out && error) *error = @"gzip index could not be decompressed.";
        return out;
    }
    // bzip2: "BZh"
    if (b[0] == 'B' && b[1] == 'Z' && b[2] == 'h') {
        NSData *out = sileo_bunzip2(data);
        if (!out && error) *error = @"bzip2 index could not be decompressed.";
        return out;
    }
    // xz: FD 37 7A 58 5A 00. The iOS SDK ships no liblzma headers, so an
    // xz-only payload cannot be decoded here; the refresh loop moves on to
    // the next index candidate (.bz2 / plain Packages) instead.
    if (data.length >= 6 && b[0] == 0xFD && b[1] == 0x37 && b[2] == 0x7A &&
        b[3] == 0x58 && b[4] == 0x5A && b[5] == 0x00) {
        if (error) *error = @"xz index is not supported (trying the next index format).";
        return nil;
    }
    // Heuristic: zstd (28 b5 2f fd) and lz4 are not supported in the jailed
    // browser; plain text controls files start with a "Package:"/"Origin:"
    // style field.
    if (b[0] == 0x28 && b[1] == 0xB5 && b[2] == 0x2F && b[3] == 0xFD) {
        if (error) *error = @"This repository only serves a zstd index, which the jailed browser cannot read.";
        return nil;
    }
    // Plain text check: must contain a colon field and no NUL bytes in the
    // first 512 bytes.
    NSUInteger probe = MIN(data.length, (NSUInteger)512);
    BOOL hasColon = NO, hasNul = NO;
    for (NSUInteger i = 0; i < probe; i++) {
        if (b[i] == ':') hasColon = YES;
        if (b[i] == 0) hasNul = YES;
    }
    if (!hasColon || hasNul) {
        if (error) *error = @"Repository index is not a recognized Packages format.";
        return nil;
    }
    return data;
}

#pragma mark - Parsing

static NSString *sileo_trim(NSString *s)
{
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

+ (NSArray<CYSileoPackage *> *)parsePackagesText:(NSString *)text
{
    NSMutableArray<CYSileoPackage *> *out = [NSMutableArray array];
    if (text.length == 0) return out;
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSMutableDictionary<NSString *, NSMutableString *> *fields = [NSMutableDictionary dictionary];
    NSString *currentKey = nil;
    void (^flush)(void) = ^{
        NSString *pkgID = fields[@"Package"].length ? fields[@"Package"] : nil;
        if (pkgID.length) {
            CYSileoPackage *p = [CYSileoPackage new];
            p.packageID = pkgID;
            p.name = fields[@"Name"].length ? fields[@"Name"] : pkgID;
            p.version = fields[@"Version"] ?: @"";
            p.architecture = fields[@"Architecture"] ?: @"";
            NSString *author = fields[@"Author"].length ? fields[@"Author"] : fields[@"Maintainer"];
            p.author = author ?: @"";
            p.section = fields[@"Section"] ?: @"";
            NSString *desc = fields[@"Description"] ?: @"";
            NSRange nl = [desc rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet];
            if (nl.location != NSNotFound) {
                p.summary = sileo_trim([desc substringToIndex:nl.location]);
                p.detail = sileo_trim([desc substringFromIndex:nl.location]);
            } else {
                p.summary = sileo_trim(desc);
                p.detail = @"";
            }
            p.depiction = fields[@"SileoDepiction"].length ? fields[@"SileoDepiction"] : (fields[@"Depiction"] ?: @"");
            p.homepage = fields[@"Homepage"] ?: @"";
            p.filename = fields[@"Filename"] ?: @"";
            p.icon = fields[@"Icon"] ?: @"";
            p.size = strtoull([fields[@"Size"] ?: @"0" UTF8String], NULL, 10);
            [out addObject:p];
        }
        [fields removeAllObjects];
    };
    for (NSString *line in lines) {
        if (line.length == 0) {
            flush();
            currentKey = nil;
            continue;
        }
        unichar first = [line characterAtIndex:0];
        if ((first == ' ' || first == '\t') && currentKey) {
            NSString *cont = sileo_trim(line);
            if (cont.length) {
                if (fields[currentKey].length) [fields[currentKey] appendString:@"\n"];
                [fields[currentKey] appendString:cont];
            }
            continue;
        }
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) { currentKey = nil; continue; }
        NSString *key = sileo_trim([line substringToIndex:colon.location]);
        NSString *value = sileo_trim([line substringFromIndex:colon.location + 1]);
        if (key.length == 0) { currentKey = nil; continue; }
        fields[key] = [NSMutableString stringWithString:value ?: @""];
        currentKey = key;
    }
    flush();
    return out;
}

#pragma mark - Refresh

static NSData *sileo_http_get(NSString *urlString, NSUInteger maxBytes, NSString **errorOut)
{
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url || ![url.scheme.lowercaseString isEqualToString:@"https"]) {
        if (errorOut) *errorOut = @"only HTTPS repositories are supported";
        return nil;
    }
    if (maxBytes == 0) maxBytes = kSileoMaxDownloadBytes;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalAndRemoteCacheData
                                                   timeoutInterval:25.0];
    req.HTTPMethod = @"GET";
    [req setValue:@"Cyanide-SileoJailed/1.0" forHTTPHeaderField:@"User-Agent"];

    __block NSData *result = nil;
    __block NSString *failure = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 25.0;
    cfg.timeoutIntervalForResource = 40.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:req
                                           completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            failure = error.localizedDescription ?: @"network error";
        } else if ([response isKindOfClass:NSHTTPURLResponse.class]) {
            NSInteger status = ((NSHTTPURLResponse *)response).statusCode;
            if (status < 200 || status >= 300) {
                failure = [NSString stringWithFormat:@"HTTP %ld", (long)status];
            } else if (data.length == 0) {
                failure = @"empty response";
            } else if (data.length > maxBytes) {
                failure = @"index too large";
            } else {
                result = data;
            }
        } else {
            failure = @"no HTTP response";
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45 * NSEC_PER_SEC)));
    if (!result) [session invalidateAndCancel];
    else [session finishTasksAndInvalidate];
    if (!result && errorOut) *errorOut = failure ?: @"request timed out";
    return result;
}

- (nullable NSData *)fetchFirstIndexForSource:(CYSileoSource *)source
                                       tried:(NSMutableArray<NSString *> *)tried
                                       error:(NSString * _Nullable * _Nullable)error
{
    NSString *base = source.url;
    if (![base hasSuffix:@"/"]) base = [base stringByAppendingString:@"/"];
    // Order: compressed formats we can decode first, then plain Packages,
    // then the dists/stable layout. (.xz is skipped: no liblzma headers in
    // the iOS SDK; every Sileo repo also serves .gz, .bz2 or plain text.)
    NSArray<NSString *> *candidates = @[
        [base stringByAppendingString:@"Packages.gz"],
        [base stringByAppendingString:@"Packages.bz2"],
        [base stringByAppendingString:@"Packages"],
        [base stringByAppendingString:@"dists/stable/main/binary-iphoneos-arm64/Packages.gz"],
        [base stringByAppendingString:@"dists/stable/main/binary-iphoneos-arm64/Packages.bz2"],
        [base stringByAppendingString:@"dists/stable/main/binary-iphoneos-arm64/Packages"],
        [base stringByAppendingString:@"dists/stable/main/binary-iphoneos-arm/Packages.gz"],
        [base stringByAppendingString:@"dists/stable/main/binary-iphoneos-arm/Packages.bz2"],
        [base stringByAppendingString:@"dists/stable/main/binary-iphoneos-arm/Packages"],
    ];
    NSMutableArray<NSString *> *notes = [NSMutableArray array];
    for (NSString *candidate in candidates) {
        NSString *httpErr = nil;
        NSData *raw = sileo_http_get(candidate, kSileoMaxDownloadBytes, &httpErr);
        if (!raw) {
            [notes addObject:[NSString stringWithFormat:@"%@: %@", candidate.lastPathComponent, httpErr ?: @"failed"]];
            continue;
        }
        NSString *decErr = nil;
        NSData *plain = [CYSileoBrowser decompressPackagesData:raw error:&decErr];
        if (!plain) {
            [notes addObject:[NSString stringWithFormat:@"%@: %@", candidate.lastPathComponent, decErr ?: @"decode failed"]];
            continue;
        }
        // The payload must actually look like a Packages control file.
        NSString *probe = [[NSString alloc] initWithData:[plain subdataWithRange:NSMakeRange(0, MIN(plain.length, (NSUInteger)4096))]
                                                encoding:NSUTF8StringEncoding];
        if (![probe containsString:@"Package:"]) {
            [notes addObject:[NSString stringWithFormat:@"%@: not a Packages index", candidate.lastPathComponent]];
            continue;
        }
        if (tried) [tried addObject:candidate];
        return plain;
    }
    if (error) {
        *error = notes.count ? [notes componentsJoinedByString:@"; "] : @"no repository index found";
    }
    return nil;
}

- (BOOL)refreshSource:(CYSileoSource *)source error:(NSString * _Nullable * _Nullable)error
{
    if (!source || source.url.length == 0) {
        if (error) *error = @"invalid source";
        return NO;
    }
    NSMutableArray<NSString *> *tried = [NSMutableArray array];
    NSString *fetchErr = nil;
    NSData *plain = [self fetchFirstIndexForSource:source tried:tried error:&fetchErr];
    if (!plain) {
        @synchronized (self) { self.errors[source.url] = fetchErr ?: @"download failed"; }
        if (error) *error = fetchErr ?: @"download failed";
        printf("[SILEO] refresh %s failed: %s\n", source.name.UTF8String, (fetchErr ?: @"failed").UTF8String);
        return NO;
    }
    NSString *text = [[NSString alloc] initWithData:plain encoding:NSUTF8StringEncoding];
    if (!text) text = [[NSString alloc] initWithData:plain encoding:NSISOLatin1StringEncoding];
    NSArray<CYSileoPackage *> *pkgs = [CYSileoBrowser parsePackagesText:text ?: @""];
    if (pkgs.count == 0) {
        NSString *msg = @"index parsed to 0 packages";
        @synchronized (self) { self.errors[source.url] = msg; }
        if (error) *error = msg;
        return NO;
    }
    for (CYSileoPackage *p in pkgs) {
        p.repoURL = source.url;
        p.repoName = source.name;
    }
    @synchronized (self) {
        self.cache[source.url] = pkgs;
        [self.errors removeObjectForKey:source.url];
    }
    source.packageCount = pkgs.count;
    source.refreshed = YES;
    source.lastError = nil;
    printf("[SILEO] refreshed %s (%s): %lu packages from %s\n",
           source.name.UTF8String, source.url.UTF8String,
           (unsigned long)pkgs.count, tried.firstObject.lastPathComponent.UTF8String ?: "?");
    return YES;
}

#pragma mark - Queries

- (NSArray<CYSileoPackage *> *)packagesForSource:(CYSileoSource *)source
{
    if (!source.url) return @[];
    @synchronized (self) { return self.cache[source.url] ?: @[]; }
}

- (NSArray<CYSileoPackage *> *)allPackages
{
    NSMutableArray<CYSileoPackage *> *out = [NSMutableArray array];
    @synchronized (self) {
        for (NSArray<CYSileoPackage *> *list in self.cache.allValues) [out addObjectsFromArray:list];
    }
    return out;
}

- (NSArray<CYSileoPackage *> *)searchPackages:(NSString *)query
{
    NSArray<CYSileoPackage *> *all = [self allPackages];
    NSString *q = sileo_trim(query ?: @"");
    if (q.length == 0) return all;
    NSMutableArray<CYSileoPackage *> *out = [NSMutableArray array];
    for (CYSileoPackage *p in all) {
        NSString *hay = [NSString stringWithFormat:@"%@ %@ %@ %@ %@", p.packageID, p.name, p.summary, p.author, p.section];
        if ([hay rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) [out addObject:p];
    }
    return out;
}

@end
