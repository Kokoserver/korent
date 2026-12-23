import re
import subprocess
import sys
from datetime import UTC, datetime
from pathlib import Path


manifest = Path("build.zig.zon")
quickstart = Path("docs/quickstart.md")
changelog = Path("CHANGELOG.md")
version_field = r'(\.version = ")(\d+\.\d+\.\d+)(")'

previous_tag = sys.argv[1]
major, minor, patch = map(int, previous_tag.removeprefix("v").split("."))
previous_version = f"{major}.{minor}.{patch}"
next_version = f"{major}.{minor}.{patch + 1}"
next_tag = f"v{next_version}"

manifest_text = manifest.read_text(encoding="utf-8")
current = re.search(version_field, manifest_text)
if current is None or current[2] not in (previous_version, next_version):
    sys.exit(f"Expected manifest version {previous_version} or {next_version}.")

quickstart_text = quickstart.read_text(encoding="utf-8")
pin = r"v\d+\.\d+\.\d+(?= for Zig|\x22)"
updated_quickstart, pins = re.subn(pin, next_tag, quickstart_text)
if pins != 2:
    sys.exit("Expected two version pins in docs/quickstart.md.")

subjects = subprocess.check_output(
    ["git", "log", "--format=%s", f"{previous_tag}..HEAD", "--", "src", "build.zig", "build.zig.zon"],
    encoding="utf-8",
).splitlines()
subjects = [subject for subject in subjects if not subject.startswith("chore(release):")]
if not subjects:
    sys.exit("No releasable commits found.")

changelog_text = changelog.read_text(encoding="utf-8")
header = "# Changelog\n\n"
if not changelog_text.startswith(header):
    sys.exit("Expected a Changelog heading.")

date = datetime.now(UTC).date().isoformat()
unreleased = re.match(r"## Unreleased\n\n(.*?)(?=^## |\Z)", changelog_text.removeprefix(header), re.M | re.S)
notes = unreleased[1].strip() if unreleased else ""
if unreleased:
    changelog_text = header + changelog_text[len(header) + unreleased.end():]
if not notes:
    notes = "\n".join(f"- {subject}" for subject in subjects)
entry = f"## {next_tag} - {date}\n\n{notes}\n\n"
previous_entry = re.compile(rf"^## {re.escape(next_tag)} - [^\n]+\n\n.*?(?=^## |\Z)", re.M | re.S)
if previous_entry.search(changelog_text):
    updated_changelog = previous_entry.sub(lambda _: entry, changelog_text, count=1)
else:
    updated_changelog = header + entry + changelog_text.removeprefix(header)

manifest.write_text(re.sub(version_field, lambda match: f'{match[1]}{next_version}{match[3]}', manifest_text, count=1), encoding="utf-8")
quickstart.write_text(updated_quickstart, encoding="utf-8")
changelog.write_text(updated_changelog, encoding="utf-8")
print(next_tag)
