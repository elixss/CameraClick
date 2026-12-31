// SPDX-License-Identifier: GPL-3.0-only
// Link.m - connects Camera Control clicks to actions inside SpringBoard.
//
// SpringBoard posts SBCaptureHardwareButtonPressNotification once per press, on button down. The observer is a chain
// of Foundation objects that lives in SpringBoard: no code of ours is there, no hook, and this app may be closed.
//
//   press   n = n + 1;  timer.fireDate = now               when no longer click is assigned
//                                        now + window      while another click may follow
//   timer   run = action[n];  n = 0;  [run invoke]
//
// State is one dictionary {n, app, a0..a3}; NSExpression reads it, NSInvocation moves the results: an invocation's
// return value goes into `slot` (8 bytes of SpringBoard's heap) and from there into the argument of the next one.
//
// iOS counts clicks too and opens its app by itself after one or two, as set in its Camera Control settings. Its counter
// is a plain number in SBCaptureHardwareButton: raised to NEVER, iOS does not get there, and the app is opened from here
// instead, by any number of clicks. iOS sets the number again when its setting is changed, so every press raises it
// again. A press lowers "remaining" by one, but not when an open camera app takes it: then the two numbers are equal and
// the press is not counted here either.
//
// The actions:
//   Action Button   Down, LongPress, Up on SpringBoard's own SBActionHardwareButton. Down takes an assertion, LongPress
//                   performs the selection unless it is suppressed, Up always gives the assertion back. The argument
//                   is not used. Up comes a second later: iOS shows the action, in the Dynamic Island or as a banner,
//                   from Down to Up. The object exists only when SpringBoard started with RingerButtonCapability on.
//   Flashlight      the toggle of SBFlashlightActivityManager
//   Camera Control  -simulateClickActivationLaunchForBundleIdentifier:completion: goes the way of a real click (prepare,
//                   then activate, so also on the Lock Screen), with the app from iOS's settings, else Camera. The
//                   method must not get nil. A nil completion is allowed. It runs once the button is released, as a
//                   real click does. With the display off, iOS lets one click only turn it on and drops the launch
//                   (SBCaptureButtonWakeBehavior), and this method is always one click to it. So with the display off
//                   it is sent twice: the first turns the display on, the second, half a second later, opens the app.
//   Silent Mode     SBRingerControl's setter with the inverse of _ringerMuted, as in Apple's Action Button block
//
// Checked statically in SpringBoard of iPhone18,2/24B156 and iPhone19,4/24B91034.
//
// Objects made here keep their +1 on purpose: a few dozen small objects per link, and nothing in SpringBoard can be
// released once too often.
#import "Link.h"
#import <objc/runtime.h>
#include <dlfcn.h>
#ifndef CC_DIRECT
#include "Pump.h"
#include "Inject.h"
#endif

extern void app_log(const char *line);
extern const void *_dyld_get_shared_cache_range(size_t *length);
static NSString *g_error;           // the first failure; every call after it does nothing
static void fail(NSString *f, ...) { if (g_error) return; va_list ap; va_start(ap, f); g_error = [[NSString alloc] initWithFormat:f arguments:ap]; va_end(ap); }

