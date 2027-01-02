#!/bin/bash
# The files a release will publish, kept from the moment they are built until
# they go out, for release.sh. Sourced, not run.
#
# 1.8.2 was rebuilt by the command that published it, so the file people
# downloaded had never been through a whole trial. Now `release.sh --prepare`
# builds once and keeps the result here, `Scripts/lab/trial all` tries that very
# zip, and `release.sh --publish` sends out the same bytes or nothing.
#
# Nothing here trusts a place that can change meanwhile. What a build is comes
# from the built app, and publishing works from a private copy it checked.

# Outside the checkout: every build empties dist/.
release_prepared_dir() {
    printf '%s/%s\n' "${KEYPATH_PREPARED_RELEASES:-$HOME/.local/state/keypath-release}" "$1"
}

release_prepared_files() {
    printf '%s\n' "KeyPath-$1.zip" "KeyPath-$1.dmg" Info.plist
}

# release_prepared_field VERSION KEY
release_prepared_field() {
    awk -F'\t' -v k="$2" '$1 == k { print $2 }' "$(release_prepared_dir "$1")/record.tsv"
}

release_prepared_sha() { shasum -a 256 "$1" | awk '{ print $1 }'; }

# release_prepared_source_is COMMIT
# The checkout is exactly COMMIT, apart from the version number being released.
release_prepared_source_is() {
    local changed
    if [ "$(git rev-parse HEAD)" != "$1" ]; then
        echo "❌ The checkout moved away from $1 while this was building." >&2
        return 1
    fi
    # Files git doesn't know are compiled too, when they are among the sources.
    changed=$({ git status --porcelain --untracked-files=no; git status --porcelain --untracked-files=all -- Sources; } |
        grep -v '^ M Sources/KeyPathApp/Info.plist$' | sort -u)
    if [ -n "$changed" ]; then
        echo "❌ The build would contain changes that are not in the commit. Commit or remove them first:" >&2
        printf '%s\n' "$changed" >&2
        return 1
    fi
}

# release_prepared_save VERSION COMMIT BASE ARTIFACTS_DIR BUILT_APP INFO_PLIST
# Replaces an earlier build of the same version, which then can't be published.
release_prepared_save() {
    local version=$1 commit=$2 base=$3 artifacts=$4 app=$5 plist=$6 dir new name info xcode built build
    release_prepared_source_is "$commit" || return 1
    info="$app/Contents/Resources/BuildInfo.plist"
    xcode=$(plutil -extract XcodeBuild raw "$info") || return 1
    built=$(plutil -extract GitCommit raw "$info") || return 1
    build=$(plutil -extract CFBundleVersion raw "$info") || return 1
    if [ -z "$built" ] || [ "${commit#"$built"}" = "$commit" ] || [ "$(plutil -extract CFBundleShortVersionString raw "$info")" != "$version" ]; then
        echo "❌ The app in $app says it is not $version from $commit." >&2
        return 1
    fi
    if [ -z "$xcode" ] || [ "$xcode" = unknown ]; then
        echo "❌ The app does not say which Xcode built it, so nobody could confirm that." >&2
        return 1
    fi
    dir=$(release_prepared_dir "$version")
    new="$dir.new"
    rm -rf "${new:?}"
    mkdir -p "$new" || return 1
    ditto "$artifacts/KeyPath-$version.zip" "$new/KeyPath-$version.zip" &&
        ditto "$artifacts/KeyPath-$version.dmg" "$new/KeyPath-$version.dmg" &&
        ditto "$plist" "$new/Info.plist" || return 1
    printf 'version\t%s\nbuild\t%s\nbase\t%s\nxcode\t%s\ncommit\t%s\n' \
        "$version" "$build" "$base" "$xcode" "$commit" >"$new/record.tsv" || return 1
    while read -r name; do
        printf 'sha256 %s\t%s\n' "$name" "$(release_prepared_sha "$new/$name")" >>"$new/record.tsv" || return 1
    done < <(release_prepared_files "$version")
    rm -rf "${dir:?}"
    mv "$new" "$dir"
}

# release_prepared_take VERSION FOLDER
# Copy a prepared build into FOLDER, a private place. Everything after this must
# use that copy: preparing again replaces the original at any moment.
release_prepared_take() {
    local dir
    dir=$(release_prepared_dir "$1")
    if [ ! -f "$dir/record.tsv" ]; then
        echo "❌ KeyPath $1 is not prepared. Run: ./Scripts/release.sh --prepare $1" >&2
        return 1
    fi
    ditto "$dir" "$2/$1"
}

