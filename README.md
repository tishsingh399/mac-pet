# MacPet

A pixel-art Rottweiler named Bee who lives on your Mac desktop. She sits, sleeps with a "z z z" bubble when you are idle, goes for a walk every hour, and does tricks when you double-click her.

![Bee sitting, sleeping, walking and jumping](docs/preview.png)

## What you need

- A Mac on macOS 14 or later
- Apple's Command Line Tools (no Xcode needed). Install them with `xcode-select --install`

## Build and run

The build script expects the folder at `~/mac-pet`, because the app writes its log and answers there.

```bash
git clone https://github.com/tishsingh399/mac-pet.git ~/mac-pet
cd ~/mac-pet
./build.sh
open MacPet.app
```

`build.sh` compiles the app, signs it, and copies it to `~/Applications`, so Spotlight finds it as "MacPet" after the first build.

Bee has no Dock icon. Look for the paw in the menu bar to reach every setting.

## Permissions macOS will ask for

- **Automation** for Chrome or Safari, so Bee can nag you when you have more than 25 tabs open. It's optional: without it Bee skips that trick.

Bee doesn't watch your keyboard, so she never asks for Accessibility.

The build signs the app with a stable identity called "MacPet Dev" if you have one in your keychain. Without it the app is signed ad hoc, and macOS may ask for the Automation permission again after each rebuild.

## Things Bee does

- Idle sit and sleep, and a typing pose while Claude works on something for you
- Hourly walk with a "stand up and stretch" nudge, a water reminder every 45 minutes, battery warnings at 20, 10 and 5 percent
- A 25/5 Pomodoro timer with a countdown in the menu bar
- Tricks: jump, spin, play bow, shake paw, play dead, zoomies, speak
- Drag her anywhere and she stays there next time
- Two dogs at once: menu › Pet › Bring a friend. The other dog trails a step behind, naps when she naps, bounces when she celebrates, and hops when you click it

## Make your own dog

You can swap Bee for any dog, for example a Pomeranian. Generate new frames with the prompts below, save them in `Sprites/` with the same file names, and run `./build.sh` again.

Every frame must follow the same rules, or the dog jumps around between frames:

- 192 x 192 pixels, transparent background (or flat magenta #FF00FF that you remove afterwards)
- Dog facing right, feet on the same bottom line in every frame, no shadow, no floor
- Same size, same pixel scale and same outfit in every frame

The app looks for these files, numbered from 0:

| Pose | File names | Frames |
|---|---|---|
| Sit (idle) | `adult_idle_0` to `_1` | 2 |
| Sleep | `adult_sleep_0` to `_1` | 2 |
| Working (while Claude works) | `adult_type_0` to `_1` | 2 |
| Alert | `adult_alert_0` | 1 |
| Wave | `adult_wave_0` | 1 |
| Walk | `adult_walk_0` to `_7` | 8 |
| Play bow, turn, jump, shake paw | `adult_bow_`, `adult_turn_`, `adult_jump_`, `adult_shake_` 0 to 3 | 4 each |

### Pomeranian starter set

`Sprites/pomeranian/` holds a second dog: sleep, sit, typing and alert (two frames each) and an 8-frame walk, already named for the app.

![Pomeranian sleeping, sitting, typing, alert and walking](docs/pomeranian.png)

Pick it from the paw menu > **Pet**. Poses it doesn't have yet (wave, play bow, turn, jump, shake paw) use its own sitting frames, so it still does every trick with the hops and spins, just without a special pose.

Any folder you add under `Sprites/` (for example `Sprites/cat/`, named the same way) shows up in that menu after `./build.sh`.

### Image prompt (one pose at a time)

```text
Pixel art sprite sheet of a [BREED, e.g. Rottweiler / Pomeranian] wearing [OUTFIT, e.g. red goggles and a blue collar with a red heart tag].
[N] frames in one horizontal row, each frame 192 x 192 pixels, evenly spaced with a clear gap between frames.
Pose: [POSE, e.g. a full walk cycle, side view facing right].
The dog faces right in every frame, same size, same pixel scale, feet on the same baseline.
Flat solid #FF00FF background, no shadow, no floor, no text, crisp hard pixel edges, no anti-aliasing, limited palette.
```

Poses to ask for, one sheet each:

- **Walk:** 8-frame walk cycle, legs alternating, tail moving, head bobbing slightly
- **Sit:** 2 frames sitting, the second one blinking or with the tail moved
- **Sleep:** 2 frames curled up asleep, the second with a slight breathing change
- **Typing:** 2 frames sitting, head tilted, watching something
- **Play bow, turn, jump, shake paw:** 4 frames each, start and end in the sitting pose

### Video prompt (for a smooth loop you cut into frames)

```text
Pixel art animation, side view, of a [BREED] wearing [OUTFIT], facing right, on a flat solid #FF00FF background.
The dog [ACTION, e.g. walks in place in a smooth loop / jumps once and lands / curls up and sleeps, breathing slowly].
Camera locked, no zoom, no pan, dog stays in the centre with feet on the same line.
Crisp hard pixel edges, limited palette, no shadow, no floor, no text. Seamless loop, 2 seconds.
```

Pull evenly spaced frames out of the video (8 for a walk, 4 for a trick), remove the magenta, and crop every frame in a set by the same box so the feet stay on the bottom edge.

## Optional: talk to Bee like Claude

If you have the `claude` command line tool installed, right-click Bee and choose **Talk to Bee**. Type or dictate, then press Return. Bee keeps one ongoing conversation with Claude, so follow-up questions work, and the full reply shows in the panel. **New chat** starts over.

- **Dog commands** such as "sit", "go for a walk" or "play dead" only work when that is the whole message. Anything longer goes to Claude.
- **Save as note** sends what you typed, or the best point from the chat, to Burn Notes. You can also say "save that as a note". This needs the Burn Notes app and its Claude connection named `burn-notes`.
- **Changing files** is off by default. Tick "Let Bee change files in" and pick a folder when you want Claude to edit files there.

Every reply is also saved to `~/mac-pet/answers`.

To make Bee react when Claude Code finishes or needs you, point Claude Code hooks at `macpet-hook.sh` with `done`, `waiting` or `error`.
