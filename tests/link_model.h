// SPDX-License-Identifier: GPL-3.0-only
// Models of the SpringBoard classes that Link.m talks to: same names, ivars and selectors. Used by the host test and by
// the loopback self test on the phone (launch argument "selftest"), which sends every call through the real pump.
#import <Foundation/Foundation.h>
NSString *link_self_test(void (^record)(NSString *line), BOOL faults);       // nil = passed
