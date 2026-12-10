# Align a recording to a score

I practise with Stringlings, an app for learning violin, viola, mandolin or
recorder. It highlights the score as a recording plays, and for that it needs
to know when each bar starts in the recording. Its own matching hasn't
managed this one, so I'm asking you. Attached:

- {{file}}.musicxml: the score. Bars are `<measure>`s, counted by their
  `number` attribute; a pickup (an incomplete first bar) is numbered as the
  file numbers it. Only the first part's top line is the tune.
- {{audioFile}}: the recording, sound only. {{trimNote}} It is {{duration}}
  long.
- timeline.csv: every bar in the order the app expects the recording to
  play it, from the score's repeats and what I've said below. Columns:
  play_index, bar, quarter_notes (the bar's length), start_quarter_notes
  (from the start of the piece).
{{appAlignmentNote}}

What I've told the app about the recording:
{{hints}}

Instrument: {{instrument}}. Key: {{key}}. Time: {{time}}. Tempo marked: {{tempo}}.

## What to do

1. Load the audio with code and look at it before trusting anything above:
   where the tune starts, whether there is an introduction, pauses or
   talking, and roughly how fast the beat is.
2. Work out what the recording actually plays: which bars, in what order,
   how many times. It may skip or add repeats, start partway, or play an
   introduction. Where my words and the audio disagree, trust the audio and
   tell me.
3. Find when each bar starts. Suggested: track the tune's pitch (pYIN or
   CREPE) and match it to the score's notes with DTW, or synthesise the
   score and match chroma. If other instruments play, bring the tune forward
   first (harmonic/percussive separation, a band around the instrument's
   range, or a source separator if you have one). If the key differs, find
   the shift first and report it.
4. Check yourself: for at least five bars spread through the piece, compare
   the pitch you hear at your bar start with the first note of that bar in
   the score. Say which you checked and what you found.
5. Don't invent precision. A bar you can't place: spread it evenly between
   bars you can, and mark it `"sure": false`.

If you can't run code to analyse the audio, don't estimate any times.
Instead, from the score and what I've said, work out the order of bars the
recording plays, and send the same file with `order` filled in, `bars` as an
empty list, and in `notes` what you assumed. Ask me one question if the
order is unclear rather than guessing.

## Reply with

A file named `{{file}}.stringlings-align.json`, exactly in this shape, with
times in seconds in the attached recording. Then three to five plain lines for
me: what the recording plays, how sure you are, which bars are guessed.
Keep bar numbers exactly as the score numbers them.

```json
{
  "format": "stringlings-alignment",
  "version": 1,
  "for": "{{forId}}",
  "piece": "{{title}}",
  "audio": { "durationSeconds": {{durationSeconds}} },
  "transposeSemitones": 0,
  "intro": { "description": "piano, 4 bars", "endsAtSeconds": 4.6 },
  "order": [1, 2, 3, 4],
  "bars": [
    { "index": 0, "bar": 1, "startSeconds": 4.6, "sure": true },
    { "index": 1, "bar": 2, "startSeconds": 6.1, "sure": true },
    { "index": 2, "bar": 3, "startSeconds": 7.6, "sure": false },
    { "index": 3, "bar": 4, "startSeconds": 9.1, "sure": true }
  ],
  "endSeconds": 10.7,
  "checked": [
    { "bar": 2, "expected": "D5", "heard": "D5" }
  ],
  "notes": "One line on anything I should know."
}
```

- `for`: copy it exactly; it tells the app which recording this is.
- `order`: one entry per bar as played, by bar number; `index` is a
  position in it, from 0.
- `bars`: one entry per `order` entry, in order, times rising.
- `intro`: null if the tune starts at once.
- `endSeconds`: where the last bar ends.
