#!/bin/zsh
# Собирает Tamp.app в build/; `./build.sh run` ещё и открывает его,
# `./build.sh install` ставит в «Программы» (оттуда работает «Открывать при входе»).
# Значок — Branding/Tamp.icns (пересобирается: swift Branding/make-icon.swift Branding).
# Самопроверка движка (`Tamp selftest`) идёт при каждой сборке на временной папке в ~/Library/Caches.
set -e
cd "${0:A:h}"
swift build -c release 2>&1 | grep -E "error|warning: |Build complete" || true
BIN=.build/release/Tamp
[[ -x $BIN ]] || { echo "сборка не удалась"; exit 1; }
APP="build/Tamp.app"
# Версия: в VERSION — последняя установленная. Каждая установка — следующая (+0.0.1), первая — 0.1.0.
LAST=$(cat VERSION 2>/dev/null || true)
if [[ "$1" == install ]]; then
  if [[ -z "$LAST" ]]; then VER=0.1.0; else VER="${LAST%.*}.$(( ${LAST##*.} + 1 ))"; fi
else
  VER="${LAST:-0.1.0}-dev"
fi
# Сборка для проверки — с другим идентификатором: две копии с одним id сбивают запуск при входе.
if [[ "$1" == install ]]; then ID=local.tamp; NAME=Tamp; else ID=local.tamp.dev; NAME="Tamp dev"; fi
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Tamp"
cp Branding/Tamp.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleExecutable</key><string>Tamp</string>
<key>CFBundleIconFile</key><string>Tamp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VER</string>
<key>CFBundleVersion</key><string>$VER</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<!-- Без значка в Dock: он появляется, только пока открыто окно (NSApp.setActivationPolicy). -->
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>Tamp</string>
</dict></plist>
PLIST
codesign -f -s - "$APP" 2>/dev/null
"$APP/Contents/MacOS/Tamp" selftest || { echo "самопроверка не прошла"; exit 1; }
echo "собрано: $APP ($VER)"
case "$1" in
  run) open "$APP" ;;
  install)
    # На месте, без копий рядом: rsync поверх установленного, затем перезапуск.
    # SIGTERM: Tamp штатно останавливает службу (дожидается файлов в работе), потом выходит.
    if pkill -x Tamp 2>/dev/null; then for i in {1..30}; do pgrep -x Tamp >/dev/null || break; sleep 1; done; fi
    rsync -a --delete "$APP/" /Applications/Tamp.app/
    # Копия в build/ с тем же идентификатором сбивает систему: запуск при входе привязывается к ней.
    LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    $LSR -u "$PWD/$APP" 2>/dev/null || true; rm -rf "$APP"
    $LSR -f /Applications/Tamp.app || true
    echo "$VER" > VERSION
    # `./build.sh install --menubar` — запустить без окна (тихая установка).
    if [[ "$2" == --menubar ]]; then open -g /Applications/Tamp.app --args --menubar; else open /Applications/Tamp.app; fi
    echo "установлено: /Applications/Tamp.app ($VER)"
    ;;
esac
