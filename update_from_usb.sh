#!/bin/bash
# update_from_usb.sh — USB 로 로봇 간 robot_ws/src 패키지 옮기기 (복사만, 빌드는 직접)
#
#  [내보내기] 이 로봇 → USB
#     ~/robot_ws/src 에서 고른 패키지를 USB 의 robot_ws/src 로 복사합니다.
#     USB 의 같은 패키지는 이 로봇과 똑같이 맞춥니다 (없어진 파일은 USB 에서도 삭제).
#     이 스크립트도 USB 루트에 같이 복사되어, 다른 로봇에서 바로 실행할 수 있습니다.
#
#  [가져오기] USB → 이 로봇
#     USB 의 robot_ws/src 에 있는 패키지를 ~/robot_ws/src 로 복사합니다.
#       - 이미 있는 패키지: 덮어쓰기 (덮어쓰기 전 ~/robot_ws_backup/<시각>/ 에 백업)
#       - 없는 새 패키지  : 새로 추가 (-E 옵션이면 건너뜀)
#     로봇에만 있는 파일은 지우지 않습니다. 빌드는 하지 않습니다.
#
#  항상 제외: 심볼릭 링크(예: maps/latest.yaml), 패키지 안의 build/ install/ log/,
#            __pycache__, 맥/윈도우가 만드는 파일(._*, .DS_Store)
#
# Usage:
#   ./update_from_usb.sh                     메뉴에서 선택
#   ./update_from_usb.sh export [패키지...]   내보내기 (패키지 생략 시 번호로 선택)
#   ./update_from_usb.sh import              가져오기
#   bash /media/$USER/<USB>/update_from_usb.sh import   (USB 에 있는 스크립트로 실행)
#
# Options:
#   -u 경로   USB 경로 지정 (생략 시 자동 탐색)
#   -n        미리보기: 무엇이 바뀌는지만 보여줌
#   -y        확인 질문 없이 진행
#   -x 패턴   추가로 제외할 경로 (여러 번 사용 가능) 예: -x navigation_pkg/maps/
#   -E        [가져오기] 기존에 있는 패키지만 업데이트 (새 패키지 추가 안 함)
#   -B        [가져오기] 백업 생략
#   -h        도움말

# "sh update_from_usb.sh" 로 실행해도 bash 로 다시 실행
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi

set -uo pipefail

USER="${USER:-$(id -un)}"
if [[ $EUID -eq 0 ]]; then
    echo "[FAIL] sudo/root 로 실행하지 마세요 (파일 소유자가 root 로 바뀝니다)." >&2
    exit 1
fi

WORKSPACE="${ROBOT_WS:-$HOME/robot_ws}"
LOCAL_SRC="$WORKSPACE/src"
# 백업은 워크스페이스 밖에 둔다 (colcon 이 워크스페이스 안을 재귀 탐색해 중복 패키지로 인식하므로)
BACKUP_ROOT="${HOME}/robot_ws_backup"
SCRIPT_PATH="$(realpath "$0")"

MODE=""; DRY_RUN=0; ASSUME_YES=0; DO_BACKUP=1; EXISTING_ONLY=0; USB_ARG=""
USER_EXCLUDES=(); ARGS=()

R='\033[0;31m'; Y='\033[1;33m'; G='\033[0;32m'; B='\033[0;34m'; N='\033[0m'
info() { printf "${B}[INFO]${N} %s\n" "$*"; }
warn() { printf "${Y}[WARN]${N} %s\n" "$*"; }
fail() { printf "${R}[FAIL]${N} %s\n" "$*"; }
ok()   { printf "${G}[ OK ]${N} %s\n" "$*"; }
die()  { fail "$*"; exit 1; }
# 맨 위 주석 블록을 도움말로 출력
usage() { awk 'NR>2 && /^#/ {sub(/^# ?/,""); print; next} NR>2 {exit}' "$0"; }

# ── 인자 처리 ─────────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        import|export) if [[ -z "$MODE" ]]; then MODE="$1"; else ARGS+=("$1"); fi ;;
        -u) [[ $# -ge 2 && "$2" != -* && "$2" != import && "$2" != export ]] \
                || die "-u 뒤에는 USB 경로를 쓰세요. 예: $0 export -u /media/$USER/USB이름"
            USB_ARG="$2"; shift ;;
        -x) [[ $# -ge 2 ]] || die "-x 뒤에 제외할 패턴이 필요합니다"; USER_EXCLUDES+=("$2"); shift ;;
        --help) usage; exit 0 ;;
        -[nyEBh]*)   # -n -y 처럼 따로, 또는 -ny 처럼 붙여서
            f="${1#-}"
            for ((i = 0; i < ${#f}; i++)); do
                case "${f:i:1}" in
                    n) DRY_RUN=1 ;; y) ASSUME_YES=1 ;; E) EXISTING_ONLY=1 ;; B) DO_BACKUP=0 ;;
                    h) usage; exit 0 ;;
                    *) die "알 수 없는 옵션: -${f:i:1}  (도움말: -h)" ;;
                esac
            done ;;
        -*) die "알 수 없는 옵션: $1  (도움말: -h)" ;;
        *)  ARGS+=("$1") ;;
    esac
    shift
