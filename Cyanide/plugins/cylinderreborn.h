//
//  cylinderreborn.h
//  Cyanide
//
//  Built-in port of Cylinder Reborn from SileoJailed
//  (github.com/jaycetheog081-ux/SileoJailed, L1ght original): live Home Screen
//  page-transition effects (Cube, Page Turn, Fade, Zoom, Wave) driven purely
//  through RemoteCall. A live loop reads the Home Screen scroll view's
//  contentOffset and writes CATransform3D + opacity onto each page's layer.
//

#ifndef cylinderreborn_h
#define cylinderreborn_h

#import <stdbool.h>

// Style: 0 Cube, 1 Page Turn, 2 Fade, 3 Zoom, 4 Wave.
bool cylinderreborn_apply_in_session(int style);
// One animation step (called by the live loop inside an open session).
bool cylinderreborn_tick_in_session(void);
// Restore identity transforms and drop cached views.
bool cylinderreborn_stop_in_session(void);
void cylinderreborn_forget_remote_state(void);
bool cylinderreborn_has_state(void);

#endif /* cylinderreborn_h */
