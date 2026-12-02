#!/usr/bin/env bash
# Lattice 备份：一致性导出 → 加密 → 提交到私有仓库
#
# 用法：
#   ./lattice-backup.sh             正常执行
#   DRY_RUN=1 ./lattice-backup.sh   只生成到本地，不提交推送
#
# 配置来自 $LATTICE_BACKUP_CONF（默认 ~/.config/lattice/backup.env），见 backup.env.example。
# 退出码：0 成功；1 配置/前置失败；2 导出失败；3 已有实例在运行；4 推送失败

set -uo pipefail

CONFIG="${LATTICE_BACKUP_CONF:-$HOME/.config/lattice/backup.env}"
if [[ -f "$CONFIG" ]]; then
  set -a
  # shellcheck disable=SC1090
  . "$CONFIG"
  set +a
fi

BACKUP_REMOTE="${BACKUP_REMOTE:-}"
WORKDIR="${BACKUP_WORKDIR:-$HOME/.local/share/lattice-backup}"
KEEP="${BACKUP_KEEP:-8}"
SITE="${BACKUP_SITE:-$(hostname -s 2>/dev/null || echo unknown)}"
OV_ENABLE="${OV_ENABLE:-1}"
OV_INCLUDE_VECTORS="${OV_INCLUDE_VECTORS:-1}"
LANGFUSE_PG_DSN="${LANGFUSE_PG_DSN:-}"
EXTRA_FILES="${EXTRA_FILES:-}"
PLAIN="${LATTICE_BACKUP_PLAIN:-0}"
DRY_RUN="${DRY_RUN:-0}"
LOG_FILE="${BACKUP_LOG:-$WORKDIR/backup.log}"

REPO_DIR="$WORKDIR/repo"
STAGING=""
LOCK_DIR="$WORKDIR/.lock"

mkdir -p "$WORKDIR"
touch "$LOG_FILE" 2>/dev/null || true

log() {
  local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
  printf '%s\n' "$msg" >&2
  printf '%s\n' "$msg" >>"$LOG_FILE" 2>/dev/null || true
}

die() {
  local code="$1"
  shift
  log "失败：$*"
  cleanup
  exit "$code"
}

cleanup() {
  [[ -n "$STAGING" && -d "$STAGING" ]] && rm -rf "$STAGING"
  rmdir "$LOCK_DIR" 2>/dev/null || true
}

sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

file_size() {
  if stat -f%z "$1" >/dev/null 2>&1; then stat -f%z "$1"; else stat -c%s "$1"; fi
}

# ---------- 加密 ----------
encrypt_file() {
  local src="$1" dst="$2"
  if [[ -n "${AGE_RECIPIENT:-}" ]] && command -v age >/dev/null 2>&1; then
    age -r "$AGE_RECIPIENT" -o "$dst" "$src" || return 1
    log "加密：age"
  elif [[ -n "${LATTICE_BACKUP_PASS:-}" ]]; then
    LATTICE_BACKUP_PASS="$LATTICE_BACKUP_PASS" openssl enc -aes-256-cbc -pbkdf2 -iter 200000 \
      -salt -pass env:LATTICE_BACKUP_PASS -in "$src" -out "$dst" || return 1
    log "加密：openssl aes-256-cbc（无认证，靠 sha256 校验）"
  elif [[ "$PLAIN" == "1" ]]; then
    cp "$src" "$dst" || return 1
    log "警告：明文备份（LATTICE_BACKUP_PLAIN=1）"
  else
    log "错误：没有可用的加密手段。安装 age、设置 LATTICE_BACKUP_PASS，或显式 LATTICE_BACKUP_PLAIN=1"
    return 1
  fi
  [[ -s "$dst" ]] || { log "错误：加密产物为空 $dst"; return 1; }
}

# ---------- 前置检查 ----------
preflight() {
  command -v git >/dev/null 2>&1 || die 1 "缺少 git"
  [[ -n "$BACKUP_REMOTE" ]] || die 1 "BACKUP_REMOTE 未配置"

  if [[ "$PLAIN" != "1" && -z "${LATTICE_BACKUP_PASS:-}" && -z "${AGE_RECIPIENT:-}" ]]; then
    die 1 "未配置加密：设置 LATTICE_BACKUP_PASS 或 AGE_RECIPIENT，或显式允许明文"
  fi
}

take_lock() {
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    log "已有备份实例在运行，退出"
    exit 3
  fi
  trap cleanup EXIT INT TERM
}

# ---------- 仓库 ----------
sync_repo() {
  if [[ -d "$REPO_DIR/.git" ]]; then
    # 配置里换了远端时，本地副本要跟着换，否则会一直推旧地址
    git -C "$REPO_DIR" remote set-url origin "$BACKUP_REMOTE"
    git -C "$REPO_DIR" pull --ff-only >/dev/null 2>&1 || log "警告：pull 失败，按本地当前状态继续"
  else
    git clone --quiet "$BACKUP_REMOTE" "$REPO_DIR" || die 1 "克隆备份仓库失败：$BACKUP_REMOTE"
  fi
}

# ---------- 产物 ----------
make_ovpack() {
  [[ "$OV_ENABLE" == "1" ]] || { log "跳过 OpenViking（OV_ENABLE=0）"; return 0; }

  if ! command -v ov >/dev/null 2>&1; then
    log "错误：找不到 ov 命令，无法导出 OpenViking"
    return 1
  fi

  local out="$STAGING/plain/openviking.ovpack"
  if [[ "$OV_INCLUDE_VECTORS" == "1" ]]; then
    ov backup "$out" --include-vectors >>"$LOG_FILE" 2>&1 || { log "错误：ov backup 失败"; return 1; }
  else
    ov backup "$out" >>"$LOG_FILE" 2>&1 || { log "错误：ov backup 失败"; return 1; }
  fi

  [[ -s "$out" ]] || { log "错误：ovpack 为空"; return 1; }
  log "OpenViking 导出完成：$(file_size "$out") 字节"
}

