#!/bin/zsh
set -eu

SCRIPT_DIR="${0:A:h}"
ROOT_DIR="${SCRIPT_DIR:h}"
cd -- "$ROOT_DIR"

UNIVERSAL=0
DIST_DIR=""
INSTALL=1
RELAUNCH=1

while (( $# > 0 )); do
    case "$1" in
        --universal)
            UNIVERSAL=1
            ;;
        --dist)
            shift
            DIST_DIR="${1:?Missing directory for --dist}"
            INSTALL=0
            RELAUNCH=0
            ;;
        --no-install)
            INSTALL=0
            RELAUNCH=0
            ;;
        --no-relaunch)
            RELAUNCH=0
            ;;
        -h|--help)
            cat <<'EOF'
Usage: Scripts/build-native.zsh [options]

Options:
  --universal     Build universal arm64 + x86_64 macOS binary
  --dist <dir>    Package Zhun.app as a zip + sha256 in <dir> (skips installing to ~/Applications)
  --no-install    Build and sign in a temp directory without installing to ~/Applications
  --no-relaunch   Install to ~/Applications without relaunching Zhun.app
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
    shift
done

appdir="$HOME/Applications/Zhun.app"
legacy_appdir="$HOME/Applications/Ack.app"
if (( INSTALL )) && [[ -e "$appdir" ]]; then
    existing_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$appdir/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$existing_id" != "dev.zhun.macos" ]]; then
        echo "目标处已有其他应用：$appdir ($existing_id)" >&2
        exit 1
    fi
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

stage="$tmpdir/Zhun.app"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"

SWIFT_SOURCES=(
    App/main.swift
    App/Localization.swift
    App/Models.swift
    App/Updater.swift
    App/DeskStore.swift
    App/PanelController.swift
    App/Views.swift
)

if (( UNIVERSAL )); then
    swiftc -O -target arm64-apple-macosx13.0 "${SWIFT_SOURCES[@]}" -o "$tmpdir/Zhun-arm64"
    swiftc -O -target x86_64-apple-macosx13.0 "${SWIFT_SOURCES[@]}" -o "$tmpdir/Zhun-x86_64"
    /usr/bin/lipo -create -output "$stage/Contents/MacOS/Zhun" "$tmpdir/Zhun-arm64" "$tmpdir/Zhun-x86_64"
else
    swiftc -O "${SWIFT_SOURCES[@]}" -o "$stage/Contents/MacOS/Zhun"
fi

# Use pre-built AppIcon.icns when available, otherwise generate from source PNG
if [[ -f "Assets/AppIcon.icns" ]]; then
    cp Assets/AppIcon.icns "$stage/Contents/Resources/AppIcon.icns"
else
    swiftc -O Assets/generate-icon.swift -o "$tmpdir/generate-icon"
    "$tmpdir/generate-icon" "Assets/AppIcon-source.png" "$stage/Contents/Resources/AppIcon.icns"
fi

cp App/Info.plist "$stage/Contents/"
cp Assets/MenuBarIconTemplate.png Assets/MenuBarIconTemplate@2x.png Assets/HeaderIcon.png Assets/HeaderIcon@2x.png "$stage/Contents/Resources/"
cp Bridge/zhun.js Bridge/agents.py Bridge/inbox.py Bridge/native_service.py "$stage/Contents/Resources/"

codesign --force --sign - "$stage"
codesign --verify --strict "$stage"

if [[ -n "$DIST_DIR" ]]; then
    mkdir -p "$DIST_DIR"
    arch_tag="local"
    if (( UNIVERSAL )); then
        arch_tag="universal"
    fi
    zip_path="$DIST_DIR/Zhun-macos-${arch_tag}.zip"
    rm -f "$zip_path" "${zip_path}.sha256"
    ditto -c -k --sequesterRsrc --keepParent "$stage" "$zip_path"
    (cd "$DIST_DIR" && shasum -a 256 "${zip_path:t}" > "${zip_path:t}.sha256")
    echo "已打包发布产物：$zip_path"
elif (( INSTALL )); then
    if (( RELAUNCH )); then
        for proc_name in Zhun Ack; do
            if pgrep -x "$proc_name" >/dev/null 2>&1; then
                pkill -x "$proc_name" || true
                for _ in {1..20}; do
                    pgrep -x "$proc_name" >/dev/null 2>&1 || break
                    sleep 0.1
                done
            fi
        done
    fi
    mkdir -p "$HOME/Applications"
    if [[ -e "$legacy_appdir" ]]; then
        legacy_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$legacy_appdir/Contents/Info.plist" 2>/dev/null || true)"
        if [[ "$legacy_id" == "dev.ack.macos" || "$legacy_id" == "local.ack.app" ]]; then
            rm -rf "$legacy_appdir"
            echo "已清理旧版应用：$legacy_appdir"
        fi
    fi
    rm -rf "$appdir"
    ditto "$stage" "$appdir"
    codesign --verify --strict "$appdir"
    echo "已构建并安装：$appdir"
    if (( RELAUNCH )); then
        /usr/bin/open "$appdir"
        echo "已自动重启：Zhun.app"
    fi
else
    echo "已完成校验构建（未安装）"
fi
