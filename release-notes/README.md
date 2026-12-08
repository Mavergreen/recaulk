# Release notes

The generator (`release-notes.sh`, from mavericks-shipyard) writes the notes file for every
release: the title, a "What changed" section, a "Build ingredients" section when a pin moved,
and the footer. That file becomes both the Sparkle appcast `<description>` and the GitHub
Release body -- the same bytes, read twice.

Every change that a release should mention commits its note with the change, in
`release-notes/next/changes/<slug>`: one file per change, slug `[a-z0-9-]+`, a sentence or two
for someone who uses Recaulk. A release's notes are the entries added to `next/` since the
previous tag. A directory named for a version that is not yet a tag is refused. A pins-only release (UPSTREAM_VERSION, components/*/version or
other declared state alone) needs none. The publish refuses a release whose notes are missing.

The `<full-version>.md` files here are the older hand-written prose for releases already
published; new releases don't add them.
