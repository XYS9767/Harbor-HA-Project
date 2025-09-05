# 🔒 Harbor HA SSL证书配置指南

## 📋 概述

Harbor HA集群已为域名 `glowan.harbor.com` 生成了自签名SSL证书。为了正常使用HTTPS访问，您需要在客户端信任这个证书。

## 🎯 部署后的访问信息

- **访问地址**: https://glowan.harbor.com
- **管理员账号**: admin
- **管理员密码**: Harbor12345
- **SSL证书**: 自签名证书（已包含域名）

## 🛠️ 客户端证书配置

### 1. Docker客户端配置

#### 方法1: 复制CA证书（推荐）
```bash
# 在每个需要访问Harbor的机器上执行

# 创建证书目录
sudo mkdir -p /etc/docker/certs.d/glowan.harbor.com

# 从Harbor主节点复制CA证书
scp root@192.168.9.131:/opt/harbor/certs/ca.crt /etc/docker/certs.d/glowan.harbor.com/

# 设置权限
sudo chmod 644 /etc/docker/certs.d/glowan.harbor.com/ca.crt

# 重启Docker服务
sudo systemctl restart docker
```

#### 方法2: 跳过证书验证（仅测试环境）
```bash
# 在Docker配置中添加不安全仓库
sudo vim /etc/docker/daemon.json

# 添加以下内容：
{
  "insecure-registries": ["glowan.harbor.com"]
}

# 重启Docker
sudo systemctl restart docker
```

### 2. Web浏览器配置

#### Chrome/Edge浏览器：
1. 访问 https://glowan.harbor.com
2. 点击"高级" → "继续访问glowan.harbor.com（不安全）"
3. 或者导入CA证书到受信任的根证书颁发机构

#### Firefox浏览器：
1. 访问 https://glowan.harbor.com  
2. 点击"高级" → "接受风险并继续"
3. 或者在设置中导入CA证书

### 3. Kubernetes集群配置

#### 创建Secret存储证书：
```bash
# 复制CA证书到本地
scp root@192.168.9.131:/opt/harbor/certs/ca.crt ./harbor-ca.crt

# 创建Secret
kubectl create secret generic harbor-ca-cert \
  --from-file=ca.crt=./harbor-ca.crt \
  -n default

# 在Pod中使用
cat << EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: test-harbor
spec:
  containers:
  - name: test
    image: glowan.harbor.com/library/nginx:latest
    volumeMounts:
    - name: ca-cert
      mountPath: /etc/ssl/certs/harbor-ca.crt
      subPath: ca.crt
  volumes:
  - name: ca-cert
    secret:
      secretName: harbor-ca-cert
EOF
```

#### 配置containerd信任证书：
```bash
# 在每个节点上执行
sudo mkdir -p /etc/containerd/certs.d/glowan.harbor.com

# 创建配置文件
cat << EOF | sudo tee /etc/containerd/certs.d/glowan.harbor.com/hosts.toml
server = "https://glowan.harbor.com"

[host."https://glowan.harbor.com"]
  capabilities = ["pull", "resolve", "push"]
  ca = "/etc/containerd/certs.d/glowan.harbor.com/ca.crt"
EOF

# 复制CA证书
scp root@192.168.9.131:/opt/harbor/certs/ca.crt /etc/containerd/certs.d/glowan.harbor.com/

# 重启containerd
sudo systemctl restart containerd
```

## 🌐 DNS配置

### 1. 本地hosts文件配置
在每个需要访问Harbor的机器上添加DNS记录：

```bash
# 编辑hosts文件
sudo vim /etc/hosts

# 添加以下行
192.168.9.130 glowan.harbor.com
```

### 2. 内网DNS服务器配置
如果您有内网DNS服务器，建议添加A记录：
```
glowan.harbor.com  A  192.168.9.130
```

## 🧪 验证配置

