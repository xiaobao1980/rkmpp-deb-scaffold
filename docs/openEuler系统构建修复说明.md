# openEuler 24.03 LTS SP4（RK3588）系统构建修复说明

> 实测板卡：FriendlyElec CM3588-NAS（RK3588，Mali-G610 MC4，CSF 架构）
> 内核：linux-rockchip 6.1.172-vendor-rk35xx，panthor KMD 绑定 renderD130
> 桌面：UKUI（X11 + lightdm）
> 播放栈：rkmpp-deb-scaffold v2026.10.25-18（openEuler tar.gz 直发路线；-15 变更 B、-16 变更 A、-18 闭包修复随包；-17 不含闭包，Release 已下线）；变更 C（tune 桌面档补算）与变更 D（裸 mpv 直跑包装器）板验通过，待随 -19 入包
> 验证窗口：2026-12-29 ~ 2027-01-01
> 关联 issue：openeuler-rockchip-builds#1（蓝屏根因+门禁）、#2（UKUI 崩溃风暴）、
> rkmpp-deb-scaffold#2（tune 探针误判）

---

## 0. 问题总览

| # | 问题 | 层 | 状态 | 修复位置 |
|---|------|----|------|----------|
| 1 | 10bit 零拷贝播放整幅偏蓝/全黑 | GL 用户态 | **已修** | 镜像 Mesa 25.0.7 注入 + scaffold glfallback 补 panthor 建链 |
| 2 | 静默回落软件渲染无人知晓 | 构建门禁 | **待镜像侧落实** | verify-image.sh 三段门禁（§3） |
| 3 | AV1 零拷贝"起播即整机死机" | 误判 | **已排除** | 系问题 1 的连带症状，GL 修好后 AV1 满速正常 |
| 4 | ffmpeg 10bit NV15 pitch 错位花屏 | 解码输出 | **已修** | rev 10 撤销 `<<=1` 错误补丁，原生 pitch=4864 字节 |
| 5 | AV1 走不了 rkmpp 硬解 | 解码器抢占 | **已修** | mpv.conf `vd=av1` 绕开编入的 libdav1d |
| 6 | `vo=gpu-next` 渲染帧失败 | Mesa/libplacebo | **已规避** | 默认钉 `vo=gpu`；根因在 Mesa 24.2/25.0，27 已修 |
| 7 | UKUI 开机崩溃风暴（黑屏只剩鼠标） | scaffold tune 全局 LD 注入 | **已修**（v2026.10.25-15） | tune 不再写全局 profile.d，改包装脚本局部注入（§5.1） |
| 8 | tune 探针把桌面机误判成 tty 档 | scaffold 探针 | **待修** | issue#2（scaffold）已提 has_desktop() 方案 |
| 9 | panfrost 路线在 vendor 内核 panic | 内核/GPU | **已封死** | 只能走 panthor，勿改 dtb compatible |
| 10 | 探针漏看 /usr/local，mpv 白背 bundle 兜底 mesa | scaffold 探针 | **已修**（v2026.10.25-16） | 候选补 /usr/local + megadrivers 符号判据（变更 A，§5.1） |
| 11 | 桌面壁纸/图标不显示 | peony-qt-desktop | **未修**（上游缺陷，已报 ukui/peony#685） | 与崩溃/ LD / GL 后端无关，桌面视图自身不渲染（§5.1 第二层） |
| 12 | tune 开机跑在 DM 前，桌面机首遍恒误判 tty 落 vo=drm | scaffold tune | **已修**（变更 C，随 -19 出） | late 单元 DM 起来后补算桌面档（§5.2） |
| 13 | 不经 mpv-auto 裸跑 mpv 缺依赖闭包 rc=127 | scaffold 打包 | **已修**（变更 D，随 -19 出） | mpv 直跑包装器 + mpv.bin 真身，同口径局部注入（§5.2 末） |

---

## 1. 蓝屏根因链（三层，逐层排除定位）

### 1.1 第一层：GL 用户态静默软件渲染（真正的根因）

现象：mpv `--hwdec=rkmpp` 播 10bit 片源（HEVC-10/VP9-10/AV1-10，4K HDR），
解码确认走硬（`hwdec-current=rkmpp`、帧率满速），但画面整幅偏蓝或全黑；
8bit（NV12）完全正常。

链条：

1. openEuler 系统 mesa 24.0.3 的 `src/gallium` 没有 CSF 前端
   （`pan_csf.c` 是 mesa-24.1 才引入的），装不出 panthor UMD；
