#!/usr/bin/env python3
"""Generate or update Sparkle 2 appcast.xml while preserving previous release entries."""

import argparse
import email.utils
import os
import xml.etree.ElementTree as ET
from datetime import datetime, timezone

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"

ET.register_namespace("sparkle", SPARKLE_NS)
ET.register_namespace("dc", DC_NS)


def qname(ns: str, tag: str) -> str:
    return f"{{{ns}}}{tag}"


def load_or_create_appcast(path: str, title: str, link: str) -> tuple[ET.ElementTree, ET.Element]:
    if os.path.exists(path):
        tree = ET.parse(path)
        root = tree.getroot()
        channel = root.find("channel")
        if channel is not None:
            return tree, channel

    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = title
    ET.SubElement(channel, "link").text = link
    ET.SubElement(channel, "description").text = "Margin macOS software updates"
    ET.SubElement(channel, "language").text = "en"
    return ET.ElementTree(rss), channel


def build_item(
    *,
    tag: str,
    short_version: str,
    build_number: str,
    zip_url: str,
    ed_signature: str,
    byte_length: int,
    min_os: str,
    release_notes_url: str,
) -> ET.Element:
    item = ET.Element("item")
    ET.SubElement(item, "title").text = f"Margin {short_version}"
    ET.SubElement(item, "pubDate").text = email.utils.format_datetime(datetime.now(timezone.utc))
    ET.SubElement(item, qname(SPARKLE_NS, "version")).text = build_number
    ET.SubElement(item, qname(SPARKLE_NS, "shortVersionString")).text = short_version
    ET.SubElement(item, qname(SPARKLE_NS, "minimumSystemVersion")).text = min_os
    if release_notes_url:
        ET.SubElement(item, qname(SPARKLE_NS, "releaseNotesLink")).text = release_notes_url
    ET.SubElement(
        item,
        "enclosure",
        {
            "url": zip_url,
            qname(SPARKLE_NS, "edSignature"): ed_signature,
            "length": str(byte_length),
            "type": "application/octet-stream",
        },
    )
    return item


def main() -> None:
    parser = argparse.ArgumentParser(description="Update Sparkle 2 appcast.xml")
    parser.add_argument("--appcast", required=True, help="Path to appcast.xml")
    parser.add_argument("--tag", required=True, help="Release tag (e.g. v0.1.0-beta.4)")
    parser.add_argument("--short-version", required=True, help="CFBundleShortVersionString")
    parser.add_argument("--build-number", required=True, help="Monotonic numeric CFBundleVersion")
    parser.add_argument("--zip-url", required=True, help="HTTPS URL to the Sparkle ZIP asset")
    parser.add_argument("--ed-signature", required=True, help="Sparkle Ed25519 signature")
    parser.add_argument("--length", required=True, type=int, help="ZIP byte length")
    parser.add_argument("--min-os", default="15.0", help="Minimum macOS version")
    parser.add_argument("--release-notes-url", default="", help="GitHub release notes URL")
    parser.add_argument("--max-items", type=int, default=20, help="Max historical items to retain")
    args = parser.parse_args()

    tree, channel = load_or_create_appcast(
        args.appcast,
        title="Margin Updates",
        link="https://github.com/Anass-23/margin/releases",
    )

    # Remove any existing item with the same build number so re-runs are idempotent.
    existing_items = list(channel.findall("item"))
    for item in existing_items:
        ver_el = item.find(qname(SPARKLE_NS, "version"))
        if ver_el is not None and (ver_el.text or "").strip() == args.build_number.strip():
            channel.remove(item)

    new_item = build_item(
        tag=args.tag,
        short_version=args.short_version,
        build_number=args.build_number,
        zip_url=args.zip_url,
        ed_signature=args.ed_signature,
        byte_length=args.length,
        min_os=args.min_os,
        release_notes_url=args.release_notes_url,
    )

    # Insert newest item right before the first existing <item> (or at end of <channel>).
    first_item = channel.find("item")
    if first_item is not None:
        insert_idx = list(channel).index(first_item)
        channel.insert(insert_idx, new_item)
    else:
        channel.append(new_item)

    # Trim oldest items beyond max_items.
    items_after = list(channel.findall("item"))
    for stale in items_after[args.max_items :]:
        channel.remove(stale)

    ET.indent(tree, space="  ")
    os.makedirs(os.path.dirname(os.path.abspath(args.appcast)), exist_ok=True)
    tree.write(args.appcast, encoding="utf-8", xml_declaration=True)
    print(f"Updated {args.appcast} with Margin {args.short_version} (build {args.build_number}).")


if __name__ == "__main__":
    main()
