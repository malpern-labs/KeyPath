# Offline Help with web updates

Keep one authoring source: `guides/*.md`, `migration/*.md`, and
`assets/css/help-theme.css`. The app's Installation topic uses the current
`installation-wizard` guide, not the older getting-started article. An internal
cross-link can open any bundled guide, even one not listed in the landing cards.
External websites still open in the browser and require connectivity.
List a guide in `HelpTopic.allTopics` for a sidebar entry and a landing card.
Search matches article titles, group names and words in guide filenames.
For example, “Sequences” finds the Leader tree and “HUD” finds its hint guide.

## Build and publish

`Scripts/build-offline-help.py --output DIR` uses **pandoc** (build tool only,
`brew install pandoc`) to turn the same web Markdown into self-contained HTML.
It resolves Jekyll links, includes locally referenced illustrations/screenshots,
and fails on missing images, internal links or native Help topics. No runtime
Python, pandoc, Markdown renderer, CDN or JavaScript dependency is added.

The signed app build and quick-deploy generate `Contents/Resources/OfflineHelp`.
Both use the full CFBundleShortVersionString from the app plist, including
any prerelease suffix. Without pandoc, quick-deploy requires an installed
baseline for that exact version before it can proceed.
`Scripts/lint-help-content.sh` validates generation without installing the app.

`Scripts/publish-guides.sh` publishes the website and starts the rebuild of
`malpern.github.io/KeyPath`, which otherwise waits for a schedule in
`malpern/malpern.github.io`. It leaves the downloadable snapshot alone, because
released apps read the feed for their exact version. `--offline-feed` generates
that snapshot too, and the release build in `build-and-sign.sh` passes it. The
`--publish-root DIR` generator option stages immutable revisions as
`DIR/<version>/<revision>/...` plus `DIR/<version>/manifest.json`.
Publish the entire revision before its manifest; one normal GitHub Pages commit
keeps them together. Never rewrite an existing revision. Stage from the intended release
checkout after the version bump. For example, 1.5.2 and 1.5.2-beta.1 have
separate directories. Leave all prior revisions untouched. The production root is
`https://malpern.github.io/KeyPath/offline-help/`.

## Runtime behavior

Help opens its local HTML immediately. When an article opens, a background actor checks
for updates (daily after a successful check, with a five-minute retry window after
a failure, within the current process). Downloads never block reading or replace
the page currently being read. A complete compatible revision appears on the next
article navigation/open. Unchanged bundled/downloaded files are reused.

Cache and feed use the exact same version as the signed baseline. Sharing
a major.minor feed let a different patch replace bundled guidance because
revision hashes identify content without ordering it. The app never consults
a shared minor feed or imports earlier caches.

A downloaded generation must contain every bundled article. Check this on
restart as well as during refresh. A development build can add a guide before
the version changes. For example, a cache without the HUD article also has
older Leader instructions. Use the whole bundled set in that case and leave
the cache available to the earlier build. Revision hashes cannot order updates
with identical article sets.

Updates live under `~/Library/Application Support/KeyPath/Help/<version>`;
existing session uninstall cleanup already includes that parent directory.
A manifest names files and SHA-256 hashes. Validate schema, version, paths,
coverage and size, then download into a fresh generation. Commit only by atomically
replacing a small current-generation pointer. Failed/interrupted updates preserve
the previous generation. Invalid cache falls back to the signed bundled baseline.
Old generations are pruned on first use after an app restart, before any page can
be reading them; directory identity is compared by name, not trailing-slash URL
representation. Tests cover the persistence regression this avoided.

This is data-only Help: WebKit loads files with read access limited to the selected
snapshot. Page JavaScript is disabled; generated Content Security Policy permits
local styles/images and prevents network subresources. A guide never needs a new
macOS permission or a privileged service.

## Verification

- Run `TEST_FILTER=OfflineHelpStore build-slot -- Scripts/run-tests-safe.sh` for fresh offline
  use, compatible update persistence, interrupted/hash-mismatched updates,
  incompatible/unsafe manifests, corrupt cache and internal topic routing.
- Run `build-slot -- Scripts/test-offline-help.sh OUTPUT`, then open its `OfflineHelpQA.app`.
  This standalone Help-only fixture never starts the KeyPath runtime. Updates use
  an injected offline transport. Its automatic WebKit sweep uses a new
  nonpersistent data store, explicitly blocks all HTTP(S), and checks every guide's
  text, local CSS and every image's decoded width. Read `OUTPUT/offline-report.json`;
  require `passed:true` and the full article count. Navigation buttons and actual
  article cross-links exercise the production Help view offline.
- Inspect current setup/privacy pages and a cross-link in the fixture. A clean VM
  or network/permission changes on the host are unnecessary for this content test.
- Verify the final app contains the same manifest/revision as the tested snapshot.
