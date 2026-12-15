<!-- Keep in sync with docs/en/upgrading.md -->

# 升级与数据目录

## 升级

退出 NearSide，再运行一次安装命令即可升级，设置和数据都会保留：

```bash
npm install --global nova-personal-agent@latest
```

要固定某个版本，安装 `nova-personal-agent@1.2.0` 这样的具体版本号。

从 1.2.0 起不再提供 `npa`、`novapersonal` 和 `novaaudio` 命令，请改用 `nearside`。npm 包名仍是 `nova-personal-agent`。

## 数据目录

新安装的数据存放在 `~/.nova-personal-agent`。已有的 `~/.nova-audio-agent` 会继续使用；想迁移到新目录，在 NearSide 关闭时运行：

```bash
nearside migrate-data --dry-run   # 只列出将移动的内容、大小和冲突，不做修改
nearside migrate-data             # 执行迁移
```

迁移是可选的。具体规则（锁、中断后继续或回滚、桌面配置目录）见[配置 · 本地数据位置](configuration.md#本地数据位置)。

## 降级

状态文件带版本号，改回旧版本不会回滚数据变化。降级前请先备份 NearSide 数据，再运行：

```bash
nearside reset-state
```

[上手指南](getting-started.md) · [配置](configuration.md) · [多设备](multi-device.md)