done

[[ -d "$LOCAL_SRC" ]] || die "로봇의 src 폴더가 없습니다: $LOCAL_SRC"
command -v rsync &>/dev/null || die "rsync 가 설치되어 있지 않습니다"

if [[ -z "$MODE" ]]; then
    [[ -t 0 ]] || die "import 또는 export 를 지정하세요 (도움말: -h)"
    echo
    echo "  1) 가져오기   USB → 이 로봇  (~/robot_ws/src 업데이트)"
    echo "  2) 내보내기   이 로봇 → USB  (고른 패키지를 USB robot_ws/src 로 복사)"
    echo
    read -r -p "선택 [1/2]: " m
    case "$m" in 1) MODE=import ;; 2) MODE=export ;; *) info "취소했습니다."; exit 0 ;; esac
fi

# ── 공통 함수 ─────────────────────────────────────────────────────────────────
# 폴더 안에 ROS 패키지(package.xml)가 있는지
has_package() { [[ -d "$1" ]] && [[ -n "$(find "$1" -maxdepth 4 -name package.xml -print -quit 2>/dev/null)" ]]; }

fs_type() { findmnt -n -o FSTYPE --target "$1" 2>/dev/null || echo unknown; }
# FAT/exFAT/NTFS 는 리눅스 권한 정보를 저장하지 못함
is_noperm_fs() { case "$(fs_type "$1")" in vfat|exfat|ntfs|ntfs3|fuseblk|msdos) return 0 ;; esac; return 1; }

EXCL_FILE="$(mktemp)"
MOUNTED_DEV=""; MOUNTED_AT=""; MOUNTED_HOW=""
cleanup() {
    rm -f "$EXCL_FILE"
    if [[ -n "$MOUNTED_DEV" ]]; then
        sync
        if [[ "$MOUNTED_HOW" == udisks ]]; then
            udisksctl unmount -b "$MOUNTED_DEV" &>/dev/null || sudo umount "$MOUNTED_DEV"
        else
            sudo umount "$MOUNTED_DEV" && sudo rmdir "$MOUNTED_AT" 2>/dev/null
        fi
        if findmnt -rn "$MOUNTED_DEV" &>/dev/null; then
            warn "USB 마운트 해제 실패 — 파일 관리자에서 꺼낸 뒤 뽑으세요 ($MOUNTED_DEV)"
        else
            ok "USB 마운트 해제 완료 — 이제 USB 를 뽑아도 됩니다"
        fi
    fi
}
trap cleanup EXIT
# 패키지 안에 colcon 이 만든 build/ install/ log/ (COLCON_IGNORE 가 있는 폴더)를 제외 목록에 추가
# $1 = 부모 폴더, $2 = 패키지 폴더 이름
add_build_excludes() {
    local parent="$1" root="$1/$2" d
    [[ -d "$root" ]] || return 0
    while IFS= read -r -d '' d; do
        [[ -f "$d/COLCON_IGNORE" ]] && printf '/%s/\n' "${d#"$parent"/}" >> "$EXCL_FILE"
    done < <(find "$root" -mindepth 1 -maxdepth 4 -type d \( -name build -o -name install -o -name log \) -print0 2>/dev/null)
}

# rsync 공통 옵션. $1 = 권한을 확인할 USB 쪽 경로
make_rsync_opts() {
    RSYNC_OPTS=(-rt --no-links --modify-window=2 --exclude-from="$EXCL_FILE"
                --exclude='__pycache__/' --exclude='._*' --exclude='.DS_Store')
    local x
    for x in "${USER_EXCLUDES[@]}"; do RSYNC_OPTS+=(--exclude="$x"); done
    if is_noperm_fs "$1"; then
        NOPERM_FS=1; RSYNC_OPTS+=(--no-perms --no-owner --no-group)
    else
        NOPERM_FS=0; RSYNC_OPTS+=(-p)
    fi
}

# rsync 실행. 24(복사 중 원본 파일이 사라짐)는 경고로만 처리
run_rsync() {
    rsync "$@"; local rc=$?
    [[ $rc -eq 24 ]] && { warn "복사 중 사라진 파일이 있습니다 (로그 파일 등) — 무시합니다"; rc=0; }
    return $rc
}

