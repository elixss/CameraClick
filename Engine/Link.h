// SPDX-License-Identifier: GPL-3.0-only
// Link.h - Camera Control clicks -> actions, inside SpringBoard (Link.m)
#import <Foundation/Foundation.h>
#include <stdbool.h>

typedef NS_ENUM(NSInteger, CCAction) {
    CCActionNone,
    CCActionActionButton,       // what Settings > Action Button says, e.g. a shortcut
    CCActionFlashlight,
    CCActionSilentMode,
    CCActionCamera,             // the app chosen in iOS's Camera Control settings
};

// iPhone Duo: the picture of an action is drawn around the camera. Set before cc_link.
extern bool cc_attached_pill;
extern const char *_Nonnull cc_ringer_class, *_Nonnull cc_prominent[4];        // names, changed by the self test only

#define CC_LINKED "io.github.elixss.cameraclick.linked"      // notify(3) name, state 1 while SpringBoard has the link

// Connects one, two and three clicks. Replaces an earlier link, also one made by Camera Torch.
// `application` 0 = SpringBoard's own; the self test passes a model. nil = linked, else what went wrong.
NSString *_Nullable cc_link(CCAction one, CCAction two, CCAction three, uint64_t application);
NSString *_Nullable cc_unlink(uint64_t application);
// SpringBoard shuts iOS down in the ordinary way and starts it again. nil = asked for; it takes a few seconds.
NSString *_Nullable cc_restart_iphone(void);
