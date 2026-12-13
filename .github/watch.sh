#!/usr/bin/env bash
# Daily watcher: for each input with a newer upstream version, push bump/<input>-<version> with the pin,
# checksums and re-applied patches, open a PR (GitHub emails the owner) and start its build. If the
# patches no longer apply, it opens an issue instead. Inputs: Talos, aikitoria's P2P branches, gpu-unlock,
# OpenRGB's Debian 13 package and its hidapi-hotplug fork (openrgb/; the Debian base image stays pinned).
set -euo pipefail

AIKI=aikitoria/open-gpu-kernel-modules
REDIST=https://developer.download.nvidia.com/compute/nvidia-driver/redist/nvidia_driver
bot="$APP_SLUG[bot]"
git config --global user.name "$bot"
git config --global user.email "$(gh api "users/$bot" --jq .id)+$bot@users.noreply.github.com"

# "<sha256> <sha512>" of a download, streamed once.
sums() {
  python3 -c 'import hashlib, sys, urllib.request
a, b = hashlib.sha256(), hashlib.sha512()
with urllib.request.urlopen(sys.argv[1], timeout=300) as r:
    while c := r.read(1 << 20): a.update(c); b.update(c)
print(a.hexdigest(), b.hexdigest())' "$1"
}

# Value on an added line of a patch: added <patch glob> <key>
added() { sed -n "s/^+ *$2: *\"\{0,1\}\([^\"]*\)\"\{0,1\}$/\1/p" $1 | head -1; }

# Sets an added line's value: set_added <patch glob> <key> <value>
set_added() { sed -i "s/^\(+ *$2: *\).*/\1$3/" $1; }

talos_tag() {
  git ls-remote --tags https://github.com/siderolabs/extensions.git |
    awk -v c="$(git -C extensions rev-parse HEAD)" '$1 == c {sub("refs/tags/", "", $2); sub(/\^\{\}$/, "", $2); print $2}' | head -1
}

