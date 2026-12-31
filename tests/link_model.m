// SPDX-License-Identifier: GPL-3.0-only
#if defined(CC_DIRECT) || defined(CC_SELFTEST)
#import "link_model.h"
#import "Link.h"
#import <objc/runtime.h>
#include <notify.h>
static NSMutableString *gLog; static double gLast;
static void note(NSString *s) { [gLog appendString:s]; if (!NSThread.isMainThread) [gLog appendString:@"!"]; gLast = CFAbsoluteTimeGetCurrent(); }
// The parts behind the banner: the control previews through its coordinator, or performs without one.
@interface CCMSource : NSObject { @public id _action; } @end
@implementation CCMSource
- (id)selectedSystemAction { return _action; }
@end
@interface CCMControl : NSObject { @public id _previewCoordinator; CCMSource *_dataSource; } @end
@implementation CCMControl @end
@interface CCMBanner : NSObject { @public id _action; BOOL _shown; } @end
@implementation CCMBanner
+ (NSString *)requesterIdentifier { return @"ccm"; }
- (id)initWithSystemAction:(id)a { if ((self = [super init])) _action = a; return self; }
- (id)systemAction { return _action; }
- (BOOL)isPresentableAppearingOrAppeared { return _shown; }
@end
@interface CCMWho : NSObject { @public NSString *_r; } @end
@implementation CCMWho
+ (id)identificationWithRequesterIdentifier:(NSString *)r { CCMWho *w = [self new]; w->_r = r; return w; }
@end
@interface CCMBanners : NSObject { @public CCMBanner *_now; double _since, _for; } @end
@implementation CCMBanners
- (BOOL)postPresentable:(CCMBanner *)p withOptions:(NSUInteger)o userInfo:(id)u error:(NSError **)e { note(_now || o != 1 || u || e || ![p isKindOfClass:CCMBanner.class] ? @"?" : [p->_action isEqual:@"one"] ? @"1" : @"2"); _now = p; p->_shown = YES; _since = CFAbsoluteTimeGetCurrent(); return YES; }
- (id)revokePresentablesWithIdentification:(CCMWho *)w reason:(NSString *)r options:(NSUInteger)o userInfo:(id)u error:(NSError **)e { if (_now && [w->_r isEqual:@"ccm"]) { _for = CFAbsoluteTimeGetCurrent() - _since; _now->_shown = NO; _now = nil; note(@"."); } return nil; }
@end
@interface CCMActionButton : NSObject { @public id _buttonActiveAssertion; BOOL _suppressed, _suppressNext, _performed; double _shown, _since; CCMControl *_systemActionControl; } @end
@implementation CCMActionButton     // the state machine of the three native methods
- (void)performActionsForButtonDown:(id)e { if (_buttonActiveAssertion || e) { note(@"?"); return; } _buttonActiveAssertion = [NSObject new]; _suppressed = _suppressNext; _performed = NO; _since = CFAbsoluteTimeGetCurrent(); }
- (void)performActionsForButtonLongPress:(id)e { if (!_systemActionControl->_previewCoordinator) { note(@"?crash"); return; } if (_suppressed || _performed) { note(@"s"); return; } _performed = YES; note(@"B"); }
- (void)performActionsForButtonUp:(id)e { if (cc_banner && CFAbsoluteTimeGetCurrent() - _since > 0.1) note(@"i"); if (!_buttonActiveAssertion) note(@"?"); _buttonActiveAssertion = nil; _shown = CFAbsoluteTimeGetCurrent() - _since; }
@end
@interface CCMFlashlight : NSObject @end
@implementation CCMFlashlight
- (void)flashlightActivityElementRequestsTogglingFlashlight:(id)s { note(@"F"); }
@end
// iOS's picture for Silent Mode; the ringer control is the delegate
static int gPictures;
@interface CCMPicture : NSObject { @public BOOL _silent, _previewing, _hud; __unsafe_unretained id _delegate; } @end
@interface CCMRinger : NSObject { @public BOOL _ringerMuted; CCMPicture *_ringerAlertElement; __weak CCMPicture *_ringerHUDViewController; CCMPicture *_shown; } @end
@implementation CCMPicture
- (id)init { if ((self = [super init])) gPictures++; return self; }
- (void)dealloc { gPictures--; }
- (id)initWithSource:(NSInteger)s ringerSilent:(BOOL)q forPreviewing:(BOOL)p { if ((self = [self init])) { _silent = q; if (s || p) note(@"?"); } return self; }
- (id)initWithActivatedForPreviewing:(BOOL)p { if ((self = [self init])) { _hud = YES; if (p) note(@"?"); } return self; }
- (void)setDelegate:(id)d { _delegate = d; }
- (void)setRingerSilent:(BOOL)q { _silent = q; }
- (void)presentForMuteChange:(BOOL)m { CCMRinger *r = _delegate; if (!m || (_hud ? r->_ringerHUDViewController : r->_ringerAlertElement) != self) { note(@"?"); return; } r->_shown = self; note(_hud ? (_silent ? @"H" : @"h") : (_silent ? @"E" : @"e")); }
@end
@implementation CCMRinger
- (void)vanish { _shown = nil; _ringerAlertElement = nil; }
- (void)setRingerMuted:(BOOL)m withFeedback:(BOOL)f reason:(NSString *)r clientType:(unsigned)c { note(m != _ringerMuted && f && c == 1 && [r isEqual:@"Camera Control"] ? (m ? @"M" : @"U") : @"?"); _ringerMuted = m; }
@end
@interface CCMConfig : NSObject { @public NSString *_app; } @end
@implementation CCMConfig
- (NSString *)associatedAppBundleIdentifier { return _app; }
@end
@interface CCMLight : NSObject { @public BOOL _on; } @end
@implementation CCMLight
- (BOOL)screenIsOn { return _on; }
@end
@interface CCMScene : NSObject { @public CCMLight *_light; } @end
@implementation CCMScene
- (id)backlightController { return _light; }
@end
// iOS's counting: a press lowers "remaining", at 0 iOS opens its app; 0.4 s after the last press the numbers are reset
@interface CCMCapture : NSObject { @public NSInteger _remainingClicksDownToActivateApp, _remainingClicksUpToActivateApp, _clickCountToActivateApp; CCMConfig *_configurationCoordinator; BOOL _cameraOpen; int _turn; id _buttonActiveAssertion; double _hold; CCMScene *_scene; } @end
@implementation CCMCapture
- (id)_captureButtonWindowScene { return _scene; }
- (void)simulateClickActivationLaunchForBundleIdentifier:(NSString *)b completion:(id)c {
    if (!_scene->_light->_on) { note(@"w"); dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ self->_scene->_light->_on = YES; }); return; }     // display off: only turns it on
    note(!b || c ? @"?" : _buttonActiveAssertion ? @"h" : [b isEqual:@"com.apple.camera"] ? @"C" : [b isEqual:@"x.app"] ? @"X" : @"?"); }
