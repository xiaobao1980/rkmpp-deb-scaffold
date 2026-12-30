# CM3588-NAS mpv + rkmpp 4K 播放检测报告

- 检测日期：2026-12-30（复测），首次摸底 2026-12-29
- 检测人：xiaobao1980（自动化协助：Qoder）
- 结论速览：**四条 4K 片源（H.264 8bit / HEVC·VP9·AV1 10bit HDR）全部走
  `hwdec=rkmpp` 零拷贝硬解成功，画面目视正常，导出帧与软件解码逐字节一致。**
  同板 VLC 3.0 与 Debian Chromium 156 均无硬解路径（见 §8）。

---

## 1. 板卡与系统信息

| 项目 | 值 |
| --- | --- |
| 主机名 | cm3588-nas（192.168.60.234） |
| 板卡 | FriendlyElec **CM3588-NAS**（SoC：Rockchip **RK3588**，`compatible=friendlyelec,cm3588 rockchip,rk3588`） |
| 内核 | `6.1.172-vendor-rk35xx` SMP（Rockchip vendor 508x 系内核） |
| 发行版 | Armbian-unofficial 27.02.0-trunk（基座 **Debian 13 trixie**，glibc 2.41） |
| CPU | 8 核 aarch64（4×A76 @2.35GHz + 4×A55 @1.8GHz，CPU part 0xd05 可见） |
| 内存 | 16 GiB（检测时 10 GiB 空闲） |
| 根盘 | `/dev/mmcblk1p1` 29G（已用 28%，EXT4） |
| GPU | Mali-**G610 MC4**，Mesa **27.0.0~git2026102512** panfrost 驱动，OpenGL ES 3.1 / GL core 3.1 |
| 显示会话 | X11（`DISPLAY=:0`）+ **XFCE4**（xfce4-session），Xv 适配器为 GLAMOR 软件模拟 |
| 硬解设备节点 | `/dev/mpp_service`、`/dev/rga`（udev 规则 `99-rkmpp-permissions.rules` 授权 video 组） |
| V4L2 节点 | 仅 `/dev/video0` = `stream_hdmirx`（HDMI 采集口，**不是** rkvdec 解码节点） |

## 2. 被测软件栈

| 包 | 版本 | 说明 |
| --- | --- | --- |
| rkmpp-stack | `2026.10.25-11`（trixie） | MPP + librga + ffmpeg-rockchip，装到 `/usr/local`，与系统库隔离 |
| mpv-rkmpp | `2026.10.25-11`（trixie） | mpv v0.41.0 + rkmpp hwdec 补丁（rkmpp / rkmpp-copy / rkmpp-zero） |
| 运行时配置 | `/etc/mpv/mpv.conf` | rev 11 包安装后热改为 `hwdec=rkmpp`（等效 rev 12 默认，见 §7.4） |

**上游 pin**（`/usr/local/share/rkmpp-stack/build-info`，同批 deb 可复现构建锚点）：

```
UPSTREAM_mpp_commit      = ca9b2db9bd37f7b77f181bb3601ec71a4a41d330
UPSTREAM_rga_commit      = 1d330cc28551943bed3380261a5a9c6fbd58ff53
UPSTREAM_ffmpeg_commit   = e6fd228e1e2be00f9a4e1f003b287a72d252a55d（ffmpeg-rockchip 9.0 系分支）
UPSTREAM_mpv_commit      = 41f6a645068483470267271e1d09966ca3b9f413（v0.41.0）
UPSTREAM_libplacebo_commit = 64c1954570f1cd57f8570a57e51fb0249b57bb90（v6.338.2）
```

**链接隔离核验**（`ldd /usr/local/bin/mpv`）：全部指向包内
`/usr/local/lib/ffmpeg-rkmpp/libav{codec,format,filter,util}.so`（Lavc 63）与
`/usr/local/lib/librockchip_mpp.so.1`，无 `not found`，不触碰系统
`libavcodec.so.61`。这是"本包只影响 mpv、不影响 VLC 等系统播放器"的直接证据。

## 3. 测试片源（`/home/xiaobao/视频/`，ffprobe 实测）