# Re-applies patches/ to the submodule bases and rewrites them. Fails, leaving the submodule clean, if a
# patch no longer applies.
reapply() {
  local repo base
  for repo in pkgs extensions; do
    base=$(git -C "$repo" rev-parse HEAD)
    if ! git -C "$repo" am --3way "$PWD"/patches/"$repo"/*.patch; then
      git -C "$repo" am --abort
      return 1
    fi
    rm patches/"$repo"/*.patch
    git -C "$repo" format-patch --quiet --zero-commit --no-signature -o "$PWD/patches/$repo" "$base..HEAD"
    git -C "$repo" checkout --quiet "$base"
  done
}

# Starts from main for each input.
fresh() {
  git checkout --quiet -B work "origin/$GITHUB_REF_NAME"
  git submodule update --quiet --init
}

# Commits, pushes the branch and opens the PR, unless a PR for that branch exists. A branch without one is
# a proposal a failed run left half done, so it is pushed again.
propose() {
  local branch=$1 title=$2 body=$3
  if gh pr list --head "$branch" --state all --json number --jq '.[0].number' | grep -q .; then
    echo "$branch is already proposed"
    return
  fi
  git add -A
  git commit --quiet -m "$title" -m "$body"
  git push --quiet --force origin "HEAD:$branch"
  gh pr create --head "$branch" --base "$GITHUB_REF_NAME" --title "$title" --body "$body"
}

report() {
  local title=$1
  gh issue list --state open --search "\"$title\" in:title" --json number --jq '.[0].number' | grep -q . && return
  gh issue create --title "$title" --body "The patches do not apply any more; rebase them by hand (README, Updating). Run: $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
}

bump_talos() {
  fresh
  local current latest pkgs_ref
  current=$(talos_tag)
  latest=$(gh api repos/siderolabs/talos/releases/latest --jq .tag_name)
  [ "$current" = "$latest" ] && return
  # Talos names its pkgs by tag or by `git describe` (<tag>-<n>-g<sha>); fetching needs the full commit.
  pkgs_ref=$(gh api -H "Accept: application/vnd.github.raw" "repos/siderolabs/talos/contents/pkg/machinery/gendata/data/pkgs?ref=$latest")
  [[ "$pkgs_ref" == *-g* ]] && pkgs_ref=${pkgs_ref##*-g}
  pkgs_ref=$(gh api "repos/siderolabs/pkgs/commits/$pkgs_ref" --jq .sha)
  git -C extensions fetch --quiet --depth=1 origin tag "$latest" && git -C extensions checkout --quiet "$latest"
  git -C pkgs fetch --quiet --depth=1 origin "$pkgs_ref" && git -C pkgs checkout --quiet FETCH_HEAD
  if ! reapply; then
    report "Talos $latest: the patches need a rebase"
    return
  fi
  propose "bump/talos-$latest" "Move to Talos $latest" "From $current. Merge, then upgrade the node with the installer this PR's build pushes."
}

bump_p2p() {
  fresh
  local version branch ref current_version current_ref s64 a64 s
  current_version=$(added "patches/extensions/0001-*.patch" NVIDIA_DRIVER_PRODUCTION_VERSION)
  current_ref=$(added "patches/pkgs/0001-*.patch" nvidia_open_p2p_ref)
  # Newest P2P branch whose driver NVIDIA also publishes as a redist archive (Sidero's userspace recipe needs it).
  for branch in $(gh api --paginate "repos/$AIKI/branches" --jq '.[].name' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+-p2p$' | sort -rV); do
    version=${branch%-p2p}
    curl -fsI "$REDIST/linux-x86_64/nvidia_driver-linux-x86_64-$version-archive.tar.xz" > /dev/null && break
  done
  ref=$(gh api "repos/$AIKI/branches/$branch" --jq .commit.sha)
  [ "$version" = "$current_version" ] && [ "$ref" = "$current_ref" ] && return
  sed -i "s/${current_version//./[.]}/$version/g" patches/pkgs/0001-*.patch patches/extensions/0001-*.patch
  set_added "patches/pkgs/0001-*.patch" nvidia_open_p2p_ref "$ref"
  s=$(sums "https://github.com/$AIKI/archive/$ref.tar.gz")
  set_added "patches/pkgs/0001-*.patch" nvidia_open_p2p_sha256 "${s% *}"
  set_added "patches/pkgs/0001-*.patch" nvidia_open_p2p_sha512 "${s#* }"
  a64=$(sums "$REDIST/linux-x86_64/nvidia_driver-linux-x86_64-$version-archive.tar.xz")
  s64=$(sums "$REDIST/linux-sbsa/nvidia_driver-linux-sbsa-$version-archive.tar.xz")
  set_added "patches/extensions/0001-*.patch" NVIDIA_PKGS_PRODUCTION_AMD64_SHA256 "${a64% *}"
  set_added "patches/extensions/0001-*.patch" NVIDIA_PKGS_PRODUCTION_AMD64_SHA512 "${a64#* }"
  set_added "patches/extensions/0001-*.patch" NVIDIA_PKGS_PRODUCTION_ARM64_SHA256 "${s64% *}"
  set_added "patches/extensions/0001-*.patch" NVIDIA_PKGS_PRODUCTION_ARM64_SHA512 "${s64#* }"
  if ! reapply; then
    report "P2P $branch: the patches need a rebase"
    return
  fi
  propose "bump/p2p-$version-${ref:0:7}" "P2P driver $branch (${ref:0:7})" "From $current_version (${current_ref:0:7}): $GITHUB_SERVER_URL/$AIKI/commits/$branch"
}

bump_gpu_unlock() {
  fresh
  local raw=https://raw.githubusercontent.com/Zagitta/gpu-unlock current_ref ref current_version version current_nv nv s
  current_ref=$(added "patches/pkgs/0002-*.patch" gpu_unlock_ref)
  ref=$(gh api repos/Zagitta/gpu-unlock/commits/main --jq .sha)
  current_version=$(curl -fsSL "$raw/$current_ref/VERSION")
  version=$(curl -fsSL "$raw/$ref/VERSION")
  [ "$version" = "$current_version" ] && return
  s=$(sums "https://github.com/Zagitta/gpu-unlock/archive/$ref.tar.gz")
  set_added "patches/pkgs/0002-*.patch" gpu_unlock_ref "$ref"
  set_added "patches/pkgs/0002-*.patch" gpu_unlock_sha256 "${s% *}"
  set_added "patches/pkgs/0002-*.patch" gpu_unlock_sha512 "${s#* }"
  # The NVIDIA release its firmware is extracted from (its Makefile's NV).
  current_nv=$(added "patches/pkgs/0002-*.patch" gpu_unlock_nvidia_version)
  nv=$(curl -fsSL "$raw/$ref/Makefile" | sed -n 's/^NV *:= *//p')
  if [ "$nv" != "$current_nv" ]; then
    set_added "patches/pkgs/0002-*.patch" gpu_unlock_nvidia_version "$nv"
    s=$(sums "https://download.nvidia.com/XFree86/NVIDIA-kernel-module-source/NVIDIA-kernel-module-source-$nv.tar.xz")
    set_added "patches/pkgs/0002-*.patch" gpu_unlock_nvidia_source_sha256 "${s% *}"
    set_added "patches/pkgs/0002-*.patch" gpu_unlock_nvidia_source_sha512 "${s#* }"
    s=$(sums "https://download.nvidia.com/XFree86/Linux-x86_64/$nv/NVIDIA-Linux-x86_64-$nv-no-compat32.run")
    set_added "patches/pkgs/0002-*.patch" gpu_unlock_nvidia_installer_sha256 "${s% *}"
    set_added "patches/pkgs/0002-*.patch" gpu_unlock_nvidia_installer_sha512 "${s#* }"
  fi
  if ! reapply; then
    report "gpu-unlock $version: the patches need a rebase"
    return
  fi
  propose "bump/gpu-unlock-$version" "gpu-unlock $version (${ref:0:7})" "From $current_version (${current_ref:0:7}): $GITHUB_SERVER_URL/Zagitta/gpu-unlock/compare/$current_ref...$ref"
}

