#!/usr/bin/env python3
"""Adds one release to a Sparkle appcast (creating it if needed) and prints the result to --output.

Usage: make-appcast.py --output appcast.xml [--previous old.xml] --tag v2.0.0 --build 42 \
         --url https://…/DBGram-2.0.0.zip --notes-url https://…/releases/tag/v2.0.0 \
         --signature BASE64 --length 12345 [--date "Tue, 01 Jan 2030 00:00:00 +0000"] [--keep 30]

Pre-release tags (v0.*, or with a "-" suffix: same rule as build.yml) get <sparkle:channel>beta</sparkle:channel>,
so only users who opted in to pre-releases see them. An item with the same build number is replaced.
Standard library only.
"""
import argparse
import email.utils
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC = "http://purl.org/dc/elements/1.1/"
ET.register_namespace("sparkle", SPARKLE)
ET.register_namespace("dc", DC)


def q(name):
    return "{%s}%s" % (SPARKLE, name)


def is_prerelease(version):
    return version.startswith("0.") or "-" in version


def build_item(a):
    version = a.tag[1:] if a.tag.startswith("v") else a.tag
    item = ET.Element("item")
    ET.SubElement(item, "title").text = "DBGram " + version
    ET.SubElement(item, "pubDate").text = a.date or email.utils.formatdate(usegmt=False)
    ET.SubElement(item, q("version")).text = str(a.build)
    ET.SubElement(item, q("shortVersionString")).text = version
    ET.SubElement(item, q("minimumSystemVersion")).text = a.min_system
    if is_prerelease(version):
        ET.SubElement(item, q("channel")).text = "beta"
    ET.SubElement(item, q("releaseNotesLink")).text = a.notes_url
    ET.SubElement(item, "enclosure", {
        "url": a.url,
        "length": str(a.length),
        "type": "application/octet-stream",
        q("edSignature"): a.signature,
    })
    return item


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--output", required=True)
    p.add_argument("--previous")
    p.add_argument("--tag", required=True)
    p.add_argument("--build", required=True, type=int)
    p.add_argument("--url", required=True)
    p.add_argument("--notes-url", required=True)
    p.add_argument("--signature", required=True)
    p.add_argument("--length", required=True, type=int)
    p.add_argument("--date")
    p.add_argument("--min-system", default="14.0")
    p.add_argument("--keep", type=int, default=30, help="newest items to keep")
    a = p.parse_args()

    channel = None
    if a.previous:
        try:
            tree = ET.parse(a.previous)
            channel = tree.getroot().find("channel")
        except (OSError, ET.ParseError) as e:
            print("warning: ignoring unreadable previous appcast: %s" % e, file=sys.stderr)
    if channel is None:
        root = ET.Element("rss", {"version": "2.0"})
        channel = ET.SubElement(root, "channel")
        ET.SubElement(channel, "title").text = "DBGram"
        ET.SubElement(channel, "link").text = "https://github.com/n1klion/dbgram"
        ET.SubElement(channel, "description").text = "DBGram updates"
        ET.SubElement(channel, "language").text = "en"
    else:
        root = tree.getroot()

    new = build_item(a)
    items = [i for i in channel.findall("item") if i.findtext(q("version")) != str(a.build)]
    for i in channel.findall("item"):
        channel.remove(i)
    items.append(new)
    items.sort(key=lambda i: int(i.findtext(q("version")) or 0), reverse=True)
    for i in items[: a.keep]:
        channel.append(i)

    ET.indent(root, space="  ")
    ET.ElementTree(root).write(a.output, encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    main()
