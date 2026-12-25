#!/bin/bash
# shellcheck disable=SC2016  # the JavaScript passed to js() is meant to stay unexpanded
# EXPERIMENTAL: first run on a Mac 2026-12-24 (0.8.0b6, a colleague's Mac); keep the full output of each try.
# Azimuth installer for macOS: installs the tested 3D Slicer, the newest Azimuth release,
# DentalSegmentator and Azimuth's Python packages, and an Azimuth app in ~/Applications.
#
# Run (no administrator password needed; safe to run again: what is already there is kept):
#   bash install.sh
# In one line, from the public copy:
#   curl -fsSL https://raw.githubusercontent.com/Jason920092/Azimuth-releases/main/install.sh | bash
#
# Where it looks for the release (the three assets tools/build_release.py makes):
#   1. Jason920092/Azimuth-releases (public; no token)
#   2. Jason920092/Azimuth (private): asks once for a read-only fine-grained token, kept in
#      ~/.azimuth/update.json (readable by this user only), where the in-app update reads it.
#
# What goes where (the layout of azimuth/apps/update.py; its install root on a Mac):
#   ~/Applications/3D Slicer <x.y.z>/Slicer.app   the Slicer the release was tested on, by Slicer's
#                                                 official installer (https://download.slicer.org/install.sh)
#   ~/.local/share/Azimuth/                       current.txt, previous.txt, versions/<v>/
#   ~/Applications/Azimuth.app                    opens versions/<current.txt> in that Slicer
#
# On a Mac: AI segmentation runs with ONNX Runtime on the processor (slower than a graphics card), or
# thresholds are used, as chosen; PyTorch cannot be installed in Slicer's Intel Python; the PDF
# report needs a PDF engine the Windows package bundles (the HTML report works). Azimuth is tested
# on Windows only.
#
# Environment overrides (all optional):
#   AZIMUTH_REPO            only this repository (owner/name), instead of the two above
#   AZIMUTH_TOKEN           token to use (not saved), instead of asking
#   AZIMUTH_PRERELEASE      1: take the newest pre-release (beta) even when a stable one exists
#   AZIMUTH_NO_SEGMENTATOR  1: skip DentalSegmentator (install later from the Extensions Manager)
#   AZIMUTH_SEG_CHOICE      how this computer segments: threshold, onnx, pytorch or keep (as chosen before);
#                           not set: as chosen before, or asks
#   AZIMUTH_SEG             0: do not ask and set nothing up now; 1: onnx (its older name)
#   AZIMUTH_SEG_RUNTIME     onnx-coreml (or another of AzimuthLib/segruntime.py's RUNTIMES): for testing
#
# Everything is inside main(), called on the last line, so a cut-off download runs nothing.

set -eu

PUBLIC_REPO="Jason920092/Azimuth-releases"
PRIVATE_REPO="Jason920092/Azimuth"
API="https://api.github.com"
SLICER_INSTALLER="https://download.slicer.org/install.sh"
ROOT="$HOME/.local/share/Azimuth"
SETTINGS="$HOME/.azimuth/update.json"
APPS="$HOME/Applications"

say() { printf '\033[36m==> %s\033[0m\n' "$1"; }
note() { printf '    %s\n' "$1"; }
warn() { printf '\033[33m注意：%s\033[0m\n' "$1" >&2; }
fail() { printf '\n\033[31m安裝沒有完成：%s\n已安裝的部分會保留；問題排除後再執行一次即可。\033[0m\n' "$1" >&2; exit 1; }

# JSON with the JavaScript that comes with macOS (no jq or Python needed).
# js SCRIPT FILE [ARG...]: SCRIPT sees `data` (FILE parsed) and `args`; what it returns is printed.
js() {
  local script="$1"; shift
  /usr/bin/osascript -l JavaScript - "$@" <<EOF
ObjC.import('Foundation');
function run(argv) {
  const text = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null);
  const data = text.isNil() ? null : JSON.parse(text.js);
  const args = argv.slice(1);
  ${script}
}
EOF
}

gh_get() {  # gh_get URL OUT [TOKEN]: HTTP status on stdout
  local h=(-H "Accept: application/vnd.github+json" -H "User-Agent: azimuth-installer" -H "X-GitHub-Api-Version: 2022-11-28")
  if [ -n "${3:-}" ]; then h+=(-H "Authorization: Bearer $3"); fi
  curl -sS -o "$2" -w '%{http_code}' "${h[@]}" "$1" || echo 000
}