| 文件 | 编码 | Profile | 分辨率 | 帧率 | 位深 / pix_fmt | HDR 传递函数 |
| --- | --- | --- | --- | --- | --- | --- |
| 4K-Chimei-inn-60mbps.mp4 | H.264 | High | 3840×2160 | 29.97 | 8bit yuv420p | bt709（SDR） |
| Uzbekistan-4K-HDR_fantav.com.mkv | HEVC | Main 10 | 3840×2160 | 60 | 10bit yuv420p10le | **SMPTE ST 2084（PQ）** |
| 【4K-HDR】京都之秋-Nikon-Z9-演示片｜LinksVP9.mkv | VP9 | Profile 2 | 3840×2160 | 29.97 | 10bit yuv420p10le | **HLG（arib-std-b67）** |
| AV1-COSTA-RICA-IN-4K-60fps-HDR.mp4 | AV1 | Main | 3840×2160 | 59.94 | 10bit yuv420p10le | **SMPTE ST 2084（PQ）** |

四条覆盖 rkmpp 全部主力解码路径：8bit NV12、10bit NV15 零拷贝、PQ/HLG 两种 HDR、
以及 dav1d 冲突场景（AV1）。

## 4. 检测方法与工具

1. **硬解路径判定**：mpv AF_UNIX IPC（`--input-ipc-server`）起播 5 秒后
   `get_property hwdec-current`——值为 `rkmpp` 即零拷贝硬解生效；同时读
   `video-codec`、`estimated-vf-fps` 核对满帧。
2. **硬件在忙核验**：播放时 `sudo fuser /dev/mpp_service`——有 PID 即 MPP 硬解在用。
3. **像素级正确性**：IPC `screenshot-to-file` 导出 PNG，与"同片软解
   （`--hwdec=no`）同时间点导出帧"做 `cmp` 逐字节比对。
4. **屏幕目视**：板接显示器实际观看（排除"导出正常、上屏偏色"类渲染问题）。
5. **dmabuf 布局取证**：导出帧 fd 的 `hor_stride` 打印，验证 NV15 行距单位（§7.1）。

## 5. 复测结果（2026-12-30，本包 -11 + hwdec=rkmpp）

| 片源 | hwdec-current | 解码器 | 帧率表现 | 屏幕目视 |
| --- | --- | --- | --- | --- |
| 4K-Chimei（H.264 8bit） | **rkmpp** | h264_rkmpp | 满速 | 正常 |
| Uzbekistan（HEVC 10bit PQ） | **rkmpp** | hevc_rkmpp | 满速 | 正常（色彩无偏蓝/花斑） |
| 京都之秋（VP9 10bit HLG） | **rkmpp** | vp9_rkmpp | 满速 | 正常 |
| AV1-COSTA-RICA（AV1 10bit PQ） | **rkmpp** | av1（原生，vd=av1 锁定） | 满速 | 正常 |

像素级比对（当日早些时候）：10bit 零拷贝导出 PNG（4K，49,768,560 字节）
与软件解码同帧导出 **0 字节差异**。

## 6. 生效配置摘要（`/etc/mpv/mpv.conf`）

```ini
vo=gpu
gpu-api=opengl
opengl-es=auto
profile=fast          # 4K 流畅的关键，实测删掉必掉帧
hwdec=rkmpp           # 零拷贝（rev 12 起为包默认）
hwdec-codecs=all
vd=av1                # 绕开 libdav1d（§7.2）
cache=yes / cache-secs=30
slang=zh,chi,zho,eng
```

## 7. 历史问题与根因记录（本代包修复链）

### 7.1 10bit 零拷贝蓝屏 —— pitch 补丁误判（rev 4~9 引入，rev 10 撤销）
- 旧结论"NV15 的 `mpp_frame_get_hor_stride()` 返回像素数、需 `pitch <<= 1`"是**错的**。
- dmabuf 实锤：3840 宽 NV15 返回 `hor_stride=4864 = 4800（3840×15/8 数据）+ 64（对齐）`，
  单位本就是字节；上游 `rkmpp_export_frame()` 直接赋值即正确。
- `<<=1` 把 pitch 翻倍成 9728 → `planes[1].offset`/linesize 全错 → 10bit 零拷贝蓝屏、
  拷贝路径 imgutils 断言/段错误。**rev 10 撤销后 §5 全部恢复正常。**
- ⚠ 换 SoC（如 RK3576）或换内核需重跑 dmabuf dump 验证 stride 单位再下结论。

### 7.2 AV1 无法硬解 —— libdav1d 抢占（rev 11 修复）
- 本包 ffmpeg 编入 `--enable-libdav1d`，dav1d 解码优先级高于 ffmpeg 原生 av1，
  但 dav1d 不支持 rkmpp hwaccel → 逐帧报
  `Your platform doesn't support hardware accelerated AV1 decoding` →
  `Failed to get pixel format`，AV1 完全无法硬解。
