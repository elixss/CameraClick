// SPDX-License-Identifier: GPL-3.0-only
// Gestalt.h - the Action Button capability of iPhone Duo (Gestalt.m)
#import <Foundation/Foundation.h>
#include <stdbool.h>
NS_ASSUME_NONNULL_BEGIN
bool gestalt_has_action_button(void);               // what this system answers right now
// The cache file with the capability set or removed. nil: not a file this app understands.
NSData *_Nullable gestalt_edit(NSData *file, bool on);
// Needs read-write access to the file. nil = written and read back. `backup`: the first original is kept there.
NSString *_Nullable gestalt_write(NSString *path, NSURL *backup, bool on);
extern NSString *const kGestaltPath;
NS_ASSUME_NONNULL_END
