# 小芽英语 · LevelTales V1.1

在 iPhone 上一起读绘本、创作故事和记录共读进度。两本随包读物、宝宝月龄与共读记录可在本机使用。家长可以选择连接私有家庭服务，管理书架、声音授权和有声版。当前服务使用本地合成测试音验证流程，尚未开放真实家庭声音克隆。

## 在 iPhone 模拟器查看

1. 在 Mac 安装带 iOS 26 SDK 的 Xcode，并在 Settings → Components 安装 iOS 26 模拟器。
2. 在包含本次修改的工作区打开 `LevelTales.xcodeproj`，选择 LevelTales scheme 与 iPhone 模拟器，按 ⌘R。
3. 从首页进入「读绘本」，打开《小皮和小种子》，把书加入书架，翻到末页并完成共读。进入「家长空间」查看记录或填写宝宝月龄。
4. 在支持 Apple Intelligence 的 iPhone 上启用系统模型后，从家长空间创作家庭绘本。编辑大纲和分页，审核当前版本后保存。模拟器上的启动覆盖参数只能模拟路由。
5. 按 ⌘U 运行原生 XCTest。需要回归旧启动页时，在 Scheme → Run → Arguments 添加 `--legacy-launch`。Debug 可配合 `--model-available` 或 `--model-unavailable` 复核旧的 P01、P15。

## 联调家庭声音及运营服务

在仓库根目录用 Python 3.11 或更新版本执行以下命令。SQLite、HTTP 服务和本地音频夹具使用 Python 标准库。只读绘本可跳过此步骤。

```bash
python3 -m server.app --db .leveltales-local/family.sqlite3 seed
python3 -m server.app --db .leveltales-local/family.sqlite3 serve
```

另开终端运行后台任务进程，并在第三个终端为已由管理员独立核实的成年测试者签发短时凭据。

```bash
python3 -m server.app --db .leveltales-local/family.sqlite3 worker
```

```bash
python3 -m server.app --db .leveltales-local/family.sqlite3 provision --role parent --verified-adult
```

模拟器中从家长空间进入家庭声音，以 `http://127.0.0.1:8765` 和输出的本人 token 连接。令牌仅在测试者本机使用。授权人完成挑战、授权声明与样本步骤，试听并启用后，在书的详情页确认对应正文、选择声音并生成有声版。任务完成后逐页播放。撤销授权后再打开该音轨，可检查取流是否已被拒绝。夹具播放的是测试音，不能用来评估家人音色或教学发音。

同一台 Mac 的浏览器可访问 `http://127.0.0.1:8765/ops`。用同样的 provision 命令分别签发 admin_editor、admin_reviewer 或 admin_ops 测试会话，依角色编目、审核或查看删除任务。服务只监听回环地址。真实设备的私有 HTTPS 服务和证书需另行配置。

可选 Apple 登录需要为 App 配置 Sign in with Apple capability、Info.plist 字段 FamilyIdentityServiceURL（受信任的私有 HTTPS 地址），服务端设置 LEVELTALES_APPLE_CLIENT_ID 为 App bundle ID 并安装 PyJWT[crypto] 2.10 至 2.x。首次登录获取登记编号。管理员独立核验成年人和 Apple 账号归属后，使用 `python3 -m server.identity --help` 所列参数签发限时核验结果。家庭邀请绑定被邀请人的登记编号。

## 验证与数据

```bash
python3 -m unittest discover -v
```

服务端在 SQLite 中保存授权、审核和任务，私有音频默认保存在数据库旁的 media 目录。请将 LEVELTALES_REVOCATIONS_DB 指向独立保管的最新撤权账本，恢复旧业务库时保留最新账本。私有令牌、录音、数据库与账本均不应提交。端侧生成、麦克风、播放中断和 Apple 登录需要在 Apple 平台验收。真实 Azure Personal Voice 还需要服务准入、预算授权、本人核验及发音评审。

V1.1 以当前 LevelTales 启动工程为基线，仓库内没有另一套已发布小芽 V1 的课程或迁移数据库。范围、兼容接点与后续版本规划见[升级设计](docs/xiaoya-english-v1.1-design.md)。原有分级阅读规划见[原始 PRD](PRD.md)。
