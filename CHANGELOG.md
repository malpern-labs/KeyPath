# Changelog

All notable changes to this project will be documented in this file.

The format is based on Keep a Changelog, and this project follows Semantic
Versioning once public release tags are established.

## [Unreleased]

## [1.8.2]

### Fixed

- **Starting a second script no longer stops the first.**
- **KeyPath keeps working while an AppleScript runs.** It could not respond until the script ended. Closing setup no longer waits for
  Finder either.
- **Virtual keys are sent in order.** A link that released a key could cancel the one that pressed it, or arrive
  before it, and leave the key down. So could one that came while KeyPath was asking about the press.
- **Typing stays in your app.** Running a script from the launcher, or answering KeyPath's question about a script, left
  KeyPath in front. The question now opens over your app without taking the keyboard, so you answer it with a click.
- **Quitting while a pack asks a question puts your other packs back.** The ones it replaced stayed off.
- **Questions about other rules no longer need Settings.** "Other rules use this" and "other rules are needed" now appear
  in a window of their own, over whatever you were doing.
- **KeyPath quits while it is asking something.** With a question open in one of its windows, Quit did nothing and a
  log-out was cancelled. Whatever it was asking is now answered with no change.
- **Cancel and Undo bring back every pack that another replaced.** A change saved at the same moment could leave one off.
- **Remapping comes back by itself after the keyboard engine crashes.** KeyPath asked you to quit and reopen it.
- **A restart no longer looks like a fault.** Opening KeyPath at that moment could open setup, and Settings said "Service
  Stopped".
- **Status says why remapping can't start** when KeyPath refuses your rules, instead of pointing at the switch.
- **Two quick changes to the Caps Lock setting are both kept.** The second could be lost.
- **Stop and Quit no longer wait for good** if macOS never answers a request to start the engine.
- **An option you pick on a pack that is off is kept until you answer.** A second question could lose it while the page still
  showed it, and Cancel could leave a hold time behind for the next time you turned the pack on.
- **Turning a pack off works from the command line when the list of packs is damaged**, as it does in the app. Both now say
  when the settings the pack replaced can't be brought back, and a rule that belongs to another pack stays protected.
- **"Only in" an app applies to the key you chose it for.** It could land on another key you had selected meanwhile.
- **You can always quit for an update.** If KeyPath couldn't put your keyboard back to normal first, it stayed open. It now
  says what may stay changed and offers Quit Anyway.
- **KeyPath no longer cancels a restart or log-out** when an update is waiting and it couldn't put your keyboard back to normal.
- **KeyPath says what to do when remapping can't start.** If your rules can't be used, or Caps Lock couldn't be put
  back, it opens Settings at Status instead of setup, which couldn't help.
- **Closing setup no longer leaves remapping off.** Pressing Escape while setup was starting KeyPath cancelled the start,
  and so did a fix that took longer than 12 seconds.

## [1.8.1]

Fixes for 1.8, and one menu item that never worked is gone.

### Fixed

- **Remapping comes back by itself.** One late signal from the part that changes your keys, such as
  on a very busy Mac, turned remapping off until you turned it on again. KeyPath now looks again,
  then restarts it, up to three times in ten minutes. An update, Quit or Uninstall that stops
  partway no longer leaves it off, and a restart waits while you hold a key or type a password.
- **The emergency stop sees the Control key.** Left Control + Space + Escape turns remapping off. It
  missed Control, and could not work until KeyPath was reopened if you gave it access after launch.
  If it can't turn remapping off, it now says so.
- **Opening KeyPath while it restarts remapping no longer opens setup.**
- **A rule saved while remapping starts is always loaded.**
- **A keyboard you plug back in gets its Caps Lock rules back**, even if remapping was started again meanwhile.
- **Going to another app ends a key change you started.** The next letter you typed there
  became the new rule, and the app never got it.
- **`keypath-cli remap h "volume up"` works.** The command accepted it, and then no rule
  worked at all. Rules already saved this way work again.
