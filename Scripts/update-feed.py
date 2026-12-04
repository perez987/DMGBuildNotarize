# Called by publish.sh: points the Sparkle feed's single <item> at the new DMG, adds a
# "What's New in <app> <version>" list on top of the feed's description, and adds an entry
# at the top of the changelog. All values come from environment variables set by publish.sh:
#   APPCAST CHANGELOG APPNAME VERSION BUILD MINIMUM SIGNATURE PUBDATE LOGDATE URL CHANGES TITLE
# Running it twice for the same version doesn't list the changes twice.
import os, re, sys

e = os.environ
path = e["APPCAST"]
feed = os.path.basename(path)
with open(path, encoding="utf-8") as f:
    xml = f.read()

start = xml.find("<item>")
end = xml.find("</item>", start)
if start < 0 or end < 0:
    sys.exit(f"{feed}: no <item> found")
item = xml[start:end]

def replace(pattern, new):
    global item
    item, n = re.subn(pattern, lambda m: new, item, count=1, flags=re.S)
    if n != 1:
        sys.exit(f"{feed}: {pattern!r} not found in <item>")

name, v = e["APPNAME"], e["VERSION"]
sig = re.search(r'sparkle:edSignature="([^"]+)"', e["SIGNATURE"])
length = re.search(r'length="(\d+)"', e["SIGNATURE"])
if not sig or not length:
    sys.exit("sign_update output not understood: " + e["SIGNATURE"])

replace(r"<title>.*?</title>", f"<title>Version {v}</title>")
replace(r"<pubDate>.*?</pubDate>", f"<pubDate>{e['PUBDATE']}</pubDate>")
replace(r"<sparkle:version>.*?</sparkle:version>", f"<sparkle:version>{e['BUILD']}</sparkle:version>")
replace(r"<sparkle:shortVersionString>.*?</sparkle:shortVersionString>",
        f"<sparkle:shortVersionString>{v}</sparkle:shortVersionString>")
replace(r"<sparkle:minimumSystemVersion>.*?</sparkle:minimumSystemVersion>",
        f"<sparkle:minimumSystemVersion>{e['MINIMUM']}</sparkle:minimumSystemVersion>")
replace(r"<enclosure\b.*?/>",
        "<enclosure\n"
        f"                url=\"{e['URL']}\"\n"
        f"                length=\"{length.group(1)}\"\n"
        f"                sparkle:edSignature=\"{sig.group(1)}\"\n"
        "                type=\"application/octet-stream\"\n"
        "            />")

changes = [c.strip() for c in e.get("CHANGES", "").split("\n") if c.strip()]
heading = f"<h3>What's New in {name} {v}</h3>"
if heading in item:
    # An earlier run already listed this version's changes: don't list them twice.
    print(f"    {feed} already has \"What's New in {name} {v}\"; its list is kept as it is.")
else:
    block = (f"\n\t\t\t\t{heading}\n\t\t\t\t<ul>\n"
             + "".join(f"\t\t\t\t\t<li>{c}</li>\n" for c in changes)
             + "\t\t\t\t</ul>")
    # Add on top of an existing CDATA history, or turn an empty/plain <description> into one.
    item, n = re.subn(r"(<description[^>]*><!\[CDATA\[)", lambda m: m.group(1) + block, item, count=1)
    if n != 1:
        item, n = re.subn(r"<description\b[^>]*?(?:/>|>.*?</description>)",
                          lambda m: f'<description xml:lang="en"><![CDATA[{block}\n\t\t\t]]></description>',
                          item, count=1, flags=re.S)
    if n != 1:
        sys.exit(f"{feed}: no <description> found in <item>")

with open(path, "w", encoding="utf-8") as f:
    f.write(xml[:start] + item + xml[end:])

# Releases-changelog.md: newest entry first, right under the "# …" heading.
log_path = e.get("CHANGELOG", "")
if not log_path:
    sys.exit(0)
with open(log_path, encoding="utf-8") as f:
    log = f.read()
if re.search(rf"^## {re.escape(v)}\b", log, flags=re.M):
    print(f"    {os.path.basename(log_path)} already has an entry for {v}; left as it is.")
else:
    entry = f"## {v} - {e['LOGDATE']}\n\n"
    if e.get("TITLE", "").strip():
        entry += f"**{e['TITLE'].strip()}**\n\n"
    entry += "".join(f"- {c}\n" for c in changes) + "\n"
    m = re.search(r"^## ", log, flags=re.M)
    if m:
        log = log[:m.start()] + entry + log[m.start():]
    else:
        log = log.rstrip("\n") + "\n\n" + entry
    with open(log_path, "w", encoding="utf-8") as f:
        f.write(log)
