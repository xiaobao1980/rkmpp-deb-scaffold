# [issue 正文] ukui/peony#685（GitHub 已提）· 同文补报 Gitee openkylin/peony

> GitHub 版：https://github.com/ukui/peony/issues/685（官方 org，但代码 2022-09 后停摆）
> 主阵地：https://gitee.com/openkylin/peony —— UKUI 现由 openKylin 社区演进（最后 push 2026-12-23），
> 板上 3.10.0 属这条 3.x 血统；Gitee 提单需登录，正文如下原样粘贴即可。

---

**标题**：peony-qt-desktop 3.10 桌面窗口为 _NORMAL 型 640×480 且从未映射：无壁纸无图标（openEuler 24.03 SP4 / Qt 5.15.10）

## 环境

- peony 3.10.0（openEuler 包 `peony-3.10.0-8.oe2403sp4.aarch64`，进程 `/usr/bin/peony-qt-desktop -w -d`）
- ukui-kwin-x11 1.0.5-8.oe2403sp4 / ukui-session-manager 3.1.0-7 / qt5-qtbase 5.15.10-17
- openEuler 24.03 LTS SP4，RK3588 板（Mesa 硬件 GL 与 `LIBGL_ALWAYS_SOFTWARE=1` 两路均复现，与 GPU/驱动无关）
- 1920×1080 单屏 X11 会话（lightdm 自动登录）

## 现象

进入 UKUI 桌面后：无壁纸、无桌面图标，只剩面板。`peony-qt-desktop` 进程存活不退出、无崩溃。

## 证据

`xwininfo -root -tree`（桌面窗既不是 `_DESKTOP` 型、尺寸停在 640×480、而且从未映射）：

```
0xe00007 "桌面": ("peony-qt-desktop" "桌面")  640x480+0+0  +0+0
```

`xprop -id 0xe00007`：

```
_NET_WM_WINDOW_TYPE(ATOM) = _NET_WM_WINDOW_TYPE_NORMAL
Map State: IsUnMapped
```

## 已做的排查实验

1. 用外部工具把该窗强制改为 `_NET_WM_WINDOW_TYPE_DESKTOP`、resize 铺满 1920×1080 并映射，窗口变 `IsViewable` 后**仍然只画空框**（无壁纸、无图标）——说明不只是窗口属性设错，桌面视图本身没渲染出内容；
2. `LIBGL_ALWAYS_SOFTWARE=1` 重跑，同样空框——排除 GL 驱动路径；
3. 排除环境污染：与 `LD_LIBRARY_PATH` 等库路径注入无关（干净登录会话同样复现）；
4. 杀掉 `ukui-kwin_x11` 后 root 窗口壁纸立现——kwin（fork）强制合成把未渲染的桌面刷黑，且该 fork 无视 `[Compositing] Enabled=false`，这是叠加观感的第二个问题，但根因在 peony 桌面视图不渲染。

## 疑点方向

- 桌面 `QWindow`/`QWidget` 没有走 `_NET_WM_WINDOW_TYPE_DESKTOP` 设置与屏幕几何同步的代码路径（640×480 是 Qt 默认窗口尺寸，疑似 `show()` 前几何/类型设置时序问题，或在无 `xcb` 桌面接管信号的会话里走了普通窗口分支）；
- 桌面视图渲染内容依赖的壁纸服务/信号（ukui-session-manager DBus）在会话里未就绪时静默空帧，无日志可查。

## 复现

```sh
# openEuler 24.03 LTS SP4 装 ukui 组并进桌面后：
xwininfo -root -tree | grep peony-qt-desktop   # 期望 _DESKTOP 型全屏，实际 _NORMAL 640x480 IsUnMapped
```

烦请确认 3.10 分支上桌面窗类型/几何的设置路径，以及是否有已知修复提交。谢谢！
