#!/usr/bin/env bash
# 0바이트 / 0으로 채워진 파일 검사 (USB 를 해제하지 않고 뽑았을 때 생기는 손상 찾기)
#
# 사용법:
#   ./check_zero_bytes.sh                 ~/robot_ws/src 전체 검사
#   ./check_zero_bytes.sh <경로> [...]    지정한 폴더(또는 파일)만 검사
#   ./check_zero_bytes.sh -a              원래 비어 있는 게 정상인 파일도 목록으로 보여 줌
#   ./check_zero_bytes.sh -h              도움말
#
# 검사 항목:
#   1. 빈 파일 (크기 0)
#      - 정상: __init__.py, resource/<패키지명>, COLCON_IGNORE, .gitkeep, py.typed 등 (원래 비어 있음)
#      - 손상: git 저장소 안의 파일인데 git 원본(HEAD)에는 내용이 있음
#      - 확인 필요: 그 밖의 빈 파일
#   2. 내용 전체가 0x00 (NUL) 인 파일 → 손상 (크기는 맞는데 데이터가 안 써짐)
#   3. 텍스트 파일(.py .yaml .xml .launch 등)인데 0x00 이 섞여 있음 → 손상 (일부가 0으로 덮임)
#
# build/ install/ log/ .git/ 폴더는 검사하지 않습니다.
# 종료 코드: 0 = 손상 없음, 1 = 손상 의심 파일 있음, 2 = 사용법 오류

set -uo pipefail
export LC_ALL=C

SHOW_ALL=0
PATHS=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -a) SHOW_ALL=1 ;;
        -h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
        -*) echo "알 수 없는 옵션: $1 (도움말: -h)" >&2; exit 2 ;;
        *) PATHS+=("$1") ;;
    esac
    shift
