#!/bin/bash
# Проходит в симуляторе путь «положить книгу в KOReader». usage: e2e/run.sh KOReader.app
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
newest="$(find /Applications -maxdepth 1 -name 'Xcode_26*.app' | sort -V | tail -1)"
export DEVELOPER_DIR="$newest/Contents/Developer"
xcodebuild -version
work="$(mktemp -d)"; app="$work/KOReader.app"; cp -R "$1" "$app"
bundle_id=rocks.koreader.ios
while IFS= read -r -d '' f; do
  case "$(file -b "$f")" in "Mach-O 64-bit"*)
    vtool -set-build-version 7 15.0 26.0 -replace -output "$f.sim" "$f" 2>/dev/null; mv "$f.sim" "$f"; chmod +x "$f";;
  esac
done < <(find "$app" -type f -print0)
plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$app/Info.plist"
plutil -replace DTPlatformName -string iphonesimulator "$app/Info.plist"
find "$app" -type f \( -name '*.dylib' -o -perm -100 \) -print0 | xargs -0 -n1 codesign -f -s - 2>/dev/null || true
# то же приложение без описаний форматов, для сравнения
before="$work/before/KOReader.app"; mkdir "$work/before"; cp -R "$app" "$before"
plutil -remove UTImportedTypeDeclarations "$before/Info.plist" || true
codesign -f -s - "$app" "$before" 2>/dev/null

xcrun simctl list devices available -j > "$work/devices.json"
udid="$(python3 - "$work/devices.json" <<'P'
import json, sys
d = json.load(open(sys.argv[1]))["devices"]
r = sorted((k for k in d if "SimRuntime.iOS-26" in k and d[k]), key=lambda k: [int(x) for x in k.split("iOS-")[1].split("-")])[-1]
print(next(x for x in d[r] if x["name"].startswith("iPhone"))["udid"])
P
)"
sim() { local cmd="$1"; shift; xcrun simctl "$cmd" "$udid" "$@"; }
sim boot 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >/dev/null

# Книги в «На iPhone»
sim launch com.apple.DocumentsApp >/dev/null; sleep 15
sim terminate com.apple.DocumentsApp || true
root="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Containers/Shared/AppGroup"
storage="$(find "$root" -maxdepth 2 -type d -name 'File Provider Storage' | while read -r d; do
  id="$(/usr/libexec/PlistBuddy -c 'Print :MCMMetadataIdentifier' "$(dirname "$d")/.com.apple.mobile_container_manager.metadata.plist" 2>/dev/null || true)"
  if [ "$id" = group.com.apple.FileProvider.LocalStorage ]; then echo "$d"; fi; done)"
