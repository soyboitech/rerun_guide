' Port of App/RerunLoader.swift (the web's RerunLoader.tsx, Android's RerunLoader.kt): the app-icon TV whose rabbit ears
' pop off, curl into a ring, spin twice and snap back on, a 2.4 s loop. Two captions alternate every two loops with
' 0.22 s fades; one stays put. It fades in over 0.25 s once a second has passed, so a short wait never shows it.
' SceneGraph draws no paths, so the art is three images from tools/images.py, made at the 384 size: the TV, which the
' loop squashes whole; the ears' frames for the pop and the straighten, a sheet stepped behind a clip; and the ring,
' which the spin turns. Animations run all of it, so no BrightScript runs per frame.
' ponytail: no Reduce Motion variant (Roku has no such setting) and no caption tracking (Labels have none); the
' caption's shadow is a black copy, not a blur.

' A loader `size` wide with its top left at (x, y): at 384 a 384 x 372 canvas (the art's 640 x 620, y from -100, at
' k 0.6) with one or two captions 12 below it. Other sizes size every part by size / 384 rather than scaling a Group:
' the simulator draws a Group's children unscaled. Hidden until Loader_show.
function Loader_build(parent as Object, x as Float, y as Float, size as Float, captions as Object) as Object
    if m.loaderSerial = invalid then m.loaderSerial = 0
    m.loaderSerial = m.loaderSerial + 1
    p = "loader" + iStr(m.loaderSerial)   ' ids unique in the scene, for the interpolators' fieldToInterp
    s = size / 384
    l = {caps: [], shadows: [], capGroups: [], capLoop: invalid, restCell: [-7 * 151 * s, -4 * 120 * s]}   ' cell 55, for the fade-in
    l.root = UI_group(parent, x, y)
    l.root.id = p
    l.root.visible = false
    l.ears = UI_group(l.root)
    l.ears.id = p + "Ears"
    l.clip = UI_group(l.ears, 121 * s, -4 * s)   ' one 151 x 120 cell of loader-ears.png: the ears' whole reach, art (201.7, -106.7) on
    l.clip.id = p + "Clip"
    l.clip.clippingRect = [0, 0, 151 * s, 120 * s]
    l.sheet = UI_poster(l.clip, 0, 0, 1812 * s, 600 * s, "")
    l.sheet.id = p + "Sheet"
    l.ring = UI_poster(l.ears, 160 * s, 4 * s, 64 * s, 64 * s, "")   ' centered on the ring's center, art (320, -40)
    l.ring.id = p + "Ring"
    l.ring.scaleRotateCenter = [32 * s, 32 * s]
    l.tv = UI_poster(l.root, -6 * s, 90 * s, 396 * s, 330 * s, "")   ' art (-10, 50) to (650, 600), over the ears' bases
    l.tv.id = p + "Tv"
    l.tv.scaleRotateCenter = [198 * s, 255.6 * s]   ' its bottom center, art (320, 476)
    capFont = UI_body(Cint(30 * s), 500)
    for each text in captions
        cg = UI_group(l.root, 0, 384 * s)   ' the caption and its shadow, faded together (the cycle animates Cap<n>.opacity)
        cg.id = p + "Cap" + iStr(l.caps.Count())
        ' The other ports' 0.8 black shadow, so the caption reads over a bright frame (the player's stall). A Label has no
        ' shadow of its own: a black copy 2 px lower, drawn first.
        l.shadows.Push(UI_label(cg, 0, 2, text, capFont, "0x000000CC", size, "center"))
        l.caps.Push(UI_label(cg, 0, 0, text, capFont, m.t.dim, size, "center"))
        l.capGroups.Push(cg)
    end for

    ' One loop holds every part of the pose, so nothing drifts; it and the captions start when the fade-in ends.
    k = Loader_keys(s)
    l.loop = Loader_animation(l.root, p + "Loop", 2.4)
    Loader_lerp(l.loop, "Vector2D", p + "Sheet.translation", k.frameKey, k.frame)
    Loader_lerp(l.loop, "Float", p + "Clip.opacity", k.showKey, k.clip)
    Loader_lerp(l.loop, "Float", p + "Ring.opacity", k.showKey, k.ring)
    Loader_lerp(l.loop, "Float", p + "Ring.rotation", k.turnKey, k.turn)
    Loader_lerp(l.loop, "Vector2D", p + "Tv.scale", k.squashKey, k.squash)
    Loader_lerp(l.loop, "Vector2D", p + "Ears.translation", k.squashKey, k.drop)
    if l.caps.Count() = 2 then   ' each holds two loops, fading 0.22 s in and out
        l.capLoop = Loader_animation(l.root, p + "Caps", 9.6)
        f = 0.22 / 9.6
        Loader_lerp(l.capLoop, "Float", p + "Cap0.opacity", [0, f, 0.5 - f, 0.5, 1], [0, 1, 1, 0, 0])
        Loader_lerp(l.capLoop, "Float", p + "Cap1.opacity", [0, 0.5, 0.5 + f, 1 - f, 1], [0, 0, 1, 1, 0])
    end if
    l.fade = Loader_animation(l.root, p + "Fade", 0.25)
    l.fade.repeat = false
    l.fade.delay = 1
    Loader_lerp(l.fade, "Float", p + ".opacity", [0, 1], [0, 1])
    l.fade.ObserveField("state", "onLoaderFade")
    return l
end function

' Show it (it fades in after its 1 s wait) or hide it (every Animation stops and the images are let go, so their
' 4.9 MB of texture is held only while it shows). The same value again does nothing: views call it on every render.
sub Loader_show(l as Object, show as Boolean)
    if l.root.visible = show then return
    l.root.visible = show
    if not show then
        l.fade.control = "stop"
        l.loop.control = "stop"
        if l.capLoop <> invalid then l.capLoop.control = "stop"
        l.sheet.uri = ""
        l.ring.uri = ""
        l.tv.uri = ""
        return
    end if
    ' At rest through the fade-in: a stopped Animation leaves its fields where it was. The sheet shows cell 55, the rest
    ' frame without the stems the nub hides (the fade blends each poster on its own); the loop's first key puts frame 0 back.
    l.root.opacity = 0
    l.ears.translation = [0, 0]
    l.sheet.translation = l.restCell
    l.clip.opacity = 1
    l.ring.opacity = 0
    l.tv.scale = [1, 1]
    if l.capLoop <> invalid then
        l.capGroups[0].opacity = 0
        l.capGroups[1].opacity = 0
    end if
    l.sheet.uri = "pkg:/images/loader-ears.png"
    l.ring.uri = "pkg:/images/loader-ring.png"
    l.tv.uri = "pkg:/images/loader-tv.png"
    l.fade.control = "start"
end sub

' A one-caption loader's text, on the caption and its shadow (the player switches Tuning in… and Buffering…).
sub Loader_caption(l as Object, text as String)
    l.caps[0].text = text
    l.shadows[0].text = text
end sub

' The fade-in ended: the loop and the captions start now, so no repeat waits out the delay again. A stop from
' Loader_show (hidden), or one before the fade ran (still transparent), starts nothing.
sub onLoaderFade(e as Object)
    root = e.GetRoSGNode().getParent()
    if e.GetData() <> "stopped" or root = invalid or not root.visible or root.opacity < 0.5 then return
    root.findNode(root.id + "Loop").control = "start"
    caps = root.findNode(root.id + "Caps")
    if caps <> invalid then caps.control = "start"
end sub

function Loader_animation(parent as Object, id as String, duration as Float) as Object
    a = parent.CreateChild("Animation")
    a.id = id
    a.duration = duration
    a.easeFunction = "linear"
    a.repeat = true
    return a
end function

sub Loader_lerp(a as Object, kind as String, field as String, key as Object, value as Object)
    i = a.CreateChild(kind + "FieldInterpolator")
    i.fieldToInterp = field
    i.key = key
    i.keyValue = value
end sub

' The loop's keys, as fractions of its 2.4 s, with values at the 384 size times s: App/RerunLoader.swift's ring(t). A
' step is two keys `e` apart, since an interpolator only interpolates. The ears' frames are tools/images.py's
' EAR_TIMES: frame n shows from its time to the next one's, and the ring from .30 to the straighten's first frame (the
' pose at .72 is the ring's).
function Loader_keys(s as Float) as Object
    e = 0.000001
    k = {frameKey: [0.0], frame: [[0, 0]]}
    for n = 1 to 54   ' 1 to 31 the pop from .08, 32 to 54 the straighten from .72, one per 1/144 (60 fps); 12 cells a row
        t0 = 0.08 + n / 144
        if n > 31 then t0 = 0.72 + (n - 31) / 144
        k.frameKey.Append([t0 - e, t0])
        k.frame.Append([k.frame.Peek(), [-(n mod 12) * 151 * s, -(n \ 12) * 120 * s]])
    end for
    k.frameKey.Append([0.88 - e, 0.88])   ' rest again
    k.frame.Append([k.frame.Peek(), [0, 0]])
    held = 0.72 + 1 / 144
    k.showKey = [0.0, 0.3 - e, 0.3, held - e, held]
    k.clip = [1, 1, 0, 0, 1]
    k.ring = [0, 0, 1, 1, 0]
    ' The spin: two counterclockwise turns. The art's -720 degrees has y down; Roku's rotation is counterclockwise positive.
    turns = 4 * 3.14159265
    k.turnKey = [0.0]
    k.turn = [0.0]
    for i = 0 to 60
        t = 0.3 + i / 144
        k.turnKey.Push(t)
        k.turn.Push(turns * Loader_inOut((t - 0.3) / 0.42))
    end for
    k.turnKey.Push(0.72)
    k.turn.Push(turns)
    ' The crouch and the landing squash the TV about its bottom center; the ears' bases ride its top, 392 art units up.
    k.squashKey = [0.06, 0.14, 0.92, 0.98]
    for i = 0 to 20
        k.squashKey.Push(i / 144)
        if 0.88 + i / 144 < 0.98 then k.squashKey.Push(0.88 + i / 144)
    end for
    k.squashKey.Sort()
    k.squash = []
    k.drop = []
    for each t in k.squashKey
        sy = Loader_sy(t)
        k.squash.Push([1, sy])
        k.drop.Push([0, 392 * 0.6 * s * (1 - sy)])
    end for
    return k
end function

function Loader_sy(t as Float) as Float
    if t < 0.06 then return 1 - 0.03 * Loader_out(t / 0.06)
    if t < 0.14 then return 0.97 + 0.03 * Loader_out((t - 0.06) / 0.08)
    if t >= 0.88 and t < 0.92 then return 1 - 0.025 * Loader_out((t - 0.88) / 0.04)
    if t >= 0.92 and t < 0.98 then return 0.975 + 0.025 * Loader_out((t - 0.92) / 0.06)
    return 1
end function

function Loader_out(x as Float) as Float
    return 1 - (1 - x) ^ 3
end function

function Loader_inOut(x as Float) as Float
    if x < 0.5 then return 4 * x ^ 3
    return 1 - (2 - 2 * x) ^ 3 / 2
end function
