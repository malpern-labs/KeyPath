#!/bin/bash
# The files a release will publish, kept from the moment they are built until
# they go out, for release.sh. Sourced, not run.
#
# 1.8.2 was rebuilt by the command that published it, so the file people
# downloaded had never been through a whole trial. Now `release.sh --prepare`
# builds once and keeps the result here, `Scripts/lab/trial all` tries that very
# zip, and `release.sh --publish` sends out the same bytes or nothing.

# Outside the checkout: every build empties dist/.
release_prepared_dir() {
    printf '%s/%s\n' "${KEYPATH_PREPARED_RELEASES:-$HOME/.local/state/keypath-release}" "$1"
}

release_prepared_files() {
    printf '%s\n' "KeyPath-$1.zip" "KeyPath-$1.dmg" appcast.xml Info.plist
}

# release_prepared_field VERSION KEY
release_prepared_field() {
    awk -F'\t' -v k="$2" '$1 == k { print $2 }' "$(release_prepared_dir "$1")/record.tsv"
}

# release_prepared_save VERSION BUILD BASE XCODE_BUILD ARTIFACTS_DIR INFO_PLIST
# Replaces an earlier build of the same version, which then can't be published.
release_prepared_save() {
    local version=$1 build=$2 base=$3 xcode=$4 artifacts=$5 plist=$6 dir new name
    dir=$(release_prepared_dir "$version")
    new="$dir.new"
    rm -rf "${new:?}"
    mkdir -p "$new" || return 1
    ditto "$artifacts/KeyPath-$version.zip" "$new/KeyPath-$version.zip" &&
        ditto "$artifacts/KeyPath-$version.dmg" "$new/KeyPath-$version.dmg" &&
        ditto "$artifacts/appcast.xml" "$new/appcast.xml" &&
        ditto "$plist" "$new/Info.plist" || return 1
    printf 'version\t%s\nbuild\t%s\nbase\t%s\nxcode\t%s\ncommit\t%s\n' \
        "$version" "$build" "$base" "$xcode" "$(git rev-parse HEAD)" >"$new/record.tsv" || return 1
    while read -r name; do
        printf 'sha256 %s\t%s\n' "$name" "$(shasum -a 256 "$new/$name" | awk '{print $1}')" >>"$new/record.tsv" || return 1
    done < <(release_prepared_files "$version")
    rm -rf "${dir:?}"
    mv "$new" "$dir"
}

# release_prepared_tried VERSION
# A whole trial, upgrade included, passed on this exact zip.
release_prepared_tried() {
    local history=${KEYPATH_TRIAL_HISTORY:-$HOME/.local/state/keypath-trial/history.tsv}
    [ -f "$history" ] || return 1
    awk -F'\t' -v c="commit $(release_prepared_field "$1" commit)" \
        -v f="file $(release_prepared_field "$1" "sha256 KeyPath-$1.zip")" \
        '$2 == "PASSED" && $3 == c && $4 == f && $5 ~ /^from [0-9a-f]+$/ { found = 1 } END { exit !found }' "$history"
}

# release_prepared_check VERSION
# Everything that must still be true of a prepared build before it goes out.
release_prepared_check() {
    local version=$1 dir name commit base fork
    dir=$(release_prepared_dir "$version")
    if [ ! -f "$dir/record.tsv" ]; then
        echo "❌ KeyPath $version is not prepared. Run: ./Scripts/release.sh --prepare $version" >&2
        return 1
    fi
    while read -r name; do
        if [ ! -f "$dir/$name" ] ||
            [ "$(shasum -a 256 "$dir/$name" | awk '{print $1}')" != "$(release_prepared_field "$version" "sha256 $name")" ]; then
            echo "❌ $dir/$name is not the file that was prepared. Prepare $version again." >&2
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
    if ! git diff --quiet "$fork" origin/master -- appcast.xml Sources/KeyPathApp/Info.plist; then
        echo "❌ master's appcast.xml or Info.plist changed since $version was prepared. Prepare it again." >&2
        return 1
    fi
    if ! release_prepared_tried "$version"; then
        echo "❌ No whole trial has passed on this exact build of $version. Run:" >&2
        echo "   ./Scripts/lab/trial all --zip $dir/KeyPath-$version.zip --commit $commit --from <the public version's zip>" >&2
        return 1
    fi
}