# 미리보기: 바뀌는 파일 목록 (항목당 최대 30줄)
preview() {   # $1 = 원본 부모, $2 = 대상 폴더, $3 = 이름, 나머지 = 추가 rsync 옵션
    local from="$1" to="$2" name="$3"; shift 3
    local out cnt
    out="$(rsync "${RSYNC_OPTS[@]}" "$@" -n -i --info=nonreg0 "$from/$name" "$to/" 2>&1 | grep -v '^\.')"
    cnt=$(printf '%s' "$out" | grep -c . || true)
    printf '  %s: 변경 %s건\n' "$name" "$cnt"
    [[ $cnt -gt 0 ]] && printf '%s\n' "$out" | head -30 | sed 's/^/      /'
    [[ $cnt -gt 30 ]] && printf '      ... (%s건 더)\n' $((cnt - 30))
    return 0
}

# 여러 개 중 하나 고르기 (선택 안 하면 빈 값)
choose_one() {   # $1 = 안내문, 나머지 = 후보
    local prompt="$1"; shift
    CHOSEN=""
    if [[ $# -eq 1 ]]; then CHOSEN="$1"; return; fi
    [[ -t 0 ]] || return
    info "$prompt"
    select c in "$@"; do [[ -n "$c" ]] && { CHOSEN="$c"; break; }; done
}

# 마운트된 USB 목록
MIN_USB_BYTES=$((64 * 1024 * 1024))
list_usb_mounts() {
    findmnt -rn -o TARGET 2>/dev/null | while IFS= read -r t; do
        t="$(printf '%b' "$t")"   # findmnt -r 은 공백을 \x20 으로 출력
        case "$t" in /media/*/*|/run/media/*/*|/mnt/*) ;; *) continue ;; esac
        [[ -d "$t" && -w "$t" ]] || continue
        # 64MB 미만은 USB 메모리가 아님 (예: Nucleo 보드 NOD_xxx — 파일을 쓰면 펌웨어가 바뀔 수 있음)
        [[ $(df -B1 --output=size "$t" 2>/dev/null | tail -1 | tr -d ' ') -ge $MIN_USB_BYTES ]] || continue
        echo "$t"
    done | sort -u
}

# 꽂혀 있지만 마운트되지 않은 USB 파티션: "장치|파일시스템|크기|라벨"
list_unmounted_usb() {
    lsblk -J -b -p -o PATH,PKNAME,TYPE,FSTYPE,SIZE,TRAN,MOUNTPOINT,LABEL 2>/dev/null | python3 -I -c '
import json, sys
FS = {"vfat", "exfat", "ntfs", "ext4", "ext3", "ext2"}
flat = []
def collect(devs):          # lsblk 버전에 따라 트리/평면 둘 다 처리
    for d in devs:
        flat.append(d); collect(d.get("children", []))
collect(json.load(sys.stdin).get("blockdevices", []))
by_path = {d.get("path"): d for d in flat}
def tran(d):                # 파티션은 부모 디스크의 연결 방식(usb)을 따름
    while d is not None:
        if d.get("tran"): return d["tran"]
        d = by_path.get(d.get("pkname"))
    return None
for d in flat:
    if (tran(d) == "usb" and d.get("fstype") in FS and not d.get("mountpoint")
            and int(d.get("size") or 0) >= int(sys.argv[1])):
        print("|".join([d["path"], d["fstype"], str(d["size"]), (d.get("label") or "").replace("|", "_")]))
' "$MIN_USB_BYTES"
}

# 마운트 안 된 USB 가 있으면 물어보고 마운트. 성공하면 MOUNTED_AT 에 경로
mount_usb_if_needed() {
    local -a DEVS=(); local line dev fs size label
    mapfile -t DEVS < <(list_unmounted_usb)
    [[ ${#DEVS[@]} -gt 0 ]] || return 1
    local -a SHOW=()
    for line in "${DEVS[@]}"; do
        IFS='|' read -r dev fs size label <<< "$line"
        SHOW+=("$dev  ${label:-(이름없음)}  $(numfmt --to=iec "$size")  $fs")
    done
    choose_one "마운트되지 않은 USB 가 여러 개 있습니다. 사용할 USB 를 고르세요:" "${SHOW[@]}"
    [[ -n "$CHOSEN" ]] || return 1
    dev="${CHOSEN%% *}"
    for line in "${DEVS[@]}"; do [[ "${line%%|*}" == "$dev" ]] && IFS='|' read -r dev fs size label <<< "$line"; done

    warn "USB 가 꽂혀 있지만 마운트되어 있지 않습니다: $dev  ${label:-(이름없음)}  $(numfmt --to=iec "$size")"
    if [[ $ASSUME_YES -eq 0 ]]; then
        [[ -t 0 ]] || return 1
        read -r -p "마운트해서 사용할까요? (작업이 끝나면 자동으로 해제) [Y/n] " ans
        [[ -z "$ans" || "$ans" =~ ^[Yy]$ ]] || return 1
    fi

    # 1순위: udisksctl (일반 사용자, /media/$USER/<라벨> 에 마운트). 필요하면 암호를 물어봄
    if command -v udisksctl &>/dev/null && udisksctl mount -b "$dev" >/dev/null; then
        MOUNTED_HOW=udisks
    else
        # 2순위: sudo mount. FAT 계열은 현재 사용자 소유로 마운트해야 쓸 수 있음
        info "sudo 로 마운트합니다 (암호를 물어볼 수 있습니다)"
        local mp="/media/$USER/${label:-$(basename "$dev")}" opts=""
        case "$fs" in vfat|exfat|ntfs) opts="uid=$(id -u),gid=$(id -g),umask=022" ;; esac
        sudo mkdir -p "$mp" || return 1
        if ! sudo mount ${opts:+-o "$opts"} "$dev" "$mp"; then
            sudo rmdir "$mp" 2>/dev/null; fail "마운트 실패: $dev"; return 1
        fi
        MOUNTED_HOW=sudo
    fi
    MOUNTED_DEV="$dev"
    MOUNTED_AT="$(findmnt -rn -o TARGET "$dev" | head -1)"; MOUNTED_AT="$(printf '%b' "$MOUNTED_AT")"
    [[ -n "$MOUNTED_AT" ]] || { fail "마운트 위치를 찾을 수 없습니다"; return 1; }
    ok "마운트됨: $MOUNTED_AT"
    [[ -w "$MOUNTED_AT" ]] || warn "USB 에 쓰기 권한이 없습니다 (내보내기는 실패할 수 있음)"
    return 0
}

# ══════════════════════════════════════════════════════════════════════════════
#  내보내기: 이 로봇 → USB
# ══════════════════════════════════════════════════════════════════════════════
do_export() {
    # 1. USB 위치
    local usb_root dest
    if [[ -n "$USB_ARG" ]]; then
        [[ -d "$USB_ARG" ]] || die "경로가 없습니다: $USB_ARG"
        usb_root="$(realpath "$USB_ARG")"
        if [[ "$(basename "$usb_root")" == src && "$(basename "$(dirname "$usb_root")")" == robot_ws ]]; then
            dest="$usb_root"; usb_root="$(dirname "$(dirname "$usb_root")")"
        else
            dest="$usb_root/robot_ws/src"
        fi
    else
        mapfile -t CANDS < <(list_usb_mounts)
        if [[ ${#CANDS[@]} -eq 0 ]] && mount_usb_if_needed; then CANDS=("$MOUNTED_AT"); fi
        [[ ${#CANDS[@]} -gt 0 ]] || die "USB 를 찾지 못했습니다. USB 를 꽂거나 -u 로 경로를 지정하세요."
        choose_one "USB 가 여러 개 있습니다. 내보낼 USB 를 고르세요:" "${CANDS[@]}"
        [[ -n "$CHOSEN" ]] || die "USB 를 선택하지 않았습니다."
        usb_root="$CHOSEN"; dest="$usb_root/robot_ws/src"
    fi
    # 실수로 홈/워크스페이스를 지정하면 대상이 로봇의 src 자체가 되므로 막는다
    local ws_real dest_real
    ws_real="$(realpath -m "$WORKSPACE")"; dest_real="$(realpath -m "$dest")"
    [[ "$usb_root" == / ]] && die "USB 경로가 올바르지 않습니다: $usb_root"
    case "$dest_real/" in "$ws_real"/*) die "대상이 로봇 워크스페이스 안입니다: $dest_real" ;; esac
    case "$usb_root/" in "$ws_real"/*) die "USB 경로가 로봇 워크스페이스 안입니다: $usb_root" ;; esac
    [[ -w "$usb_root" ]] || die "USB 에 쓸 수 없습니다 (읽기 전용?): $usb_root"

    # 2. 로봇의 패키지 목록
    local -a ITEMS=() SEL=()
    local p name
    shopt -s nullglob
    for p in "$LOCAL_SRC"/*/; do ITEMS+=("$(basename "$p")"); done
    shopt -u nullglob
    [[ ${#ITEMS[@]} -gt 0 ]] || die "$LOCAL_SRC 에 폴더가 없습니다"

    if [[ ${#ARGS[@]} -gt 0 ]]; then
        for name in "${ARGS[@]}"; do
            name="${name%/}"; name="${name##*/}"
            [[ -d "$LOCAL_SRC/$name" ]] || die "로봇의 src 에 없는 패키지입니다: $name"
            SEL+=("$name")
        done
    else
        [[ -t 0 ]] || die "내보낼 패키지 이름을 지정하세요 (예: export md_pkg Sensor_pkg)"
        echo
        info "로봇의 패키지 목록  (* = USB 에 이미 있음)"
        local i cols=3 rows mark
        rows=$(( (${#ITEMS[@]} + cols - 1) / cols ))
        for ((r = 0; r < rows; r++)); do
            for ((c = 0; c < cols; c++)); do
                i=$((c * rows + r)); [[ $i -lt ${#ITEMS[@]} ]] || continue
                mark=" "; [[ -e "$dest/${ITEMS[i]}" ]] && mark="*"
                printf '  %3d) %s%-30s' $((i + 1)) "$mark" "${ITEMS[i]}"
            done
            echo
        done
        echo
        while true; do
            read -r -p "내보낼 번호 (예: 1 3 5-7, a=전체, q=취소): " line || exit 0
            [[ "$line" == q ]] && { info "취소했습니다."; exit 0; }
            SEL=(); local bad="" tok a b
            set -f   # "*" 같은 입력이 파일 이름으로 펼쳐지지 않게
            for tok in ${line//,/ }; do
                if [[ "$tok" == a || "$tok" == all ]]; then SEL=("${ITEMS[@]}"); break
                elif [[ "$tok" =~ ^([0-9]+)-([0-9]+)$ ]]; then
                    a=${BASH_REMATCH[1]}; b=${BASH_REMATCH[2]}
                    if (( a >= 1 && b <= ${#ITEMS[@]} && a <= b )); then
                        for ((i = a; i <= b; i++)); do SEL+=("${ITEMS[i-1]}"); done
                    else bad+="$tok "; fi
                elif [[ "$tok" =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= ${#ITEMS[@]} )); then
                    SEL+=("${ITEMS[tok-1]}")
                elif [[ -d "$LOCAL_SRC/$tok" ]]; then
                    SEL+=("$tok")
                else bad+="$tok "; fi
            done
            set +f
            [[ -n "$bad" ]] && { warn "잘못된 입력: $bad— 다시 입력하세요"; continue; }
            [[ ${#SEL[@]} -gt 0 ]] && break
        done
    fi
    # 중복 제거 (입력 순서 유지)
    mapfile -t SEL < <(printf '%s\n' "${SEL[@]}" | awk '!seen[$0]++')

    # 3. 제외 목록 / rsync 옵션
    : > "$EXCL_FILE"
    for name in "${SEL[@]}"; do add_build_excludes "$LOCAL_SRC" "$name"; done
    if [[ $DRY_RUN -eq 0 ]]; then
        mkdir -p "$dest" 2>/dev/null || die "USB 에 폴더를 만들 수 없습니다: $dest"
    fi
    make_rsync_opts "$usb_root"

    echo
    info "로봇 원본 : $LOCAL_SRC"
    info "USB 대상  : $dest   (파일시스템: $(fs_type "$usb_root"))"
    ok   "내보낼 패키지 (${#SEL[@]}개):"
    local need=0 have=0 sz
    for name in "${SEL[@]}"; do
        sz=$(du -sb --exclude=build --exclude=install --exclude=log "$LOCAL_SRC/$name" 2>/dev/null | cut -f1)
        need=$((need + ${sz:-0}))
        [[ -d "$dest/$name" ]] && have=$((have + $(du -sb "$dest/$name" 2>/dev/null | cut -f1)))
        printf '    • %-32s %s\n' "$name" "$(numfmt --to=iec "${sz:-0}")"
    done
    for x in "${USER_EXCLUDES[@]}"; do info "추가 제외: $x"; done

    # USB 에 원래 있던 다른 패키지 — 가져오기 때 같이 복사되므로 알려줌
    local -a OTHERS=()
    if [[ -d "$dest" ]]; then
        shopt -s nullglob dotglob
        for p in "$dest"/*; do
            name="$(basename "$p")"
            printf '%s\n' "${SEL[@]}" | grep -qxF "$name" || OTHERS+=("$name")
        done
        shopt -u nullglob dotglob
    fi

    # 4. 용량 / FAT32 4GB 제한 확인
    local avail
    avail=$(df -B1 --output=avail "$usb_root" 2>/dev/null | tail -1 | tr -d ' ')
    if [[ -n "$avail" ]] && (( need - have > avail )); then
        die "USB 공간 부족: 필요 약 $(numfmt --to=iec $((need - have))), 남은 공간 $(numfmt --to=iec "$avail")"
    fi
    if [[ "$(fs_type "$usb_root")" == vfat ]]; then
        local big
        big="$(for name in "${SEL[@]}"; do find "$LOCAL_SRC/$name" -type f -size +4095M; done)"
        [[ -n "$big" ]] && die "FAT32 USB 는 4GB 넘는 파일을 저장할 수 없습니다:"$'\n'"$big"
    fi

    if [[ ${#OTHERS[@]} -gt 0 ]]; then
        warn "USB 에 이미 있는 다른 항목 (${#OTHERS[@]}개) — 가져오기 하면 이것들도 같이 복사됩니다:"
        printf '    - %s\n' "${OTHERS[@]}"
    fi
    echo

    if [[ $DRY_RUN -eq 1 ]]; then
        info "[미리보기] 변경될 파일:"
        for name in "${SEL[@]}"; do preview "$LOCAL_SRC" "$dest" "$name" --delete; done
        info "[미리보기] 실제 복사는 하지 않았습니다."
        exit 0
    fi

    if [[ $ASSUME_YES -eq 0 ]]; then
        read -r -p "위 패키지를 USB 로 복사할까요? [y/N] " ans
        [[ "$ans" =~ ^[Yy]$ ]] || { info "취소했습니다."; exit 0; }
        if [[ ${#OTHERS[@]} -gt 0 ]]; then
            read -r -p "USB 에 있는 다른 항목 ${#OTHERS[@]}개를 USB 에서 지울까요? (로봇에는 영향 없음) [y/N] " ans
            if [[ "$ans" =~ ^[Yy]$ ]]; then
                for name in "${OTHERS[@]}"; do rm -rf "${dest:?}/$name"; done
                ok "USB 에서 ${#OTHERS[@]}개 항목을 지웠습니다"
            fi
        fi
    fi

    # 5. 복사 (USB 쪽 패키지를 로봇과 똑같이 맞춤: --delete 는 각 패키지 폴더 안에서만 동작)
    echo
    warn "══ 복사 중에는 USB 를 뽑지 마세요. 마지막에 '이제 USB 를 뽑아도 됩니다' 가 나올 때까지 기다리세요 ══"
    info "보낼 용량 약 $(numfmt --to=iec "$need") — 큰 패키지는 몇 분 걸릴 수 있습니다"
    local -a COPY_FAIL=()
    for name in "${SEL[@]}"; do
        info "USB 로 복사: $name"
        if run_rsync "${RSYNC_OPTS[@]}" --delete --info=progress2,nonreg0 "$LOCAL_SRC/$name" "$dest/"; then
            ok "$name 완료"
        else
            fail "$name 복사 실패"; COPY_FAIL+=("$name")
        fi
    done

    # 다른 로봇에서 바로 실행할 수 있게 스크립트도 USB 루트에 복사
    if [[ "$SCRIPT_PATH" != "$usb_root/update_from_usb.sh" ]]; then
        cp "$SCRIPT_PATH" "$usb_root/update_from_usb.sh" 2>/dev/null \
            && info "스크립트도 USB 에 복사: $usb_root/update_from_usb.sh"
    fi

    info "USB 에 기록 중 (sync)..."
    sync
    echo
    if [[ ${#COPY_FAIL[@]} -gt 0 ]]; then
        fail "복사 실패: ${COPY_FAIL[*]}"
        exit 1
    fi
    ok "내보내기 완료 (${#SEL[@]}개 패키지)."
    echo "    다른 로봇에서:  bash /media/\$USER/<USB이름>/update_from_usb.sh import"
    if [[ -z "$MOUNTED_DEV" ]]; then
        warn "USB 는 파일 관리자에서 '꺼내기' 한 뒤 뽑으세요 (그냥 뽑으면 파일이 깨질 수 있음)"
    fi
}

# ══════════════════════════════════════════════════════════════════════════════
#  가져오기: USB → 이 로봇
# ══════════════════════════════════════════════════════════════════════════════
do_import() {
    [[ -z "$USB_ARG" && ${#ARGS[@]} -gt 0 ]] && USB_ARG="${ARGS[0]}"

    # 1. USB 의 robot_ws/src 찾기
    local SRC_DIR=""
    if [[ -n "$USB_ARG" ]]; then
        if   [[ -d "$USB_ARG/robot_ws/src" ]]; then SRC_DIR="$USB_ARG/robot_ws/src"
        elif [[ -d "$USB_ARG/src" ]];          then SRC_DIR="$USB_ARG/src"
        elif [[ -d "$USB_ARG" ]] && has_package "$USB_ARG"; then SRC_DIR="$USB_ARG"
        else die "'$USB_ARG' 에서 robot_ws/src (ROS 패키지 폴더)를 찾을 수 없습니다."
        fi
    else
        mapfile -t CANDS < <(
            for d in /media/"$USER"/*/robot_ws/src /media/"$USER"/*/*/robot_ws/src \
                     /media/*/robot_ws/src /mnt/*/robot_ws/src /run/media/"$USER"/*/robot_ws/src; do
                [[ -d "$d" ]] && realpath "$d"
            done | sort -u
        )
        if [[ ${#CANDS[@]} -eq 0 ]] && mount_usb_if_needed; then
            [[ -d "$MOUNTED_AT/robot_ws/src" ]] && CANDS=("$MOUNTED_AT/robot_ws/src")
            [[ ${#CANDS[@]} -gt 0 ]] || die "USB($MOUNTED_AT)에 robot_ws/src 폴더가 없습니다. 먼저 다른 로봇에서 내보내기를 하세요."
        fi
        [[ ${#CANDS[@]} -gt 0 ]] || die "USB 에서 robot_ws/src 를 찾지 못했습니다. USB 를 꽂았는지 확인하거나 -u 로 경로를 지정하세요."
        choose_one "robot_ws/src 가 여러 곳에서 발견되었습니다:" "${CANDS[@]}"
        SRC_DIR="$CHOSEN"
    fi
    # SRC_DIR 이 비면 아래 "$SRC_DIR"/* 가 "/*" (루트 전체)가 되므로 반드시 막는다
    [[ -n "$SRC_DIR" ]] || die "USB 경로를 선택하지 않았습니다."
    SRC_DIR="$(realpath "$SRC_DIR")"
    [[ -n "$SRC_DIR" && -d "$SRC_DIR" && "$SRC_DIR" != "/" ]] || die "USB 경로가 올바르지 않습니다."
    [[ "$SRC_DIR" == "$(realpath "$LOCAL_SRC")" ]] && die "원본과 대상이 같은 폴더입니다"

    # 2. 복사할 항목 분류
    #   UPDATE : 로봇에 이미 있음 → 덮어쓰기
    #   NEW    : 로봇에 없음      → 새로 추가
    local -a UPDATE=() NEW=() SKIP=() DUP=() NOTPKG=()
    local p name
    shopt -s nullglob dotglob
    for p in "$SRC_DIR"/*; do
        name="$(basename "$p")"
        case "$name" in
            build|install|log|.Trash-*|System\ Volume\ Information|'$RECYCLE.BIN') continue ;;
            ._*|.DS_Store|.Spotlight-V100|.fseventsd|.Trashes|desktop.ini|Thumbs.db) continue ;;
        esac
        [[ -L "$p" ]] && continue
        if   [[ -e "$LOCAL_SRC/$name" ]]; then UPDATE+=("$name")
        elif [[ $EXISTING_ONLY -eq 1 ]];  then SKIP+=("$name")
        elif has_package "$p";            then NEW+=("$name")
        else                                   NOTPKG+=("$name")   # 패키지가 아닌 새 파일/폴더는 넣지 않음
        fi
    done
    shopt -u nullglob dotglob

    # ROS setup.bash 는 set -u 상태에서 unbound variable 로 죽으므로 잠시 해제
    set +u
    # shellcheck disable=SC1091
    source /opt/ros/humble/setup.bash 2>/dev/null || true
    set -u

    # 새 폴더 안의 패키지 이름이 워크스페이스에 이미 있으면(폴더 이름만 다른 경우)
    # colcon 이 "Duplicate package names" 로 빌드를 거부하므로 추가하지 않는다.
    if [[ ${#NEW[@]} -gt 0 ]] && command -v colcon &>/dev/null; then
        local -a LOCAL_PKGS=() KEEP=()
        local clash pkg
        mapfile -t LOCAL_PKGS < <(cd "$WORKSPACE" && colcon list --base-paths "$LOCAL_SRC" --names-only 2>/dev/null)
        for name in "${NEW[@]}"; do
            clash=""
            while IFS= read -r pkg; do
                [[ -n "$pkg" ]] && printf '%s\n' "${LOCAL_PKGS[@]}" | grep -qxF "$pkg" && clash+="$pkg "
            done < <(colcon list --base-paths "$SRC_DIR/$name" --names-only 2>/dev/null)
            if [[ -n "$clash" ]]; then DUP+=("$name  (이미 있는 패키지: ${clash% })")
            else KEEP+=("$name"); fi
        done
        NEW=("${KEEP[@]}")
    fi
    local -a ALL=("${UPDATE[@]}" "${NEW[@]}")

    info "USB 원본  : $SRC_DIR   (파일시스템: $(fs_type "$SRC_DIR"))"
    info "로봇 대상 : $LOCAL_SRC"
    echo
    if [[ ${#UPDATE[@]} -gt 0 ]]; then
        ok "업데이트(덮어쓰기)할 항목 (${#UPDATE[@]}개):"
        printf '    • %s\n' "${UPDATE[@]}"
    fi
    if [[ ${#NEW[@]} -gt 0 ]]; then
        ok "새로 추가할 항목 (${#NEW[@]}개):"
        printf '    + %s\n' "${NEW[@]}"
    fi
    if [[ ${#SKIP[@]} -gt 0 ]]; then
        warn "로봇에 없어서 건너뛰는 항목 (-E 옵션, ${#SKIP[@]}개):"
        printf '    - %s\n' "${SKIP[@]}"
    fi
    if [[ ${#NOTPKG[@]} -gt 0 ]]; then
        warn "ROS 패키지(package.xml)가 아니라서 건너뛰는 새 항목 (${#NOTPKG[@]}개):"
        printf '    - %s\n' "${NOTPKG[@]}"
    fi
    if [[ ${#DUP[@]} -gt 0 ]]; then
        warn "패키지 이름이 워크스페이스에 이미 있어서 건너뛰는 항목 (${#DUP[@]}개):"
        printf '    ! %s\n' "${DUP[@]}"
        warn "  → 폴더 이름만 바뀐 경우입니다. 기존 폴더를 정리한 뒤 다시 실행하세요."
    fi
    for x in "${USER_EXCLUDES[@]}"; do info "추가 제외: $x"; done
    [[ ${#ALL[@]} -gt 0 ]] || { warn "복사할 항목이 없습니다."; exit 0; }
    echo

    # 3. 제외 목록 / rsync 옵션
    : > "$EXCL_FILE"
    for name in "${ALL[@]}"; do add_build_excludes "$SRC_DIR" "$name"; done
    make_rsync_opts "$SRC_DIR"

    if [[ $DRY_RUN -eq 1 ]]; then
        info "[미리보기] 변경될 파일:"
        for name in "${ALL[@]}"; do preview "$SRC_DIR" "$LOCAL_SRC" "$name"; done
        info "[미리보기] 실제 복사는 하지 않았습니다."
        exit 0
    fi

    if [[ $ASSUME_YES -eq 0 ]]; then
        read -r -p "위 항목을 로봇으로 복사할까요? [y/N] " ans
        [[ "$ans" =~ ^[Yy]$ ]] || { info "취소했습니다."; exit 0; }
    fi

    # 4. 백업
    local BACKUP_DIR=""
    if [[ $DO_BACKUP -eq 1 && ${#UPDATE[@]} -gt 0 ]]; then
        BACKUP_DIR="$BACKUP_ROOT/$(date +%Y%m%d_%H%M%S)"
        mkdir -p "$BACKUP_DIR" || die "백업 폴더를 만들 수 없습니다: $BACKUP_DIR"
        info "기존 항목 백업 → $BACKUP_DIR"
        for name in "${UPDATE[@]}"; do
            cp -a "$LOCAL_SRC/$name" "$BACKUP_DIR/" || die "백업 실패: $name — 중단합니다"
        done
        ok "백업 완료"
    fi

    # 5. 복사 (로봇에만 있는 파일은 지우지 않음)
    warn "══ 복사 중에는 USB 를 뽑지 마세요 ══"
    local -a COPY_FAIL=()
    for name in "${ALL[@]}"; do
        info "로봇으로 복사: $name"
        if run_rsync "${RSYNC_OPTS[@]}" --info=progress2,nonreg0 "$SRC_DIR/$name" "$LOCAL_SRC/"; then
            ok "$name 완료"
        else
            fail "$name 복사 실패"; COPY_FAIL+=("$name")
        fi
    done
    sync

    # FAT USB 에서 새로 들어온 스크립트는 실행권한이 없음 → "#!" 로 시작하는 파일에 실행권한 부여
    # (없으면 symlink-install 된 노드/스크립트가 ros2 run 에서 실행되지 않음)
    if [[ $NOPERM_FS -eq 1 ]]; then
        local n=0 f
        for name in "${ALL[@]}"; do
            while IFS= read -r -d '' f; do
                if [[ "$(head -c 2 "$f" 2>/dev/null)" == '#!' ]]; then chmod +x "$f" && n=$((n + 1)); fi
            done < <(find "$LOCAL_SRC/$name" -type f ! -perm -u+x -not -path '*/.git/*' -print0 2>/dev/null)
        done
        [[ $n -gt 0 ]] && info "실행권한 복구: #! 로 시작하는 파일 ${n}개에 chmod +x"
    fi

    echo
    if [[ ${#COPY_FAIL[@]} -gt 0 ]]; then
        fail "복사 실패 항목: ${COPY_FAIL[*]}"
        [[ -n "$BACKUP_DIR" ]] && fail "복구가 필요하면 백업을 사용하세요: $BACKUP_DIR"
        exit 1
    fi
    ok "가져오기 완료 (빌드는 하지 않았습니다)."
    [[ -n "$BACKUP_DIR" ]] && info "이전 소스 백업: $BACKUP_DIR"

    # 빌드 명령 안내 (폴더 이름과 실제 패키지 이름이 다를 수 있으므로 조회)
    if command -v colcon &>/dev/null; then
        local -a PATHS=() PKGS=()
        for name in "${ALL[@]}"; do [[ -d "$LOCAL_SRC/$name" ]] && PATHS+=("$LOCAL_SRC/$name"); done
        [[ ${#PATHS[@]} -gt 0 ]] && mapfile -t PKGS < <(cd "$WORKSPACE" && colcon list --base-paths "${PATHS[@]}" --names-only 2>/dev/null)
        if [[ ${#PKGS[@]} -gt 0 ]]; then
            echo
            info "빌드하려면:"
            echo "    cd $WORKSPACE && colcon build --symlink-install --packages-select ${PKGS[*]}"
        fi
    fi
}

case "$MODE" in
    export) do_export ;;
    import) do_import ;;
esac
