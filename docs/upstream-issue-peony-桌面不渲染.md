# [issue 草稿] openeuler-rockchip-builds · UKUI 桌面壁纸/图标不显示——peony-qt-desktop 桌面视图自身不渲染（与崩溃风暴无关的第二层问题）

> 目标仓库：xiaobao1980/openeuler-rockchip-builds（integrate-desktop.sh 产物）
> 上游归属：peony-qt-desktop（peony-3.10.0，UKUI 桌面组件）
> 严重度：中——桌面可用但观感残缺（无壁纸、无桌面图标），首次开机体验差
> 前置：本问题在开机崩溃风暴（issue#2，已改判为打包侧 LD 注入并修复）解决之后
> 依然稳定复现，是独立缺陷，勿与 SIGSEGV 风暴混谈

## 现象

RK3588 桌面镜像（openEuler 24.03 LTS SP4，UKUI/X11 + lightdm）正常进桌面后：

- 壁纸不显示：桌面区域纯黑/纯灰；
- 桌面图标不显示：首页无"计算机/主目录/回收站"图标；
- 面板、菜单、应用窗口全部正常——只有"桌面视图"这一层是空的。

## 证据（2027-01-01，CM3588-NAS 实测）

1. **窗口属性就不对**：peony-qt-desktop 创建的桌面窗口是
   `_NET_WM_WINDOW_TYPE_NORMAL` 类型、尺寸 640×480——正常应为
   `_NET_WM_WINDOW_TYPE_DESKTOP` 型且铺满整个 screen；
2. **强制修正后仍不渲染**：用外部工具把该窗口改成 `_DESKTOP` 型并
   强制映射铺满 1920×1080（X 侧确认 IsViewable）之后，
   硬件 GL 与 `LIBGL_ALWAYS_SOFTWARE=1` 软件 GL 两条路径都**只画空框**，
   壁纸与图标层依然空白——排除 GL 后端因素；
3. **杀合成器见真相**：杀掉 ukui-kwin 进程后，X root window 上配置的
   壁纸立即可见——说明内容一直在 root 层，是 peony 桌面窗口盖在上面
   画了个空框；且 ukui-kwin 强制合成把 root 壁纸刷黑，其配置项
   `[Compositing] Enabled=false` 在本 fork 中被无视；
4. **与 LD/GL 污染无关**：在删除全局 profile.d LD 注入（-15 修复）与
   探针改判 `GL_SRC=system`（-16 变更 A）之后复现依旧，
   `eglinfo -B` 报 panthor 正常。

## 疑点方向

1. peony-qt-desktop 3.10.0 在 X11 后端创建桌面窗口的窗口类型/几何初始化
   缺陷（`_DESKTOP` 型没设上、640×480 默认尺寸没走 screen 几何）；
2. 桌面视图的渲染管线（QQuickView/QOpenGLWidget 嵌 X 窗口）在
   aarch64 + Qt 组合下初始化失败但不报错，退化成空框；
3. kwin fork 无视 `Enabled=false` 的强制合成，可能是壁纸路径的第二处
   独立问题（root 壁纸被合成层遮黑）。

## 建议

1. **上游报告**：向 UKUI 上游（peony-qt / ukui-kwin）报本缺陷，
   附窗口属性对比（`xprop -id <桌面窗>` 的 `_NET_WM_WINDOW_TYPE` 与
   几何）和"杀 kwin 见 root 壁纸"的对照实验；
2. **镜像侧现状缓解**（可选）：桌面镜像默认关闭 peony 桌面视图
   （UKUI 设置项或 dconf 键），壁纸走 root window（`feh --bg-fill` /
   xfdesktop 类方案），至少保证壁纸可见；图标缺失如实标注已知问题；
3. **调试路线**：peony-3.10.0 无 debuginfo，需先向 openEuler 侧要
   peony-qt-debuginfo 包才能取带符号栈；gdb 治本路线暂被此卡住；
4. 若短期无解，评估默认桌面组件切换（如仅用 panel + thunar 桌面，
   或 UKUI 3.2 系若有包）。

## 复现

```sh
# 桌面会话内（已装 -15/-16 修复后的 scaffold，排除 LD 干扰）：
xdotool search --class peony-qt-desktop getwindowgeometry
xprop -id <上一步窗口ID> _NET_WM_WINDOW_TYPE
# 实际：_NET_WM_WINDOW_TYPE_NORMAL，640x480；期望：_NET_WM_WINDOW_TYPE_DESKTOP 铺满

# 强制改型铺满后仍空框：
wmctrl -i -r <ID> -b add,below && xdotool windowsize <ID> 1920 1080
# 壁纸/图标依旧不显示（硬件 GL 与 LIBGL_ALWAYS_SOFTWARE=1 两路同测）

# 对照：
kill $(pgrep ukui-kwin_x11)
# root 壁纸立现 → 内容在 root 层，peony 桌面窗是盖上面的空框
```

## 环境

- 板卡：FriendlyElec CM3588-NAS（RK3588，Mali-G610 MC4，panthor）
- 镜像：openEuler 24.03 LTS SP4 + linux-rockchip 6.1.172-vendor-rk35xx
- 桌面：UKUI（ukui-kwin-x11 1.0.5-8 / ukui-panel 3.1.0-14 / peony-qt-desktop 3.10.0）
- 排查日期：2027-01-01（rk3576 适配验证会话）
