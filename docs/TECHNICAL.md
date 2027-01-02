# HX-Effects Editor: technical notes

For whoever builds or changes the app. What it does, for the people who play through it, is in the [README](../README.md).

A native version of the web preset builder of
[hx-effects-nam-lite](https://github.com/scottlynn73/hx-effects-nam-lite), for an HX Effects with
or without its firmware: an app that reads the unit's presets over USB, edits them and stores them back, and a command line
tool (`hxfx`) that only reads. Presets are also saved to files, which the web page opens.

It needs macOS 15 and Xcode. Xcode's toolchain has to be the one in use:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
Tools/make_app.sh        # builds build/HX-Effects Editor.app
```

## Versions

`VERSION` holds the app's, which About shows: major.minor.patch. A new one goes out like this, with everything committed and the tests passing:

```bash
Tools/make_release.sh          # a zip for Apple and Intel Macs, in build/release
git tag -a v1.0.10 -m "HX-Effects Editor 1.0.10" && git push origin main v1.0.10
gh release create v1.0.10 build/release/HX-Effects-Editor-1.0.10.zip --title "HX-Effects Editor 1.0.10" --notes-file notes.md
```

The app is signed without an Apple Developer account, so a Mac that downloads it asks once before opening it.

On an Apple chip it never opens with Rosetta (`LSRequiresNativeExecution`): macOS 27 warns about whatever does, as macOS 28 won't open
it. Running the Intel half by hand to try it (`arch -x86_64`) brings that warning up too.

## The original project

`hx-effects-nam-lite/` is a clone of the original, left out of this repository. The app builds and runs without it; the tests
run its code to compare, and `Tools/make_catalog_json.js` reads its model lists. Paths in this file and in the code that start
with `web/`, `tools/` or `docs/` are in it (but for this file and `docs/images`).

```bash
git clone https://github.com/scottlynn73/hx-effects-nam-lite.git      # once, from the repository's top folder
```

Last checked against `802435f` (2026-12-27). To take in an update:

```bash
git -C hx-effects-nam-lite pull
# what changed in the files this app follows
git -C hx-effects-nam-lite diff 802435f -- tools/preset-builder tools/audition web/flasher.js web/nam2ir-core.js docs/hxedit-preset-format.md
node Tools/make_catalog_json.js      # new models, knobs, names or DSP costs
swift test                           # fails where the app and the page no longer agree
```

Then put the new commit in this section. A new firmware build, or one whose models changed, also has to be the one the unit
runs: a preset for another build can lock it up.

## The code

| File | What it does |
|---|---|
| `MessagePack`, `PresetBlob` | The unit's msgpack dialect, and changing a stored preset's bytes in place |
| `PresetBuilder` | Builds the preset the unit stores (`preset-core.js`) |
| `Catalog`, `ModelLibrary` | The models and knobs of each firmware build |
| `Preset`, `PresetRules`, `PresetConversion` | The preset being edited, its files, the unit's limits, and to and from the unit's form |
| `PedalPosition` | Where the expression pedals are, which isn't part of what someone set |
| `CommandCenter` | The commands of footswitches, pedals and snapshots, and their rules |
| `Switches` | What the footswitches do, and their colours |
| `HelixPreset` | HX Edit's `.hlx` files, both ways |
| `NAMCapture` | A NAM A2 Lite capture as an IR slot's samples (`web/nam2ir-core.js`) |
| `KnobFormat` | Knob values as the unit shows them, and read back when typed |
| `HXUSB/USBDevice`, `Channel` | The unit's data interface (IOUSBHost), and the two connections over it (`web/flasher.js`) |
| `HXUSB/UnitSession`, `HXUnit` | The requests to the unit; one session at a time, with a pause between them |
| `HXUSB/Sending` | Storing a preset in a slot: the checks before it, the copy of what it replaces, and reading it back |
| `HXUSB/IRSlots` | Storing, renaming and deleting what IR slots hold, as in `web/flasher.js` (`putNam`, `rename`, `remove`) |
| `HXUSB/GlobalSettings` | The unit's own settings, by HX Edit's numbers |
| `HXUSB/Backup` | A file of presets, in the setup page's format, so that page can put them back |
| `HXCore/LiveChanges`, `HXUSB/LiveLink`, `HXBuilder/LiveEditing` | Editing what the unit plays |
| `HXBuilder/Editor` | The preset being edited, with undo |
| `HXBuilder/UnitLibrary` | The sidebar's presets: the unit's, read all at once, or a backup's |
| `HXBuilder/AppController` | Opening, saving, backing up, and the draft kept between launches |
| `HXBuilder/Updates` | Whether GitHub has a newer release (`releases/latest`, without an account, at most once a day): it tells, and installs nothing |
| `HXBuilder/Favorites` | Blocks kept with their settings, in a file on the Mac |
| `HXBuilder/IRLibrary`, `IRWindow` | The IR slots, and your own files in them |
| `HXBuilder/Tone3000`, `TonePage`, `ToneWindow` | TONE3000's sign-in and tones, its own pages, and its window |
| `HXBuilder/*View`, `ValueText`, `BlockEditor`, `ModelBrowser` | The window, and the sheets for sending (`SendView`), for the unit's firmware (`FirmwareView`) and for the unit's settings (`SettingsView`) |

Quitting waits for a reading to end properly, or for a preset to arrive: cut off halfway, the unit's USB can get stuck, or
a slot damaged.

## Which unit

Only an HX Effects is ever opened (USB 0E41:4245, `USBDevice.pick`). Its siblings speak the same language, but have other presets:
the app names the one that is plugged in, and sends it nothing.

The unit can't tell which firmware it runs, and a preset made for another one can lock it up. So the app asks the first time it
sees a unit, and until then doesn't send presets or edit live. The answer is kept by the unit's serial number; Unit runs, in the sidebar,
changes it. Another unit plugged in its place is noticed before anything is written.

## Sending a preset

Unit > Send to Unit (⌘U). In this order, and nothing is written if a step fails:

1. The slot must still hold what it did when the presets were read.
2. The preset is built. One read from the unit is built on its own bytes, so what nobody changed stays as it was, tempo
   and footswitch labels included; unchanged, it is sent as it came. Any other is built on the slot's preset, or on 1A's if
   the slot is empty.
3. What it replaces is saved in `~/Library/Application Support/HX Preset Builder/Replaced Presets`. Open Backup opens it.
4. It is written as HX Edit does, and read back: up to three times, as the unit now and then scrambles a write. A slot that
   still differs is never loaded, as it could freeze the unit.
5. If asked, the unit loads it.

## The input and the output

The output (place 10 of the block list) has two values of its own in each preset: pan, 0 to 1, and level, -120 to 20 dB (`HelixFx_AppDSPFlowOutput` in HX
Edit's `io.models`; 0.5 and 0 dB in all 91 presets of a unit). OUT in the chain shows them. They go over with the whole preset (op 21): HX Edit surely has
a request for them, but it hasn't been recorded. They aren't different in each snapshot here, and a preset with a controller on them says so when it's opened.
The input (place 0) has none: its model is without the gate of the HX Stomp's.

## Favorites

Right-click a block in the chain to keep it under a name. Favorites, over the models' groups, puts it in any preset: the model,
its knobs as they are in the current snapshot, whether it's on, and its footswitch, MIDI CC and pedals. What the other
snapshots have isn't kept, and a footswitch the preset already uses is left out. A favorite is a copy: changing it, or the
block it came from, changes nothing else. A knob that picks an IR slot keeps the slot's number, whatever the slot holds later.

They are in `~/Library/Application Support/HX Preset Builder/Favorites.json`. The unit has favorites of its own, which HX Edit
shows: the app doesn't read or change those.

A right click on a preset in the sidebar copies it, and on another slot pastes it there, in the same order. It's what the slot holds, byte
for byte, and only from the unit that is plugged in: a backup doesn't say which firmware it was made for.

A preset dragged onto another slot changes places with what is there; onto an empty one it moves, and its slot is left as Clear leaves one.
Both slots are checked before anything is written (`UnitSession.exchange`), each is stored like any other and a copy of both is kept. If the
second can't be stored, both slots hold the first preset, and the bar says where the copy of the other is. The preset the unit plays is loaded
again from its new slot. Swapping touches two slots; moving the ones in between along, as a list would, could touch a hundred.

Clear, in the same menu, asks and then stores an empty preset named "New Preset" in the slot, in the same order as any other: a copy of what
was there is kept. Neither HX Edit's captures nor the page have a request that empties a single slot.
New Preset Here, on an empty slot, stores one like that and opens it: live, the unit goes to it.

## Live editing

As in HX Edit, it's always on: once the unit is read and its firmware is known, the editor opens the preset the unit plays, and
one session stays open (the page's `live.js`). Picking a preset in the sidebar loads it on the unit. The bolt in the toolbar turns
it off until the next launch. What changes goes over by itself (`LiveLink`), what is changed on the unit shows within a second, and nothing is
stored until Save. A file stays in the editor when it goes on, and nothing of it goes over until Apply, which stores it in the slot the unit plays
and loads it again.

Save (⌘S) stores the preset in the slot the unit plays, or asks for a slot when it isn't that one's. It writes a file on the Mac only for a
preset opened from one, or with no unit; ⇧⌘S always does. The question before changes are lost saves in the same place.

- `Preset.differences` (`LiveChanges`) tells what has a request of its own (knobs, on/off, the snapshot and its name) from the rest.
  For the rest the unit is given the whole preset to play (op 21), 0.3 s after the last change; its slot keeps what it holds. What can't be built
  (too much DSP, say) waits, with the reason in the bar, and what has its own request still goes over.
- NAM's Model goes over as a knob, as on the page (tried on a real unit
  on 2026-12-28: the sound changes at once), and so does an IR block's slot, as HX Edit does it. (Changed by a snapshot, the unit
  shows the other number but doesn't load the capture, so Model takes no controller.)
- Where the expression pedals are is in what the unit plays, and in what it stores: the values of the knobs they move and, for a
  block one turns on and off, a flag (field 11, `@overthresh` in HX Edit's files) that says the pedal is past the point, with the block's
  on/off already changed. So "off, not past" and "on, past" are the same setting (seen on a unit on 2026-12-30). Before anything is compared,
  `Preset.movePedals` puts both sides' pedals at the same place; it isn't a change, and isn't sent back.
- A preset with blocks on both paths at the same place is shown with them moved along. The unit gets it like that with the first change.
- Reading, sending or saving closes the session and opens it again after (about 2 seconds).
- While something waits, a knob or a block changed on the unit is taken over (`Preset.takeOver`), also one changed during a pause.
  The two are apart, and nothing goes over, when the unit changes anything else, or a block that isn't in the editor any more.
- When the app opens with changes that weren't saved and the unit plays what their slot holds (it was turned off), they go over. When it
  plays another slot, the bar offers to go back to theirs.
- The preset the unit plays has its split and merge at 0 while path B is empty. One stored like that crashed a unit, so
  whatever is sent gets places for them (`PresetBlob.withRouting`), an unchanged copy too. Where they are isn't compared then.
- After a load request (op 20) the unit answers that it's done in 4 ms, but goes to the preset some 0.4 s later:
  notification 8, then 4. In between it can give the new preset's bytes with the old slot's number.

`HX_LIVE_SLOT=32C` tests it on a real unit: it loads the slot, makes every kind of change to what plays, and stores nothing. (Done on 2027-01-01: each takes the unit 13 to 120 ms.)

HX Edit's requests for changing what plays, recorded on 2027-01-01 with `tools/usb/usblog.c` of the original, on HX Edit 3.82 and the NAM + Amps
firmware. All are type 6; places (98) and knobs (28) as in the original's `docs/hxedit-preset-format.md`. Those in bold are the ones the
app makes.

| Action | Request |
|---|---|
| **play a whole preset** (undo) | op 21 {110: blob}; answers 1, and done as notification 20 some 0.3 s later |
| **another snapshot** | op 88 {92: snapshot}; notification 46 |
| **rename a snapshot** | op 89 {92: snapshot, 109: name} |
| **another IR** | op 30, as a knob |
| add a block | op 39 {98: place, 99: the block, without values}; answers the block with the model's own; the unit adds an IR's MD5 |
| another model | op 40 {98: place, 100: {23: False, 25: model id, 26: -1}} |
| remove a block | op 28 {98: place} |
| move a block, also to the other path | op 43 {75: from, 76: to} |
| move the split; the merge | op 46 {98: place}; op 47 {98: place} |
| a block on a footswitch; off it | op 56, op 57 {98: place, 102: switch, from 0} |
| a footswitch's colour | op 61 {102: switch, 66: colour} |
| a knob on a controller | op 37 {98, 29: True, 26: 0, 28: knob, 74: source, 71: 4, 129: False}; its ends: op 65 (min) and 66 (max), with 119: value |
| a block on a pedal | op 37 {98: place, 95: position, 96: wait, 74: source, 71: 0} |
| select a block | op 78 {98: place} |

## Footswitches

The Footswitches tab (⇧⌘K): what each switch does (blocks on and off, knobs between two values), its label, its colour, and
whether it's latching or momentary. A block's on/off can be on one switch, a knob on one controller, and a switch takes 8 of
them (HX Edit's guide).

- The tab shows Line 6's picture of the unit, when the app is built with it (`Tools/make_unit_picture.swift`): blank screens, and the
  rings' light in a file of its own, to colour. A switch looks dim when all the blocks on it are off.
- A knob on a switch is always at one of its two values: so were all 11 in a unit's presets. A new one goes from the value it
  has to the farther end, and turning the knob changes the value it is at.
- A colour is stored as its place in HX Edit's list (`HelixControls.json`, `footswitchLED`). The unit's presets have 2-9, and
  agree with it; White, Pink and Off haven't been seen in one.

## Global settings

Unit > Global Settings (⌘G): the levels of the input, the output and the two sends/returns, instrument or line. They are the
unit's, not a preset's, and HX Edit has no page for them. Its program has the requests, though: type 6, op 24 reads one ({118:
number}), op 25 changes it ({118: number, 119: value}), and op 85 reads them all, for its backups. The numbers are from its table of
globals. On the unit, all four read as its own screen shows them, and op 25 changed the output level and nothing else.
(2026-12-28.)

`hxfx settings` prints every setting. `HX_LEVEL=1 swift test --filter changesASettingOfARealUnit` changes the output level of a real
unit and puts it back.

## Command Center

The Commands tab (⌘K). A command needs a footswitch to itself: choosing one takes blocks and knobs off it. A preset holds 12
at most. Kinds marked "Not checked on a unit yet" are as the firmware describes them.

## HX Edit's files

Open takes an `.hlx`, and File > Export for HX Edit writes one, after saying what it can't hold (hx-effects-nam-lite's own effects, such
as NAM A2 Lite). Opening one says what was left out: models this unit hasn't got, a split other than Y, the tempo.

How they are made, from 44 of an HX Effects and some 2,000 of its siblings (not in the repository):

- JSON, `schema` "L6Preset", `version` 6; `data.device` is 2162693 for an HX Effects. All its blocks are in `dsp0`, with
  `@position` 0-8; `split` and `join` give theirs plus one.
- A block's `@model` is the firmware's name without Mono or Stereo, and `@stereo` says which, when there are both.
- `@controller`: 1 and 2 the pedals, 3-8 footswitches 1-6, 9 MIDI, 10 snapshots. `@fs_index` 1-6 is a footswitch; 14 and 15
  are taken to be a pedal turning the block on and off.
- Not seen in any file, so written by analogy: knobs moved by a MIDI CC, a pedal's MIDI CC command, the looper as an Instant
  command. No file the app exports has been opened in HX Edit yet.

`HX_HLX=folder swift test --filter realFiles` opens every `.hlx` in a folder, and writes the HX Effects' again to compare.

## TONE3000

Unit > Captures from TONE3000 (⌘T), after `tools/audition/`. It needs a publishable key (`t3k_pub_…`) from your own TONE3000
settings, with `hx-preset-builder://callback` as redirect address if it asks for one. Never put a secret key in the app.

- Signing in and picking a tone are TONE3000's own pages (its Select flow), shown beside the list as soon as the window opens (`TonePage`). A tone opened from the list
  takes the page's place, and the page waits as it was. The list is read again when the mouse gets to it, for what was just favorited in the
  page: at most every 3 seconds. The pages come back by going to
  the redirect address, which only that page answers. Its cookies are kept by WebKit, apart from Safari's; Sign Out clears them.
  Up to 1.0.5 it was the system's sign-in window (`ASWebAuthenticationSession`): macOS shows those one at a time, and one left open when
  the app quit kept every later one from coming up.
- The heart puts a tone in the account's favorites or takes it out (`PUT` and `DELETE /tones/{id}/favorite`). One taken out stays in their list until
  that is loaded again. Not tried with the real TONE3000 yet: its documentation doesn't say whether that needs a scope of its own.
- The tokens are kept in the Keychain. An app built again is
  another one to the Keychain, so macOS may ask once more.
- Save converts a capture and stores it in the first empty slot from 1 to 21, or in the one picked. It asks before replacing
  anything, and what is replaced goes to the Replaced Presets folder as a `.wav` that HX Edit imports. There is no listening on
  the unit first, as the original's page has: a tone's page on TONE3000 is for that.
- Captures aren't saved on the Mac.

Signing in and storing a capture in a slot have been done with the real TONE3000 and a real unit, before Save took the place of
Audition and Keep. The tests use
made-up ones.

## IRs and your own captures

Unit > IRs and NAM Captures (⌘I): the 128 User IR slots, which presets use each, and adding, renaming, exporting and deleting
(`IRLibrary`, `IRWindow`). The requests are HX Edit's, as `web/flasher.js` makes them: op 9 stores, 10 renames, 11 reads, 15 deletes.

- A `.nam` is converted as on the setup page, and has to be A2 Lite. NAM A2 Lite's Model knob only reaches slots 1 to 21, so captures go there.
  The limit is in the firmware: Model is a plain list of 21 values, the longest a stock model has (`nam_host.py` in the original).
- A NAM block lists only captures, and an IR block only IRs (`IRLibrary.choices`), plus whatever the block has now. What a slot holds
  is found out by reading its samples once, when such a block or the IR window is opened, and remembered by MD5.
- A `.wav` or `.aif` becomes what HX Edit's guide describes: 48 kHz, mono (the left channel), 2,048 samples, cut or filled with
  silence. Its level isn't changed. HX Edit's own conversion hasn't been compared with this one.
- A capture is told from an IR by its header, so a converted one that was exported as `.wav` comes back as it was.
- What is replaced or deleted goes to the Replaced Presets folder as a `.wav` first, and nothing is changed if the slot isn't what it was
  when the unit was read.

## The command line tool

Quit HX Edit first. It only reads the unit.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift run hxfx list
swift run hxfx settings                                  # the unit's own settings, by HX Edit's numbers
swift run hxfx backup ~/Documents/presets-backup.json    # presets are private: keep them out of the repository
swift run hxfx check ~/Documents/presets-backup.json amps
```

`check` opens each preset of a backup, builds it again and lists what didn't survive.

## Tests

They run the web page's own code in Node and compare: models, bytes, reading, editing rules and values. Xcode and Node
are needed.

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

The USB tests talk to a made-up unit, and compare every byte sent with what `web/flasher.js` sends to it. The base preset
in the tests is made up from `docs/hxedit-preset-format.md`. To compare with the page on real presets as well, point
`HX_BACKUP` at a backup (and `HX_FIRMWARE` at the unit's build, `amps` when not said):

```bash
HX_BACKUP=~/Documents/presets-backup.json swift test --filter RealPresetTests
```

`HX_SEND_SLOT=32C` stores ONE preset on a real unit, in a slot that has to be empty, and checks that nothing else changed.
`HX_SWITCH_SLOT=32C` does the same with a preset that uses the footswitches ("FS TEST"), in a slot that is empty or holds a test preset.
Back the unit up first. (First done 2026-12-27, on a unit with the NAM + Amps firmware.)

`HX_UNIT=1` also reads a unit on USB, and `HX_PICTURES=folder` saves pictures of the window. The app's tests show small
windows for a moment.

The README's pictures (`docs/images`) are of a made-up unit too, so that nobody's presets are in them. After changing the windows:

```bash
HX_ARTWORK=$PWD/Artwork HX_SCREENSHOTS=$PWD/docs/images swift test --filter Screenshots
```

After changing `fw-catalog.js`, `fair-costs.js` or `real-names.js`, run `node Tools/make_catalog_json.js`.

## Where it differs from the page, on purpose

- A whole-number knob with a negative value (Pitch Wham, Simple Pitch...) can be set per snapshot. The page stops with
  "cannot change ... in place" when the current snapshot's value is -1 to -32.
- Placing a stereo block checks its stereo DSP load. The page checks the mono one.
- Controllers are numbered in the knobs' order, not in the order they were added.
- Percentages that go below 0% or up to 200% (Deluxe Phaser's Feedback, Stereo Imager's Width, Stutter Edit's Speed) show as such.
  The page shows 50% as 1%.

- A preset read from the unit keeps what the page drops: an expression pedal turning a block on and off, FX Loop 2's Trails
  switch, footswitch labels, colours, order and momentary switches, and commands whose settings are in section 2 alone.
- A snapshot that isn't marked as used (`10 → 10 → [k] → 0`) shows the current snapshot's blocks on and off, as the unit
  plays it. The page shows, and then stores, the states it holds: 17 of 90 presets would have sounded different.

## Still lost when a preset is changed

- Blocks whose model isn't in the catalogue: ids 568, 569 and 579 (13A Lipstate, 11C GlitchVerb). The app says so when it
  opens one, and again before sending. Unchanged, the preset is sent with them.
- 11A Army Knife: its Mod/Chorus Echo is another effect in hx-effects-nam-lite's builds, with fewer knobs.

The license and the credits are in the [README](../README.md#license-and-credits).
