#!/bin/sh
# The "Assemble and sign" step of nightly.yml, run with programs that only write down how they were called: it signs the
# index of the digests that the build jobs reported, and nothing when one is missing.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
workflow=$root/.github/workflows/nightly.yml
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

awk '/^        id: sign$/ { step = 1 } step && /^(      - name|  [a-z#])/ { exit } run { print } step && /^        run: \|$/ { run = 1 }' "$workflow" >"$dir/run"
# shellcheck disable=SC2016 # the stand-in's own
printf '#!/bin/sh\necho "${0##*/} $*" >>calls\ncase "$*" in *--digestfile*) echo sha256:index >digest ;; esac\n' >"$dir/podman"
chmod +x "$dir/podman"
cp "$dir/podman" "$dir/cosign"

sign() { # AMD64 ARM64
	rm -f "$dir/calls" "$dir/digest" "$dir/out"
	(cd "$dir" && AMD64=$1 ARM64=$2 PATH="$dir:$PATH" IMAGE=nightly VERSION=1 TOKEN=t GITHUB_ACTOR=a GITHUB_OUTPUT=out sh run 2>/dev/null)
}

sign sha256:a sha256:b || fail "the step stops with both digests"
want='podman manifest add andaru:index docker://nightly@sha256:a
podman manifest add andaru:index docker://nightly@sha256:b
cosign sign nightly@sha256:index
cosign verify nightly@sha256:index
cosign verify nightly@sha256:a
cosign verify nightly@sha256:b'
got=$(grep -E 'manifest add|cosign (sign|verify)' "$dir/calls" | sed -E 's/ --.* / /')
[ "$got" = "$want" ] || fail "signing calls: $got"
[ "$(cat "$dir/out")" = digest=sha256:index ] || fail "output: $(cat "$dir/out")"

for digests in "sha256:a " " sha256:b"; do
	if sign "${digests% *}" "${digests#* }"; then fail "a missing digest is accepted"; fi
	if grep -q 'cosign sign' "$dir/calls"; then fail "signed without a digest"; fi
done

# The jobs of both architectures share their outputs: each may set only its own, and the step
# takes each from its own: an index with one architecture twice would pass everything else.
for arch in amd64 arm64; do
	grep -qF "      $arch: \${{ matrix.arch == '$arch' && steps.push.outputs.$arch || '' }}" "$workflow" || fail "$arch output is not limited to its own push step"
	name=$(echo "$arch" | tr '[:lower:]' '[:upper:]')
	grep -qF "          $name: \${{ needs.image.outputs.$arch }}" "$workflow" || fail "$name is not the digest of $arch"
done
echo ok
