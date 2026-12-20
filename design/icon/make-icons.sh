#!/usr/bin/env bash
# Renders Bureau's app icons from draw.swift into the Mac and iPhone asset catalogs.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -O design/icon/draw.swift -o "$tmp/draw"
"$tmp/draw" "$tmp/mac.png" mac
"$tmp/draw" "$tmp/ios.png" ios

mac=BureauMac/Assets.xcassets/AppIcon.appiconset
ios=Bureau/Assets.xcassets/AppIcon.appiconset
mkdir -p "$mac" "$ios"
images=""
for s in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((s * scale)); name="icon_${s}x${s}@${scale}x.png"
    sips -z $px $px "$tmp/mac.png" --out "$mac/$name" >/dev/null
    images+="{\"idiom\":\"mac\",\"size\":\"${s}x${s}\",\"scale\":\"${scale}x\",\"filename\":\"$name\"},"
  done
done
printf '{"images":[%s],"info":{"version":1,"author":"xcode"}}\n' "${images%,}" > "$mac/Contents.json"
cp "$tmp/ios.png" "$ios/icon-1024.png"
printf '{"images":[{"idiom":"universal","platform":"ios","size":"1024x1024","filename":"icon-1024.png"}],"info":{"version":1,"author":"xcode"}}\n' > "$ios/Contents.json"
for d in BureauMac/Assets.xcassets Bureau/Assets.xcassets; do
  printf '{"info":{"version":1,"author":"xcode"}}\n' > "$d/Contents.json"
done
cp "$tmp/mac.png" design/icon/bureau-mac-1024.png
echo "icons written"
