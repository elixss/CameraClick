# CameraClick

Gives one, two and three clicks of Camera Control their own action: whatever is selected for the Action Button (for example a shortcut), the flashlight or Silent Mode. Lasts until the next restart, also with the app closed.

Only iPhone 17 Pro Max (`iPhone18,2`, `24B156`) and iPhone Duo (`iPhone19,4`, `24B91034`). First runs on both on 2026-12-31: clicks work, also from standby and on the Lock Screen (17 Pro Max). Activating runs Terminus, a kernel exploit: the iPhone may freeze and restart.

- `Engine/Inject.m`, `Pump.m`, `Kernel.m`, `terminus/`: the SpringBoard call channel of jinsb and DuoLeft, with DuoLeft's fix for the task-lock deadlock. Only one exception-port swap, no hooks.
- `Engine/Link.m`: the click chain, Foundation objects inside SpringBoard.
- `Engine/Gestalt.m`: `RingerButtonCapability` for iPhone Duo; SpringBoard then restarts the iPhone.
- `tests/run.sh`: all checks on the Mac. `SELFTEST=1 ./build.sh` and the launch argument `selftest` run the click chain on a phone against models, without kernel access.
- Build: `TEAM=<team> BID=<bundle id> ./build.sh`. The app must keep both slices, `arm64e` and `arm64e.x1`.

GPL-3.0. Built on jinsb by 34306, DuoLeft and Terminus.
