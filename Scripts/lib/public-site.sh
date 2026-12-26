#!/bin/bash
# malpern.github.io/KeyPath, the address the app opens, is rebuilt from gh-pages
# by this repository's workflow. Its schedule can lag by hours, so anything that
# pushes gh-pages starts it. The push already succeeded, so a failure only delays it.
KP_SITE_REPO=malpern/malpern.github.io
KP_SITE_WORKFLOW=keypath-docs.yml

kp_rebuild_public_site() {
    if gh workflow run "$KP_SITE_WORKFLOW" -R "$KP_SITE_REPO"; then
        echo "✅ Started the malpern.github.io/KeyPath rebuild (about two minutes)"
    else
        echo "⚠️  Could not start the public site rebuild. Run it by hand:"
        echo "   gh workflow run $KP_SITE_WORKFLOW -R $KP_SITE_REPO"
    fi
}
