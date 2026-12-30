//
//  dock3d.h
//  Cyanide
//
//  Built-in port of Dock 3D from SileoJailed
//  (github.com/jaycetheog081-ux/SileoJailed, L1ght original): applies a
//  perspective CATransform3D to the Dock's SBIconListView layer and re-applies
//  it periodically so SpringBoard layout passes do not flatten it.
//

#ifndef dock3d_h
#define dock3d_h

#import <stdbool.h>

// intensity: 0.2..1.0 (tilt angle 0.32 * intensity radians).
bool dock3d_apply_in_session(double intensity);
bool dock3d_tick_in_session(void);
bool dock3d_stop_in_session(void);
void dock3d_forget_remote_state(void);
bool dock3d_has_state(void);

#endif /* dock3d_h */