# Repins one of openrgb/Dockerfile's packages: its ADD line, found by the URL's path, gets the new URL and sha256.
pin_deb() {
  local path=$1 url=$2 s
  s=$(sums "$url")
  sed -i "s|^ADD --checksum=sha256:[0-9a-f]* https://codeberg.org/OpenRGB/$path[^ ]* |ADD --checksum=sha256:${s% *} $url |" \
    openrgb/Dockerfile
}

# The newest Codeberg release of an OpenRGB project: "<version> <release JSON>".
latest_codeberg() {
  local release
  release=$(curl -fsSL "https://codeberg.org/api/v1/repos/OpenRGB/$1/releases/latest")
  echo "$(jq -r --arg p "$2" '.tag_name | sub("^" + $p; "")' <<< "$release") $release"
}

bump_openrgb() {
  fresh
  local latest version release current url
  latest=$(latest_codeberg OpenRGB release_)
  version=${latest%% *} release=${latest#* }
  current=$(sed -n 's/^  version: "\(.*\)"$/\1/p' openrgb/manifest.yaml)
  [ "$version" = "$current" ] && return
  url=$(jq -r '.assets[].browser_download_url | select(test("/openrgb_[^/]*_amd64_trixie_[0-9a-f]+[.]deb$"))' <<< "$release")
  if [ -z "$url" ]; then
    report "OpenRGB $version: no Debian 13 package in the release"
    return
  fi
  pin_deb "OpenRGB/releases/download/release_[^/]*/openrgb_" "$url"
  sed -i -e "s/^  version: \".*\"$/  version: \"$version\"/" -e "s/OpenRGB [0-9.]* (codeberg/OpenRGB $version (codeberg/" \
    openrgb/manifest.yaml
  propose "bump/openrgb-$version" "OpenRGB $version" "From $current: https://codeberg.org/OpenRGB/OpenRGB/releases/tag/release_$version"
}

# OpenRGB's hidapi fork, which its Debian package depends on and Debian does not carry.
bump_hidapi() {
  fresh
  local latest version release current lib url
  latest=$(latest_codeberg hidapi-hotplug hidapi-hotplug-)
  version=${latest%% *} release=${latest#* }
  current=$(sed -n 's|.*/hidapi-hotplug-\([0-9.]*\)/.*|\1|p' openrgb/Dockerfile | head -1)
  [ "$version" = "$current" ] && return
  for lib in libhidapi-hotplug-hidraw0 libhidapi-hotplug-libusb0; do
    url=$(jq -r --arg l "$lib" '.assets[].browser_download_url | select(test("/" + $l + "_[^/]*_trixie_amd64[.]deb$"))' <<< "$release")
    if [ -z "$url" ]; then
      report "hidapi-hotplug $version: no Debian 13 $lib in the release"
      return
    fi
    pin_deb "hidapi-hotplug/releases/download/[^/]*/$lib" "$url"
  done
  propose "bump/hidapi-hotplug-$version" "hidapi-hotplug $version" "From $current: https://codeberg.org/OpenRGB/hidapi-hotplug/releases/tag/hidapi-hotplug-$version"
}

git fetch --quiet origin "$GITHUB_REF_NAME"
bump_talos
bump_p2p
bump_gpu_unlock
bump_openrgb
bump_hidapi