python3 - "$work" <<'P'
import sys, zipfile
for name, title in (("sample-book", "Sample book"), ("shared-book", "Shared book")):
    with zipfile.ZipFile(f"{sys.argv[1]}/{name}.epub", "w") as z:
        z.writestr("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("c.opf", f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="i"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:language>en</dc:language><dc:identifier id="i">{name}</dc:identifier></metadata><manifest><item id="t" href="t.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="t"/></spine></package>')
        z.writestr("t.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body><h1>{title}</h1>' + f"<p>This is the {title.lower()}. </p>" * 40 + "</body></html>")
P
cp "$here/scan.djvu" "$work/shared-scan.djvu"
python3 "$here/make_epub.py" "$work/long-book.epub"
cp "$work/sample-book.epub" "$work/shared-book.epub" "$work/shared-scan.djvu" "$storage/"

cd "$here"; xcodegen generate -q
xcodebuild build-for-testing -project E2E.xcodeproj -scheme UITests -destination "id=$udid" -derivedDataPath "$work/dd" -quiet
rm -rf /tmp/ko-e2e
t() {
  echo "################ $1"
  if xcodebuild test-without-building -project E2E.xcodeproj -scheme UITests -destination "id=$udid" \
      -derivedDataPath "$work/dd" -only-testing:"UITests/ImportTests/$1" > "$work/$1.txt" 2>&1; then echo "RESULT $1 passed"
  else echo "RESULT $1 FAILED"; grep -E "error:|Assertion" "$work/$1.txt" | cut -c1-260 | head -20; fi
  grep "label: " "$work/$1.txt" | cut -c1-200 | head -12 || true
}

if [ -z "${VIEW_ONLY:-}" ]; then
  sim install "$before"
  t testDjvuBefore
  cat /tmp/ko-e2e/before.txt || true
fi
sim uninstall "$bundle_id" || true

sim install "$app"
docs="$(sim get_app_container "$bundle_id" data)/Documents"
mkdir -p "$docs/patches"
# SDL собран для устройства: в симуляторе рисуем через OpenGL ES
cat > "$docs/patches/1-ci.lua" <<'L'
local ffi = require("ffi")
ffi.cdef[[int ci_set_hint(const char *, const char *) __asm__("SDL_SetHint");]]
ffi.C.ci_set_hint("SDL_RENDER_DRIVER", "opengles2")
L
# Первый запуск: приложение создаёт свои файлы и показывает справку
sim launch "$bundle_id" >/dev/null; sleep 25
sim terminate "$bundle_id" || true
if [ -z "${VIEW_ONLY:-}" ]; then
t testFolderVisible

# Page browser: после него книга должна остаться как была
scene() {
  local name="$1" file="$2" mode="$3" log result=FAILED
  rm -rf "$docs/${file%.*}.sdr"
  sed -e "s/@NAME@/$name/" -e "s/@FILE@/$file/" -e "s/@MODE@/$mode/" "$here/page_browser.lua" > "$docs/patches/2-ci.lua"
  sim launch "$bundle_id" >/dev/null
  for _ in $(seq 1 40); do
    sleep 5
    if grep -aq "^CI $name: \(done\|FAILED\)" "$docs/crash.log"; then break; fi
  done
  echo "################ page browser: $name"
  log="$(grep -a -A12 "^CI \|error in inline\|failed to run" "$docs/crash.log" | cut -c1-260 | head -70)"
  echo "$log"
  { pgrep -f '/KOReader\.app/KOReader' || true; } | while read -r pid; do ps -o rss= -p "$pid" || true; done | awk '{printf "memory: %.0f MB\n", $1 / 1024}'
  case "$log" in
    *FAILED*|*CHANGED*|*WRONG*|*"failed to run"*) ;;
    *"as it was"*OK*"$name: done"*) result=passed;;
  esac
  echo "RESULT page browser, $name: $result"
  sim terminate "$bundle_id" 2>/dev/null || true
  for f in "$docs"/ci-"$name"-*.png; do if [ -f "$f" ]; then mv "$f" "/tmp/ko-e2e/7-$(basename "$f" | sed 's/^ci-//')"; fi; done
  rm "$docs/patches/2-ci.lua"
}
cp "$here/scan.djvu" "$docs/pages.djvu"; cp "$work/long-book.epub" "$docs/long-book.epub"
scene djvu-scroll pages.djvu scroll
scene djvu-page pages.djvu page
scene epub-page long-book.epub page
scene epub-scroll long-book.epub scroll
# Для сравнения. Прежние миниатюры, потом прежняя сборка целиком: она должна упасть,
# а с файлом исправления 2-page-browser.lua работать
bundle="$(sim get_app_container "$bundle_id" app)/app"
thumbnails="$bundle/frontend/apps/reader/modules/readerthumbnail.lua"
statistics="$bundle/plugins/statistics.koplugin/main.lua"
cp "$thumbnails" "$work/thumbnails.new"; cp "$statistics" "$work/statistics.new"
git -C "$here/../koreader" show HEAD:frontend/apps/reader/modules/readerthumbnail.lua > "$thumbnails"
scene old-thumbnails pages.djvu page
git -C "$here/../koreader" show HEAD:plugins/statistics.koplugin/main.lua > "$statistics"
scene installed pages.djvu page
cp "$here/2-page-browser.lua" "$docs/patches/2-page-browser.lua"
scene fixed-djvu pages.djvu page
scene fixed-epub long-book.epub scroll
cp "$work/thumbnails.new" "$thumbnails"; cp "$work/statistics.new" "$statistics"
scene new-with-file long-book.epub page
rm "$docs/patches/2-page-browser.lua"
rm -rf "$docs"/pages.djvu "$docs"/long-book.epub "$docs"/*.sdr

# Справку закрываем, дальше всё нажатиями
cat > "$docs/patches/2-ci.lua" <<'L'
local UIManager = require("ui/uimanager")
UIManager:scheduleIn(3, function()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then ReaderUI.instance:onClose(); ReaderUI:showFileManager() end
end)
L
t testImportButton
cmp "$work/sample-book.epub" "$docs/sample-book.epub" && echo "RESULT import: file is intact"
rm "$docs/patches/2-ci.lua"
sim terminate "$bundle_id" 2>/dev/null || true

t testOpenIn
cmp "$work/shared-book.epub" "$docs/shared-book.epub" && echo "RESULT open-in: file is intact"
t testOpenInDjvu
cmp "$work/shared-scan.djvu" "$docs/shared-scan.djvu" && echo "RESULT open-in djvu: file is intact"
t testResume
grep -a "opening file" "$docs/crash.log" | sed 's/.*Documents/Documents/' | tail -4 || true
tail -c 700 "$docs/crash.log"; echo
sim terminate "$bundle_id" 2>/dev/null || true
fi

# Режим просмотра DjVu: лента по умолчанию и переключение на одну страницу
cp "$here/scan.djvu" "$docs/pages.djvu"
cat > "$docs/patches/2-ci.lua" <<'L'
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
UIManager:scheduleIn(3, function()
    require("apps/reader/readerui"):showReader(DataStorage:getDataDir() .. "/pages.djvu")
end)
local function report()
    local ui = require("apps/reader/readerui").instance
    local a = ui.view.page_area
    print(string.format("CI free memory: %s, page cache: %.0f MB, zoom %s %.4f, page area x=%.1f y=%.1f w=%.1f h=%.1f",
        tostring(require("util").calcFreeMem()), require("document/doccache").size / 1024 / 1024,
        ui.zooming.zoom_mode, ui.view.state.zoom, a.x, a.y, a.w, a.h))
end
UIManager:scheduleIn(8, function() local ok, err = pcall(report); if not ok then print("CI report failed", err) end end)
L
t testViewMode
grep -a "^CI " "$docs/crash.log" || true
if [ -z "${VIEW_ONLY:-}" ]; then
  # то же с большим кешем, как на телефоне
  sim terminate "$bundle_id" 2>/dev/null || true
  mkdir "$work/small"; mv /tmp/ko-e2e/4-*.png "$work/small/"
  rm -rf "$docs"/pages.sdr
  printf 'return {\n    ["DGLOBAL_CACHE_SIZE_MINIMUM"] = 268435456,\n}\n' > "$docs/defaults.custom.lua"
  t testViewMode
  grep -a "^CI " "$docs/crash.log" || true
  for f in /tmp/ko-e2e/4-*.png; do mv "$f" "${f%.png}-bigcache.png"; done
  mv "$work"/small/*.png /tmp/ko-e2e/
fi
rm "$docs/patches/2-ci.lua"
sim terminate "$bundle_id" 2>/dev/null || true

# Ошибка при запуске должна быть видна на экране
bundle="$(sim get_app_container "$bundle_id" app)"
printf 'local function check()\n    error("test error")\nend\ncheck()\n' > "$bundle/app/reader.lua"
t testErrorScreen

sleep 15
for f in "$HOME"/Library/Logs/DiagnosticReports/KOReader*; do
  if [ -f "$f" ]; then echo "--- $f"; python3 "$here/../ci/crash-summary.py" "$f"; fi
done
for f in /tmp/ko-e2e/*.png; do
  n="${VIEW_ONLY:-}$(basename "$f" .png)"; sips -Z 620 -s format jpeg -s formatOptions 40 "$f" --out "$work/$n.jpg" >/dev/null
  echo; echo "JPEG-BEGIN $n"; base64 -i "$work/$n.jpg" | fold -w 200; echo "JPEG-END $n"
done
