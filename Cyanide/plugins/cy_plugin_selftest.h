//
//  cy_plugin_selftest.h
//  Cyanide
//
//  Hidden on-device validation hook for the built-in plugin suite. Launched
//  with -CyanidePluginsSelfTest YES it runs inside Cyanide's normal run (after
//  the kernel primitive stage and the SpringBoard channel open), exercises
//  every plugin through Cyanide's own kernel R/W + SpringBoard session, and
//  stops everything it started. No plugin uses its own exploit chain.
//

#ifndef cy_plugin_selftest_h
#define cy_plugin_selftest_h

#import <Foundation/Foundation.h>

// Runs while the caller holds the SpringBoard RemoteCall session (and the RC
// lock). Returns YES when every plugin check passed.
BOOL cy_plugins_self_test_locked(void);

// After the SpringBoard session has been closed: network + parser checks for
// the Sileo repository browser.
BOOL cy_plugins_network_self_test(void);

#endif /* cy_plugin_selftest_h */