2. 板端 `/usr/local/lib64/dri/*_dri.so` 全是指向 `libdril_dri.so` 的
   14 字节符号链接，当时链接指向的实体不含 panthor 代码；
3. Mesa loader 按驱动名找 `panthor_dri.so` 失败后**静默回落 swrast**，
   无任何报错日志；
4. 软件 GL 撑不住 4K NV15 三平面 dmabuf 导入（`glImageFromDmaBufs` 失败），
   mpv 每帧渲染出错 → 蓝/黑屏。8bit NV12 单亮度面软件路径能凑合，
   所以"看起来只有 10bit 有问题"。

关键教训：**"链接存在但实体缺码"是最阴险的半残态**——目录列表完全正常，
只有 `strings 实体 | grep __driDriverGetExtensions_panthor` 能戳穿。

### 1.2 第二层：scaffold glfallback 缺同一条链接（已修）

glfallback 自带的 Mesa 24.2.8 `libgallium-24.2.8.so` 实际编入了 panthor
（24.2 起 `targets/dril` 对 panfrost 同时产出 panfrost+panthor 两个 DRI 名），
但补链名单只有 `panfrost swrast kms_swrast`，漏了 `panthor`。

板上手工补一条链接立即恢复：

```sh
ln -sf ../libgallium-24.2.8.so \
  /usr/local/share/rk-hwaccel/glfallback/lib/dri/panthor_dri.so
eglinfo -B   # → EGL driver name: panthor ×3
```

scaffold 侧已把 panthor 加进建链与回读校验名单
（build-openeuler-hwaccel.sh「驱动名就位」步骤，提交 5d2b201，
随 v2026.10.25-14 发布）。

### 1.3 第三层：AV1"整机死机"是连带症状（已排除）

GL 修复前 AV1 零拷贝两次挂死整机（无 panic 输出）；panthor 入口修好后，
AV1 零拷贝 12s / 33s 两轮受控测试（串口盯守）全部通过、满速、截图无偏色，
仅 dmesg 一次 `mpp_rkvdec2 ... resetting for err 0x23` 自愈复位。
**不是 MPP/VPU 死穴**。旧 Debian 基线板（同内核 6.1.172-vendor，Mesa 27）
AV1 一直满速正常，交叉印证。

---

## 2. 其余已修项详解

### 2.1 ffmpeg 10bit NV15 pitch（rev 10 撤销错误补丁）

MPP 对 NV15 返回的 `hor_stride=4864` 已是**行字节数**（4800 数据 + 64 padding），
rev 4~9 的补丁把它 `<<=1` 当成像素→字节换算，反而翻倍成 9728，是当时段错误的真凶。
rev 10 撤销补丁、恢复原生 pitch，NV15 拷贝协商真正可用。
上游若自行修复 pitch 换算，门禁会 fail 出声——届时删补丁并升 PKG_REV，切勿叠加。

### 2.2 libdav1d 抢占导致 AV1 不硬解

ffmpeg-rockchip 编入 libdav1d 后其 AV1 解码器优先级高于原生 av1 解码器，
但 libdav1d 不支持 rkmpp hwaccel，命中报
"Your platform doesn't support hardware accelerated AV1 decoding" 逐帧报错。
解法：mpv 配置 `vd=av1` 白名单强制原生解码器，让 rkmpp hwaccel 协商生效。

### 2.3 vo=gpu-next 在 Mesa 24.2/25.0 上渲染失败

`[vo/gpu-next/libplacebo] Failed mapping iformat 32857 to any equivalent pl_fmt`
（32857 = 0x8059 = GL_LUMINANCE16）——gallium 兼容上下文把 R16 单通道面报成
legacy luminance 内部格式，libplacebo 拒绝映射 → "Failed rendering frame!"。
`vo=gpu`（旧渲染器）正常。Mesa 27 已修。**镜像默认 mpv 配置应钉 `vo=gpu`**，
升级 Mesa ≥27 后才可放开 gpu-next。

### 2.4 完整可用的 mpv 配置（openEuler + UKUI/X11 实测）

```ini
hwdec=rkmpp
hwdec-codecs=h264,hevc,vp9,av1
vo=gpu
gpu-context=x11egl
profile=fast
vd=av1
```

四条 4K 片源（H.264 / HEVC-10 / VP9-10 / AV1-10）在此配置下
`hwdec-current=rkmpp` 全绿、截图目检色彩正常。

