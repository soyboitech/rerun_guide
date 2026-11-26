' The player's Video. It has the focus while its picture is up with nothing of the app's over it (MainScene's
' syncFocus; the scene has it while a channel tunes in, in a break, after a failure and under Options or Program
' info): Roku opens its Options panel (captions, certification 4.4 and 4.8) on * only over a focused Video. Every other
' key goes to the scene and stops here, so the Video never acts on one itself (pause, trick play, its own replay): the
' banner, its lists, the skips and the channels stay the app's.
function onKeyEvent(key as String, press as Boolean) as Boolean
    if key = "options" then return false
    if press then m.top.GetScene().callFunc("remoteKey", key)
    return true
end function
