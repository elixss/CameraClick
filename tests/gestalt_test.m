// SPDX-License-Identifier: GPL-3.0-only
// Runs on the Mac, on made-up files.
#import "Gestalt.h"
#import <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>
void app_log(const char *l) { puts(l); }
#define T(c) do { if (!(c)) { printf("FAILED line %d: %s\n", __LINE__, #c); return 1; } } while (0)
int main(void) { @autoreleasepool {
    const char *s = "MGCopyAnswerRingerButtonCapability"; uint8_t h[16];
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5(s, (CC_LONG)strlen(s), h); NSString *key = [[[NSData dataWithBytes:h length:16] base64EncodedStringWithOptions:0] substringToIndex:22];
    NSDictionary *root = @{ @"CacheVersion": @"24B91034", @"CacheUUID": @"X", @"CacheData": [NSMutableData dataWithLength:4000], @"CacheExtra": @{ @"a": @1, @"b": @"text", @"c": @{ @"d": @[ @1, @2 ] } } };
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString], *path = [dir stringByAppendingPathComponent:@"mg.plist"]; NSURL *backup = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"backup"]];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    for (int xml = 0; xml < 2; xml++) {
        NSData *file = [NSPropertyListSerialization dataWithPropertyList:root format:xml ? NSPropertyListXMLFormat_v1_0 : NSPropertyListBinaryFormat_v1_0 options:0 error:nil]; [NSFileManager.defaultManager removeItemAtURL:backup error:nil];
        T([file writeToFile:path atomically:NO]); chmod(path.UTF8String, 0640); struct stat a, b; stat(path.UTF8String, &a);
        T(!gestalt_write(path, backup, true)); stat(path.UTF8String, &b); T(a.st_ino == b.st_ino && a.st_mode == b.st_mode);
        NSMutableDictionary *now = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy]; NSMutableDictionary *extra = [now[@"CacheExtra"] mutableCopy];
        T([extra[key] isEqual:@1]); [extra removeObjectForKey:key]; now[@"CacheExtra"] = extra; T([now isEqual:root]);     // nothing else changed
        T([[NSData dataWithContentsOfURL:backup] isEqual:file]);
        T(!gestalt_write(path, backup, true)); T([[NSData dataWithContentsOfURL:backup] isEqual:file]);                    // twice; the first backup stays
        T(!gestalt_write(path, backup, false)); T([[NSDictionary dictionaryWithContentsOfFile:path] isEqual:root]);
    }
    // files that are not understood stay untouched
    for (NSData *bad in @[ [@"garbage" dataUsingEncoding:NSUTF8StringEncoding], [NSPropertyListSerialization dataWithPropertyList:@{ @"CacheExtra": @{} } format:NSPropertyListXMLFormat_v1_0 options:0 error:nil], [NSPropertyListSerialization dataWithPropertyList:@[ @1 ] format:NSPropertyListXMLFormat_v1_0 options:0 error:nil] ]) {
        [bad writeToFile:path atomically:NO]; T(gestalt_write(path, backup, true)); T([[NSData dataWithContentsOfFile:path] isEqual:bad]); }
    T(gestalt_write([dir stringByAppendingPathComponent:@"none"], backup, true)); T(!gestalt_edit(NSData.data, true));
    [NSFileManager.defaultManager removeItemAtPath:dir error:nil]; puts("gestalt: all checks passed"); return 0; } }
