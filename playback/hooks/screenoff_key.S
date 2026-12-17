@ patch 0 03063b88
@ Screen-off conversion branch entry: branch to resident
@ playback_screenoff_key_hook. Overwrites `ldr r1,[pc,#196]; subs r0,r4,r1`;
@ the stub restores r1 = 0x40000004 before resuming at 0x3063b8c.
#include "fw.inc"
#include "playback_syms.inc"
    fb playback_screenoff_key_hook
    .org 4
