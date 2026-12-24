# Manual verification

The unit tests (`scripts/build.sh test`) cover the pure logic only — the lock
surface, multi-monitor coverage and the launcher visuals can only be exercised
by hand. This file is the checklist
for findings that were fixed but never confirmed on real hardware.

## How to run

```sh
scripts/build.sh release      # or: scripts/install.sh after a build
```

Enable **Settings → Enable debug logging** before the multi-monitor cases so
the rebuild path is observable. Logs go to the macOS Console (filter
`KeebLock`) and to `~/Library/Logs/KeebLock/keeblock.log`.

Tail the log file while testing:

```sh
tail -f ~/Library/Logs/KeebLock/keeblock.log
```

---

## F11 — fullscreen restore survives a mid-lock display change

**What changed:** A display-arrangement change while locked
(`didChangeScreenParametersNotification`, debounced 0.3 s) now rebuilds the
lock windows via `LockWindowManager.show(rebuild: true)`, which preserves the
captured `movedDisplays` instead of re-capturing. Before the fix the re-capture
saw Desktop (displays were already parked off fullscreen), `movedDisplays` went
empty, and at unlock the user was left on Desktop instead of their fullscreen
app.

**Needs:** 2+ monitors.

**Steps:**
1. Put an app into **native fullscreen** on the secondary monitor (e.g. Safari
   or QuickTime → green-button fullscreen, so it owns its own Space).
2. Switch focus back and start KeebLock (⌘S or the launcher button). All
   screens should be covered; the secondary display slides off the fullscreen
   Space onto the lock.
3. **While locked**, change the display arrangement. Any of:
   - unplug or plug a monitor,
   - change a display's resolution in System Settings → Displays,
   - drag the displays to rearrange them.
4. Watch the log for `screen params changed — rebuilding lock surface for N
   screen(s)` followed by `hide: N window(s) (rebuild)`.
5. Confirm the **new** screen set is fully covered — no usable desktop strip
   anywhere.
6. Type the codeword to unlock.

**Pass:** the fullscreen app is restored to its fullscreen Space after unlock.
**Fail (the regression this guards):** unlock drops you onto Desktop and the
app is no longer fullscreen.

**Stage count across the rebuild:** the session record keeps the highest stage
reached before the display change. Repeat with the largest pixel size, type
until the HUD shows stage 2 or higher, then change the arrangement and unlock
right away. The newest cleaning-history entry must show one dot per stage, not a
single dot.

---

## F24 — keyboard backdrop / wipe positioning (no-visual-change refactor)

**What changed:** The per-row key-geometry walk was extracted into a single
`KeyboardPositionMap.forEachKey`, shared by the keycode→position table and the
Trailmap backdrop. The math is meant to be **bit-identical** — this is a
regression check, not a behaviour change.

**Steps:**
1. **Trailmap backdrop:** Settings → Trailmap → open the map. Inspect the
   keyboard outline: rows aligned, key widths proportional (Tab/Caps/Shift
   wider, spacebar widest and centred), nothing shifted, clipped or
   overlapping.
2. **Wipe positioning:** start a lock and type across the keyboard. The wipe
   cells must land under the keys pressed — `Q` clears top-left, `P` top-right,
   the spacebar clears bottom-centre, number row along the top.

**Pass:** backdrop and wipe-to-key mapping look exactly as before the refactor.
**Fail:** any key visibly mispositioned or a wipe landing at the wrong cell.

---

## F30 — water-fill meniscus amplitude

**What changed:** `WaterShape` amplitude was `5.5 * max(0, 1 - (frac-0.85)/0.15)`,
which is huge at low fill (~37 px at empty) and only shrinks past 85 %. It is
now `5.5 * min(1, max(0, (1-frac)/0.15))` — constant 5.5 px for most of the
fill, fading to 0 only in the last 15 %.

**Steps:**
1. Trigger the launcher start button's fill animation (press/activate **Start**).
2. Watch the water surface wave as it rises.

**Pass:** the wave amplitude looks steady through most of the rise and only
flattens out as the water tops off.
**Fail (the old bug):** the wave starts large/violent when nearly empty and
calms down as it fills.

---

## F31 — disabled re-check after the fill animation

**What changed:** After the 0.85 s fill, `WaterFillButton` now re-checks
`disabled` before calling `action()`. The button's `disabled` is
`controller.isLocked || !accessibilityGranted`. If that flips true during the
fill, the button resets without firing `action()`.

**Hard to trigger naturally** — it needs the disabled condition to become true
inside the 0.85 s window. Practical checks:
1. **No regression:** normal use — press Start, lock arms correctly every time.
2. **Guard path (best-effort):** start the fill, then within ~0.85 s make the
   button disabled (e.g. trigger the lock through the ⌘S menu shortcut, or
   revoke Accessibility). Confirm there is no double-start and no crash; the
   button should just reset.

