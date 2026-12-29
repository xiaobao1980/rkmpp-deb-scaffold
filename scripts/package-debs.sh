#!/usr/bin/env bash
# 双 deb 组装：rkmpp-stack（运行栈）+ mpv-rkmpp（播放器）
# 输入：/stack /mpvstage /VERSION /DISTRO /PINS /src/packaging /src/scripts/rkmpp-verify
# 输出：/out/<包>_<版本>_<发行版>_arm64.deb
set -euo pipefail

VER="$(cat /VERSION)"
OUT=/out
PKG=/src/packaging
# staging 目录由 build.sh 产出；这里给默认值，避免 set -u 下直接 unbound 中断
STACK="${STACK:-/stack}"
MPVST="${MPVST:-/mpvstage}"
mkdir -p "$OUT"

# 发行版标记：build.sh 写 /DISTRO（源头是 Dockerfile ARG DISTRO_TAG）。单独跑本脚本时
# 从 /etc/os-release 自认（deepin 的 codename 是 crimson，对齐产物命名映射成 deepin25）。
if [ -f /DISTRO ]; then
  DISTRO="$(cat /DISTRO)"
elif [ -r /etc/os-release ]; then
  . /etc/os-release
  case "${ID:-unknown}" in
    deepin)  DISTRO="deepin${VERSION_ID:-25}" ;;
    unknown) DISTRO="unknown" ;;
    *)       DISTRO="${VERSION_CODENAME:-unknown}" ;;
  esac
else
  DISTRO="unknown"
fi

[ -d "$STACK/usr/local" ] || { echo "FATAL: $STACK 为空，构建阶段未产出 staging"; exit 1; }
[ -d "$MPVST/usr/local" ] || { echo "FATAL: $MPVST 为空，构建阶段未产出 staging"; exit 1; }

# 可复现构建：把 mtime 钉死到「版本日期」（= ffmpeg 上游 commit 日）。
# 不设的后果是实测到的：同样 pin、同样内容，两次构建出两个不同 SHA256 的 deb——
# 因为 dpkg-deb 会把 staging 里的文件 mtime（= 构建时刻）和 ar 成员头时间写进包里，
# 于是 xz 压缩后的字节数也跟着变（实测 9248224 vs 9253320，解包 diff 逐字节相同）。
# 设了 SOURCE_DATE_EPOCH 后 dpkg-deb 把所有 mtime 钳到该时刻，同 pin 必出同字节。
# 不用 `date -d "2026.10.25 00:00:00"`：这个点分日期 + 时间的写法在 bookworm 的
# GNU date 上实测返回非零（首跑就是被这里拦下的），换成 strptime 显式 ISO 解析，无歧义。
VER_DATE="${VER%%-*}"                                # 2026.10.25-1 → 2026.10.25
read -r SOURCE_DATE_EPOCH SDE_ISO < <(python3 -c \
  'import sys,datetime as D; d=sys.argv[1].replace(".","-"); t=D.datetime.strptime(d,"%Y-%m-%d").replace(tzinfo=D.timezone.utc); print(int(t.timestamp()), t.strftime("%Y-%m-%dT%H:%M:%SZ"))' \
  "$VER_DATE") || true
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
  echo "FATAL: 无法从版本号 $VER 推出 SOURCE_DATE_EPOCH（期望 <YYYY.MM.DD>-<rev>）"; exit 1
fi
export SOURCE_DATE_EPOCH
# 变量后紧跟全角字符时必须用 ${VAR}：macOS 自带 bash 3.2 会把全角括号吞进变量名
# （报 unbound variable），本地自测因此踩过；加花括号后两边行为一致。
echo "[打包] SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH}（${SDE_ISO:-?}）"

# xz 多线程会按块切分输入，-T1 与 -T4 的输出字节数不同 → 跨机器不可复现，必须锁 1 线程。
# --threads-max 是 dpkg 1.21.10+ 的开关，老版本没有，探测后再加，避免硬编依赖。
# 这里不用 `dpkg-deb --help | grep -q`：命中即退会让上游吃 SIGPIPE，pipefail 下反被判失败
# （§8 里那条坑的同一个形状），改成先落变量再匹配。
DPKG_BUILD_OPTS=(--root-owner-group)
DPKG_DEB_HELP="$(dpkg-deb --help 2>&1 || true)"
case "$DPKG_DEB_HELP" in
  *--threads-max*) DPKG_BUILD_OPTS+=(--threads-max=1) ;;
