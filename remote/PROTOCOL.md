# Prompter remote protocol (v1)

The Mac runs `remote/server.mjs`. It has two listeners:

| Listener | Address | Who uses it |
|---|---|---|
| Control page and API | `http://127.0.0.1:4848` (this Mac only) | the browser on the Mac |
| iPad link | TCP `4849` on every interface, advertised over Bonjour as `_prompter._tcp` | Prompter on the iPad |

Ports change with `PROMPTER_REMOTE_PORT` and `PROMPTER_REMOTE_LAN_PORT`.

## iPad link

TCP. Each message is one JSON object on one line, ended by `\n`. A line over 8 MiB closes
the connection. Every message has a type in `t`. Unknown types and malformed messages are ignored.

The Bonjour TXT record carries `id=<server id>` and `v=1`. An iPad that has never paired connects
to the first Prompter remote it finds (trust on first use). Once paired, it connects only to
remotes whose `id` it has paired with and leaves every other one alone.

### Pairing and proof

1. Mac: `{"t":"challenge","v":1,"server":"<server id>","name":"<Mac name>","nonce":"<base64>"}`
2. iPad: `{"t":"hello","v":1,"device":"<device id>","name":"iPad","nonce":"<base64>","proof":"<base64>"}`
   `proof` is present only when the iPad holds a token for this server id.
3. The Mac checks the proof.
   - Good: `{"t":"welcome","proof":"<base64>"}`. The iPad checks it before it trusts the Mac.
   - Missing or wrong: `{"t":"pending"}`, and the control page asks the user to allow the iPad.
     On Allow: `{"t":"paired","token":"<base64, 32 random bytes>"}`. The iPad keeps the token
     in its Keychain. On Ignore the connection closes.

A proof is `base64(HMAC-SHA256(token, message))`, with the message as UTF-8:

- iPad proof: `prompter-remote/1|client|<challenge nonce>|<device id>`
- Mac proof: `prompter-remote/1|server|<hello nonce>|<server id>`

Before the iPad is allowed, the Mac sends it nothing but `challenge`, `pending` and `ping`, and
ignores everything it says. The iPad sends its script only after a good `welcome` or `paired`.

An iPad that sent a proof accepts only `welcome`. A `pending` or `paired` in answer to a proof
means the remote does not know this iPad's token (its data was reset, or it only copies the
paired Mac's id), so the iPad closes the connection, says so, and does not ask that remote again
until Forget or a relaunch. Accepting a new token there would let any remote that copies the id take the script.
To pair again, the user uses **Forget the paired Mac** in the iPad's settings, which deletes the
iPad's tokens; the next remote it finds asks for Allow.

### Mac to iPad (after pairing)

| Message | Effect on the iPad |
|---|---|
| `{"t":"load","text":"...","at":<ms>}` | replace the script, stop, back to the top |
| `{"t":"play"}`, `{"t":"pause"}` | start or stop (a repeat does nothing) |
| `{"t":"lines","by":-1}` | move whole lines back (negative) or forward |
| `{"t":"top"}` | back to the top |
| `{"t":"seek","at":<offset>}` | put the line holding that character on the reading line (between words, the word before it on the same line; a line break in between means the next word) |
| `{"t":"set","speed":45,"mode":"speech","fontSize":60,"align":"center","flipH":true,"flipV":false}` | any subset of these settings |
| `{"t":"set","box":{"left":0.1,"top":0.05,"right":0.9,"bottom":0.6,"line":0.4}}` | glass mode's text box (see below); `"box":null` puts back the standard layout |
| `{"t":"ping"}` | the iPad answers `{"t":"pong"}` (also before pairing) |

Offsets count UTF-16 code units, as JavaScript strings and NSString both do.

### iPad to Mac (after pairing)

| Message | When |
|---|---|
| `{"t":"status","running":true,"listening":false,"mode":"fixed","speed":45,"fontSize":60,"align":"center","flipH":true,"flipV":false,"glass":true,"words":312}` | after pairing and whenever any field changes |
| `{"t":"script","text":"...","at":<ms>}` | after pairing and whenever the iPad's script changes |
| `{"t":"pos","line":[start,end],"spoken":n}` | when it changes, at most ten times a second |

`line` is the visual line on the iPad's reading line (end exclusive). `spoken` is how many
characters are faded as already spoken (zero at fixed speed).

A status also carries `"screen":{"w":1366,"h":1024}` (points, turned as the iPad is now) and
`"lineHeight":82` (points, one line of script at the current size). From an iPad it adds
`"box":{...}` as laid out and `"boxCustom":false` while that box is the standard layout; the
iPhone has no glass mode and sends no box. An iPad app from before the text box sends none of
these, and the control page sees them as null.

### Text box (glass mode)

The box is where the script sits on the glass, set from the canvas on the control page. Its
edges are fractions of the screen as seen in the glass, origin top left, so a flip carries the
box with it and a turned iPad stretches it. `line` is the top of the line being read, as a share
of the box's height down from its top edge. The standard layout is the full height, the text 48
points in from each side and the reading line a third of the way down.

The remote refuses a box that leaves the screen, has its edges out of order, or is narrower than
a fifth of the screen. The iPad keeps the box in its settings, grows one shorter than two lines
of script downward (a larger font later grows it the same way), and holds the reading line high
enough that the line being read fits inside. While the box changes, the line being read stays on
the reading line.

### Which script wins

`at` is when that copy of the script last changed, in milliseconds since 1970. On the first
`script` after a connection, the newer copy wins: if the Mac's is newer it sends `load`, else
it takes the iPad's. Later during the same connection the Mac always follows the iPad, which
shows exactly what is on the glass.

### Keeping the link alive

The Mac pings every 2 seconds. Either side drops a connection that has been silent for 6
seconds; the iPad reconnects on its own. A newly paired connection from the same or another
iPad replaces the old one.

## Control page API (127.0.0.1 only)

Every request must carry `Host: 127.0.0.1:<port>` or `localhost:<port>`. A request with an
`Origin` from anywhere else is refused, and POST bodies must be `application/json`.

| Request | Body | Answer |
|---|---|---|
| `GET /api/events` | | Server-sent events: `state`, `script`, `pos` |
| `POST /api/command` | any Mac-to-iPad message above except `ping` | `{ok:true}`; 409 when no iPad is connected (a `load` is kept and sent when it connects) |
| `POST /api/allow` | `{"device":"<id>"}` | pairs a waiting iPad |
| `POST /api/ignore` | `{"device":"<id>"}` | turns it away until the remote restarts |
| `GET /api/health` | | `{"app":"prompter-remote","version":1}` |

`state` is `{server, device, pending, status}`; `script` is `{text, at}` or null; `pos` is the
iPad's last position or null.

Saved state (server id, paired iPads and their tokens, the last script) lives in
`~/Library/Application Support/Prompter Remote/remote.json`, readable only by you.
