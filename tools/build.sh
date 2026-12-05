#!/usr/bin/env bash
set -euo pipefail
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
target=$1
profile=$2
work=$root/$3
output=$root/$4
version=$5
product=pi-$profile
paths=$("$PYTHON" -c 'from pathlib import Path; import sys; root=Path(sys.argv[1]).resolve(); work=Path(sys.argv[2]).resolve(); output=Path(sys.argv[3]).resolve(); allowed_work=(root/".work").resolve(); allowed_dist=(root/"dist").resolve(); assert work.is_relative_to(allowed_work), f"build path escapes .work: {work}"; assert output.is_relative_to(allowed_dist) or output.is_relative_to(allowed_work), f"output path escapes dist/.work: {output}"; print(work); print(output)' "$root" "$work" "$output")
work=$(printf '%s\n' "$paths" | sed -n '1p')
output=$(printf '%s\n' "$paths" | sed -n '2p')
if [[ "$profile" != full && "$profile" != headless-usr ]]; then
    printf 'unsupported profile: %s\n' "$profile" >&2
    exit 2
fi
case "$target" in aarch64-apple-darwin|x86_64-unknown-linux-musl|aarch64-unknown-linux-musl) ;; *) printf 'unsupported target: %s\n' "$target" >&2; exit 2 ;; esac
lockdir=$root/locks/$target
pinned() { jaq -r --arg tool "$1" '.tools[$tool]' "$root/bootstrap.lock.json"; }
[[ "$(node --version)" == "v$(pinned node)" ]] || { printf "builder Node must be %s\n" "$(pinned node)" >&2; exit 2; }
[[ "$(npm --version)" == "$(pinned npm)" ]] || { printf "builder npm must be %s\n" "$(pinned npm)" >&2; exit 2; }
[[ "$("$PYTHON" --version)" == "Python $(pinned python)" ]] || { printf "builder Python must be %s\n" "$(pinned python)" >&2; exit 2; }
[[ "$(jaq --version)" == "jaq $(pinned jaq)" ]] || { printf "builder jaq must be %s\n" "$(pinned jaq)" >&2; exit 2; }
case "$(uname -s):$(uname -m)" in Darwin:arm64) host=aarch64-apple-darwin ;; Linux:x86_64) host=x86_64-unknown-linux-musl ;; Linux:aarch64) host=aarch64-unknown-linux-musl ;; *) printf "unsupported build host\n" >&2; exit 2 ;; esac
[[ "$target" == "$host" ]] || { printf "TARGET %s requires native host %s\n" "$target" "$target" >&2; exit 2; }
"$PYTHON" -I "$root/tools/vendor.py" check
"$PYTHON" -c 'from pathlib import Path; import shutil,sys; [shutil.rmtree(Path(p), ignore_errors=True) for p in sys.argv[1:]]' "$work/packages" "$work/runtime" "$work/tars" "$work/raw" "$work/archive-root"
mkdir -p "$(dirname "$output")" "$work" "$work/home" "$work/npm-cache" "$work/packages" "$work/tars" "$work/raw" "$work/runtime" "$lockdir/tars"
export HOME="$work/home" TMPDIR="$work/tmp" npm_config_cache="$work/npm-cache"
mkdir -p "$TMPDIR"
"$PYTHON" -I -c 'import json,sys; from pathlib import Path; sys.path.insert(0,sys.argv[3]); from tools.vendor import materialize; materialize(json.loads(Path(sys.argv[1]).read_text()),Path(sys.argv[2]),Path(sys.argv[3]))' "$root/sources/upstreams.json" "$work/packages" "$root"
(cd "$work/packages" && patch --silent --batch --forward --fuzz=0 -p1 < "$root/patches/drop-windows.patch")
(cd "$work/packages/pi-muse-subscription" && patch --silent -p1 < "$root/patches/muse-offline-catalog.patch")
(cd "$work/packages/pi-muse-subscription" && patch --silent -p1 < "$root/patches/muse-host-trust.patch")

# Build-time TypeScript compiler for the source extension snapshots. It never
# enters the runtime closure.
if [[ "${PREPARE_LOCKS:-0}" == 1 ]]; then
    (cd "$root/locks/tsc-build" && npm install --package-lock-only --ignore-scripts --no-audit --no-fund)
elif [[ ! -f "$root/locks/tsc-build/package-lock.json" || ! -f "$root/locks/tsc-build/package.json" ]]; then
    printf "missing tsc build lock; run make prepare explicitly\n" >&2
    exit 2
