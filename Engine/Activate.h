// SPDX-License-Identifier: GPL-3.0-only
// Activate.h - what the app's screens use
#import <Foundation/Foundation.h>
#include <stdbool.h>
#import "Link.h"
NS_ASSUME_NONNULL_BEGIN
bool cc_supported(void);                    // this device and iOS build were checked
bool cc_active(void);                       // linked since the last restart
bool cc_needs_restart(void);                // a run failed since the last restart
bool cc_connected(void);                    // the call channel is open: a new choice needs no exploit
int  cc_settle_seconds(void);               // how long SpringBoard should still be left alone after a restart
// These block: not on the main thread. nil = done.
NSString *_Nullable cc_activate(CCAction one, CCAction two, CCAction three);
NSString *_Nullable cc_deactivate(void);

// iPhone Duo has no button, but the software for it (Gestalt.h). The change needs a restart.
bool cc_button_optional(void);              // this iPhone is a Duo
bool cc_button_present(void);
bool cc_button_changed(void);               // changed since the last restart: restart before anything else
// Blocks. Connects to SpringBoard first, then writes, then has SpringBoard restart the iPhone: without the connection
// nothing is changed. nil = written and the restart asked for. When the iPhone does not restart, the user has to.
NSString *_Nullable cc_button_set(bool on);
void app_log(const char *line);
NSString *app_log_text(void);
NSURL *app_log_file(void);
bool cc_demo(void);                         // SELFTEST=1 build, launch argument "demo-button": shows the iPhone Duo steps, changes nothing
void cc_launch(void);                       // log header; launch argument "selftest" in a SELFTEST=1 build
NS_ASSUME_NONNULL_END
