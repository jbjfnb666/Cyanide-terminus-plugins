//
//  cy_plugin_tools.m
//  Cyanide
//

#import "cy_plugin_tools.h"
#import "kernelmanager.h"
#import "procmem.h"
#import "sileorepo.h"
#import "../SettingsViewController.h"
#import "../LogTextView.h"

#pragma mark - Shared helpers

static NSString *cy_hexdump(NSData *data, uint64_t base)
{
    if (data.length == 0) return @"(no data)";
    NSMutableString *out = [NSMutableString string];
    const uint8_t *b = data.bytes;
    for (NSUInteger i = 0; i < data.length; i += 16) {
        [out appendFormat:@"%016llx  ", (unsigned long long)(base + i)];
        NSMutableString *ascii = [NSMutableString string];
        for (NSUInteger j = 0; j < 16; j++) {
            if (i + j < data.length) {
                uint8_t c = b[i + j];
                [out appendFormat:@"%02x ", c];
                [ascii appendFormat:@"%c", (c >= 0x20 && c < 0x7f) ? c : '.'];
            } else {
                [out appendString:@"   "];
            }
            if (j == 7) [out appendString:@" "];
        }
        [out appendFormat:@" |%@|\n", ascii];
    }
    return out;
}

static uint64_t cy_parse_u64(NSString *s, BOOL *ok)
{
    NSString *t = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (t.length == 0) { if (ok) *ok = NO; return 0; }
    char *end = NULL;
    errno = 0;
    unsigned long long v = strtoull(t.UTF8String, &end, 0);
    if (end == t.UTF8String || (end && *end != '\0') || errno != 0) {
        if (ok) *ok = NO;
        return 0;
    }
    if (ok) *ok = YES;
    return (uint64_t)v;
}

static NSData *cy_parse_hexbytes(NSString *s, BOOL *ok)
{
    if (ok) *ok = NO;
    NSMutableString *hex = [NSMutableString string];
    NSString *t = s;
    if ([t.lowercaseString hasPrefix:@"0x"]) t = [t substringFromIndex:2];
    for (NSUInteger i = 0; i < t.length; i++) {
        unichar c = [t characterAtIndex:i];
        if (c == ' ' || c == '\t' || c == '\n' || c == ',' || c == ':' || c == '-' || c == '_') continue;
        if (!isxdigit(c)) return nil;
        [hex appendFormat:@"%c", (char)c];
    }
    if (hex.length == 0 || (hex.length % 2) != 0) return nil;
    NSMutableData *out = [NSMutableData dataWithCapacity:hex.length / 2];
    for (NSUInteger i = 0; i < hex.length; i += 2) {
        unsigned int v = 0;
        NSScanner *sc = [NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(i, 2)]];
        if (![sc scanHexInt:&v]) return nil;
        uint8_t byte = (uint8_t)v;
        [out appendBytes:&byte length:1];
    }
    if (ok) *ok = YES;
    return out;
}

static NSArray<NSString *> *cy_split_args(NSString *s)
{
    NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@", \t\n"];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *p in [s componentsSeparatedByCharactersInSet:seps]) {
        if (p.length) [parts addObject:p];
    }
    return parts;
}

#pragma mark - CYConsoleViewController

@interface CYConsoleViewController ()
@property (nonatomic, strong) UIStackView *buttonStack;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) NSMutableArray<UIButton *> *buttons;
@property (nonatomic) BOOL busy;
@end

@implementation CYConsoleViewController