fi
mkdir -p "$work/tsc"
cp "$root/locks/tsc-build/package.json" "$root/locks/tsc-build/package-lock.json" "$root/locks/tsc-build/.npmrc" "$work/tsc/"
(cd "$work/tsc" && npm ci --ignore-scripts --no-audit --no-fund)
tsc=$work/tsc/node_modules/typescript/lib/typescript.js
for pair in "pi-subagents subagents" "pi-muse-subscription muse"; do
    set -- $pair
    packed=$(cd "$work/packages/$1" && npm pack --silent --ignore-scripts --pack-destination "$work/raw")
    "$PYTHON" -I "$root/tools/pack.py" "$work/raw/$packed" "$work/tars/$2.tgz"
    if [[ "${PREPARE_LOCKS:-0}" == 1 ]]; then cp "$work/tars/$2.tgz" "$lockdir/tars/$2.tgz"; elif ! cmp -s "$work/tars/$2.tgz" "$lockdir/tars/$2.tgz"; then printf "local package $1 differs from locked build input\n" >&2; exit 2; fi
done

cat > "$work/runtime/package.json" <<JSON
{
  "name": "usr-pi-offline-runtime",
  "private": true,
  "version": "$version",
  "type": "module",
  "dependencies": {
    "@earendil-works/pi-coding-agent": "$version",
    "@earendil-works/pi-ai": "$version",
    "@earendil-works/pi-tui": "$version",
    "@earendil-works/pi-agent-core": "$version",
    "pi-subagents": "file:tars/subagents.tgz",
    "pi-muse-subscription": "file:tars/muse.tgz",
    "tsx": "4.20.6",
    "typebox": "1.3.27",
    "yaml": "2.8.3"
  },
  "overrides": {
    "@types/node": "24.19.2",
    "encodeurl": "2.0.1",
    "undici-types": "7.24.6"
  }
}
JSON
if [[ "${PREPARE_LOCKS:-0}" == 1 ]]; then
    cp "$work/runtime/package.json" "$lockdir/package.json"
    (cd "$lockdir" && "$PYTHON" -c 'from pathlib import Path; Path("package-lock.json").unlink(missing_ok=True)' && npm install --package-lock-only --ignore-scripts --no-audit --no-fund --install-strategy=hoisted)
elif [[ ! -f "$lockdir/package-lock.json" || ! -f "$lockdir/package.json" ]]; then
    printf "missing production lock; run make prepare explicitly\n" >&2
    exit 2
fi
if ! cmp -s "$work/runtime/package.json" "$lockdir/package.json"; then
    printf "production lock manifest differs from requested runtime; run make prepare for %s\n" "$target" >&2
    exit 2
fi
cp "$lockdir/package.json" "$work/runtime/package.json"
cp "$lockdir/package-lock.json" "$work/runtime/package-lock.json"
cp "$lockdir/.npmrc" "$work/runtime/.npmrc"
mkdir -p "$work/runtime/tars"
cp "$lockdir/tars/"*.tgz "$work/runtime/tars/"
(cd "$work/runtime" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund --install-strategy=hoisted)
node "$root/tools/patch-pi-help.mjs" "$work/runtime/node_modules/@earendil-works/pi-coding-agent"
# Codemode scripts may run only models admitted by the global agent settings; fails on any
# unrecognized copy of the codemode executor.
node "$root/tools/patch-codemode-admission.mjs" "$work/runtime/node_modules/@earendil-works/pi-coding-agent"
# Devin's provider has no production npm dependencies. Add the verified snapshot
# after npm ci to preserve the existing per-target lockfiles and offline setup.
cp -R "$work/packages/pi-devin-local" "$work/runtime/node_modules/pi-devin-local"
node "$root/tools/compile-devin.mjs" "$work/runtime/node_modules/pi-devin-local" "$tsc"
if [[ "$profile" == headless-usr ]]; then
    node "$root/tools/headless.mjs" "$work/runtime" "$tsc"