---

## 3. 镜像侧待落实：panthor 三段门禁（核心交付）

原则：**"有链接没实体"和"静默回落软件渲染"必须在构建/收尾阶段 fail 出声。**

### 3.1 构建期：MESA_TAG 下限硬门禁（integrate-mesa.sh）

RK3588（CSF GPU）家族强制 Mesa ≥ 24.2：24.1 只有 pan_csf 原型，
24.2 起 dril 才把 `panthor_dri.so` 装进 dri 目录：

```sh
case "$FAMILY" in
  rk3588*)
    MVER=$(printf '%s\n' "$MESA_TAG" | sed 's/^mesa-//; s/-.*//')
    awk -v v="$MVER" 'BEGIN{split(v,a,".");
      exit !(a[1]>24 || (a[1]==24 && a[2]>=2)) }' \
      || die "RK3588 需 Mesa>=24.2（panthor UMD 入口），当前 $MVER"
    ;;
esac
```

### 3.2 收尾静态门禁（verify-image.sh）

```sh
check_panthor_umd() {
  local dri=/usr/local/lib64/dri real
  # ① DRI 入口链接存在（dril 大驱动模式下是指向 libdril_dri.so 的符号链接）
  [ -e "$dri/panthor_dri.so" ] \
    || die "缺 $dri/panthor_dri.so —— loader 找不到入口会静默回落 swrast"
  # ② 实体文件真实含 panthor 入口符号（防"有链接没实体"的跨版本错链）
  real=$(readlink -f "$dri/panthor_dri.so") \
    || die "panthor_dri.so 是悬空链接"
  strings -a "$real" | grep -q '__driDriverGetExtensions_panthor' \
    || die "$real 不含 panthor UMD（Mesa<24.2 无 CSF 前端，或链接指错文件）"
}
```

### 3.3 收尾运行时门禁

静态断言挡不住"链接、实体都对但 KMD/dtb 配置错"，最后跑一次真实 EGL：

```sh
# panthor KMD 已绑 renderD130 的前提下（openEuler udev 默认组 render）
su - "$DEFAULT_USER" -c 'eglinfo -B' | grep -q 'driver name: panthor' \
  || die "运行时 EGL 未走 panthor（回落 swrast/kms_swrast）"
```

`eglinfo -B` 的 OpenGL / OpenGL ES 段 driver name 都应为 panthor，
出现 swrast 即不合格。无显示器环境 eglinfo 走 surfaceless 即可，不需要接屏。

### 3.4 附带建议

- 门禁失败时打印 `strings -a "$real" | grep -c __driDriverGetExtensions_`
  的驱动清单，一眼看出实体编进了哪些 DRI 名；
- panfrost 回退项在 vendor 内核上应移除或标注仅限 mainline（见 §4）；
- 桌面镜像收尾加 UKUI 自检：lightdm 起后 60s 内 `pgrep ukui-kwin_x11`
  必须存活，否则串口打 coredumpctl 摘要——"黑屏只剩鼠标"对用户零信息量
  （根因虽已改判为 §5.1 的打包侧 LD 注入，自检门禁仍值得保留，防同类回归）。

---

## 4. panfrost 路线不可行的取证（勿再尝试）

vendor 6.1.172-vendor-rk35xx 内核下，把 dtb 的 `gpu@fb000000` compatible 改成
`arm,mali-valhall-jm` 并规范化 opp-table 后，panfrost 首次 GPU MMIO 访问即触发
`Asynchronous SError Interrupt` 内核 panic（串口取证两次复现，CPU stuck in readl）。
RK3588 的 Mali-G610 是 CSF 架构，JM 驱动路线在此内核上走不通，桌面只能 panthor。

---

## 5. 未决问题

### 5.1 UKUI 开机崩溃风暴（根因已改判，-15 止血 / -16 根治判定）

现象：lightdm 18:45:36 启动后 5 秒内连环 SIGSEGV——ukui-kwin_x11
（1.0.5-8.oe2403sp4）、ukui-panel（3.1.0-14）、ukui-search、ukui-flash-disk、
ukui-volume-control-applet-qt，各崩 3+ 次、systemd 拉起→再崩。
与 GPU 用户态修复状态无关（软件渲染态/硬件渲染态均复现）。

**初判（错）**：kwin 4.x 系老代码在 aarch64+Qt 组合的初始化崩溃，
或 ukui-session-manager 的 D-Bus 时序问题（openeuler-rockchip-builds#2 按此上报）。