// ---------------- calls ----------------
#ifdef CC_DIRECT        // the host test: the same calls, made directly
int g_cc_calls, g_cc_fail_at;
static uint64_t raw(const char *fn, const uint64_t a[8], double d0, int retain) {
    if (g_error) return 0; if (++g_cc_calls == g_cc_fail_at) { fail(@"injected failure"); return 0; }
    void *f = dlsym(RTLD_DEFAULT, fn); uint64_t r = ((uint64_t (*)(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, double))f)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], d0);
    if (retain && r) CFRetain((CFTypeRef)r); return r;
}
static void *scratch(size_t n, uint64_t *t) { static uint8_t pool[1 << 16]; static size_t at; if (at + n > sizeof pool) at = 0; void *p = pool + at; at += (n + 15) & ~15ul; *t = (uint64_t)p; return p; }
#else
static uint64_t raw(const char *fn, const uint64_t a[8], double d0, int retain) {
    if (g_error) return 0; Pump *p = &g_pumpA; uint64_t f = pump_fn(fn); if (!f) { fail(@"%s is missing", fn); return 0; }
    pump_begin(p); uint8_t *fr = pump_frame(p, 0); memset(fr, 0, PUMP_FRAME); memcpy(fr, a, 64); memcpy(fr + 0x50, &d0, 8); pump_set(p, 0, f, -1, PUMP_FRAME);
    if (retain) pump_set(p, 1, pump_fn("objc_retain"), 0, PUMP_FRAME);
    int e = pump_run(p, retain ? 2 : 1, 10000); uint64_t r = e ? 0 : *(uint64_t *)pump_ret(p, 0); pump_end(p);
    if (e) fail(@"SpringBoard did not answer (%s). Restart the iPhone before you try again.", fn);
    return r;
}
static void *scratch(size_t n, uint64_t *t) { return pump_scratch(&g_pumpA, n, t); }
#endif
#define A(...) ((uint64_t[6]){ __VA_ARGS__ })
static uint64_t text(const char *s) { uint64_t t; strcpy(scratch(strlen(s) + 1, &t), s); return t; }
static uint64_t word(uint64_t v) { uint64_t t; *(uint64_t *)scratch(8, &t) = v; return t; }
// Selectors and classes of the shared cache have the same address in every process; others are asked for by name.
static int in_cache(uint64_t a) { size_t n = 0; uint64_t lo = (uint64_t)_dyld_get_shared_cache_range(&n); return lo && a >= lo && a < lo + n; }
static uint64_t sel(const char *n) { uint64_t s = (uint64_t)(void *)sel_registerName(n); return in_cache(s) ? s : raw("sel_registerName", (uint64_t[8]){ text(n) }, 0, 0); }
static uint64_t cls(const char *n) {
    uint64_t c = (uint64_t)(__bridge void *)objc_getClass(n); if (!in_cache(c)) c = raw("objc_getClass", (uint64_t[8]){ text(n) }, 0, 0);
    if (!c) fail(@"SpringBoard has no class %s", n); return c;
}
static uint64_t msg(uint64_t o, const char *s, const uint64_t a[6], double d0, int retain) {
    if (g_error) return 0; if (!o) { fail(@"no receiver for %s", s); return 0; }
    uint64_t v[8] = { o, sel(s) }; if (a) memcpy(v + 2, a, 48); return raw("objc_msgSend", v, d0, retain);
}
static void     send(uint64_t o, const char *s, const uint64_t a[6]) { msg(o, s, a, 0, 0); }
static uint64_t get(uint64_t o, const char *s, const uint64_t a[6]) { uint64_t r = msg(o, s, a, 0, 1); if (!r) fail(@"%s returned nothing", s); return r; }
static uint64_t str(const char *s) { return get(cls("NSString"), "stringWithUTF8String:", A(text(s))); }
static uint64_t key(uint64_t o, const char *k) { return get(o, "valueForKey:", A(str(k))); }
static uint64_t array(const uint64_t *v, int n) { uint64_t t; memcpy(scratch(8 * n, &t), v, 8 * n); return get(cls("NSArray"), "arrayWithObjects:count:", A(t, n)); }
static uint64_t expr(const char *f, uint64_t args) { return get(cls("NSExpression"), "expressionWithFormat:argumentArray:", A(str(f), args)); }

