# podcast-sleep

Re-publishes a single podcast feed with the dynamically inserted ad blocks cut
out and the remaining audio level matched, so a nightly episode can be listened
to at sleep volume without a music-bed ad shouting 20 dB above the narration.

Subscriber URL: `http://hex.tail75c8d4.ts.net:9130/rss.xml`

## What it does per run

Runs weekly (Sunday 04:15, `Persistent` so a missed week catches up):

1. Fetches the publisher feed (`anchor.fm/s/104e3eb08/podcast/rss`).
2. Takes up to 5 episodes it has not processed yet (first run: only the newest
   one, to avoid backfilling a 580-episode catalogue).
3. Downloads the audio. Megaphone stitches a 20 s music-bed ad onto the file at
   request time; the ad is ~18 dB louder than the narration, which is what the
   detector keys on: a contiguous block more than 12 dB above the episode's own
   median momentary loudness for at least 2 s.
4. Cuts those blocks and re-levels the rest to -19 LUFS integrated (peak
   limited to -2 dBTP).
5. Re-encodes to 64 kbit/s mono MP3 (a 3 h episode is ~86 MB instead of ~190 MB).
6. Rewrites `rss.xml` with enclosure URLs pointing at this host and keeps the
   newest 5 processed episodes, deleting older audio.

A render is one ffmpeg analysis pass (loudness profile + peak), one encode, and
one verification pass; about 10 minutes for a 3 hour episode on hex.

## Files on the host

- `/var/lib/podcast-sleep/rss.xml` — served feed
- `/var/lib/podcast-sleep/audio/*.mp3` — processed episodes
- `/var/lib/podcast-sleep/manifest.json` — episode records (cuts, levels), not served

nginx serves `/rss.xml` and `/audio/` on port 9130, reachable from `tailscale0`
only (see `hosts/hex/podcast-sleep.nix`).

## Manual run

```sh
systemctl start podcast-sleep
journalctl -u podcast-sleep -f
```
