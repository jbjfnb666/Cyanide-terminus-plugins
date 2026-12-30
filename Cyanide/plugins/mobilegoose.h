//
//  mobilegoose.h
//  Cyanide
//
//  Built-in port of MobileGoose from SileoJailed
//  (github.com/jaycetheog081-ux/SileoJailed, L1ght original, after pixelomer's
//  MobileGoose): a transparent SpringBoard overlay window walks a goose around
//  the screen with random turns and HONK bubbles, entirely through RemoteCall.
//

#ifndef mobilegoose_h
#define mobilegoose_h

#import <stdbool.h>

bool mobilegoose_apply_in_session(void);
bool mobilegoose_tick_in_session(void);
bool mobilegoose_stop_in_session(void);
void mobilegoose_forget_remote_state(void);
bool mobilegoose_has_state(void);

#endif /* mobilegoose_h */