**Pass:** no double-start, no crash; normal start still works.

---

## Modifier pairing and ⌘⌥Esc after the `ModifierTracker` extraction

**What changed:** The press/release pairing of modifier keys and the ⌘⌥Esc
check moved from the event tap into the value type `ModifierTracker`. Meant to
be behaviour-identical; the rules are unit-tested, the live event stream is not.

**Steps:**
1. Start a lock, wait two seconds, and watch the control-key counter in the HUD.
2. Press and release each modifier once: left/right Shift, Control, Option,
   Command, and Fn.
3. Press Caps Lock three times.
4. Start another lock with ⌘S, keep ⌘ down for a second, release it, then
   press and release ⌘ twice.
5. Hold ⌘ and ⌥ and press Esc. Repeat in a second lock with the right-hand
   ⌘ and ⌥.

**Pass:** one wipe per modifier press and none on release (two in step 4),
three wipes for Caps Lock, and ⌘⌥Esc unlocks both times.
**Fail:** a wipe on release, every second Caps Lock press not counted, or
⌘⌥Esc not unlocking.

---

## Codeword on non-Latin keyboard layouts

**What changed:** Every keystroke now feeds exactly one character to the
codeword matcher: the layout's ASCII letter or digit, otherwise the US-ANSI
letter at that key position. Before, keys producing punctuation, a combining
mark or nothing were dropped (Greek `Q` = `;`), and keys producing two letters
counted twice (Arabic `B` = `لا`), so some codewords could not be typed. The
rule was checked against the installed layouts' key tables, not with a live tap.

**Steps:**
1. Add the Greek layout in System Settings → Keyboard → Input Sources and
   switch to it. Set the codeword to `quartz`.
2. Start a lock and type `quartz` by US key position.
3. Repeat with Arabic (PC) and `basalt`, and with Vietnamese and `rainier`.
4. Repeat with your normal layout and any codeword.

**Pass:** the lock opens on the last letter each time.
**Fail:** progress stalls at a letter. ⌘⌥Esc still unlocks.

---

## Permission revoked while locked

**What changed:** The app now checks once a second whether the event tap is
still enabled and the Accessibility permission still granted, and re-enables
the tap or unlocks. Before, it only reacted to a notice delivered through the
tap itself, and it re-enabled the tap without looking at the permission.

**Steps:** Save your work first; the failure mode is a frozen keyboard.
1. In Terminal, run `sleep 15; tccutil reset Accessibility bmako101.KeebLock`
   and start a lock right away.
2. Wait 20 seconds without touching anything.
3. Grant the permission again afterwards.

**Pass:** the lock closes within about a second of the reset, the alert
"KeebLock unlocked itself" is in front, and typing works.
**Fail:** the lock stays up, or keyboard and pointer freeze.

---

## Codeword while another process holds Secure Event Input

**What changed:** Secure Event Input hides key events from the event tap. The
lock now also reads keys that arrive in KeebLock itself, so the codeword can
still be typed. The handling is unit-tested; that macOS delivers the keys to
KeebLock in this state is not. macOS keeps ⌘⌥Esc to itself in this state and
opens Force Quit behind the lock, so the lock now unlocks when that window
appears.

**Steps:**
1. In Terminal, run the following. It ends by itself after two minutes:
   `swift -e 'import Carbon; import Foundation; EnableSecureEventInput(); print("on"); sleep(120)'`
2. Once it prints `on`, start a lock in KeebLock and type a few letters, then
   the codeword.
3. Repeat, and press ⌘⌥Esc instead of the codeword.
4. Repeat step 2 without the helper running.
5. Focus loss: run `sleep 15; open -a TextEdit` in Terminal, start the helper
   from step 1 in a second window, then start a lock. After TextEdit has come
   up behind the lock, click the lock screen and type the codeword.

**Pass:** the wipe counter goes up by one per key in both cases and the
codeword unlocks. In step 3 the lock closes within about a second and the Force
Quit window is visible; close it.
**Fail:** the counter stays at zero (in step 5: after the click), every key
counts twice, or the lock stays up in step 3.

---

## HUD counters refresh only after input

**What changed:** The counters used to redraw about 15 times a second for the
whole lock. They now redraw only when there was input since the last redraw.

**Steps:** Start a lock. Type a burst, click, scroll, press a volume key and
swipe between Spaces, pausing two seconds after each and reading the counters.

**Pass:** every counter shows its final value at once and does not change later.
**Fail:** a counter lags behind until the next input.