fi
node "$work/runtime/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js" --version
revision=$(git -C "$root" rev-parse HEAD)
mkdir -p "$work/archive-root"
mv "$work/runtime/node_modules" "$work/archive-root/node_modules"
"$PYTHON" -I "$root/tools/archive.py" archive "$work/archive-root" "$output" "$product" "$version" "$target" "$profile" "$revision" >/dev/null
provenance=$root/dist/$profile/provenance.json
source_digest=$(sha256sum "$root/sources/upstreams.json" | awk '{print $1}')
patch_digest=$(sha256sum "$root/patches/muse-offline-catalog.patch" | awk '{print $1}')
trust_patch_digest=$(sha256sum "$root/patches/muse-host-trust.patch" | awk '{print $1}')
lock_digest=$(sha256sum "$lockdir/package-lock.json" | awk '{print $1}')
drop_windows_patch_digest=$(sha256sum "$root/patches/drop-windows.patch" | awk '{print $1}')
builder_tools_digest=$(cat "$root/tools/build.sh" "$root/tools/pack.py" "$root/tools/archive.py" "$root/tools/headless.mjs" "$root/tools/compile-devin.mjs" "$root/tools/patch-codemode-admission.mjs" "$root/overlays/pi-codemode/admission.mjs" | sha256sum | awk '{print $1}')
node_version=$(node --version)
npm_version=$(npm --version)
python_version=$("$PYTHON" --version)
jaq_version=$(jaq --version)
zlib_version=$("$PYTHON" -c 'import zlib; print(zlib.ZLIB_VERSION)')
tsc_lock_digest=$(sha256sum "$root/locks/tsc-build/package-lock.json" | awk '{print $1}')
archive_sha=$(sha256sum "$output" | awk '{print $1}')
archive_bytes=$(wc -c < "$output" | tr -d ' ')
if [[ -f "$provenance" ]] && ! jaq -e --arg revision "$revision" --arg profile "$profile" --arg version "$version" --arg source "$source_digest" '.builder_revision == $revision and .profile == $profile and .version == $version and .sources_sha256 == $source' "$provenance" >/dev/null; then
    "$PYTHON" -c 'from pathlib import Path; import sys; Path(sys.argv[1]).unlink(missing_ok=True)' "$provenance"
fi
if [[ ! -f "$provenance" ]]; then
    jaq -n --arg product "$product" --arg version "$version" '{schema:1,product:$product,version:$version,targets:{},inputs:{},components:{pi_coding_agent:"verified-precompiled-registry-package",pi_subagents:"source-snapshot-packed",muse_adapter:"source-snapshot-packed+patch",devin_adapter:"source-snapshot-compiled"}}' > "$provenance"
fi
tmp=$provenance.tmp
jaq --arg revision "$revision" --arg product "$product" --arg version "$version" --arg source "$source_digest" --arg patch "$patch_digest" --arg target "$target" --arg profile "$profile" --arg archive "$(basename "$output")" --arg sha "$archive_sha" \
    --arg lock "$lock_digest" --arg tsc "$tsc_lock_digest" --arg tools "$builder_tools_digest" --arg node "$node_version" --arg npm "$npm_version" --arg python "$python_version" --arg jaq "$jaq_version" --arg zlib "$zlib_version" --arg trust "$trust_patch_digest" --arg drop_windows "$drop_windows_patch_digest" --argjson bytes "$archive_bytes" \
    '.builder_revision=$revision | .profile=$profile | .product=$product | .version=$version | .sources_sha256=$source | .components //= {pi_coding_agent:"verified-precompiled-registry-package",pi_subagents:"source-snapshot-packed",muse_adapter:"source-snapshot-packed+patch",devin_adapter:"source-snapshot-compiled"} | .components.pi_subagents=(if $profile == "headless-usr" then "source-snapshot-packed+compiled" else "source-snapshot-packed" end) | .components.muse_adapter=(if $profile == "headless-usr" then "source-snapshot-packed+patch+compiled" else "source-snapshot-packed+patch" end) | .components.pi_ai=(if $profile == "headless-usr" then "verified-precompiled-registry-package+bedrock-disabled" else "verified-precompiled-registry-package" end) | .targets[$target]={target:$target,profile:$profile,archive:$archive,sha256:$sha,bytes:$bytes} | .inputs[$target]={lock_sha256:$lock,typescript_lock_sha256:$tsc,builder_tools_sha256:$tools,patches:{muse_offline_catalog_sha256:$patch,muse_host_trust_sha256:$trust,drop_windows_sha256:$drop_windows},toolchain:{node:$node,npm:$npm,python:$python,jaq:$jaq,zlib:$zlib}}' \
    "$provenance" > "$tmp"
mv "$tmp" "$provenance"
(cd "$(dirname "$output")" && : > SHA256SUMS && for artifact in *.tar.xz; do
    [[ -f "$artifact" ]] || continue
    sha256sum "$artifact" >> SHA256SUMS
done)