// [target name:args...], to be invoked later. An argument is the value itself; it is copied here, not kept.
static uint64_t inv(uint64_t target, const char *name, int n, const uint64_t a[6]) {
    uint64_t s = sel(name), sig = get(target, "methodSignatureForSelector:", A(s)), i = get(cls("NSInvocation"), "invocationWithMethodSignature:", A(sig));
    send(i, "setTarget:", A(target)); send(i, "setSelector:", A(s));
    for (int k = 0; k < n; k++) if (a[k]) send(i, "setArgument:atIndex:", A(word(a[k]), 2 + k));
    return i;
}
static uint64_t keep(uint64_t i) { send(i, "retainArguments", NULL); return i; }
static uint64_t run_all(const uint64_t *v, int n) { return keep(inv(array(v, n), "makeObjectsPerformSelector:", 1, A(sel("invoke")))); }
// three steps: read an expression over `state`, take the result, put it into argument 2 of `into`
static void move_steps(uint64_t *steps, uint64_t e, uint64_t state, uint64_t slot, uint64_t into) {
    steps[0] = keep(inv(e, "expressionValueWithObject:context:", 1, A(state)));
    steps[1] = inv(steps[0], "getReturnValue:", 1, A(slot));
    steps[2] = inv(into, "setArgument:atIndex:", 2, A(slot, 2));
}

