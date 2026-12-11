# 自建同步服务器（hub）：用 Tailscale 上手

这份指南带你在自己的机器上跑一个同步服务器（hub），再用 [Tailscale](https://tailscale.com) 把手机和电脑连上去。不需要公网 IP，不需要自己申请证书，也不需要开放路由器端口。

hub 是盲中继：只保存密文、成员链和各设备的公钥，读不到你的内容，也不运行模型。多设备同步怎么工作，见 [多设备](../multi-device.md)；hub 的完整配置项见 [hub 部署说明](../../../relay/README.md)。

## 你需要

- 一台常开的机器做 hub：NAS、旧电脑、VPS 都可以。需要 Docker，或者 Node.js 22.13 以上。
- 一个 Tailscale 账号（个人免费版就够）。
- 想同步的手机和电脑。

## 最快的方式：Docker Compose

装了 Docker 的话，不用手动做第 1 到 3 步，下面一个目录里的文件就够了。两个版本选一个：

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent/relay/deploy
cp .env.example .env
```

**Tailscale 版**：在 Tailscale 管理后台的 **Settings › Keys** 生成一个 auth key，确认 **DNS** 页的 **MagicDNS** 和 **HTTPS Certificates** 已开启，然后编辑 `.env`，填 `TS_AUTHKEY`、`TS_HOSTNAME` 和 `PUBLIC_URL`（即 `https://<TS_HOSTNAME>.<tailnet>.ts.net`）：

```bash
docker compose -f compose.tailscale.yml up -d
```

Tailscale 会以容器的形式加入你的 tailnet 并自己发布 HTTPS 地址，主机上不用装 Tailscale，也不开任何端口。手机和电脑仍要装 Tailscale 并登录同一个 tailnet（第 4 步）。

**公网版**：适合有公网域名的 VPS，或者自己已经有反向隧道的人。让 `HUB_DOMAIN` 指向这台机器，开放 80 和 443 端口，在 `.env` 里填 `HUB_DOMAIN`：

```bash
docker compose -f compose.public.yml up -d
```

Caddy 自动申请和续期证书。手机和电脑不用装任何东西。hub 只保存密文，公网暴露的是一个只认设备签名的盲中继；但它会暴露在公网上，请保持镜像更新。

启动后按第 5、6 步在 App 里填地址并添加设备。配置文件和 bootstrap 令牌由容器第一次启动时自动生成，放在 `hub-data` 数据卷里，备份见下文。

镜像是 Docker Hub 上的 `fishwowater/nearside-relay`；想从源码构建，在命令里加 `--build`。

想了解每一步在做什么，或者不用 Docker，继续看下面的手动步骤。

## 1. 在 hub 机器上装 Tailscale

按 [Tailscale 官方安装说明](https://tailscale.com/download) 安装并登录：

```bash
tailscale up
```

然后在 Tailscale 管理后台的 **DNS** 页确认 **MagicDNS** 和 **HTTPS Certificates** 都已开启。第 3 步的 HTTPS 地址和证书靠这两项。

## 2. 跑 relay（hub 本体）

先准备目录和一个随机的 bootstrap 令牌（至少 24 个字符）。开启 `openSpaceCreation` 后，日常使用不需要这个令牌，但启动时必须有：

```bash
mkdir -p ~/nova-hub/data ~/nova-hub/config ~/nova-hub/secrets
openssl rand -base64 32 > ~/nova-hub/secrets/relay-bootstrap
```

下面两种方式选一种。两种方式 relay 都只在本机的 `127.0.0.1:8080` 上接受连接，外部只能经第 3 步的 Tailscale Serve 访问。

### 方式 A：Docker（推荐）

镜像要从源码构建，构建上下文是仓库根目录：

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
docker build -f relay/Dockerfile -t nova-relay .
```

写配置文件 `~/nova-hub/config/config.json`。把 `publicUrl` 里的 `<机器名>.<tailnet>` 换成你这台机器在 Tailscale 里的名字（`tailscale status` 或管理后台里能看到，第 3 步也会打印出来）：

```json
{
  "dataDirectory": "/data",
  "bootstrapTokenFile": "/run/secrets/relay-bootstrap",
  "bind": "0.0.0.0",
  "port": 8080,
  "externalTls": true,
  "publicUrl": "https://<机器名>.<tailnet>.ts.net",
  "openSpaceCreation": true
}
```

容器里必须监听 `0.0.0.0`，否则宿主机连不进去；relay 规定非本机监听时必须声明由外部负责 TLS，所以要带上 `externalTls` 和 HTTPS 的 `publicUrl`。真正对外的只有下面 `-p 127.0.0.1:8080:8080` 这个本机端口。

容器以 `node` 用户（uid 1000）运行。在 Linux 上先把数据目录交给它，并让它能读令牌：

```bash
sudo chown -R 1000:1000 ~/nova-hub/data ~/nova-hub/secrets
```

启动：

```bash
docker run -d --name nova-relay --restart unless-stopped \
  -p 127.0.0.1:8080:8080 \
  -v ~/nova-hub/data:/data \
  -v ~/nova-hub/config:/etc/nova-relay:ro \
  -v ~/nova-hub/secrets:/run/secrets:ro \
  nova-relay
```

`docker logs nova-relay` 里看到 `Relay listening at http://0.0.0.0:8080` 就是启动成功。

### 方式 B：直接用 Node

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
npm ci --ignore-scripts --workspace @nova-personal-agent/relay --include-workspace-root
npm run build --workspace @nova-personal-agent/relay
```

写配置文件 `~/nova-hub/config/hub.json`，路径要写绝对路径：

```json
{
  "dataDirectory": "/home/<你的用户名>/nova-hub/data",
  "bootstrapTokenFile": "/home/<你的用户名>/nova-hub/secrets/relay-bootstrap",
  "bind": "127.0.0.1",
  "port": 8080,
  "openSpaceCreation": true,
  "trustedProxyAddresses": ["127.0.0.1", "::1"]
}
```

`trustedProxyAddresses` 让 relay 认 Tailscale Serve 转发过来的来源地址，限流按设备分别计算，而不是所有设备挤一个额度。

在仓库目录里启动：

```bash
node relay/dist/src/cli.js --config ~/nova-hub/config/hub.json
```

看到 `Relay listening at http://127.0.0.1:8080` 就是启动成功。同时出现的 `ExperimentalWarning: SQLite is an experimental feature` 可以忽略。要长期运行，用 systemd、launchd 或 NAS 自带的任务管理把这条命令设成开机自启。

## 3. 用 Tailscale Serve 发布 HTTPS 地址

```bash
tailscale serve --bg 8080
```

它会打印出类似 `https://<机器名>.<tailnet>.ts.net` 的地址，把这个地址的请求转给本机 8080 端口。证书由 Tailscale 自动申请和续期，你不用管。这个地址只有登录同一个 tailnet 的设备能访问，公网上打不开。

如果命令提示要先开启 HTTPS，按提示的链接去管理后台开启即可。随时可以用 `tailscale serve status` 查看当前配置。

## 4. 手机和电脑装 Tailscale

在每台要同步的手机和电脑上安装 Tailscale，登录**同一个** tailnet，保持连接开启。

可以先在手机浏览器里打开 `https://<机器名>.<tailnet>.ts.net/v1/chain`，看到 `{"error":"invalid_id"}` 就说明链路通了（这是 hub 在说请求缺参数，是正常的）。

## 5. 在 App 里填同步服务器地址

在第一台设备（已经在用的那台）上，**先换服务器，再添加设备**：

1. 打开 **设置 › 设备 › 同步服务器**，选 **自己的服务器**，填第 3 步的地址：

   ```text
   https://<机器名>.<tailnet>.ts.net
   ```

   只填到域名为止，不要带端口和路径。显示 **✓ 可以连接** 才算保存；返回设备页时，**同步服务器** 一行应显示这个地址。
2. 回到 **设置 › 设备**，点 **添加设备**。同步随即在你的服务器上开启。

> 顺序不能反：内置了加密服务器的正式版，直接点 **添加设备** 会立刻在加密服务器上开启同步。已经开启的空间不能再换服务器，要换只能先在 **同步服务器** 页删除服务器上的数据（同步随之关闭），再按上面的顺序重来。

同步开启后，设备页会出现 **保存恢复码** 卡片，点 **查看并保存** 把恢复码存好（见 [多设备 › 恢复码](../multi-device.md#恢复码)）。

## 6. 加第二台设备，确认能同步

1. 第一台设备上会出现二维码（10 分钟内有效）。
2. 第二台设备（也已连上 Tailscale）扫码加入，两台设备核对同一个 6 位数字后，在第一台上点 **一样，加入**。
3. 在一台设备上新建一条待办或记一件事，打开另一台设备，稍等片刻应能看到。

更多细节见 [多设备 › 添加第二台设备](../multi-device.md#添加第二台设备)。

## 限制

- **没有推送。** 官方推送网关只接受受信 hub 签发的授权，自建 hub 用不了。所以：
  - 别的设备写入新数据后，这台手机不会在后台被叫醒，要等你打开 App 时才同步。
  - 定时任务结果、待你批准的事和主动消息都不会推送到手机，打开 App 才看得到。
  - 别的设备上设的提醒，要等这台手机同步到之后才会在本机排上。
- **本机提醒照常响。** 提醒在每台设备上用系统闹钟或本地通知排好，一旦同步到本机，到点就响，不依赖推送。
- **想要推送，得连推送网关一起自建**，并自备 APNs 和 FCM 凭据，见 [推送网关说明](../../../push-gateway/README.md)（英文）。正式版 App 只认我们的推送网关，这条路主要适合自己从源码构建 App 的人。
- **每个空间 256 MiB。** 所有记录和快照合计不超过 256 MiB（超出后另有 1 MiB 宽限），用部署配置文件改不了。
- **不按时间清理旧数据。** hub 不会自动删除旧记录；空间占用只会在设备上传快照、压缩旧记录时变小。不要靠删数据库文件来"清空间"，那会让所有设备的同步出错。
- **设备要连着 Tailscale。** Tailscale 断开时 App 照常离线使用，连上后自动补同步。

## 备份

hub 的全部状态都在数据目录里（`~/nova-hub/data`，里面是两个 SQLite 文件）。备份时先停掉 relay 再复制整个目录，复制完再启动：

```bash
docker stop nova-relay
cp -a ~/nova-hub/data ~/nova-hub-backup-$(date +%F)
docker start nova-relay
```

用 Compose 部署时，数据在 `hub-data` 数据卷里：先 `docker compose -f compose.<版本>.yml stop relay`，再用 `docker run --rm -v <项目名>_hub-data:/data -v "$PWD":/backup alpine tar czf /backup/hub-data.tgz -C /data .` 打包（卷名用 `docker volume ls` 查），打包完 `start relay`。

用 Node 方式时，停掉 node 进程再复制。bootstrap 令牌和配置文件也一起备份。

即使 hub 数据全丢了，每台设备也都保存着完整的空间数据，可以继续离线使用；但重新连到一个空 hub 需要重新建立同步。

## 排错

连不上时按这个顺序查：

1. **tailnet**：`tailscale status`，确认 hub 机器和当前设备都在线、在同一个 tailnet；手机上确认 Tailscale 的开关是开的。
2. **serve**：在 hub 机器上 `tailscale serve status`，确认 `https://<机器名>.<tailnet>.ts.net` 指向 `http://127.0.0.1:8080`。
3. **relay 本身**：在 hub 机器上 `curl http://127.0.0.1:8080/v1/chain`，应返回 `{"error":"invalid_id"}`。没有响应就看 relay 日志（`docker logs nova-relay`）。常见启动错误：
   - `bootstrap token must contain at least 24 characters`：令牌文件太短或为空。
   - `tls_required`：Docker 配置里漏了 `externalTls` 或 `publicUrl`，或 `publicUrl` 不是 `https://`。
   - 数据目录权限错误：Linux 上没做第 2 步的 `chown`。
4. **地址**：App 里填的必须是 `https://` 开头的 ts.net 地址，不带端口。
