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

## 二、阿里云号码认证服务对接

V0.5.1 使用[阿里云号码认证服务 PNVS](https://help.aliyun.com/zh/pnvs/use-cases/sms-verify-for-individual-developers)的短信认证。个人实名认证账号可使用控制台里当前可用的赠送签名和配套模板。用「快速测试」向自有大陆手机号试发；成功后再接入测试项目。PNVS 和普通短信服务分别开通与计费。

1. 在号码认证控制台获取赠送签名及配套的验证码模板，选择包含 `code` 和 `min` 变量的模板。在 RAM 中为运行凭据授予 `dypns:SendSmsVerifyCode`。
2. 在 Supabase Edge Function secrets 配置 `ALIYUN_ACCESS_KEY_ID`、`ALIYUN_ACCESS_KEY_SECRET`、`ALIYUN_PNVS_SIGN_NAME`、`ALIYUN_PNVS_TEMPLATE_CODE`。模板显示的有效分钟数通过 `ALIYUN_PNVS_VALID_MINUTES` 配置，默认 5 分钟。同步设置 Supabase OTP 有效期和 6 位长度。
3. 在 Supabase 配置 Phone Provider 与 HTTP Send SMS Hook。把 Hook 配置生成的签名密钥保存为 Edge Function secret `SEND_SMS_HOOK_SECRET`。从已授权的 CLI 运行 `supabase functions deploy send-aliyun-sms --project-ref <测试项目> --no-verify-jwt`，Hook 指向部署的函数。函数会验证 Supabase 的 Webhook 签名。保留原云端函数版本和配置作为回退点。
4. 从 Supabase 发码并确认手机收到了 6 位码。SnapOCR 正式项目已用「恒创联众」和模板 `100001` 完成这一步。GitHub Actions 默认生成开放手机号入口的安装包。用 iOS 和 Android 真机验证注册、重置密码、密码登录及错误或过期码，再复测邮箱和 Google 登录。
5. 正式开放前核对 Supabase OTP 请求限流，检查阿里云短信发送限额和账单告警。需隐藏新安装包的入口时，将仓库变量 `SNAPOCR_PHONE_AUTH_ENABLED` 设为 `false` 并重新构建。需要阻止已安装客户端发送短信时，可另行关闭对应项目的 Phone Provider。

接口细节见[阿里云发送文档](https://help.aliyun.com/zh/pnvs/developer-reference/api-dypnsapi-2017-05-25-sendsmsverifycode)和 [Supabase Hook 文档](https://supabase.com/docs/guides/auth/auth-hooks/send-sms-hook)。