# The newest installable release: "version<TAB>prerelease<TAB>json-asset-id" or nothing.
pick_release() {
  js '
    const key = v => { const m = /^(\d+)\.(\d+)\.(\d+)(?:(a|b|rc)(\d+))?$/.exec(v); if (!m) return null;
      const s = {a: 0, b: 1, rc: 2}[m[4]]; return [+m[1], +m[2], +m[3], s === undefined ? 3 : s, +(m[5] || 0)]; };
    const cmp = (x, y) => { for (let i = 0; i < 5; i++) if (x[i] !== y[i]) return x[i] - y[i]; return 0; };
    const ok = (Array.isArray(data) ? data : []).filter(r => !r.draft).map(r => {
      const v = String(r.tag_name).replace(/^v/, ""), k = key(v);
      const info = (r.assets || []).find(a => a.name === `Azimuth-${v}.json`);
      return k && info ? {v, k, pre: !!r.prerelease} : null; }).filter(Boolean);
    const stable = ok.filter(r => !r.pre);
    const pool = stable.length && args[0] !== "1" ? stable : ok;
    pool.sort((x, y) => cmp(y.k, x.k));
    return pool.length ? `${pool[0].v}\t${pool[0].pre ? 1 : 0}` : "";
  ' "$1" "${AZIMUTH_PRERELEASE:-0}"
}

# asset_field RELEASES-FILE VERSION NAME FIELD (url | browser_download_url | size)
asset_field() {
  js '
    const r = data.find(r => String(r.tag_name).replace(/^v/, "") === args[0]);
    const a = r && (r.assets || []).find(a => a.name === args[1]);
    return a ? String(a[args[2]]) : "";
  ' "$1" "$2" "$3" "$4"
}

file_size() { if [ -f "$1" ]; then wc -c <"$1" | tr -d ' '; else echo 0; fi; }
mb() { echo $(( ($1 + 524288) / 1048576 )); }

# fetch_resumable MODE URL OUT SIZE [CURL-ARG...]: download URL to OUT, carrying on from what OUT
# already holds when the connection drops (also from an earlier run), with a progress bar on a
# terminal. MODE range: an HTTP Range request (GitHub); MODE offset: ?offset=N (Slicer's download
# server, a Girder server). SIZE: the expected bytes (0: unknown). Messages go to stderr (callers
# print results on stdout). Returns 1 when it gave up; OUT keeps what was fetched, for the next run.
FETCH_TRIES=8
FETCH_WAIT=5
FETCH_PROTO='=https'  # tests/test_installer.py: a local http server
fetch_resumable() {
  local mode="$1" url="$2" out="$3" size="$4" try=0 have u
  shift 4
  local progress=(-sS); if [ -t 2 ] && [ "$size" -gt 1048576 ]; then progress=(--progress-bar); fi
  : >>"$out"
  while :; do
    have="$(file_size "$out")"
    if [ "$size" -gt 0 ] && [ "$have" -gt "$size" ]; then : >"$out"; have=0; fi  # resume not honoured
    if [ "$size" -gt 0 ] && [ "$have" -eq "$size" ]; then return 0; fi
    u="$url"; local resume=()
    if [ "$have" -gt 0 ]; then
      case "$mode" in
        offset) case "$url" in *\?*) u="$url&offset=$have" ;; *) u="$url?offset=$have" ;; esac ;;
        *) resume=(-H "Range: bytes=$have-") ;;
      esac
    fi
    # ${a[@]+"${a[@]}"}: an empty array is "unbound" under set -u in macOS's bash 3.2
    if curl -fL --proto "$FETCH_PROTO" --connect-timeout 30 --speed-limit 1024 --speed-time 60 \
        "${progress[@]}" "$@" ${resume[@]+"${resume[@]}"} "$u" >>"$out"; then
      [ "$size" -gt 0 ] || return 0
      [ "$(file_size "$out")" -lt "$size" ] || continue  # complete (or too long: start over)
    fi
    try=$((try + 1))
    [ "$try" -lt "$FETCH_TRIES" ] || return 1
    have="$(file_size "$out")"
    if [ "$size" -gt 0 ]; then
      printf '    連線中斷，%s 秒後接著下載（已下載 %s／%s MB，第 %s 次重試）\n' "$FETCH_WAIT" "$(mb "$have")" "$(mb "$size")" "$try" >&2
    else
      printf '    連線中斷，%s 秒後再試（第 %s 次重試）\n' "$FETCH_WAIT" "$try" >&2
    fi
    sleep "$FETCH_WAIT"
  done
}

download_asset() {  # download_asset RELEASES VERSION NAME OUT TOKEN
  local url size
  size="$(asset_field "$1" "$2" "$3" size)"; case "$size" in ''|*[!0-9]*) size=0 ;; esac
  if [ -n "$5" ]; then
    # API URL with the token; curl does not send it on to GitHub's file storage (another host)
    url="$(asset_field "$1" "$2" "$3" url)"
    [ -n "$url" ] || fail "發行版本缺少 $3"
    fetch_resumable range "$url" "$4" "$size" -H "Accept: application/octet-stream" \
      -H "User-Agent: azimuth-installer" -H "Authorization: Bearer $5" \
      || fail "下載 $3 沒有完成（網路不穩）；再執行一次安裝程式會接著下載"
  else
    url="$(asset_field "$1" "$2" "$3" browser_download_url)"
    [ -n "$url" ] || fail "發行版本缺少 $3"
    fetch_resumable range "$url" "$4" "$size" -H "User-Agent: azimuth-installer" \
      || fail "下載 $3 沒有完成（網路不穩）；再執行一次安裝程式會接著下載"
  fi
}