- **A command no longer saves a rule that can't work.** One wrong key name in `rule ensure`, or an
  imported collection that used a key you already had, was saved, and then no later change worked.
  The command now says what is wrong and saves nothing. If your rules are already in that state,
  you can still add, turn off and remove others.
- **Previews tell the truth.** `--dry-run` on an import or a new collection now finds the problems
  the real command would, and `config apply --dry-run` works if you have rules for one app.
- **An exported layer still opens after you import it.** The key that opens it was left out, as were
  icons, section names and rules for one keyboard.
- **Doctor no longer reports clashes with Neovim Terminal** that don't exist.
- **Commands keep your keyboard layout.** They wrote their files for a US keyboard, whichever
  one you had chosen.
- **Plugging in a keyboard keeps your letter layout.** Only the keyboard that is drawn changes.
- **A keyboard you import from a file is selected**, and clicking one that is only a possible
  match opens the search.
- **A saved change is no longer reported as unconfirmed** because something else asked the
  engine a question at the same moment.
- **The change you make last wins.** Removing an app's rule also removes one still being saved,
  and a pack you turn off stays off.
- **The on-screen keyboard no longer covers the update window.** It hides while you use that
  window and comes back after. Closing Help no longer shows it over Settings.
- **The on-screen keyboard comes back when the last window over it closes.** Opening a pack from
  the keyboard and then another from Settings could keep it hidden, and closing setup could show
  it over Settings.
- **Looking at your launcher shortcuts leaves things as they were.** If the on-screen keyboard was
  hidden, it hides again when you let go without choosing, and the app you were in comes back.
  A window or question opened meanwhile stays in front.
- **Switching packs always ends one way or the other.** If you closed the pack's page before the
  new pack was on, the old ones could stay off. Now they come back on.
- **Importing a keyboard uses the address or file you chose last**, and Cancel stops it. It could
  save the one before, or save it after you cancelled.
- **Setup or a pack in the Dock comes back** when you open it again, instead of opening twice.
- **Clearing all your rules clears them all, or none.** If KeyPath could not save the change, your
  rules for single apps were deleted anyway, and it said that everything was cleared.
- **Cancel means cancel when you turn a pack off in Rules.** KeyPath could ask again, or turn the pack
  off another way after the first had failed. Now it asks once, and tells you if it could not.
- **Settings opens where it should.** From the on-screen keyboard's status and the pack page's Back
  button it could open the wrong tab or nothing at all. If your rules stop KeyPath from starting,
  Settings opens at Status, which says why, and setup no longer opens over it.
- **A damaged list of installed packs no longer keeps a pack on.** You can turn it off in Rules or on its page.
- **KeyPath says a change worked only once it has.** Going back to a plain key and resetting your
  configuration could report success after a failure. Keystroke History's switch now says why it
  could not change.

### Changed

- **The same key names work everywhere.** The app, the command line and the shortcut guides now
  know the same keys.
- **Combo is offered only for keys that can have one.**

### Removed

- **Simple Key Mappings is gone from the File menu.** None of its changes could be added.
  Right-click a key on the on-screen keyboard and choose **Remap**, or use **Create Rule** in
  the Rules window.

## [1.8.0]

Pick a key. KeyPath asks what you want it to do, and tells you what it does now.

### Start from the key

Right-click a key on the on-screen keyboard and choose **Remap**. If it has no job yet,
choose one: another key, a shortcut, an app, or something different when held. If it has
one, you see it in a sentence, such as "When tapped Z, when held Left Option". Click an
underlined part to change it, or turn it off. Everything else is under **More choices**.

### Keep the rest

Change one key of Home Row Mods and the other keys stay as they are. Before, the whole
pack turned off. This works for packs that can leave a key out.

### KeyPath asks before a pack replaces your rules

When a pack you turn on clashes with your other rules, KeyPath asks first. Keep any of
them and nothing changes. The switches in Rules now ask too. If a change in the Mapper
turns something off, KeyPath tells you.

### Undo brings back what a pack replaced

Turn on a pack, and for a few seconds its page offers Undo. That now also brings back
what the pack replaced, such as your Colemak layout. In the Mapper, Undo takes back the
change its message is about.

### Off means off

