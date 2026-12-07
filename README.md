# CLX for Pixera

A Pixera Control module that lets Clockworks CLX drive Pixera timelines. It has three modes:

- **Leader**: the Clockworks Viewer's show time goes into Pixera's timecode input, and every timeline set to receive timecode chases it.
- **Timeline per track**: each DJ deck drives the timeline named like its track.
- **Cue per track**: the live deck's track jumps to the cue named like it in one show timeline.

**Status: 0.2.0, not yet run inside Pixera.** It was written against Pixera 26.2: its Control Lua API, the helper libraries it ships, and its own ArtnetTimecodeIn module. 134 tests run outside Pixera with fakes of those APIs (`lua tests/run.lua`). See [Not verified yet](#not-verified-yet).

## Install

1. Download [`dist/CLX.json`](dist/CLX.json).
2. In Pixera's **Control** tab, import it like any other module file. The module is named **CLX**.
3. Set its properties and run **init**. *Auto Init* starts it with the project.

If your Pixera won't import it, use the installer instead:

1. Create an empty module named `CLX` (for example *NewModule* with its actions deleted).
2. Add one action, paste in [`dist/install.lua`](dist/install.lua) and run it. It creates the properties and actions.
3. Delete that action. Without the import, property dropdowns aren't available; type the values instead.

The module opens the CLX port itself (3650 by default) and joins the CLX multicast group 239.0.0.1. It doesn't need a Udp module or any wiring. On start, and whenever it hears a new sender, it sends that sender a join so every deck's title arrives at once.

The senders need to reach the Pixera machine:

- **Clockworks Server or Gateway:** set its CLX target to the Pixera machine's IP, or turn on its Multicast.
- **Clockworks Viewer:** for Leader mode, set its CLX multicast to *Listen* or *Broadcast*. The Viewer only sends its leader packets by multicast, and not when that setting is *Off*.

## Modes

### Leader (Pixera's timecode input)

The Viewer's leader packet carries the live deck's position plus the set list's offsets. That is the same show time the Viewer sends as LTC, MTC and Art-Net timecode. The module converts it to timecode and feeds it to `Pixera.Compound.setTimecodeInput`, exactly as Pixera's own ArtnetTimecodeIn module does. Pixera then chases it in every timeline whose timecode mode is *Receive*. Each timeline gets Pixera's own drift correction, jump fades, offsets and *No-Input Behavior*.

Pixera setup:

1. **Settings → SMPTE Timecode → Device Type: API**.
2. For each timeline that should follow the show, set its timecode **Mode: Receive**, and its offset if needed.
3. On the CLX module, set **Mode: Leader**, **Leader Output: Timecode Input**, and **Timecode FPS** (24, 25, 29.97 DF or 30) to match the timelines.

Playback starts when the show time moves and stops when the live deck stops. It also stops when the time jumps, for example to a new live deck or a needle drop, then starts again from the new time. If leader packets stop arriving for about half a second, Pixera is told the timecode stopped. Pixera accepts one timecode input at a time.

With **Leader Output: Timeline**, the module drives the timeline named in *Leader Timeline* directly instead.

### Timeline per track

Each deck drives the timeline whose name matches its track title. Case and leading or trailing spaces are ignored, so the title "MY TRACK (EXTENDED MIX) " finds a timeline named "My Track (Extended Mix)".

- **Track change:** when a deck loads another track, the previous track's timeline is stopped, or paused if *On Track Change* says so.
- **Same track on two decks:** the deck that loaded it first drives its timeline.
- **Live Deck Only:** only the live deck's timeline runs. The live deck is the one in the Viewer's leader packet, or else the deck that started playing most recently.

### Cue per track

One timeline, *Show Timeline*, has a cue for each track, named like the track. When a deck goes live, the show jumps to that track's cue plus the deck's position and runs from there. A track without a cue holds the show where it is. Pixera still runs the cues' own operations, so a Pause or Jump cue inside a track's section still acts.

### How decks drive timelines

CLX has no play/pause flag, so a deck counts as playing once its position moves forward twice in a row. It counts as stopped after 8 packets (about 130 ms) without moving, or after about half a second of silence.

While a deck plays, its timeline runs on Pixera's own clock at the deck's pitch (*Follow Pitch*). The module only seeks again when the timeline drifts further than *Resync Tolerance s* from the deck. A stopped deck parks its timeline on the deck's exact frame, and scrubbing a stopped deck moves the timeline with it. *Offset Frames* is added to every target time, in every mode.

## Actions and properties

| Action | |
|---|---|
| init / uninit | Start or stop. Changing a property re-runs init |
| status | What the module hears and drives (also in the Control log) |
| join | Ask every sender to resend its decks' titles |
| rescan | Look timelines and cues up again after renaming or adding them |
| receive | Optional input for packets from another module, instead of the built-in socket |

| Property | Default | |
|---|---|---|
| Mode | Timeline per track | `Leader`, `Timeline per track` or `Cue per track` |
| Leader Output | Timecode Input | `Timecode Input` or `Timeline` |
| Timecode FPS | 30 | `24`, `25`, `29.97 DF` or `30` |
| Leader Timeline | CLX Leader | Leader mode with *Leader Output: Timeline* |
| Show Timeline | CLX Show | Cue per track: the timeline with a cue per track |
| Decks | 1,2,3,4 | Decks to follow |
| Live Deck Only | false | Timeline per track: only the live deck runs its timeline |
| Offset Frames | 0 | Added to every target time |
| Resync Tolerance s | 0.1 | Drift allowed before a followed timeline is moved |
| Follow Pitch | true | Set followed timelines' speed to the deck's pitch |
| On Track Change | Stop | `Stop` or `Pause` the previous track's timeline |
| Port | 3650 | CLX port |
| Adapter IP | Any | Network adapter to listen on |
| Multicast | true | Join 239.0.0.1 (needed for the Viewer's leader packets) |
| Verbose Log | false | Log every play, stop, resync and timecode change |

## Not verified yet

Everything here is taken from Pixera 26.2's own files, but none of it has run inside Pixera:

- **Importing `CLX.json`.** Pixera's library modules carry a `license` signature that this file can't have. If the import is refused, use `dist/install.lua`.
- **The socket.** It goes through Pixera's `pixcNetwork` (`configureUdp`, `joinMulticast`, `sendTo`), as the Udp and UdpMulticast modules do. Binary data is received intact, as ArtnetTimecodeIn relies on.
- **Timecode input.** Calls are made as ArtnetTimecodeIn makes them: fresh mode 1, 0 or 2, a token that changes on every start, stop and jump, the fresh-start time passed back as `elapsedTime`, and a resend once a second. Format codes are 1 = 24, 2 = 25, 3 = 29.97 DF, 5 = 30.
- **Timeline calls.** They use the object style of Pixera's own modules: `tl = Pixera.Timelines.getTimelineFromName(name)`, then `tl.setCurrentTime(frames)`, `tl.setTransportMode(1/2/3)`, `tl.getCueFromName(name).getTime()`.

Pixera's Lua is 5.3.

## Development

```sh
lua build.lua        # src/ -> dist/ (CLX.json, install.lua, action bodies, bundle)
lua tests/run.lua    # Lua 5.3 or newer
```

`src/` holds the code:

- `msgpack.lua`
- `clx.lua`: packets
- `engine.lua`: modes, play detection, drift, timecode
- `pixera.lua`: the Pixera API adapter
- `actions/`: action bodies

Pixera can't `require` a module's own files, so `init` embeds the whole bundle. Rebuild after every change and commit `dist/` with it.

## License

Apache-2.0