// Runs whichever invocation the expression gives.
static uint64_t choose(const char *expression, uint64_t state, uint64_t slot, uint64_t sample) {
    uint64_t go = inv(sample, "invoke", 0, NULL), aim = keep(inv(go, "setTarget:", 1, A(sample))), t[5];
    move_steps(t, expr(expression, 0), state, slot, aim); t[3] = aim; t[4] = go; return run_all(t, 5);
}
// An invocation that moves a timer to so many seconds from then on.
static uint64_t far_timer(uint64_t invocation);
static uint64_t later(uint64_t timer, const char *seconds, uint64_t state, uint64_t slot) {
    char f[96]; snprintf(f, sizeof f, "CAST(CAST(now(), 'NSNumber') + %s, 'NSDate')", seconds); uint64_t set = keep(inv(timer, "setFireDate:", 1, A(get(cls("NSDate"), "distantFuture", NULL)))), g[4];
    move_steps(g, expr(f, 0), state, slot, set); g[3] = set; return run_all(g, 4);
}
// ---------------- actions ----------------
#define CAMERA_APP "app.captureHardwareButton.configurationCoordinator.associatedAppBundleIdentifier"
#define NEVER 1000
// A timer on SpringBoard's main run loop that does nothing until its fire date is moved.
static uint64_t far_timer(uint64_t invocation) {
    uint64_t t = msg(cls("NSTimer"), "timerWithTimeInterval:target:selector:userInfo:repeats:", A(invocation, sel("invoke"), 0, 1), 1e9, 1); if (!t) fail(@"no timer");
    send(get(cls("NSRunLoop"), "mainRunLoop", NULL), "addTimer:forMode:", A(t, str("kCFRunLoopCommonModes"))); return t;
}
// The banner that iOS shows for the action on iPhones without a Dynamic Island: SBSystemActionSimplePreviewPresentable-
// ViewController, posted to the banner manager as SBSystemActionPreviewCoordinator does it, and taken back after 1.8 s. It
// comes 0.35 s after the action: an action that opens an app makes iOS dismiss every banner first ("dismissOverlays").
// The view controller belongs to one action and is made again when another one is chosen in Settings.
bool cc_banner; const char *cc_banner_classes[2] = { "SBSystemActionSimplePreviewPresentableViewController", "BNPresentableIdentification" };
#define SELECTED "app.actionHardwareButton.systemActionControl.dataSource.selectedSystemAction"
static uint64_t banner(uint64_t app, uint64_t control, uint64_t state, uint64_t slot) {
    uint64_t now = msg(key(control, "dataSource"), "valueForKey:", A(str("selectedSystemAction")), 0, 1), none = inv(state, "count", 0, NULL); if (g_error || !now) return none;       // no action chosen
    uint64_t c = cls(cc_banner_classes[0]), vc = get(msg(c, "alloc", NULL, 0, 0), "initWithSystemAction:", A(now)), manager = get(app, "bannerManager", NULL);
    send(state, "setObject:forKey:", A(vc, str("vc")));
    // vc = [[class alloc] initWithSystemAction:<selected>]
    uint64_t alloc = inv(c, "alloc", 0, NULL), init = inv(vc, "initWithSystemAction:", 0, NULL), aim = inv(init, "setTarget:", 1, A(vc)), put = keep(inv(state, "setValue:forKey:", 2, A(vc, str("vc")))), r[11];
    r[0] = alloc; r[1] = inv(alloc, "getReturnValue:", 1, A(slot)); r[2] = inv(aim, "setArgument:atIndex:", 2, A(slot, 2)); r[3] = aim;
    move_steps(r + 4, expr(SELECTED, 0), state, slot, init); r[7] = init; r[8] = inv(init, "getReturnValue:", 1, A(slot)); r[9] = inv(put, "setArgument:atIndex:", 2, A(slot, 2)); r[10] = put;
    send(state, "setObject:forKey:", A(run_all(r, 11), str("renew"))); send(state, "setObject:forKey:", A(none, str("idle"))   /* ("none" is a word of NSPredicate) */);
    uint64_t post = keep(inv(manager, "postPresentable:withOptions:userInfo:error:", 4, A(vc, 1, 0, 0))), p[4]; move_steps(p, expr("vc", 0), state, slot, post); p[3] = post;
    send(state, "setObject:forKey:", A(run_all(p, 4), str("post")));
    uint64_t who = get(cls(cc_banner_classes[1]), "identificationWithRequesterIdentifier:", A(get(c, "requesterIdentifier", NULL)));
    uint64_t revoke = keep(inv(manager, "revokePresentablesWithIdentification:reason:options:userInfo:error:", 5, A(who, str("CameraClick"), 0, 0, 0)));
    uint64_t b[3] = { choose("TERNARY(vc.systemAction == " SELECTED ", idle, renew)", state, slot, none), choose("TERNARY(vc.presentableAppearingOrAppeared == YES, idle, post)", state, slot, none), later(far_timer(revoke), "1.8", state, slot) };
    return later(far_timer(run_all(b, 3)), "0.35", state, slot);
}
// iOS's own picture for Silent Mode: SBRingerAlertElement in the Dynamic Island, SBRingerHUDViewController as a banner. The
// ringer control is their delegate: it presents them and takes them back. One is made for every press, as iOS does it:
//   o = [[class alloc] init...];  o.delegate = ringer;  ringer.<ivar> = o;  [o presentForMuteChange:YES];  [o autorelease]
// (No keep() here: an invocation with retained arguments holds on to every argument it ever had.)
const char *cc_ringer_classes[2] = { "SBRingerAlertElement", "SBRingerHUDViewController" };
static uint64_t ringer_picture(uint64_t ringer, uint64_t state, uint64_t slot, uint64_t read_new) {
    const char *ivar = cc_banner ? "ringerHUDViewController" : "ringerAlertElement"; char none_yet[80]; uint64_t c = cls(cc_ringer_classes[cc_banner]), idle = inv(state, "count", 0, NULL), raw0 = msg(c, "alloc", NULL, 0, 0);
    uint64_t o = cc_banner ? get(raw0, "initWithActivatedForPreviewing:", A(0)) : get(raw0, "initWithSource:ringerSilent:forPreviewing:", A(0, 0, 0));       // for the signatures only
    uint64_t alloc = inv(c, "alloc", 0, NULL), init = inv(o, cc_banner ? "initWithActivatedForPreviewing:" : "initWithSource:ringerSilent:forPreviewing:", 0, NULL), aim = inv(init, "setTarget:", 1, A(o));
    uint64_t silent = inv(o, "setRingerSilent:", 0, NULL), get_new = inv(read_new, "getReturnValue:", 1, A(slot));
    uint64_t use[4] = { inv(o, "setDelegate:", 1, A(ringer)), inv(o, "presentForMuteChange:", 1, A(1)), inv(o, "autorelease", 0, NULL), silent }, own = inv(ringer, "setValue:forKey:", 2, A(state, str(ivar))), t[32]; int n = 0;
    t[n++] = alloc; t[n++] = inv(alloc, "getReturnValue:", 1, A(slot)); t[n++] = inv(aim, "setArgument:atIndex:", 2, A(slot, 2)); t[n++] = aim;
    if (!cc_banner) { t[n++] = read_new; t[n++] = get_new; t[n++] = inv(init, "setArgument:atIndex:", 2, A(slot, 3)); }
    t[n++] = init; t[n++] = inv(init, "getReturnValue:", 1, A(slot));
    for (int i = 0; i < 4; i++) { uint64_t to = inv(use[i], "setTarget:", 1, A(o)); t[n++] = inv(to, "setArgument:atIndex:", 2, A(slot, 2)); t[n++] = to; }
    t[n++] = inv(own, "setArgument:atIndex:", 2, A(slot, 2)); t[n++] = use[0]; t[n++] = own;
    if (cc_banner) { t[n++] = read_new; t[n++] = get_new; t[n++] = inv(silent, "setArgument:atIndex:", 2, A(slot, 2)); t[n++] = silent; }
    t[n++] = use[1]; t[n++] = use[2];
    send(state, "setObject:forKey:", A(ringer, str("ringer"))); send(state, "setObject:forKey:", A(idle, str("idle"))); send(state, "setObject:forKey:", A(run_all(t, n), str("picture")));
    snprintf(none_yet, sizeof none_yet, "TERNARY(ringer.%s == nil, picture, idle)", ivar); return choose(none_yet, state, slot, idle);
}
static uint64_t action(CCAction which, uint64_t app, uint64_t manager, uint64_t ringer, uint64_t state, uint64_t slot) {
    switch (which) {
        case CCActionActionButton: {
            uint64_t b = msg(app, "valueForKey:", A(str("actionHardwareButton")), 0, 1);
            if (!b) { fail(@"SpringBoard has no Action Button at the moment. Turn it on in CameraClick, restart the iPhone, then try again."); return 0; }
            uint64_t down = inv(b, "performActionsForButtonDown:", 0, NULL), hold = inv(b, "performActionsForButtonLongPress:", 0, NULL), up = inv(b, "performActionsForButtonUp:", 0, NULL);
            // iPhone Duo: the banner instead of iOS's own picture, Up at once. (Taking the
            // preview coordinator away while the action starts is no way: SBAbstractSystemActionExecutor asserts it.)
            if (cc_banner) return run_all((uint64_t[4]){ down, hold, up, banner(app, key(b, "systemActionControl"), state, slot) }, 4);
            uint64_t date = keep(inv(far_timer(up), "setFireDate:", 1, A(get(cls("NSDate"), "distantFuture", NULL)))), g[4];
            move_steps(g, expr("CAST(CAST(now(), 'NSNumber') + 1, 'NSDate')", 0), state, slot, date); g[3] = date; uint64_t later = run_all(g, 4);
            send(state, "setObject:forKey:", A(run_all((uint64_t[3]){ down, hold, later }, 3), str("press")));
            send(state, "setObject:forKey:", A(run_all((uint64_t[4]){ up, down, hold, later }, 4), str("repress")));     // the button is still held by the click before
            return choose("TERNARY(app.actionHardwareButton.buttonActiveAssertion == nil, press, repress)", state, slot, down); }
        case CCActionFlashlight: return inv(manager, "flashlightActivityElementRequestsTogglingFlashlight:", 0, NULL);
        case CCActionSilentMode: {
            uint64_t unmuted = get(cls("NSPredicate"), "predicateWithFormat:argumentArray:", A(str("ringerMuted == NO"), 0));
            uint64_t set = keep(inv(ringer, "setRingerMuted:withFeedback:reason:clientType:", 4, A(0, 1, str("Camera Control"), 1)));
            uint64_t read = keep(inv(unmuted, "evaluateWithObject:", 1, A(ringer)));
            // the slot is eight bytes wide, the answer one: the setter's argument is read as one byte too
            uint64_t v[5] = { ringer_picture(ringer, state, slot, read), read, inv(read, "getReturnValue:", 1, A(slot)), inv(set, "setArgument:atIndex:", 2, A(slot, 2)), set };
            return run_all(v, 5); }
        case CCActionCamera: {
            uint64_t open = keep(inv(key(app, "captureHardwareButton"), "simulateClickActivationLaunchForBundleIdentifier:completion:", 1, A(str("com.apple.camera")))), v[4];
            move_steps(v, expr("TERNARY(" CAMERA_APP " == nil, 'com.apple.camera', " CAMERA_APP ")", 0), state, slot, open); v[3] = open;
            uint64_t launch = run_all(v, 4), w = str("w"), zero = get(cls("NSNumber"), "numberWithInt:", A(0)), one = get(cls("NSNumber"), "numberWithInt:", A(1));
            send(state, "setObject:forKey:", A(zero, w));               // w: the display was turned on, the launch is still to come
            // a timer of its own looks every 50 ms whether the button is still held, then opens, or turns the display on first
            uint64_t nothing = inv(state, "count", 0, NULL), go = inv(nothing, "invoke", 0, NULL), aim = keep(inv(go, "setTarget:", 1, A(nothing))), t[5];
            move_steps(t, expr("TERNARY(app.captureHardwareButton.buttonActiveAssertion != nil, again, TERNARY(w == 0 AND app.captureHardwareButton.captureButtonWindowScene.backlightController.screenIsOn == NO, wake, open))", 0), state, slot, aim); t[3] = aim; t[4] = go;
            uint64_t timer = far_timer(run_all(t, 5)), far = get(cls("NSDate"), "distantFuture", NULL), look[2];
            for (int i = 0; i < 2; i++) { uint64_t date = keep(inv(timer, "setFireDate:", 1, A(far))), g[4];
                move_steps(g, expr(i ? "CAST(CAST(now(), 'NSNumber') + 0.5, 'NSDate')" : "CAST(CAST(now(), 'NSNumber') + 0.05, 'NSDate')", 0), state, slot, date); g[3] = date; look[i] = run_all(g, 4); }
            uint64_t set0 = keep(inv(state, "setValue:forKey:", 2, A(zero, w))), set1 = keep(inv(state, "setValue:forKey:", 2, A(one, w)));
            send(state, "setObject:forKey:", A(run_all((uint64_t[2]){ set0, launch }, 2), str("open")));
            send(state, "setObject:forKey:", A(run_all((uint64_t[3]){ launch, set1, look[1] }, 3), str("wake")));
            uint64_t again = look[0]; send(state, "setObject:forKey:", A(again, str("again")));
            return again; }
        default: return inv(state, "count", 0, NULL);      // does nothing
    }
}