- 修复：配置写 `vd=av1` 精确选中原生解码器。代价：AV1 软解回退时比 dav1d 慢
  （4K AV1 软解本就不可用，可接受）。

### 7.3 系统配置从未被读取 —— sysconfdir 错位（rev 11 修复）
- meson `--prefix=/usr/local` 时 sysconfdir 默认 `/usr/local/etc`，而 deb conffile
  装在 `/etc/mpv/mpv.conf` → 包配置形同虚设。
- 修复：mpv 构建加 `--sysconfdir=/etc`。openEuler tar 路径经核实无此问题
  （CONF_DIR=/usr/local/etc/mpv 与默认 sysconfdir 一致）。

### 7.4 rkmpp-copy 的 P010 在 panfrost 上渲染偏色（rev 12 改默认）
- 拷回路径数据本身正确（15bpp→P010 高位对齐解包已修），但 mpv 将 P010 16bit
  纹理交 panfrost GL 渲染出现花斑/posterize。
- 零拷贝路径（解码帧直接以 NV15 进 GPU 采样）无此问题且逐字节正确 →
  rev 12 默认从 `rkmpp-copy` 改回 `hwdec=rkmpp`，copy 降级为备选注释。

## 8. 同板其它播放器的硬解现状（对照组）

| 播放器 | 硬解？ | 依据 |
| --- | --- | --- |
| mpv（本包） | ✅ rkmpp 零拷贝，四格式全通 | §5 |
| VLC 3.0.24 | ❌ 纯软解 | 链接系统 `libavcodec.so.61`，与本包零交集；播放时 `/dev/mpp_service`、`/dev/video*` 均未占用；系统 ffmpeg 虽含 v4l2m2m 解码器但 VLC 3.0 不选用；10bit HDR 播放偏蓝属 VLC 自身限制 |
| Chromium 156（Debian trixie） | ❌ 软解 | 二进制编入 V4L2 解码，但 vendor 内核**无 rkvdec V4L2 M2M 节点**（唯一 /dev/video0 是 hdmirx）；VA-API 亦无 panfrost 驱动 → 回退 ffmpeg 软解 |

## 9. 快速排障命令

```bash
# 硬解是否在跑
sudo fuser -v /dev/mpp_service
# mpv 实际选中的解码路径（IPC）
mpv --input-ipc-server=/tmp/m.sock <片源> &
echo '{"command":["get_property","hwdec-current"]}' | socat - UNIX-CONNECT:/tmp/m.sock
# 期望 "data":"rkmpp"；若为 null 则是软解
# 强制拷回/软解做 A/B
mpv --hwdec=rkmpp-copy <片源>   # P010 偏色备选（§7.4）
mpv --hwdec=no <片源>           # 软解参考帧
# 版本与 pin
cat /usr/local/share/rkmpp-stack/build-info
```

## 10. 遗留事项

1. ~~板端目前装 **-11 deb + 热改配置**，与 -12 默认等效；建议下次方便时装 -12
   让 `/etc/mpv/mpv.conf` 由 dpkg 接管（Release: `v2026.10.25-12`，五发行版资产已核验）。~~
   **✅ 已闭环（2026-12-30）**：`rkmpp-stack` / `mpv-rkmpp` 均升级至 `2026.10.25-12`
   （trixie，MD5 `2d00b2f3…` / `acb8a13e…` 与发布资产一致），postinst 自检通过；
   `/etc/mpv/mpv.conf` 已由包接管为 -12 默认（旧热改配置留档 `mpv.conf.dpkg-old`），
   复测四条片源 `hwdec-current` 全部 `rkmpp`、满帧率。§2/§5 记录的为升级前 -11 状态。
2. RK3576（openEuler 路径）的 10bit 零拷贝 **尚无板上数字**，openEuler 脚本已按
   本结论撤销 pitch 补丁并改为"先试后退"，装机后需复跑 §4 全套检测确认。
3. Panfrost 对 P010 纹理渲染偏色（§7.4）未上游修复前，`rkmpp-copy` 只作应急备选。

---
*数据来源：cm3588-nas 实机 SSH 采集（2026-12-30）+ rkmpp-deb-scaffold 发布记录
（GitHub Actions run 52679126115 / 52724633403）。*
