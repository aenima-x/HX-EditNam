<p align="center"><img src="docs/images/icon.png" width="128" alt="The app's icon"></p>

<h1 align="center">HX-Effects Editor</h1>

<p align="center"><b>A Mac app to build, tweak and organize the presets of your Line 6 HX Effects.</b></p>

> **This app goes with [hx-effects-nam-lite](https://github.com/scottlynn73/hx-effects-nam-lite), and was inspired by it.**
> That project, by scottlynn73, is a free firmware that lets the HX Effects play real amps, as NAM captures. It also has a preset
> builder that works in the web browser, and this app is that idea turned into a Mac app. **Install its firmware on your pedal first.**

Then plug your pedal in by USB, open the app, and your presets are there. Turn a knob on the screen and you hear it right away.

![The editor, with a preset open](docs/images/editor.png)

- [What you need](#what-you-need)
- [Installing the app](#installing-the-app)
- [Getting started](#getting-started)
- [Building your sound](#building-your-sound)
- [Snapshots](#snapshots)
- [Footswitches](#footswitches)
- [Organizing your presets](#organizing-your-presets)
- [Starting a new preset](#starting-a-new-preset)
- [Favorites](#favorites)
- [Amp captures (NAM)](#amp-captures-nam)
- [Captures from TONE3000](#captures-from-tone3000)
- [Your own captures and IRs](#your-own-captures-and-irs)
- [Command Center](#command-center)
- [Input and output levels](#input-and-output-levels)
- [Backups, and undoing mistakes](#backups-and-undoing-mistakes)
- [Shortcuts](#shortcuts)
- [Questions](#questions)

## What you need

- A **Line 6 HX Effects**. Only that one: the app won't touch an HX Stomp, a Helix or any other pedal.
- **The [hx-effects-nam-lite](https://github.com/scottlynn73/hx-effects-nam-lite) firmware on it.** You install it from its
  [setup page](https://scottlynn73.github.io/hx-effects-nam-lite/), not from this app: read the instructions and warnings there first. It comes in three versions: NAM, NAM + Amps, and
  NAM + Amps + Effects. Remember which one you choose, because the app will ask.
- A Mac with **macOS 15** or later, and a USB cable.
- **HX Edit closed.** Only one of the two can talk to the pedal at a time.

## Installing the app

1. Download the `.zip` from the [latest release](https://github.com/aenima-x/HX-EditNam/releases/latest), and open it.
2. Drag **HX-Effects Editor** to your Applications folder.
3. Open it. **Your Mac will block it the first time.** That's expected: see below.

> **"HX-Effects Editor" Not Opened: Apple could not verify it is free of malware**
>
> Your Mac shows this for any downloaded app that isn't registered with Apple, which costs money every year. It doesn't mean that
> something bad was found. To open it:
>
> 1. Click **Done**. Don't click **Move to Trash**: that deletes the app.
> 2. Go to **System Settings > Privacy & Security**, and scroll down to **Security**.
> 3. Next to the message about HX-Effects Editor, click **Open Anyway**, and confirm with your password or Touch ID.
>
> No button there? Try to open the app again, and go back: it only shows for a while after you try. You do this once for each version
> you download. Only do it with a copy downloaded from this page.

**New versions:** once a day, when you open it, the app asks GitHub if there's a newer version, and shows a bar at the top if there is.
It doesn't download or install anything by itself: you get the new one as above. It sends nothing about you or your presets. To look
right now, or to turn this off, open the **HX-Effects Editor** menu.

## Getting started

1. Quit HX Edit, plug the pedal in and turn it on.
2. Open HX-Effects Editor. It reads all your presets, and opens the one you're playing.
3. The first time, it asks **which firmware your pedal has**. Choose the version of hx-effects-nam-lite that you installed.

<img src="docs/images/firmware.png" width="420" alt="The question about the pedal's firmware">

Take a moment to get that answer right: a preset made for a different firmware can freeze the pedal. If you aren't sure, choose
**Not Now**. You can still look around and edit, and nothing is sent to the pedal.

**Before you change anything, click Back Up…** at the bottom left. It saves all your presets in a file on your Mac.

## Building your sound

![A preset's chain](docs/images/chain.png)

Your signal goes from left to right, as on a pedalboard. The second row is a parallel path, for sending part of the signal
through something else.

<img src="docs/images/models.png" width="295" align="right" alt="The list of effects">

- **Add an effect:** pick a kind on the right (Distortion, Delay, Reverb…) and drag an effect to the chain. Or click a
  place in the chain, and then the effect.
- **Move it:** drag it to another place.
- **Play two effects side by side:** drop one of them on the second row. Two circles mark where that path leaves and comes back:
  drag them sideways until the other effect is between them. As you drag, the app says what plays alongside.
- **Turn it on or off:** click the power button under it.
- **Change its sound:** drag its knobs. What a knob does shows on the pedal and in your ears as you turn it. For an exact value,
  click the number under the knob, type yours and press Return.
- **Make your presets equally loud:** click **OUT**, at the end of the chain. Its **Level** turns the whole preset up or down, and
  **Pan** moves it to one side. Each preset has its own.
- **Changed your mind?** ⌘Z undoes it.

The effects show the name of the real pedal each one is based on, so you can look for "TS808" or "CE-1". If you prefer
Line 6's names, turn off **View > Real Gear Names**. To see a simple icon for each kind of effect instead of the pictures, turn
off **View > Real Gear Pictures**.

The **DSP** bar tells you how much of the pedal's power the preset uses. Each effect in the list says how much it takes.

**You hear it right away.** Whatever you change goes to the pedal by itself: knobs, effects you add, move or take out, snapshots,
footswitches, all of it.

**Saving.** Nothing is kept until you save. Press **⌘S** and the preset is stored in its place on the pedal.

<br clear="right">

## Snapshots

A preset has four snapshots: four versions of the same sound, to go from verse to chorus with one press and no gap. Pick one
at the top and give it a name.

Each snapshot remembers which effects are on. It can also remember the position of a knob: click the word under the knob
(it says **Assign**), choose **Snapshots**, and set that knob differently in each one.

That same little menu lets an expression pedal, a footswitch or MIDI move the knob. For a whammy or a wah, click **Assign** under
its **Position** knob and choose **EXP 1**: your expression pedal now moves it.

**On/off by pedal** goes one step further, as in a wah without a button: the effect is off while the pedal rests on its heel, and
comes on as you push it. **EXP 1** is the pedal plugged into the jack marked PEDAL 1, and **EXP 2** the one in PEDAL 2.

## Footswitches

![The Footswitches tab](docs/images/footswitches.png)

Click a switch on the picture of the pedal and decide what it does:

- **Turn effects on and off**, one or several at once.
- **Move a knob between two positions.** Here, "Echo Up" takes the mix of the echo from 25% to 60%.
- **Its name** on the little screen, and the **color** of its ring.
- **Latching** (press on, press off) or **momentary** (only while you hold it down).

One switch can do up to eight things together: more drive, more echo and a boost, in one step.

You can also pick the switch from the effect itself. The menu says what each switch already does, so you don't use a taken one
by mistake.

## Organizing your presets

<img src="docs/images/presets.png" width="232" align="right" alt="The list of presets">

The list on the left is what your pedal holds. Click a preset and the pedal changes to it. The little speaker marks the one
that's playing. An orange dot before a name means you changed that preset and haven't saved it yet.

**Drag** a preset onto another one in the list and they swap places. Onto an empty place, it moves there. The app asks first, and the
pedal goes on playing what it was playing.

**Right-click** a preset to:

- **Copy** it, and then **Paste** it in another place.
- **Clear** its place, to leave it empty.
- Start a **New Preset Here**, on an empty place.

To change a preset's name, type it in the box at the top of the editor and save.

Looking for one? Type part of its name in the search box.

<br clear="right">

## Starting a new preset

**To hear it while you build it,** right-click an empty place in the list and choose **New Preset Here**. The pedal goes there, and you
hear each effect as you add it.

**To build it without touching what's playing,** press **⌘N**. When it's ready, press **⌘S** and choose where it goes:

<img src="docs/images/send.png" width="460" alt="Choosing where a preset goes">

If there's something in that place already, the app tells you, and keeps a copy of it.

## Favorites

<img src="docs/images/favorites.png" width="258" align="right" alt="The list of favorites">

Found the perfect echo? Right-click it in the chain, choose **Add to Favorites…** and give it a name. It's saved with all its
knobs as you left them.

From then on it's under **Favorites**, at the top of the list of effects, ready to drop into any preset.

These favorites live on your Mac. They're separate from the ones you may have in HX Edit.

<br clear="right">

## Amp captures (NAM)

HX Effects has no amps of its own. The hx-effects-nam-lite firmware lets it play **NAM captures**: snapshots of the sound of a
real amp, made by people all over the world. Its versions with Amps also add amps and cabinets to the list of effects.

Add the effect **NAM A2 Lite** and choose the amp under **Model**, which lists the captures on your pedal. (An IR block lists
only the IRs.)

![The NAM block, playing a capture](docs/images/nam.png)

## Captures from TONE3000

![The TONE3000 window](docs/images/tone3000.png)

[TONE3000](https://www.tone3000.com) is a huge library of captures shared by players. Open it with **Unit > Captures from
TONE3000…**, or from the list of IRs and captures. Sign in with your account: on the left you'll see your favorite tones, the ones
you've downloaded, and what's new and popular, and on the right TONE3000 itself, to search and to listen.

1. Look around in TONE3000, and mark the tones you like as favorites: they show up in your list. Click one there to see its captures.
   **Back to TONE3000** takes you to where you were.
   The heart beside each tone adds it to your favorites or takes it out, on TONE3000 too.
2. Click **Save** next to a capture to put it on your pedal. It goes to the first empty place, or to the one you choose.
3. Add **NAM A2 Lite** to a preset, and pick the capture under **Model**.

The first time, it asks for a key: you make one in your TONE3000 settings, and the app tells you how. Use the **publishable** one,
which starts with `t3k_pub_`. Never paste a secret one here.

## Your own captures and IRs

![The list of IRs and captures on the pedal](docs/images/irs.png)

**Unit > IRs and NAM Captures…** shows everything your pedal has stored, and tells amp captures (**NAM**) from speaker cabinet
sounds (**IR**). Choose what you see at the top: **NAM**, **IR** or **All**. It also shows which presets use each one.

- **Add:** drag your files to the list, or click **Add Files…**. Captures are `.nam` files, and IRs are `.wav` or `.aif` files.
- **Get from TONE3000…** opens the window above, to save more captures.
- **Rename**, **Export** to your Mac, or **Delete**.

> **Captures only work in places 1 to 21.** That's as far as the pedal's NAM A2 Lite goes. IRs can go in any place, 1 to 128:
> keep them from 22 on, and you'll have more room for captures. The app does that by itself, unless you drop a file on a place.

Captures also have to be of the **A2 Lite** kind, the one the pedal can play.

## Command Center

![The Command Center tab](docs/images/commands.png)

For players who control more than the pedal: change snapshots with the footswitches, send MIDI to other gear, or do something
by itself when a preset loads. **Examples** has common setups ready to use, such as one snapshot on each switch.

A switch with a command can't do anything else in that preset.

## Input and output levels

<img src="docs/images/settings.png" width="400" alt="The levels of the inputs and outputs">

**Unit > Global Settings…** sets the input, the output and the two loops to instrument or line level. This is for the whole
pedal, not for one preset. **Turn your amp down first:** the change can be loud.

## Backups, and undoing mistakes

- **Back Up…** saves all your presets in one file. Do it before a session of changes. To bring one back, with the pedal
  connected: choose **Unit > Open Backup…**, click the preset, click **Read Unit**, and press **⌘S** to choose where it goes.
- **Every time something on your pedal is replaced or deleted, the app keeps a copy first.** Find them with
  **Unit > Show Replaced Presets**.
- After saving, the app reads the preset back from the pedal to check that it arrived well.
- Don't unplug the pedal while the app says it's sending or reading.

**Coming from HX Edit?** The app opens its `.hlx` preset files, and **File > Export for HX Edit…** makes one to share.

## Shortcuts

| Keys | What they do |
|---|---|
| ⌘S | Save the preset on the pedal |
| ⌘N | New preset |
| ⌘Z | Undo |
| ⌘1 to ⌘4 | Pick a snapshot |
| ⌘B | Turn the effect on or off |
| ⌘↩ | Apply, when what you see isn't what the pedal plays |
| ⌘U | Send the preset to any place on the pedal |
| ⇧⌘K | Footswitches |
| ⌘K | Command Center |
| ⌘I | IRs and NAM captures |
| ⌘T | TONE3000 |
| ⌘G | Input and output levels |

## Questions

**The app doesn't see my pedal.** Quit HX Edit, check the cable, and make sure the pedal is on. Then click **Read Unit**.

**I moved a knob and can't hear it.** Look at the bar at the top. If it's green, you're live. If it says that the unit
doesn't have your last change, it also says why: too many effects for the pedal, for example. If it says **Not live**, the pedal plays another
preset: **Back to** takes it to the one you were on, with your changes, and **Discard and Open** opens the one it plays. After you open a
file, **Apply** stores it in the place the pedal is on. The lightning bolt at the top right turns live editing on and off: it's green when
the pedal plays what you see, orange when something is missing, and crossed out when it's off.

**Can I use it without the pedal?** Yes. Open a backup or a file, edit it, and send it to the pedal later.

**Can I use it with Line 6's own firmware?** The app has that option, and then it only shows Line 6's effects: no amps and no NAM. But
it hasn't been tried on a real pedal like that. It's made to go with hx-effects-nam-lite.

**Does it change my pedal's firmware?** No, never. That's done from hx-effects-nam-lite's page.

**Is everything tested?** Not yet. The app is used with a real HX Effects, but some things haven't been tried on one: clearing a place or
starting a preset in it, and renaming, deleting or adding IRs, have only been tested on a simulated one. Files exported for HX
Edit haven't been opened there yet, and the app hasn't been run on a Mac with an Intel chip. Keep a backup.

**I'm a programmer.** Welcome: everything is in the [technical notes](docs/TECHNICAL.md).

## License and credits

This app exists thanks to [hx-effects-nam-lite](https://github.com/scottlynn73/hx-effects-nam-lite), © 2026 scottlynn73. The way it
understands presets, talks to the pedal and converts captures is that project's work, rewritten for the Mac, and its list of
effects is made from that project's. It's based in turn on [hx-stomp-nam-lite](https://github.com/nocaseguy/hx-stomp-nam-lite),
© 2026 Derek Bui.

It's free software, under the GPL-3.0-or-later ([LICENSE](LICENSE)).

No Line 6 firmware or code is here. Line 6, Helix, HX Effects and HX Edit are trademarks of Yamaha Guitar Group, Inc. This
project isn't affiliated with Line 6, Yamaha Guitar Group or TONE3000. The names of other pedals and amps belong to their owners,
and only say what each effect is inspired by.
