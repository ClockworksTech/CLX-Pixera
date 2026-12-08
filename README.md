# CLX for Pixera

A Pixera Control module that lets Clockworks CLX drive Pixera timelines, and shows each deck's waveform in a Pixera UI. It has three modes:

- **Leader**: the Clockworks Viewer's show time goes into Pixera's timecode input, and every timeline set to receive timecode chases it.
- **Timeline per track**: each DJ deck drives the timeline named like its track.
- **Cue per track**: the live deck's track jumps to the cue named like it in one show timeline.

In every mode it also serves a [waveform view](#waveform-view): each deck's whole track with a moving playhead, zoomable, for an IFrame element.

**Status: 0.3.0, not yet run inside Pixera.** It was written against Pixera 26.2: its Control Lua API, the helper libraries it ships, and its own ArtnetTimecodeIn and HttpServer modules. 247 tests run outside Pixera with fakes of those APIs (`lua tests/run.lua`), and 21 more check the waveform page's drawing (`node tests/page.js`). See [Not verified yet](#not-verified-yet).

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

## Waveform view

The module answers HTTP itself on the *Web Port* (3651), so nothing else needs installing. Open `http://<pixera machine>:3651/` in a browser, or show it in a Pixera UI:

1. In the UI editor, add an **IFrame** element.
2. Set its URL to `http://<pixera machine IP>:3651/`, with any options below. Use the machine's IP rather than `localhost`: the IFrame loads in whichever browser shows the UI.

Each deck with a track gets a lane: its number, a LIVE badge on the live deck, title and artist, elapsed and remaining time, and the whole track's waveform in the Viewer's colours. The played part is dimmed. The playhead moves smoothly: the page asks the module for positions about ten times a second and runs the playhead on at the deck's pitch in between.

**Zoom:** the mouse wheel or a pinch zooms around the pointer, and **+** / **−** / **Fit** (bottom right, or the + − 0 keys) zoom in steps. Zoomed, each lane follows its playhead, with the whole track in a strip underneath and the visible part boxed. Dragging pans; after four seconds the view follows the playhead again. Double-click fits the whole track.

Options go in the address, e.g. `http://10.0.0.20:3651/?deck=1&zoom=8`:

| Option | Default | |
|---|---|---|
| `deck` | every deck with a track | Decks to show, e.g. `1` or `1,2` |
| `zoom` | 1 | Starting zoom (1 = whole track, up to 256) |
| `anchor` | 0.5 | Where the playhead sits when zoomed (0.25 = a quarter in) |
| `color` | `4fb3ff` | Waveform colour for tracks without a colour table |
| `colors` | 1 | 0: always use `color` |
| `playhead` | `ffffff` | Playhead colour |
| `bg` | `111111` | Background |
| `dim` | 0.45 | How much to darken the played part (0 to 1) |
| `head` | 1 | 0 hides the title rows |
| `controls` | 1 | 0 hides the zoom buttons |
| `poll` | 100 | Milliseconds between position updates |

Waveforms are fetched the way the Viewer and CLX-TD fetch them. When a deck loads a track, the module asks that deck's sender for the waveform, every 5 s and up to five times, until it arrives. *join* asks again for any still missing. The module keeps the last 16 waveforms. *Web Port 0* turns the view off and stops the requests.

## How decks drive timelines

CLX has no play/pause flag, so a deck counts as playing once its position moves forward twice in a row. It counts as stopped after 8 packets (about 130 ms) without moving, or after about half a second of silence.

While a deck plays, its timeline runs on Pixera's own clock at the deck's pitch (*Follow Pitch*). The module only seeks again when the timeline drifts further than *Resync Tolerance s* from the deck. A stopped deck parks its timeline on the deck's exact frame, and scrubbing a stopped deck moves the timeline with it. *Offset Frames* is added to every target time, in every mode.

## Actions and properties

| Action | |
|---|---|
| init / uninit | Start or stop. Changing a property re-runs init |
| status | What the module hears and drives (also in the Control log) |
| join | Ask every sender to resend its decks' titles, and for any waveform still missing |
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
| Web Port | 3651 | The waveform view; 0 turns it off |
| Verbose Log | false | Log every play, stop, resync and timecode change |

## Not verified yet

Everything here is taken from Pixera 26.2's own files, but none of it has run inside Pixera:

- **Importing `CLX.json`.** Pixera's library modules carry a `license` signature that this file can't have. If the import is refused, use `dist/install.lua`.
- **The socket.** It goes through Pixera's `pixcNetwork` (`configureUdp`, `joinMulticast`, `sendTo`), as the Udp and UdpMulticast modules do. Binary data is received intact, as ArtnetTimecodeIn relies on.
- **Timecode input.** Calls are made as ArtnetTimecodeIn makes them: fresh mode 1, 0 or 2, a token that changes on every start, stop and jump, the fresh-start time passed back as `elapsedTime`, and a resend once a second. Format codes are 1 = 24, 2 = 25, 3 = 29.97 DF, 5 = 30.
- **The waveform view's server.** It is set up exactly as Pixera's own HttpServer module sets up its server: `configureTcpServer`, Pixera's HTTP parser, `buildHttpResponse`, `sendOverConnection`. Two things are untested. A waveform answer is a few hundred KB to 1.3 MB of base64 text, and it isn't known how Pixera's HTTP helper handles responses that large. Pixera's UI also has to allow an IFrame from another port of the same machine; ordinary browsers do.
- **Timeline calls.** They use the object style of Pixera's own modules: `tl = Pixera.Timelines.getTimelineFromName(name)`, then `tl.setCurrentTime(frames)`, `tl.setTransportMode(1/2/3)`, `tl.getCueFromName(name).getTime()`.

Pixera's Lua is 5.3.

## Development

```sh
lua build.lua        # src/ -> dist/ (CLX.json, install.lua, action bodies, bundle)
lua tests/run.lua    # Lua 5.3 or newer
node tests/page.js   # the waveform page's drawing logic
```

Set `CLX_RWF_DIR` to a folder of `.rwf` files, such as the Viewer's cache, to run both test suites over real waveforms as well.

`src/` holds the code:

- `msgpack.lua`
- `clx.lua`: packets
- `engine.lua`: modes, play detection, drift, timecode
- `pixera.lua`: the Pixera API adapter
- `waveform.lua`, `md5.lua`: waveform requests, reassembly and checks
- `web.lua`, `page.html`: the waveform view's server routes and page
- `actions/`: action bodies

Pixera can't `require` a module's own files, so `init` embeds the whole bundle. Rebuild after every change and commit `dist/` with it.

## License

Apache-2.0
