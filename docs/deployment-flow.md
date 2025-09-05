# Harbor HA 集群部署流程说明

## 🎯 正确的部署逻辑

Harbor HA是**集群部署**，应该由主节点统一管理所有节点的配置和部署过程。

### 📋 部署流程设计原理

```mermaid
graph TD
    A[主节点] --> B[配置SSH免密登录]
    B --> C[测试SSH连接]
    C --> D[分发脚本到各节点]
    D --> E[远程执行环境准备]
    E --> F[部署Harbor集群]
    F --> G[验证集群功能]
```

### ✅ 正确的步骤顺序

#### 1. SSH免密登录配置（必须第一步）
```bash
# 在主节点执行
bash scripts/02-setup-ssh.sh
```
**作用**：
- 生成SSH密钥对
- 分发公钥到所有节点
- 配置SSH客户端
- 建立集群管理基础

#### 2. 环境准备（自动化分发）
```bash
# 在主节点执行，自动分发到所有节点
sudo bash scripts/01-prepare-env.sh
```
**作用**：
- 主节点先执行环境准备
- 通过SSH自动分发脚本到其他节点
- 远程执行环境准备脚本
- 确保所有节点环境一致

#### 3. Harbor集群部署
```bash
# 在主节点执行
sudo bash scripts/03-deploy-all.sh
```
**作用**：
- 部署Harbor核心服务
- 配置负载均衡
- 设置高可用机制

#### 4. 部署验证
```bash
# 在主节点执行
bash scripts/04-verify-cluster.sh
```

## ❌ 错误的部署方式

### 不推荐：在每个节点手动执行
```bash
# ❌ 错误方式：需要登录每个节点
ssh 192.168.9.131 "bash scripts/01-prepare-env.sh"
ssh 192.168.9.132 "bash scripts/01-prepare-env.sh"  
ssh 192.168.9.133 "bash scripts/01-prepare-env.sh"
```

**问题**：
- 手动操作容易出错
- 不符合自动化部署理念
- 无法保证操作一致性
- 增加运维复杂度

## 🚀 推荐的部署命令

### 完全自动化部署
```bash
# 一键完成所有步骤（推荐）
bash start.sh

# 或者
bash deploy-master.sh --auto
```

### 分步部署（用于排错）
```bash
# 步骤1: SSH配置
bash scripts/02-setup-ssh.sh

# 步骤2: 环境准备（会自动分发）
sudo bash scripts/01-prepare-env.sh

# 步骤3: Harbor部署
sudo bash scripts/03-deploy-all.sh

# 步骤4: 验证
bash scripts/04-verify-cluster.sh
```

## 🔧 故障排查

### SSH连接失败
如果环境准备时提示"SSH连接失败"：
1. 确认SSH服务正常：`systemctl status sshd`
2. 检查网络连通性：`ping 192.168.9.132`
3. 重新配置SSH免密：`bash scripts/02-setup-ssh.sh`

### 脚本分发失败
如果提示"无法分发脚本"：
1. 检查SSH免密登录：`ssh 192.168.9.132 "whoami"`
2. 确认目标目录权限：`ssh 192.168.9.132 "ls -la /tmp"`
3. 手动测试scp：`scp test.txt root@192.168.9.132:/tmp/`

### 环境准备失败
如果某个节点环境准备失败：
1. 查看详细日志：`tail -f /tmp/harbor-ha-deploy-*.log`
2. 单独在该节点执行：`ssh 192.168.9.132 "bash /tmp/harbor-scripts/01-prepare-env.sh"`
3. 跳过问题节点继续：选择"y"继续部署

## 💡 最佳实践

1. **使用root用户**：确保有足够权限进行系统配置
2. **检查网络**：部署前测试所有节点网络连通性
3. **使用自动化**：优先使用`bash start.sh`一键部署
4. **保存日志**：部署日志保存在`/tmp/harbor-ha-deploy-*.log`
5. **分步排错**：问题时使用分步部署逐步排查

## 📊 部署时间估算

| 步骤 | 时间 | 说明 |
|------|------|------|
| SSH配置 | 2-5分钟 | 包含密钥生成和分发 |
| 环境准备 | 15-25分钟 | 包含Docker安装等 |
| Harbor部署 | 10-15分钟 | 容器下载和启动 |
| 部署验证 | 3-5分钟 | 功能测试 |
| **总计** | **30-50分钟** | 根据网络和硬件而定 |

通过正确的部署流程，可以确保Harbor HA集群的稳定性和可维护性。