### 1. Docker登录测试
```bash
# 登录Harbor
docker login glowan.harbor.com
# 输入: admin / Harbor12345

# 推送测试镜像
docker tag nginx:latest glowan.harbor.com/library/nginx:test
docker push glowan.harbor.com/library/nginx:test

# 拉取测试镜像
docker pull glowan.harbor.com/library/nginx:test
```

### 2. Web界面测试
```bash
# 在浏览器中访问
https://glowan.harbor.com

# 应该看到Harbor登录界面
```

### 3. API测试
```bash
# 测试API接口
curl -k -u admin:Harbor12345 https://glowan.harbor.com/api/v2.0/systeminfo

# 应该返回Harbor系统信息
```

## 🔧 高级配置

### 1. 生产环境证书替换

如果您有有效的SSL证书，可以替换自签名证书：

```bash
# 备份现有证书
ssh root@192.168.9.131 "cp /opt/harbor/certs/harbor.crt /opt/harbor/certs/harbor.crt.backup"
ssh root@192.168.9.131 "cp /opt/harbor/certs/harbor.key /opt/harbor/certs/harbor.key.backup"

# 上传新证书
scp your-certificate.crt root@192.168.9.131:/opt/harbor/certs/harbor.crt
scp your-private.key root@192.168.9.131:/opt/harbor/certs/harbor.key

# 设置权限
ssh root@192.168.9.131 "chmod 644 /opt/harbor/certs/harbor.crt"
ssh root@192.168.9.131 "chmod 600 /opt/harbor/certs/harbor.key"

# 重启Harbor服务
ssh root@192.168.9.131 "cd /opt/harbor && docker-compose restart"
```

### 2. 证书自动续期

对于Let's Encrypt证书：
```bash
# 安装certbot
sudo yum install -y certbot

# 申请证书
sudo certbot certonly --standalone -d glowan.harbor.com

# 配置自动续期
echo "0 3 * * * root certbot renew --quiet && cd /opt/harbor && docker-compose restart nginx" | sudo tee -a /etc/crontab
```

## 🚨 故障排查

### 常见问题和解决方案

#### 1. 证书错误
```bash
# 问题：x509: certificate signed by unknown authority
# 解决：确保CA证书已正确安装到客户端

# 检查证书信息
openssl x509 -in /opt/harbor/certs/harbor.crt -text -noout

# 验证证书链
openssl verify -CAfile /opt/harbor/certs/ca.crt /opt/harbor/certs/harbor.crt
```

#### 2. 域名解析问题
```bash
# 问题：无法解析glowan.harbor.com
# 解决：检查hosts文件或DNS配置

# 测试域名解析
nslookup glowan.harbor.com
ping glowan.harbor.com
```

#### 3. Docker拉取失败
```bash
# 问题：Error response from daemon: Get https://glowan.harbor.com/v2/: x509 certificate
# 解决：配置Docker信任证书或使用insecure-registries

# 查看Docker配置
docker info | grep -i insecure
```

## 📞 获取帮助

如果遇到SSL证书相关问题：

1. **检查集群状态**：
   ```bash
   bash scripts/cluster-status.sh
   ```

2. **重新生成证书**：
   ```bash
   # 删除现有证书
   ssh root@192.168.9.131 "rm -f /opt/harbor/certs/harbor.*"
   
   # 重新部署（会重新生成证书）
   bash scripts/03-deploy-all.sh
   ```

3. **查看详细日志**：
   ```bash
   ssh root@192.168.9.131 "cd /opt/harbor && docker-compose logs nginx"
   ```

## 🎉 配置完成

成功配置SSL证书后，您就可以：

- ✅ 通过 `https://glowan.harbor.com` 安全访问Harbor
- ✅ 使用 `docker login glowan.harbor.com` 登录
- ✅ 推拉镜像：`glowan.harbor.com/project/image:tag`
- ✅ 在Kubernetes中使用Harbor镜像

享受您的高可用Harbor镜像仓库服务！🚀