# release_prepared_tried VERSION [PUBLIC_ZIP_SHA]
# A whole trial passed on this exact zip, upgrading from the public version when
# its checksum is given, and from some other build in any case.
release_prepared_tried() {
    local history=${KEYPATH_TRIAL_HISTORY:-$HOME/.local/state/keypath-trial/history.tsv}
    [ -f "$history" ] || return 1
    awk -F'\t' -v c="$(release_prepared_field "$1" commit)" -v f="$(release_prepared_field "$1" "sha256 KeyPath-$1.zip")" -v p="${2:-}" '
        $2 == "PASSED" && c != "" && f != "" && $3 == "commit " c && $4 == "file " f && $5 ~ /^from [0-9a-f]+$/ {
            from = substr($5, 6)
            if (from != f && (p == "" || from == p)) found = 1
        }
        END { exit !found }' "$history"
}

# release_prepared_check VERSION KEPT_AT [PUBLIC_ZIP_SHA] [RESUMING]
# Everything that must still be true of a prepared build before it goes out.
# KEPT_AT is where a person finds it, for the messages. When RESUMING is true its own
# feed may already be on master.
release_prepared_check() {
    local version=$1 kept=$2 public=${3:-} resuming=${4:-false} dir name commit base fork
    dir=$(release_prepared_dir "$version")
    while read -r name; do
        if [ ! -f "$dir/$name" ] ||
            [ "$(release_prepared_sha "$dir/$name")" != "$(release_prepared_field "$version" "sha256 $name")" ]; then
            echo "❌ $kept/$name is not the file that was prepared. Prepare $version again." >&2
            return 1
        fi
    done < <(release_prepared_files "$version")
    commit=$(release_prepared_field "$version" commit)
    base=$(release_prepared_field "$version" base)
    # The notes, guides and these scripts come from the checkout, so it must be the source that was built.
    if [ "$(git rev-parse HEAD)" != "$commit" ]; then
        echo "❌ This checkout is not the source $version was built from. Run: git checkout --detach $commit" >&2
        return 1
    fi
    git fetch -q origin master "$base" || return 1
    if ! git merge-base --is-ancestor "$commit" "origin/$base"; then
        echo "❌ $version was built from a commit that is not on origin/$base." >&2
        return 1
    fi
    # Later work on master is fine. Another release is not: this one's feed would drop it.
    fork=$(git merge-base "$commit" origin/master) || return 1
    if [ "$resuming" = false ] && ! git diff --quiet "$fork" origin/master -- appcast.xml Sources/KeyPathApp/Info.plist; then
        echo "❌ master's appcast.xml or Info.plist changed since $version was prepared. Prepare it again." >&2
        return 1
    fi
    if ! release_prepared_tried "$version" "$public"; then
        echo "❌ No whole trial has passed on this exact build of $version, upgrading from the public version. Run:" >&2
        echo "   ./Scripts/lab/trial all --zip $kept/KeyPath-$version.zip --commit $commit --from <the public version's zip>" >&2
        return 1
    fi
}

# What a comparison of contents leaves out: which files can run, and where links point.
# Other permissions depend on who unpacked the app.
release_prepared_listing() {
    (cd "$1" && { find . -type f -perm +111 | sed 's/^/runs /'; find . -type l -exec stat -f "link %N %Y" {} +; } | sort)
}

# release_prepared_same_app APP DMG FOLDER
# The trial installs the zip; the website and Homebrew hand out the DMG.
release_prepared_same_app() {
    local same=0
    mkdir -p "$3" || return 1
    hdiutil attach -readonly -nobrowse -mountpoint "$3" "$2" >/dev/null || return 1
    # Sparkle's links to itself would send a plain diff in circles.
    diff -rq --no-dereference "$1" "$3/KeyPath.app" >&2 || same=1
    diff <(release_prepared_listing "$1") <(release_prepared_listing "$3/KeyPath.app") >&2 || same=1
    hdiutil detach "$3" >/dev/null || return 1
    [ "$same" = 0 ] || echo "❌ The app in the DMG is not the one that was tried." >&2
    return "$same"
}