Turn KeyPath off and the menu bar, the on-screen keyboard and Settings all say so. You
can turn it back on from each. It no longer looks like a fault, and looking at its status
in Settings no longer turns it on.

### Debug Logging, if you want it

Find it in **Settings → Advanced → Logs & Diagnostics → Details…**. It adds detailed
messages and the keys you press to a log on your Mac, and is off until you turn it on.
It replaces Verbose Logging, which no longer did anything.

### Fixed

**Your keys**

- **A key with a rule for one app keeps its normal rule everywhere else.** This was the
  known issue in 1.7.
- **A website, folder, script or layer set for one app stays in that app.** Some of
  these changed the key in every app.
- **A new key replaces what the key did before.** An old website, folder or script could
  be saved again.
- **Two quick changes to the same key keep the newer one.** The older one could win.
- **Recording the Delete key gives you Delete**, not Forward Delete.

**Your saved rules**

- **KeyPath no longer deletes a rule from your saved files to settle a clash.** The next
  time you make a change, it asks which one to keep.
- **A rule you turned off stays off.** An old record of its pack could turn it back on.
- **Restoring a backup restores your keyboard layout too**, and the layout shown is the
  one in use.
- **Turning a pack on again keeps the settings it gives back** when you turn it off.
- **Deleting a layer asks first**, and says what still uses it.

**The on-screen keyboard**

- **Colemak, Dvorak and other layouts show their letters.** Moved keys said "KEY MA…".
- **The top of the keyboard is readable in light mode.**
- **Layers that have only your own rules appear in the layer menu.**

**Packs**

- **Searching Rules finds KindaVim by name.**
- **A pack that another pack turned off shows as off on its page.**

**Privacy and power**

- **Logs no longer name the keys you pressed** unless Debug Logging is on. A report about a
  stuck key named the keys that were held, and recording a shortcut logged its keys.
- **KeyPath uses less processor time while you aren't typing.**
- **When an app pauses remapping, KeyPath names it only as a possibility.** macOS can name
  the app in front when one in the background is responsible.

### Command line: check your scripts