- (instancetype)initWithConsoleTitle:(NSString *)title
{
    if ((self = [super initWithNibName:nil bundle:nil])) {
        self.title = title;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.buttons = [NSMutableArray array];

    UITextView *log = [[UITextView alloc] init];
    log.editable = NO;
    log.selectable = YES;
    log.alwaysBounceVertical = YES;
    log.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    log.textColor = UIColor.labelColor;
    log.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    log.layer.cornerRadius = 10.0;
    log.layer.masksToBounds = YES;
    log.textContainerInset = UIEdgeInsetsMake(8, 8, 8, 8);
    log.translatesAutoresizingMaskIntoConstraints = NO;
    self.logView = log;

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 6.0;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    self.buttonStack = stack;

    UIScrollView *buttonScroll = [[UIScrollView alloc] init];
    buttonScroll.translatesAutoresizingMaskIntoConstraints = NO;
    buttonScroll.alwaysBounceVertical = YES;
    buttonScroll.showsVerticalScrollIndicator = YES;
    [buttonScroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.bottomAnchor],
        [stack.widthAnchor constraintEqualToAnchor:buttonScroll.frameLayoutGuide.widthAnchor],
    ]];

    [self.view addSubview:log];
    [self.view addSubview:buttonScroll];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [log.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [log.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [log.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [buttonScroll.topAnchor constraintEqualToAnchor:log.bottomAnchor constant:8],
        [buttonScroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [buttonScroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [buttonScroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
        [buttonScroll.heightAnchor constraintEqualToConstant:210],
        [log.heightAnchor constraintGreaterThanOrEqualToConstant:180],
    ]];
    [log setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    [log setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
}

- (void)appendLog:(NSString *)text
{
    if (text.length == 0) return;
    dispatch_block_t work = ^{
        NSString *line = [text hasSuffix:@"\n"] ? text : [text stringByAppendingString:@"\n"];
        if (!self.logView) return;
        self.logView.text = [self.logView.text ?: @"" stringByAppendingString:line];
        if (self.logView.text.length > 200000) {
            self.logView.text = [self.logView.text substringFromIndex:self.logView.text.length - 150000];
        }
        [self.logView scrollRangeToVisible:NSMakeRange(self.logView.text.length, 0)];
    };
    if (NSThread.isMainThread) work(); else dispatch_async(dispatch_get_main_queue(), work);
}

- (void)appendLogAndScroll:(NSString *)text { [self appendLog:text]; }

- (void)setBusy:(BOOL)busy
{
    _busy = busy;
    for (UIButton *b in self.buttons) b.enabled = !busy;
}

- (UIButton *)addButtonWithTitle:(NSString *)title action:(void (^)(void))action
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *config = [UIButtonConfiguration borderedButtonConfiguration];
    config.title = title;
    config.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    config.titleLineBreakMode = NSLineBreakByTruncatingTail;
    button.configuration = config;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    button.configurationUpdateHandler = ^(UIButton *b) {
        b.alpha = b.enabled ? 1.0 : 0.45;
    };
    __weak typeof(self) weakSelf = self;
    [button addAction:[UIAction actionWithHandler:^(__kindof UIAction *act) {
        (void)act;
        CYConsoleViewController *me = weakSelf;
        if (!me || me.busy) return;
        if (action) action();
    }] forControlEvents:UIControlEventTouchUpInside];
    [self.buttonStack addArrangedSubview:button];
    [self.buttons addObject:button];
    return button;
}

- (void)promptWithTitle:(NSString *)title
                message:(NSString *)message
            placeholder:(NSString *)placeholder
                handler:(void (^)(NSString *text))handler
{
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                               message:message
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = placeholder;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.font = [UIFont monospacedSystemFontOfSize:14.0 weight:UIFontWeightRegular];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *text = ac.textFields.firstObject.text ?: @"";
        if (handler) handler(text);
        (void)weakSelf;
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)confirmWithTitle:(NSString *)title
                 message:(NSString *)message
             actionTitle:(NSString *)actionTitle
                 handler:(void (^)(void))handler
{
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                               message:message
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:actionTitle ?: @"Continue"
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction *a) { if (handler) handler(); }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)runWithKernel:(NSString *(^)(void))work
{
    if (self.busy) return;
    [self setBusy:YES];
    __weak typeof(self) weakSelf = self;
    settings_ensure_explicit_krw_async(self, self.title ?: @"Plugin", ^(BOOL ready) {
        CYConsoleViewController *me = weakSelf;
        if (!me) return;
        if (!ready) {
            [me appendLog:kSettingsNoKernelAccessHint];
            [me setBusy:NO];
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *out = nil;
            @try {
                out = work ? work() : nil;
            } @catch (NSException *e) {
                out = [NSString stringWithFormat:@"exception: %@", e.reason];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (out.length) [me appendLog:out];
                [me setBusy:NO];
            });
        });
    });
}

- (void)runWithSpringBoard:(NSString *(^)(void))work
{
    if (self.busy) return;
    [self setBusy:YES];
    __weak typeof(self) weakSelf = self;
    NSString *(^workCopy)(void) = [work copy];
    NSString *toolName = self.title ?: @"Plugin";
    __block NSString *result = nil;
    settings_springboard_tool_async(toolName.UTF8String, ^BOOL{
        @try {
            result = workCopy ? workCopy() : nil;
        } @catch (NSException *e) {
            result = [NSString stringWithFormat:@"exception: %@", e.reason];
        }
        return result != nil;
    }, ^(BOOL ok, NSString *message) {
        CYConsoleViewController *me = weakSelf;
        if (!me) return;
        [me setBusy:NO];
        if ([message isEqualToString:kSettingsFullExploitRequiredMessage]) {
            [me appendLog:kSettingsNoKernelAccessHint];
            settings_tool_needs_exploit(me, nil, toolName, ^{
                [weakSelf runWithSpringBoard:workCopy];
            });
            return;
        }
        if (result.length) [me appendLog:result];
        else if (!ok && message.length) [me appendLog:message];
    });
}

@end

#pragma mark - Kernel Manager

@implementation CYKernelManagerViewController

- (instancetype)init
{
    if ((self = [super initWithConsoleTitle:@"Kernel Manager"])) self.title = @"Kernel Manager";
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    __weak typeof(self) weakSelf = self;

    [self addButtonWithTitle:@"Status / Refresh" action:^{
        CYKernelManagerViewController *me = weakSelf; if (!me) return;
        NSDictionary *st = [CYKernelManager.shared status];
        NSMutableString *s = [NSMutableString string];
        [s appendFormat:@"ready=%@ active=%@ target=%@ / %@\n", st[@"ready"], st[@"active"], st[@"machine"], st[@"build"]];
        [s appendFormat:@"profile=%@\n", st[@"profile"]];
        [s appendFormat:@"kernelBase=%#llx slide=%#llx caps=%#llx\n",
         [st[@"kernelBase"] unsignedLongLongValue], [st[@"kernelSlide"] unsignedLongLongValue],
         [st[@"caps"] unsignedLongLongValue]];
        [s appendFormat:@"allproc=%#llx pidHash=%#llx\n", [st[@"allproc"] unsignedLongLongValue],
         [st[@"pidHash"] unsignedLongLongValue]];
        [s appendFormat:@"journal=%lu readOnly=%@ scratch=%@ injection=%@\n",
         (unsigned long)[st[@"journalCount"] unsignedLongValue], st[@"readOnly"], st[@"scratchActive"], st[@"injection"]];
        NSArray<NSString *> *mods = CYKernelManager.shared.modules;
        [s appendFormat:@"modules(Documents/Modules)=%@\n", mods.count ? [mods componentsJoinedByString:@", "] : @"none"];
        [me appendLog:s];
    }];

    [self addButtonWithTitle:@"Self-Test (read-only)" action:^{
        [weakSelf runWithKernel:^NSString *{
            return [CYKernelManager.shared selfTest];
        }];
    }];

    [self addButtonWithTitle:@"Processes (PID hash scan)…" action:^{
        [weakSelf promptWithTitle:@"List processes"
                          message:@"Scan PIDs 1..N through the kernel PID hash table (no allproc walk)."
                      placeholder:@"max pid (default 400)"
                          handler:^(NSString *text) {
            BOOL ok = NO;
            uint64_t maxPid = text.length ? cy_parse_u64(text, &ok) : 400;
            if (text.length && !ok) { [weakSelf appendLog:@"invalid number"]; return; }
            if (maxPid < 16 || maxPid > 2048) maxPid = 400;
            [weakSelf runWithKernel:^NSString *{
                NSArray<CYKMProcInfo *> *list = [CYKernelManager.shared snapshotWithMaxPid:(NSInteger)maxPid progress:nil];
                NSMutableString *s = [NSMutableString stringWithFormat:@"processes found: %lu (PIDs 1..%llu)\n", (unsigned long)list.count, (unsigned long long)maxPid];
                NSUInteger n = 0;
                for (CYKMProcInfo *p in list) {
                    if (n++ >= 200) { [s appendString:@"… (truncated)\n"]; break; }
                    [s appendFormat:@"%5d  %-24s proc=%#llx\n", p.pid, p.name.UTF8String, p.procAddress];
                }
                return s;
            }];
        }];
    }];

    [self addButtonWithTitle:@"Read Kernel Memory…" action:^{
        [weakSelf promptWithTitle:@"Read kernel memory"
                          message:@"address[,length] in hex/decimal, e.g. 0xfffffe000700c000,64"
                      placeholder:@"0xfffffe000700c000,64"
                          handler:^(NSString *text) {
            NSArray<NSString *> *args = cy_split_args(text);
            BOOL ok = NO;
            uint64_t addr = args.count ? cy_parse_u64(args[0], &ok) : 0;
            if (!ok) { [weakSelf appendLog:@"invalid address"]; return; }
            uint64_t len = 64;
            if (args.count > 1) { BOOL ok2 = NO; len = cy_parse_u64(args[1], &ok2); if (!ok2) len = 64; }
            if (len == 0) len = 1;
            if (len > 4096) len = 4096;
            [weakSelf runWithKernel:^NSString *{
                NSData *d = [CYKernelManager.shared kread:addr size:(size_t)len];
                if (!d) return [NSString stringWithFormat:@"kread failed: %@", CYKernelManager.shared.lastError];
                return cy_hexdump(d, addr);
            }];
        }];
    }];

    [self addButtonWithTitle:@"Write Kernel Memory…" action:^{
        [weakSelf promptWithTitle:@"Write kernel memory"
                          message:@"address then hex bytes, e.g. 0xfffffe0000000000 deadbeef (journaled + readback)"
                      placeholder:@"0x… deadbeef"
                          handler:^(NSString *text) {
            NSArray<NSString *> *args = cy_split_args(text);
            BOOL ok = NO;
            uint64_t addr = args.count ? cy_parse_u64(args[0], &ok) : 0;
            NSString *hex = args.count > 1 ? [[args subarrayWithRange:NSMakeRange(1, args.count - 1)] componentsJoinedByString:@""] : @"";
            BOOL hexOK = NO;
            NSData *bytes = cy_parse_hexbytes(hex, &hexOK);
            if (!ok || !hexOK) { [weakSelf appendLog:@"usage: <address> <hex bytes>"]; return; }
            [weakSelf confirmWithTitle:@"Write kernel memory?"
                               message:[NSString stringWithFormat:@"Write %lu byte(s) to %#llx. The original bytes are journaled for Rollback All.",
                                        (unsigned long)bytes.length, addr]
                           actionTitle:@"Write"
                               handler:^{
                [weakSelf runWithKernel:^NSString *{
                    BOOL w = [CYKernelManager.shared kwrite:bytes to:addr];
                    return [NSString stringWithFormat:@"%@ write %lu bytes at %#llx%@", w ? @"OK" : @"FAILED",
                            (unsigned long)bytes.length, addr, w ? @"" : [@" — " stringByAppendingString:CYKernelManager.shared.lastError]];
                }];
            }];
        }];
    }];

    [self addButtonWithTitle:@"Process Detail…" action:^{
        [weakSelf promptWithTitle:@"Process detail" message:@"pid" placeholder:@"e.g. 37" handler:^(NSString *text) {
            BOOL ok = NO;
            uint64_t pid = cy_parse_u64(text, &ok);
            if (!ok || pid == 0 || pid > 300000) { [weakSelf appendLog:@"invalid pid"]; return; }
            [weakSelf runWithKernel:^NSString *{
                CYKernelManager *km = CYKernelManager.shared;
                CYKMProcInfo *p = [km lookupPid:(pid_t)pid];
                if (!p) return [NSString stringWithFormat:@"pid %llu not found", (unsigned long long)pid];
                [km resolveDetails:p];
                NSMutableString *s = [NSMutableString string];
                [s appendFormat:@"pid=%d comm=%@\nproc=%#llx task=%#llx map=%#llx pmap=%#llx\nucred=%#llx label=%#llx\n",
                 p.pid, p.name, p.procAddress, p.taskAddress, p.mapAddress, p.pmapAddress,
                 p.ucredAddress, [km labelOfProc:p]];
                NSData *u = [km dumpUcred:p];
                if (u.length) [s appendFormat:@"ucred (0x100 bytes):\n%@", cy_hexdump(u, p.ucredAddress)];
                NSArray<NSNumber *> *cands = [km uidCandidatesForProc:p];
                [s appendFormat:@"uid candidates: %@ (saved uidOffset=%d, labelOffset=%d)\n",
                 cands.count ? [cands componentsJoinedByString:@", "] : @"none", [km uidOffset], [km labelOffset]];
                return s;
            }];
        }];
    }];

    [self addButtonWithTitle:@"Grant Root (uid 0)…" action:^{
        [weakSelf promptWithTitle:@"Grant root" message:@"pid,uidOffset (run Process Detail first to find the uid offset)"
                      placeholder:@"e.g. 1234,28" handler:^(NSString *text) {
            NSArray<NSString *> *args = cy_split_args(text);
            BOOL ok = NO, ok2 = NO;
            uint64_t pid = args.count ? cy_parse_u64(args[0], &ok) : 0;
            int32_t off = args.count > 1 ? (int32_t)cy_parse_u64(args[1], &ok2) : -1;
            if (!ok || pid == 0 || pid > 300000) { [weakSelf appendLog:@"usage: pid,uidOffset"]; return; }
            [weakSelf confirmWithTitle:@"Write credentials?"
                               message:[NSString stringWithFormat:@"Set cr_uid/cr_ruid/cr_svuid of pid %llu to 0 at offset %d (journaled).",
                                        (unsigned long long)pid, off]
                           actionTitle:@"Grant Root"
                               handler:^{
                [weakSelf runWithKernel:^NSString *{
                    CYKernelManager *km = CYKernelManager.shared;
                    if (off >= 0) [km setUidOffset:off];
                    CYKMProcInfo *p = [km lookupPid:(pid_t)pid];
                    if (!p) return @"pid not found";
                    [km resolveDetails:p];
                    BOOL r = [km grantRootTo:p];
                    return r ? [NSString stringWithFormat:@"grantRoot pid=%llu OK", (unsigned long long)pid]
                             : [NSString stringWithFormat:@"grantRoot failed: %@", km.lastError];
                }];
            }];
        }];
    }];

    [self addButtonWithTitle:@"Copy Sandbox Label…" action:^{
        [weakSelf promptWithTitle:@"Copy sandbox label" message:@"target pid,donor pid (donor 1 = launchd)"
                      placeholder:@"e.g. 1234,1" handler:^(NSString *text) {
            NSArray<NSString *> *args = cy_split_args(text);
            BOOL ok = NO, ok2 = NO;
            uint64_t pid = args.count ? cy_parse_u64(args[0], &ok) : 0;
            uint64_t donor = args.count > 1 ? cy_parse_u64(args[1], &ok2) : 1;
            if (!ok || pid == 0 || pid > 300000) { [weakSelf appendLog:@"usage: targetPid,donorPid"]; return; }
            [weakSelf confirmWithTitle:@"Copy sandbox label?"
                               message:[NSString stringWithFormat:@"Point pid %llu's ucred label at pid %llu's label (journaled).",
                                        (unsigned long long)pid, (unsigned long long)(ok2 ? donor : 1)]
                           actionTitle:@"Copy Label"
                               handler:^{
                [weakSelf runWithKernel:^NSString *{
                    CYKernelManager *km = CYKernelManager.shared;
                    CYKMProcInfo *p = [km lookupPid:(pid_t)pid];
                    if (!p) return @"target pid not found";
                    [km resolveDetails:p];
                    BOOL r = [km copyLabelFromPid:(pid_t)(ok2 ? donor : 1) toProc:p];
                    return r ? @"sandbox label copied" : [@"copy label failed: " stringByAppendingString:km.lastError];
                }];
            }];
        }];
    }];

    [self addButtonWithTitle:@"Rollback All (journal)" action:^{
        [weakSelf confirmWithTitle:@"Rollback all writes?"
                           message:@"Write every journaled original value back, newest first."
                       actionTitle:@"Rollback"
                           handler:^{
            [weakSelf runWithKernel:^NSString *{
                CYKernelManager *km = CYKernelManager.shared;
                NSUInteger n = km.journal.count;
                BOOL r = [km rollbackAll];
                return [NSString stringWithFormat:@"rollbackAll (%lu entries): %@", (unsigned long)n, r ? @"OK" : km.lastError];
            }];
        }];
    }];

    [self addButtonWithTitle:@"Toggle Read-Only" action:^{
        CYKernelManager *km = CYKernelManager.shared;
        km.readOnly = !km.readOnly;
        [weakSelf appendLog:[NSString stringWithFormat:@"readOnly=%@", km.readOnly ? @"YES" : @"NO"]];
    }];

    [self addButtonWithTitle:@"Clear Log" action:^{
        weakSelf.logView.text = @"";
    }];

    [self appendLog:@"Kernel Manager (ios-kernel-manager) — uses Cyanide's kernel R/W session.\nTap Status / Refresh for the current target."];
}

@end

#pragma mark - Process Memory (yniu6921-Terminus)

@implementation CYProcMemViewController

- (instancetype)init
{
    if ((self = [super initWithConsoleTitle:@"Process Memory"])) self.title = @"Process Memory";
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    __weak typeof(self) weakSelf = self;

    [self addButtonWithTitle:@"Attach Process…" action:^{
        [weakSelf promptWithTitle:@"Attach process" message:@"pid or process name (e.g. SpringBoard)"
                      placeholder:@"SpringBoard / 37" handler:^(NSString *text) {
            NSString *arg = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (arg.length == 0) return;
            [weakSelf runWithSpringBoard:^NSString *{
                CYKernelManager *km = CYKernelManager.shared;
                pid_t pid = 0;
                BOOL numeric = NO;
                uint64_t v = cy_parse_u64(arg, &numeric);
                if (numeric && v > 0 && v < 300000) {
                    pid = (pid_t)v;
                } else {
                    CYKMProcInfo *info = [km lookupName:arg];
                    if (!info) return [NSString stringWithFormat:@"process '%@' not found", arg];
                    pid = info.pid;
                }
                if (![CYProcMem.shared attachPid:pid]) return [@"attach failed: " stringByAppendingString:CYProcMem.shared.lastError];
                NSString *err = nil;
                uint64_t delta = [CYProcMem.shared paptDelta];
                if (!delta) err = CYProcMem.shared.lastError;
                return [NSString stringWithFormat:@"attached pid=%d task=%#llx map=%#llx pmap=%#llx papt_delta=%#llx%@",
                        pid, CYProcMem.shared.taskAddress, CYProcMem.shared.mapAddress,
                        CYProcMem.shared.pmapAddress, delta, err ? [@" (" stringByAppendingString:err] : @""];
            }];
        }];
    }];

    [self addButtonWithTitle:@"Read Memory…" action:^{
        [weakSelf promptWithTitle:@"Read process memory" message:@"user VA[,length] e.g. 0x102a00000,128"
                      placeholder:@"0x…,128" handler:^(NSString *text) {
            NSArray<NSString *> *args = cy_split_args(text);
            BOOL ok = NO;
            uint64_t va = args.count ? cy_parse_u64(args[0], &ok) : 0;
            if (!ok) { [weakSelf appendLog:@"invalid address"]; return; }
            uint64_t len = 64;
            if (args.count > 1) { BOOL ok2 = NO; uint64_t v = cy_parse_u64(args[1], &ok2); if (ok2) len = v; }
            if (len == 0) len = 1;
            if (len > 0x4000) len = 0x4000;
            [weakSelf runWithSpringBoard:^NSString *{
                CYProcMem *pm = CYProcMem.shared;
                if (!pm.attached) return @"attach a process first";
                NSData *d = [pm readVA:va length:(size_t)len];
                if (!d) return [NSString stringWithFormat:@"read failed: %@", pm.lastError];
                return cy_hexdump(d, va);
            }];
        }];
    }];

    [self addButtonWithTitle:@"Read C String…" action:^{
        [weakSelf promptWithTitle:@"Read C string" message:@"user VA" placeholder:@"0x…" handler:^(NSString *text) {
            BOOL ok = NO;
            uint64_t va = cy_parse_u64(text, &ok);
            if (!ok) { [weakSelf appendLog:@"invalid address"]; return; }
            [weakSelf runWithSpringBoard:^NSString *{
                CYProcMem *pm = CYProcMem.shared;
                if (!pm.attached) return @"attach a process first";
                NSString *s = [pm readCString:va maxLength:512];
                return s ? [NSString stringWithFormat:@"\"%@\"", s] : [NSString stringWithFormat:@"read failed: %@", pm.lastError];
            }];
        }];
    }];

    [self addButtonWithTitle:@"Read U64…" action:^{
        [weakSelf promptWithTitle:@"Read u64" message:@"user VA" placeholder:@"0x…" handler:^(NSString *text) {
            BOOL ok = NO;
            uint64_t va = cy_parse_u64(text, &ok);
            if (!ok) { [weakSelf appendLog:@"invalid address"]; return; }
            [weakSelf runWithSpringBoard:^NSString *{
                CYProcMem *pm = CYProcMem.shared;
                if (!pm.attached) return @"attach a process first";
                uint64_t v = 0;
                if (![pm readU64:va out:&v]) return [NSString stringWithFormat:@"read failed: %@", pm.lastError];
                return [NSString stringWithFormat:@"[%#llx] = %#018llx", va, v];
            }];
        }];
    }];

    [self addButtonWithTitle:@"Translate VA → PA…" action:^{
        [weakSelf promptWithTitle:@"Translate VA" message:@"user VA (pmap three-level walk)" placeholder:@"0x…" handler:^(NSString *text) {
            BOOL ok = NO;
            uint64_t va = cy_parse_u64(text, &ok);
            if (!ok) { [weakSelf appendLog:@"invalid address"]; return; }
            [weakSelf runWithSpringBoard:^NSString *{
                CYProcMem *pm = CYProcMem.shared;
                if (!pm.attached) return @"attach a process first";
                NSDictionary<NSString *, NSNumber *> *t = [pm translateVA:va];
                if (!t) return [NSString stringWithFormat:@"translate failed: %@", pm.lastError];
                return [NSString stringWithFormat:@"va=%#llx -> pa=%#llx alias=%#llx delta=%#llx\nl1=%#llx\nl2=%#llx\nl3=%#llx",
                        [t[@"va"] unsignedLongLongValue], [t[@"pa"] unsignedLongLongValue],
                        [t[@"alias"] unsignedLongLongValue], [t[@"delta"] unsignedLongLongValue],
                        [t[@"l1"] unsignedLongLongValue], [t[@"l2"] unsignedLongLongValue], [t[@"l3"] unsignedLongLongValue]];
            }];
        }];
    }];

    [self addButtonWithTitle:@"vm_map Entries" action:^{
        [weakSelf runWithSpringBoard:^NSString *{
            CYProcMem *pm = CYProcMem.shared;
            if (!pm.attached) return @"attach a process first";
            NSArray<NSDictionary<NSString *, NSNumber *> *> *entries = [pm mapEntries];
            NSMutableString *s = [NSMutableString stringWithFormat:@"vm_map entries: %lu\n", (unsigned long)entries.count];
            NSUInteger n = 0;
            for (NSDictionary *e in entries) {
                if (n++ >= 120) { [s appendString:@"… (truncated)\n"]; break; }
                [s appendFormat:@"%#018llx - %#018llx  (%8llu KB)\n",
                 [e[@"start"] unsignedLongLongValue], [e[@"end"] unsignedLongLongValue],
                 ([e[@"end"] unsignedLongLongValue] - [e[@"start"] unsignedLongLongValue]) / 1024];
            }
            return s;
        }];
    }];

    [self addButtonWithTitle:@"Main Executable Base" action:^{
        [weakSelf runWithSpringBoard:^NSString *{
            CYProcMem *pm = CYProcMem.shared;
            if (!pm.attached) return @"attach a process first";
            uint64_t base = [pm mainExecutableBase];
            return base ? [NSString stringWithFormat:@"main executable base = %#llx (Mach-O MH_EXECUTE verified=%d)",
                           base, [pm looksLikeMachOExecAtVA:base] ? 1 : 0]
                        : @"no executable image found in vm_map";
        }];
    }];

    [self addButtonWithTitle:@"dyld Images" action:^{
        [weakSelf runWithSpringBoard:^NSString *{
            CYProcMem *pm = CYProcMem.shared;
            if (!pm.attached) return @"attach a process first";
            NSArray<NSDictionary<NSString *, id> *> *images = [pm images];
            if (images.count == 0) return [NSString stringWithFormat:@"dyld_all_image_infos not found (task field probe)%@",
                                           pm.lastError.length ? [@" — " stringByAppendingString:pm.lastError] : @""];
            NSMutableString *s = [NSMutableString stringWithFormat:@"dyld images: %lu\n", (unsigned long)images.count];
            NSUInteger n = 0;
            for (NSDictionary *img in images) {
                if (n++ >= 100) { [s appendString:@"… (truncated)\n"]; break; }
                [s appendFormat:@"%#018llx  %@\n", [img[@"base"] unsignedLongLongValue], img[@"path"]];
            }
            return s;
        }];
    }];

    [self addButtonWithTitle:@"Find Image Base by Name…" action:^{
        [weakSelf promptWithTitle:@"Find image base" message:@"module name substring (case-insensitive)"
                      placeholder:@"e.g. SpringBoard" handler:^(NSString *text) {
            if (text.length == 0) return;
            [weakSelf runWithSpringBoard:^NSString *{
                CYProcMem *pm = CYProcMem.shared;
                if (!pm.attached) return @"attach a process first";
                uint64_t base = [pm findImageBaseContaining:text];
                return base ? [NSString stringWithFormat:@"image base for '%@' = %#llx", text, base]
                            : [NSString stringWithFormat:@"no dyld image matching '%@'", text];
            }];
        }];
    }];

    [self addButtonWithTitle:@"Write Memory…" action:^{
        [weakSelf promptWithTitle:@"Write process memory" message:@"user VA then hex bytes (journaled via Kernel Manager)"
                      placeholder:@"0x… deadbeef" handler:^(NSString *text) {
            NSArray<NSString *> *args = cy_split_args(text);
            BOOL ok = NO;
            uint64_t va = args.count ? cy_parse_u64(args[0], &ok) : 0;
            NSString *hex = args.count > 1 ? [[args subarrayWithRange:NSMakeRange(1, args.count - 1)] componentsJoinedByString:@""] : @"";
            BOOL hexOK = NO;
            NSData *bytes = cy_parse_hexbytes(hex, &hexOK);
            if (!ok || !hexOK) { [weakSelf appendLog:@"usage: <va> <hex bytes>"]; return; }
            [weakSelf confirmWithTitle:@"Write process memory?"
                               message:[NSString stringWithFormat:@"Write %lu byte(s) to %#llx through its pmap alias (journaled).",
                                        (unsigned long)bytes.length, va]
                           actionTitle:@"Write" handler:^{
                [weakSelf runWithSpringBoard:^NSString *{
                    CYProcMem *pm = CYProcMem.shared;
                    if (!pm.attached) return @"attach a process first";
                    BOOL w = [pm writeVA:va data:bytes];
                    return w ? [NSString stringWithFormat:@"wrote %lu bytes at %#llx", (unsigned long)bytes.length, va]
                             : [NSString stringWithFormat:@"write failed: %@", pm.lastError];
                }];
            }];
        }];
    }];

    [self appendLog:@"Process Memory (yniu6921-Terminus / 老KFD) — reads any app process's memory via its pmap page tables, using Cyanide's kernel R/W."];
}

@end

#pragma mark - Sileo package detail

@interface CYSileoPackageDetailViewController : UIViewController
@property (nonatomic, strong) CYSileoPackage *package;
@end

@implementation CYSileoPackageDetailViewController
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = self.package.name;
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    UITextView *tv = [[UITextView alloc] init];
    tv.editable = NO;
    tv.selectable = YES;
    tv.font = [UIFont systemFontOfSize:14.0];
    tv.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    tv.layer.cornerRadius = 10.0;
    tv.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:tv];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [tv.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [tv.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [tv.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [tv.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],
    ]];
    CYSileoPackage *p = self.package;
    NSMutableString *s = [NSMutableString string];
    [s appendFormat:@"%@\n%@\n\n", p.name, p.packageID];
    [s appendFormat:@"Version: %@\nArchitecture: %@\nSection: %@\nAuthor: %@\n",
     p.version.length ? p.version : @"—", p.architecture.length ? p.architecture : @"—",
     p.section.length ? p.section : @"—", p.author.length ? p.author : @"—"];
    [s appendFormat:@"Repository: %@ (%@)\n", p.repoName ?: @"—", p.repoURL ?: @"—"];
    if (p.size) [s appendFormat:@"Size: %.1f KB\n", (double)p.size / 1024.0];
    if (p.homepage.length) [s appendFormat:@"Homepage: %@\n", p.homepage];
    if (p.depiction.length) [s appendFormat:@"Depiction: %@\n", p.depiction];
    if (p.filename.length) [s appendFormat:@"Filename: %@\n", p.filename];
    [s appendFormat:@"\n%@\n", p.summary.length ? p.summary : @"(no summary)"];
    if (p.detail.length) [s appendFormat:@"\n%@\n", p.detail];
    [s appendString:@"\n— Read-only jailed browser: package installation is disabled (port of SileoJailed). —"];
    tv.text = s;
}
@end

