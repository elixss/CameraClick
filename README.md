# CameraClick

*[Deutsch](README.de.md)*

<p align="center"><img src="docs/clicks.gif" width="640" alt="One click of Camera Control runs the Action Button's action, two clicks switch Silent Mode, three clicks open the camera"></p>

**Three buttons in one: one, two and three clicks of Camera Control each get their own action.** Choose from:

- **Action Button:** whatever is selected in Settings › Action Button, for example a shortcut. This also works on iPhone Duo, which has no Action Button of its own.
- **Flashlight**
- **Silent Mode**
- **Camera Control:** the app that iOS opens with the button

The Dynamic Island shows the action the way iOS does. Clicks also work on the Lock Screen and with the display off.

> [!WARNING]
> **This is an alpha version. Expect bugs.** CameraClick uses Terminus, a kernel exploit. Your iPhone can freeze and restart, and you could lose unsaved data. Back up your iPhone first.

## Requirements

| Device | iOS |
|---|---|
| iPhone 17 Pro Max (`iPhone18,2`) | 27.2.1 (`24B156`) |
| iPhone Duo (`iPhone19,4`) | 27.2.1 (`24B91034`) |

CameraClick refuses to run on anything else.

## Use

1. Close every other app that uses a kernel exploit or changes SpringBoard, for example jinsb, Samae or Camera Torch.
2. Choose an action for one, two and three clicks and tap **Activate**. In the first three minutes after a restart the app waits before it starts.
3. That’s it. The clicks work until the next restart or respring, also with CameraClick closed. **Turn off** gives the button back to iOS.

With more than one click assigned, a single click acts after 0.35 seconds, because iOS has to wait for a second one.

**iPhone Duo:** the Action Button choice needs an entry in the system file MobileGestalt that says “this iPhone has an Action Button”. CameraClick can add and remove it and then restarts the iPhone. This automatic change has only been tested on the Mac so far. The entry stays after restarts.

## Build

There is no ready-made download yet. You need Xcode with the iOS 27.1 SDK or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and an Apple developer team.

```sh
TEAM=<team id> BID=<bundle id> ./build.sh      # out/CameraClick.app
tests/run.sh                                   # all checks that run on the Mac
```

The app must keep both slices, `arm64e` and `arm64e.x1`. Without the second one an iPhone Duo panics.

`SELFTEST=1 ./build.sh` and the launch argument `selftest` run the clicks on an iPhone against models, without the exploit.

## How it works

- `Engine/Kernel.m`, `Inject.m`, `Pump.m`, `terminus/`: kernel access and a channel for calls on SpringBoard’s main thread.
- `Engine/Link.m`: builds a chain of ordinary Foundation objects in SpringBoard (a notification observer, a timer, expressions and invocations). No code is loaded, so the chain keeps working after the app is closed.
- `Engine/Gestalt.m`: the MobileGestalt entry for iPhone Duo.

## Credits and licences

- [jinsb](https://github.com/34306/jinsb) by 34306: injection and the call channel, taken over through [DuoLeft](https://github.com/elixss/DuoLeft) with its fix for a deadlock. jinsb states no licence for these parts; 34306 gave permission to publish them.
- [Terminus](https://github.com/Revealer-team/Terminus) by 0xjohnny and the Terminus team (GPL-3.0): kernel access. The KASLR resolver in it is by [@ecc521](https://x.com/ecc521). This copy was changed; the changed files say so.
- libgrabkernel2 by Alfie CG and partial by Dhinak G (both MIT).

CameraClick is published under the [GPL-3.0](LICENSE), as Terminus requires. The parts listed above keep their own licences; the texts are in `Engine/terminus`.
