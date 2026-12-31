# [issue 草稿] rkmpp-deb-scaffold · rk-hwaccel-tune 开机探针把"有桌面"误判成 tty 档，落 vo=drm 与 X 抢 DRM master

> 目标仓库：xiaobao1980/rkmpp-deb-scaffold（hwaccel-local/build-openeuler-hwaccel.sh 的 tune 探针）
> 严重度：中高——桌面镜像上开机时序不凑巧就把桌面播放链拖死

## 现象

openEuler CM3588-NAS（UKUI/X11 + lightdm）上，`rk-hwaccel-tune.service`
开机自跑时把自己环境里的 `DISPLAY/WAYLAND_DISPLAY` 当判据。systemd 系统服务
上下文里这俩**天然为空**，于是"有桌面在跑"的机器被误判成无头 tty 档，
落地 `vo=drm`（GLES 直出）进共享 mpv 配置。此后 mpv 一启动就去抢 DRM master，
与正在持有 scanout 的 X 服务器对撞——mpv 挂死，桌面场景下必须手动改回
`vo=gpu + gpu-context=x11egl` 才能用。

## 实测经过（2026-12-31 ~ 2027-01-01）

- 板端现象即"mpv 起播整机画面冻住"，当时误记为渲染器问题；
- 用户档 `~/.config/mpv/mpv.conf` 钉死 `vo=gpu-next/x11egl` 才压过 tune 档位
  （见 docs/CM3588-NAS-mpv-rkmpp-4K播放检测报告.md 同代排查记录）；
- 探针代码里【变更 27】已把"桌面会话"从 tty 档排除，但判据用的是
  **进程自身环境变量**（build-openeuler-hwaccel.sh 第 1127~1133 行附近：
  `if [ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]`），对 systemd 服务上下文
  永远为真，等于没判。

## 建议修复

探针在自身环境为空时，改为探测**系统级桌面存在性**，任一命中即按桌面会话处理
（主档 vo=gpu/x11egl，不写 vo=drm）：

```sh
has_desktop() {
  # 1) 图形 display-manager 在跑
  systemctl is-active --quiet lightdm gdm sddm 2>/dev/null && return 0
  # 2) X socket 存在（覆盖非 systemd 托管的 startx 会话）
  ls /tmp/.X11-unix/X* >/dev/null 2>&1 && return 0
  # 3) 有活动的图形 loginctl 会话
  loginctl list-sessions --no-legend 2>/dev/null | grep -aqE 'x11|wayland' && return 0
  return 1
}
```

注意时序竞争：tune.service 可能跑在 lightdm **起来之前**（本次实测即如此）。
建议二选一：
1. tune.service `After=display-manager.service` + `Wants=`（弱依赖，装不上
   DM 的无头机不受影响）；
2. 或探针发现 DM unit 为 enabled（哪怕 inactive）也按"将要有桌面"处理，
   并在 DM 启动后由 udev/systemd path 单元重跑一次 tune。

## 影响面

所有"桌面发行版 + 本 scaffold"组合（openEuler UKUI 已实测踩中；
deepin/UKUI、Ubuntu+GNOME 的 arm 镜像同风险）。无头直出机不受影响。

## 复现

```sh
# 桌面镜像开机后：
systemctl cat rk-hwaccel-tune | head          # 确认服务在 lightdm 之前跑完
grep -r "vo=drm" /usr/local/etc/mpv /etc/mpv 2>/dev/null   # tune 落地的档位
mpv <任意片>   # 画面冻住 / mpv 不退出，Ctrl+C 无效（DRM master 冲突）
```