// ---------------- link ----------------
#define LINK_KEY "flashlightActivityElementRequestsTogglingFlashlight:"        // the association key Camera Torch uses too
typedef struct { uint64_t app, coordinator, manager, center, name, keysel; } place;
static place find_place(uint64_t app) {
    place p = { app }; if (!p.app) p.app = get(cls("UIApplication"), "sharedApplication", NULL);
    p.coordinator = msg(p.app, "appIntentsCoordinator", NULL, 0, 1);
    if (!p.coordinator) fail(@"SpringBoard is not ready yet. Unlock the iPhone once, then try again.");
    p.manager = key(p.coordinator, "flashlightActivityManager"); p.center = get(cls("NSNotificationCenter"), "defaultCenter", NULL);
    p.name = str("SBCaptureHardwareButtonPressNotification"); p.keysel = sel(LINK_KEY); return p;
}
// Earlier links, ours or Camera Torch's (kept under the same key) and Samae's (the manager itself observes).
static uint64_t old_link(const place *p) { return raw("objc_getAssociatedObject", (uint64_t[8]){ p->manager, p->keysel }, 0, 1); }
static void drop_old(const place *p, uint64_t old) {
    if (old) send(p->center, "removeObserver:name:object:", A(old, p->name, 0));
    send(p->center, "removeObserver:name:object:", A(p->manager, p->name, 0));
}
// iOS's own click counter: raised so that iOS does not open its app, or put back. The number iOS had is kept with the
// button. "remaining" is set too: iOS copies it from the first number only after a click.
static void ios_clicks(uint64_t button, int raise) {
    static const char *const names[3] = { "clickCountToActivateApp", "remainingClicksDownToActivateApp", "remainingClicksUpToActivateApp" };
    uint64_t at = sel(names[0]), saved = raw("objc_getAssociatedObject", (uint64_t[8]){ button, at }, 0, 1), value;
    if (raise) {
        uint64_t now = key(button, names[0]);
        if (!saved && msg(now, "integerValue", NULL, 0, 0) < NEVER) raw("objc_setAssociatedObject", (uint64_t[8]){ button, at, now, 1 }, 0, 0);
        value = get(cls("NSNumber"), "numberWithInt:", A(NEVER));
    } else { if (!saved) return; value = saved; raw("objc_setAssociatedObject", (uint64_t[8]){ button, at, 0, 1 }, 0, 0); }
    for (int i = 0; i < 3; i++) send(button, "setValue:forKey:", A(value, str(names[i])));
}
// A notify(3) state set by SpringBoard: it is gone when SpringBoard is, so the app can tell that a respring ended the link.
static void tell(uint64_t on) {
    uint64_t t; int *token = scratch(8, &t); *token = -1; raw("notify_register_check", (uint64_t[8]){ text(CC_LINKED), t }, 0, 0);
    if (!g_error && *token != -1) raw("notify_set_state", (uint64_t[8]){ (uint64_t)*token, on }, 0, 0);
}
static NSString *finish(const char *what) {
    NSString *e = g_error; g_error = nil; app_log(e ? [NSString stringWithFormat:@"[LINK] %s FAILED: %@", what, e].UTF8String : [NSString stringWithFormat:@"[LINK] %s done", what].UTF8String); return e;
}
static NSObject *gate(void) { static NSObject *g; static dispatch_once_t once; dispatch_once(&once, ^{ g = [NSObject new]; }); return g; }

