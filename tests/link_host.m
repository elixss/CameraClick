// SPDX-License-Identifier: GPL-3.0-only
#import "link_model.h"
void app_log(const char *l) { }
// the Mac's shared cache lacks SpringBoard's selectors; locally every address is good
int main(void) { @autoreleasepool { return link_self_test(^(NSString *l) { puts(l.UTF8String); }, YES) != nil; } }
