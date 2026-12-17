.syntax unified
.thumb
.section .text
.align 2
.global playback_screenoff_key_hook
.thumb_func
/* Resident hook entered from patched 0x3063b88: the screen-off conversion
 * branch inside the native key decoder 0x03063242. The native code has
 * already verified the screen-off flag, and r4 carries the decoded message
 * (phase<<28 | key). r4-r11 belong to the native frame and must survive;
 * sp is 8-byte aligned here because the native frame is ten words, the same
 * assumption the decoder-return wrapper in global_key.S documents.
 *
 * A consumed message (book Prev/Next) becomes a seek and returns 0 through
 * the native screen-off cleanup/epilogue at 0x3063c3c, exactly like the
 * native command paths. Anything else must reproduce BOTH overwritten
 * instructions: the literal load (r1 = 0x40000004) and `subs r0,r4,r1`.
 * The subs result is live on the native greater-than chain at 0x3063bc8
 * (r0 == 4 -> flag 438, 0x3c -> flag 439, 0x10000000/+4 -> phase-5 helpers),
 * so omitting it silently broke screen-off play/pause and any message above
 * 0x40000004 that is not key 4/8. */
playback_screenoff_key_hook:
    mov     r0, r4
    bl      playback_global_key
    cmp     r0, #0
    bne     .Lnative
    b       0x3063c3c             /* consumed: native cleanup + return-0 epilogue */
.Lnative:
    movw    r1, #4
    movt    r1, #0x4000           /* r1 = 0x40000004, the patched ldr value */
    subs    r0, r4, r1            /* re-execute the patched subs: r0 = r4 - 0x40000004 */
    b       0x3063b8c             /* resume native screen-off conversion */
