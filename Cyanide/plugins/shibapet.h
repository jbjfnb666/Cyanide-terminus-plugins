//
//  shibapet.h
//  Cyanide
//
//  Built-in port of ShibaPet (github.com/fucknima/ShibaPet): a Mugi shiba
//  desktop pet living on SpringBoard's Home Screen, built entirely through
//  RemoteCall (UIWindow + UIImageView frame animations + UIKit gesture
//  recognizers). Sprites are served to SpringBoard from a loopback HTTP
//  server inside Cyanide, exactly like the original app.
//

#ifndef shibapet_h
#define shibapet_h

#import <stdbool.h>
#import <Foundation/Foundation.h>

// Place / refresh the pet inside an open SpringBoard session. A previously
// placed pet is removed first, so re-running never stacks two pets.
bool shibapet_apply_in_session(void);

// Hide the pet placed by this app in the current SpringBoard.
bool shibapet_stop_in_session(void);

// Forget cached remote window pointers (SpringBoard restart / cleanup).
void shibapet_forget_remote_state(void);

// True when a pet window placed by this app is known for the current
// SpringBoard process.
bool shibapet_has_state(void);

// Local HTTP port serving /sprites.bplist (0 when the server is not running).
int shibapet_sprite_port(void);

// Localized (debug/self-test) sprite blob count in the bundled binary plist.
NSUInteger shibapet_sprite_blob_count(void);

#endif /* shibapet_h */
