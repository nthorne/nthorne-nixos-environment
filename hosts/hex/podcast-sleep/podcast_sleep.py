#!/usr/bin/env python3
"""Re-publish one podcast feed with ad blocks cut and level matched.

Pipeline: fetch the publisher feed, take new episodes, detect loud ad blocks
(Megaphone stitches music-bed ads that sit ~20 dB above the narration), cut
them, normalise the rest to a fixed loudness target, then write the processed
files and a rewritten RSS feed into a directory a static web server publishes
on the tailnet.

Standard library only; ffmpeg/ffprobe come from PATH.
"""

from __future__ import annotations

import argparse
import html
import json
import re
import shutil
import statistics
import subprocess
import sys
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timezone
from email.utils import format_datetime, parsedate_to_datetime
from pathlib import Path
from xml.etree import ElementTree as ET

USER_AGENT = "AntennaPod/3.8.0"
ITUNES_NS = "http://www.itunes.com/dtds/podcast-1.0.dtd"
CONTENT_NS = "http://purl.org/rss/1.0/modules/content/"

# Ads are mastered far louder than this show's narration (music bed, -8 LUFS
# momentary vs -25 for speech), so a block only counts as an ad when it sits
# well above the median for long enough that a speaker's inflection cannot
# reach it.
AD_MARGIN_DB = 12.0
AD_MIN_SECONDS = 2.0
AD_MERGE_GAP = 1.5
AD_PAD = 0.8

# Bumped whenever the render pipeline changes in a way that makes existing
# renders stale; episodes recorded with a lower version are re-rendered.
RENDER_VERSION = 2


def pub_sort(entry: dict) -> datetime:
    """RFC-2822 strings sort by weekday name, so parse before ordering."""
    return parsedate_to_datetime(entry["pubdate"])


def log(msg: str) -> None:
    print(f"[{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}] {msg}", flush=True)


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw)


# ── feed ingest ────────────────────────────────────────────────────────────


@dataclass
class Episode:
    guid: str
    title: str
    pubdate: datetime
    description: str
    enclosure_url: str
    duration_s: int | None
    image_url: str | None


def http_get(url: str, timeout: int = 1800):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    return urllib.request.urlopen(req, timeout=timeout)


def parse_duration(text: str | None) -> int | None:
    if not text:
        return None
    parts = text.strip().split(":")
    try:
        nums = [int(p) for p in parts]
    except ValueError:
        return None
    while len(nums) < 3:
        nums.insert(0, 0)
    return nums[0] * 3600 + nums[1] * 60 + nums[2]


def load_feed(feed_xml: bytes) -> tuple[ET.Element, list[Episode]]:
    root = ET.fromstring(feed_xml)
    channel = root.find("channel")
    if channel is None:
        raise SystemExit("feed has no <channel>")
    episodes = []
    for item in channel.findall("item"):
        enc = item.find("enclosure")
        if enc is None:
            continue
        guid = (item.findtext("guid") or enc.get("url") or "").strip()
        pub = item.findtext("pubDate")
        if not guid or not pub:
            continue
        try:
            pubdate = parsedate_to_datetime(pub)
        except (TypeError, ValueError):
            continue
        img = item.find(f"{{{ITUNES_NS}}}image")
        episodes.append(
            Episode(
                guid=guid,
                title=(item.findtext("title") or "untitled").strip(),
                pubdate=pubdate,
                description=html.unescape(item.findtext("description") or ""),
                enclosure_url=enc.get("url", ""),
                duration_s=parse_duration(item.findtext(f"{{{ITUNES_NS}}}duration")),
                image_url=img.get("href") if img is not None else None,
            )
        )
    return channel, episodes


# ── audio analysis ─────────────────────────────────────────────────────────

_FRAME_RE = re.compile(r"t:\s*([0-9.]+)\s+TARGET:-?\d+ LUFS\s+M:\s*(-?[0-9.]+|-inf)")
_INTEGRATED_RE = re.compile(r"Integrated loudness:\s*\n\s*I:\s+(-?[0-9.]+)\s+LUFS")
_MAXVOLUME_RE = re.compile(r"max_volume:\s*(-?[0-9.]+|-inf) dB")


@dataclass
class Analysis:
    profile: list[tuple[float, float]]
    integrated_lufs: float
    duration_s: float


def analyse(path: Path) -> Analysis:
    """One decode pass: 100 ms momentary loudness profile plus summary."""
    proc = subprocess.run(
        ["ffmpeg", "-hide_banner", "-nostats", "-loglevel", "verbose",
         "-i", str(path), "-af", "ebur128=framelog=verbose", "-f", "null", "-"],
        capture_output=True, text=True,
    )
    stderr = proc.stderr
    profile = []
    for line in stderr.splitlines():
        m = _FRAME_RE.search(line)
        if m:
            profile.append((float(m.group(1)), -70.0 if m.group(2) == "-inf" else float(m.group(2))))
    integrated = _INTEGRATED_RE.search(stderr)
    if not profile or integrated is None:
        raise RuntimeError(f"could not analyse {path}: {stderr[-800:]}")
    return Analysis(
        profile=profile,
        integrated_lufs=float(integrated.group(1)),
        duration_s=profile[-1][0],
    )