done
[[ ${#PATHS[@]} -gt 0 ]] || PATHS=("$HOME/robot_ws/src")
for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] || { echo "경로가 없습니다: $p" >&2; exit 2; }
done

if [[ -t 1 ]]; then R='\033[1;31m'; G='\033[1;32m'; Y='\033[1;33m'; B='\033[1;34m'; N='\033[0m'
else R=''; G=''; Y=''; B=''; N=''; fi

# 검사 대상 파일 목록 (NUL 구분). build/install/log/.git 은 건너뜀
list_files() {   # 추가 find 조건을 인자로
    find "${PATHS[@]}" \( -type d \( -name .git -o -name build -o -name install -o -name log \) -prune \) \
        -o -type f "$@" -print0 2>/dev/null
}

# 원래 비어 있는 것이 정상인 파일인지
normal_empty() {
    local f="$1" base parent
    base="$(basename "$f")"; parent="$(basename "$(dirname "$f")")"
    case "$base" in
        __init__.py|py.typed|COLCON_IGNORE|AMENT_IGNORE|CATKIN_IGNORE|.gitkeep|.keep|.placeholder) return 0 ;;
    esac
    # ament 패키지 표식: <패키지>/resource/<패키지명> (확장자 없음)
    [[ "$parent" == resource && "$base" != *.* ]] && return 0
    return 1
}

# git 저장소 안에서 추적 중인 파일이면 HEAD 원본 크기를 출력 (아니면 아무것도 출력 안 함)
git_head_size() {
    local f="$1" dir top rel
    command -v git &>/dev/null || return 0
    dir="$(dirname "$f")"
    top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 0
    rel="$(realpath --relative-to="$top" "$f")"
    git -C "$top" cat-file -s "HEAD:$rel" 2>/dev/null || true
}

BAD=()      # 손상 의심
CHECK=()    # 확인 필요
NORMAL=()   # 정상 (원래 비어 있음)

printf "${B}[INFO]${N} 검사 경로: %s\n" "${PATHS[*]}"

# ---- 1. 빈 파일 ----
n_files=$(list_files | tr -cd '\0' | wc -c)
while IFS= read -r -d '' f; do
    hs="$(git_head_size "$f")"
    if [[ -n "$hs" && "$hs" -gt 0 ]]; then
        BAD+=("빈 파일 (git 원본은 ${hs} 바이트): $f")
    elif normal_empty "$f"; then
        NORMAL+=("$f")
    elif [[ -n "$hs" ]]; then
        NORMAL+=("$f  (git 원본도 빈 파일)")
    else
        CHECK+=("빈 파일: $f")
    fi
done < <(list_files -size 0)

# ---- 2. 내용 전체가 0x00 ----
# grep -L '[^\x00]' = 0x00 이 아닌 바이트가 하나도 없는 파일 (첫 정상 바이트에서 바로 멈추므로 빠름)
while IFS= read -r -d '' f; do
    BAD+=("내용 전체가 0x00 ($(stat -c %s "$f") 바이트): $f")
done < <(list_files -size +0 | xargs -0 -r grep -LZaP '[^\x00]' 2>/dev/null)

# ---- 3. 텍스트 파일에 0x00 섞임 ----
TEXT_EXT=(py yaml yml xml launch json txt cfg ini sh bash cpp cc cxx c h hpp hh cmake md rst
          urdf xacro sdf msg srv action rviz lua csv toml repos service conf)
NAME_ARGS=( \( -name CMakeLists.txt -o -name package.xml -o -name setup.cfg )
for e in "${TEXT_EXT[@]}"; do NAME_ARGS+=( -o -name "*.$e" ); done
NAME_ARGS+=( \) )
while IFS= read -r -d '' f; do
    # 전체가 0x00 인 파일은 2번에서 이미 보고함
    grep -qaP '[^\x00]' "$f" 2>/dev/null || continue
    size=$(stat -c %s "$f")
    first=$(grep -baoP '\x00' "$f" 2>/dev/null | head -1 | cut -d: -f1)
    nul=$(tr -cd '\000' < "$f" | wc -c)
    if [[ -n "$first" ]] && ! tail -c +$((first + 1)) "$f" | grep -qaP '[^\x00]'; then
        # 앞부분은 글자, 뒤쪽은 전부 0x00 → 저장 중 전원 차단/USB 제거로 끝부분이 안 써진 경우
        how="앞 ${first} 바이트만 정상, 끝 ${nul} 바이트가 0x00 - 뒤가 잘림"
    else
        how="처음 위치 ${first:-?} 바이트, 0x00 총 ${nul} 바이트 - 중간이 깨짐"
    fi
    BAD+=("텍스트 파일에 0x00 섞임 (전체 ${size} 바이트, ${how}): $f")
done < <(list_files -size +0 "${NAME_ARGS[@]}" | xargs -0 -r grep -lZaP '\x00' 2>/dev/null)

# ---- 결과 ----
echo
printf "${B}[INFO]${N} 검사한 파일 %s개 / 원래 비어 있는 정상 파일 %s개\n" "$n_files" "${#NORMAL[@]}"
if [[ $SHOW_ALL -eq 1 && ${#NORMAL[@]} -gt 0 ]]; then
    printf "${G}[정상]${N} 원래 비어 있는 파일:\n"
    printf '    %s\n' "${NORMAL[@]}"
fi
if [[ ${#CHECK[@]} -gt 0 ]]; then
    printf "${Y}[확인 필요]${N} %s개 (원래 비어 있을 수도 있음 - 원본과 비교해 보세요):\n" "${#CHECK[@]}"
    printf '    %s\n' "${CHECK[@]}"
fi
if [[ ${#BAD[@]} -gt 0 ]]; then
    printf "${R}[손상 의심]${N} %s개 - 원본(다른 로봇/USB/git)에서 다시 복사하세요:\n" "${#BAD[@]}"
    printf '    %s\n' "${BAD[@]}"
    exit 1
fi
printf "${G}[ OK ]${N} 손상 의심 파일 없음\n"
exit 0
