# 节点服务器一键管理脚本

`node-manager.sh` 是一个一次性向导式的 Linux 节点服务器管理脚本，依次检测并部署以下组件：

| 组件 | 说明 | 安装方式 | 更新方式 |
|---|---|---|---|
| **komari-agent** | Komari 监控探针 | 官方一键脚本（填面板地址 + 密钥） | 重跑官方脚本（自动卸旧装新、配置保留） |
| **Docker + xboard-node** | Xboard 节点 | Docker 官方脚本 + `docker run`（填 apiHost / apiKey / nodeID） | `docker pull` 对比镜像 ID，有新版自动重建容器 |
| **fail2ban** | 防暴力破解 | apt/yum 安装 + 生成 `jail.local`（回车即默认值） | 系统包管理器升级 |
| **IP-Sentinel**（可选） | IP 养护/纠偏 | 官方交互脚本（自行选择网关、输入 Chat ID） | 重跑官方脚本（官方自带配置继承、无损热升级） |

## 使用方法

```bash
# 上传到服务器后执行（需 root）
sudo bash node-manager.sh
```

支持系统：Debian / Ubuntu / CentOS / RHEL / Rocky / AlmaLinux（apt / yum / dnf）。

## 快速拉取（服务器一键运行）

仓库地址：<https://github.com/handsomezhuzhu/node-manager>

**方式一：CDN 域名拉取（推荐，已加速）**

```bash
bash -c "$(curl -fsSL https://dl.zhuzihan.com/handsomezhuzhu/node-manager/main/node-manager.sh)"
```

**方式二：GitHub 直连**

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/handsomezhuzhu/node-manager/main/node-manager.sh)"
```

**方式三：下载到服务器后运行（方便反复使用）**

```bash
curl -fsSL -o /opt/node-manager.sh https://dl.zhuzihan.com/handsomezhuzhu/node-manager/main/node-manager.sh
bash /opt/node-manager.sh
```

> ⚠️ 本脚本是交互式脚本，请使用 `bash -c "$(curl ...)"` 形式运行，
> **不要**用 `curl ... | bash`（管道会吞掉交互输入导致脚本卡住）。

## 向导流程

1. **状态面板**：显示 4 个组件的安装状态、版本、服务运行状态
2. **逐项检测**（komari → xboard-node → fail2ban → IP-Sentinel）：
   - **未安装** → 询问是否安装；komari 和 xboard-node 会询问连接信息，fail2ban 询问配置项（回车 = 默认值），IP-Sentinel 直接运行官方交互脚本
   - **已安装** → 自动检查更新，有新版本会提示；随后进入管理菜单：
     ```
     1) 更新 / 修复      2) 重启服务
     3) 查看日志         4) 卸载
     5) 跳过
     ```
3. **操作汇总**：展示本次所有变更 + 最终状态面板

## 配置项说明

### komari-agent
- 面板地址 endpoint（如 `https://status.example.com`）
- 节点密钥 token（Komari 后台「添加节点」处获取）

### xboard-node
- apiHost：Xboard 面板地址（如 `https://panel.example.com`）
- apiKey：面板下发的节点 API 密钥
- nodeID：节点 ID

### fail2ban（均为回车 = 默认）
| 配置项 | 默认值 | 说明 |
|---|---|---|
| bantime | `1h` | 封禁时长 |
| findtime | `10m` | 检测窗口 |
| maxretry | `5` | 窗口内最大失败次数 |
| ignoreip | `127.0.0.1/8 ::1` | 白名单（永不封禁） |
| sshd 防护 | `启用` | 封禁 SSH 暴力破解（backend=systemd） |

## 配置持久化

安装时填写的 komari 和 xboard-node 连接信息保存在 `/etc/node-manager/config.conf`（权限 600），更新时自动复用，无需重复输入。

## CDN 部署说明（腾讯云 EdgeOne / ESA）

将脚本通过自有域名 `dl.zhuzihan.com` 加速分发，回源 GitHub：

1. **添加站点**：EdgeOne 控制台 → 添加站点 `zhuzihan.com`（按提示完成 DNS 接入；域名解析不在腾讯云也没关系，加一条 CNAME 即可）
2. **创建加速域名**：域名管理 → 添加 `dl.zhuzihan.com`，接入方式选 **子域名接入**
3. **配置回源**：
   - 源站类型：源站域名
   - 源站地址：`raw.githubusercontent.com`
   - 回源协议：HTTPS（跟随）
4. **缓存配置**：新建缓存规则，文件后缀 `sh`，缓存时间 **10 分钟**（脚本更新后最多 10 分钟生效）
5. **HTTPS 证书**：证书管理 → 申请免费证书，开启 HTTPS 强制跳转
6. **DNS 解析**：添加 CNAME 记录 `dl` → EdgeOne 分配的 CNAME 地址
7. **验证**：

```bash
curl -fsSL https://dl.zhuzihan.com/handsomezhuzhu/node-manager/main/node-manager.sh | head -5
```

> 提示：GitHub raw 源站自带 5 分钟 `cache-control`，EdgeOne 默认遵循源站，无需精细调优。
> 若回源失败，可在 EdgeOne 开启「回源跟随 302」或改用 jsDelivr 作为备用拉取地址：
> `https://cdn.jsdelivr.net/gh/handsomezhuzhu/node-manager@main/node-manager.sh`

## dl.zhuzihan.com = 通用 GitHub raw 加速域名

该加速域名回源 `raw.githubusercontent.com` 且路径原样透传，因此可以拉取**任意公开仓库**的文件：

```text
https://dl.zhuzihan.com/<owner>/<repo>/<分支>/<文件路径>
```

| 文件 | 拉取地址 |
|---|---|
| 本脚本 | `https://dl.zhuzihan.com/handsomezhuzhu/node-manager/main/node-manager.sh` |
| IP-Sentinel 安装脚本 | `https://dl.zhuzihan.com/hotyue/IP-Sentinel/main/install.sh` |
| komari 安装脚本 | `https://dl.zhuzihan.com/komari-monitor/komari-agent/refs/heads/main/install.sh` |

**边界说明：**
- 只加速 `raw.githubusercontent.com`（仓库内文件内容）
- ❌ 不包含 Releases 制品下载（`github.com/.../releases/download/...`，托管在 objects 域名）
- ❌ 仅限公开仓库（私有仓库 raw 需要登录令牌，CDN 无法代取）
- 非 `.sh` 文件也走同一加速域名；如需精细缓存可在 EdgeOne 缓存规则中按后缀补充

**可选：短链重写**（让 `/node-manager.sh` 直接可用）
在 EdgeOne「规则引擎 → URL 重定向」添加一条 302 规则：
`/node-manager.sh` → `/handsomezhuzhu/node-manager/main/node-manager.sh`
（拉取命令已带 `-L`，会自动跟随重定向）

## 注意事项

- **fail2ban** 配置写入 `/etc/fail2ban/jail.local`，不会被软件包升级覆盖；已有 `jail.local` 会自动备份。
- **xboard-node 卸载**只删除容器（可选删镜像），**Docker 本身保留**（可能承载其他业务）。
- **IP-Sentinel** 安装/升级/卸载均调用官方交互脚本，按脚本提示操作即可；全新安装后需将 `#REGISTER#` 暗号转发给 Telegram 机器人激活。升级时一路回车即可自动继承旧配置。
- **网络**：脚本内置 GitHub 镜像加速兜底（gh-proxy.com / ghfast.top）；xboard-node 镜像托管在 ghcr.io，拉取失败时请检查网络或配置代理。
- komari-agent 默认开启官方自动更新，脚本中的更新操作也可手动强制更新/修复。