**改判（rk3576 适配验证实测，提交 30a8f23）**：真凶是 scaffold 自己的
`rk-hwaccel-tune`——GL_SRC=bundle 时它往 `/etc/profile.d/rk-hwaccel-glfallback.sh`
注入全局 `LD_LIBRARY_PATH` 指向 glfallback 目录；该目录自带
`libglib-2.0`/`libglapi`，被**所有登录进程**优先 LD 加载后 shadow 系统 glib2，
UKUI/Qt 全家桶启动即 SIGSEGV。桌面崩溃风暴是打包侧自伤，不是镜像/上游缺陷。

**修复（v2026.10.25-15）**：
- tune 不再写全局 profile.d，并自愈式删除历史遗留的
  `rk-hwaccel-glfallback.sh`（升级即止血）；
- bundle 环境改由 mpv-auto / ffprobe 包装脚本调 `rk-hwaccel-env`
  做**进程内局部注入**，只影响播放链自身；
- openEuler 镜像路线 `/usr/local/lib64` 已进 ld.so 缓存，手工敲 mpv 不受影响。

装机端若还装了 ≤-14 代 tar 且桌面崩溃：删掉
`/etc/profile.d/rk-hwaccel-glfallback.sh` 后重登即可恢复，或升级到 -15。
openeuler-rockchip-builds#2 应据此改判回评（镜像侧无责）。

**变更 A 根治"为何会落 bundle"（v2026.10.25-16，提交 778b736）**：本镜像把自建
Mesa 25.0.7 装在 `/usr/local/lib64`，而探针的三处候选目录（`SYS_DRIDIR`/GBM 目录/
`DRI_DIRS`）只查发行版路径，整机被判"系统无 GPU 用户态"→ `GL_SRC=bundle`，白背
24.2.8 兜底。变更 A：
- 候选补 `/usr/local/{lib64,lib}/{dri,gbm}`，排在发行版路径之后（stock mesa 优先）；
- 修 megadrivers 同 inode 误杀：mesa 25 的 panfrost/panthor/swrast_dri.so 全指同一
  `libdril_dri.so`，旧"比 inode"把真驱动判成 swrast 别名；同 inode 时再用导出符号
  `__driDriverGetExtensions_<drv>`（grep .so 的 .dynstr，板上不依赖 binutils）裁一刀，
  发行版硬链别名（rockchip_dri.so=swrast 那类）没有该符号照旧拦；
- system 命中 /usr/local 时探针输出 `GL_LIBDIR`，mpv-auto 只对 mpv 子进程局部注入，
  仍不碰全局（与变更 B 同一口径）；`GL_LIBDIR` 需尾随 `glfallback/lib` 依赖闭包
  ——libpipewire/libass 等只随包发布，只给 `/usr/local` 会让 mpv 加载失败
  （-16 首装实测补上，CM3588 双 rkvdec ~15% 负载 4K 播放通过后入源码）。

板端实测（CM3588）：新探针输出 `GL_SRC=system GL_DRIVER=panfrost
GL_LIBDIR=/usr/local/lib64`——本镜像路线上 bundle 路径从此不再触发，mpv 直接用
镜像 Mesa 25.0.7。