sha256() { /usr/bin/shasum -a 256 "$1" | cut -d' ' -f1; }
sha512() { /usr/bin/shasum -a 512 "$1" | cut -d' ' -f1; }

saved_token() {
  [ -f "$SETTINGS" ] || return 0
  js 'return data && data.token ? data.token : "";' "$SETTINGS"
}

ask_token() {
  {
    printf '\n\033[33m第一次安裝要貼一組 Azimuth 的 token（之後開啟 Azimuth 檢查更新也用它）。\033[0m\n'
    printf '  token 請向提供 Azimuth 給你的人索取。\n'
    printf '  （repo 擁有者自己產生：GitHub → Settings → Developer settings → Fine-grained tokens，只選 %s，Contents 選 Read-only）\n\n' "$PRIVATE_REPO"
    printf '貼上 token（畫面不會顯示）：'
  } >/dev/tty
  local t
  IFS= read -rs t </dev/tty
  printf '\n' >/dev/tty
  printf '%s' "$t" | tr -d '[:space:]'
}

save_token() {
  mkdir -p "$(dirname "$SETTINGS")"
  (umask 077; printf '{"token": "%s"}' "$1" >"$SETTINGS")
  chmod 600 "$SETTINGS"
}

# ------------------------------------------------------------------ install the package (update.py install)
# 0.8.0b4 and earlier kept the cases in versions/<v>/cases (azimuth/model/caselocation.py)
move_cases_out() {  # move_cases_out VERSION-DIR: fails when one cannot be moved
  local dest="$HOME/Azimuth Cases" item to k
  [ -d "$1/cases" ] || return 0
  mkdir -p "$dest" || return 1
  while IFS= read -r -d '' item; do
    to="$dest/$(basename "$item")"; k=2
    while [ -e "$to" ]; do to="$dest/$(basename "$item")-$k"; k=$((k + 1)); done
    mv "$item" "$to" || return 1
    note "病例已搬到 $to"
  done < <(find "$1/cases" -mindepth 1 -maxdepth 1 -print0)
}

CR="$(printf '\r')"
BOM="$(printf '\357\273\277')"

# check_manifest DIR: every file in DIR/MANIFEST.sha256 ("<sha256>  <path>" per line) is there and
# matches; else prints the first that does not and returns 1. Takes a list written on Windows too:
# CRLF line ends, a UTF-8 BOM, upper-case digests, no newline after the last line (0.8.0b6 and
# earlier were packaged on Windows with CRLF; tools/build_release.py now writes LF).
check_manifest() {
  local line digest rel n=0
  [ -f "$1/MANIFEST.sha256" ] || { printf '%s' MANIFEST.sha256; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="${line%"$CR"}"
    [ "$n" -gt 1 ] || line="${line#"$BOM"}"
    [ -n "$line" ] || continue
    digest="${line%%  *}"; rel="${line#*  }"
    case "$digest" in *[A-F]*) digest="$(printf '%s' "$digest" | tr 'A-F' 'a-f')" ;; esac
    if [ "$rel" = "$line" ] || [ ! -f "$1/$rel" ] || [ "$(sha256 "$1/$rel")" != "$digest" ]; then
      printf '%s' "$rel"; return 1
    fi
  done <"$1/MANIFEST.sha256"
  [ "$n" -gt 0 ] || { printf '%s' MANIFEST.sha256; return 1; }
}

