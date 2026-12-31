// SPDX-License-Identifier: GPL-3.0-only
#import "Activate.h"
#import "Link.h"
#import "Inject.h"
#import "Kernel.h"
#import "Gestalt.h"
#include <fcntl.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <time.h>
#include <notify.h>
#include <unistd.h>
#include <stdatomic.h>

// ---------------- log ----------------
static NSMutableString *g_text;
NSURL *app_log_file(void) { return [[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"cameraclick.log"]; }
void app_log(const char *line) {
    static FILE *f; static dispatch_once_t once; dispatch_once(&once, ^{ g_text = [NSMutableString string]; f = fopen(app_log_file().fileSystemRepresentation, "a"); });
    @synchronized (g_text) {
        [g_text appendFormat:@"%@\n", @(line) ?: @"(not UTF-8)"];
#ifdef CC_SELFTEST
        puts(line); fflush(stdout);
#endif
        if (!f) return; time_t now = time(NULL); static time_t last;
        if (now / 60 != last) { last = now / 60; struct tm tm; char t[48]; localtime_r(&now, &tm); strftime(t, sizeof t, "[TIME] %Y-%m-%d %H:%M", &tm); fprintf(f, "%s\n", t); }
        // on the disk at once: after a kernel panic this is the only record of how far a run got
        fprintf(f, "%s\n", line); fflush(f); fcntl(fileno(f), F_FULLFSYNC);
    }
}
NSString *app_log_text(void) { if (!g_text) return @""; @synchronized (g_text) { return [g_text copy]; } }

// ---------------- device, boot ----------------
static NSString *ctl(const char *name) { char b[128] = {0}; size_t n = sizeof b - 1; return sysctlbyname(name, b, &n, NULL, 0) ? @"" : @(b); }
bool cc_supported(void) {
#if __has_feature(ptrauth_calls)
    NSString *key = [NSString stringWithFormat:@"%@/%@", ctl("hw.machine"), ctl("kern.osversion")];
    return [@[@"iPhone18,2/24B156", @"iPhone19,4/24B91034"] containsObject:key];
#else
    return false;
#endif
}
static struct timeval boot_time(void) { struct timeval t = {0}; size_t n = sizeof t; sysctlbyname("kern.boottime", &t, &n, NULL, 0); return t; }
// Which start of the iPhone a mark belongs to. An app may not read kern.bootsessionuuid, and kern.boottime moves by a
// second or so whenever the clock is corrected: two times within a minute are the same start.
static BOOL same_boot(double a, double b) { return a > 0 && b > 0 && fabs(a - b) < 60; }
static BOOL marked(NSString *key) { NSString *v = [NSUserDefaults.standardUserDefaults stringForKey:key]; if ([v hasPrefix:@"boot-"]) v = [v substringFromIndex:5]; return same_boot(v.doubleValue, (double)boot_time().tv_sec); }
static void mark(NSString *key, BOOL on) { NSUserDefaults *d = NSUserDefaults.standardUserDefaults; if (on) [d setDouble:(double)boot_time().tv_sec forKey:key]; else [d removeObjectForKey:key]; CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication); }
bool cc_active(void) {
    if (!marked(@"active.boot")) return false; if (![NSUserDefaults.standardUserDefaults boolForKey:@"active.told"]) return true;      // linked by a version that did not tell
    int token; uint64_t on = 0; if (notify_register_check(CC_LINKED, &token)) return true; notify_get_state(token, &on); notify_cancel(token); return on == 1;
}
bool cc_needs_restart(void) { return marked(@"failed.boot"); }
bool cc_connected(void) { return g_inj_ready != 0; }
// Right after a restart SpringBoard's threads come and go. Reading one that has just ended is a kernel panic.
int cc_settle_seconds(void) { long up = time(NULL) - boot_time().tv_sec; return up < 0 || up > 180 ? 0 : (int)(180 - up); }

