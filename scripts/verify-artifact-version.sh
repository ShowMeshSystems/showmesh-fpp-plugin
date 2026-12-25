#!/usr/bin/env bash
# Confirms the Go helper and the native plugin in one release report the same
# version. The Go binary is only run where this machine can run linux/amd64.
set -euo pipefail

dist="${1:?usage: verify-artifact-version.sh <dist-dir> <version> [--with-prebuilt-fpp10]}"
version="${2:?missing version}"

fail() { echo "verify-artifact-version: $*" >&2; exit 1; }

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

tar -xzf "$dist/showmesh-fpp-plugin-native_${version}.tar.gz" -C "$workdir" native/release-version ||
    fail "the native bundle carries no native/release-version"
native=$(cat "$workdir/native/release-version")
[ "$native" = "$version" ] || fail "the native bundle says '$native', expected '$version'"

if [ "$(uname -s)-$(uname -m)" = "Linux-x86_64" ]; then
    tar -xzf "$dist/showmesh-fpp-plugin_${version}_linux_amd64.tar.gz" -C "$workdir" showmesh-fpp-plugin
    helper=$("$workdir/showmesh-fpp-plugin" version)
    case "$helper" in
        "showmesh-fpp-plugin: $native ("*) echo "verify-artifact-version: the helper and the native bundle both say $native" ;;
        *) fail "the helper says '$helper', the native bundle says '$native'" ;;
    esac
else
    echo "verify-artifact-version: native bundle says $native; helper NOT run, this machine is not linux/amd64"
fi

if [ "${3:-}" = "--with-prebuilt-fpp10" ]; then
    for arch in amd64 arm64 armv7; do
        object="$dist/libshowmesh-fpp10-${arch}.so"
        grep -qF "\"pluginVersion\": \"${version}\"," "$object.build.json" ||
            fail "$object.build.json does not record version $version"
        LC_ALL=C grep -qaF "$version" "$object" || fail "$object does not contain version $version"
    done
    echo "verify-artifact-version: the three prebuilt objects carry $version"
fi
