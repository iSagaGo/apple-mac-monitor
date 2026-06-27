# Apple Mac Monitor macOS 部署与使用说明

本文档记录当前项目在 macOS 上的本地部署方式：服务端通过 Docker Compose 运行，macOS local agent 作为登录后自动运行的 LaunchAgent 消费服务端 local event。

## 1. 服务端配置

服务端配置文件位于：

```text
server/.env
```

本地 Docker 部署建议保留这些关键配置：

```env
PORT=8787
DATA_DIR=/app/data
LOCAL_DEV_AUTH_DISABLED=false
LOCAL_EVENTS_ENABLED=true
SCHEDULER_ENABLED=true
SCAN_INTERVAL_SECONDS=10
SMS_DRY_RUN=true
```

`ADMIN_TOKEN` 和 `LOCAL_SCRIPT_TOKEN` 必须是 32 位以上随机字符串。当前 `server/.env` 已生成本机使用的真实 token；不要把该文件提交或公开粘贴。

## 2. Docker Compose 部署服务端

```bash
cd /Users/ryanpenn/Workspace/Ai/cc-workspace/monitor/apple-mac-monitor/server
docker compose up -d --build
```

检查容器：

```bash
docker compose ps
```

健康检查：

```bash
curl http://127.0.0.1:8787/api/health
```

查看日志：

```bash
docker compose logs -f --tail=100
```

## 3. 打开 Dashboard

从 `server/.env` 读取 `ADMIN_TOKEN` 并打开页面：

```bash
cd /Users/ryanpenn/Workspace/Ai/cc-workspace/monitor/apple-mac-monitor
ADMIN_TOKEN=$(awk -F= '$1=="ADMIN_TOKEN" {print substr($0, index($0,"=")+1)}' server/.env)
open "http://127.0.0.1:8787/?token=$ADMIN_TOKEN"
```

## 4. macOS agent dry-run 试跑

dry-run 会请求服务端 `/api/local/events`，但不会真的打开浏览器、播放声音或发系统通知。

```bash
cd /Users/ryanpenn/Workspace/Ai/cc-workspace/monitor/apple-mac-monitor
LOCAL_TOKEN=$(awk -F= '$1=="LOCAL_SCRIPT_TOKEN" {print substr($0, index($0,"=")+1)}' server/.env)
APPLE_MONITOR_SERVER_URL="http://127.0.0.1:8787" \
LOCAL_SCRIPT_TOKEN="$LOCAL_TOKEN" \
node macos/run-mac-monitor.js --once --dry-run
```

如果没有待处理本地提醒事件，会看到类似：

```text
[dry-run] no local events
```

## 5. macOS agent 前台持续运行

前台运行用于临时观察，不建议和 LaunchAgent 同时长期运行。

```bash
cd /Users/ryanpenn/Workspace/Ai/cc-workspace/monitor/apple-mac-monitor
LOCAL_TOKEN=$(awk -F= '$1=="LOCAL_SCRIPT_TOKEN" {print substr($0, index($0,"=")+1)}' server/.env)
APPLE_MONITOR_SERVER_URL="http://127.0.0.1:8787" \
LOCAL_SCRIPT_TOKEN="$LOCAL_TOKEN" \
macos/run-mac-monitor.sh
```

收到服务端 local event 时会执行：

- 打开 Apple 商品页
- 播放系统提示音
- 发送 macOS 通知
- 回写 `/api/local/events/:id/ack`

## 6. 安装为登录后自动运行

安装用户级 LaunchAgent：

```bash
cd /Users/ryanpenn/Workspace/Ai/cc-workspace/monitor/apple-mac-monitor
LOCAL_TOKEN=$(awk -F= '$1=="LOCAL_SCRIPT_TOKEN" {print substr($0, index($0,"=")+1)}' server/.env)
APPLE_MONITOR_SERVER_URL="http://127.0.0.1:8787" \
LOCAL_SCRIPT_TOKEN="$LOCAL_TOKEN" \
APPLE_MONITOR_INTERVAL_SECONDS=10 \
macos/install-launch-agent.sh
```

安装后生成：

```text
~/Library/LaunchAgents/com.pomeva.apple-mac-monitor.plist
```

该 plist 包含 `LOCAL_SCRIPT_TOKEN`，安装脚本会设置为 `chmod 600`。

## 7. 验证 LaunchAgent

查看运行状态：

```bash
launchctl print gui/$(id -u)/com.pomeva.apple-mac-monitor
```

注意：该命令会显示 LaunchAgent 环境变量，包括 token。不要把完整输出公开粘贴。

查看日志：

```bash
tail -f "$HOME/Library/Logs/apple-mac-monitor/agent.log"
tail -f "$HOME/Library/Logs/apple-mac-monitor/stderr.log"
```

当前正常空闲状态会周期性输出：

```text
no local events
```

## 8. 卸载 LaunchAgent

```bash
cd /Users/ryanpenn/Workspace/Ai/cc-workspace/monitor/apple-mac-monitor
macos/uninstall-launch-agent.sh
```

卸载只会停止并删除 plist，不会删除日志和服务端数据。

## 9. 当前本机状态

截至本文档写入时：

- 服务端容器通过 `docker compose up -d --build` 部署在 `http://127.0.0.1:8787`
- `/api/health` 返回 `ok: true`
- scheduler 已启用，每 10 秒扫描一次
- macOS LaunchAgent `com.pomeva.apple-mac-monitor` 已安装并处于 running 状态
- LaunchAgent 日志目录为 `~/Library/Logs/apple-mac-monitor/`