// ---------------- activate ----------------
// The preview: iPhone Duo without the Action Button setting, on any iPhone. No path leads to the kernel from here.
static bool g_demo_changed;
bool cc_demo(void) {
#ifdef CC_SELFTEST
    static bool on; static dispatch_once_t once; dispatch_once(&once, ^{ on = [NSProcessInfo.processInfo.arguments containsObject:@"demo-button"]; }); return on;
#else
    return false;
#endif
}
static NSString *demo(void) { app_log("[DEMO] nothing was done"); sleep(3); return nil; }
static int g_boot_result;
static void hook(void) { g_boot_result = inject_bootstrap(); }
static NSString *connect_springboard(void) {
    if (cc_demo()) return @"Preview only.";
    if (g_inj_ready) return nil;
    if (!cc_supported()) return @"This iPhone or iOS version is not supported.";
    if (cc_needs_restart()) return @"The last attempt failed. Restart the iPhone before you try again.";
    if (cc_button_changed()) return @"The Action Button setting was changed. Restart the iPhone first.";
    for (int left; (left = cc_settle_seconds()) > 0;) [NSThread sleepForTimeInterval:MIN(left, 5)];
    // Marked before the first step and cleared after the last one: a run that ends in a freeze counts as failed too.
    mark(@"failed.boot", YES); g_boot_result = -1; int k = kernel_run(hook);
    if (k || g_boot_result || !g_inj_ready) return @"The connection to SpringBoard failed. Restart the iPhone before you try again.";
    mark(@"failed.boot", NO); return nil;
}
bool cc_button_optional(void) { return cc_demo() || [ctl("hw.machine") isEqual:@"iPhone19,4"]; }
bool cc_button_present(void) { return !cc_demo() && gestalt_has_action_button(); }
bool cc_button_changed(void) { return cc_demo() ? g_demo_changed : marked(@"button.boot"); }
static NSString *button_set(bool on) {
    if (cc_demo()) { demo(); g_demo_changed = true; return nil; }
    if (!cc_supported() || !cc_button_optional()) return @"This iPhone or iOS version is not supported.";
    NSString *no = connect_springboard(); if (no) return no;          // also takes the read-write access to the file
    NSString *e = gestalt_write(kGestaltPath, [app_log_file().URLByDeletingLastPathComponent URLByAppendingPathComponent:@"mobilegestalt-backup.plist"], on);
    if (e) return e;
    mark(@"button.boot", YES); app_log("=== changed, restarting ==="); sync();
    cc_restart_iphone(); return nil;            // a failure is in the log; the app then asks for a restart by hand
}
static NSObject *gate(void) { static NSObject *g; static dispatch_once_t once; dispatch_once(&once, ^{ g = [NSObject new]; }); return g; }
NSString *cc_activate(CCAction one, CCAction two, CCAction three) { @synchronized (gate()) {
    cc_attached_pill = cc_button_optional();        // iPhone Duo
    NSString *e = connect_springboard() ?: cc_link(one, two, three, 0); if (!e) { mark(@"active.boot", YES); [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"active.told"]; }
    app_log(e ? "=== failed ===" : "=== active ==="); return e;
} }
NSString *cc_deactivate(void) { @synchronized (gate()) {
    NSString *e = connect_springboard() ?: cc_unlink(0); if (!e) mark(@"active.boot", NO);
    app_log(e ? "=== failed ===" : "=== off ==="); return e;
} }
NSString *cc_button_set(bool on) { @synchronized (gate()) { NSString *e = button_set(on); if (e) app_log("=== failed ==="); return e; } }

#ifdef CC_SELFTEST
#import "link_model.h"
#endif
void cc_launch(void) {
    app_log([NSString stringWithFormat:@"=== CameraClick %@ on %@ / %@, %ld s after the start, action button %d ===", NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"], ctl("hw.machine"), ctl("kern.osversion"), time(NULL) - boot_time().tv_sec, cc_button_present()].UTF8String);
#ifdef CC_SELFTEST
    // the real pump and the real link against models inside this app: no kernel access
    if ([NSProcessInfo.processInfo.arguments containsObject:@"selftest"]) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (inject_local()) { app_log("[TEST] RESULT: FAILED: no local pump"); return; }
        double t = CFAbsoluteTimeGetCurrent(); link_self_test(^(NSString *l) { app_log(l.UTF8String); }, NO); app_log([NSString stringWithFormat:@"[TEST] %.1f s", CFAbsoluteTimeGetCurrent() - t].UTF8String); });
#endif
}
