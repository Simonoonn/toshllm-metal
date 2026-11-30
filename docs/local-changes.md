# 本地改动（非上游）

这些改动在本仓库的 `main` 之上单独提交，用于个人机器的视频生成优化（RX 6800 / 16 GB）。
拉取上游后按下面的清单把提交重新挪上去；`git log --grep "local:"` 能找到全部。

## 提交：local: Wan 2.2 5B 在 16 GB 上的配方与尺寸一致化

### 1. 移除 5B 的 `--vae-conv-direct`
`Sources/Video/VideoGen.swift`，`VideoGenCatalog.wan22TI2V5B.extraArgs`。

实测（RX 6800 16 GB，本机模型）：

| 配置 | 解码耗时 |
|---|---|
| 832×480 + conv-direct | 79 s/块 × 10 ≈ 13 min |
| 832×480 不带 conv-direct | 105 s 全部完成 |
| 1280×704 + conv-direct | 152 s/块 × 36 ≈ 91 min |
| 1280×704 不带 conv-direct | ~10.4 s/块 × 36 ≈ 6 min |

解码是每轮的收尾阶段，慢了就表现成“跑到最后卡住/报错”。`--vae-tiling`
和 `--vae-tile-size 256` 必须保留：不开分块时 1280×704 的解码峰值要 33 GB，
引擎会先 OOM 两次再自动降级。

### 2. 尺寸/步数由“模型 + 显存”在代码里决定
`VideoGenLimits.defaultSize(for:vramGB:)`、`defaultSteps(for:vramGB:)`、
`effectiveSize(for:width:height:)`，`VideoGenTab` 只做读取：

- 显存 < 24 GB：默认取第一个 ≤ 0.42 MP 的声明尺寸（5B 即 832×480 / 480×832），
  1280×704 仍可手动选；
- 5B 在 < 24 GB 上默认 30 步（模型卡是 50），`videoRecipeVersion` 升到 2 触发一次迁移。

### 3. 尺寸贯穿整条链路，不只是界面
- `VideoGenModel.size(nearestTo:)`：请求宽高吸附到模型声明的尺寸（先横竖屏，再就近像素数）。
- `VideoGenerationRequest.init`：统一规范化宽高，并把帧数吸附到 4n+1。
- `VideoGenSize.aspectRatio` / `GeneratedVideo.aspectRatio`：竖屏和方图不再被塞进 16:9 裁剪框。

### 4. 失败可诊断，并识别“降级后成功”
- `VideoGenerator.lastFailureLog`（`logExcerpt`，最后 20 行、去掉进度条）+ `logURL`，
  失败卡片可直接打开 `videogen-*.log`。
- OOM 判定补上 `out of memory` / `cannot make enough memory`。
- `decodeFellBack`：引擎解码时显存不够、自动缩小分块但成功了，界面给出橙色提示。
- `recommendedVRAMGB`：81 帧在 16 GB 上提示需要 24 GB（原来只有 49 帧提示 16 GB）。

### 5. `web_gen.py` 同步配方
Gradio 外壳与 app 同一套参数（`--vae-tiling --vae-tile-size 256 --params-backend te=cpu
--diffusion-fa --scheduler smoothstep`，不做 conv-direct），输出 PNG 序列到
`~/Desktop/ToshLLM_videos/run_*/`，有 ffmpeg 时合成 mp4。原文件备份在同目录 `.bak`。


## 提交：local: 视频进度分阶段、运行时间预估、run.json 记录

### 1. 解码阶段的进度不再回跳（bug）
引擎在采样和 VAE 解码时都打印 `N/M - x s/it`，旧代码一律当采样解析，于是采样一结束
就变成“step 1/36”、进度从 100% 掉到 3%，并持续整个解码（1280×704 约 6 分钟），
看起来就像卡死。现在由 `VideoLogProgress` 分类：看到 `sampling completed` 切到解码，
采样占进度条 0–85%，解码按真实块数占 85–100%，并显示 `Decodificando · bloque 12/36`。

### 2. 生成前给出耗时预估
`VideoGenLimits.estimatedSeconds(model:width:height:frames:steps:)`，系数取自本机实测
（约 2.95 s/百万像素·潜帧·步；解码 105 s×(Mpx/0.399)^1.55×潜帧/9），
设置卡显示“预计 ~19 min（采样 ~12 min + 解码 ~6 min）”。只对实测过的 5B 给出，其他模型留空。

### 3. 每次成功运行写 `run.json`
`run_*/run.json` 记录模型、尺寸、帧数、步数、seed、cfg、负面提示词、首帧路径、采样/解码/总耗时和日志路径；
结果页新增“同参重跑”（`VideoRunRecord.request(gpuIndex:)` → `VideoGenPool.rerun`），
老目录里只要有 `run.json` 也能重跑。

### 4. 测试
新增 `Tests/ToshLLMTests/VideoGenTests.swift`（尺寸吸附、4n+1 吸附、按卡选默认、预估误差 <20%、
run.json 往返、日志解析、进度分类）。同时更新了两个旧断言：81 帧改为建议 24 GB；
解码工作区余量 0.35→0.30（去掉 conv-direct 后少了 50 MB）。
整套 `./scripts/test.sh` 549 项通过。

## 重新落到新上游的做法

```sh
git fetch origin
git rebase origin/main          # 或 git cherry-pick <本提交>
swift build
TOSH_NO_BUMP=1 ./make-app.sh    # 产出 dist/ToshLLM.app
rsync -a --delete dist/ToshLLM.app/ /Applications/ToshLLM.app/
```

冲突通常只在 `VERSION` 和 `Sources/App/AboutTab.swift` 的版本号上，保留本地号即可；
`VideoGen*.swift` 若上游也改了同一个文件，按上面的 1–4 条重新对照一遍。
