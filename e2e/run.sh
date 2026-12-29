#!/bin/bash
# Проходит путь «положить книгу в KOReader» в симуляторе. usage: e2e/run.sh KOReader.app
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
newest="$(find /Applications -maxdepth 1 -name 'Xcode_26*.app' | sort -V | tail -1)"
export DEVELOPER_DIR="$newest/Contents/Developer"
xcodebuild -version
work="$(mktemp -d)"; app="$work/KOReader.app"; cp -R "$1" "$app"
while IFS= read -r -d '' f; do
  case "$(file -b "$f")" in "Mach-O 64-bit"*)
    vtool -set-build-version 7 15.0 26.0 -replace -output "$f.sim" "$f" 2>/dev/null; mv "$f.sim" "$f"; chmod +x "$f";;
  esac
done < <(find "$app" -type f -print0)
plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$app/Info.plist"
plutil -replace DTPlatformName -string iphonesimulator "$app/Info.plist"
find "$app" -type f \( -name '*.dylib' -o -perm -100 \) -print0 | xargs -0 -n1 codesign -f -s - 2>/dev/null || true
codesign -f -s - "$app" 2>/dev/null

xcrun simctl list devices available -j > "$work/devices.json"
udid="$(python3 - "$work/devices.json" <<'P'
import json, sys
d = json.load(open(sys.argv[1]))["devices"]
r = sorted((k for k in d if "SimRuntime.iOS-26" in k and d[k]), key=lambda k: [int(x) for x in k.split("iOS-")[1].split("-")])[-1]
print(next(x for x in d[r] if x["name"].startswith("iPhone"))["udid"])
P
)"
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >/dev/null
xcrun simctl install "$udid" "$app"
docs="$(xcrun simctl get_app_container "$udid" rocks.koreader.ios data)/Documents"
mkdir -p "$docs/patches"

# SDL собран для устройства: в симуляторе рисуем через OpenGL ES
cat > "$docs/patches/1-ci.lua" <<'L'
local ffi = require("ffi")
ffi.cdef[[int ci_set_hint(const char *, const char *) __asm__("SDL_SetHint");]]
ffi.C.ci_set_hint("SDL_RENDER_DRIVER", "opengles2")
L
# Первый запуск: приложение создаёт свои файлы и показывает справку
xcrun simctl launch "$udid" rocks.koreader.ios >/dev/null; sleep 25
xcrun simctl terminate "$udid" rocks.koreader.ios || true
ls "$docs"

python3 - "$work" <<'P'
import sys, zipfile
for name, title in (("sample-book", "Sample book"), ("shared-book", "Shared book")):
    with zipfile.ZipFile(f"{sys.argv[1]}/{name}.epub", "w") as z:
        z.writestr("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("c.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="i"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:language>en</dc:language><dc:identifier id="i">{name}</dc:identifier></metadata><manifest><item id="t" href="t.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="t"/></spine></package>')
        z.writestr("t.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body><h1>{title}</h1>' + f"<p>This is the {title.lower()}. </p>" * 40 + "</body></html>")
P
xcrun simctl launch "$udid" com.apple.DocumentsApp >/dev/null; sleep 15
xcrun simctl terminate "$udid" com.apple.DocumentsApp || true
root="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Containers/Shared/AppGroup"
storage="$(find "$root" -maxdepth 2 -type d -name 'File Provider Storage' | while read -r d; do
  id="$(/usr/libexec/PlistBuddy -c 'Print :MCMMetadataIdentifier' "$(dirname "$d")/.com.apple.mobile_container_manager.metadata.plist" 2>/dev/null || true)"
  if [ "$id" = group.com.apple.FileProvider.LocalStorage ]; then echo "$d"; fi; done)"
echo "storage: $storage"
cp "$work/sample-book.epub" "$work/shared-book.epub" "$storage/"

cd "$here"; xcodegen generate -q
xcodebuild build-for-testing -project E2E.xcodeproj -scheme UITests -destination "id=$udid" -derivedDataPath "$work/dd" -quiet
rm -rf /tmp/ko-e2e
t() {
  echo "################ $1"
  if xcodebuild test-without-building -project E2E.xcodeproj -scheme UITests -destination "id=$udid" \
      -derivedDataPath "$work/dd" -only-testing:"UITests/ImportTests/$1" > "$work/$1.txt" 2>&1; then echo "RESULT $1 passed"
  else echo "RESULT $1 FAILED"; grep -E "error:|Assertion|identifier:|label:" "$work/$1.txt" | cut -c1-220 | head -150; fi
}
t testFolderVisible
cat > "$docs/patches/2-ci.lua" <<'L'
local Device = require("device")
local UIManager = require("ui/uimanager")
UIManager:scheduleIn(3, function()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then ReaderUI.instance:onClose(); ReaderUI:showFileManager() end
end)
UIManager:scheduleIn(6, function() require("apps/filemanager/filemanager").instance:onShowPlusMenu() end)
UIManager:scheduleIn(14, function()
    local fm = require("apps/filemanager/filemanager").instance
    if fm.plus_dialog then UIManager:close(fm.plus_dialog) end
    Device.importFile(fm.file_chooser.path)
end)
L
t testImportButton
ls -la "$docs" | grep -i book || echo "RESULT import: no file"
cmp "$work/sample-book.epub" "$docs/sample-book.epub" && echo "RESULT import: file is intact"
tail -c 1500 "$docs/crash.log"
rm "$docs/patches/2-ci.lua"
xcrun simctl terminate "$udid" rocks.koreader.ios 2>/dev/null || true
t testOpenIn
ls -la "$docs" | grep -i book || true
cmp "$work/shared-book.epub" "$docs/shared-book.epub" && echo "RESULT open-in: file is intact"
grep -a "opening file" "$docs/crash.log" | tail -2 || true
tail -c 1500 "$docs/crash.log"
# Режим просмотра PDF и DjVu: лента по умолчанию и переключение на одну страницу
python3 "$here/make_pdf.py" "$docs/pages.pdf"
cat > "$docs/patches/2-ci.lua" <<'L'
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
UIManager:scheduleIn(3, function()
    require("apps/reader/readerui"):showReader(DataStorage:getDataDir() .. "/pages.pdf")
end)
L
xcrun simctl terminate "$udid" rocks.koreader.ios 2>/dev/null || true
t testViewMode
rm "$docs/patches/2-ci.lua"
# Ошибка при запуске должна быть видна на экране
bundle="$(xcrun simctl get_app_container "$udid" rocks.koreader.ios app)"
xcrun simctl terminate "$udid" rocks.koreader.ios 2>/dev/null || true
cp "$bundle/app/reader.lua" "$work/reader.lua"
printf 'local function check()\n    error("test error")\nend\ncheck()\n' > "$bundle/app/reader.lua"
t testErrorScreen
cp "$work/reader.lua" "$bundle/app/reader.lua"
sleep 20
for f in "$HOME"/Library/Logs/DiagnosticReports/KOReader*; do
  if [ -f "$f" ]; then echo "--- $f"; python3 "$here/../ci/crash-summary.py" "$f"; fi
done
for f in /tmp/ko-e2e/*.png; do
  n="$(basename "$f" .png)"; sips -Z 620 -s format jpeg -s formatOptions 40 "$f" --out "$work/$n.jpg" >/dev/null
  echo; echo "JPEG-BEGIN $n"; base64 -i "$work/$n.jpg" | fold -w 200; echo "JPEG-END $n"
done
