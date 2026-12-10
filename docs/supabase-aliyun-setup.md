# Supabase Free 套餐保活、自动备份与阿里云短信对接指南

本指南配套仓库内已内置的 3 套自动化脚本，让你在 **Supabase 免费版（Free）** 下也能实现：
1. **永不休眠**：每 3 天自动保活，避免 7 天无访问自动 Pause
2. **每周自动冷备**：每周日自动 `pg_dump` 导出数据库（支持 AES-256 加密），保留 90 天
3. **阿里云手机短信验证码**：通过 Supabase Auth **Send SMS Hook** 无缝对接阿里云短信服务

---

## 一、配置 GitHub Secrets（开启自动保活 + 每周数据库备份）

进入 GitHub 仓库 → **Settings → Secrets and variables → Actions → New repository secret**，添加以下 4 个 Secret：

| Secret 名称 | 获取位置 | 用途 |
| --- | --- | --- |
| `SUPABASE_URL` | Supabase → Project Settings → API → Project URL（如 `https://xxxx.supabase.co`） | 3 天自动保活 |
| `SUPABASE_ANON_KEY` | Supabase → Project Settings → API → `anon public` key | 3 天自动保活 |
| `SUPABASE_DB_URL` | Supabase → Connect → Session Pooler / Direct Connection URI（`postgresql://...`） | 每周日 `pg_dump` 备份 |
| `BACKUP_ENCRYPTION_PASSPHRASE` | 自己设一个强密码（**强烈建议配置！**） | 对导出的 `.sql.gz` 进行 AES-256 加密 |

> **安全提醒**：本仓库目前为 **Public**，备份文件不会提交到 Git，而是保存在 Actions Artifacts（保留 90 天）。强烈建议配置 `BACKUP_ENCRYPTION_PASSPHRASE` 加密备份；未来有真实用户数据时建议把仓库改为 **Private**。
>
> **本地解密恢复命令**：
> ```bash
> openssl enc -d -aes-256-cbc -pbkdf2 -in supabase-backup-xxxx.sql.gz.enc -out backup.sql.gz
> gunzip backup.sql.gz
> ```

对应工作流文件：
- 保活：`.github/workflows/supabase-keepalive.yml`（每 3 天自动跑，也可在 Actions 页手动点 `Run workflow` 测试）
- 备份：`.github/workflows/supabase-backup.yml`（每周日自动跑，也可手动触发下载备份包）

---

## 二、阿里云短信（SMS）对接步骤

### 第 1 步：在阿里云短信控制台准备 4 项参数
打开阿里云 **短信服务（Dysmsapi）** 控制台：
1. 申请并审核通过一个 **签名**（如 `拍照识字`，记为 `ALIYUN_SMS_SIGN_NAME`）
2. 申请并审核通过一个 **验证码模板**（内容含 `${code}`，如 `您的验证码为：${code}，5分钟内有效`，记下模板 Code 如 `SMS_123456789` 为 `ALIYUN_SMS_TEMPLATE_CODE`）
3. 在阿里云 **RAM 访问控制** 创建子账号，仅授予 `AliyunDysmsFullAccess` 权限，记下 `ALIYUN_ACCESS_KEY_ID` 和 `ALIYUN_ACCESS_KEY_SECRET`

### 第 2 步：部署本仓库内置的 Edge Function 到 Supabase
本仓库已写好完整阿里云短信签名与发送函数：[supabase/functions/send-aliyun-sms/index.ts](../supabase/functions/send-aliyun-sms/index.ts)。

在本地终端安装 Supabase CLI 后执行 3 条命令即可上线：
```powershell
supabase login
supabase link --project-ref 你的项目RefID

# 写入阿里云密钥到 Supabase 云端安全环境变量（不进代码库）
supabase secrets set \
  ALIYUN_ACCESS_KEY_ID="你的AccessKeyId" \
  ALIYUN_ACCESS_KEY_SECRET="你的AccessKeySecret" \
  ALIYUN_SMS_SIGN_NAME="你的短信签名" \
  ALIYUN_SMS_TEMPLATE_CODE="SMS_你的模板ID"

# 部署函数
supabase functions deploy send-aliyun-sms --no-verify-jwt
```

### 第 3 步：在 Supabase 后台开启 Send SMS Hook
1. 打开 Supabase Dashboard → **Authentication → Providers → Phone** → 开启 **Enable Phone provider**
2. 进入 **Authentication → Hooks → Send SMS Hook**
3. 类型选择 **HTTPS / Edge Function**，选中刚才部署的 **`send-aliyun-sms`** 并保存
4. 回到 **SnapOCR App → 个人中心 → 认证后端设置**，切换为 **「Supabase 云端」** 并填入 `Project URL` 与 `Anon Key` 即可实测真实手机短信验证码登录！
