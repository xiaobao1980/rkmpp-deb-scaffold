# rkmpp-deb-scaffold

RK35xx 板卡（RK3588 / 3576 / 356x，vendor 5.10/6.1 内核）的 **rkmpp 视频硬解栈** 预编译产物仓库：
MPP + librga + ffmpeg-rockchip + mpv 0.41，X11 / Wayland 双后端，GNOME / Xfce 桌面自适应。

全部产物由 GitHub Actions 构建，**同 pin 重编逐字节一致**（SOURCE_DATE_EPOCH 钉死，可 `sha256sum` 对账）。
完整文档见 [说明书.md](说明书.md)。

## 产物矩阵（[最新 Release](https://github.com/xiaobao1980/rkmpp-deb-scaffold/releases/latest)）

> Release 仅保留最新代次，旧代次资产已下线（git tag 仍留档）。历史代次核验记录见
> [docs/openEuler系统构建修复说明.md](docs/openEuler系统构建修复说明.md)。

| 目标系统 | 拿什么 | 怎么装 |
| --- | --- | --- |
| Debian 12 bookworm | `*_bookworm_arm64.deb` ×2 | `sudo apt install ./rkmpp-stack_*.deb ./mpv-rkmpp_*.deb` |
| Debian 13 trixie | `*_trixie_arm64.deb` ×2 | 同上 |
| Ubuntu 24.04 noble | `*_noble_arm64.deb` ×2 | 同上 |
| Ubuntu 26.04 resolute | `*_resolute_arm64.deb` ×2 | 同上 |
| deepin 25 | `*_deepin25_arm64.deb` ×2 | 同上 |
| openEuler 24.03 LTS SP4 | `rk-hwaccel-local-*_openeuler2403sp4_arm64.tar.gz` + `install.sh` | 见下节 |

deb 五路是**各发行版基座原生编译**，Depends 按本机 SONAME 反查生成，包内 build-info 记 `DISTRO=`；
拿错袋装得上但 rkmpp-verify 会 WARN，请到 Release 换对应发行版那份。
openEuler 是 rpm 系无 dpkg，走独立的 tar.gz 流水线（自闭环装进 `/usr/local`，跨发行版通用）。
板端日常使用（播放入口/硬解确认/3576 能力口径）见 [docs/RK3576播放使用说明.md](docs/RK3576播放使用说明.md)。

## openEuler 24.03 LTS SP4 安装

Release 附件里取四个文件：`rk-hwaccel-local-<时间戳>_openeuler2403sp4_arm64.tar.gz`、同名 `.sha256`、`install.sh`、`VERIFY.txt`（文件名后缀标的是构建基座：openEuler 24.03 LTS SP4 / arm64，产物本身跨发行版通用）。

> **适用边界**：本 tar 是**板侧后装 / 跨发行版加装包**——给已出货、不想重刷的板子热修，或 deepin / Debian / Ubuntu 等不便重建镜像的机器加装。**不要拿它当 openEuler 交付镜像的媒体栈来源**：出镜像请用姊妹仓 [`openeuler-rockchip-builds`](https://github.com/xiaobao1980/openeuler-rockchip-builds) 的 `integrate-desktop.sh`（同源 ffmpeg 9.1、pitch 已撤销，构建期 chroot 编译并过 `verify-image.sh` 断言）。`install.sh` 依赖运行态 systemd/udev，本就不是构建期组件。

```bash
# 1) 校验（.sha256 是相对文件名，与 tar 同目录直接 -c）
sha256sum -c rk-hwaccel-local-*.tar.gz.sha256

# 2) tar 与 install.sh 放目标机同一目录，root 安装（带上要授权的普通用户名）
sudo bash install.sh $(logname)
```

install.sh 幂等，可反复跑：解包进 `/usr/local` → 系统库预检（缺的只点名不代装）→
登记开机自适应（`rk-hwaccel-tune.service` 开机重算 + udev 热插拔重算，换显示器不用重装）→
补 mpp/rga 设备权限 → 把用户加进 `video,render,input,audio` 组 → 跑第一遍 tune。
openEuler 最小镜像没有 `tar` 也能装（内置 python3 tarfile 兜底）。

装完验证：

```bash
sudo rk-hwaccel-env                    # 能力清单与判定依据
mpv-auto 你的视频                       # 按开机结论 + 本片源 + 当前会话自动选最优参数
watch -n1 cat /proc/mpp_service/load   # 另开终端，播放时非 0 = 硬解生效
```

注意：`/usr/local/etc/mpv/mpv.conf` 不预置，由 tune 每次开机按当前环境生成；
openEuler 裸 mesa 无 panfrost，GLES 直出靠包自带 glfallback 兜底（探针自动启用，桌面机不受影响）。
详见 [说明书.md §12](说明书.md)。

## deb 路线快速上手

```bash
# 以 noble 为例，其余发行版换对应后缀
sudo apt install ./rkmpp-stack_2026.10.25-3_noble_arm64.deb ./mpv-rkmpp_2026.10.25-3_noble_arm64.deb
sudo rkmpp-verify                      # 板端验机：内核/设备节点/编解码器/MPP/RGA 实测
mpv --profile=fast --hwdec=rkmpp 你的视频
```

## 重新构建 / 追上游

```bash
gh workflow run build.yml --ref main -f distro=all -f release_tag=v<版本>   # deb 五路矩阵
gh workflow run build-openeuler-hwaccel.yml --ref main                      # openEuler tar.gz
```

### 正式发布约定（让 deb 与 openEuler tar 都进同一个 Release）

上面的 dispatch 命令是**试跑**口径：两条流水线手动触发时都只出 workflow
artifact，不进 Release。坑有两个：

1. `build.yml` 用 `release_tag` 输入发 Release 时，tag 是 softprops 动作以
   GITHUB_TOKEN 创建的——**GITHUB_TOKEN 创建的 tag 不会触发任何工作流**，
   openEuler 那条不会被带起来；
2. `build-openeuler-hwaccel.yml` 只在 **push `v*` tag** 触发时才自动传 Release。

所以正式发布走 tag 优先的顺序，两条流水线都会被同一 tag 触达、产物落到同一
Release（两条都配了打 tag 自动发布）：

```bash
git tag v<版本> && git push origin v<版本>     # 同时触发 build.yml 与 openEuler 流水线
```

已经只用 dispatch 发过 Release、想补挂 openEuler tar 的，手动回填即可：

```bash
gh run download <run-id> -n rk-hwaccel-local-main -D /tmp/oe      # 取 tar+sha256+install.sh+VERIFY.txt
cd /tmp/oe && sha256sum -c *.sha256                                # 先校验
gh release upload v<版本> rk-hwaccel-local-*.tar.gz{,.sha256} install.sh VERIFY.txt
```

Actions 运行记录用 `cleanup-runs.yml` 手动整清（与 armbian-custom-builds 同款做法）：
触发时在 confirm 输入 `YES` 才会删除全部「已完成」的 run（不可逆，自动跳过进行中与自身）。
注意删 run 会连带删其 logs 与 artifacts；Release 附件不受影响。

版本 pin、镜像换源、国内加速等 18 个变量与全部设计决策见 [说明书.md](说明书.md) §6.1 / §0。
