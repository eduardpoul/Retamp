#!/bin/zsh
# Собирает иконку из Branding/Retamp.icon (слои; открывается и правится в Icon Composer).
# Assets.car — слоистая: обычный, тёмный, окрашенный и прозрачный вид; Retamp.icns — плоская, для мест, где слои не читают.
# Результат лежит в репозитории, build.sh только копирует его. Нужен Xcode.
set -e
cd "${0:A:h}"
OUT=$(mktemp -d); trap 'rm -rf "$OUT"' EXIT
xcrun actool Retamp.icon --compile "$OUT" --app-icon Retamp --platform macosx --target-device mac \
  --minimum-deployment-target 26.0 --output-partial-info-plist "$OUT/icon.plist" --output-format human-readable-text --errors --warnings
cp "$OUT/Assets.car" "$OUT/Retamp.icns" .
echo "иконка: Branding/Assets.car, Branding/Retamp.icns"