make_pg_dump() {
  [[ -n "$LANGFUSE_PG_DSN" ]] || { log "跳过 Langfuse（未配置 LANGFUSE_PG_DSN）"; return 0; }

  command -v pg_dump >/dev/null 2>&1 || { log "警告：缺少 pg_dump，跳过 Langfuse"; return 0; }

  local out="$STAGING/plain/langfuse-pg.dump"
  pg_dump -Fc -d "$LANGFUSE_PG_DSN" -f "$out" >>"$LOG_FILE" 2>&1 || { log "错误：pg_dump 失败"; return 1; }
  [[ -s "$out" ]] || { log "错误：pg_dump 产物为空"; return 1; }
  log "Langfuse Postgres 导出完成：$(file_size "$out") 字节"
}

make_config_tar() {
  [[ -n "$EXTRA_FILES" ]] || { log "跳过配置归档（EXTRA_FILES 为空）"; return 0; }

  local list="" f
  for f in $EXTRA_FILES; do
    # 展开 ~ 与通配符
    for real in $f; do
      [[ -e "$real" ]] && list="$list $real"
    done
  done
  [[ -n "$list" ]] || { log "警告：EXTRA_FILES 均不存在，跳过"; return 0; }

  # shellcheck disable=SC2086
  tar -czf "$STAGING/plain/config.tar.gz" -P $list >>"$LOG_FILE" 2>&1 || { log "错误：tar 失败"; return 1; }
  log "配置归档完成：$(file_size "$STAGING/plain/config.tar.gz") 字节"
}

build_manifest() {
  local manifest="$STAGING/plain/manifest.json"
  local first=1
  {
    printf '{\n'
    printf '  "site": "%s",\n' "$SITE"
    printf '  "created_at": "%s",\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    printf '  "host": "%s",\n' "$(hostname 2>/dev/null || echo unknown)"
    printf '  "openviking_include_vectors": %s,\n' "$OV_INCLUDE_VECTORS"
    printf '  "files": [\n'
    for f in "$STAGING/plain"/*; do
      case "$f" in *manifest.json) continue ;; esac
      [[ $first -eq 1 ]] || printf ',\n'
      first=0
      printf '    {"name": "%s", "bytes": %s, "sha256": "%s"}' \
        "$(basename "$f")" "$(file_size "$f")" "$(sha256 "$f")"
    done
    printf '\n  ]\n}\n'
  } >"$manifest"
}

# ---------- 入库 ----------
publish() {
  local dest="$REPO_DIR/$SITE/$(date '+%Y-%m-%d')"
  rm -rf "$dest"
  mkdir -p "$dest"

  cp "$STAGING"/enc/* "$dest"/ 2>/dev/null || true
  cp "$STAGING/plain/manifest.json" "$dest/manifest.json" || die 2 "清单缺失"

  if [[ "$DRY_RUN" == "1" ]]; then
    log "DRY_RUN=1：产物已生成于 $dest，未提交"
    return 0
  fi

  git -C "$REPO_DIR" add -A || die 4 "git add 失败"
  if git -C "$REPO_DIR" diff --cached --quiet; then
    log "无变化，跳过提交"
    return 0
  fi
  git -C "$REPO_DIR" commit -q -m "backup: $SITE $(date '+%Y-%m-%d %H:%M')" || die 4 "commit 失败"
  git -C "$REPO_DIR" push --quiet origin HEAD || die 4 "推送失败（本地提交已保留，下次重试）"
  log "已推送到 $BACKUP_REMOTE"
}

apply_retention() {
  local dir="$REPO_DIR/$SITE"
  [[ -d "$dir" ]] || return 0

  local count
  count=$(ls -1 "$dir" | wc -l | tr -d ' ')
  [[ "$count" -gt "$KEEP" ]] || return 0

  local remove_n=$((count - KEEP))
  local victims
  victims=$(ls -1 "$dir" | sort | sed -n "1,${remove_n}p")
  log "清理超出保留的 $remove_n 份：$(echo "$victims" | tr '\n' ' ')"

  [[ "$DRY_RUN" == "1" ]] && return 0

  for v in $victims; do
    git -C "$REPO_DIR" rm -r -q "$SITE/$v" || log "警告：删除 $v 失败"
  done
  git -C "$REPO_DIR" commit -q -m "backup: 清理旧备份（保留 $KEEP 份）" || true
  git -C "$REPO_DIR" push --quiet origin HEAD || log "警告：清理提交推送失败"
}

# ---------- 主流程 ----------
main() {
  log "===== 开始：site=$SITE ====="
  preflight
  take_lock

  STAGING="$WORKDIR/staging.$$"
  mkdir -p "$STAGING/plain" "$STAGING/enc" || die 1 "创建临时目录失败"

  sync_repo

  make_ovpack || die 2 "OpenViking 导出失败"
  make_pg_dump || die 2 "Langfuse 导出失败"
  make_config_tar || die 2 "配置归档失败"

  build_manifest

  local f base
  for f in "$STAGING/plain"/*; do
    [[ -e "$f" ]] || continue
    base=$(basename "$f")
    case "$base" in manifest.json) continue ;; esac
    encrypt_file "$f" "$STAGING/enc/$base.enc" || die 1 "加密失败：$base"
  done

  publish
  apply_retention
  log "===== 完成 ====="
}

main "$@"
