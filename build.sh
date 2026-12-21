#!/bin/zsh
# Собирает Retamp.app в build/; `./build.sh run` ещё и открывает его,
# `./build.sh install` ставит в «Программы» (оттуда работает «Открывать при входе»).
# `./build.sh release 0.2.0` — образ для GitHub: build/Retamp-0.2.0.dmg; сюда ничего не ставит.
# Иконка — Branding/Retamp.icon, собранная в Assets.car и Retamp.icns (пересобирается: Branding/make-icon.sh).
# Самопроверка движка (`Retamp selftest`) идёт при каждой сборке на временной папке в ~/Library/Caches.
set -e
cd "${0:A:h}"
swift build -c release 2>&1 | grep -E "error|warning: |Build complete" || true
BIN=.build/release/Retamp
[[ -x $BIN ]] || { echo "build failed"; exit 1; }
APP="build/Retamp.app"
# Версия: в VERSION — последняя установленная или выпущенная. Каждая установка — следующая (+0.0.1), у релиза она своя.
LAST=$(cat VERSION 2>/dev/null || true)
if [[ "$1" == release ]]; then
  VER=$2
  [[ "$VER" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "usage: ./build.sh release 1.2.3"; exit 2; }
elif [[ "$1" == install ]]; then
  if [[ -z "$LAST" ]]; then VER=0.1.0; else VER="${LAST%.*}.$(( ${LAST##*.} + 1 ))"; fi
else
  VER="${LAST:-0.1.0}-dev"
fi
# Сборка для проверки — с другим идентификатором: две копии с одним id сбивают запуск при входе.
if [[ "$1" == install || "$1" == release ]]; then ID=local.retamp; NAME=Retamp; else ID=local.retamp.dev; NAME="Retamp dev"; fi
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Retamp"
cp Branding/Retamp.icns Branding/Assets.car "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleExecutable</key><string>Retamp</string>
<key>CFBundleIconFile</key><string>Retamp</string>
<key>CFBundleIconName</key><string>Retamp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VER</string>
<key>CFBundleVersion</key><string>$VER</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<!-- Без значка в Dock: он появляется, только пока открыто окно (NSApp.setActivationPolicy). -->
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>© 2026 Eduard Poul. MIT License.</string>
</dict></plist>
PLIST
codesign -f -s - "$APP" 2>/dev/null
"$APP/Contents/MacOS/Retamp" selftest || { echo "self-test failed"; exit 1; }
echo "built: $APP ($VER)"
case "$1" in
  run) open "$APP" ;;
  release)
    DMG="build/Retamp-$VER.dmg"; STAGE=$(mktemp -d); chmod 755 "$STAGE"; trap 'rm -rf "$STAGE"' EXIT
    ditto "$APP" "$STAGE/Retamp.app"; ln -s /Applications "$STAGE/Applications"
    rm -f "$DMG"; hdiutil create -quiet -volname "Retamp $VER" -srcfolder "$STAGE" -format ULFO "$DMG"
    # Копия с настоящим идентификатором рядом с установленной сбивает запуск при входе.
    rm -rf "$APP"
    echo "$VER" > VERSION
    echo "release: $DMG"; shasum -a 256 "$DMG"
    ;;
  install)
    # На месте, без копий рядом: rsync поверх установленного, затем перезапуск.
    # SIGTERM: Retamp штатно останавливает службу (дожидается файлов в работе), потом выходит.
    # Tamp — имя программы до 0.1.7 включительно: её тоже останавливаем, настройки Retamp заберёт сам при запуске.
    for P in Retamp Tamp; do
      if pkill -x $P 2>/dev/null; then for i in {1..30}; do pgrep -x $P >/dev/null || break; sleep 1; done; fi
      if pgrep -x $P >/dev/null; then echo "$P did not stop, installation cancelled"; exit 1; fi
    done
    OLD=/Applications/Tamp.app; LOGIN=
    if [[ -d $OLD && "$($OLD/Contents/MacOS/Tamp login status)" == *": включён"* ]]; then
      LOGIN=1; $OLD/Contents/MacOS/Tamp login off
    fi
    rsync -a --delete "$APP/" /Applications/Retamp.app/
    # Копия в build/ с тем же идентификатором сбивает систему: запуск при входе привязывается к ней.
    LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    $LSR -u "$PWD/$APP" 2>/dev/null || true; rm -rf "$APP"
    $LSR -f /Applications/Retamp.app || true
    if [[ -d $OLD ]]; then
      $LSR -u $OLD 2>/dev/null || true
      mv $OLD "$HOME/.Trash/Tamp $(date +%Y-%m-%d\ %H.%M.%S).app"
      echo "the old Tamp.app is in the Trash"
      if [[ -n $LOGIN ]]; then /Applications/Retamp.app/Contents/MacOS/Retamp login on || true; fi
    fi
    echo "$VER" > VERSION
    # `./build.sh install --menubar` — запустить без окна (тихая установка).
    if [[ "$2" == --menubar ]]; then open -g /Applications/Retamp.app --args --menubar; else open /Applications/Retamp.app; fi
    echo "installed: /Applications/Retamp.app ($VER)"
    ;;
esac