- (void)reset { _remainingClicksDownToActivateApp = _remainingClicksUpToActivateApp = _clickCountToActivateApp; }
- (void)press {
    id held = _buttonActiveAssertion = [NSObject new];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((_hold ?: 0.08) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (self->_buttonActiveAssertion == held) self->_buttonActiveAssertion = nil; });
    if (!_cameraOpen) { int turn = ++_turn;
        if (--_remainingClicksDownToActivateApp == 0) { note(@"i"); [self reset]; _remainingClicksDownToActivateApp = 0; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (turn == self->_turn) [self reset]; }); }
}
@end
@interface CCMCoordinator : NSObject { @public CCMFlashlight *_flashlightActivityManager; CCMRinger *_ringerControl; } @end
@implementation CCMCoordinator @end
@interface CCMApplication : NSObject { @public CCMCoordinator *_c; CCMCapture *_captureHardwareButton; CCMActionButton *_actionHardwareButton; CCMBanners *_banners; } @end
@implementation CCMApplication
- (id)appIntentsCoordinator { return _c; }
- (id)bannerManager { return _banners; }
@end
static CCMApplication *model(void) { CCMApplication *a = [CCMApplication new]; a->_c = [CCMCoordinator new]; a->_c->_flashlightActivityManager = [CCMFlashlight new]; a->_c->_ringerControl = [CCMRinger new];
    a->_captureHardwareButton = [CCMCapture new]; a->_captureHardwareButton->_clickCountToActivateApp = 1; [a->_captureHardwareButton reset]; a->_captureHardwareButton->_configurationCoordinator = [CCMConfig new]; a->_captureHardwareButton->_scene = [CCMScene new]; a->_captureHardwareButton->_scene->_light = [CCMLight new]; a->_captureHardwareButton->_scene->_light->_on = YES; a->_actionHardwareButton = [CCMActionButton new]; a->_banners = [CCMBanners new]; a->_actionHardwareButton->_systemActionControl = [CCMControl new]; a->_actionHardwareButton->_systemActionControl->_previewCoordinator = @"c"; a->_actionHardwareButton->_systemActionControl->_dataSource = [CCMSource new]; a->_actionHardwareButton->_systemActionControl->_dataSource->_action = @"one"; return a; }
