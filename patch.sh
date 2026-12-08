#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INPUT_IPA="${1:-}"
OUTPUT_IPA="${2:-$ROOT_DIR/vk_mod_by_alexl2004.ipa}"

if [ -z "$INPUT_IPA" ]; then
  INPUT_IPA="$(find "$ROOT_DIR/input" -maxdepth 1 -type f -name '*.ipa' | head -n 1 || true)"
fi

if [ -z "$INPUT_IPA" ] || [ ! -f "$INPUT_IPA" ]; then
  echo "Ошибка: укажите путь к расшифрованному IPA или положите .ipa в папку input/" >&2
  echo "Использование: ./patch.sh <путь_к_decrypted.ipa> [выходной.ipa]" >&2
  exit 1
fi

TWEAK_SRCS=(
  "$ROOT_DIR/tweak/VKStealthTweak.m"
  "$ROOT_DIR/tweak/VKMusicLibrary.m"
  "$ROOT_DIR/tweak/VKSTYandexAutomator.m"
  "$ROOT_DIR/tweak/VKMusicMenu.m"
)
INJECTOR="$ROOT_DIR/tweak/inject_dylib.py"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vk_mod_build.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

SDK_PATH=""
if SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null)" && [ -d "$SDK_PATH" ]; then
  :
else
  for app in /Applications/Xcode*.app /Volumes/*/Applications/Xcode*.app; do
    cand="$app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
    if [ -d "$cand" ]; then
      SDK_PATH="$cand"
      break
    fi
  done
fi

if [ -z "$SDK_PATH" ] || [ ! -d "$SDK_PATH" ]; then
  echo "Ошибка: iPhoneOS.sdk не найден. Установите Xcode и выполните: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  exit 1
fi

CLANG_BIN="$(xcrun --sdk iphoneos --find clang 2>/dev/null || echo "/usr/bin/clang")"
SWIFTC_BIN="$(xcrun --sdk iphoneos --find swiftc 2>/dev/null || echo "/usr/bin/swiftc")"
SWIFT_TOOLCHAIN_LIB="$(dirname "$(dirname "$SWIFTC_BIN")")/lib/swift/iphoneos"
echo "==> SDK: $SDK_PATH"

echo "==> Компиляция загрузчика музыки (arm64, iOS 15.0+)..."
DL_OBJ="$WORK_DIR/VKMusicDownloader.o"
"$SWIFTC_BIN" \
  -target arm64-apple-ios15.0 \
  -sdk "$SDK_PATH" \
  -parse-as-library \
  -whole-module-optimization \
  -module-name VKMusicDownloader \
  -debug-prefix-map "$ROOT_DIR=src" \
  -O \
  -c \
  "$ROOT_DIR/tweak/MusicDownloadManager.swift" \
  "$ROOT_DIR/tweak/VKMusicDownloader.swift" \
  "$ROOT_DIR/tweak/YandexMusicAutomator.swift" \
  -o "$DL_OBJ"

echo "==> Компиляция VKStealthTweak.dylib (arm64, iOS 15.0+)..."
DYLIB_OUT="$WORK_DIR/VKStealthTweak.dylib"
"$CLANG_BIN" \
  -arch arm64 \
  -isysroot "$SDK_PATH" \
  -miphoneos-version-min=15.0 \
  -fobjc-arc \
  -dynamiclib \
  -O2 \
  -ffile-prefix-map="$ROOT_DIR=src" \
  -I"$ROOT_DIR/tweak" \
  -L"$SDK_PATH/usr/lib/swift" \
  -L"$SWIFT_TOOLCHAIN_LIB" \
  -Wl,-rpath,/usr/lib/swift \
  -framework Foundation \
  -framework UIKit \
  -framework Network \
  -framework CFNetwork \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework CoreMedia \
  -framework QuartzCore \
  -framework WebKit \
  -framework AVFoundation \
  -framework MediaPlayer \
  -framework UniformTypeIdentifiers \
  -install_name "@executable_path/Frameworks/VKStealthTweak.dylib" \
  -o "$DYLIB_OUT" \
  "${TWEAK_SRCS[@]}" \
  "$DL_OBJ"
strip -x "$DYLIB_OUT" 2>/dev/null || true

echo "==> Распаковка IPA..."
unzip -q "$INPUT_IPA" -d "$WORK_DIR/extracted"
APP_DIR="$(find "$WORK_DIR/extracted/Payload" -maxdepth 1 -name '*.app' | head -n 1)"
if [ -z "$APP_DIR" ]; then
  echo "Ошибка: не найдена папка .app внутри Payload" >&2
  exit 1
fi

EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_DIR/Info.plist")"
APP_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_DIR/Info.plist")"
MAIN_BIN="$APP_DIR/$EXEC_NAME"
MIN_IOS="$(otool -l "$MAIN_BIN" 2>/dev/null | awk '/cmd LC_BUILD_VERSION/{f=1} f && /minos /{print $2; exit} /cmd LC_VERSION_MIN_IPHONEOS/{g=1} g && /version /{print $2; exit}')"
if [ -z "$MIN_IOS" ]; then
  MIN_IOS="$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP_DIR/Info.plist" 2>/dev/null || echo "15.0")"
fi
echo "==> Приложение: $(basename "$APP_DIR") (бинарник: $EXEC_NAME, id: $APP_BUNDLE_ID, min iOS: $MIN_IOS)"

echo "==> Инжекция VKStealthTweak.dylib..."
mkdir -p "$APP_DIR/Frameworks"
cp "$DYLIB_OUT" "$APP_DIR/Frameworks/VKStealthTweak.dylib"
python3 "$INJECTOR" "$MAIN_BIN" "@executable_path/Frameworks/VKStealthTweak.dylib"

/usr/libexec/PlistBuddy -c "Delete :NSSupportsLiveActivities" "$APP_DIR/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Delete :NSSupportsLiveActivitiesFrequentUpdates" "$APP_DIR/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Set :UIFileSharingEnabled true" "$APP_DIR/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :UIFileSharingEnabled bool true" "$APP_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSSupportsOpeningDocumentsInPlace true" "$APP_DIR/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :LSSupportsOpeningDocumentsInPlace bool true" "$APP_DIR/Info.plist"

ICON_SRC="$ROOT_DIR/assets/AppIconNewYear.png"
if [ ! -f "$ICON_SRC" ]; then
  ICON_SRC="$ROOT_DIR/assets/AppIcon.png"
fi

if [ -f "$ICON_SRC" ]; then
  echo "==> Установка новогодней иконки и имени «VK»..."
  sips -z 120 120 "$ICON_SRC" --out "$APP_DIR/icon.png" >/dev/null
  sips -z 120 120 "$ICON_SRC" --out "$APP_DIR/icon@2x.png" >/dev/null
  sips -z 180 180 "$ICON_SRC" --out "$APP_DIR/icon@3x.png" >/dev/null
  sips -z 120 120 "$ICON_SRC" --out "$APP_DIR/AppIcon60x60.png" >/dev/null
  sips -z 120 120 "$ICON_SRC" --out "$APP_DIR/AppIcon60x60@2x.png" >/dev/null
  sips -z 180 180 "$ICON_SRC" --out "$APP_DIR/AppIcon60x60@3x.png" >/dev/null
  sips -z 152 152 "$ICON_SRC" --out "$APP_DIR/AppIcon76x76@2x~ipad.png" >/dev/null
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName VK" "$APP_DIR/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string VK" "$APP_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$APP_DIR/Info.plist" 2>/dev/null || true

python3 - "$APP_DIR/Info.plist" <<'PYEOF'
import plistlib, sys

plist_path = sys.argv[1]

with open(plist_path, "rb") as f:
    pl = plistlib.load(f)

pl["CFBundleIconFiles"] = ["AppIcon60x60", "icon"]
pl["CFBundleIcons"] = {
    "CFBundlePrimaryIcon": {
        "CFBundleIconFiles": ["AppIcon60x60"],
        "UIPrerenderedIcon": False,
    }
}
pl["CFBundleIcons~ipad"] = {
    "CFBundlePrimaryIcon": {
        "CFBundleIconFiles": ["AppIcon60x60", "AppIcon76x76"],
        "UIPrerenderedIcon": False,
    }
}

with open(plist_path, "wb") as f:
    plistlib.dump(pl, f)
PYEOF

find "$APP_DIR" -name "_CodeSignature" -exec rm -rf {} +
rm -rf "$APP_DIR/SignedByEsign"

echo "==> Упаковка $OUTPUT_IPA..."
rm -f "$OUTPUT_IPA"
(cd "$WORK_DIR/extracted" && zip -qry "$OUTPUT_IPA" Payload)

echo "==> Проверка Mach-O:"
otool -L "$MAIN_BIN" | grep VKStealthTweak
echo ""
echo "ГОТОВО: $OUTPUT_IPA"
