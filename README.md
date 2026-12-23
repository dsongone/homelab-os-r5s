# homelab-os 适配 NanoPi R5S 实录

把 [imetn/homelab-os](https://github.com/imetn/homelab-os)（作者机型：x86-64 六网口网关 + 小米 AP）
适配到 **FriendlyElec NanoPi R5S（RK3568 / arm64）+ ImmortalWrt + OpenClash** 的全过程记录。
2026-12-23 实机验证通过：局域网页面显示真实设备、WAN 吞吐、CPU 温度与代理状态。

> 本仓库只含适配文档、补丁与脱敏示例配置。不含任何真实 IP 段规划细节以外的凭据：
> 无密码、无 Mihomo 密钥、无真实 site.json（示例均为占位值）。

## 目标环境（实测）

| 项 | 值 |
|---|---|
| 板型 | FriendlyElec NanoPi R5S（`/proc/device-tree/model` 确认） |
| 系统 | ImmortalWrt 24.10.6（rockchip/armv8，aarch64） |
| 内存 | 4 GB |
| WAN | eth0 DHCP（光猫拨号，光猫路由模式；非 PPPoE） |
| LAN | br-lan（eth1 + eth2），网关 192.168.2.1，网段 192.168.2.0/24 |
| 代理 | OpenClash 0.47.071（Meta 内核，进程名 `clash`，外部控制 127.0.0.1:9090，已设密钥） |
| AP | 小米 AX6000（原厂固件，未解锁 SSH → Wi-Fi 采集未启用） |
| 数据盘 | 板载 eMMC 未用分区 mmcblk1p3（26.8 GiB）格式化 ext4 挂载到 /mnt/data |

## 与上游假设的差异（适配点）

1. **架构**：上游部署脚本写死 `GOARCH=amd64` 并拒绝非 x86_64 主机 → 改为交叉编译 arm64（见下）。
2. **温区名**：上游读 CPU 温度只认 `x86_pkg_temp`，R5S 是 `cpu-thermal` → 补丁 1。
3. **代理进程名**：上游用 `pidof mihomo` 找内核进程算内存，OpenClash 的进程叫 `clash` → 补丁 2。
4. **代理对接**：无需换 Nikki。上游 agent 只通过 Mihomo HTTP 接口（`-mihomo-url` + 密钥）读数据，
   OpenClash 内核即 Mihomo，填 127.0.0.1:9090 与其密钥即可。
5. **数据盘**：上游默认 /mnt/nvme-docker → 本机用 eMMC 空闲分区 /mnt/data，路径在 site.json 里改。
6. **WAN 模式**：上游主测 PPPoE；本机为光猫路由 + DHCP，上游的 WAN 设备动态探测可直接工作（仅 UI 文案仍显示 PPPoE）。

## 补丁（r5s-patches.patch，基于上游 commit 3677d934）

| 文件 | 改动 |
|---|---|
| `agent/collect_host.go` | `readCPUTempCPtr` 的温区 type 判断同时接受 `x86_pkg_temp` 与 `cpu-thermal` |
| `agent/live_rates.go` | `mihomoRSS` 的 pidof 依次尝试 `mihomo`、`clash_meta`、`clash`，首个单 PID 命中即用 |
| `agent/http_middleware.go` | 同源校验放宽：无 Origin 且无 Sec-Fetch-Site 的 GET 放行（修 Safari 的 EventSource 被 403） |
| `agent/router_budget.go` | 进不了 cgroup 资源预算时只记 WARN、照常进入正式模式（ImmortalWrt 未委派控制器） |
| `agent/internal/guardian/guardian.go` | guardian 的 cgroup 预算写入失败时降级继续（心跳目录照常建），不再直接退出 |
| `agent/internal/sysx/jobs_linux.go` | 限额组写失败时降级为「文件锁 + Pdeathsig」的无 cgroup 作业（speed/backup/restore 类） |
| `agent/internal/sysx/jobs_tools_linux.go` | 同上降级（probe/scan/capture 类工具命令） |

应用：`git apply r5s-patches.patch`（在上游仓库根目录）。

## 构建（Mac 上交叉编译）

```bash
git clone https://github.com/imetn/homelab-os && cd homelab-os
git apply r5s-patches.patch

# 前端
pnpm install --frozen-lockfile
pnpm build            # 产物 dist/（约 2.4 MB）

# 后端：沿用 deploy/deploy-from-mac.sh 的参数，仅改 GOARCH 与产物名
cd agent
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" \
  -o ../deploy/bin/homelab-agent-linux-arm64 .
# 验证：file 产物应为 ELF 64-bit ARM aarch64, statically linked
# 本次实测产物：17,498,272 bytes
```

## 路由器侧准备

```bash
# 1) 先备份现有配置（在 Mac 上保存好再继续）
#    LuCI → 系统 → 备份/升级 → 生成备份，或 sysupgrade -b

# 2) 格式化空白分区并持久挂载（动手前用 blkid 确认目标分区无文件系统、未挂载）
mkfs.ext4 -L homelab-data /dev/mmcblk1p3
# 用 block mount 写 fstab（按 UUID 挂到 /mnt/data，enabled=1），/sbin/block mount 立即生效，无需重启

# 3) 目录
mkdir -p /mnt/data/homelab/app /mnt/data/homelab/data
```

## 部署与试运行

```bash
# 上传二进制与前端（scp 到路由器），上传后 sha256sum 与构建端比对一致再运行
#   二进制 → /mnt/data/homelab/app/homelab-agent（chmod +x）
#   dist/   → /mnt/data/homelab/app/dist/

# 写 /mnt/data/homelab/data/site.json（结构见 site.r5s.example.json，填本机真实值，权限 600）

# 初始化控制台登录（口令只在本机终端输入，不经任何聊天/文件传递）
./homelab-agent --init-auth -out /mnt/data/homelab/data/auth.json

# 试运行：MIHOMO_SECRET 从本机 OpenClash 配置读取后注入环境变量（不打印）
# ImmortalWrt 的 BusyBox 无 nohup，用 setsid 脱离会话；只绑 LAN 地址，不要绑 0.0.0.0
MIHOMO_SECRET=<本机读取> TZ=CST-8 setsid /mnt/data/homelab/app/homelab-agent \
  -listen 192.168.2.1:4180 \
  -static /mnt/data/homelab/app/dist \
  -data   /mnt/data/homelab/data \
  -mihomo-url http://127.0.0.1:9090 \
  > /mnt/data/homelab/data/agent.log 2>&1 &
```

验证：`curl http://192.168.2.1:4180/api/v1/health` 应返回
`{"host":"NanoPi-R5S","mode":"live","ok":true,...}`（host 为 site.json 里的 hostName，
说明读的是本机配置而非示例值）。

浏览器打开 `http://192.168.2.1:4180` 登录后对数（本次实测）：
终端 12 台、WAN 实时吞吐曲线、CPU 温度 34°C、代理内核 81 连接、
探测延迟（本地 ~2ms / 直连 ~12ms / 代理出口 ~200ms）。整机负载 CPU 2.6%、内存 0.4/3.8 GB。

## site.json 要点（相对示例的改法）

- `gatewayIp` / `lanSubnet` / `allowedHosts`：填本机 LAN 实际值。
- `modemIp`：光猫地址（WAN 侧上级）。
- `driveRoots`：只留一项指向 /mnt/data；`storageMounts.primaryMount=/mnt/data`、
  `routerDataDir=/mnt/data/homelab/data`。
- `apNodes`：AX6000 填实际地址即可；`sshHost` 留空 = Wi-Fi 采集关闭（页面无线栏为空，属预期）。
  以后解锁 AX6000 的 SSH 后，按上游格式补 sshHost/sshKeyPath 与 radios（wl0=5G、wl1=2.4G）再启用。
- `probeTargets.pingHosts`：光猫地址与一个国内公共 DNS（如 223.5.5.5）。
- `probeTargets.proxyGroups`：填 OpenClash 里实际在用的策略组（本次：自建VPS、自动故障转移、
  YouTube高速；未加 GLOBAL，避免对同一出口重复探测）。

## 代理测速适配（2026-12-23 晚补修，三层）

「即时测速 → 代理」起初不可用，逐层定位后修通（实测下载 503 Mbps / 上传 48.7 Mbps，走自建节点）：

1. **代理认证**：上游测速代码只从 Nikki 的 UCI 读代理端口与账号密码
   （`nikki.mixin.mixed_port`、`nikki.@authentication[0]`），缺省 7890 且无认证；
   本机 OpenClash 的 7890 带认证 → 代理回 407，测速流中断。
   修法：把 OpenClash 运行时配置里的 `authentication` 镜像写入上述 nikki UCI 键
   （脚本 `sync-openclash-auth.sh`，在路由器本机执行、凭据不出本机）；
   以后改了 OpenClash 的代理认证，重跑一次该脚本即可。
2. **测速分组**：上游设计为测速时临时切换 `speedTest.proxyGroup` 指定的 Selector、
   测完恢复；site.json 没填此字段时只测延迟、不测吞吐（结果 `routed:false`）。
   修法：site.json 加 `"speedTest": {"proxyGroup": "自建VPS"}`，重启 agent 生效
   （site.json 只在启动时加载）。
3. **Safari 403**：中间件对 `/stream` 结尾的 GET 做同源校验，无 Origin 时只认
   `Sec-Fetch-Site: same-origin`；Safari 的 EventSource 两个头都不发 → 403 →
   前端报「代理测速流连接中断」（Chrome/火狐的请求头组合不同程度受影响）。
   修法：补丁 3（`agent/http_middleware.go`）——无 Origin 且无 Sec-Fetch-Site 的
   GET 一并放行（其余校验不动，仍有登录会话兜底）。
   排查对照：无头请求 403、带任一头通过；curl 全程正常，只有浏览器中招。

补丁已更新为三件套（见 r5s-patches.patch，+14/-5）；三补丁版二进制
sha256 前缀 `ab6f383d`，路由器上旧版备份为 `homelab-agent.bak-20261223`。

## 正式安装（procd + guardian）与管控功能（2026-12-23 深夜）

试运行（setsid）下「固定 IP / 限速 / 暂停」等写配置功能点了没反应：后端直接返回
503「保护服务暂不可用」。上游的写路径有两道门：①agent 必须以正式安装身份运行
（可执行文件路径须为 `/usr/local/bin/homelab-agent`、数据目录与 site.json 的
routerDataDir 一致）；②guardian 守护进程必须在岗（同二进制以 `--guardian` 运行，
心跳在 /var/run/homelab-guardian），写操作先暂存、经 guardian 验证网络无恙、
再由前端调 `POST /api/v1/recovery {action:"confirm"}` 落盘，验证窗口约 26 秒，
超时未确认自动回滚。

正式化步骤（在试运行基础上）：

1. 二进制复制到 `/usr/local/bin/homelab-agent`（根分区在 TF 卡，注意余量），
   `/usr/local/bin/homelab-guard` 建为指向它的软链。
2. 密钥写 `/mnt/data/homelab/data/agent.env`（600），init 脚本启动时点源注入。
3. 装两个 procd 服务：`homelab-guardian`（START=94）、`homelab-agent`（START=95，
   参数与试运行一致），enable 后即开机自启 + respawn 守护。
4. ImmortalWrt 的 cgroup v2 控制器没有向下委派（无 Docker 的机器没人开过），
   agent/guardian/工具作业三处写 memory.max 等文件被拒 → 补丁 4、5 降级处理
   （见补丁表后四行）：限额套不上就只记日志照常跑，单槽锁、超时、输出上限等
   其余保护不变。SSH 会话与 procd 服务都处于各自的 cgroup 命名空间子树，
   连 root 也写不了真正的根 subtree_control，别在这条路上浪费时间。

实测：给一台 MacBook Air 走完整流程（暂存 → 26 秒验证 → 确认），
`/etc/config/dhcp` 落盘 `config host 'pin_<mac>'`（.122 固定成功）；
正式模式下代理测速复测正常（195.8 / 33.6 Mbps）。
注意：用 curl 手工调接口时必须在过期前 confirm（等 30 秒必过期、6 秒可成），
网页端自己会处理这一步。guardian 审计里有一条 warn：site.json 无它认的
外部/LAN 探测目标时退化为只探 127.0.0.1:9090（Mihomo），验证仍可通过，暂未深究。

补丁现共五组、七个文件（+41/-22，见 r5s-patches.patch）；五补丁版二进制
sha256 前缀 `2565f8da`，路由器上保留四补丁版 `homelab-agent.bak4patch-20261223`
与三补丁版 `homelab-agent.bak3patch-20261223` 两个回滚点。

## 已知小瑕疵（仅显示层，数据真实）

- UI 把 WAN 标为「PPPoE」，实际是光猫 DHCP。
- 代理行文案写「Nikki」，实际对接的是 OpenClash 的 Mihomo 内核。
- 无线体验栏为空：AX6000 未解锁 SSH，未启用采集。

## 安全边界

- 控制台只绑 LAN 地址监听，未做任何公网暴露；外网查看如需另行设计通道（不要裸挂公网）。
- 已转 procd 正式常驻（开机自启 + guardian 守护）；写配置走暂存-验证-确认流程，
  验证不过或超时自动回滚。
- 所有密钥/口令只在本机终端与路由器本地文件间流转，不进聊天、不进本仓库。

## 后续待办

- [x] procd 开机自启（含上游 guardian 守护）正式常驻
- [x] 管控功能实测：固定 IP 已全程验证（暂存→验证→确认落盘）；限速/暂停同通道，未单独点
- [ ] 解锁 AX6000 SSH，启用 Wi-Fi 信号/频段采集（2026-12-23 用户决定暂不解锁）
- [ ] 外网查看通道（最后单独定）
