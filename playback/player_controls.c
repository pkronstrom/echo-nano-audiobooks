#include "session.h"
/* Native double-Previous already invokes our bookmark hook. Decode first so
 * orientation mapping and the phase-6 shortcut keep their native precedence.
 * playback_global_key() shares this filter: the screen-off conversion branch
 * inside 0x03063242 routes every locked/off directional message through it,
 * while music and sorted-folder playback keep native track sequencing. */
static u32 player_key_message(u32 message)
{
    u32 key=message&0x0fffffffu,phase=message>>28;
    if(playback_active==1 && (key==4 || key==8) && phase>=1 && phase<=5){
        if(phase>=2 && phase<=4)playback_seek_request(key==4?1:-1);
        return 0;
    }
    return message;
}
u32 playback_global_key(u32 message)
{
    return player_key_message(message);
}
u32 playback_player_key(u32 argument)
{
    return player_key_message(FW(0x03063242,u32,u32)(argument));
}
/* Every window exit cancels an uncommitted seek. A committed relaunch (status2)
 * survives this callback, just as it does the settings-menu cancel path. */
void playback_player_uninit(void)
{
    playback_rate_cancel();
    FW(0x03079512,void,void)();
}
