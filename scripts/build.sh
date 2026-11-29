#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h:h}
output_dir="$project_dir/outputs/LUNA Oxygen Bridge"
staging_dir=$(mktemp -d /tmp/luna-oxygen-bridge.XXXXXX)
build_dir=$(mktemp -d /tmp/luna-oxygen-bridge-build.XXXXXX)
payload_dir="$staging_dir/payload"
app_path="$payload_dir/LUNA Oxygen Bridge.app"
pkg_path="$output_dir/LUNA Oxygen Bridge.pkg"
module_cache="$project_dir/.build/module-cache"
trap 'rm -rf "$staging_dir" "$build_dir"' EXIT
touch "$staging_dir/.metadata_never_index"

cd "$project_dir"
mkdir -p "$module_cache"
export CLANG_MODULE_CACHE_PATH="$module_cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$module_cache"
bridge_binaries=()
for architecture in arm64 x86_64; do
    build_args=(--configuration release --disable-sandbox
        --triple "$architecture-apple-macosx" --scratch-path "$build_dir/$architecture")
    swift build "${build_args[@]}" -debug-info-format none
    binary_dir=$(swift build "${build_args[@]}" --show-bin-path)
    bridge_binaries+=("$binary_dir/luna-oxygen-bridge")
done

mkdir -p "$output_dir"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$project_dir/App/Info.plist" "$app_path/Contents/Info.plist"
bridge_path="$app_path/Contents/MacOS/luna-oxygen-bridge"
xcrun lipo -create "${bridge_binaries[@]}" -output "$bridge_path"
/usr/bin/strip -x "$bridge_path"
/usr/bin/sips -z 256 256 "$project_dir/App/LUNABridgeIcon.png" --out "$staging_dir/icon.png" >/dev/null
/usr/bin/sips -s format icns "$staging_dir/icon.png" --out "$app_path/Contents/Resources/LUNABridgeIcon.icns" >/dev/null
cp "$project_dir/App/Remove Start at Login.command" "$app_path/Contents/Resources/Remove Start at Login.command"
chmod +x "$app_path/Contents/Resources/"*.command
xattr -cr "$app_path"
codesign --force --deep --sign - "$app_path"
xattr -cr "$app_path"
codesign --verify --all-architectures --deep --strict "$app_path"
version=$(plutil -extract CFBundleShortVersionString raw "$app_path/Contents/Info.plist")
components="$staging_dir/components.plist"
pkgbuild --analyze --root "$payload_dir" "$components"
plutil -replace 0.BundleIsRelocatable -bool NO "$components"
plutil -replace 0.BundleOverwriteAction -string upgrade "$components"
mkdir "$staging_dir/scripts"
cp "$project_dir/Installer/Scripts/"* "$staging_dir/scripts/"
chmod +x "$staging_dir/scripts/postinstall"
pkgbuild --root "$payload_dir" --component-plist "$components" --scripts "$staging_dir/scripts" \
    --install-location /Applications --identifier local.luna-oxygen-bridge.pkg \
    --version "$version" "$staging_dir/bridge.pkg"
productbuild --distribution "$project_dir/Installer/Distribution.xml" \
    --resources "$project_dir/Installer" --package-path "$staging_dir" \
    "$staging_dir/LUNA Oxygen Bridge.pkg"
mv -f "$staging_dir/LUNA Oxygen Bridge.pkg" "$pkg_path"
cp "$project_dir/README.md" "$output_dir/Installation and Testing.md"

echo "Built: $pkg_path"