- **`rule` commands act on one layer.** Add `--layer` to name it (`rule ensure`
  doesn't take it). Without it, they use Base, or else the first layer with a rule for
  the key. They stop with exit code 5 if the layer has none. `rule remove`
  used to delete the key's rules on every layer.
- **A layer that something still uses stays.** `layer delete`, `layer rename` and
  `collection delete` stop and name what uses it, with exit code 3. The code is 4
  when the collection belongs to a pack.
- **`collection delete` checks the result first**, as `layer delete` does. It can
  stop because of a problem elsewhere in your configuration.
- **`layer delete` also deletes the layer's own rules**, and `layer rename` moves them.
  Both used to leave them behind. Both refuse layers that KeyPath or its packs supply,
  and `layer rename` refuses a name already in use.
- **`debug-logging` replaces `verbose-logging`** in `settings`. The command line can turn
  it off, but only a person can turn it on.
- **Layer names** can hold letters, numbers, `-` and `_`. `layer create` and
  `rule add --layer` used to save other names, which KeyPath then couldn't apply.
- **`collection duplicate`** refuses Neovim Terminal, Sequences and Chord Groups.
  KeyPath supports only one of each.
- **`pack list` counts a pack as installed when its rules are on**, even if you
  turned them on in Rules. Such a pack has no `installedAt`.
- **`pack uninstall` and pack settings** refuse, with exit code 4, a pack that
  another pack manages.
- **A command stops with exit code 4** if your rules changed while it was running.
  Run it again.
- **`collection enable --on-conflict replace`** turns off every rule that clashes, not
  only the first, and lists them under `turnedOff` in its JSON output.

## [1.7.1]

Three fixes for 1.7.

### Fixed

- **Rules for one app stay in that app.** If you left an app within about ten
  seconds, its rules could follow you into the next one. The same fault could
  bring back a layer you had just left.
- **App rules keep working after a save.** If you switched apps while a rule was
  saving, the new app's rules could stay off until you left it and came back.
- **The "Ready" badge goes away.** It could stay on the on-screen keyboard and
  cover the layer picker.

## [1.7.0]

Give a key a second job, then try it before you trust it with your next sentence.

### Practice in the Mapper

Add a Hold, Double Tap or Triple Tap and choose **Try It**. Press the key to see
what would happen. You can practice opening an app or running a shortcut without
actually doing either.

### See what changed

When your new mapping turns off a conflicting rule, the message stays put until
you respond. Use **Undo** to bring the old rule back. If KeyPath can't save a
change, it tells you.

### Make the keyboard yours

Find new keycap styles in **Settings → On Screen → Customize → Keycap Style**.
Keys that a layer doesn't use fade into the background.

### Find your shortcuts

Leader Key now lives in **Settings → Rules**. You can change KeyPath's own
shortcuts, too. Repair and removal tools are in **Advanced**.

### Backups and remapping

Restoring a command-line backup brings back Leader Key and the shortcut list.
Remapping resumes sooner after you leave a password field.

### Check a rule before saving

Run `keypath-cli rule ensure f z --dry-run` to see whether F can become Z. If
Home Row Arrows already uses F, the command explains the conflict and keeps your
existing rules intact.

### Fixed

- **Letters no longer go missing when your Mac is very busy**, in the slowdowns
  we could reproduce.
- **Making several rule changes in a row no longer switches remapping off.**
- **The on-screen keyboard no longer leaves a key lit** if you were holding it
  when remapping paused or restarted.
- **KeyPath uses less power when you aren't typing.**

### Known issue

- If a key has both a normal rule and a rule for one app, the normal rule stops
  working in your other apps. This also happens in 1.6. A fix is planned for 1.8.

## [1.6.1]

Three fixes for 1.6.

### Fixed

- **Saving a rule while you type no longer drops a letter.** A key still
  deciding between tap and hold could vanish as the new rules loaded.
- **A layer key you're holding stays held when rules are saved.** Before, the
  layer let go and the next keys typed plain letters.
- **Letting go of two modifiers together no longer leaves one held.**
- **`keypath-cli remap` no longer crashes**, and the examples in the guides work.

## [1.6.0]

You only have so many keys, and even fewer spare brain cells for remembering
what they do. This release helps with both: one Leader key to start your
shortcuts, a tree to keep them in, and a HUD for when your mind goes blank.

### Added

- **Leader shortcuts.** Choose one Leader key, then spell out what you want.
  Add the ready-made Editing group and **Leader → E → C** copies, while
  **Leader → E → V** pastes. E is for Editing, so there's a fighting chance
  you'll remember it.
- **The shortcut HUD.** Forgot the next key? Just hesitate. A small list shows
  the keys you can press next. Browse with the arrow keys, press Return to
  choose, or press Esc and pretend it never happened. If you know the path, type
  straight through. The action runs without waiting for the list.
- **The tree editor.** See every Leader shortcut in one place, with a preview of
  the HUD beside it. Group shortcuts, search by name or path, change a key by
  pressing the new one, or drag a whole branch somewhere better. You can link a
  layer such as Navigation and adjust its keys for that path alone. Undo has your
  back, and **Try It** lets you rehearse without running anything, so practicing
  Paste won't paste. Open **Settings → Rules → Sequences → Edit Tree…**
- **Home Row Mods presets.** Start with **Just Command**, **Shortcuts** or
  **Full Home Row**, and switch later without losing your timing.
- **Tune Typing** for Home Row Mods. Do ten short exercises, compare timings and
  apply the one that suits you. It needs **Full Home Row** on US QWERTY, with
  opposite-hand activation and the same timing for every finger. What you type
  stays on your Mac.
- A shorter pause for Shift in Home Row Mods, for words such as iPhone, and an
  option to repeat a letter when you tap it again and hold.
- Karabiner-Elements import now brings in layers you hold, rules limited to one
  app, and left Command shortcuts that type a different letter or number. The
  import summary explains anything skipped or changed.
- `keypath import karabiner --apply` imports a file and starts using it.
- **KeyPath explains password fields.** macOS keeps your original keys there. A
  short note beside the field says so the first three times, and the menu bar
  shows **Paused by macOS** until remapping comes back. If an app such as Terminal
  holds the keyboard longer, a message says what to do. For a note every time,
  turn on **Settings → On Screen → Always explain password fields**.
- An optional 30-day history of remapping interruptions, off by default. It
  never records key names or typed text.

### Changed

- **Sequences start with your Leader key.** With Right Control, Right Option or
  Caps Lock as Leader, tap it and type the path. With Space, Tab or Backtick,
  hold it and release it on its own first. A quick tap still types normally.
- **Sequences saved in 1.5.2 now work.** They had no effect before. A Space at
  the start is replaced by your Leader key, so Space, W becomes Leader → W. A
  sequence that opens a layer you turned off waits until you turn it back on.
- **Settings → On Screen** is new. Two live pictures, the keyboard and the
  shortcut list, each have a switch for what appears while you hold a layer key.
  Click one for its options. If you had changed when the shortcut list appears,
  check **Appears after** there. On Screen is ⌘3, so General is now ⌘4 and
  Repair/Remove is ⌘5.
- Drag the bottom edge of the **Settings** window to make it taller or shorter.
  KeyPath remembers the height.
- Caps Lock keyboard options and Caps Word moved to **Settings → Rules**.
- You can revoke approved scripts and links in **Settings → General → Advanced**.
- Fast typing protection is separate for Home Row Mods and Home Row Layer Toggles.
- KeyPath no longer suggests Home Row Mods timing changes from everyday typing,
  because it can't tell which key you meant.
- The remapping engine is now based on Kanata 1.13.
- Settings → General no longer has a Recording section. Its two choices had
  stopped doing anything.
- If your Mac has extra copies of KeyPath, Status lists them and can move them
  to the Trash right there.

### Fixed

- Remapping restarts by itself after macOS briefly stops keyboard capture. After
  repeated failures it stays off, your keyboard types normally and Status
  explains what to do.
- Changing a rule while Caps Lock Remap is on no longer interrupts remapping.
- A held key no longer keeps repeating after your Mac catches up from a slowdown.
- Looking up a QMK keyboard shows progress, and a clear message if the
  connection fails.
- Karabiner-Elements import reads the looser JSON that many real files use.

### Going back to 1.5.2

Version 1.5.2 can't read the new shortcut groups and may reset Sequences. Make a
backup before updating if you might go back, and restore it afterwards.

## [1.5.2]

### Changed

- Window Snapping keeps **More shortcuts** beside the preview, even when a
  permission warning is visible. Open it to see display, Space and undo shortcuts.
- Offline Help now uses guides for the exact app version.

### Fixed

- Reimporting Karabiner-Elements rules keeps unrelated shortcuts for the
  same app. KeyPath reports conflicts before saving the imported app mappings.
- Gallery Undo stays in sync when you switch packs quickly.
- Setup waits for permission checks to finish before advancing.
- Configuration backups include rules. You can open older configuration-only
  backups for manual recovery.
- Karabiner import skips rules that would lose a required modifier or switch
  it to the other side of the keyboard. This includes tap-hold rules and
  chords with required modifiers. If you re-import a configuration, review
  skipped rules for shortcuts that previously used the wrong key.

## [1.5.1]

### Added

- Caps Word capitalizes one word and then turns itself off. Set it as the
  Caps Lock tap action or turn on the option to press both Shift keys. You can
  also show a small indicator beside the text cursor in supported editors.

### Changed

- Gallery previews show which bindings a pack will install. When bindings
  overlap, you can keep an existing shortcut and skip the incoming binding.
  Switching between Home Row Arrows and Home Row Mods takes one confirmation.
- New choices for built-in rules appear automatically. Changes that need a
  decision can be reviewed on the affected rule.

### Fixed

- The live keyboard overlay returns to the correct layer when you release a
  layer key or use up a one-shot layer.
- If a Gallery pack switch fails, KeyPath restores the previous pack and
  settings so your existing shortcuts still work.
- Setup distinguishes a missing macOS permission from a case that needs a
  restart. You can sign out of macOS while the Setup window is open.
- Changing rules while Caps Lock Remap is enabled for all keyboards no longer
  leaves remapping stopped.

## [1.5.0] - 2026-12-03

A new engine. KeyPath now runs entirely as you, with no privileged helper,
background daemon or virtual keyboard driver, and needs one permission.

### Requirements

- macOS 27 or later on Apple Silicon. Macs on macOS 15 or 26 should stay on 1.0.1.

### Changed

- Remapping runs in a process KeyPath starts in your own session. The
  privileged helper, the launch daemon and the Karabiner virtual keyboard
  driver from 1.0.x are gone, and installing KeyPath no longer asks for an
  administrator password or a driver approval.
- Setup asks for one permission to remap keys. The pane name varies by macOS
  build, even within 27.3. You may see "Device Control and Data Access" or
  "System & App Protection Override". Use the pane that Setup opens. KeyPath
  no longer asks for Input Monitoring or Full Disk Access.
- Moving from 1.0.1: the old helper and services are not removed
  automatically. Follow [Moving from KeyPath 1.0.1](https://malpern.github.io/KeyPath/guides/upgrading-from-1-0-1/)
  once; your rules are kept.

### Added

- Mapper: a key can switch to a layer only while it is held, held-layer
  targets appear as named actions, and assignments can be swapped, copied and
  pasted from the Edit menu.
- Overlay: keys show the legend of the current layer's trigger, held layers
  are announced in every overlay mode, keys with several actions show a hover
  card without opening Mapper, and Hyper has its own four-point symbol.
- Japanese translation of the interface, reviewed end to end.
- Links that open KeyPath (`keypath://`) now ask before running an action
  that changes something, and refuse actions KeyPath does not know.

### Fixed

- Dictation apps that start on a held modifier, such as Aqua Voice holding
  Control and Shift, no longer stop at once while KeyPath is running.
- The guided tour keeps its controls in view in short windows.
- Caps Lock conflicts are attributed to the rule that causes them.


## [1.0.0] - 2026-06-13

First stable public release.

### Security

- The bundled Kanata engine is compiled without the `cmd` feature: the root
  daemon physically cannot execute shell commands regardless of config
  contents — a stronger guarantee than the previous opt-in toggle. Hand-written
  `(cmd …)` actions now fail validation with a clear message; use the
  consent-gated **Script Execution** actions (which run as the user, not root)
  instead.

### Added

- 22 ready-to-use rule packs (Home Row Mods, Caps Lock remapping, Vim & Neovim
  navigation, Quick Launcher, Window Snapping, Auto Shift, Numpad/Symbol/Function
  layers, and more), each installable in one click from the Gallery with a live
  preview.
- Live keyboard overlay showing per-layer key behavior in real time, including
  tap-hold and chord behavior.
- The Mapper: visual remap builder for tap/hold/shift/combo behaviors, multi-tap,
  app-specific overrides, system actions, app launches, and layer jumps.
- QMK (`keymap.c`) and Karabiner (`karabiner.json`) import. QMK import is
  comprehensive; Karabiner import covers simple key-to-key remaps.
- Mapper/overlay support for optional per-key shifted output customization:
  `Shift + key` can send a separate output from the tap/default output for
  global keystroke mappings.
- Release-governance docs: `SECURITY.md`, `CODE_OF_CONDUCT.md`, and this
  changelog.

### Changed

- Shifted-output editing is intentionally constrained to global keystroke
  mappings and is disabled for app-specific mappings, system actions, URLs, and
  advanced hold/combo/tap-dance behaviors.

### Known limitations

- Home Row Layer Toggles in "Toggle" mode assume the layers they point at are
  also enabled; if not, those keys no-op on hold (the rest of the keyboard is
  unaffected).
- Karabiner import covers simple remaps only — tap-hold, layer/variable, and
  device/app-conditional rules are not translated yet and are skipped with a
  summary.
- Changing the Leader key is done in the Rules tab; the CLI and hand-edited
  config files don't yet propagate Leader-key changes.

## [0.0.0-internal]

### Notes

- Pre-public-release baseline. Historical internal changes prior to OSS launch
  are tracked in git history and project documentation.
