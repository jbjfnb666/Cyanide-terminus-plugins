//
//  snowhelper.h
//  Cyanide
//
//  Built-in port of SnowHelper (github.com/jiuyi155/SnowHelper): Stella-style
//  3D snowfall on SpringBoard's Home Screen, Lock Screen and Dock using
//  CAEmitterLayer / CAEmitterCell, installed purely through RemoteCall.
//  Runs inside Cyanide's normal SpringBoard session (Duo on Terminus).
//

#ifndef snowhelper_h
#define snowhelper_h

#import <stdbool.h>
#import <Foundation/Foundation.h>

// Apply or hot-update the snowfall inside an open SpringBoard session.
//   colorIndex: 0 white, 1 ice blue, 2 cherry pink, 3 gold
//   density: 1..80 (birthRate), speed: 5..100, wind: -80..80
//   behind: YES inserts the snow behind Home Screen icons
//   dockSnow: also snow inside the Dock bar
bool snowhelper_apply_in_session(int colorIndex, double density, double speed,
                                 double wind, bool behind, bool dockSnow);

// Remove every snow layer installed by this app in the current SpringBoard.
bool snowhelper_stop_in_session(void);

// Forget cached remote layer addresses (SpringBoard restart / cleanup).
void snowhelper_forget_remote_state(void);

// True when a snowfall installed by this app is believed to be live in the
// current SpringBoard process.
bool snowhelper_has_state(void);

#endif /* snowhelper_h */
