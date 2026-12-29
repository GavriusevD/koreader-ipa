#!/bin/bash
# То же, что сцены Page browser в run.sh, но в эмуляторе KOReader на Linux.
# Картинки страниц считаются в самом приложении, как на iOS. usage: linux.sh КАТАЛОГ_KOREADER
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
app="$(cd "$1" && pwd)"; out="$PWD/linux-out"; mkdir -p "$out"
export KO_HOME="$out/home"; rm -rf "$KO_HOME"; mkdir -p "$KO_HOME/patches"
export EMULATE_READER_W=1206 EMULATE_READER_H=2334 EMULATE_READER_DPI=460 SDL_RENDER_DRIVER=software LC_ALL=C.UTF-8
module="$app/frontend/apps/reader/modules/readerthumbnail.lua"
sed -i 's/^local can_fork = .*/local can_fork = false/' "$module"; grep -n "^local can_fork" "$module"
cat > "$KO_HOME/patches/2-a-inline.lua" <<'L'
-- как в base/ffi/util.lua для iOS
local ffi = require("ffi")
local C = ffi.C
local ffiutil = require("ffi/util")
ffi.cdef[[ int mkstemp(char *); int unlink(const char *); ]]
ffiutil.runInSubProcess = function(func, with_pipe)
    local child, parent
    if with_pipe then
        local name = ffi.new("char[?]", 64, "/tmp/koreader-pipeXXXXXX")
        child = C.mkstemp(name)
        parent = C.open(name, 0)
        C.unlink(name)
    end
    local ok, err = xpcall(function() func(C.getpid(), child) end, debug.traceback)
    if not ok then print("error in inline 'subprocess' (iOS):", err) end
    if child then C.close(child) end
    return tonumber(C.getpid()), parent
end
L
cp "$here/scan.djvu" "$KO_HOME/pages.djvu"; cp "$2" "$KO_HOME/long-book.epub"
scene() {
  local name="$1" file="$2" mode="$3" log result=FAILED
  rm -rf "$KO_HOME/${file%.*}.sdr"
  sed -e "s/@NAME@/$name/" -e "s/@FILE@/$file/" -e "s/@MODE@/$mode/" "$here/page_browser.lua" > "$KO_HOME/patches/2-ci.lua"
  (cd "$app" && exec timeout 200 xvfb-run -a -s "-screen 0 1300x2500x24" ./luajit reader.lua) > "$out/$name.log" 2>&1 &
  for _ in $(seq 1 40); do
    sleep 4
    if grep -aq "^CI $name: \(done\|FAILED\)" "$out/$name.log"; then break; fi
  done
  echo "################ $name"
  log="$(grep -a -A12 "^CI \|error in inline\|stack traceback" "$out/$name.log" | cut -c1-260 | head -70)"
  echo "$log"
  if ! grep -aq "^CI $name: done" "$out/$name.log"; then tail -30 "$out/$name.log" | cut -c1-250; fi
  { pgrep -f "luajit reader.lua" || true; } | while read -r pid; do ps -o rss= -p "$pid" || true; done | sort -n | tail -1 | awk '{printf "memory: %.0f MB\n", $1 / 1024}'
  case "$log" in
    *FAILED*|*CHANGED*|*WRONG*) ;;
    *"as it was"*OK*"$name: done"*) result=passed;;
  esac
  echo "RESULT $name: $result"
  pkill -f "luajit reader.lua" || true; sleep 1
}
scene djvu-scroll pages.djvu scroll
scene djvu-page pages.djvu page
scene epub-page long-book.epub page
scene epub-scroll long-book.epub scroll
cp "$module" "$out/new.lua"; cp "$3" "$module"
stat="$app/plugins/statistics.koplugin/main.lua"; cp "$stat" "$out/new-stat.lua"; cp "$4" "$stat"
# прежняя сборка: сначала как есть (должна упасть), потом с файлом исправления
scene installed-djvu pages.djvu page
sed 's/^if os.getenv("KO_IOS").*//' "$here/2-page-browser.lua" > "$KO_HOME/patches/2-page-browser.lua"
scene fixed-djvu-scroll pages.djvu scroll
scene fixed-djvu-page pages.djvu page
scene fixed-epub-page long-book.epub page
scene fixed-epub-scroll long-book.epub scroll
# новая сборка вместе с оставшимся файлом исправления
cp "$out/new.lua" "$module"; cp "$out/new-stat.lua" "$stat"
scene new-with-file pages.djvu page
for f in "$KO_HOME"/ci-*.png; do
  n="$(basename "$f" .png)"; convert "$f" -resize x620 -quality 60 "$out/$n.jpg"
  echo; echo "JPEG-BEGIN $n"; base64 -w 200 "$out/$n.jpg"; echo "JPEG-END $n"
done
