.syntax unified
.thumb
.section .text
.global playback_global_decoder_return
.thumb_func
/* Entered from the three big native decoder returns after r0 has been set.
 * The native {r4-r11,ip,lr} frame is still on the stack and its saved lr is
 * the real caller. r1-r3 are live decoder state the C call may clobber;
 * r0 carries the C result (0 when the message was consumed). Preserve
 * r1-r3 across playback_global_key(), then restore the native frame and
 * return directly to that caller with the possibly consumed message in r0.
 * The native frame is ten words, so sp is 8-byte aligned here; save a fourth
 * dead word (ip, restored by the final ldmia anyway) to keep that alignment
 * for the C call. */
playback_global_decoder_return:
    push {r1-r3,r12}
    bl playback_global_key
    pop {r1-r3,r12}
    ldmia.w sp!,{r4-r11,ip,pc}