**第二层遗留（未修，与本崩溃无关）**：崩溃修好后"无壁纸/无桌面图标"是
peony-qt-desktop（peony-3.10.0）桌面视图自身不渲染：桌面窗口是 `_NORMAL` 型
640×480，外部强制 `_DESKTOP` 型 + 铺满映射后，硬件/软件 GL 两路仍只画空框；
杀掉 ukui-kwin 后 root 壁纸立现（kwin 强制合成把它刷黑，且 fork 无视
`[Compositing] Enabled=false`）。与 LD_LIBRARY_PATH、GL 后端、scaffold 均无关，
属 UKUI 独立缺陷，已另向上游报 issue（[ukui/peony#685](https://github.com/ukui/peony/issues/685)）。

### 5.2 tune 探针桌面误判（issue：rkmpp-deb-scaffold#2；已修：变更 C）

`rk-hwaccel-tune.service` 用自身环境的 `DISPLAY/WAYLAND_DISPLAY` 判桌面，
systemd 系统服务上下文里恒为空 → 桌面机被误判成无头 tty 档 → 落 `vo=drm` →
mpv 与 X 抢 DRM master 挂死。修复方案（已随 issue 提交）：

```sh
has_desktop() {
  systemctl is-active --quiet lightdm gdm sddm 2>/dev/null && return 0
  ls /tmp/.X11-unix/X* >/dev/null 2>&1 && return 0
  loginctl list-sessions --no-legend 2>/dev/null | grep -aqE 'x11|wayland' && return 0
  return 1
}
```

外加时序处理：tune.service `After=display-manager.service` + `Wants=`，
或 DM unit 为 enabled（哪怕 inactive）即按"将要有桌面"处理并在 DM 起后重跑。

**修复落地（变更 C，两遍补算）**：开机主单元保持 `Before=display-manager` 不动——
权限/组/ld.so 这些与会话无关的动作必须赶在桌面读配置前落地，误判交给第二遍解决：

- 新增 `rk-hwaccel-tune-late.service`（`After=graphical.target display-manager.service`、
  `WantedBy=graphical.target`），跑 `rk-hwaccel-tune --reason=desktop`：先等图形会话
  真实出现（X socket / wayland socket，上限 60s），再走探针重算并覆盖 mpv.conf 为
  真实桌面档。无头机 graphical.target 照样到达，超时后按 tty 重算、与首遍结论一致，
  无副作用；
- 首遍遇到 "DM 已 enabled 但会话未起" 时日志明说"桌面档由 late 单元补算"，
  不再让人对着 vo=drm 猜原因。

板端验证（CM3588 热部署新 tune + late 单元后整机重启）：

- 首遍 `触发=boot 会话=tty 档位=rk-drm-gl`，日志打出 "DM=lightdm 已启用但图形会话
  未起…late 单元补算（变更 C）"；
- 26s 后 late 单元起跑（会话已起，等待环立即命中），mpv.conf 终态
  `触发: desktop 档位: rk-x11-gpu`；
- 带 LD 的裸 mpv 按全局配置（vo=gpu-next + x11egl）6 秒播放 rc=0——§5.2 的
  "与 X 抢 DRM master 挂死"场景消除；kwin 存活正常。

**新发现（已随变更 D 修复）**：板上系统无 pipewire（`ldconfig -p` 0 命中），
libpipewire 只随 glfallback 发布，而变更 B 后全局不再挂 LD——从桌面终端直接跑
`mpv <片源>`（不经 mpv-auto）曾 rc=127 起不来。**变更 D 修法**：staging 末端把
ELF 真身挪为 `/usr/local/bin/mpv.bin`，原位放 bash 包装器——按 mpv-auto 同一口径
eval 探针的 `GL_LIBDIR/GL_DRIDIR/GL_VKICD` 注入后 exec 真身；`RK_MPV_WRAPPED` 标记
防重入（mpv-auto/探针已注入时直通，包装器自身跑探针前先置标记，探针回查 mpv 不递归）。
只动 mpv 进程环境，全局依旧不碰（变更 B 口径）。
板验（CM3588 热部署）：裸 `mpv --length=8`（无 LD、iot+X 环境）rc=0、双 rkvdec
~16% 硬解实证；包装开销 0.8s/次；mpv-auto 回归 rc=0 且决策日志无二次探测。

### 5.3 跨版本 loader 混搭的运气成分

当前镜像的兜底逻辑是"glfallback 缺链接时 loader 回落到镜像
/usr/local/lib64/dri 的 Mesa 25.0.7"。24.2.8 loader + 25.0.7 驱动实测能工作，
但这不是设计意图。v2026.10.25-14 起 glfallback 自带 panthor 链接，
不再依赖镜像 Mesa 版本——**装机验证时以 -14 代 tar 为准**。

v2026.10.25-16 起（变更 A），本镜像路线探针直接判 `GL_SRC=system` 并把
`/usr/local/lib64` 整套同源注入 mpv 子进程，不再依赖"24.2.8 loader 回落到镜像
驱动"的运气。装机验收口径相应改为：`rk-hwaccel-env | grep '^GL_SRC='` 期望
`"system"`（仍出 bundle 即探针没认出来，先报本仓 issue）。

注意：-16/-17 两代的变更 A 首版缺 `GL_LIBDIR` 依赖闭包（纯 /usr/local 注入下 mpv
加载 libpipewire 失败），-18 起随包修复——装机验收请以 **-18 代 tar** 为准。

---

## 6. 复现与验收清单

```sh
# ① GL 后端（装机后第一优先级）
eglinfo -B | grep 'driver name'          # 期望 panthor，出现 swrast 即不合格
strings -a "$(readlink -f /usr/local/lib64/dri/panthor_dri.so)" \
  | grep -c __driDriverGetExtensions_panthor   # 期望 >=1

# ② 四条 4K 片源硬解 + 截图目检
mpv --no-config --hwdec=rkmpp --vo=gpu --gpu-context=x11egl \
    --profile=fast --start=15 <片源>
# IPC: get_property hwdec-current → rkmpp；截图无偏蓝/偏黑

# ③ tune 档位（桌面机）
grep -r "vo=" /usr/local/etc/mpv /etc/mpv ~/.config/mpv 2>/dev/null
# 桌面机最终生效档必须是 vo=gpu，vo=drm 即踩 §5.2

# ④ 开机桌面存活
pgrep -c ukui-kwin_x11                   # 期望 1；0 即踩 §5.1
```

---

## 7. v2026.10.25-14 发布核验（2027-01-01）

tag 优先流程首次全绿代次，核验结果：

| 核验项 | 结果 |
|---|---|
| openEuler 流水线自动进 Release（permissions 修复首验） | ✓ 成功，无需手动补挂 |
| Release 全套资产 | ✓ 10 deb + tar.gz + sha256 + install.sh + VERIFY.txt 齐 |
| deb 包号与 tag 对齐 | ✓ 全部 2026.10.25-14（rev 错位一代已纠正） |
| tar 内 panthor 链接 | ✓ glfallback/lib/dri/panthor_dri.so → ../libgallium-24.2.8.so |
| 链接实体真含 panthor | ✓ libgallium strings 命中 __driDriverGetExtensions_panthor ×2 |
| tar sha256 校验 | ✓ OK（47,700,205 字节，rk-hwaccel-local-20261231-1835） |

意义：本代 tar 自带 panthor 入口，装机后**不再依赖镜像 Mesa 版本**；
此前"-13 tar 摘链仍正常"靠的是镜像 Mesa 25.0.7 兜底（§5.3），现在双保险齐。

遗留观察项：本代 openEuler 编译耗时约 96 分钟（上代 16 分钟），结论成功但
耗时异常——托管 runner 波动或脚本某步变慢，下代再观察。

## 8. 时间线

| 日期 | 事件 |
|------|------|
| 2026-12-29 | 五发行版 deb 矩阵代次发布；CM3588-NAS 装机摸底 |
| 2026-12-30 | 10bit 蓝屏排查：panfrost 路线串口取证失败→锁定 panthor；镜像注入 Mesa 25.0.7；glfallback 手工补链验证；-13 tag 发布（openEuler Release 资产因缺 permissions 失败，后补） |
| 2026-12-31 | UKUI 崩溃风暴 coredump 取证；tune 探针误判定位；三份 issue 发布；工作流补 permissions |
| 2027-01-01 | 四片源全量复测通过（含 AV1 受控重试）；"重刷+装 -13 tar"模拟实验（摘链仍正常，靠镜像 Mesa 25.0.7 兜底）；PKG_REV 对齐 rev 14 发新代次；issue#1 补三段门禁细节 |
| 2027-01-01（晚） | v2026.10.25-14 两条流水线全绿，Release 全套资产首次自动齐（§7 核验表） |
| 2027-01-01（更晚） | rk3576 适配验证把 UKUI 崩溃风暴改判为 tune 全局 LD 注入自伤；-15 代修复（提交 30a8f23），§5.1 同步改判 |
| 2027-01-01（最新） | -15 tar 流水线绿（14 分钟）；变更 A 提交并打 tag -16（run 53079212229），板端三场景回归全过；§5.1 补两层结论（崩溃已修 / 壁纸图标=peony 桌面视图独立缺陷） |
| 2027-01-01（深夜） | -17 流水线绿但不含闭包修复（tag 被并行会话占用）；闭包补漏入源码（5d13af9）后 -18（20428d9）两条流水线全绿，Release 自动重建为 Latest；用户删除全部旧 Release（git tag 留档）；README 直链统一指 releases/latest、VERIFY.txt 生成文案按变更 A 口径更新 |
| 2027-01-01（最深夜） | -18 正式 tar 板端全点复验通过（探针 system+闭包、profile.d 干净、4K H265 rc=0 双 rkvdec ~15%），板侧热修残留清除；变更 C 落地：late 单元桌面档补算 + 首遍"待补算"日志，板端整机重启两遍链路验证通过；发现裸 mpv 缺 libpipewire 闭包的新缺口（§5.2 末，候选变更 D） |
