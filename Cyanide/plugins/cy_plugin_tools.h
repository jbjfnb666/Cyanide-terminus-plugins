//
//  cy_plugin_tools.h
//  Cyanide
//
//  Screens for the built-in tool plugins:
//    * CYKernelManagerViewController  (ios-kernel-manager)
//    * CYProcMemViewController       (yniu6921-Terminus process memory reader)
//    * CYSileoRepoViewController     (SileoJailed repository browser)
//
//  All kernel work goes through Cyanide's own explicit kernel-access gate
//  (settings_ensure_explicit_krw_async) and the app's existing kernel R/W
//  session; nothing here starts a second exploit chain.
//

#ifndef cy_plugin_tools_h
#define cy_plugin_tools_h

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface CYConsoleViewController : UIViewController
@property (nonatomic, readonly) UITextView *logView;
@property (nonatomic, readonly) BOOL busy;

- (instancetype)initWithConsoleTitle:(NSString *)title;
- (void)appendLog:(NSString *)text;
- (void)appendLogAndScroll:(NSString *)text;
- (UIButton *)addButtonWithTitle:(NSString *)title action:(void (^)(void))action;
- (void)promptWithTitle:(NSString *)title
                message:(NSString *)message
            placeholder:(NSString *)placeholder
                handler:(void (^)(NSString *text))handler;
- (void)confirmWithTitle:(NSString *)title
                 message:(NSString *)message
             actionTitle:(NSString *)actionTitle
                 handler:(void (^)(void))handler;
// Explicit kernel-access gate (Cyanide's own exploit path / live session),
// then runs `work` on a background queue. `work` receives a mutable buffer to
// fill with output; the buffer is appended to the log on the main queue.
- (void)runWithKernel:(NSString *(^)(void))work;
// Runs `work` inside Cyanide's normal SpringBoard tool session
// (settings_springboard_tool_async: kernel access + an open RemoteCall
// session, closed afterwards unless a live tweak holds it). Used by Process
// Memory, whose remote_read/remote_write need the live target session.
- (void)runWithSpringBoard:(NSString *(^)(void))work;
@end

@interface CYKernelManagerViewController : CYConsoleViewController
@end

@interface CYProcMemViewController : CYConsoleViewController
@end

@interface CYSileoRepoViewController : UITableViewController
- (instancetype)init;
@end

NS_ASSUME_NONNULL_END

#endif /* cy_plugin_tools_h */
