@ patch 0 03063c48
@ Decoder return epilogue; this path sets r0=0, which the wrapper passes through.
#include "fw.inc"
#include "playback_syms.inc"
    fb playback_global_decoder_return
    .org 4
