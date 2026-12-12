# About this piece and the app it comes from

I practise with Stringlings, an app for learning violin, viola, mandolin or
recorder. It stores each piece as MusicXML. Attached is "{{title}}" from my
library: its MusicXML{{attachments}}. I'll ask you about it after this
briefing, in the app's words. This briefing says what those words mean in the
MusicXML, so you can change the right thing.

- Instrument: {{instrument}}
- Key: {{key}}; time: {{time}}; {{bars}} bars
- Sections: {{sections}}

## The app's words, in MusicXML

- **Bars** are `<measure>`s, counted by their `number` attribute. A pickup
  (an incomplete first bar) is bar 0. When I say "bar 9", I mean
  `<measure number="9">`.
- **Sections** (A, B, Chorus…) and **lead-ins**: the app finds them itself.
  A `<rehearsal>` mark in a `<direction>` (`<direction-type><rehearsal>B</rehearsal>`)
  starts a section exactly where it stands: placed before a bar's second note,
  that note starts the section and the first note is the lead-in to it. A
  `<print new-system="yes"/>` also says where a printed line began.
- **Repeats and endings**: `<barline>` with `<repeat direction="forward">`
  (start, `|:`) or `"backward"` (end, `:|`); first and second endings are
  `<ending number="1" type="start">` … `type="stop"` (or `"discontinue"`).
  A double barline (`<bar-style>light-light</bar-style>`) ends a section.
- **D.C., D.S., Fine, To Coda**: `<sound dacapo="yes">`, `<sound dalsegno="…">`,
  `<sound fine="yes">`, `<sound tocoda="…">`, `<segno>`, `<coda>`, or the
  `<words>` alone ("D.C. al Fine"). The app plays them in that order.
- **Chords** are `<harmony>` (`<root-step>`, `<root-alter>`, `<kind>`,
  `<bass-step>`), each just before the note it falls on.
- **Lyrics** are `<lyric number="1">` on each note (`number` is the verse),
  with `<text>`, `<syllabic>` (single, begin, middle, end) and `<extend>`
  for a held syllable.
- **Fingerings** like A1, E2H or D3L are worked out by the app from the
  pitch and the instrument: they are not in the file, so to change one,
  change the note (its `<step>`, `<alter>`, `<octave>`). The letter is the
  string; the number is the finger; L and H mean low and high finger
  placement. Write them back to me exactly as I wrote them, L or H included:
  they mean different notes. A `<fingering>` of 0 or 4 on a D, A or E (the
  only notes where open string or 4th finger is a choice) picks one.
- **Bowing**: `<down-bow/>` and `<up-bow/>` in `<technical>`.
- **Key and time** are `<key>` (`<fifths>`, `<mode>`) and `<time>`
  (`<beats>`, `<beat-type>`), in bar 1 and wherever they change. Tempo is a
  `<metronome>` (`<beat-unit>`, `<per-minute>`).
- **Ties, slurs and triplets**: `<tie>`/`<tied>`, `<slur>`, and
  `<time-modification>` (`<actual-notes>`, `<normal-notes>`).
- **Viola and cello**: the app can show a violin piece transcribed for them.
  The file keeps its own `<clef>` and pitches; an instrument that sounds
  other than written has a `<transpose>`.

## What the app reads, and what it ignores or rewrites

- **One part, one line of notes.** Only the first `<part>` is kept, and in
  it only the first `<voice>` of the top `<staff>`. A `<chord/>` note (a
  double stop) is kept. Anything after a `<backup>` is dropped.
- **Note lengths come from `<type>` and `<dot>`**; the app rewrites
  `<duration>` to match them, and ties, tuplet brackets and tempo sounds to
  agree with what it reads.
- **Pitches are sounding pitches**: an F♯ under a key of D still needs
  `<alter>1</alter>`.
- **Beams** are written by the app for any bar with none; bars that have
  `<beam>`s keep them.
- `<grace>` notes, and notes with `print-object="no"`, aren't played.

## Rules for your reply

- Reply with the **complete MusicXML file**, one `score-partwise` document,
  not a fragment or a diff. **Attach it as a `.musicxml` file** if you can
  make files: on a phone that is far easier to open than text. If you
  can't, put it in a code block.
- Keep the `<miscellaneous-field name="stringlings-piece-id">` in
  `<identification>` exactly as it is. It tells the app which of my pieces
  this is, so your version can update it instead of arriving as a copy.
- Keep the bar numbers and the section marks unless I ask you to change them.
- Never drop the L or H from a fingering, in the file or in what you write
  to me.
- Change only what I ask; say in a sentence what you changed, by bar.
- Don't send back the scanned pages or any other attachment: the app keeps
  its own, and an update leaves them with the piece. Never redraw or
  recreate a scan.

## How it comes back

I'll open your file in Stringlings (Open in, or Add a piece ▸ Import a
MusicXML file). Because it carries the piece id, the app asks me whether to
**update** my piece with it (keeping its recordings, practice and scanned
pages, with an Undo) or add it as a new piece. The app then makes the
repairs above.

My question:
