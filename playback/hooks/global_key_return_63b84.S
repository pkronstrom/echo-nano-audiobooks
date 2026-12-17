@ patch 0 03063b84
@ Big decoder return: r0 holds the decoded key message.
#include "fw.inc"
#include "playback_syms.inc"
    fb playback_global_decoder_return
    .org 4
