// SPDX-License-Identifier: GPL-3.0-only
// Gestalt.m - iPhone Duo has the software of the Action Button but no button, so SpringBoard does not create
// SBActionHardwareButton. It decides that once, when it starts, by the MobileGestalt answer RingerButtonCapability
// (SBUIHasHIDRingerButton). The answer can be set in MobileGestalt's cache file, dictionary CacheExtra - the way
// Samae's "Action Button" switch does it. It stays over restarts and takes effect with the next one.
#import "Gestalt.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

extern void app_log(const char *line);
NSString *const kGestaltPath = @"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist";
// base64(md5("MGCopyAnswer" "RingerButtonCapability")), first 22 characters
static NSString *const kKey = @"cT44WE1EohiwRzhsZ8xEsw";

bool gestalt_has_action_button(void) {
    static bool (*answer)(CFStringRef); static dispatch_once_t once;
    dispatch_once(&once, ^{ void *h = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY); if (h) answer = (bool (*)(CFStringRef))dlsym(h, "MGGetBoolAnswer"); });
    return answer && answer(CFSTR("RingerButtonCapability"));
}

static NSDictionary *parse(NSData *d, NSPropertyListFormat *f) {
    id root = d.length ? [NSPropertyListSerialization propertyListWithData:d options:0 format:f error:nil] : nil;
    return [root isKindOfClass:NSDictionary.class] && [root[@"CacheExtra"] isKindOfClass:NSDictionary.class] && [root[@"CacheExtra"] count] && [root[@"CacheData"] isKindOfClass:NSData.class] ? root : nil;
}
NSData *gestalt_edit(NSData *file, bool on) {
    NSPropertyListFormat f = NSPropertyListBinaryFormat_v1_0; NSDictionary *root = parse(file, &f); if (!root) return nil;
    NSMutableDictionary *extra = [root[@"CacheExtra"] mutableCopy], *out = [root mutableCopy];
    if (on) extra[kKey] = @1; else [extra removeObjectForKey:kKey];
    out[@"CacheExtra"] = extra; return [NSPropertyListSerialization dataWithPropertyList:out format:f options:0 error:nil];
}

// In place, so that owner, mode and protection class of the file stay as they are. No truncation before the new
// content is in: at no moment is the file empty.
static BOOL store(int fd, NSData *d) {
    for (size_t at = 0; at < d.length;) { ssize_t n = pwrite(fd, (const char *)d.bytes + at, d.length - at, (off_t)at); if (n <= 0) return NO; at += (size_t)n; }
    return !ftruncate(fd, (off_t)d.length) && !fsync(fd) && fcntl(fd, F_FULLFSYNC) != -1;
}
static NSData *load(int fd) {
    struct stat s; if (fstat(fd, &s) || s.st_size <= 0 || s.st_size > 16 << 20) return nil;
    NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)s.st_size]; return pread(fd, d.mutableBytes, d.length, 0) == (ssize_t)d.length ? d : nil;
}
NSString *gestalt_write(NSString *path, NSURL *backup, bool on) {
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_NOFOLLOW | O_CLOEXEC); int err = errno;
    if (fd < 0) { app_log([NSString stringWithFormat:@"[MG] open: errno %d", err].UTF8String); return @"The Action Button setting could not be opened. Nothing was changed."; }
    NSData *old = load(fd), *new = old ? gestalt_edit(old, on) : nil; NSString *e = nil;
    if (!new) e = @"The Action Button setting has an unknown format. Nothing was changed.";
    else if (![NSFileManager.defaultManager fileExistsAtPath:backup.path] && ![old writeToURL:backup options:NSDataWritingAtomic error:nil]) e = @"No backup could be saved. Nothing was changed.";
    else if (!store(fd, new) || ![load(fd) isEqual:new]) {
        BOOL back = store(fd, old) && [load(fd) isEqual:old]; app_log(back ? "[MG] write failed, the original is back" : "[MG] write failed AND the original could not be put back");
        e = back ? @"The Action Button setting could not be saved. Nothing was changed." : @"The Action Button setting could not be saved or put back. Do not restart. Open the log."; }
    close(fd); app_log([NSString stringWithFormat:@"[MG] action button %s: %@ (%lu -> %lu bytes)", on ? "on" : "off", e ?: @"written and read back", (unsigned long)old.length, (unsigned long)new.length].UTF8String); return e;
}
