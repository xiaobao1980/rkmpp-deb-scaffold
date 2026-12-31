# [issue 草稿] openeuler-rockchip-builds · RK3588 桌面 10bit 零拷贝播放蓝屏 —— panthor 用户态入口缺失

> 目标仓库：xiaobao1980/openeuler-rockchip-builds
> 关联仓库：xiaobao1980/rkmpp-deb-scaffold（glfallback 侧修复已合入）
> 状态建议：已定位根因，镜像侧 Mesa 25.0.7 注入已修复，建议补 verify 门禁

## 现象

openEuler 24.03 LTS SP4 RK3588 桌面镜像（CM3588-NAS，Mali-G610 MC4）上，
mpv `--hwdec=rkmpp` 零拷贝播放 10bit 片源（HEVC-10 / VP9-10 / AV1-10，4K HDR）：

- 解码器确认走硬（`hwdec-current=rkmpp`、`fuser /dev/mpp_service` 有 PID、帧率满速）；
- 但屏幕/截图整幅偏蓝或全黑；8bit 片源（NV12）完全正常。

## 根因链（三层，逐层排除定位）

1. **GL 用户态静默软件渲染（真正的蓝屏根因）**
   镜像早期版本的 Mesa 用户态没有可用的 panthor DRI 入口：
   - openEuler 系统 mesa 24.0.3 的 `src/gallium` 根本没有 CSF 前端
     （pan_csf.c 是 mesa-24.1 才引入的），装不出 panthor UMD；
   - 板端 `/usr/local/lib64/dri/*_dri.so` 全是指向 `libdril_dri.so` 的 14 字节
     符号链接，而当时链接指向的实体不含 panthor 代码 → loader 按驱动名找
     `panthor_dri.so` 失败 → **静默回落 swrast**（无任何报错）。
   软件 GL 撑不住 4K NV15 三平面 dmabuf 导入（`glImageFromDmaBufs` 失败），
   mpv 每帧渲染出错 → 蓝/黑屏。8bit NV12 单亮度面软件路径能凑合，所以看似正常。

2. **rkmpp-deb-scaffold glfallback 缺同一条链接（已修）**
   glfallback 自带的 Mesa 24.2.8 `libgallium-24.2.8.so` 实际编入了 panthor
   （24.2 起 `targets/dril` 对 panfrost 同时产出 panfrost+panthor 两个 DRI 名），
   但补链名单只有 `panfrost swrast kms_swrast`，漏了 `panthor`。
   板上手工补一条链接立即恢复：
   ```sh
   ln -sf ../libgallium-24.2.8.so \
     /usr/local/share/rk-hwaccel/glfallback/lib/dri/panthor_dri.so
   eglinfo -B   # → EGL driver name: panthor ×3
   ```
   之后 HEVC-10 / VP9-10 / AV1-10 零拷贝全部硬解出图正常（截图目检通过）。
   scaffold 侧已把 panthor 加进建链与回读校验（build-openeuler-hwaccel.sh
   Step「驱动名就位」）。

3. **AV1 零拷贝"起播即整机死机"是同一根因的连带症状（已排除）**
   GL 修复前 AV1 零拷贝两次挂死整机（无 panic 输出）；panthor 入口修好后，
   AV1 零拷贝 12s/33s 两轮受控测试全部通过、满速、截图无偏色，仅 dmesg 一次
   `mpp_rkvdec2 ... resetting for err 0x23` 自愈复位。**不是 MPP/VPU 死穴**，
   旧 Debian 基线板（同内核 6.1.172-vendor，Mesa 27）AV1 一直满速正常可交叉印证。

## 交叉证据：panfrost 路线在本内核不可行

vendor 6.1.172-vendor-rk35xx 内核下，把 dtb 的 `gpu@fb000000` compatible 改成
`arm,mali-valhall-jm` 并规范化 opp-table 后，panfrost 首次 GPU MMIO 访问即触发
`Asynchronous SError Interrupt` 内核 panic（串口取证两次复现，CPU stuck in readl）。
RK3588 桌面路线只能走 panthor，镜像侧应保证 panthor 用户态完整。

## 对 openeuler-rockchip-builds 的建议

1. **verify-image.sh 增加门禁**：RK3588（FAMILY=rk3588*）镜像收尾时断言
   `/usr/local/lib64/dri/panthor_dri.so` 存在且 `readlink` 指向的实体文件真实
   含 panthor（`strings | grep __driDriverGetExtensions_panthor`），并跑
   `eglinfo -B | grep 'driver name: panthor'`。当前 integrate-mesa.sh 的注释
   已经写明 24.2+/25.0.7 会同时装出 panthor_dri.so，但产物没有校验，静默回落
   swrast 极难排查——本次蓝屏排查耗时主要就花在这里。
2. **integrate-mesa.sh 的 MESA_TAG 下限**：RK3588 家族强制 ≥ mesa-24.2
   （24.1 只有 pan_csf 原型，24.2 起 dril 才把 panthor_dri.so 装进 dri 目录），
   低于则 die，避免装出"有链接没实体"或"有实体没链接"的半残态。
3. 桌面镜像的 UKUI 开机 ukui-kwin_x11 core-dump 是独立问题，另开 issue 跟踪。

## 复现步骤（修复前镜像）

```sh
# 板端，接显示器或截图取证
mpv --no-config --hwdec=rkmpp --vo=gpu --gpu-context=x11egl \
    --start=15 <4K-HEVC-10bit.mkv>
# 现象：满帧率但画面整幅偏蓝；mpv 日志无 dmabuf 报错（静默回落）
LIBGL_ALWAYS_SOFTWARE=1 eglinfo -B        # 确认当前 GL 实际后端
strings /usr/local/lib64/dri/libdril_dri.so | grep -c panthor   # 0 = UMD 缺失
```

## 环境

- 板卡：FriendlyElec CM3588-NAS（RK3588，Mali-G610 MC4，CSF）
- 镜像：openEuler 24.03 LTS SP4 + linux-rockchip 6.1.172-vendor-rk35xx
- 播放栈：rkmpp-deb-scaffold 2026.10.25-13（ffmpeg-rockchip + mpv rkmpp）
- 修复验证日期：2027-01-01
