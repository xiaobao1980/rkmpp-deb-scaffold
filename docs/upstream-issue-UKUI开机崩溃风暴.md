# [issue 草稿] openeuler-rockchip-builds · UKUI 桌面开机即崩溃风暴（kwin/panel/search 连环 SIGSEGV，黑屏只剩鼠标）

> 目标仓库：xiaobao1980/openeuler-rockchip-builds（integrate-desktop.sh 产物）
> 严重度：高——首次开机桌面不可用

## 现象

RK3588 桌面镜像重启进 lightdm 后，屏幕黑底只有鼠标箭头。
lightdm.service 显示 active，X 服务器在跑（/tmp/.X11-unix/X0 存在），
但 `pgrep -c ukui-kwin_x11` = 0——合成器与桌面组件全部崩了。

## 证据（2026-12-31 18:45，CM3588-NAS，openEuler 24.03 LTS SP4 aarch64）

lightdm 18:45:36 启动，**5 秒内**桌面全家桶连环 SIGSEGV（coredumpctl）：

```
18:45:42  SIGSEGV  /usr/bin/ukui-kwin_x11                  (ukui-kwin-x11-1.0.5-8.oe2403sp4)
18:45:44  SIGSEGV  /usr/bin/ukui-panel                     (ukui-panel-3.1.0-14.oe2403sp4)
18:45:46  SIGSEGV  /usr/bin/ukui-flash-disk
18:45:48  SIGSEGV  /usr/bin/ukui-panel        （第二轮重试再崩）
18:45:50  SIGSEGV  /usr/bin/ukui-volume-control-applet-qt
18:45:50  SIGSEGV  /usr/bin/ukui-search
...（panel/search/flash-disk 各崩 3+ 次，systemd 拉起→再崩）
```

- 崩溃时间窗与 lightdm 启动完全重合，非用户操作触发；
- 与 GPU 用户态无关：panthor DRI 修复前后（软件渲染态 / 硬件渲染态）均复现；
- 手工 `systemctl restart lightdm` 后偶发能进桌面（时序相关），不稳定。

## 疑点方向

1. ukui-kwin-x11 1.0.5 在 aarch64 + Qt 版本组合上的初始化崩溃
   （KDE kwin 4.x 系老代码，RK 平台无成熟验证）；
2. 崩溃风暴疑似共同上游：ukui-session-manager 3.1.0-7 拉起的
   D-Bus 服务未就绪时各组件解引用空指针；
3. 需要带调试符号的 bt 定位：`coredumpctl gdb 1039`（本次板端无 gdb，未取栈）。

## 建议

1. 镜像收尾 `verify-image.sh` 增加桌面自检：lightdm 起后 60s 内
   `pgrep ukui-kwin_x11` 必须存活，否则在串口/控制台打出 coredumpctl 摘要——
   现在这种"黑屏只剩鼠标"对用户零信息量；
2. 收集各 SIGSEGV 的带符号栈（装 ukui-*-debuginfo），向 UKUI 上游报；
3. 评估默认桌面切到 UKUI wayland 档或 UKUI 3.2 系（若 openEuler 有包）。

## 复现

```sh
reboot
# 进 lightdm 后 1 分钟内在另一台机器上：
ssh root@<板> 'pgrep -c ukui-kwin_x11; coredumpctl list --no-pager | grep -c ukui'
# 期望 1 / 实际 0 / 崩溃计数 10+
```