install_package() {  # install_package ZIP VERSION
  local zip="$1" v="$2" versions="$ROOT/versions" partial unpack
  partial="$versions/$v.partial"
  unpack="$(mktemp -d)"
  rm -rf "$partial"; mkdir -p "$versions"
  /usr/bin/unzip -Z1 "$zip" | while IFS= read -r name; do
    case "$name" in Azimuth/*) ;; *) echo "安裝包結構不正確：$name" >&2; exit 1 ;; esac
    case "/$name/" in */../*) echo "安裝包含不安全的路徑：$name" >&2; exit 1 ;; esac
  done || { rm -rf "$unpack"; fail "安裝包結構不正確"; }
  /usr/bin/ditto -x -k "$zip" "$unpack" || { rm -rf "$unpack"; fail "解壓縮失敗"; }
  mv "$unpack/Azimuth" "$partial"; rm -rf "$unpack"
  say "驗證每個檔案"
  local bad
  bad="$(check_manifest "$partial")" || { rm -rf "$partial"; fail "安裝包檔案驗證失敗：$bad"; }
  local built; built="$(head -n1 "$partial/VERSION")"; built="${built%"$CR"}"; built="${built%%+*}"
  [ "$built" = "$v" ] || { rm -rf "$partial"; fail "安裝包內的版本 $built 與發行資訊 $v 不符"; }
  if [ -d "$versions/$v" ]; then
    move_cases_out "$versions/$v" || { rm -rf "$partial"; fail "$versions/$v 裡有病例搬不出來，未安裝"; }
  fi
  rm -rf "${versions:?}/$v"
  mv "$partial" "$versions/$v"
  local old=""
  [ -f "$ROOT/current.txt" ] && old="$(tr -d '[:space:]' <"$ROOT/current.txt")"
  if [ -n "$old" ] && [ "$old" != "$v" ]; then printf '%s\n' "$old" >"$ROOT/previous.txt"; fi
  printf '%s\n' "$v" >"$ROOT/current.txt.tmp" && mv -f "$ROOT/current.txt.tmp" "$ROOT/current.txt"
}

# ------------------------------------------------------------------ 3D Slicer (official installer)
# The official installer downloads Slicer (about 450 MB) in one go: a dropped connection starts it over.
# So the disk image is fetched here first, resumable, into the cache the official installer reuses when
# the SHA-512 matches (download_verified() in https://download.slicer.org/install.sh:
# ${XDG_CACHE_HOME:-~/.cache}/slicer-installer/Slicer-<version>-macosx.dmg). Its item lookup is the
# same as there. When anything here is not as expected, the official installer downloads it itself.
SLICER_DOWNLOAD="https://download.slicer.org/download"
SLICER_PACKAGES="https://slicer-packages.kitware.com/api/v1"

predownload_slicer() {  # predownload_slicer VERSION
  local redir id meta fields sha ver size cache part
  redir="$(curl -sS --proto '=https' --connect-timeout 30 --retry 3 -o /dev/null -w '%{redirect_url}' \
    "$SLICER_DOWNLOAD?os=macosx&stability=release&version=$1" 2>/dev/null || true)"
  case "$redir" in */bitstream/*) id="$(basename "$redir")" ;; *) return 0 ;; esac
  meta="$TMP_DIR/slicer-item.json"
  curl -fsS --proto '=https' --connect-timeout 30 --retry 3 -o "$meta" "$SLICER_PACKAGES/item/$id" 2>/dev/null || return 0
  fields="$(js '
    const f = k => String((data && data.meta && data.meta[k]) || (data && data[k]) || "");
    return [f("sha512").toLowerCase(), f("version"), f("size")].join("\t");
  ' "$meta")" || return 0
  sha="$(printf '%s' "$fields" | cut -f1)"; ver="$(printf '%s' "$fields" | cut -f2)"; size="$(printf '%s' "$fields" | cut -f3)"
  case "$sha" in *[!0-9a-f]*|'') return 0 ;; esac
  [ "${#sha}" -eq 128 ] && [ "$ver" = "$1" ] || return 0
  case "$size" in ''|*[!0-9]*) size=0 ;; esac
  cache="${XDG_CACHE_HOME:-$HOME/.cache}/slicer-installer"
  mkdir -p "$cache" 2>/dev/null || return 0
  cache="$cache/Slicer-$ver-macosx.dmg"; part="$cache.part"
  if [ -f "$cache" ] && [ "$(sha512 "$cache")" = "$sha" ]; then return 0; fi
  if [ "$size" -gt 0 ]; then
    say "下載 3D Slicer ${1}（約 $(mb "$size") MB；斷線會自動接著下載）" >&2
  else
    say "下載 3D Slicer ${1}（約 450 MB；斷線會自動接著下載）" >&2
  fi
  [ "$(file_size "$part")" -eq 0 ] || note "接著上次已下載的 $(mb "$(file_size "$part")") MB" >&2
  fetch_resumable offset "$SLICER_PACKAGES/item/$id/download" "$part" "$size" \
    || fail "3D Slicer 下載沒有完成（網路不穩）；再執行一次安裝程式會接著下載"
  if [ "$(sha512 "$part")" = "$sha" ]; then
    mv -f "$part" "$cache"
  else
    rm -f "$part"; warn "3D Slicer 下載檔的 SHA-512 不符，改由官方安裝程式重新下載。"
  fi
}

install_slicer() {  # install_slicer VERSION: prints the Slicer executable
  local dir="$APPS/3D Slicer $1" exe
  exe="$dir/Slicer.app/Contents/MacOS/Slicer"
  if [ -x "$exe" ]; then say "3D Slicer $1 已安裝" >&2; printf '%s' "$exe"; return; fi
  predownload_slicer "$1"
  say "安裝 3D Slicer ${1}（官方安裝程式，會核對 SHA-512）" >&2
  local script; script="$(mktemp)"
  curl -fsSL --retry 3 -o "$script" "$SLICER_INSTALLER" || fail "下載 Slicer 官方安裝程式失敗"
  SLICER_VERSION="$1" SLICER_INSTALL_DIR="$dir" SLICER_NONINTERACTIVE=1 SLICER_IF_EXISTING=reinstall \
    sh "$script" </dev/null >&2 || { rm -f "$script"; fail "3D Slicer 官方安裝程式失敗"; }
  rm -f "$script"
  [ -x "$exe" ] || fail "安裝後找不到 $exe"
  printf '%s' "$exe"
}

# ------------------------------------------------------------------ Azimuth's packages and DentalSegmentator
# BEGIN slicer-setup (the same Python in install.ps1; tests/test_installer.py checks they match)
read -r -d '' SETUP_PY <<'PYEOF' || true
"""Run by the Azimuth installer inside 3D Slicer (--no-main-window --exit-after-startup)."""
import json
import os
import sys

import slicer

app = os.environ["AZIMUTH_SETUP_APP"]
out = {}
try:
    sys.path.insert(0, os.path.join(app, "slicer", "Azimuth"))
    from AzimuthLib import deps

    out["deps"] = "ok" if deps.ensure_dependencies(prompt=False) else "failed"
except Exception as e:  # noqa: BLE001 - reported to the installer, which tells the clinician
    out["deps"] = f"failed: {e}"
if os.environ.get("AZIMUTH_SETUP_SEGMENTATOR", "1") == "1":
    try:
        em = slicer.app.extensionsManagerModel()
        em.interactive = False
        if em.isExtensionInstalled("DentalSegmentator"):
            out["segmentator"] = "already"
        else:
            em.updateExtensionsMetadataFromServer(True, True)
            ok = em.downloadAndInstallExtensionByName("DentalSegmentator", True, True)
            out["segmentator"] = "installed" if ok else "failed"
    except Exception as e:  # noqa: BLE001
        out["segmentator"] = f"failed: {e}"
with open(os.environ["AZIMUTH_SETUP_RESULT"], "w", encoding="utf-8") as f:
    json.dump(out, f)
PYEOF
# END slicer-setup

slicer_setup() {  # slicer_setup SLICER-EXE APP-DIR
  local seg=1; [ "${AZIMUTH_NO_SEGMENTATOR:-0}" = "1" ] && seg=0
  if [ "$seg" = 1 ]; then say "安裝 Azimuth 需要的 Python 套件與 DentalSegmentator 擴充"; else say "安裝 Azimuth 需要的 Python 套件"; fi
  note "第一次約需幾分鐘，畫面上不會有視窗。"
  local dir; dir="$(mktemp -d)"
  printf '%s\n' "$SETUP_PY" >"$dir/setup.py"
  AZIMUTH_SETUP_APP="$2" AZIMUTH_SETUP_RESULT="$dir/result.json" AZIMUTH_SETUP_SEGMENTATOR="$seg" \
    "$1" --no-splash --no-main-window --exit-after-startup --python-script "$dir/setup.py" </dev/null >/dev/null 2>&1 || true
  if [ ! -f "$dir/result.json" ]; then
    warn "沒有完成套件安裝；第一次開 Azimuth 時會再問一次。"
  else
    local deps segr
    deps="$(js 'return data.deps || "";' "$dir/result.json")"
    segr="$(js 'return data.segmentator || "";' "$dir/result.json")"
    [ "$deps" = "ok" ] || warn "Python 套件沒裝好（${deps}）；第一次開 Azimuth 時會再問一次。"
    case "$segr" in
      "") ;;
      installed) note "DentalSegmentator 已安裝。" ;;
      already) note "DentalSegmentator 已安裝過。" ;;
      *) warn "DentalSegmentator 沒裝好（${segr}）；可之後在 Slicer 的 Extensions Manager 安裝。" ;;
    esac
  fi
  rm -rf "$dir"
}

# ------------------------------------------------------------------ how this computer segments
# Asked before Azimuth is there: the texts are a copy of AzimuthLib/segoptions.py (checked by
# tests/test_installer.py). The installed segruntime.py decides how the choice runs.
saved_seg_choice() {  # "keep" when chosen before (an update does not ask again)
  local file="$HOME/.azimuth/segmentation.json"
  [ -f "$file" ] || return 0
  js 'return data && (data.choice || (data.runtime && data.runtime !== "none")) ? "keep" : "";' "$file" 2>/dev/null || true
}

ask_seg_choice() {  # ask_seg_choice MEMORY-GB: prints threshold or onnx
  local mark1="" mark2="（建議）" low="" default=onnx answer
  if [ "$1" -gt 0 ] && [ "$1" -lt 15 ]; then
    mark1="（建議）"; mark2=""; default=threshold; low="注意：這台電腦的記憶體約 ${1} GB，可能很慢或跑不完"
  fi
  {
    printf '\n這台電腦要怎麼從 CBCT 分出牙齒與骨頭？（之後可以在 Azimuth 的「設定 → 分割方式」更改）\n'
    printf '  1. 閾值（不用 AI）%s\n' "$mark1"
    printf '       %s\n' '建議硬體：任何電腦都可以'
    printf '       %s\n' '下載：不必另外下載'
    printf '       %s\n' '優點：很快，舊電腦也能用'
    printf '       %s\n' '缺點：下顎神經管要自己描；牙根會算在骨頭裡；金屬多的時候輪廓容易不準'
    printf '  2. ONNX（一般 AI）%s\n' "$mark2"
    printf '       %s\n' '建議硬體：記憶體 16 GB 以上；RTX 顯示卡最快，沒有獨立顯示卡時用處理器'
    printf '       %s\n' '下載：RTX、GTX 16 系列約 1.5 GB，其他電腦約 280 MB'
    printf '       %s\n' '優點：自動分出牙齒、骨頭與下顎神經管；大多數電腦都能用'
    printf '       %s\n' '缺點：沒有獨立顯示卡時較慢，估計一次約 10 分鐘或更久；記憶體不夠時可能跑不完'
    [ -z "$low" ] || printf '       %s\n' "$low"
    printf '  3. PyTorch（舊 NVIDIA 顯示卡加速）%s\n' "（不能選）"
    printf '       %s\n' '建議硬體：GTX 10 系列等較舊的 NVIDIA 顯示卡；記憶體 16 GB 以上'
    printf '       %s\n' '下載：約 2.8 GB，安裝後約占 5 GB'
    printf '       %s\n' '優點：自動分出的部位和 ONNX 相同；在舊 NVIDIA 顯示卡上快約 3 倍（GTX 1050 Ti 約 1 分鐘，ONNX 約 4 分鐘）'
    printf '       %s\n' '缺點：下載和占用的空間最大；只適合較舊的 NVIDIA 顯示卡'
    printf '       %s\n' '不能選的原因：目前的 Mac 版 Slicer 裝不了新版 PyTorch'
  } >/dev/tty
  while :; do
    printf '輸入 1 或 2；直接按 Enter＝建議的那一項：' >/dev/tty
    IFS= read -r answer </dev/tty || answer=""
    case "$answer" in
      '') printf '%s' "$default"; return ;;
      1) printf 'threshold'; return ;;
      2) printf 'onnx'; return ;;
    esac
  done
}

seg_choice() {  # threshold, onnx, pytorch, keep (as before) or nothing (not now)
  [ "${AZIMUTH_NO_SEGMENTATOR:-0}" != "1" ] || return 0
  case "${AZIMUTH_SEG_CHOICE:-}" in threshold|onnx|pytorch|keep) printf '%s' "$AZIMUTH_SEG_CHOICE"; return ;; esac
  case "${AZIMUTH_SEG:-}" in
    0) return 0 ;;
    1) if [ "${AZIMUTH_SEG_PYTORCH:-0}" = "1" ]; then printf 'pytorch'; else printf 'onnx'; fi; return ;;
  esac
  local saved; saved="$(saved_seg_choice)"
  if [ -n "$saved" ]; then printf '%s' "$saved"; return; fi
  local mem; mem="$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || echo 0)"
  ask_seg_choice "$((mem / 1073741824))"
}

# ------------------------------------------------------------------ segmentation runtime and model
# How the choice runs is decided by the installed Azimuth (AzimuthLib/segruntime.py), as in install.ps1.
# Never stops the installation: Azimuth works without it.
seg_setup() {  # seg_setup SLICER-EXE APP-DIR CHOICE
  local lib="$2/slicer/Azimuth/AzimuthLib"
  local python; python="$(dirname "$1")/../bin/PythonSlicer"
  [ -f "$lib/segruntime.py" ] || { note "這個版本的 Azimuth 在 Mac 上用閾值分割，不必另外安裝套件。"; return 0; }
  local knows=0; grep -q -e '--choice' "$lib/segruntime.py" && knows=1
  if [ "$3" = threshold ] && [ "$knows" = 0 ]; then  # a release from before the three choices
    note "沒有安裝 AI 分割套件。這個版本的 Azimuth 還沒有「分割方式」設定，按自動分割時仍會下載。"; return 0
  fi
  set -- "$1" "$2" "$3" "$lib/segruntime.py" install
  if [ "$3" != keep ]; then
    if [ "$knows" = 1 ]; then set -- "$@" --choice "$3"
    elif [ "$3" = pytorch ]; then set -- "$@" --pytorch
    else set -- "$@" --no-pytorch; fi
  fi
  local slicer="$1" choice="$3"; shift 3
  local dir; dir="$(mktemp -d)"
  if [ "$choice" = threshold ]; then say "設定用閾值分割"; else say "安裝分割套件（已經有的不重複下載）"; fi
  "$python" "$@" --json "$dir/r.json" || true
  local status msg
  status="$(js 'return data ? data.status : "";' "$dir/r.json")"
  msg="$(js 'return data ? data.message : "";' "$dir/r.json")"
  if [ "$status" = "none" ]; then note "$msg"; rm -rf "$dir"; return 0; fi  # thresholds: nothing more to install
  if [ "$status" != "ok" ]; then
    warn "${msg:-自動分割的套件沒有裝好}；第一次自動分割時會再試一次。"
    rm -rf "$dir"; return 0
  fi
  note "$msg"
  say "下載分割模型並轉成這台電腦用的格式"
  AZIMUTH_SETUP_RESULT="$dir/s.json" "$slicer" --no-splash --no-main-window --exit-after-startup \
    --python-script "$lib/segsetup.py" </dev/null >/dev/null 2>&1 || true
  local seg; seg="$(js 'return data ? data.segmentation : "";' "$dir/s.json")"
  if [ "$seg" = "ok" ]; then note "自動分割已準備好。"; else warn "分割模型沒有裝好（${seg:-沒有完成}）；第一次自動分割時會再試一次。"; fi
  rm -rf "$dir"
}

# ------------------------------------------------------------------ the Azimuth app (the Mac's Azimuth.exe)
make_app() {  # make_app APP-ICON-PNG
  local app="$APPS/Azimuth.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Azimuth</string>
  <key>CFBundleDisplayName</key><string>Azimuth</string>
  <key>CFBundleIdentifier</key><string>local.azimuth.launcher</string>
  <key>CFBundleExecutable</key><string>Azimuth</string>
  <key>CFBundleIconFile</key><string>Azimuth</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
</dict>
</plist>
PLIST
  # Same start-up as Azimuth.exe (slicer/launcher/AzimuthLauncher.cs): the tested Slicer only.
  cat >"$app/Contents/MacOS/Azimuth" <<'LAUNCH'
#!/bin/bash
ROOT="$HOME/.local/share/Azimuth"
alert() { /usr/bin/osascript -e "display alert \"Azimuth\" message \"$1\" as critical" >/dev/null; exit 1; }
v="$(tr -d '[:space:]' <"$ROOT/current.txt" 2>/dev/null)" || alert "找不到已安裝的 Azimuth，請重新執行安裝程式。"
APP="$ROOT/versions/$v"
[ -f "$APP/slicer/Azimuth/Azimuth.py" ] || alert "找不到 Azimuth ${v}，請重新執行安裝程式。"
sv="$(tr -d '[:space:]' <"$APP/slicer/slicer-version.txt")"
SLICER="$HOME/Applications/3D Slicer $sv/Slicer.app/Contents/MacOS/Slicer"
[ -x "$SLICER" ] || alert "找不到 3D Slicer ${sv}（應在 ~/Applications/3D Slicer ${sv}），請重新執行安裝程式。"
export AZIMUTH_APP=1
exec "$SLICER" --no-splash --additional-module-paths "$APP/slicer/Azimuth" \
  --python-code "from AzimuthLib.ui.startup import enter_app; enter_app()" "$@"
LAUNCH
  chmod +x "$app/Contents/MacOS/Azimuth"
  if [ -f "$1" ]; then
    /usr/bin/sips -s format icns "$1" --out "$app/Contents/Resources/Azimuth.icns" >/dev/null 2>&1 || true
  fi
  printf '%s' "$app"
}

main() {
  [ "$(uname -s)" = "Darwin" ] || fail "這個安裝程式是給 Mac 用的；Windows 請用 install.ps1。"
  for t in curl osascript ditto unzip shasum hdiutil; do
    command -v "$t" >/dev/null 2>&1 || fail "缺少系統工具 $t"
  done
  printf '\nAzimuth — Implant Planning 安裝程式（Mac，實驗性）\n\n'

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  local tmp="$TMP_DIR"
  local releases="$tmp/releases.json"

  # how to segment: asked first, so the rest runs without anyone watching
  local segmentation; segmentation="$(seg_choice)"

  # 1. find the release
  say "尋找最新版 Azimuth"
  local repos repo code pick="" token="" new_token=0
  if [ -n "${AZIMUTH_REPO:-}" ]; then repos="$AZIMUTH_REPO"; else repos="$PUBLIC_REPO $PRIVATE_REPO"; fi
  for repo in $repos; do
    token="${AZIMUTH_TOKEN:-}"
    code="$(gh_get "$API/repos/$repo/releases?per_page=30" "$releases" "$token")"
    case "$code" in
      200) ;;
      401|403|404)
        if [ "$repo" = "$PUBLIC_REPO" ] && [ -z "${AZIMUTH_REPO:-}" ]; then continue; fi  # public repo not there (yet)
        [ -n "$token" ] || token="$(saved_token)"
        if [ -z "$token" ]; then token="$(ask_token)"; new_token=1; fi
        code="$(gh_get "$API/repos/$repo/releases?per_page=30" "$releases" "$token")"
        if [ "$code" != 200 ] && [ -z "${AZIMUTH_TOKEN:-}" ] && [ "$new_token" = 0 ]; then
          note "之前存的 token 已失效（過期或被撤銷），請貼一組新的。"  # one try with a new token
          token="$(ask_token)"; new_token=1
          code="$(gh_get "$API/repos/$repo/releases?per_page=30" "$releases" "$token")"
        fi
        [ "$code" = 200 ] || fail "GitHub 拒絕存取：token 無效、過期，或沒有這個 repo 的讀取權限。"
        if [ "$new_token" = 1 ]; then  # saved as soon as GitHub takes it: a later failure needs no new paste
          save_token "$token"; note "token 有效，已存好（只有這個使用者能讀）；之後重新安裝與開啟時的更新檢查都會用它。"
        fi
        ;;
      *) fail "連不到 GitHub（HTTP ${code}）：請確認網路" ;;
    esac
    pick="$(pick_release "$releases")"
    [ -n "$pick" ] && break
  done
  [ -n "$pick" ] || fail "還沒有可安裝的 Azimuth 發行版本（GitHub Releases 是空的）。"
  local v pre; v="$(printf '%s' "$pick" | cut -f1)"; pre="$(printf '%s' "$pick" | cut -f2)"
  if [ "$pre" = 1 ]; then note "Azimuth ${v}（beta），來自 $repo"; else note "Azimuth ${v}，來自 $repo"; fi

  local info="$tmp/Azimuth-$v.json"
  download_asset "$releases" "$v" "Azimuth-$v.json" "$info" "$token"
  local iv sv zipname zipsha zipsize
  iv="$(js 'return data.version || "";' "$info")"
  [ "$iv" = "$v" ] || fail "版本資訊檔與版號不符（$iv ≠ ${v}）"
  sv="$(js 'return data.slicer || "";' "$info")"
  zipname="$(js 'return data.zip || "";' "$info")"
  zipsha="$(js 'return (data.sha256 || "").toLowerCase();' "$info")"
  zipsize="$(js 'return String(Math.round((data.size || 0) / 1048576));' "$info")"

  # 2. 3D Slicer
  local slicer_exe; slicer_exe="$(install_slicer "$sv")"
  if [ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then
    note "這台是 Apple 晶片的 Mac：3D Slicer ${sv} 只有 Intel 版，透過 Rosetta 執行。macOS 若跳出「需要更新 App」"
    note "（含有在 macOS 28 無法開啟的組件），就是這個原因，現在不影響使用；等 Slicer 有 Apple 晶片的正式版，Azimuth 會改用。"
  fi

  # 3. Azimuth (kept when this version is already installed and intact)
  local cur=""
  [ -f "$ROOT/current.txt" ] && cur="$(tr -d '[:space:]' <"$ROOT/current.txt")"
  if [ "$cur" = "$v" ] && [ -f "$ROOT/versions/$v/MANIFEST.sha256" ]; then
    say "Azimuth $v 已安裝"
  else
    case "$zipname" in ''|*/*|.*) fail "發行資訊的檔名不正確：$zipname" ;; esac
    # kept in a cache between runs, so a dropped download carries on next time; removed once installed
    local zipdir="${XDG_CACHE_HOME:-$HOME/.cache}/azimuth-installer"
    mkdir -p "$zipdir" || fail "無法建立 $zipdir"
    local zip="$zipdir/$zipname"
    say "下載 Azimuth ${v}（${zipsize} MB；斷線會自動接著下載）"
    [ "$(file_size "$zip")" -eq 0 ] || note "接著上次已下載的 $(mb "$(file_size "$zip")") MB"
    download_asset "$releases" "$v" "$zipname" "$zip" "$token"
    say "驗證下載檔"
    if [ "$(sha256 "$zip")" != "$zipsha" ]; then  # a partial file from another build of the same name
      rm -f "$zip"; note "下載檔不完整，重新下載"
      download_asset "$releases" "$v" "$zipname" "$zip" "$token"
      [ "$(sha256 "$zip")" = "$zipsha" ] || { rm -f "$zip"; fail "下載檔的 SHA-256 與發行資訊不符：檔案損毀或被更改，未安裝"; }
    fi
    say "安裝到 $ROOT"
    install_package "$zip" "$v"
    rm -f "$zip"
  fi

  # 4. Python packages, DentalSegmentator, the segmentation runtime and model
  slicer_setup "$slicer_exe" "$ROOT/versions/$v"
  if [ -n "$segmentation" ]; then seg_setup "$slicer_exe" "$ROOT/versions/$v" "$segmentation"; fi

  # 5. the app
  local app; app="$(make_app "$ROOT/versions/$v/slicer/Azimuth/Resources/Icons/Azimuth.png")"
  note "已建立 ${app}（可從 Launchpad 或 Spotlight 開啟，也可拖到 Dock）。"

  printf '\n\033[32m完成：Azimuth %s 與 3D Slicer %s 已安裝。從「應用程式」裡的 Azimuth 開啟。\033[0m\n' "$v" "$sv"
  note "Azimuth 只在 Windows 上完整測試過；Mac 上 AI 分割用處理器，會比較慢，PDF 報表可能無法產生（HTML 報表可用）。"
}

# AZIMUTH_INSTALLER_TEST=1: only define the functions (tests/test_installer.py sources this file)
[ "${AZIMUTH_INSTALLER_TEST:-}" = 1 ] || main "$@"