def measure_kept(path: Path, keep: list[tuple[float, float]]) -> tuple[float, float]:
    """Integrated loudness and sample peak of the kept audio only.

    The stitched ad clips at 0 dBFS, so measuring the file as a whole would
    clamp the gain to "do not touch" even though the ad is about to be cut.
    """
    expr = "+".join(f"between(t,{a:.3f},{b:.3f})" for a, b in keep)
    proc = subprocess.run(
        ["ffmpeg", "-hide_banner", "-nostats", "-i", str(path),
         "-af", f"aselect='{expr}',ebur128,volumedetect", "-f", "null", "-"],
        capture_output=True, text=True,
    )
    integrated = _INTEGRATED_RE.search(proc.stderr)
    peak = _MAXVOLUME_RE.search(proc.stderr)
    if integrated is None or peak is None:
        raise RuntimeError(f"could not measure kept audio: {proc.stderr[-800:]}")
    return float(integrated.group(1)), float(peak.group(1))


def detect_ads(profile: list[tuple[float, float]]) -> list[tuple[float, float]]:
    """Loud contiguous blocks that stand far above the programme's own level."""
    media = statistics.median(v for _, v in profile)
    threshold = media + AD_MARGIN_DB
    spans: list[list[float]] = []
    start = None
    for t, v in profile:
        if v > threshold:
            if start is None:
                start = t
        elif start is not None:
            if t - start >= AD_MIN_SECONDS:
                spans.append([start, t])
            start = None
    if start is not None and profile[-1][0] - start >= AD_MIN_SECONDS:
        spans.append([start, profile[-1][0]])

    merged: list[list[float]] = []
    for a, b in spans:
        if merged and a - merged[-1][1] <= AD_MERGE_GAP:
            merged[-1][1] = b
        else:
            merged.append([a, b])
    return [(max(0.0, a - AD_PAD), b + AD_PAD) for a, b in merged]


def keep_segments(cuts: list[tuple[float, float]], total: float) -> list[tuple[float, float]]:
    keep = []
    cursor = 0.0
    for a, b in cuts:
        if a > cursor + 0.05:
            keep.append((cursor, min(a, total)))
        cursor = max(cursor, b)
    if cursor < total - 0.05:
        keep.append((cursor, total))
    return keep


# ── processing ─────────────────────────────────────────────────────────────


@dataclass
class Processed:
    size: int
    duration_s: float
    input_lufs: float
    output_lufs: float
    cuts: list[tuple[float, float]]


def process_episode(src: Path, dst: Path, target_lufs: float, tp: float, bitrate: str) -> Processed:
    an = analyse(src)
    cuts = detect_ads(an.profile)
    keep = keep_segments(cuts, an.duration_s)
    if not keep:
        raise RuntimeError("ad detector removed the whole episode")

    integrated_kept, peak_kept = measure_kept(src, keep)
    gain = min(target_lufs - integrated_kept, 12.0)
    if peak_kept + gain > tp:
        log(f"  limiter engaged: peak {peak_kept:+.1f} dBFS + gain {gain:+.1f} dB > {tp:+.1f}")

    chain = []
    if cuts:
        expr = "+".join(f"between(t,{a:.3f},{b:.3f})" for a, b in keep)
        chain.append(f"aselect='{expr}',asetpts=N/SR/TB")
        chain.append("afade=t=in:st=0:d=0.05")
    chain.append(f"volume={gain:.2f}dB")
    # Isolated clipped samples in the source must not drag the whole episode
    # down; trim only those peaks instead.
    chain.append("alimiter=limit=0.794:level=false")
    run(["ffmpeg", "-hide_banner", "-y", "-i", str(src), "-vn", "-map", "0:a",
         "-af", ",".join(chain), "-c:a", "libmp3lame", "-b:a", bitrate, "-ac", "1",
         "-ar", "44100", "-map_metadata", "-1", str(dst)])

    out = analyse(dst)
    residual = detect_ads(out.profile)
    if residual:
        log(f"  warning: {len(residual)} loud block(s) still present after cut: {residual[:3]}")
    return Processed(
        size=dst.stat().st_size,
        duration_s=out.duration_s,
        input_lufs=an.integrated_lufs,
        output_lufs=out.integrated_lufs,
        cuts=cuts,
    )


# ── feed rebuild ───────────────────────────────────────────────────────────