#define P(a) ((uint64_t)(__bridge void *)(a))
static NSString *const kName = @"SBCaptureHardwareButtonPressNotification";
static void on_main(void (^b)(void)) { if (NSThread.isMainThread) b(); else dispatch_sync(dispatch_get_main_queue(), b); }
static void wait_s(double s) { if (NSThread.isMainThread) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; else [NSThread sleepForTimeInterval:s]; }
static CCMCapture *gCapture;
// How long the main thread stood still at most: a phone in use can hold up the app, and then the clicks come at wrong times.
static double gTick, gStall;
static void watch_main(void) { gTick = CFAbsoluteTimeGetCurrent(); NSTimer *t = [NSTimer timerWithTimeInterval:0.02 repeats:YES block:^(NSTimer *x) { double n = CFAbsoluteTimeGetCurrent(); if (n - gTick > gStall) gStall = n - gTick; gTick = n; }];
    [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes]; }
static void press(void) { on_main(^{ @autoreleasepool { [gCapture press]; [NSNotificationCenter.defaultCenter postNotificationName:kName object:nil]; } }); }
static void clicks(int n, double gap) { for (int i = 0; i < n; i++) { if (i) wait_s(gap); press(); } }

#ifdef CC_DIRECT
extern int g_cc_calls, g_cc_fail_at;
#endif
NSString *link_self_test(void (^record)(NSString *), BOOL faults) {
    __block NSString *bad = nil; gLog = [NSMutableString string]; on_main(^{ watch_main(); });
    void (^check)(NSString *, NSString *) = ^(NSString *name, NSString *want) { __block NSString *got; __block double still; on_main(^{ got = [gLog copy]; [gLog setString:@""]; still = gStall; gStall = 0; });
        BOOL ok = [got isEqual:want]; if (!ok && !bad) bad = name; record([NSString stringWithFormat:@"[TEST] %@ %@%@", ok ? @"ok  " : @"FAIL", name, ok ? @"" : [NSString stringWithFormat:@": \"%@\", expected \"%@\" (main thread stood still for %.0f ms)", got, want, still * 1e3]]); if (ok && still > 0.15) record([NSString stringWithFormat:@"[TEST]      main thread stood still for %.0f ms", still * 1e3]); };
    void (^timing)(NSString *, double, double, double) = ^(NSString *name, double from, double lo, double hi) { double t = gLast - from; BOOL ok = t >= lo && t <= hi; if (!ok && !bad) bad = name;
        record([NSString stringWithFormat:@"[TEST] %@ %@: %.0f ms", ok ? @"ok  " : @"FAIL", name, t * 1e3]); };
    NSString *(^link)(CCMApplication *, CCAction, CCAction, CCAction) = ^(CCMApplication *a, CCAction x, CCAction y, CCAction z) { NSString *e = cc_link(x, y, z, P(a)); if (e && !bad) bad = e; if (e) record([@"[TEST] FAIL link: " stringByAppendingString:e]); return e; };
    cc_ringer_classes[0] = cc_ringer_classes[1] = "CCMPicture"; CCMRinger *(^ring)(CCMApplication *) = ^(CCMApplication *x) { return x->_c->_ringerControl; };
    const CCAction B = CCActionActionButton, F = CCActionFlashlight, M = CCActionSilentMode, O = CCActionNone, C = CCActionCamera;
    CCMApplication *a = model(); CCMActionButton *b = a->_actionHardwareButton; CCMCapture *cap = a->_captureHardwareButton; double t; gCapture = cap;
    clicks(1, 0); wait_s(0.6); check(@"stock iOS opens its app", @"i");
#ifdef CC_DIRECT
    g_cc_calls = g_cc_fail_at = 0;
#endif
    // an earlier link of Samae observes with the manager itself: it must go
    on_main(^{ [NSNotificationCenter.defaultCenter addObserver:a->_c->_flashlightActivityManager selector:@selector(flashlightActivityElementRequestsTogglingFlashlight:) name:kName object:nil]; });
    if (link(a, B, F, M)) return bad;
#ifdef CC_DIRECT
    const int total = g_cc_calls; record([NSString stringWithFormat:@"[TEST] a link takes %d calls", total]);
#endif
    wait_s(0.1); check(@"nothing before a click", @"");
    t = CFAbsoluteTimeGetCurrent(); clicks(1, 0); wait_s(0.2); check(@"still waiting after 0.2 s", @""); wait_s(0.4); check(@"one click", @"B"); timing(@"one click waits for a second", t, 0.34, 0.45);
    clicks(2, 0.12); wait_s(0.6); check(@"two clicks", @"F");
    clicks(2, 0.3); wait_s(0.6); check(@"two slow clicks", @"F");
    t = CFAbsoluteTimeGetCurrent(); clicks(3, 0.12); wait_s(0.6); check(@"three clicks", @"EM"); on_main(^{ [ring(a) vanish]; }); timing(@"the third click acts at once", t + 0.24, 0, 0.09);
    clicks(3, 0.12); wait_s(0.6); check(@"three clicks again", @"eU"); clicks(3, 0.12); wait_s(0.6); check(@"while the picture is still there", @"M"); on_main(^{ @autoreleasepool { [ring(a) vanish]; } });  clicks(3, 0.12); wait_s(0.6); check(@"and once more", @"eU"); on_main(^{ @autoreleasepool { [ring(a) vanish]; } });
    clicks(4, 0.12); wait_s(0.6); check(@"four clicks are three and one", @"EMB"); on_main(^{ [ring(a) vanish]; });
    wait_s(0.2); record([NSString stringWithFormat:@"[TEST] pictures alive: %d (one belongs to the link)", gPictures]); if (gPictures != 1) bad = @"pictures are kept";
    clicks(1, 0); wait_s(0.5); clicks(1, 0); wait_s(0.6); check(@"two single clicks", @"BB");
    b->_suppressNext = YES; clicks(1, 0); wait_s(0.6); check(@"suppressed Action Button", @"s"); b->_suppressNext = NO;
    clicks(1, 0); wait_s(0.6); check(@"and the next click", @"B"); if (!b->_buttonActiveAssertion) bad = @"shown too briefly"; wait_s(0.9); if (b->_buttonActiveAssertion) bad = @"assertion kept";
    record([NSString stringWithFormat:@"[TEST] the action is shown for %.2f s", b->_shown]); if (b->_shown < 0.9 || b->_shown > 1.2) bad = @"time shown";
    // a new choice replaces the old one
    if (link(a, F, O, O)) return bad;
    t = CFAbsoluteTimeGetCurrent(); clicks(1, 0); wait_s(0.1); check(@"new choice", @"F"); timing(@"only one click assigned: at once", t, 0, 0.05);
    clicks(5, 0.05); wait_s(0.5); check(@"five quick clicks", @"FFFFF");
    if (link(a, O, B, O)) return bad;
    clicks(1, 0); wait_s(0.6); check(@"one click unassigned", @""); clicks(2, 0.1); wait_s(0.2); check(@"two clicks only", @"B");
    // the app of iOS's settings, by any number of clicks; iOS itself opens nothing
    if (link(a, C, F, O)) return bad;
    cap->_scene->_light->_on = NO; clicks(1, 0); wait_s(1.4); check(@"one click from standby", @"wC");
    clicks(1, 0); wait_s(0.6); check(@"one click, no app chosen in iOS", @"C"); cap->_configurationCoordinator->_app = @"x.app"; clicks(1, 0); wait_s(0.6); check(@"one click, app chosen later", @"X");
    clicks(2, 0.12); wait_s(0.6); check(@"two clicks beside it", @"F");
    if (link(a, F, B, C)) return bad;
    t = CFAbsoluteTimeGetCurrent(); clicks(3, 0.12); wait_s(0.6); check(@"three clicks", @"X"); timing(@"opened on release", t + 0.24, 0.07, 0.2);
    for (int i = 0; i < 2; i++) { cap->_scene->_light->_on = NO; clicks(3, 0.12); wait_s(1.1); check(@"three clicks from standby", @"wX"); }
    clicks(3, 0.12); wait_s(1.1); check(@"and with the display on", @"X");
    cap->_hold = 0.6; t = CFAbsoluteTimeGetCurrent(); clicks(3, 0.12); wait_s(0.3); check(@"third click held: not yet", @""); wait_s(0.7); check(@"and opened when released", @"X"); cap->_hold = 0; clicks(2, 0.12); wait_s(0.6); check(@"two clicks", @"B");
    cap->_cameraOpen = YES; clicks(2, 0.12); wait_s(0.6); check(@"presses taken by an open camera app", @""); cap->_cameraOpen = NO;
    clicks(1, 0); wait_s(0.6); check(@"and the next one", @"F");
    // the iOS setting is changed meanwhile: iOS acts once, then no more
    on_main(^{ cap->_clickCountToActivateApp = 1; [cap reset]; }); clicks(1, 0); wait_s(0.6); check(@"iOS setting changed", @"iF"); clicks(1, 0); wait_s(0.6); check(@"iOS is held back again", @"F");
    // iPhone Duo: the banner instead of the picture in the Island ("i")
    cc_banner = true; cc_banner_classes[0] = "CCMBanner"; cc_banner_classes[1] = "CCMWho"; CCMControl *control = b->_systemActionControl;
    if (link(a, B, O, O)) return bad;
    clicks(1, 0); wait_s(0.2); check(@"the action first", @"B"); wait_s(0.3); check(@"then the banner", @"1");
    clicks(1, 0); wait_s(0.3); check(@"a second click keeps the banner", @"B"); wait_s(2.2); check(@"the banner goes", @"."); 
    control->_dataSource->_action = @"two"; clicks(1, 0); wait_s(2.5); check(@"another action chosen", @"B2."); record([NSString stringWithFormat:@"[TEST] the banner stays for %.2f s", a->_banners->_for]); if (a->_banners->_for < 1.7 || a->_banners->_for > 2) bad = @"banner time";
    control->_dataSource->_action = nil; if (link(a, B, O, O)) return bad; clicks(1, 0); wait_s(0.6); check(@"no action chosen: no banner", @"B"); control->_dataSource->_action = @"one"; if (link(a, M, O, O)) return bad; clicks(1, 0); wait_s(0.3); check(@"Silent Mode as a banner", @"hU"); on_main(^{ @autoreleasepool { [ring(a) vanish]; } }); clicks(1, 0); wait_s(0.3); check(@"and again", @"HM"); on_main(^{ [ring(a) vanish]; }); cc_banner = false; wait_s(1);
    if (link(a, F, B, C)) return bad;
    // wrong use, missing button: a message, and the working link stays
    CCMActionButton *held = a->_actionHardwareButton; a->_actionHardwareButton = nil; NSString *e = cc_link(B, O, O, P(a)); record([@"[TEST] no Action Button: " stringByAppendingString:e ?: @"accepted"]); if (![e containsString:@"no Action Button"] && !bad) bad = @"missing button";
    a->_actionHardwareButton = held; clicks(1, 0); wait_s(0.6); check(@"old link survives a failed one", @"F");
    int token; uint64_t told = 0; notify_register_check(CC_LINKED, &token); notify_get_state(token, &told); if (told != 1 && !bad) bad = @"link not told";
    if (cc_unlink(P(a)) && !bad) bad = @"unlink"; notify_get_state(token, &told); notify_cancel(token); if (told && !bad) bad = @"unlink not told"; clicks(1, 0); wait_s(0.6); check(@"unlinked, iOS as before", @"i");
#ifdef CC_DIRECT
    if (faults) {       // a failure of any single call: no half link that acts, and never two
        int clean = 0, late = 0; CCMApplication *m = model(); gCapture = nil;
        for (int i = 1; i <= total; i++) @autoreleasepool { g_cc_calls = 0; g_cc_fail_at = i; NSString *err = cc_link(F, O, O, P(m)); press(); wait_s(0.002); BOOL quiet = !gLog.length, once = [gLog isEqual:@"F"]; [gLog setString:@""];
            // calls that only happen for other actions are not reached: then the link is complete. The last calls only hold
            // iOS's own launch back, which the link repeats at every press: it works, and only once per press.
            if (err ? quiet : g_cc_calls < i) clean++; else if (err && once) late++; else record([NSString stringWithFormat:@"[TEST] fault %d: %@", i, err]);
            g_cc_fail_at = 0; cc_unlink(P(m)); }
        record([NSString stringWithFormat:@"[TEST] of %d failure points %d leave nothing behind, %d a complete link", total, clean, late]); if ((clean + late != total || late > 10) && !bad) bad = @"failure points";
    }
#endif
    record(bad ? [@"[TEST] RESULT: FAILED: " stringByAppendingString:bad] : @"[TEST] RESULT: all checks passed"); return bad;
}
#endif