#pragma mark - Sileo repository browser

@interface CYSileoRepoViewController () <UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating>
@property (nonatomic, strong) NSArray<CYSileoSource *> *sources;
@property (nonatomic, copy) NSArray<CYSileoPackage *> *packages;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, copy) NSString *query;
@property (nonatomic) BOOL refreshing;
@end

@implementation CYSileoRepoViewController

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) self.title = @"Sileo Repo Browser";
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                            target:self
                                                                                            action:@selector(addSourceTapped)];
    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = @"Search packages";
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    [self reloadModel];
}

- (void)reloadModel
{
    self.sources = [CYSileoBrowser.shared sources];
    NSArray<CYSileoPackage *> *all = self.query.length ?
        [CYSileoBrowser.shared searchPackages:self.query] : [CYSileoBrowser.shared allPackages];
    self.packages = all.count > 400 ? [all subarrayWithRange:NSMakeRange(0, 400)] : all;
    [self.tableView reloadData];
}

- (void)addSourceTapped
{
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Add Repository"
                                                               message:@"HTTPS APT/Sileo repository URL"
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"https://repo.example.com/";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.keyboardType = UIKeyboardTypeURL;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Name (optional)";
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Add" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *url = ac.textFields.firstObject.text ?: @"";
        NSString *name = ac.textFields.lastObject.text ?: @"";
        NSString *err = nil;
        if (![CYSileoBrowser.shared addSourceURL:url name:name error:&err]) {
            [weakSelf showMessage:@"Could not add source" detail:err ?: @"Invalid URL"];
            return;
        }
        [weakSelf reloadModel];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)showMessage:(NSString *)title detail:(NSString *)detail
{
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:detail
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)refreshSources:(NSArray<CYSileoSource *> *)targets
{
    if (self.refreshing || targets.count == 0) return;
    self.refreshing = YES;
    self.navigationItem.prompt = @"Refreshing repositories…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        for (CYSileoSource *s in targets) {
            NSString *err = nil;
            BOOL ok = [CYSileoBrowser.shared refreshSource:s error:&err];
            [lines addObject:[NSString stringWithFormat:@"%@: %@", s.name,
                              ok ? [NSString stringWithFormat:@"%lu packages", (unsigned long)s.packageCount]
                                 : (err ?: @"failed")]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.refreshing = NO;
            self.navigationItem.prompt = nil;
            [self reloadModel];
            self.navigationItem.prompt = [lines componentsJoinedByString:@"  ·  "];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!self.refreshing) self.navigationItem.prompt = nil;
            });
        });
    });
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
    self.query = searchController.searchBar.text ?: @"";
    [self reloadModel];
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section == 0) return 1;
    if (section == 1) return (NSInteger)self.sources.count;
    return (NSInteger)self.packages.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (section == 0) return @"Repository Index (read-only)";
    if (section == 1) return @"Sources";
    return self.query.length ? [NSString stringWithFormat:@"Search results (%lu)", (unsigned long)self.packages.count]
                             : [NSString stringWithFormat:@"Packages (%lu%@)", (unsigned long)self.packages.count,
                                self.packages.count >= 400 ? @", capped" : @""];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == 0) return @"Jailed Sileo-style browser (SileoJailed): repos are browsed and searched read-only; package installation is intentionally disabled.";
    if (section == 2 && self.packages.count == 0) return @"Tap Refresh All Sources, then browse or search packages.";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"refresh"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"refresh"];
        cell.textLabel.text = self.refreshing ? @"Refreshing…" : @"Refresh All Sources";
        cell.textLabel.textColor = self.view.tintColor;
        cell.detailTextLabel.text = @"Fetches Packages / Packages.gz / .bz2 / .xz over HTTPS";
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        cell.accessoryView = nil;
        cell.selectionStyle = self.refreshing ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if (indexPath.section == 1) {
        CYSileoSource *s = self.sources[indexPath.row];
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"source"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"source"];
        cell.textLabel.text = s.name;
        cell.textLabel.textColor = UIColor.labelColor;
        if (s.lastError.length) {
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ — %@", s.url, s.lastError];
            cell.detailTextLabel.textColor = UIColor.systemRedColor;
        } else if (s.refreshed) {
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ — %lu packages (tap to refresh)", s.url, (unsigned long)s.packageCount];
            cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        } else {
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ — not refreshed (tap to refresh)", s.url];
            cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        }
        cell.detailTextLabel.numberOfLines = 0;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    CYSileoPackage *p = self.packages[indexPath.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"package"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"package"];
    cell.textLabel.text = p.name;
    cell.textLabel.textColor = UIColor.labelColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@  v%@  ·  %@\n%@", p.packageID, p.version.length ? p.version : @"?",
                                 p.repoName ?: @"", p.summary.length ? p.summary : @"(no summary)"];
    cell.detailTextLabel.numberOfLines = 2;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        [self refreshSources:self.sources];
        return;
    }
    if (indexPath.section == 1) {
        [self refreshSources:@[ self.sources[indexPath.row] ]];
        return;
    }
    CYSileoPackageDetailViewController *d = [CYSileoPackageDetailViewController new];
    d.package = self.packages[indexPath.row];
    [self.navigationController pushViewController:d animated:YES];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section != 1) return nil;
    CYSileoSource *s = self.sources[indexPath.row];
    if (s.builtin) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                      title:@"Remove"
                                                                    handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        [CYSileoBrowser.shared removeSourceURL:s.url];
        [weakSelf reloadModel];
        done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[ del ]];
}

@end