NSString *cc_unlink(uint64_t application) { @synchronized (gate()) {
    g_error = nil; place p = find_place(application); uint64_t old = old_link(&p); drop_old(&p, old);
    if (old) raw("objc_setAssociatedObject", (uint64_t[8]){ p.manager, p.keysel, 0, 1 }, 0, 0);
    ios_clicks(key(p.app, "captureHardwareButton"), 0); tell(0);
    return finish("unlink");
} }

NSString *cc_link(CCAction one, CCAction two, CCAction three, uint64_t application) { @synchronized (gate()) {
    g_error = nil; CCAction which[4] = { CCActionNone, one, two, three };
    int last = three != CCActionNone ? 3 : two != CCActionNone ? 2 : 1;        // the longest click that means something
    place p = find_place(application); uint64_t ringer = one == CCActionSilentMode || two == CCActionSilentMode || three == CCActionSilentMode ? key(p.coordinator, "ringerControl") : 0;

    uint64_t slot = raw("calloc", (uint64_t[8]){ 1, 64 }, 0, 0), state = get(cls("NSMutableDictionary"), "dictionary", NULL);
    uint64_t zero = get(cls("NSNumber"), "numberWithInt:", A(0)), n = str("n"); if (!slot) fail(@"no memory");
    send(state, "setObject:forKey:", A(zero, n)); send(state, "setObject:forKey:", A(p.app, str("app")));
    uint64_t made[4];
    for (int i = 0; i < 4; i++) { char k[3] = { 'a', (char)('0' + i), 0 }; uint64_t a = 0; for (int j = 0; j < i; j++) if (which[j] == which[i]) a = made[j];
        if (!a) a = action(which[i], p.app, p.manager, ringer, state, slot); made[i] = a; send(state, "setObject:forKey:", A(a, str(k))); }

    // timer: pick, reset the count, then act (last, so that nothing an action does can leave the count standing)
    uint64_t choose = expr("TERNARY(n == 1, a1, TERNARY(n == 2, a2, TERNARY(n == 3, a3, a0)))", 0);
    uint64_t none = action(CCActionNone, 0, 0, 0, state, slot), go = inv(none, "invoke", 0, NULL), aim = keep(inv(go, "setTarget:", 1, A(none))), tick[6];
    move_steps(tick, choose, state, slot, aim); tick[3] = aim; tick[4] = keep(inv(state, "setValue:forKey:", 2, A(zero, n))); tick[5] = go;
    uint64_t on_timer = run_all(tick, 6);
    uint64_t timer = far_timer(on_timer);

    // press: count, then move the timer
    char when[256]; snprintf(when, sizeof when, "CAST(CAST(now(), 'NSNumber') + TERNARY(n == 0, 1000000000, TERNARY(n >= %d, 0, 0.35)), 'NSDate')", last);
    uint64_t count = expr("TERNARY(app.captureHardwareButton.clickCountToActivateApp == app.captureHardwareButton.remainingClicksDownToActivateApp, n, n + 1)", 0), date = expr(when, 0);
    uint64_t set_n = keep(inv(state, "setValue:forKey:", 2, A(zero, n))), far = get(cls("NSDate"), "distantFuture", NULL), set_date = keep(inv(timer, "setFireDate:", 1, A(far))), steps[9];
    move_steps(steps, count, state, slot, set_n); steps[3] = set_n;
    move_steps(steps + 4, date, state, slot, set_date); steps[7] = set_date;
    uint64_t button = key(p.app, "captureHardwareButton"), never = get(cls("NSNumber"), "numberWithInt:", A(NEVER)), clicks = str("clickCountToActivateApp");
    steps[8] = keep(inv(button, "setValue:forKey:", 2, A(never, clicks)));
    uint64_t press = run_all(steps, 9);

    // rehearsal without side effects: one click must give 0 or 1 (0 while the counters are equal), a date, and the action for one click
    uint64_t c = get(count, "expressionValueWithObject:context:", A(state, 0)), v = msg(c, "integerValue", NULL, 0, 0);
    if (v > 1) fail(@"the click counter answered %llu", v);
    uint64_t d = get(date, "expressionValueWithObject:context:", A(state, 0)); if (!(msg(d, "isKindOfClass:", A(cls("NSDate")), 0, 0) & 1)) fail(@"the click timing does not give a date");
    send(state, "setObject:forKey:", A(get(cls("NSNumber"), "numberWithInt:", A(1)), n));
    uint64_t a1 = get(choose, "expressionValueWithObject:context:", A(state, 0)), want = key(state, "a1"); if (a1 != want) fail(@"the click choice does not match");
    send(state, "setObject:forKey:", A(zero, n));

    // Registration comes last. The manager lives as long as SpringBoard and owns the chain (a notification center does
    // not keep its observers).
    uint64_t old = old_link(&p);
    if (!g_error) { drop_old(&p, old); raw("objc_setAssociatedObject", (uint64_t[8]){ p.manager, p.keysel, press, 1 }, 0, 0); send(p.center, "addObserver:selector:name:object:", A(press, sel("invoke"), p.name, 0)); }
    ios_clicks(button, 1); tell(1);
    return finish([NSString stringWithFormat:@"link %ld/%ld/%ld", (long)one, (long)two, (long)three].UTF8String);
} }

NSString *cc_restart_iphone(void) { @synchronized (gate()) {
    g_error = nil; uint64_t service = get(cls("FBSystemService"), "sharedInstance", NULL);
    if (!g_error && !(msg(service, "respondsToSelector:", A(sel("shutdownAndReboot:")), 0, 0) & 1)) fail(@"no restart in this system");
    send(service, "shutdownAndReboot:", A(1)); return finish("restart");
} }
