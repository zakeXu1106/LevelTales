# 小芽伴读体验反馈 F1–F5

## 已交付与待现场确认

| 项目 | 实现与验证 |
| --- | --- |
| F4 家长门 | 点按直接显示乘法题。提交时显示正在验证，单次失败显示重试并换题。三次错误或两分钟超时回首页，30 秒后可再试。已有家长会话仍沿用原来的短时有效期。已测试次数与重试，真机弹层和录屏仍待确认。 |
| F2 首页入口 | 在问候下方放置葡萄紫创作卡与芽绿录音卡，两张卡都受家长门保护。离线有文字提示。通过后可进入创作或声音本人授权，家庭服务未连接时有连接入口。首屏可见性需在不同 iPhone 尺寸及动态字号下抽查。 |
| F3 图书馆 | 图书馆按内容组织，声音是过滤条件和单书旁白。移除了通往书列表的声音快捷按钮。已生成旁白的家人头像可直接开播，暂无旁白时提示从书详情制作。带句子时间轴的旁白切换后从同页同句恢复。遗留没有时间轴的音频以该页开头为兜底。 |
| F1 设备旁白 | 家长统一设置 0.8×、1.0×、1.2×，默认 1.0×。播放在设备上变速，音频缓存无需重下。播放页明确显示临时朗读并提供重新下载。原有 eSpeak 音频仅保留为历史素材及旧学习模式兼容。当前尚无实际审核通过的 CosyVoice 旁白包，真声听感与首次离线播放待授权联调。审核旁白准备工具和重新下载接口本轮覆盖内置十本书。 |
| F5 验收 | README 增加五条真机回归记录位。云端通过 76 项服务端测试、71 项可移植 Swift 测试和 6 项缓存兼容层测试。Swift 语法与 Xcode 工程结构检查通过。完整 iOS 编译、真机录像、发音听感仍需 Apple 环境和真实旁白包。 |

## 家长侧入口盘点

右上盾牌进入家长空间，可访问声音管理、绘本管理、AI 创作与记录、今晚的书、收听设置、购买与恢复、档案、家庭账号及共读记录。额度在受保护的创作与购买页面显示。删除账号位于「家庭账号」，沿用现有确认与清理流程。独立隐私中心与家长侧通用缓存管理仍待排期。当前读取、重下和清理的范围见原有 [32 项验收记录](read-along-checklist-acceptance.md)。

## 候选旁白审核和发布

操作员提供百炼 Key 后，使用 CosyVoice 的系统女声音色为内置文本按句生成 24 kHz 单声道 WAV。本次实现建议从 `cosyvoice-v2` 和 `longxiaochun_v2` 开始。可用 `LEVELTALES_DEVICE_NARRATION_MODEL`、`LEVELTALES_DEVICE_NARRATION_ZH_VOICE`、`LEVELTALES_DEVICE_NARRATION_EN_VOICE` 分别配置已核验的模型和主音色。语速固定以 1.0× 生成，播放器使用家长设置本机变速。

```bash
python3 -m server.read_along_narration generate /path/to/new-candidate --confirm-paid-synthesis
python3 -m server.read_along_narration review-digest /path/to/new-candidate/<version-id>/manifest.json
python3 -m server.read_along_narration package /path/to/new-candidate LevelTales/ReadAlongMedia/Approved
```

第一条会实际调用付费服务。Key 只通过服务端环境变量 `DASHSCOPE_API_KEY` 提供。每册首、中、尾各抽听一页，在该册候选目录记录 `review.json`。必须核验温和女声且语速、断句、情感至少两项通过。复核未通过时保留本机临时朗读并标注，不生成发布包。

```json
{
  "manifestSha256": "<review-digest 输出>",
  "femaleVoice": true,
  "pace": true,
  "phrasing": true,
  "expression": false
}
```

私有服务配置 `LEVELTALES_DEVICE_NARRATION_DIR` 指向带审核回执的候选目录，提供获审核的指定音频版本。客户端校验书版本、页面数、时间轴、格式及每页 SHA-256 后才发布本机缓存。最后一条命令校验全部十本，输出放入 Xcode 工程已有的媒体目录，为未连接服务器的首次安装提供离线旁白。当前没有在仓库或云端生成付费候选语音，也没有执行上线操作。


## 12 月 5 日增量

- F6 使用构建配置与 Apple 登录。邀请接口保留，当前应用界面隐藏相应操作。Apple 凭据保存在本机 Keychain，用于解锁随包绘本；录音授权和云端创作仍要求服务端成年身份核验。
- F7 将两本中文《小兔借月光》《小猫的红围巾》和一本英文《The Button Moon》设为完整游客试听。「查看全部绘本」默认清空语言、年龄及声音筛选。Apple 登录后十本内置绘本可见，双馆各五本。个人已创作绘本留在自己的书架。旧英语学习故事继续受原功能开关控制。
- F8 每日一本与随机听有独立的语言选择，并在本机保存。随机使用当前可播的对应语种书池。每日推荐保留七天排除与适龄优先，「所有」沿用中英轮换优先。
- 中文临时朗读优先用已下载的增强／高级版音色，回落到本机默认。实时朗读使用 0.45 / 0.47 / 0.50 的 iOS 原始语速，审核通过的音频继续使用播放倍率。

云端已通过 76 项服务端测试、74 项可移植 Swift 测试和 6 项缓存测试。Apple 登录能力、Debug／Release 配置和 plist 已静态检查。完整 Xcode 编译、Apple 登录、真机增强音色试听和真实云端服务仍待对应环境验收。真机步骤见 [README](../README.md#12-月-5-日-f6f8-回归)。