esac

# Depends 由包内 ELF 实际链接的系统库反查：逐个 ldd → 取 /usr/local 之外的解析路径 →
# dpkg -S 找所属包 → 去重排序。矩阵化后每个发行版用自己的基座编译（noble/trixie 起
# libasound2/libgnutls30 已随 time_t64 迁移改名 libasound2t64/libgnutls30t64，靠 Provides
# 兜旧写法终究是跨发行版脆弱点），反查让 Depends 天然贴合本发行版的真实 SONAME 表。
# /usr/local 路径 = 本栈自带（mpp/rga/libplacebo/ffmpeg/libdisplay-info），一律排除；
# 任何 "not found" 或查不到属主的系统库都显式失败，不允许静默漏依赖。
derive_deps() {
  local stage="$1" f path rp pkg unresolved="" bad=0 deps=""
  while IFS= read -r f; do
    while IFS= read -r path; do
      case "$path" in
        /usr/local/*|/lib/ld-linux*) continue ;;
      esac
      # deepin25 基座不是 merged-usr：ldd 报出 /lib/aarch64-linux-gnu/xxx 软链路径，
      # 而 dpkg 路径库里记录的是 /usr/lib/... 真身，直接 -S 查会 miss 属主。
      # 先按原路径查，miss 再按 readlink -f 规范化后的真身路径补查。
      # 外层 || true 是必须的：dpkg-query 查不到时返回非零，pipefail + set -e 会让
      # 赋值直接杀掉整个脚本（deepin25 首跑就死在这，FATAL 诊断行一条都没打出来）。
      rp="$(readlink -f "$path" 2>/dev/null || printf '%s' "$path")"
      pkg="$( { dpkg-query -S "$path" 2>/dev/null || dpkg-query -S "$rp" 2>/dev/null || true; } \
             | cut -d: -f1 | LC_ALL=C sort | sed -n 1p )"
      if [ -n "$pkg" ]; then
        deps+="$pkg"$'\n'
      else
        unresolved+="  $f -> $path（无所属包）"$'\n'; bad=1
      fi
    done < <(ldd "$f" 2>/dev/null | awk '$2=="=>" && $3 ~ /^\// {print $3}')
    local nf
    nf="$( { ldd "$f" 2>/dev/null || true; } | awk '/not found/{printf "%s ", $1}')"
    if [ -n "$nf" ]; then
      unresolved+="  $f -> not found: $nf"$'\n'; bad=1
    fi
  done < <(find "$stage" -type f -exec file {} + 2>/dev/null | awk -F: '/ELF/{print $1}')
  if [ "$bad" = 1 ]; then
    echo "FATAL: 动态依赖解析异常（漏依赖或容器状态不完整）："
    printf '%s' "$unresolved"
    exit 1
  fi
  printf '%s' "$deps" | sed '/^$/d' | LC_ALL=C sort -u | paste -sd, - | sed 's/,/, /g'
}

assemble() {
  local name="$1" stage="$2"
  local root="/tmp/debroot-$name"
  local sysdeps deb
  sysdeps="$(derive_deps "$stage")"
  echo "[依赖反查] $name: $sysdeps"
  rm -rf "$root"
  mkdir -p "$root/DEBIAN"
  cp -a "$stage/." "$root/"

  sed -e "s/@VERSION@/$VER/g" -e "s|@SYSTEM_DEPS@|$sysdeps|" \
    "$PKG/$name/DEBIAN/control" > "$root/DEBIAN/control"
  cp "$PKG/$name/DEBIAN/postinst" "$root/DEBIAN/postinst"
  chmod 755 "$root/DEBIAN/postinst"
  # postrm：卸载后刷 ldconfig，清掉 /usr/local 库的缓存残留
  if [ -f "$PKG/$name/DEBIAN/postrm" ]; then
    cp "$PKG/$name/DEBIAN/postrm" "$root/DEBIAN/postrm"
    chmod 755 "$root/DEBIAN/postrm"
  fi
  # 可选的 conffiles（mpv-rkmpp 用它声明 /etc/mpv/mpv.conf）
  if [ -f "$PKG/$name/DEBIAN/conffiles" ]; then
    cp "$PKG/$name/DEBIAN/conffiles" "$root/DEBIAN/conffiles"
    chmod 644 "$root/DEBIAN/conffiles"
  fi

  # 包内构建指纹：记录原生编译的发行版 / glibc / 上游 pin。多发行版矩阵产物互不通用，
  # 装机端（rkmpp-verify / 说明书 §3）用 DISTRO= 拒绝拿错的产物；两包各自带一份，
  # 放 /usr/local/share/<pkg>/ 不与系统路径相撞。
  mkdir -p "$root/usr/local/share/$name"
  {
    echo "PKG=$name"
    echo "VERSION=$VER"
    echo "ARCH=arm64"
    echo "DISTRO=$DISTRO"
    echo "GLIBC=$(ldd --version 2>/dev/null | sed -n 1p | awk '{print $NF}')"
    echo "SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH"
    # /PINS 每行 "名称 sha" → "UPSTREAM_名称_commit=sha"，结构化并入
    [ -f /PINS ] && sed 's/^/UPSTREAM_/; s/ /_commit=/' /PINS
  } > "$root/usr/local/share/$name/build-info"
  chmod 644 "$root/usr/local/share/$name/build-info"

  # dpkg-deb --build 不会自己算 Installed-Size（那是 dpkg-gencontrol 的活），
  # 缺这个字段 apt 会把安装体积显示成 0，这里按 staging 实际占用（KB）补上。
  local ksize
  ksize="$(du -sk "$root" | cut -f1)"
  awk -v s="$ksize" '/^Description:/{print "Installed-Size: " s} {print}' \
    "$root/DEBIAN/control" > "$root/DEBIAN/control.tmp"
  mv "$root/DEBIAN/control.tmp" "$root/DEBIAN/control"

  deb="$OUT/${name}_${VER}_${DISTRO}_arm64.deb"
  dpkg-deb "${DPKG_BUILD_OPTS[@]}" --build "$root" "$deb"
  echo "[打包] $deb"
}

# rkmpp-stack：附带板端验机脚本
install -Dm755 /src/scripts/rkmpp-verify "$STACK/usr/local/sbin/rkmpp-verify"
# rkmpp-stack：udev 权限规则（rockchip-multimedia-config 缺失时补齐 MPP/RGA 的 video 组授权）
install -Dm644 "$PKG/rkmpp-stack/99-rkmpp-permissions.rules" \
  "$STACK/etc/udev/rules.d/99-rkmpp-permissions.rules"
# mpv-rkmpp：附带系统级默认配置（唯一来源 = 仓库根目录 mpv-rk35xx.conf，
# 它同时是给用户参考的通用版；装成 /etc/mpv/mpv.conf 并声明为 conffile）
MPV_CONF=/src/mpv-rk35xx.conf
[ -f "$MPV_CONF" ] || { echo "FATAL: 缺少 $MPV_CONF（唯一来源配置）"; exit 1; }
install -Dm644 "$MPV_CONF" "$MPVST/etc/mpv/mpv.conf"
assemble rkmpp-stack "$STACK"
assemble mpv-rkmpp  "$MPVST"

echo "$VER" > "$OUT/VERSION"
echo "$DISTRO" > "$OUT/DISTRO"
echo "============================================================"
ls -lh "$OUT"
echo "产物 SHA256（同 pin + 同基座镜像 digest 重编应逐字节一致，不一致说明可复现性被破坏）："
sha256sum "$OUT"/*.deb
echo "版本一致性检查（两包必须同号）："
dpkg-deb -f "$OUT/rkmpp-stack_${VER}_${DISTRO}_arm64.deb" Package Version
dpkg-deb -f "$OUT/mpv-rkmpp_${VER}_${DISTRO}_arm64.deb"  Package Version Depends
echo "build-info 抽查（DISTRO 必须等于本基座标记 $DISTRO）："
dpkg-deb --fsys-tarfile "$OUT/rkmpp-stack_${VER}_${DISTRO}_arm64.deb" \
  | tar -xO ./usr/local/share/rkmpp-stack/build-info