def build_feed(channel: ET.Element, manifest: list[dict], base_url: str, out: Path, keep: int) -> None:
    ET.register_namespace("itunes", ITUNES_NS)
    root = ET.Element("rss", {"version": "2.0"})
    ch = ET.SubElement(root, "channel")
    for tag in ("title", "link", "description", "language", "copyright"):
        v = channel.findtext(tag)
        if v:
            ET.SubElement(ch, tag).text = v
    author = channel.findtext(f"{{{ITUNES_NS}}}author")
    if author:
        ET.SubElement(ch, f"{{{ITUNES_NS}}}author").text = author
    ET.SubElement(ch, f"{{{ITUNES_NS}}}explicit").text = "false"
    cat = channel.find(f"{{{ITUNES_NS}}}category")
    if cat is not None:
        ch.append(cat)
    img = channel.find(f"{{{ITUNES_NS}}}image")
    if img is not None:
        ch.append(img)
    ET.SubElement(ch, "lastBuildDate").text = format_datetime(datetime.now(timezone.utc))

    for ep in sorted(manifest, key=pub_sort, reverse=True)[:keep]:
        item = ET.SubElement(ch, "item")
        ET.SubElement(item, "title").text = ep["title"]
        ET.SubElement(item, "guid", {"isPermaLink": "false"}).text = ep["guid"]
        ET.SubElement(item, "pubDate").text = ep["pubdate"]
        ET.SubElement(item, "description").text = ep.get("description", "")
        ET.SubElement(item, "enclosure", {
            "url": f"{base_url}/audio/{ep['file']}",
            "length": str(ep["size"]),
            "type": "audio/mpeg",
        })
        ET.SubElement(item, f"{{{ITUNES_NS}}}duration").text = str(int(ep["duration_s"]))
        if ep.get("image_url"):
            ET.SubElement(item, f"{{{ITUNES_NS}}}image", {"href": ep["image_url"]})
    ET.indent(root)
    ET.ElementTree(root).write(out, encoding="utf-8", xml_declaration=True)


# ── main ───────────────────────────────────────────────────────────────────


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--feed", required=True)
    ap.add_argument("--state-dir", required=True)
    ap.add_argument("--base-url", required=True, help="e.g. http://hex.tail75c8d4.ts.net:9130")
    ap.add_argument("--keep", type=int, default=5)
    ap.add_argument("--target-lufs", type=float, default=-19.0)
    ap.add_argument("--tp", type=float, default=-2.0)
    ap.add_argument("--bitrate", default="64k")
    ap.add_argument("--first-run-count", type=int, default=1)
    ap.add_argument("--max-per-run", type=int, default=2)
    args = ap.parse_args()

    state = Path(args.state_dir)
    audio = state / "audio"
    tmp = state / "tmp"
    for d in (audio, tmp):
        d.mkdir(parents=True, exist_ok=True)
    manifest_path = state / "manifest.json"
    manifest: list[dict] = json.loads(manifest_path.read_text()) if manifest_path.exists() else []
    done = {e["guid"]: e for e in manifest}

    with http_get(args.feed, timeout=120) as r:
        channel, episodes = load_feed(r.read())
    episodes.sort(key=lambda e: e.pubdate, reverse=True)
    todo = [
        e for e in episodes
        if e.guid not in done or done[e.guid].get("render_version", 1) < RENDER_VERSION
    ]
    if not manifest:
        todo = todo[: args.first_run_count]
    todo = todo[: args.max_per_run]

    if manifest:
        # A reboot can kill a long batch; never leave the published feed behind
        # what is already rendered.
        manifest.sort(key=pub_sort, reverse=True)
        build_feed(channel, manifest, args.base_url, state / "rss.xml", args.keep)

    if not todo:
        log("no new episodes")
    for ep in todo:
        log(f"processing {ep.title[:70]}")
        src = tmp / "source.mp3"
        with http_get(ep.enclosure_url) as r, open(src, "wb") as f:
            shutil.copyfileobj(r, f, 1 << 20)
        name = re.sub(r"[^A-Za-z0-9]+", "-", ep.guid).strip("-")[:40] + ".mp3"
        dst = audio / name
        try:
            res = process_episode(src, dst, args.target_lufs, args.tp, args.bitrate)
        finally:
            src.unlink(missing_ok=True)
        manifest = [m for m in manifest if m["guid"] != ep.guid] + [{
            "guid": ep.guid,
            "title": ep.title,
            "pubdate": format_datetime(ep.pubdate),
            "description": ep.description,
            "file": name,
            "size": res.size,
            "duration_s": res.duration_s,
            "image_url": ep.image_url,
            "render_version": RENDER_VERSION,
            "input_lufs": res.input_lufs,
            "output_lufs": res.output_lufs,
            "cuts": [[round(a, 1), round(b, 1)] for a, b in res.cuts],
        }]
        manifest.sort(key=pub_sort, reverse=True)
        manifest_path.write_text(json.dumps(manifest, indent=1))
        build_feed(channel, manifest, args.base_url, state / "rss.xml", args.keep)
        log(f"  {res.input_lufs:.1f} -> {res.output_lufs:.1f} LUFS, cut {len(res.cuts)} block(s) "
            f"{[tuple(round(x) for x in c) for c in res.cuts]}, {res.size / 1e6:.1f} MB")

    manifest.sort(key=pub_sort, reverse=True)
    for old in manifest[args.keep:]:
        (audio / old["file"]).unlink(missing_ok=True)
    manifest = manifest[: args.keep]
    manifest_path.write_text(json.dumps(manifest, indent=1))

    build_feed(channel, manifest, args.base_url, state / "rss.xml", args.keep)
    log(f"feed written with {len(manifest)} episode(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
