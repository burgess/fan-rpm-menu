#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}"
APP="$ROOT/build/Fan RPM.app"
CONTENTS="$APP/Contents"
CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS"
mkdir -p "$CONTENTS/Resources/en.lproj" "$CONTENTS/Resources/zh-Hans.lproj"

clang \
  -fobjc-arc \
  -Wall -Wextra -Werror \
  -mmacosx-version-min=13.0 \
  -framework Cocoa \
  -framework CoreText \
  -framework IOKit \
  -framework ServiceManagement \
  "$ROOT/main.m" \
  -o "$CONTENTS/MacOS/FanRPMMenu"

cp "$ROOT/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/en.lproj/Localizable.strings" "$CONTENTS/Resources/en.lproj/Localizable.strings"
cp "$ROOT/zh-Hans.lproj/Localizable.strings" "$CONTENTS/Resources/zh-Hans.lproj/Localizable.strings"
codesign --force --sign "$CODE_SIGN_IDENTITY" "$APP"

echo "$APP"
