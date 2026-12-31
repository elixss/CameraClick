// Inject.h - bootstrap of the SpringBoard call channel (Inject.m)
#import <Foundation/Foundation.h>
#include "Pump.h"

int inject_bootstrap(void);                 // run inside kernel_run (kernel read/write alive); 0 = the pump is ready
int inject_local(void);                     // loopback: the same channel inside this app (no kernel), for the self test
extern int g_inj_local;
uint64_t inj_sign(int op, uint64_t value, uint64_t modifier);   // 1 = pacia, 2 = pacib, 3 = pacda with SpringBoard's keys

extern Pump g_pumpA;                        // calls on SpringBoard's main thread
extern uint64_t g_inj_sbpid; extern int g_inj_ready;
