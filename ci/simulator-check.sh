#!/bin/bash
# Запускает собранное для iPhone приложение в симуляторе и проверяет,
# что на экране появился интерфейс, а не чёрный фон.
#
#   ci/simulator-check.sh путь/к/KOReader.app метка
#
# Библиотеки намеренно убраны из рабочего каталога приложения. На iPhone
# с Ad Hoc- или Enterprise-подписью относительный путь libs/... запрещён,
# симулятор сам такого запрета не воспроизводит.
#
# Рисование идёт через OpenGL ES: SDL собран для устройства, и его вариант
# для Metal роняет симулятор (константы выровнены на 4 байта вместо 256).
set -euo pipefail

if [ -z "${DEVELOPER_DIR:-}" ]; then
  newest="$(find /Applications -maxdepth 1 -name 'Xcode_*.app' | sort -V | tail -1)"
  export DEVELOPER_DIR="$newest/Contents/Developer"
fi

here="$(cd "$(dirname "$0")" && pwd)"
src="$1"
label="$2"
work="$(mktemp -d)"
app="$work/KOReader.app"
bin="$app/KOReader"
cp -R "$src" "$app"

# Программы для устройства симулятор не принимает: меняем платформу на iOS Simulator (7).
while IFS= read -r -d '' f; do
  case "$(file -b "$f")" in
    "Mach-O 64-bit"*)
      vtool -set-build-version 7 15.0 26.0 -replace -output "$f.sim" "$f" 2>/dev/null
      mv "$f.sim" "$f"
      chmod +x "$f"
      ;;
  esac
done < <(find "$app" -type f -print0)
plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$app/Info.plist"
plutil -replace DTPlatformName -string iphonesimulator "$app/Info.plist"

mkdir "$app/x"
mv "$app/app/libs" "$app/x/libs"
rpaths="$(otool -l "$bin" | grep -A2 LC_RPATH | sed -n 's/^ *path \(.*\) (offset.*/\1/p')"
install_name_tool -rpath @executable_path/app/libs @executable_path/x/libs "$bin" 2>/dev/null
if grep -qx '@executable_path/app' <<<"$rpaths"; then
  install_name_tool -rpath @executable_path/app @executable_path/x "$bin" 2>/dev/null
fi

find "$app" -type f \( -name '*.dylib' -o -perm -100 \) -print0 | xargs -0 -n1 codesign -f -s - 2>/dev/null || true
codesign -f -s - "$app" 2>/dev/null

# Самая новая iOS из установленных
xcrun simctl list devices available -j > "$work/devices.json"
pick="$(python3 - "$work/devices.json" <<'P'
import json, sys
devices = json.load(open(sys.argv[1]))["devices"]
runtimes = sorted((r for r in devices if "SimRuntime.iOS-" in r and devices[r]),
                  key=lambda r: [int(x) for x in r.split("iOS-")[1].split("-")])
phone = next(d for d in devices[runtimes[-1]] if d["name"].startswith("iPhone"))
print(phone["udid"], phone["name"].replace(" ", "_"), runtimes[-1].split(".")[-1])
P
)"
read -r udid device runtime <<<"$pick"
echo "[$label] $device, $runtime"
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >/dev/null

xcrun simctl uninstall "$udid" rocks.koreader.ios 2>/dev/null || true
xcrun simctl install "$udid" "$app"
# Без --console-pty: simctl иногда закрывает вместе с терминалом и само приложение.
SIMCTL_CHILD_SDL_RENDER_DRIVER=opengles2 xcrun simctl launch "$udid" rocks.koreader.ios > "$work/console.txt" 2>&1

# Без этой проверки домашний экран после падения сошёл бы за интерфейс.
# Программы симулятора видны среди обычных процессов Mac.
running() { pgrep -f '/KOReader\.app/KOReader' >/dev/null; }

result=black
for _ in $(seq 1 24); do
  sleep 5
  if ! running; then result=crashed; break; fi
  xcrun simctl io "$udid" screenshot "$work/shot.png" >/dev/null 2>&1 || continue
  sips -Z 120 -s format bmp "$work/shot.png" --out "$work/shot.bmp" >/dev/null
  light="$(python3 - "$work/shot.bmp" <<'P'
import sys
b = open(sys.argv[1], "rb").read()
start, bits = int.from_bytes(b[10:14], "little"), int.from_bytes(b[28:30], "little")
px = b[start:]
step = bits // 8
vals = [sum(px[i:i + 3]) / 3 for i in range(0, len(px) - step, step)]
print(int(sum(vals) / len(vals)))
P
)"
  if [ "$light" -gt 120 ]; then
    sleep 15
    if running; then result=visible; else result=crashed; fi
    xcrun simctl io "$udid" screenshot "$work/shot.png" >/dev/null 2>&1
    break
  fi
done

data="$(xcrun simctl get_app_container "$udid" rocks.koreader.ios data)"
log="$data/Documents/crash.log"
[ -s "$log" ] || log="$work/console.txt"
xcrun simctl terminate "$udid" rocks.koreader.ios 2>/dev/null || true
echo "--- [$label] журнал, начало"; head -c 4500 "$log"; echo
echo "--- [$label] журнал, конец"; tail -c 2500 "$log"; echo
reports="$HOME/Library/Logs/DiagnosticReports"
if [ "$result" = crashed ]; then
  echo "--- [$label] системный журнал"
  xcrun simctl spawn "$udid" log show --style compact --last 3m \
    --predicate 'eventMessage CONTAINS[c] "koreader" AND (process IN {"SpringBoard", "runningboardd", "launchd_sim", "installd", "installcoordinationd", "assertiond"} OR subsystem == "com.apple.launchservices")' 2>/dev/null |
    grep -i "terminat\|exit\|kill\|crash\|death\|died\|signal\|invalidat" | cut -c1-420 | tail -40 || true
  # Система пишет отчёт о падении не сразу
  for _ in $(seq 1 12); do
    if compgen -G "$reports/KOReader*" >/dev/null; then break; fi
    sleep 5
  done
fi
for f in "$reports"/KOReader*; do
  if [ -f "$f" ]; then echo "--- [$label] $f"; python3 "$here/crash-summary.py" "$f"; mv "$f" "$work/"; fi
done
if [ -n "${SHOW_SCREENSHOT:-}" ]; then
  sips -Z 760 -s format jpeg -s formatOptions 45 "$work/shot.png" --out "$work/shot.jpg" >/dev/null
  echo "JPEG-BEGIN $label"; base64 -i "$work/shot.jpg" | fold -w 200; echo "JPEG-END $label"
fi

if grep -q 'failed to run lua chunk' "$log"; then result=lua-error; fi
echo "RESULT [$label] $result"
[ "$result" = visible ]
