# 本地改动（非上游）

这些改动在本仓库的 `main` 之上单独提交，用于个人机器的视频生成优化（16 GB A 卡 / 16 GB）。
拉取上游后按下面的清单把提交重新挪上去；`git log --grep "local:"` 能找到全部。

## 提交：local: Wan 2.2 5B 在 16 GB 上的配方与尺寸一致化

### 1. 移除 5B 的 `--vae-conv-direct`
`Sources/Video/VideoGen.swift`，`VideoGenCatalog.wan22TI2V5B.extraArgs`。

实测（16 GB A 卡 16 GB，本机模型）：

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

## 第三轮：中文提示 + 还能修的 bug

### 1. 中文界面文本补齐
本地化是 `loc.t(西语, 英文)` 内联，`Assets/lang/<code>.json` 按**英文原文**做覆盖层。
本轮新增 7 条字符串（解码分块、耗时预估、同参重跑、失败说明、查看完整日志、文件不见了），
已 `python3 scripts/extract-strings.py` 重生成 `_template.json`（2084 条）并把中文补进 `zh.json`（2084 条，缺 0）。
以后改了界面文案，跑同样的两步即可。语言在设置里切换（`SettingsKeys.language`，`defaults write dev.engel.toshllm language zh`）。

### 2. 进度条按本次实测比例切分采样/解码
原来写死采样占 85%，1280x704 那种“采样 12 min + 解码 6 min”的任务会先冲到 85% 再爬。
现在 `plannedSampling`/`plannedDecode` 一起算，`samplingShare = 采样/(采样+解码)`（夹在 0.5–0.95）。

### 3. 24 GB 卡默认打开最大横屏尺寸
`VideoGenLimits.defaultSize` 原来在 ≥24 GB 时返回 `sizes[0]`，而 5B 的 `sizes[0]` 是 832x480，
24 GB 卡反而拿到最小的一档。改为取最大的横屏尺寸（5B → 1280x704）。16 GB 仍是 ~480p。

### 4. “同参重跑”在队列未启用时会卡住
`VideoGenPool.rerun` 原来只在 `queueActive` 已开时才入队；生成器在忙但队列没开时请求会被搁置、永远不跑。
现在先 `queueActive = true` 再入队。

### 5. 首帧文件不在了要当面说
首图选择器只存路径，文件被移动/删除后引擎会在加载阶段失败。现在 `initImageExists` 参与
`canSubmit`，并在缩略图旁显示“文件不见了”。

## 第四轮：文本编码器换 Q8_0 + 低于原生尺寸的提示

模型文件自己下载（不放仓库）：`~/models/imagen/umt5-xxl-encoder-Q8_0.gguf`
（https://hf-mirror.com/city96/umt5-xxl-encoder-gguf/resolve/main/umt5-xxl-encoder-Q8_0.gguf ，约 5.6 GB）。

### 1. Wan 的 umt5 默认用 Q8_0
`VideoGenCatalog.umt5` 的 `fileName`/`urlString` 改为 Q8_0（5.62 GB），
并把 Q4_K_M 放进 `formerFileNames`：老机器上已有的 Q4 仍算“已安装”，
`Models.componentFile` 按名字顺序命中，两份都在时自动用 Q8。
理由：T5 每次只在 CPU 上编码一遍（`--params-backend te=cpu`），多 2 GB 只多几秒加载，
不占显存；而 4-bit umt5 掉的是提示词遵循度——比多跑十几个采样步有效得多。
实测：Q8 编码 6.99 s、加载 5.58 s（832x480/9 帧冒烟跑）。

### 2. 低于原生尺寸时给提示
`VideoGenTab.sizeBelowNative`：所选尺寸像素数 < 模型最大横屏尺寸的 85% 时，
在分辨率下方显示“低于模型的原生尺寸（1280x704）：细节会变软”。
832x480 只有 5B 原生 1280x704 的 44% 像素，这是“画面糊”的主因，不是步数问题。

## 第五轮：文本编码器可选 + 组件区显示真实文件名

### 1. 编码器三档可选
`SettingsKeys.videoTextEncoder`（默认 "auto"）：`auto` 用磁盘上最好的（Q8 优先）、`q8`、`q4`。
`VideoGenerator.textEncoder(path:preference:)` 只做一件事：目标文件确实在同目录才替换，否则原样返回，
所以选了 Q4 但机器上没有 Q4 时不会拼出死路径。侧栏“文本编码器”一行可切。

### 2. 组件区显示真正会被传给引擎的文件名
原来是目录里的 `component.fileName`（Q8），两份 umt5 都在时会与实际使用的不一致；
现在显示 `models.componentPath(component).lastPathComponent`。

### 3. 语言键修正
`SettingsKeys.language` 是 `"lang"`，之前写的 `defaults write ... language` 是错键，中文一直没生效。
正确：`defaults write dev.engel.toshllm lang -string zh`。

## 第六轮：LoRA 模块（ComfyUI 式扩展的第一块）

- `~/models/imagen/lora/` 放 `.safetensors`（也认 `.gguf`/`.pt`），侧栏自动列出，勾选 + 权重 0–2（步进 0.1）。
- 生成时 `VideoGenerator` 追加 `--lora-model-dir <该目录>`，并在 prompt 末尾拼 `<lora:name:0.80>`（sd.cpp 的写法）。
- 选择存 `SettingsKeys.videoLoRAs`，格式 `name=0.80;other=1.00`；文件被删掉的名字自动失效，不会一直挂在每个 prompt 上。
- `VideoLoraLibrary` 放在 VideoGen.swift，纯解析函数不带 actor 隔离（好测），访问 `ModelStore` 的几个标 `@MainActor`。
- 测试：`testLoraSelectionRoundTrips`（552 项全通过）。

另：实测 `sd-cli` 在 `vid_gen` 模式下支持 `--upscale-model`（ESRGAN）与 `--end-img`（flf2v）、`--control-net`，
ESRGAN 4× 实测 832x480 → 3328x1920（5 帧一次约 8.5 s）。这两块留给下一轮。

## 第七轮：MiniMax-H3 视频流程（音视频一体）

引擎侧：`vendor/stable-diffusion.cpp` 已内置 H3（`src/model/diffusion/minimax_h3.hpp`、`minimax_h3_vae.hpp`、`minimax_h3_audio_vae.hpp`），
参考 `docs/minimax_h3.md`；随包的 `sd-cli` 是 master-920，可以直接跑，不用换引擎。

### 1. 模型（四个文件，放 `~/models/imagen/h3/`）
- 扩散：`minimax_h3_fl2va_pruned-Q4_K_M.gguf`（11.42 GB，leejet/MiniMax-H3-GGUF，剪枝版）
- 视频 VAE：`minimax_h3_video_vae_fp16.safetensors`（5.21 GB，Comfy-Org/MiniMax-H3）
- 音频 VAE：`minimax_h3_audio_vae_fp32.safetensors`（0.61 GB）
- 文本编码器：`qwen3vl_32b_minimax_h3-Q2_K_M.gguf`（13.10 GB，32B 的 Qwen3-VL；32 GB 内存下用 Q2，Q4 是 18.2 GB 会顶到内存上限）

### 2. 配方差异（已写进 `VideoGenCatalog.minimaxH3FL2VA`）
`--cfg-scale 1.0`（蒸馏）、`--flow-shift 12`、`--fps 24`、`--offload-to-cpu`、`--rng cpu`；
不再传 `--params-backend te=cpu`（编码器走 `--llm` 并由 offload 管），由 `textEncoderOnCPU = false` 控制。
帧数网格是 **17n+5**（5/22/39/56/73/90/107/124），不是 Wan 的 4n+1：
`VideoGenModel.framePresets` 新增，`VideoGenLimits.nearestFrameCount(_:presets:)` 按各自网格吸附，
`VideoGenerationRequest.init` 和侧栏下拉都改用 `model.framePresets`。

### 3. 音频
`--audio-vae` 一给，引擎会在输出目录写一个同名 `.wav`（`examples/cli/main.cpp` 的 sidecar 逻辑）。
`hasAudio = true` 的模型在侧栏显示“同时生成音频”的说明。

### 4. 实测（16 GB A 卡 16 GB / 32 GB RAM，2026-12-01）
864x480 / 5 帧 / 8 步：模型加载 16.1 s，采样 5.75 s/步，视频 VAE 30.7 s，全程 130 s，出图正常。
按潜帧线性外推，56 帧约 60 s/步 → 12 步 ≈ 13 min 采样。
注意：随包的 sd-cli（master-920）会把音频潜变量解码出来（日志有 "decoding audio latent completed"），
但这一版二进制没有把 wav 交给 CLI 的保存逻辑（既没有 sidecar 也没有 "save result audio" 日志，
输出 .webm 也不带音轨）。源码里 `src/pipeline/video.cpp` 末尾确实写了 `*audio_out = generated_audio`，
说明随包二进制比 vendor 源码旧。要出音频需要按 vendor 重新编 sd-cli，属于下一轮的事。

## 第八轮：H3 首帧 + 尾帧（flf2video）

引擎本来就吃 `-i/--init-img` 和 `--end-img`，这一轮把它接到界面上：

- `VideoGenModel.supportsEndFrame`：只有 `minimaxH3FL2VA` 为 true（当 Wan 的 I2V 用不到）。
- `VideoGenerator.generate(endImagePath:)`：仅当 `model.supportsEndFrame` 且文件存在时追加 `--end-img`。
- `VideoGenerationRequest.endImagePath`、`VideoRunRecord.endImage`（`String?`，旧 run.json 仍可解析）。
- `VideoGenTab`：`endImage` 状态 + `endImageRow`（在首帧行下面）+ `pickEndImage()`，
  文件被删时 `endImageExists` 变 false 并挡住提交（和首帧同样的提示）。
- 本地化：`End image (flf2video)` → 「尾帧（首尾帧插值）」，
  `The frame the clip must end on…` → 「这条片子必须停在的这一帧。留空则由模型自己编一个结尾。」
  `zh.json` 现 2091 条，缺 0。

实测（864x480 / 22 帧 / 8 步 / 2 张关键帧，16 GB A 卡）：
采样 344.7 s（≈39 s/步）、视频 VAE 26.5 s、音频 VAE 0.78 s，总约 6.5 分钟。
首帧与尾帧都严格落在给定图上，中间帧在其间插值，说明 `--end-img` 生效。

## 第九轮：重编 sd-cli，打通 H3 的音频

### 1. 真正的丢音点（不是二进制太旧）
`examples/cli/main.cpp` 的 `save_results()` 里，音频 sidecar 只在「单文件输出」和「多图合成一个视频」两条路径写。
app 用的是 `-o .../frame_%03d.png` 这种**序列模式**，该分支存完 PNG 就 `return` 了，
`generated_audio` 被直接丢弃——所以日志里有 `decoding audio latent completed`，磁盘上没有 wav。
随包二进制的版本号（master-920-2f88688+）本来就是对的，之前的判断有误。

### 2. 引擎侧（一个补丁，能随上游重放）
`patches/image/0068-image-video-audio-sidecar-with-frames.patch`：序列分支写完帧后，
在**帧所在目录**写 `audio.wav`（32 kHz / 立体声 / Int16，长度 = 帧数 ÷ fps）。
`scripts/build-engines.sh` 的 `build_image_engine()` 里显式 `git apply` 这个补丁（排在 0067 之后）。
重编命令（增量，不动 metallib）：
```sh
cmake --build vendor/stable-diffusion.cpp/build-static --config Release -j 8 -t sd-cli
TOSH_NO_BUMP=1 ./make-app.sh && rsync -a --delete dist/ToshLLM.app/ /Applications/ToshLLM.app/
```

### 3. app 侧
- `VideoGenerator.audioURL`：每次开始生成时清空，成功后若 `runDir/audio.wav` 存在就指过去。
- `GeneratedVideo.audioURL`：从帧目录推算，**历史片段/重启后照样能播**，不需要 run.json。
- `VideoExporter.writeMP4(frames:fps:audio:to:)`：多一条 AAC 音轨（32 kHz/128 kbps），
  wav 由 AVAssetReader 读成 PCM 再交给 writer。
- 结果区在帧数旁边显示「带声音 🔊」按钮，点了用系统播放器打开 wav。
- 文案：`With sound` → 「带声音」，`Play the soundtrack` → 「试听音轨」。

### 4. 实测（16 GB A 卡 16 GB，2026-12-02）
864×480 / 22 帧 / 8 步：`audio.wav` 0.925 s、32000 Hz 立体声，RMS 0.095 / 峰值 0.373（有声内容，非静音）。
导出的 mp4 同时含 `avc1`（H.264）与 `mp4a`（AAC），音轨 0.925 s 与画面等长。
样例片段：`~/models/imagen/video/toshllm_2026-12-02_08.00.00_a7c3/`（帧 + audio.wav + out.mp4）。

注意：音频长度严格等于 帧数 ÷ fps，所以 5 帧只有 0.2 s。要听出内容至少 56 帧（约 2.3 s），
真正的成片建议 124 帧（约 5.2 s），采样时间按 39 s/步 × 步数估。

## 第十轮：H3 加速 LoRA（LightX2V Turbo 4/8 步）

### 1. 结论
H3 有加速 LoRA，主流是 **LightX2V / ModelTC 的 Turbo**（`lightx2v/Minimax-h3-Turbo`），
fl2v 与 ref2v 各一套、4 步与 8 步各一版。我们的底座是 **FL2VA**，所以只用 `fl2v` 那两个；
`ref2v` 的挂了也没用（不同 trunk），`-Acc-8Step`（阿里 PAI PDD 蒸馏）带 32 份 head bank，
普通 LoRA 加载器读不了，sd.cpp 用不了。仓库内镜像：`~/models/imagen/lora/upstream/`。

### 2. 为什么要转换
LoRA 是 diffusers 命名（`transformer_blocks.N.attn.to_q.lora_A.default.weight`、bf16、alpha 在 metadata 或逐张量），
sd.cpp 按**自己模型的张量名**加 `lora_down/lora_up/alpha` 找权重，而 H3 的 trunk 是**融合**的：
`attn.qkv_proj`（q|k|v）与 `mlp.fc1`（gate|up）。sd.cpp 对同名张量支持多段（`.1`、`.2`）自动拼接，
所以 q/k/v 只用改键、按段排列，**不需要重算权重**。

`scripts/convert-h3-turbo-lora.py`：纯改键 + 拷字节（bf16 原样），
- `transformer_blocks.N.` → `blocks.N.`，`token_refiner.refiner_blocks.N.` → `token_refiner.blocks.N.`
- `attn.to_q/to_k/to_v` → `attn.qkv_proj` + `.1` / `.2`
- `attn.to_out.0` → `attn.out_proj`；`ff.net.0.proj` → `mlp.fc1`；`ff.net.2` → `mlp.fc2`
- alpha 优先取逐张量值（bf16/f16/f32 都能读），否则取 metadata 的 alpha/rank

两个产出（放在 `~/models/imagen/lora/`，app 的 LoRA 列表直接能看到）：
`h3_fl2v_turbo_4step_sd.safetensors`（alpha=8, rank=128 → scale 0.0625）、
`h3_fl2v_turbo_8step_sd.safetensors`（v1.2 逐张量 alpha，原本还有 adaln/norm_out 的 LoRA，
本 GGUF 的 adaln 是 8 维曲线表（`adaln_t_table` [8,1025]），维度对不上，转换时丢弃 153 个键）。

### 3. 实测（864×480 / 5 帧 / 16 GB A 卡）
| 配方 | 采样 | 备注 |
| --- | --- | --- |
| 无 LoRA / 8 步 | 181 s | 基线 |
| 4 步 LoRA / 4 步 | 75 s | 画质与基线同档，链条/雷云细节略软 |
| 8 步 LoRA / 8 步 | 125 s | 细节最接近基线 |

引擎日志会打印 `apply lora at runtime` / `apply_loras completed`，说明权重真的合进去了。
注意 LoRA 只能改**步数**，不省显存；`<lora:...>` 标签由 app 的 LoRA 勾选自动拼到 prompt 末尾。

## 十一 / 十二、Ref2VA、输出目录、首帧行、模型与 LoRA 下拉

### 1. Ref2VA（参考图 + 参考音频）
sd-cli 的 `-r/--ref-image`、`--ref-audio` 可重复，且**不能**与 `-i/--init-img`、`--end-img` 同用。
`VideoGenModel.supportsReferences`（目前只有 `hasAudio && name.contains("MiniMax-H3")` 为真）打开后：
- `generate(refImagePath:refAudioPath:outputDirectory:)` 传 `-r` / `--ref-audio`，并**压制** `-i` 与 `--end-img`；
- `VideoGenerationRequest` 增 `refImagePath/refAudioPath/outputDirectory`（都有默认值，向后兼容），`VideoGenPool` 转发；
- 侧栏多出「参考图（Ref2VA）」「参考音频（配乐）」两行，选中后首尾帧整块变灰。

实测：`minimax_h3_fl2va_pruned-Q4_K_M.gguf` 能直接进 Ref2VA 分支（日志
`MiniMax-H3 Ref2VA: 1 image(s), 0 video(s), 1 audio clip(s)`，`preprocess ref[0]: 1024x580`），
5 帧 4 步正常出帧 + `audio.wav`，首步多约 40 s。文档里的 ref2va checkpoint 不是必须的。

### 2. 输出目录可选
`SettingsKeys.videoOutputDirectory`（空 = 默认 `<imagen>/video`）。空时行为完全不变；
非空时每个片段直接建在所选目录下的 `toshllm_<日期>_<时间>_<token>/`。
侧栏「保存位置」一行：`默认` 按钮打开 NSOpenPanel（只选目录），右侧 `×` 回到默认。

### 3. 首帧行不显示
H3 的 `supportsI2V` 是 false，旧代码只按它决定显示 `initImageRow`，于是只剩尾帧。
改为 `if supportsI2V || supportsEndFrame { initImageRow; if supportsEndFrame { endImageRow } }`。
标签也改口语：H3 显示「首帧（img2video）」，true-I2V 模型显示「首帧（图生视频）」。

### 4. 模型 / LoRA 下拉
- 模型 `Picker` 显式 `.pickerStyle(.menu)`，选项文字改成 `pickerLabel`＝`名字 · trunk 文件名（去扩展名）`，
  一眼能看出跑的是 Q4 还是 Q8。
- LoRA 由复选框墙改成 `Menu`（`Toggle` 勾选，label 显示已选清单），选中的每个 LoRA 下方一条权重 Stepper（0–2）。
- `loraSelection` 只保留**磁盘上真实存在**的文件：转换后改名、把 diffusers 原件挪进 `upstream/`，
  旧的选择会被自动忽略，不会再拼出 `<lora:不存在的名字>` 让 sd-cli 加载失败。
- 模型说明（`detailEN`）改走 `loc.t(model.detailES, model.detailEN)`，英文原文当 key，`zh.json` 里能覆盖成中文。

## 十三、可复现的 run.json、输出目录与进度

### 1. run.json 现在记得参考素材和输出目录（原先的真 bug）
`VideoRunRecord` 只存了 `initImage/endImage`，于是 Ref2VA 生成的片段点“同参重跑”会变成一次
纯文生视频——参考图和配乐都丢了。现在多三个可选字段 `refImage/refAudio/outputDirectory`：
- 用参考素材跑的时候，记录里 `initImage` 置空、`endImage` 置 nil（引擎本来就忽略它们），
  存的是真正生效的那份参数；
- `request(gpuIndex:)` 会带着 refs 和目录回来，文件已被删掉就自动清空；
- 老的 run.json 没有这些键，`decode` 出来是 nil，行为不变。
- 模型已不在 catalog 里时，结果卡不再显示“同参重跑”（否则会静默换模型）。

### 2. 输出目录
- 生成前先 `createDirectory`，失败就直接失败并提示「没有写入权限：<路径>」，
  不再等采样十几分钟后由引擎写第一张 PNG 时报错。
- 侧栏现在显示完整路径（`~/models/imagen/video`），而不是只有文件夹名；
  自选目录时多一个「在 Finder 中显示」和一个「恢复默认」。

### 3. 进度与 ETA 按模型校准
H3 之前沿用 Wan 拟合的 decode 公式（864x480x22 帧算出 ~79 s，实测 26 s），
导致进度条在采样阶段爬得极慢、后半段猛跳。现在 `VideoGenModel` 有两个可选实测值：
`decodeSecondsPerMPxFrame`（H3 = 2.85）与 `samplingShareOverride`（H3 = 0.86）。
`VideoGenLimits.decodeSeconds(for:width:height:frames:)` 优先用实测值，Wan 仍走原拟合。

### 4. 失败原因说人话
- 取消：`exit 15` 以前显示空白，现在「已取消」；
- `exit 0` 但一张 PNG 都没有：以前显示「exit 0」，现在「引擎没有写出任何画面」；
- 上一轮的解码任务会拿 token 比对，晚到的旧结果不会覆盖新一次生成的画面和状态。

### 5. 两个新警告
- 配乐时长 vs 片子时长（帧数/fps）差 15% 以上时提示“只会用到开头/后半段没有音乐”——
  H3 的出片音频长度恒等于帧数/fps，不是引擎 bug；
- 选了带 `h3` 的 LoRA 但模型不是 H3（或反过来）时提示，避免权重加载成功却把画面毁掉。

## 十四、历史片段回读与按配乐对齐帧数

### 1. 画廊不再只活在内存里
以前 `VideoGenPool.gallery` 只在本次会话有效，关掉 app 之后磁盘上明明还有 `video/toshllm_*`，
界面却是空的。现在进入视频页时 `loadHistoryIfNeeded()` 会：
- 扫 `~/models/imagen/video`（外加自选的输出目录）下所有 `toshllm_` 开头的文件夹，
  按修改时间取最新 30 个，只解一张缩略图（最长边 960px）；
- 有 `run.json` 就用它的 prompt/尺寸/帧数/fps/seed/耗时，没有就用首帧的像素尺寸和帧数兜底；
- 已经在画廊里的按路径跳过，所以换输出目录后再调一次也只是补扫，不会出现重复卡片。

扫描逻辑抽成 `VideoHistory.clips(in:limit:existing:)`（不依赖 model store），
单测 `testHistoryReadsClipFoldersNewestFirst` 覆盖排序、缺 run.json、空文件夹和去重。

### 2. 配乐长度 → 帧数
H3 的出片音频长度恒等于帧数 ÷ fps，选了 30 秒的曲子但只生成 2.3 秒，音频只会用到开头。
现在选完参考音频，在“帧”下面会出现「按配乐对齐（N 帧 · X.Xs）」：
取模型 `framePresets` 里第一个 ≥ 音乐时长 × fps 的档位（超过最大档就取最大档）。

## 十五、从 ComfyUI 的 H3「双采」工作流取来的三件事

参考工作流：`黑科技加速双采-self-lift工作流.json`（ComfyUI，H3 + 自定义 SelfLift 采样器）。

### 1. 多张参考图（Ref2VA 多图）
工作流里 `MiniMaxH3ReferenceToVideo` 有 7 个 `ref_image_N` 槽位，提示词用 `<Picture 1..N>`
指代。sd.cpp 的 `-r` 本来就可以重复（`docs/minimax_h3.md`：`--ref-image` 可重复，
参考图按 image → video → audio 的顺序喂给 Qwen3-VL），所以 app 侧只是把单个字段换成列表：

- `VideoGenerator.generate(refImagePaths: [String])`，每个路径一条 `-r`，**顺序即 `<Picture N>`**；
- `VideoGenerationRequest.refImagePaths`，`refImagePath` 变成取第一个的计算属性（老调用点不受影响）；
- `run.json` 新增 `refImages`（多图时写），`refImage` 仍写第一张，读回时以 `refImages` 为准并过滤已删除的文件；
- 界面 `referenceRows` 改成带编号的行（「参考图 1 / 2 …」），「添加…」可多选，上限 6，单行可替换或删除。

实测（装上现在的 sd-cli，5 帧 / 4 步 / 带 4 步 LoRA / 两张参考图）：
采样 94s、视频 VAE 35s、音频 VAE 1.1s，两张参考图的语义都进了画面。

### 2. 768p 尺寸 1344×768
工作流的尺寸表把 0.98 MP / 16:9 标成官方 768p（`multiple=32`）。H3 的 `sizes` 补上
`1344×768` 与 `768×1344`，并补了 `1152×640 / 640×1152`（0.7 MP 档）作为中间档；
16 GB 卡仍默认开在 864×480（`defaultSize` 取第一个 ≤0.42 MP 的尺寸）。

### 3. 提示词骨架与步数提示
- `VideoPromptTemplate.h3(references:soundtrack:)` 生成工作流里 Qwen 扩写节点产出的那套结构
  （`subject_definitions` / `summary` / `retention_analysis` / `detailed_description` /
  `overall_soundscape` / `non_diegetic_music`，主体用 `<Subject N>`、参考图用 `<Picture N>`、
  有参考音乐时写 `<Audio 1>`），参考图数量决定写几个 subject。界面提示词标题右侧「Plantilla H3」按钮插入。
- LoRA 区下方加一行提示：用少步 LoRA 就把步数设成它训练的步数（4 步 LoRA → 4–6），再加步数几乎不涨质量。

### 没有搬的部分（写下来免得以后重复评估）
- **self-lift 双采**：低分辨率先采一半步数 → `minimax_h3_latent_upscaler_3d_fp16_V2` 把 latent 3D 上采样 2× →
  剩下几步在高分辨率收尾。sd.cpp 没有 latent 空间的 3D 上采样（`--upscale-model` 只作用于出图），
  引擎侧不支持，app 里无法等价复现。想要"先 480p 再 768p"，只能靠逐帧 ESRGAN（见下）而不是 latent 重采样。
- **LowVRAM attention / chunk feed-forward / block-sparse attention / comfy kitchen attention**：
  都是 ComfyUI 的显存与注意力实现，sd.cpp 自己的 `--offload-to-cpu` + VAE tiling 已经覆盖同类目的，不可移植。
- **TAE 预览解码（taeh3）**：实时预览用的轻量解码器，sd.cpp 无对应物。
- **本地 Qwen 扩写节点**：把 6 张图 + 一句中文扩写成上面那套结构。要做相当于再接一个 VLM 推理，独立的一轮工程。
- **Dmad 4 步 LoRA**（`dmad_minimax_h3_4step_full_critic`，工作流作者说"文戏"用它、强度 1）：
  hf-mirror 上没有找到同名权重；现有 LightX2V 4/8 步 LoRA 已覆盖同样用途。

## 十六、逐帧 ESRGAN ×2 放大导出

片子只有 864×480 是画质天花板的主要来源之一。结果区页脚新增「Ampliar ×2 / 放大 ×2」菜单，两档模型：

- **×2 原生（默认，快）**：`2x_NMKD-DeGIF_210000_G.pth`（hf-mirror `gemasai/2x_NMKD-DeGIF_210000_G`，
  66 MB），一帧一次进程、直接出 1728×960，864×480 一帧 5.6 s；22 帧实测 **124 s**。
- **×2 锐**：`4x-UltraSharp.pth` 出 4× 再用 `ImageUpscaler.halve`（ImageIO 缩一半），
  一帧 7.0 s；金属高光和云层对比略强一点。

两者都在帧全部完成后经 `VideoExporter.writeMP4(frames:fps:audio:)` 封装成片段目录下的 `out_x2.mp4`，
音轨沿用片段自带的 `audio.wav`（AAC 128k）。页脚显示「Ampliando 7/22」，可取消，完成后「Ver ampliado」定位；
缺模型时页面直接给「Descargar modelo」按钮，走 `ModelStore.downloadImageComponent`。

### 为什么不是「4× 再缩 = 4 倍浪费」
RRDB 的主体在当前分辨率上跑，只有最后一两层做上采样，所以 4× 的输出像素虽然多 4 倍，
耗时只比 2× 多约 25%（10.0 s vs 8.7 s @ tile 128）。换成原生 2× 省下的是「一次多余的重采样 + 上采样层」，
不是 3/4 的算力。真正的加速来自 tile：128 → 512 让 45 块变 6 块，重叠区大幅减少（8.7 s → 5.6 s）。

引擎本身是支持原生 2× 的：`ESRGANConfig::detect_from_weights` 里没有 `conv_up2`、只有 `conv_up1`
就判 `scale = 2`（`src/model/upscaler/esrgan.hpp`）。之前 `ImageGen.swift` 注释里说「只吃 4×」，
指的是 RealESRGAN_x2plus 那种前置 pixel-unshuffle（12 通道输入）的模型会被拒，不是所有 2× 模型。
图库侧的放大仍按原样（它的 tile 128 与 4× 预设是有意为之，未改）。

## 十七、H3 的尺寸与帧数实测：1152×640 的长片会解码成一片褐色

16 GB A 卡 16 GB，22 帧、4 步、4 步 turbo LoRA、同一 seed：

| 尺寸 | 结果 |
|---|---|
| 1344×768（1.03 MP） | `failed to allocate buffer, size = 10994 MiB` → segfault（exit 139） |
| 1280×736（0.94 MP） | 同上，请求 9092 MiB |
| 1152×640（0.74 MP） | 5 帧正常；**22 帧 22/22 保存成功，但每帧都是同一片褐色** |
| 1024×576（0.59 MP） | 22 帧正常，采样 153 s + 解码 44 s |
| 864×480（0.41 MP） | 22 帧正常，采样 155 s + 解码 26 s |

`--offload-to-cpu` 与 `--vae-tiling` 都开着也救不了：崩的是采样图本身的 Metal 缓冲，
不是 VAE 解码那一步。16 GB 上 H3 的实际上限是 0.6 MP。

1152×640 的长片纯色是个陷阱：日志里没有任何报错，`22/22 images saved`，
只有看图才能发现。为定位它把变量逐个排掉，结论是**跟分块、flash attention、步数都无关**：

| 变体（1152×640，22 帧） | 结果 |
|---|---|
| `--vae-tiling`（overlap 0.5 / 0.25） | 褐色 |
| 不加任何分块参数 | 褐色 |
| 1 步（排除采样阶数） | 褐色，还带轻微竖向条纹 |
| 去掉 `--diffusion-fa` | 褐色 |
| 5 帧 | 正常 |

所以规则很简单：**1152×640 只在小帧数下可用，16 GB 上把它当作不可用**。

改动：

- `VideoGenSize` 增加 `minimumVRAMGB`（0 = 任意卡）。H3 的 1280×736 / 1344×768 及其竖版标 20 GB。
- H3 的尺寸表去掉 1152×640 / 640×1152，换成 **1024×576 / 576×1024**（0.59 MP，长片实测可用）。
- `VideoGenLimits.fits(size, on: vramGB)`；尺寸下拉里放不下的档位直接置灰、标签带「· 20+ GB」，
  当前选中的档位放不下时红字提示并禁用生成按钮（`canSubmit`）。显卡未知（vram 0）时不做拦截。
- 解码耗时系数改成两段：0.6 MP 以上按 1.57 倍。

## 十八、H3 的 VAE 分块重叠默认值会毁掉画面

排查上面那条时顺带发现的第二个坑：`--vae-tiling` 走 CLI 默认的 `--vae-tile-overlap 0.5` 时，
H3 的 5 帧短片也会整片糊成一块褐色；改成 0.25 就和完全不分块的结果一致。

`src/model/vae/minimax_h3_vae.hpp` 的 `resolve_tiling_params()` 对 H3 **无条件** `enabled = true`
（它的 VAE 内部本来就分块），所以 `--vae-tiling` 真正改的是重叠率与 tile 尺寸。

实测（1152×640，5 帧）：

| 参数 | 结果 |
|---|---|
| `--vae-tiling`（overlap 0.5） | 纯褐色，废片 |
| `--vae-tiling --vae-tile-overlap 0.25` | 正常，解码更快 |
| `--vae-tiling --vae-tile-size 512` | 正常但慢 40 s |
| 不加 `--vae-tiling` | 正常，解码 55 s |

改动：`VideoGenModel.vaeTileOverlap`（只 H3 设 `"0.25"`），
`VideoGenLimits.tilingArgs(for:enabled:)` 统一拼 `--vae-tiling` 与 `--vae-tile-overlap`，
Wan 仍走 CLI 默认。**以后加新模型，若出纯色/色块，先查 VAE 分块重叠。**

**教训：视频生成的「成功」不可信，必须抽帧目检。**

## 十九、长视频靠分段续接，再一次生成不出来

H3 41 帧顶点约 2.5 s，22 帧约 1.4 s。想要 5–10 s 不能靠加帧，靠**分段续接**：

- 新控件「Duración / 时长」`1–4 ×`，存 `SettingsKeys.videoSegments`，写进
  `VideoGenerationRequest.segments` 和 `run.json` 的 `segments`。
- `VideoGenerator` 拆成「一次 run = 多个 segment」：`spawnSegment()` 起进程，
  `finish()` 收下这一段后，取**最后一个 PNG** 作为下一段的 `-i` 首帧（最后一段
  才带上用户选的 `--end-img`），帧数/步数/种子/LoRA 全部沿用。
- 段目录 `seg_01/`、`seg_02/`…；接缝交叉淡化 `VideoGenerator.fuse()`（默认 4 帧，
  `seamFadeFrames()` = `min(4, frames/5)`），淡化帧写在 `seam_xxxxxx/`，最后
  `writeSequence()` 把整条按 `frame_%03d.png` 落到 run 根目录，历史读取和导出
  mp4 都当成一条片子。
- 音频：每段各写一份 `audio.wav`，拼接后对不齐，**多段时直接丢弃**（UI 有
  `speaker.slash` 提示）。要配音得等引擎侧支持整段生成，或用 Ref2VA。
- 估算改成「单段 × 段数」，`VideoGenLimits.estimatedSamplingSeconds` 抽出来，
  进度条的采样/解码比例也按剩余段数缩放。
- OOM 文案改成可执行建议：`oomMessage()` 说明「先降分辨率、不是降帧数」，
  并给出这张卡能跑完的档位（`recommendedSize`）。
- 历史片段新增「Usar ajustes / 使用这些设置」：只把尺寸、帧数、步数、种子、
  负向提示词、段数写回面板，不自动开跑（复用 `VideoGenPool.restoreRequest`）。

接缝没做光流过渡：淡化 4 帧足够藏住「重新起跑」的那一下，再做代价不值得。
## 二十、界面全中文、提示词一律中文

- 界面语言是 `zh`，走 `Assets/lang/zh.json` 的英文→中文映射；漏一条就会掉回英文
  （` · recommended`、`Use settings`、`Upscale model` 这些新增文案就是这么露出来的）。
  现在 `zh.json` 已补齐，并加了 `LocalizationCoverageTests`：`_template.json` 里
  任何键在 `zh.json` 缺失或为空，测试直接失败。**新增 UI 文案必须同时写中文。**
- 所有提示词内容改中文：`VideoPromptTemplate.h3()` 的骨架（字段名仍是 H3 认识的
  英文键，内容全中文）、负向提示词本来就是中文。
- 聊天侧新增 `VideoPromptTemplate.h3Guide`（中文「H3 提示词写法」），聊天设置里
  「全局系统提示词」多了一个按钮「插入 H3 提示词写法」，一键把规范贴进系统提示词，
  本地模型就能按 `subject_definitions → summary → retention_analysis →
  detailed_description → overall_soundscape → non_diegetic_music` 的结构写中文提示词。
- 预览右下角的喇叭改成纯图标按钮：原来用 `Label("Con sonido")` 塞进
  `GlassIconButtonStyle` 的 28×28 圆里，文字把基线顶歪，和「22 帧」不齐。
## 二十一、提示词扩写：一句话 → H3 结构（本地模型）

- `Sources/Video/VideoPromptExpander.swift`：POST `127.0.0.1:<SettingsKeys.port>/v1/chat/completions`，
  和聊天用同一个 llama-server（`stream:false`、`X-Tosh-Agent: off`、`max_tokens 900`、
  `enable_thinking:false`），系统提示词 = `VideoPromptTemplate.h3Guide` + 当前骨架
  （参考图数量、是否有配乐），所以扩出来的东西能直接粘回提示词框。
- 输出清洗：`stripFence()` 去掉 ``` 围栏，`clean()` 砍掉第一个结构键之前的一切
  （模型爱写「**提示词：**」标题）。
- UI：提示词框右上角「扩写 / Ampliar」（仅在有内容时出现）+ 转圈；成功后框内容替换，
  旁边出现「还原 / Deshacer」；失败在框下给红字（服务没起、上下文满、空输出）。
- 实测（gemma-4-12b-it-q4-k-m，16 GB A 卡）：一句话 → 完整六段结构，约 11 s。
  模型未加载时第一次请求会先加载，可能要等十几秒到一分钟。
- 注意：本地服务只有一个槽位，聊天正在生成时点扩写会排队等它。
## 二十二、对齐官方 H3 结构、剧本模式、生图提示词扩写

- 依据官方仓库 `MiniMax-AI/MiniMax-H3` 的 `skills/h3-prompt-writing`（浅克隆读的，
  `references/base-en.txt` / `ref-en.txt`）。之前自拟的六段结构其实只属于 Ref2VA；
  基础模式是「可选对齐句 → integrated_multimodal_description →
  overall_soundscape → non_diegetic_music」。
- `Sources/Video/H3Prompt.swift`：
  - `Variant`（t2va/i2va/fl2va/l2va/ref2va）+ `variant(hasInit:hasEnd:hasRefs:)`：
    有参考图优先 Ref2VA（和「参考图不能跟首尾帧同用」一致）。
  - `instruction()`：I2VA 写「目标视频 0.00 秒处，<Picture 1>（来自 [Shot 1]）被完整引用。」，
    FL2VA 两张图分别对齐 0.00 和总时长（两位小数），L2VA 只有一张对末尾；T2VA/Ref2VA 没有这句。
  - `skeleton()`：按模式给骨架，时长真实（2.50 秒这种），参考图最多 6 个槽。
  - `guide()`：12 条中文规则（切点 `00:03.500` 递增、只有信息变化才切、运镜三维、
    `(S1)` 说话人、`<d>[Chinese]…</d>` 台词、屏上文字加引号、soundscape 不重复台词、静音写 N/A）。
  - `timestamp()`：官方切点格式 `mm:ss.mmm`，用于 `H3Shot.render`。
- 剧本：`H3Shot` / `H3Script`（JSON 模型）→ `render(variant:duration:references:hasAudio:)`
  把分镜拼回官方结构（Ref2VA 走六段，其余走三段）。`VideoPromptExpander.parseScript`
  容忍围栏、前后废话、以及中英两套字段名（片名/标题、景别/构图、运镜/镜头…）。
- UI（视频页提示词卡）：
  - 「扩写」按当前模式+真实时长生成整段提示词；
  - 「剧本」先生成 JSON 分镜，弹 `H3ScriptSheet`：每镜显示时间、景别运镜、画面、台词、
    声音，可以「用这一镜」或「用整段剧本」；两处都会回填提示词框并可撤销。
  - 「H3 模板」按当前模式与 `stitchedSeconds(segments)` 插入，不再是固定 Ref2VA 骨架。
  - 聊天设置的「插入 H3 提示词写法」改由 `H3Prompt.guide(.ref2va…)` 提供，末尾补一句
    其余四种模式的结构差异。
- 生图：`Sources/Images/ImagePromptExpander.swift`，同一台本地服务；系统提示词要求
  120–180 字中文自然语言（主体→环境→光线→视角→风格质感），禁「高清/杰作/8K」词表，
  img2img 时保留原构图。`ImageInstanceForm` 的提示词框上方加「扩写」（含撤销、错误行）。
- `VideoPromptTemplate` 现在只是 `H3Prompt` 的薄包装（聊天按钮仍在用 `h3Guide`）。
- 实测（gemma-4-12b-it-q4-k-m、16 GB 16 GB A 卡）：扩写约 16 s 出三段结构；
  剧本约 10 s 出合法 JSON，两镜时长 1.25+1.25=2.50，镜头切点格式正确。
- 测试：`testH3SkeletonFollowsTheOfficialShapePerMode`、`testH3VariantAndDurationComeFromThePanel`、
  `testScriptParsesLooseJSONAndRendersOfficialTiming`、`testImagePromptCleanDropsLabelsAndAdvice`
  替换了旧的六段断言；`LocalizationCoverageTests` 要求新文案都有 zh.json。

## 二十三、生图提示词按模型分流；加入 Krea 2 Turbo

- 生图扩写不再一套提示词打天下，`ImagePromptExpander.family()` 按模型名分流：
  - **Qwen-Image 2.1 / Turbo**：照 iamyoki/qwen-image-2.1-skill 包装的官方
    `system_prompt_t2i`：8 步（拆分需求 → 定画幅 → 开场句 → 空间/文字清单 →
    走画面 → 文字写法 → 单独一句光 → 一句总收），一段约 20 句、400–500 词英文，
    客观观察者语气、8–14 个方位词、禁 masterpiece/8K/高清这类空词。
    输出 JSON `{"rewritten_prompt", "wh_ratio"}`；`parseQwen` 容忍围栏和前后废话。
    官方规范要求英文，所以 qwen 路径的出图提示词是英文（界面仍是中文）。
  - **Krea 2 Turbo**：90–150 词英文自然段（媒介/主体/环境/光/镜头/色彩/材质），
    不要关键词堆、不要权重参数。
  - **SD / Z-Image / Flux / 自定义**：保留原来的中文 120–180 字自然段。
- 画幅建议：Qwen 返回的 `wh_ratio` 显示在提示词框下方「建议画幅 16:9 · 应用」，
  点了就把 `cfg.aspect = custom` 并写入 `customAspect`（复用 `customDimensions`，
  base 不变，所以像素预算仍受 VRAM 限制）。换模型时建议自动清空。
- 实测（gemma-4-12b-it-q4-k-m / 16 GB A 卡）：Qwen 路径约 18 s，输出合法 JSON，
  357–450 词、方位词和收尾句齐全；模型偏短时把「20 句 × 22–28 词」写进规则后明显变长。
- `ImageGenCatalog` 新增 Krea 2 Turbo（12.8B，8 步、CFG 1、1024 原生）：
  - 社区 GGUF `vantagewithai/Krea-2-Turbo-GGUF`：`krea2_turbo-Q4_K_M.gguf`（7.49 GB，
    minVRAM 12）与 `krea2_turbo-Q6_K.gguf`（10.6 GB，minVRAM 16）；
  - Wan 2.1 VAE（`wan_2.1_vae.safetensors`，视频模块已有同名文件，可复用）+ Qwen3-VL-4B
    文本编码器（Q4_K_M，2.5 GB）；
  - 引擎侧 `vendor/stable-diffusion.cpp/docs/krea2.md` 就是这套组合；版本识别靠
    `txtfusion.projector` 张量名，不依赖文件名；
  - `recommendable: false`：16 GB 的推荐仍是 Z-Image，Krea 2 是手动选择项；
  - 许可：Krea 2 Community License，年收入 100 万美元以下可商用，大公司需企业授权。
  - **已实测**（16 GB A 卡 16 GB，Q4_K_M + Wan 2.1 VAE + Qwen3-VL-4B，1024×1024、8 步、
    euler、tile 768）：整张 127 s（其中 VAE 解码 12.6 s），图像干净、构图和逆光都对，
    7.5 GB 权重 + 2.5 GB 文本编码器能同时在卡上。Q6 未下载，需要更高精度再试。

## 二十四、模型、输入、图像、视频、导出分目录

- 以前权重、生成图、生成视频全堆在 `~/models`（图还在 `~/models/imagen/` 里），
  现在按用途分开，根目录 `~/toshllm`：

  ```
  ~/toshllm/models   权重（imagen/、whisper/ 结构不变，可再分 lora/）
  ~/toshllm/input    用户选的初始图/尾帧/参考图/参考音频、遮罩
  ~/toshllm/image    文生图/图生图的结果
  ~/toshllm/video    视频结果与历史
  ~/toshllm/output   放大后的图、导出物
  ```

- `Sources/Models/LibraryLayout.swift` 是唯一真源：`root` 与五个目录常量，
  `prepare()` 在 `ModelStore.init` 里跑，幂等：
  1. 五个目录缺了就建；
  2. 若没设过自定义模型目录，把 `~/models` 的每个子项搬到 `~/toshllm/models`
     （同名跳过，搬空后删掉旧目录；自定义目录的用户完全不动）；
  3. 顺手把历史遗留的渲染物从权重目录搬走：`imagen/toshllm_*.png|jpg` → `image/`，
     文件名带 `-x2`/`-x4` 的 → `output/`，`mask_*` → `input/`，`imagen/video/*` → `video/`。
- `ModelStore.defaultDirectory` 改成 `LibraryLayout.models`；新增
  `imageOutputDirectory` / `videoOutputDirectory` / `inputDirectory` / `exportDirectory`。
- 写方全部改指向：`ImageGen` 出图 → `image/`（生成前 mkdir），放大 → `output/`
  （放大源图仍留在原地，不复制），清理只扫 `image/`；`VideoGen` 默认输出与历史根 →
  `video/`，并去掉了原来多出来的一层 `video/` 子目录；遮罩编辑器写 `input/`。
- 读入统一走 `LibraryLayout.adoptInput(url)`：选中的文件复制进 `input/`（同名同大小
  视为同一文件，失败则退回原路径），所以之后清空「下载」文件夹不会让某个渲染失败。
  图像页的初始图/参考图/遮罩、视频页的初始图/尾帧/参考图/参考音频都走这里。
- 界面与文档里的旧路径一并改掉：输出目录提示 `~/toshllm/video`、设置页模型目录说明、
  文档页「模型在 `~/models`」。
- 测试 `LibraryLayoutTests`：五个目录各自的绝对路径、默认模型目录在库内、`prepare()`
  跑两次不嵌套。
- 注意：迁移是真实的 `moveItem`，首次启动会搬 171 GB（同卷是改名，秒级）；如果旧目录
  里有下载到一半的 `.download`，也一起搬走，续传路径随之变化。

## 二十五、聊天的系统提示词里可插入生图规范（Qwen-Image 2.1 / Krea 2 / SD）

- 以前聊天设置里只有一个「插入 H3 提示词写法」，生图提示词得靠人自己记住规范。
  现在「Prompt de sistema global」下面是一个下拉菜单「插入提示词规范…」：
  - **视频 H3**：`VideoPromptTemplate.h3Guide`（原按钮，内容不变）；
  - **生图 Qwen-Image 2.1**：`ImagePromptExpander.chatGuide(.qwen)`；
  - **生图 Krea 2**：`chatGuide(.krea)`；
  - **生图 SD / Z-Image / Flux**：`chatGuide(.classic)`。
- `chatGuide(_:)` 复用图片页的同一套规则（`qwenSystemPrompt` / `kreaSystemPrompt` /
  `classicSystemPrompt`），但在前面加一句触发条件（「当用户要 Qwen-Image 2.1 的提示词时…」）
  和一句「其它问题照常回答」，所以聊天里写「给我写 qwen 2.1 生图提示词」就会按规范来，
  不需要先切到图片页。
- Qwen 的聊天版把结尾的 JSON 要求换成「只输出英文段落，最后一行写 `画幅：16:9`」。
  图片页仍走原来的 JSON（`parseQwen` 不变）；`qwenSystemPrompt` 多了一个 `json: Bool = true`。
- 插入时按标记去重（`MiniMax-H3` / `Qwen-Image 2.1` / `Krea 2 Turbo` / `图片提示词编辑`），
  连点两次不会重复粘贴。
- 新增文案已进 `zh.json`（`Insert prompt guide…`、四个菜单项、帮助文字）。
- 实测（gemma-4-12b-it-q4-k-m / 8080）：Qwen 约 25 s，输出约 300 词英文段落 + `画幅：16:9`，
  无 JSON；Krea 约 10 s，约 110 词自然段。`PromptGuideLiveTests` 在设了
  `TOSH_LLM_PORT` 时才跑，平时跳过。

## 二十六、放大结果归 output/；输入面板从 input/ 打开；聊天可“发送到生图页”

- **修 bug**：`ImageUpscaler.outputURL` 以前优先写在源文件旁边（只要可写），
  所以放大 `image/` 里的图，`-x2` 结果又回到 `image/`。现在一律写 `~/toshllm/output`，
  与分目录的约定一致。
- **清理**：`LibraryLayout.prepare()` 末尾加 `pruneEmptyRuns()`，只删 `video/` 下
  名字以 `toshllm_` 开头、除 `.DS_Store` 外为空的目录（失败/取消的运行留下的壳），
  有内容的目录一律不碰。
- **输入复用**：生图页的初始图/参考图/遮罩、视频页的初始图/尾帧/参考图/参考音频，
  打开选择面板时直接定位到 `~/toshllm/input`，上次用过的图不用再从 Finder 翻。
  选中仍走 `adoptInput`，已在 input 里的文件原样返回，不会重复复制。
- **聊天 → 生图**：助手消息的操作行多了「发送到生图页」（`photo.badge.plus`）。
  点击后 `ImageGenPool.adoptChatPrompt` 把正文写到实例 1 的提示词，末尾
  `画幅：16:9`（也认 `**画幅：** 16:9`、`Aspect:`、`宽高比：`）会转成画幅——
  命中预设就选预设，否则选「自定义」并写入比例；画幅行本身从提示词里删掉。
  然后窗口自动切到图片页、并把子模式复位到「生成」。交接通过
  `EnvironmentValues.sendToImage`，消息视图不需要知道 pool，预览和测试默认是空操作。
- 测试：`ImageHandoffTests` 五个用例（预设画幅、自定义画幅、加粗写法、无画幅行、
  空文本/只有画幅行）。全量 588 个测试通过。
- 落地后已装到 `/Applications/ToshLLM.app`；启动时 `pruneEmptyRuns()` 清掉了
  `video/toshllm_2026-12-02_20.06.05_d38d` 这个空壳（剩下 2 个有内容的片段）。

## 二十七、H3 单段帧数上限：16 GB 上 56 帧必炸，收到 39 帧

现象：视频页用 864×480 或 1024×576、56 帧、8 步 LoRA 跑 H3，第 2 步就
`ggml_metal_synchronize: command buffer 1 failed with status 5` /
`kIOAccelCommandBufferCallbackErrorTimeout`，104 秒后失败，界面提示「GPU 超时，
降低分辨率或帧数」。

实测（16 GB A 卡 16 GB，`sd-cli` + `--offload-to-cpu`，8 步 8step LoRA）：

- 864×480×56：第 2 步 GPU 看门狗超时（两次，1024×576×56 同样）
- 864×480×39：8 步全部跑完（约 45 s/it），VAE 分块解码正常，39 帧 + audio.wav 全出

结论是**单段帧数**顶到硬件上限，不是分辨率不够小；`GGML_METAL_NCB` 已经 32，
再往上（64/128）进程直接死掉，不能靠拆命令缓冲解决。

改动：

- `VideoGenLimits.frameCeiling(for:vramGB:)`：显存 < 24 GB 时 H3 单段上限 39 帧，
  其它模型不设限。
- `VideoGenLimits.defaultFrames(for:vramGB:)`：取不超过上限的最大预设，
  16 GB 打开视频页默认就是 39 帧。
- `VideoGenTab`：帧数下拉里超过上限的预设置灰；页面出现和切换模型时
  `clampFramesToCard()` 把遗留的 56 帧收回 39 帧，并显示一条橙色说明
  「单段最多 39 帧（1.6 秒），更长请用 2–4 分段」。
- `VideoGenTab` 同时补了 `clampSizeToCard()`：存着 1280×736 这类 20 GB 档时
  自动落回 `defaultSize`（16 GB 下 H3 现在是 864×480，它是训练尺寸且比
  1024×576 快约 40%）。
- `request` 里再兜一层：尺寸不合卡就换默认尺寸，帧数取 `min(frames, ceiling)`，
  面板状态再脏也不会把非法参数发给引擎。
- 测试：`testH3FrameCeilingKeepsTheWatchdogHappyOn16GB`、
  `testH3OpensAtItsTrainedSizeOn16GB`，并把旧的 `1024x576` 断言改成 `864x480`。
  全量 590 个测试通过。

想要 5–10 秒的长片：现在单段 39 帧 = 1.6 秒，4 段拼起来 6.5 秒，是这张卡能
稳定跑完的上限；再长只能等更小的模型或换卡。

## 二十八、视频放大的产物改归 output/，临时帧用完即删

`VideoUpscaler` 以前把放大帧写在片段目录的 `frames_x2/`、成片写在同目录的
`out_x2.mp4`，一段视频放大一次就在 `video/` 里多一坨 PNG。现在：

- 放大的 PNG 帧落 `$TMPDIR/toshllm-upscale-<UUID>/`，`defer` 里整个删掉，
  中途失败或取消也不留垃圾。
- 成片写 `~/toshllm/output/<片段目录名>_x2.mp4`，和图片放大统一归 `output/`。
- 两档模型不变：×2 快速（NMKD，约 5.6 s/帧）、×2 清晰（4× UltraSharp 减半，
  约 7 s/帧），两个 `.pth` 都已在 `models/imagen/` 里，不用再下载。
- 全量 590 个测试通过。

## 二十九、生图历史在启动时回读；两个页面显示磁盘占用

生图页的结果流以前只存在内存里，重启后 `~/toshllm/image` 里明明有图却看不到。

- `ImageHistory.recent(in:limit:excluding:)` 按修改时间取最新 20 张（png/jpg），
  读成缩略图塞进 `ImageGenPool.gallery`（上限 40 张，按路径去重，重复进入不会
  翻倍）；`GeneratedImage.isHistory` 标记这类条目，卡片上写「来自 image 文件夹」、
  不再显示 0 秒和假 seed。PNG 里没有存提示词和参数，所以历史卡只恢复图像本身。
- `LibraryFootprintBar`（`Sources/DesignSystem/`）异步统计目录实际占用，
  每页显示「Imagen 1.2 GB · Salida 300 MB」，右边「打开文件夹」直接在访达里
  选中这些目录，作为批量清理入口。生图页统计 `image/` + `output/`，视频页统计
  `video/` + `output/`；模型目录故意不计入。
- `LibraryLayout.footprint(of:)` 按 `totalFileAllocatedSize` 累加，嵌套的帧目录
  也算；`sizeText` 统一成 1.2 GB 这种写法。
- 测试：`testFootprintCountsNestedFiles`、`testImageHistoryReadsTheNewestStillsBack`
  （排序、limit、按路径排除）。全量 592 个测试通过。

## 三十、H3 的 39 帧是「跑完但出噪点」：单段上限改成 22

第二十七节把上限定在 39 帧是错的：那次只验证了进程退出 0、39 张图都写出来了，
没看图。用同一句提示词、同一套 4 步 LoRA、864×480 做了三组对照：

    22 帧  → 22/22 帧，晨雾里的寺庙石阶，画面正确
    39 帧  → 39/39 帧，每张都是纯紫色噪点（进程正常结束）
    56 帧  → 第 2 步 Metal 看门狗超时

结论：H3 的帧网格是 17n+5（5/22/39/56），在这张 16 GB 卡上**只有 22 帧能出画面**，
39 帧静默出垃圾。所以：

- `VideoGenLimits.frameCeiling` 对 H3 在 <24 GB 时返回 **22**；
  `defaultFrames` 跟着变成 22，视频页默认就是 22 帧。
- 帧数下拉里 39/56 仍然可见但置灰，橙字提示「单段最多 22 帧（0.9 秒），更长请分段」。
- 复古对照数据留在 `frameCeiling` 的注释里，免得以后又有人把 39 当安全值。
- 测试同步改成 22（`testH3FrameCeilingKeepsTheWatchdogHappyOn16GB`）。
- 真机验证产物：`/tmp/h3_22`（正确）与 `/tmp/h3_4step`（39 帧噪点），
  以及 `~/toshllm/video/toshllm_2026-12-02_08.00.00_a7c3` 这段 22 帧成片。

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

## 三十一、为什么 5060Ti 能出 10 秒、本机只能 0.9 秒（分段上限提到 12）

结论先说：卡在 **AMD + Metal 后端**，不是显存，也不是模型。

对照证据（社区实测，RTX 5060 Ti 16 GB + ComfyUI）：56 帧 768p、20 步 ≈ 83 秒，峰值显存 15.6 GB；1344×768×192 帧也能跑（系统内存峰值约 24 GB）。走的是 CUDA 内核 + NVFP4/INT8 剪枝权重，UNet 常驻显存，长序列 latent 有完整 kernel 支持。

本机是 ggml Metal 后端跑 AMD（16 GB A 卡 16 GB），三组实测：22 帧出画面；39 帧 39/39 写出但全是紫噪点；56 帧第 2 步 `kIOAccelCommandBufferCallbackErrorTimeout`。今天又补一组：**39 帧关掉 `--diffusion-fa`（4 步 LoRA、6 步）依然全是噪点** → 不是 flash-attention 路径的锅，是 Metal 后端在长序列 latent 上算错/静默失败。所以 "22 帧" 是后端上限，不是硬件上限。

于是把长片交给分段拼接：
- `VideoGenRequest.segments` 上限 6 → **12**（`Sources/Video/VideoGen.swift`）。
- 视频页「长度」下拉 1…4 → **1…12**（`Sources/Video/VideoGenTab.swift`），每段 22 帧（0.92 秒），11 段 ≈ 10 秒；默认每段仍从上一段末帧续接、接缝交叉淡化。
- 帧上限提示改成直接算出「约 %@ 段拼到 10 秒」，并补 zh.json。
- 代价：11 段 ≈ 11 × 约 90 秒 ≈ 16 分钟；多段成片无音轨（H3 每段音轨接不上，早前已如此）。

验证：`swift build` + 593 测试通过；已打包安装到 /Applications/ToshLLM.app。

## 三十二、H3 的 LoRA 到底加速在哪（4 步 LoRA 实测）

LoRA 不加速单步，它省的是步数。同一张 AMD 卡、864×480×22 帧：

| 配置 | 采样 | 整段（含文本编码 + VAE 解码） |
| --- | --- | --- |
| 4步 LoRA + 6 步 | 146.5 s | 196.9 s |
| 4步 LoRA + 4 步 | 103.4 s | 153.3 s |

单步成本恒定在约 24.5 s/步，LoRA 本体加载 + 应用只花 0.11 s，可忽略。所以 4 步相对 6 步省 23%，相对原生 20–30 步能省 80% 以上——但每步该等的时间一秒都少不了。今天 4 步 22 帧出图正常（晨光里的石阶、人物剪影），画质没塌。

顺带修一个真问题：H3 的 `defaultSteps` 是 12，等于每段要多跑 3 倍步数。现在按所选 LoRA 定步数：
- `VideoGenLimits.defaultSteps(for:vramGB:loraSpec:)`：H3 + `4step` → 4 步，H3 + `8step` → 8 步，否则沿用原值。
- `videoRecipeVersion` 2 → 3，老配置进视频页时自动改到新步数（用户之后手动改仍生效）。
- 测试补三条断言；593 测试全绿。

修正上一节的耗时：单段 22 帧 4 步约 153 秒（不是 90 秒），11 段拼 10 秒约 28 分钟。

## 三十三、H3 去掉 --offload-to-cpu：整体快 12%

实测同一提示词、864×480×22 帧、6 步、4步 LoRA：

| 参数 | 采样 | 整段 |
| --- | --- | --- |
| 带 `--offload-to-cpu` | 146.5 s | 196.9 s |
| 不带 | 133.0 s | 173.7 s |

画面一致（晨雾石阶、经幡）。29 GB 权重由引擎自己流式加载，不需要整块搬回 CPU；H3 的 `extraArgs` 现在只剩 `--rng cpu`。测试断言改成 `XCTAssertFalse(...--offload-to-cpu)`，593 全绿，已重装。

还剩的优化空间（按收益/成本排）：
1. 段间复用引擎进程：每段现在都要重新加载 7 s + 文本编码 13–15 s，11 段白扔 3–4 分钟。需要引擎支持一次调用跑多段，属上游能力。
2. 草稿分辨率：640×384 只要约 55% 时间，再走 2x 放大到 1280×768，可做“先低分辨率试构图”。
3. `--diffusion-fa` 在 AMD 上其实是负收益（39 帧：无 FA 280 s，有 FA 294 s），22 帧未单独测，能省约 5%。
4. VAE 解码占 20%（33–50 s），tile 尺寸/重叠还有一点空间，但容易出色块，风险高。
5. 39 帧噪点若是新 ggml 的 Metal 长序列 bug 已修，升级 vendor 就能把单段从 0.9 s 拉到 1.6 s——值得隔一阵子拿上游试一次。

## 三十四、草图档 640×384，以及 39 帧的三条死路

**草图档（已做）**：H3 尺寸列表新增 640×384 / 384×640（`VideoGenSize.isDraft`），选择器里带「草图」后缀，下面一行提示「约快 35%，先看构图」。实测 22 帧 4 步：86.8 s，对比 864×480 的 133.1 s，省 35%，画面构图一致、细节少（`~/toshllm/output/h3-draft-640x384.png`）。注意 +2x 放大要 22×5.6 ≈ 123 s，单条草稿再放大反而不划算，只适合连拍几条试构图。

**`--diffusion-fa` 在 22 帧上没区别**：91.17 s（无 FA）vs 91.42 s（有 FA），保留原样。

**39 帧又试两条路，都不通**：
- `--rng cuda` → 采样 42 s 后 `diffusion model compute failed`（Metal 上没有这条 RNG 实现）。
- 去掉 `--offload-to-cpu` 跑 39 帧 → 同样 42 s 失败（0.9 GB 级 latent 直接撑爆显存）。
所以 22 帧上限没变，长片还是靠分段；等上游 ggml 的 Metal 长序列修好再看。

构建、593 测试、打包安装均通过。

## 三十五、上游每周一更，我们的 39 个 local 提交怎么活下来

现状：本地在 `origin/main` 之上叠了 39 个 `local:` 提交，动到 35 个文件、约 5800 行。直接 `git pull` 会变成一次大合并，冲突和“能编译但行为变了”都可能出现。

新增 `scripts/sync-upstream.sh`：

- `./scripts/sync-upstream.sh --check`：只 fetch，用 `git merge-tree --write-tree` 在内存里预演，**不碰工作区**，直接告诉你哪几个文件会冲突。
- `./scripts/sync-upstream.sh`：fetch → 把 39 个提交导出成 `backups/local-<时间>/` 里的 patch 系列 → 打 `backup/pre-sync-<时间>` tag → `git rebase --autostash origin/main`；冲突自动 `rebase --abort` 回滚并打印备份路径；成功则 `swift build` + `./scripts/test.sh`，任一步失败给出 `git reset --hard backup/pre-sync-*`。

每周同步的顺序建议：

1. `--check` 看冲突面；没冲突再真跑。
2. 冲突优先看 `Sources/Video/*`（H3 那块我们改得最多）、`Assets/lang/zh.json`（生成文件，冲突就重新 `extract-strings.py` 再补中文）。
3. 构建过、593 测试过之后，**必须真跑一条 22 帧 H3**：上游若升了 vendor/stable-diffusion.cpp，`--offload-to-cpu`、帧上限、VAE tile 这些结论可能失效，要按第三十～三十四节重测。
4. 安装仍走 `TOSH_NO_BUMP=1 ./make-app.sh` + rsync。

今天 `--check` 的输出：本地领先 39 个提交、上游暂无新提交，预演路径本身已验证可用（`git merge-tree` 返回 0）。

## 三十六、把“以后同步要改一堆”这件事再压一层

- 打开 `rerere.enabled` + `rerere.autoupdate`（仓库本地配置，`sync-upstream.sh` 每次也会自己设一遍）。同一处冲突解决一次，以后自动套用；`zh.json`、`VideoGenTab.swift` 这类反复撞的文件收益最大。
- `.gitignore` 加 `backups/`：同步脚本导出的 patch 系列不再污染工作区。
- 冲突仍然只应手工解决一次的判断标准：`docs/local-changes.md` 只追加不改旧节，老结论按节号能直接对上代码。

没有做的事（刻意）：没有把 40 个提交压成一个。压缩能少几次冲突，但会丢掉每次实测的因果（第 22/39/56 帧对照、offload 前后、LoRA 步数），以后回看对不上账。rerere + 预演已经够把重复劳动压掉。

## 三十七、输入图统一按生成尺寸缩放；FL2VA 不再假装支持参考图

三件事，一次改完。

**输入图缩放（`Sources/Video/VideoInputImage.swift`）**：首帧、尾帧、参考图进引擎前统一按本次生成的 `W×H` 做「覆盖裁切」（保持比例、居中裁掉多余部分，不拉伸），写出 `input_init_<W>x<H>.png` 之类的副本再交给 `-i` / `--end-img` / `-r`。已经是目标尺寸的文件直接透传，不再重复编码——分段续接时上一段的末帧本来就是对的尺寸，每段都重编会白花时间。

为什么值得单做：手机照片 4000×3000 交给 H3，反正最后也是按生成尺寸重编，但加载器会先把整张全分辨率图读进来，16 GB 卡上这就是「能跑 / abort」的差别；参考图更狠，每张参考都会给每一步去噪加一段行（一张 2048×2048 约 4096 行），不缩就是悄悄把采样成本乘上去。

**FL2VA 的 `supportsReferences` 改成 false**：参考条件是 Ref2VA 那个 transformer 的 AdaLN 投影决定的，是另一份约 11 GB 的权重，我们没装。之前在 H3 上把这个开关打开，面板就出现了「参考图 / 参考音频」两栏，实际引擎会忽略或直接报错——等于承诺了一个做不到的能力。改成 false 后这两栏自动消失，`VideoGenerationRequest` 里的字段原样保留，将来加 Ref2VA 条目只要把这个 flag 翻回来。

**首帧入口合并**：原来「Imagen inicial (img2video)」按 `supportsI2V` 有两套文案，现在统一成「首帧（参考图）」——对 H3 来说「动画这张图」和「画面长这样」本来就是同一个输入。

顺带加了 `VideoGenLimits.needsWeightStreaming`：H3 超过 22 帧自动加 `--offload-to-cpu`。22 帧以内保持常驻（实测快 12%），超过就流式加载。**注意这条目前不会触发**，因为 16 GB 上的 `frameCeiling` 还是 22；它是留给上限放开那天用的，逻辑和测试先就位。

## 三十八、90 帧、56 帧实测：不是显存，也不是看门狗

按 公开文档那句「16 GB + 32 GB 内存 + partial loading 能出满 345 帧」去试，结论是否定的，但过程有价值。

**56 帧，`GGML_METAL_NCB=64`**：采样 179.76 s、解码 81.21 s、56/56 帧写出、`audio.wav` 正常——**这条以前在 NCB=32 下第 2 步就 Metal 超时，现在能跑完**。说明之前「56 帧＝看门狗」的判断只对了一半：拆分命令缓冲确实能救超时。

**但画面是噪点**：`/tmp/h3_56_ncb64/frame_055.png` 整张彩色马赛克，和 39 帧那批一模一样。

**90 帧（H3 原生最小帧数），NCB=64**：第 1 步 64.79 s 后 `command buffer 3 failed with status 5` / `kIOAccelCommandBufferCallbackErrorTimeout`，0 帧输出。

所以现在是三条独立事实：

- 22 帧：画面正确。
- 39 / 56 帧：能跑完（56 帧需要 NCB=64），但采样结果损坏——不是显存，不是超时，是这版引擎 H3 长序列本身的问题。
- 90 帧：连跑完都做不到，Metal 单次 dispatch 太长。

`frameCeiling` 维持 22，注释里补上 56/90 的新数据，避免以后又拿 NCB 当解药重试。

## 三十九、跨机器协作：Windows 改代码，Mac 只编译

- 一个私有仓库（private，匿名 API 返回 404、站内搜索 0 命中），本地 `local:` 提交与上游 `origin` 双远端并存。
- Windows 那台装了 `gh` 并登录，配了 `credential.helper`、`rerere`、`zdiff3`、常用别名；没有 Swift 工具链，定位是改代码/写文档/提交，编译和渲染都在 Mac。
- `ToshLLM-改动自查清单.md` 记录提交前必查项：`zh.json` 漏 key、改默认参数没同步测试、`vendor/` 与模型不许进 git、大小写改名风险。

本轮：`swift build` 通过、595 测试 0 失败（新增输入图缩放、参考开关、流式加载三条断言）、`TOSH_NO_BUMP=1 ./make-app.sh` 打包并 rsync 安装。

## 四十、视频页分区可折叠：折叠不等于藏信息

参照 同类产品的 References / Dimensions / Render 分区，把视频侧栏从「一列十几行」改成四段，收起后只剩一行标题加实时数值。

- `Sources/DesignSystem/FoldSection.swift`：通用折叠头（chevron + 图标 + 标题 + 右侧摘要），点击整行切换，0.16 s 过渡。摘要留在收起状态显示——**收起的是行，不是值**，这是和「隐藏配置」的分界线。
- 视频页分区与默认状态（`VideoFoldDefaults`）：模型、提示词常驻可见；「首帧与尾帧」收起（摘要 `未选择` / `首帧 · 1 张参考`）、「尺寸与时长」展开（`864×480 · 22 帧 · 0.9 s`）、「渲染」收起（`4 步 · 种子随机 · LoRA h3_fl2v_turbo_4step_sd`）、「输出」收起（路径缩成 `~/toshllm/output`）。
- 状态用 `@AppStorage` 持久化（`videoFold*`），键加进 `SettingsKeys`；默认值集中在 `VideoFoldDefaults`，测试直接钉住「上电只展开模型/提示词/尺寸」。
- 顺带把首帧、尾帧、参考图、输出目录从提示词卡里搬出来——它们和提示词本身没关系，混在一起才导致「提示词区越拉越长」。

没做的（按「慢慢来」留到下一轮）：生图页同样分区；每区一行说明文案；concept 搜索与模型组件三槽位装配。

`swift build` 通过、596 测试 0 失败（新增折叠默认值一条断言），打包安装后截图核对展开/收起两种状态。

## 四十一、生图页分区折叠（在 Windows 上写，待 Mac 编译验证）

沿用 `FoldSection` 和视频页同一套规则：模型与提示词常驻，其余三段可折。

- **参考图与图生图**（默认收起）：摘要 `未选择` / `1 张参考 · 图生图`。
- **尺寸**（默认展开）：摘要 `1024×1024 · 1:1`，展开后是比例、自定义比例、基准尺寸，附 `W × H px` 脚注。
- **渲染**（默认收起）：摘要 `8 步 · 种子随机 · PNG · + fast mode`，展开后是 GPU、编码器/VAE 落卡、步数、种子、格式、快速模式、offload。

`settingsGrid` 拆成 `shapeGrid` + `renderGrid`，默认值集中在 `ImagenFoldDefaults`（和 `VideoFoldDefaults` 同构）。新增键 `SettingsKeys.imagenFoldRefs`，复用已有的 `imagenFoldShape` / `imagenFoldRender`。

**状态**：改动写在另一台机器（Windows 上的浅克隆），只做了一次大括号配平检查与 JSON 合法性检查，**没有编译**——这台机器没有 Swift 工具链。推到分支 `local/image-folds`，等 Mac 在线后 `swift build` + `./scripts/test.sh` 通过再合进 main。

## 四十二、H3 加 544p 档位 + 首尾帧显示「实际会缩成多少」

两件都不碰其他人正在改的提示词扩写文件，都是视频页自己的事。

**544p 档位**：H3 尺寸表原先在 864×480（480p）和 1024×576（576p）之间留了空，公开文档里的中间档是 960×544（0.52 MP）。补成 `960×544` / `544×960`，不带 `minimumVRAMGB`（0.52 MP 在 16 GB 上比 1024×576 更轻），仍在 0.6 MP 天花板内。默认尺寸不受影响：`h3ModestMegapixels = 450_000`，960×544 = 522k 超了，所以 16 GB 开屏还是 864×480。

**缩放提示**：输入图在进引擎前会被裁到生成尺寸（见第三十七节），但面板上看不出来，4000×3000 的手机照片和 864×480 只有点击「生成」之后才知道差别。新增 `VideoInputImage.pixelSize(_:)` 读像素尺寸，首帧/尾帧行下方在**不一致时**补一行 `输入 4000×3000 → 生成 864×480`（`crop` 图标、caption2、secondary）；一致时不显示，避免每帧都多一行噪音——续帧回填就属于一致这种。

测试 `testH3OffersTheDocumented544pTier` 钉住两个方向的档位都存在、不带 VRAM 门槛、且 ≤ 1024×576。`zh.json` 补 `Input %@ → run %@ → 输入 %@ → 生成 %@`。

**状态**：同样只在 Windows 上写，**未编译**（无 Swift 工具链）。已做括号配平与 JSON 合法性检查，推 `local/image-folds`。

**Mac 编译验证（2026-12-03 晚）**：`swift build` 只报一处错——`NSBitmapImageRep(contentsOf:)` 这个初始化器不存在，`VideoInputImage.pixelSize` 改用 `CGImageSourceCopyPropertiesAtIndex` 读头部（顺带不整图解码）。改后编译通过，597 测试 0 失败（含新增 `testH3OffersTheDocumented544pTier`）。打包安装后截图核对：生图页三段折叠（参考图与图生图 / 尺寸 `1024×576 · 16:9` / 渲染 `8 步 · 种子随机 · PNG`）、视频页四段（首帧与尾帧 / 尺寸与时长 `864×480 · 22 帧 · 0.9 s` / 渲染 `4 步 · 种子随机 · LoRA h3_fl2v_turbo_4step_sd` / 输出 `~/toshllm/output`）均正常；分辨率菜单里 `960×544` 与 `544×960` 就位且不带 20 GB 门槛；首帧选中 1024×576 的图时，行下方出现 `输入 1024×576 → 生成 864×480`。

## 四十三、提示词扩写可选小模型 + 生成前自动卸载聊天服务器

这正是「生图和视频都要本地小模型扩写（可选模型 + 系统提示词模板，生成前自动卸载）」的另一半：之前扩写只能用聊天里已经加载的模型，现在可以指定一个小的来写。

- `Sources/App/PromptExpander.swift`：`followChat = ""`（跟聊天走，零额外开销）+ `options(_:)` 按体积从小到大排序；`ServerController.releaseGPUForGeneration()` 在 `running/starting` 时 `stop()`，空转和重复调用都安全。
- `LocalLLM.complete` 多一个 `model: String?`：显式指定的名字优先，其次才回落到聊天的 router alias，都没有就让服务器用它自己加载的那个。
- `ImagePromptExpander.expand` / `VideoPromptExpander.expand|script` 透传 `model`。
- 两个页面的提示词行加一个 `cpu` 图标的菜单：`跟随聊天` / 已安装模型按体积升序（带 GB 数），存在 `promptExpanderModel`。
- 卸载点：生图「生成」与队列启动、视频「生成视频」与队列启动，都先 `releaseGPUForGeneration()` 再进 GPU —— 16 GB 卡装不下聊天模型加扩散图，聊天服务器下次聊天时自己起来。
- 测试 `PromptExpanderTests`（3 条）：空值即跟聊天、升序、空库。

**验证**：`swift build` 通过，`./scripts/test.sh` **600 tests / 19 skipped / 0 failures**，打包安装后截图见生图页与视频页提示词行的「跟随聊天」菜单。分支 `local/prompt-expander`（基于 `local/image-folds`），已合入 `main`。

## 四十四、扩写模型改到弹层里选，提示词标题行不再被长名字撑爆

上一节把「选模型」做成了提示词标题行里的一个下拉菜单，label 直接写模型全名。名字一长（`GLM-4-9B-0414-Q4_K_M.gguf`、`Qwen3-Coder-30B-A3B-Instruct-Q4_K_M.gguf` 都是常态）就出事：`Menu` 会为 label 要足固有宽度，加上 `.fixedSize()` 不许压缩，标题行 `HStack` 被撑宽——「提示词」三个字被挤成一列一个字，「展开」「剧本」按钮被挤出可视区，用户看到的现象就是「选完模型 UI 全乱，扩写不见了」。生图页同一份实现，同一个毛病。

**改法**（照 同类产品的 Expand Prompt 弹层）：标题行只留图标，模型选择与两个动作都搬进 popover。

- 新组件 `Sources/DesignSystem/PromptExpanderControl.swift`：一个 `wand.and.stars` 图标按钮，点开是 300 pt 宽的弹层，里面依次是标题「扩写提示词」、模型 `Picker`（`跟随聊天` / 已安装模型升序，带 GB）、一行说明（小模型只负责写句子，生成前聊天服务器会让出显卡）、主按钮「扩写」、视频页多一个「按分镜写剧本」。
- 图标**常驻**（不再只在提示词非空时出现），提示词为空时弹层里的「扩写」「按分镜写剧本」置灰 —— 否则用户清空输入后又会觉得入口消失了。
- 标题加了 `.fixedSize(horizontal: true, vertical: false)`，`Spacer(minLength: 8)`；行里从此没有任何可长可短的文本，宽度不再跟模型名挂钩。
- 生图页原来的 `if !prompt.isEmpty { HStack { … } }` 去掉条件，标题行一直存在（`展开`/`撤销` 仍在行内，`撤销` 只在有可回退内容时出现）。
- `zh.json` 补 `Expand prompt` / `Writing…` / `Write a shot script` / 弹层说明 / help 文案。

**验证**：`swift build` 通过，`./scripts/test.sh` **600 tests / 19 skipped / 0 failures**，打包安装重启。GUI 验收在这台机器上受限：豆包自己的窗口常驻最前，`screencapture` 抓到的多是它，`tell … to activate` 也不总能把 ToshLLM 抬上来；已通过截图确认提示词行只剩下一个小图标、不再是长名字文本（旧实现必然是「跟随聊天」或模型全名的文本）。

## 四十五、扩写请求带上路由别名，而不是文件名

用户点「扩写」报错。查原因是请求被路由器 400：选中的模型被当成了文件名（`gpt-oss-20b-MXFP4.gguf`、`Qwen3-Coder-30B-A3B-Instruct-Q4_K_M.gguf`）发给 `/v1/chat/completions` 的 `model` 字段，而路由器的 preset section 只用**小写短横线 slug**（`ServerSettings.routerAlias`：去扩展名、转小写、非字母数字换 `-`、合并连续 `-`），`/v1/models` 里列的就是 `gpt-oss-20b-mxfp4` 这类名字，两边对不上就是 400。

- `PromptExpander.routerAlias(for:in:)`：把选择值（路径或旧版存的文件名）解析成模型后，交给 `ServerSettings.routerAlias` 取别名；空值返回 `nil`，仍然走聊天自己的 router alias。
- 弹层里的 `Picker` 改为用**模型路径**做 tag（`m.url.path`），显示仍是文件名；旧值（裸文件名）用 `resolvedSelection` 映射回路径，不会出现「选过模型却显示空白」。
- 两个页面的 `expanderChoice` 都改成走这个函数，`LocalLLM.complete` 收到的就是 `qwen3-14b-q4-k-m` 这种 id。
- 测试补 `testSelectionBecomesTheRouterAlias`：路径与裸文件名都得到 `qwen3-14b-q4-k-m`，空值得到 `nil`。

**验证**：`swift build` 通过，`./scripts/test.sh` **601 tests / 19 skipped / 0 failures**；`curl /v1/models` 得到的 id 列表与本机 `routerAlias` 推导结果逐条一致（`gemma-4-12b-it-q4-k-m` … `qwen3-coder-30b-a3b-instruct-q4-k-m`）。

## 四十六、点「扩写」自己把引擎拉起来，不用回聊天页手动启动

生成前 `releaseGPUForGeneration()` 会把聊天服务器停掉腾显卡，之后想再扩写一句，就得切回聊天页按「启动服务器」——扩写本身就是一次引擎调用，没理由让用户绕这一圈。

- `ServerController.ensureRunningForPromptWork(timeout:)`：`running` 直接返回；`stopped`/`failed` 时 `start(.fromDefaults())`，然后 200 ms 轮询到 `running`（默认 300 s 超时，失败返回 false）。重复调用安全。
- 视频页「扩写」「按分镜写剧本」、生图页「扩写」：请求前先 `await ensureRunningForPromptWork()`，弹层里显示「正在载入模型…」（`PromptExpanderControl.busyText`），拿不到引擎就给出「本地服务器没启动起来…」而不是抛 400/连接错误。
- 聊天页：输入框不再要求 `state == .running` 才可发送（只在 `starting` 时禁用，避免连按两次），发送时若引擎没起就先拉起再发；发送按钮旁显示小转圈，失败写 `chat.lastError`。
- `PromptExpanderControl` 新增 `busyText`；`zh.json` 补 5 条（载入中 / 三种失败提示）。

**验证**：`swift build` 通过，`./scripts/test.sh` **601 tests / 19 skipped / 0 failures**，打包安装重启。

## 四十七、多段成片不再静音：音轨按接缝接续

H3 会生成带音轨的片子，可是只要段数大于 1，`finish` 里就有一句 `audioURL = nil`——注释写的是「每段各有一份音轨，拼起来就不对齐了」，于是超过 22 帧的长片一律没声音。其实对齐的信息本来就齐：画面在接缝处是交叉溶解 `k` 帧，音轨只要也在同样的 `k` 帧上做交叉淡化，时间轴就是同一条。

- 新 `Sources/Video/VideoAudio.swift`：`stitch(segments:seams:fps:to:)` 把每段 `audio.wav` 读成 float 通道，逐段以 `k/fps` 秒的时长做等比例交叉淡化后追加，最后按 16-bit PCM 写回 `.wav`；格式或声道不一致时返回 nil，宁可静音也不出错片。
- `VideoGenerator.seamOverlap(previous:next:fade:)` 把原来 `fuse` 内部的 `k` 计算提出来，画面与音轨共用同一个数——两边各算一次迟早会对不上。
- `finish`：每段结束时收下自己的 `audio.wav` 与接缝帧数；最后一段之后把音轨合到 run 根目录的 `audio.wav`，`audioURL` 指向它。单段跑的路径没变（仍直接读引擎写的那份）。
- 顺带修掉一个潜在错位：多段时 `runDir` 是**最后一段**的目录，末尾那句「读 runDir/audio.wav」会把最后一段的音轨当成整条音轨。改成只在 `plannedSegments == 1` 时读。
- 视频页那条提示从「各段音频被丢弃，拼接后没有声音」改成「各段音轨会在接缝处交叉淡化后接成一条」；`zh.json` 换掉旧 key。

**进度也顺了一次**：多段跑起来每段都从 0% 重新开始，看着像卡死。`segmentNumber` / `segmentTotal` 现在对外发布，状态行显示「第 2/4 段 · 采样 12/22」，进度条与百分比改用 `overallProgress`（`(segmentNumber-1 + progress)/segmentTotal`），整条片子一条直线往上走。

**验证**：`swift build` 通过，`./scripts/test.sh` **603 tests / 19 skipped / 0 failures**。新增两条断言：`testAudioSeamUsesTheSameOverlapAsThePicture` 钉住画面与音轨用同一个 `k`、以及 4 帧 @24 fps 折 5333 采样；`testJoiningTwoSoundtracksCrossFadesInsteadOfClicking` 真的写两份 wav 再合，验证接缝处不是硬切（合成后 100 号采样 < 0.2）。多段实拍还需在真机上跑一次 2×22 帧确认听感。

## 四十八、断点续渲：分段没跑完可以接着跑

一段 22 帧在 6800 上要三分钟左右，12 段就是半个多小时。以前只要中途崩一次、或者手动取消，前面已经采样完的分段就全白跑了——它们的帧明明已经躺在 `seg_01…` 里。

- 新 `VideoResumeState`（落在 `toshllm_*/resume.json`）：模型、提示词、正负向、尺寸、帧数、步数、种子、fps、GPU、首尾帧、参考图/参考音频、输出目录、总段数、已完成段数、更新时间。`hasWorkLeft` 只在「有多段、有段做完、但没做完」时为真，单段跑永远不提示续渲。
- `VideoGenerator`：
  - `generate` 开跑时（多段）立刻写一份 `completed: 0` 的检查点，哪怕第一段就崩，参数也留着。
  - `finish` 里每段成功、在启下一段**之前**写 `completed: segmentIndex + 1`——先记账再干活，崩在下一段只丢一段。
  - `fail` 里多段且已过第一段时把 `resumable`（run 根目录）连同已完成/总段数发布出去；取消也算，取消同样留着已完成的段。
  - `resume(from:models:)`：按 `resume.json` 还原全部参数，`rebuildStitch` 把已完成段落重放一遍接缝融合（每缝只 4 帧，很便宜），再以融合序列的最后一帧作首帧接着采样剩下的段；到末段才带尾帧。整条跑完后删掉 `resume.json`，不再提示。
  - `VideoResumeState.findResumable(in:)` 扫输出目录，挑最新的一份带活的检查点——app 崩了、机器重启了也能找回来。
- 视频页：失败卡片上方一行「这次渲染只完成了一部分（已完成 2/4 段）」+「从第 3 段继续（共 4 段）」按钮，右侧叉可以不理它；`onAppear` 会扫一遍默认输出目录和自定义目录，上次没跑完的会直接浮出来。

**验证**：`swift build` 通过，`./scripts/test.sh` **606 tests / 19 skipped / 0 failures**。新增三条：检查点落盘/读回与 `hasWorkLeft` 边界（0 段、满段、单段都不提示）、`findResumable` 挑最新未完成的那份（最新跑完后自动退到次新）、`pngs` 按帧号排序而不是字符串顺序。真机续渲还需跑一次「4 段跑两段后取消 → 继续」确认接缝与音轨。

## 四十九、扩写按模型给模板；视频页标出 H3 检测到的任务类型

`VideoPromptExpander` 以前不管选的是哪个视频模型，写提示词都套 H3 的 Ref2VA 规范。H3 是唯一强制结构的模型族；Wan / LTX / Hunyuan 只要一段描述，被塞进 `subject_definitions` / `integrated_multimodal_description` 只会污染提示词框。

- `Context` 新增 `model` 与 `isH3`（`isH3` 只认名字里带 `h3` / `minimax` 的），视频页构造时传 `model.name`。
- 新增 `genericSystemPrompt(_:)`：一段 100–160 字中文叙述，顺序是 主体 → 动作与运镜 → 环境与道具 → 光线与时间 → 景别视角 → 风格质感；带上这一段的真实时长；带音轨的模型才要一句声音，不带的明确说「不出声音」。
- `systemPrompt(_:)` 二选一分发；`script()` 也按同一判断取规则；「按分镜写剧本」按钮只在 H3 出现（剧本表本身是 H3 的形状）。
- `clean(_:h3:)`：H3 仍从第一个结构键开始截，普通模板只去围栏、`提示词：` 之类的标签和包裹引号，正文整段保留。
- 图片侧本来就是按模型族分（Qwen-Image 2.1 / Krea 2 / SD·Z-Image·Flux），这次没动。

**视频页任务类型徽章**：提示词标题旁显示 `FL2VA · 已检测`（`h3Context.variant` 大写 + 「已检测」），悬停说明判定规则：首帧＋尾帧 FL2VA、只有首帧 I2VA、只有尾帧 L2VA、有参考图 Ref2VA、都没有 T2VA。只对 H3 显示。

**验证**：`swift build` 通过，`./scripts/test.sh` **609 tests / 19 skipped / 0 failures**。新增三条：H3 保留结构而 Wan/LTX/Hunyuan 拿到纯段落模板、只有 minimax 算 H3、普通段落不被 H3 的键截断。

## 五十、两段真机拼接验收（带音轨）

拼接与音轨接续之前只有单测（写假 wav 证明不是硬切），没有真的跑过两段。这次补了一条**手动验收测试** `Tests/ToshLLMTests/VideoStitchAcceptanceTests.swift`，默认 `XCTSkip`，要显式打开：

```
TOSH_REAL_H3=1 TOSH_SD_CLI=/Applications/ToshLLM.app/Contents/Resources/bin-image/sd-cli \
  swift test --filter VideoStitchAcceptanceTests
```

- 用 640×384、22 帧、4 步、11 步/秒级的小档，`segments = 2`，真采样两段。
- 断言：总帧数 > 22、只有 1 个接缝、两段各有一份 `audio.wav`、合成音轨存在且时长覆盖画面（> 0.9×帧数/24）、跑完后 `resume.json` 已删。
- 顺带给 `ImageGenerator.binary` 加了 `TOSH_SD_CLI` 环境变量覆盖：测试和脚本不在 app bundle 里跑，原来只能猜一个 `~/dev/...` 的路径。
- ModelStore 的文件索引是异步建的（`imagen/h3/` 里的嵌套文件只有索引建好才找得到），测试里先等 `installed` 为真再开跑，否则引擎会拿到扁平路径直接 `No such file`。

**结果**：`passed (194.239 seconds)` —— 两段真机渲染 + 拼接 + 音轨接续全部通过；`0 failures`。全量 `./scripts/test.sh` 仍是 **609 tests / 19 skipped / 0 failures**（验收测试因未设环境变量被跳过）。

## 五十一、`<Picture N>` 自动对应：编号 + 本地视觉认图

以前只在参考图旁边标个「参考图 2」，提示词里要写 `<Picture 2>` 全靠人自己对；扩写模型也不知道哪张图里是谁，于是写出「把参考图里的人放进雨夜」这种没法落地的话。现在编号和内容都由程序给：

- 新 `Sources/Video/ReferenceRoster.swift`：
  - `ReferenceRoster.slots(variant:initImage:endImage:refImages:)` 按**引擎的编号规则**生成槽位：FL2VA 首帧 `<Picture 1>`、尾帧 `<Picture 2>`；I2VA 首帧 = 1；L2VA 尾帧 = 1；Ref2VA 参考图按拾取顺序 1…n；T2VA 没有。
  - `ReferenceSlot.rosterLine` 形如 `<Picture 2> = 参考图 2（画面：一位穿红风衣的女性）`。
  - `ReferenceCaptioner`：把图片缩到 768 长边、转 JPEG data URL，走 `/v1/chat/completions` 让本地视觉模型说一句「最主要的主体」（≤20 字）；结果按「路径 + 修改时间」缓存在 UserDefaults，同一张图只认一次；`visionModel(in:)` 自动挑最小带 `vl` 的模型（本机是 Qwen3-VL-2B）。
- `LocalLLM.complete` 新增 `images:`，用户轮变成 OpenAI 的多模态内容数组（`text` + `image_url`），文本模型不受影响。
- `H3Prompt.skeleton` / `H3Script.render` 新增 `referenceNotes`：有识别结果就写 `<Subject 1> 是 <Picture 1> 里的主体：一位穿红风衣的女性。写清发型、服装、颜色、材质与不能变的辨识特征。`，没有就仍是原来的通用句子。
- `VideoPromptExpander.Context` 新增 `roster` / `referenceNotes`：系统提示词末尾附「本次实际附上的画面（写提示词时必须按这个编号指代，不要把 <Picture 1> 的事写到 <Picture 2> 上）」，H3 与通用模板都带。
- 视频页：首帧、尾帧、每张参考图前显示 `<Picture N>` 徽章；下面一行是识别结果（可点箭头重新识别），没有结果时是「识别画面」按钮；引擎已经在跑时，新加/换的图会自动认一次，不会为了认图去启动服务器。首次加载视觉模型要多等几十秒，识别时行内显示「正在识别画面…」。

**实测**（本机 Qwen3-VL-2B）：拿 `~/toshllm/input/toshllm_2026-12-03_21.44.52_6e3c.png` 走同一条请求，返回 `一位穿着运动装的女性在绿茵场上跑步。`，`ReferenceCaptioner.clean` 之后是 `一位穿着运动装的女性在绿茵场上跑步`（去掉句号、限长）。

**Hybrid（FL2VA + Ref2VA）这边查了引擎，做不了**：`vendor/stable-diffusion.cpp/src/pipeline/video.cpp` 里 H3 分支明确写着
`if (has_references && (!start_image.empty() || !end_image.empty())) { LOG_ERROR("MiniMax-H3 keyframes and Ref2VA references cannot be used together"); return std::nullopt; }`
——参考图与首/尾帧在同一次调用里就被拒。要么改 vendor（两套条件编码不同：Ref2VA 是视觉 token 序列，keyframe 是带噪声的首/尾帧 latent），要么等上游；本机也没装 11 GB 的 Ref2VA checkpoint。界面上把互斥的原因说清楚了（参考图存在时首尾帧区变灰并给一行说明），不做假开关。

**验证**：`swift build` 通过，`./scripts/test.sh` **615 tests / 20 skipped / 0 failures**。新增 5 条：各模式编号、roster 行与标题、骨架按识别结果命名主体、扩写提示词带上名单（H3 与通用）、识别结果清洗（去标签/引号/截第一句）。

## 五十二、修崩溃：点「视频」就闪退（属性互相引用导致无限递归）

第五十一节把 `roster` 塞进了 `h3Context`，而 `referenceSlots` 又读 `h3Context.variant`：

```
h3Context → referenceSlots → h3Context → …
```

SwiftUI 在 `body` 里求值时把这个环跑到了栈底，崩溃报告是 `EXC_BAD_ACCESS / Stack Guard`，栈里同一对 getter 重复了 8897 层（`VideoGenTab.swift:959` 与 `:977`）。所以一进视频页就闪退，和引擎、权重都没关系。

- 新 `referenceVariant`：只由 `initImage` / `endImage` / `refImages` / `refAudio` 算出的叶子值，`h3Context` 与 `referenceSlots` / `referenceNotes` 都读它，环断开。
- 顺带：素材库按钮（`tray.full`）的可达性标签被系统念成「收件箱已满」，改成 `.accessibilityLabel("从 input/ 选文件")`。

**验证**：`swift build` 通过，`615 tests / 0 failures`；装到 `/Applications` 后打开 app、切到视频页，窗口树里能看到 `<Picture 1>` 徽章与识别结果「一位穿着运动装的女性在绿茵场上跑步」，进程存活，不再闪退。

## 五十三、Ref2VA 第二套模型 + 识别结果一键写入提示词

**Ref2VA**：H3 的参考图支路一直是空的——之前只有 `minimax_h3_fl2va_pruned` 这一份 11.4 GB 权重，`supportsReferences` 被写成 false，面板连参考图行都不显示。现在补上 `MiniMax-H3 Ref2VA` 卡：

- 权重 `minimax_h3_ref2va_pruned-Q4_K_M.gguf`（11.42 GB，和 FL2VA 同尺寸的 pruned Q4），VAE / 音频 VAE / Qwen3-VL 文本编码器与 FL2VA 复用同一批文件，目录仍是 `~/toshllm/models/imagen/h3/`。
- `supportsReferences: true`、`supportsI2V/EndFrame: false`：引擎（`vendor/stable-diffusion.cpp/src/pipeline/video.cpp`）明确拒绝参考图与 `--init-img/--end-img` 同用，所以这张卡不显示首/尾帧行，模型切换时也会把残留的首尾帧清掉。
- 尺寸表直接复用 FL2VA 的 `sizes`，避免两张 H3 卡以后漂移。
- 分段：续段靠上一段末帧当首帧，Ref2VA 没有首帧入口，所以生成时强制 `segments = 1`（`generate` 和面板请求两处都夹住），面板不显示时长行。
- 面板在选了 Ref2VA 但还没加参考图时给一行提示「先加一张脸、一个场景或一件道具」。

**识别结果点一下就进提示词**：每张图下面那行「一位穿红色风衣的女性」以前只能看，现在点它（或右边的 `text.append` 小按钮）会把 `<Picture 1>：一位穿红色风衣的女性` 追加到提示词末尾：

- 提示词为空时整句就是提示词；结尾是句号/逗号/换行时用空格接，否则补一个中文逗号。
- 同一句已经在提示词里就不再重复追加（点两次不会出现两份）。
- 逻辑抽到 `Sources/Video/PromptInsert.swift`，`PromptInsert.caption(_:picture:into:)`，便于测试。

**顺带修的两个 bug**：

- 「Plantilla H3」按钮原来挂在 `model.supportsReferences` 上，而 FL2VA 恰好是 false，所以首帧/首尾帧模式下根本没这个按钮；改成按 `VideoPromptExpander.isH3(model.name)` 判断。
- 参考图行里 `caption` 的悬停说明原来只解释「提示词会读到什么」，改成说明可以点击插入。

**验证**：`swift build` 通过，`617 tests / 20 skipped / 0 failures`（新增 `testCaptionClicksAppendOnce`、`testRef2VACardOffersReferencesOnly`）。

## 五十四、Ref2VA 断点续渲（续段）+ 扩写看参考图（参考同类产品）

上一版把 Ref2VA 的段数钉死为 1，理由是「它没有首帧入口，续段没落点」。其实落点可以绕出来：**没有 `--init-img` 并不代表不能把上一段的画面递给模型**。

**续段做法**

- `generate` 里的 `plannedSegments` 恢复成 `max(1, segments)`，Ref2VA 也能多段。
- 段 2 起，`spawnSegment` 自动把上一段目录（`seg_%02d`）最后一张 PNG 追加成一张 `-r` 参考图；这张图本来就是生成尺寸，直接传，不走 `VideoInputImage.prepared` 的裁剪。
- 编号排在所有用户参考图之后（`Ref2VAContinuity.picture(userReferences:)` = n+1），用户提示词里的 `<Picture 1..n>` 含义不变。
- 提示词前面自动加一句（`Ref2VAContinuity.note`）：`<Picture N>：上一段的最后一帧，也是本段的第一帧。请从这张画面接着往下演，人物、场景、光线和镜头方向都保持一致，不要重新开始。`
- 断点续渲沿用同一路径：`resume` 后 `segmentIndex = saved.completed`，自然从已完成的上一段目录取末帧。
- 面板：时长行对 `supportsReferences` 也显示，段数 >1 时给出说明「第 2 段起会自动把上一段的最后一帧当作 <Picture N> 参考图」。

**真机验证**：`VideoStitchAcceptanceTests.testRef2VaCarriesOnAcrossSegments`（`TOSH_REAL_H3=1` 才跑），640×384 × 5 帧 × 2 段，174 s 通过：总帧数 > 5、1 个接缝、两段各一份 `audio.wav`、合成音轨存在。手动对照：段 2 的第 1 帧与段 1 的第 5 帧几乎重合（人物位置、场景、光线一致，只有手部姿态微差），段 2 继续向前演。

**扩写看参考图（参考同类产品的 FLUX.3 prompt upsampler）**

同类产品的扩写器会把参考图一起给模型看。我们原来只把识别出来的一句话当文本喂进去，现在把图本身也发：

- `VideoPromptExpander.Context.pictures`（按 `<Picture N>` 顺序）→ `expand` / `script` 调 `LocalLLM.complete(images:)`，最多 2 张、长边 768。
- `ImagePromptExpander.Context.pictures`：init 图 + 参考图。
- 两个系统提示词各加一句「这些画面已经作为图片一起发给你了，按图上的细节写，不要加图上没有的东西」。
- 视频页传的是 `referenceSlots.map(\.path)`，和徽章、识别结果同一个顺序，不会错位。

调研结论另见 `调研笔记`（含 H3 hybrid 为什么做不了、哪些特性判断为不需要）。

**验证**：`swift build` 通过，`620 tests / 21 skipped / 0 failures`（新增 `testRef2VAContinuationIsNumberedAfterUserReferences`、`testExpanderIsToldWhenPicturesComeAlong`、真机 `testRef2VaCarriesOnAcrossSegments`）。

## 五十五、参考图上限放到 9、参考图卡片化、折叠区收版（对着 同类产品 改的）

**参考图上限**：同类产品的 H3 Ref2VA 面板写「up to 9 images」，我们之前保守写死 6。现在抽成 `VideoGenCatalog.maxReferences = 9`，UI 的禁用判断、`pickRefImage` 的 `prefix`、计数全部读这个常量。超过 6 张会提示「每一步的显存会上涨，16 GB 卡上建议把分辨率降一档」——9 是模型上限，不是这张卡的上限。

**多张参考图已真机跑通**：640×384 × 5 帧 × 4 步、三张 `-r`（人物图 + 两张场景图），122.69 s 完成，帧数正常。单张同参数 78 s，说明每张参考图确实按行数线性加采样开销，和 6 张的告警一致。

**参考图改成卡片（学 同类产品的 References 区块）**

- 每张参考一行卡片：46 pt 缩略图（`ReferenceThumbnail`，CGImageSource 在后台解到 160 px，不重读原图）+ `<Picture N>` 徽章 + 文件名 + 磁盘像素尺寸（`ReferenceProbe` 只读头部，不解码）+ 识别结果行。
- 右侧竖排上/下箭头：顺序就是 `<Picture N>` 的编号，箭头真的在改提示词的语义；首尾各一个箭头置灰。删除是 ✕。
- 点文件名可以换图（沿用 `pickRefImage(replacing:)`）。
- **渐进式出现**：不再有「一次摆 9 个空槽」的观感。列表为空时只有一个虚线框「选择图片…」；加过之后虚线框缩成一行 `+ 选择图片… | 从 input 选 | 3/9`；到 9 张时整块消失。
- 底部一行灰字说明：最多几张、`<Picture 1>` 的编号规则、超过 6 张的显存提醒。

**折叠区收版（`FoldSection`）**

- 新增 `showsDivider`：header 上方一条 hairline，视频页四段全开。侧栏因此读起来是「一块一块」的，而不是浮在空白里的几行标题。
- 标题从 `.headline` 降到 12.5 pt semibold，图标 11 pt 灰，chevron 从 12→9 pt 且更淡，summary 11 pt，header 上下 padding 11→9。整体更接近 同类产品的 References 行。

**验证**：`swift build` 通过，`620 tests / 21 skipped / 0 failures`；打包装机。三张参考图的真机图为 `/tmp/ref3b/frame_003.png`。（当时机器锁屏，界面截图只在解锁后复核。）

## 五十六、生图页对齐视频页

参考图卡片化只做在视频页，生图页还是纯文字行，两个页面对照时观感不一致。这次补齐：

- 生图页三段（参考图与图生图 / 尺寸 / 渲染）也传 `showsDivider: true`。
- 生图页参考图行加 30 pt 缩略图（`ReferenceThumbnail`）与磁盘像素尺寸（`ReferenceProbe`），和视频页同一套组件。

**验证**：`swift build` 通过，`620 tests / 21 skipped / 0 failures`。

## 五十七、Ref2VA 参考视频（`--ref-video`）

引擎一直支持参考视频，我们只做了图片。这块补齐之后，Ref2VA 的三类参考（图 / 视频 / 音频）都通了。

**引擎侧的事实**（读 `vendor/stable-diffusion.cpp` 得来，不是猜的）

- `--ref-video <dir>` 收的是**目录里的 PNG 序列**，不是容器；配 `--ref-video-audio <wav>` 按顺序成对。
- `video.cpp` 会把序列按 24 fps 归一（`frame_count * 24 / fps`）、**钳到本次生成的帧数**（`min(..., request->frames)`）、再往下取到 17n+5 网格、最短 5 帧。
- 编码尺寸：按宽高比把长边摆到 768，上限 768×1344；源比目标还小就按源尺寸。
- 结论：**生成帧数小于 22 时，参考视频会被压到那几帧**，所以 UI 里写明「本片段最好不少于 22 帧」。

**做法**

- 新文件 `Sources/Video/ReferenceVideo.swift`：
  - `prepare(_:)` 用 `AVAssetImageGenerator` 全片均匀抽 **22 帧**（17×1+5），长边压到 768，写 `frame_%03d.png`。
  - 帧放在 `~/Library/Caches/ToshLLM/refvideo/<hash>`，hash = 路径 + 修改时间 + 帧数；同一段视频二次选、或断点续渲重放，都直接命中缓存。
  - `poster(in:)` 取第一帧给卡片做缩略图——缩略图显示的就是引擎真正看到的那一帧。
- `VideoGen.swift`：`generate` / `VideoGenerationRequest` 新增 `refVideoPaths`；`spawnSegment` 里在 `-r` 之后追加 `--ref-video`（顺序也因此是 `<Video 1..n>`，永远排在图片编号之后）；`VideoRunRecord.refVideos` 与 `VideoResumeState.refVideos`（都是可选，旧文件照样解码）。
- 视频页参考区新增「参考视频」卡片，最多 3 段（`ReferenceVideo.maxVideos`）：缩略图 + `<Video N>` 徽章 + 文件名 + 帧数说明。选完立刻在后台抽帧，抽帧中显示进度圈，失败就自动移除。
- `usesReferences`（首尾帧互斥判定）、`keyframesSummary`、Ref2VA 空状态提示都算上了视频。

**踩到的坑**：`AVAsset.duration` 在当前 SDK 上对未加载的 asset 返回无效时间，抽帧直接报「无法读取」。改成 `await asset.load(.duration)`，用一个 detached task + 信号量桥回同步（不进主 actor，不会死锁）。

**真机验证**：640×384、5 帧、4 步，1 张参考图 + 1 段参考视频（22 帧、768×426，来自 `h3-check` 那段成片），151.89 s 完成，5/5 帧输出、画面正常（绿茵场上跑步的女性，构图跟着参考视频）。产物 `/tmp/refvid/frame_002.png`。

**测试**：新增 3 条——17n+5 网格约束、写一个 1 秒 H.264 假片再抽帧（校验帧数、命名、`poster`、缓存命中）、以及一个 `TOSH_CUT_CLIP=<路径>` 才跑的手动验收。全量 `623 tests / 22 skipped / 0 failures`。

## 五十八、参考区对齐 同类产品的参考图布局（一个「添加参考」框 + 裁切/完整画面）

**对着看的**：同类产品 的视频页 References 面板。四个可抄的点：

1. 折叠行本身只报「有 1 个参考」，展开才出卡片——我们的 `FoldSection` 早就是这样，summary 走 `referenceSlots.count`。
2. 卡片不是空的九宫格，加一张出一张。
3. 卡片带一个「怎么塞进镜头」的下拉（同类产品写作 `Match generation size`）。
4. 底下**只有一块虚线框**，分两行：第一行 `Choose from Gallery` 从库里挑，第二行 `Upload image` ｜ `Upload video or audio`。

**改法**

- 三块虚线框（图片 / 视频 / 音频）合并成一块 `referencePicker`：上面是 `Menu`「从图库选择…」（内部按 图片 / 视频 / 音频 分 Section，列出 `~/toshllm/input` 里最近 12 个同类文件；该 slot 满了就不列那一组；末尾一项「打开 input 文件夹」），下面一条 `Divider` 再并排两个上传按钮。「上传视频或音频」共用一个 `NSOpenPanel`，按扩展名分流到视频槽还是音频槽——不会再出现两个按钮里有一个对当前文件没用的情况。
- 每个槽都满时整块虚线框消失（`referenceHasRoom`）。
- 参考图卡片的尺寸行后面加 `referenceFitMenu`：
  - **裁切到镜头**（默认）：aspect-fill，铺满、切掉多出来的边。
  - **保留完整画面**：aspect-fit，整张缩进镜头，空的地方补黑边（`_fit` 后缀）。
- 底层这轮已经落好的：`InputLibraryKind.video`（mp4/mov/m4v）、`VideoInputImage.prepared(..., fitWhole:)`、`VideoGen.lastRefImageFits` / `Request.refImageFits` / `run.json.refImageFits` / `resume.refImageFits`（`contains(true) ? ... : nil`，全 false 时不写盘）。UI 侧新增 `@State refFits: [String: Bool]`，请求按 `refImages.map { refFits[$0] ?? false }` 下发。
- 视频卡、音频卡各自独立成卡（`referenceVideoCard` / `referenceAudioCard`），共用 `orderControls` 的上下箭头；视频卡在抽帧中显示进度圈。

**修掉的一个构建错误**：`VideoGen.finish` 里 `refImageFits:` 参数写重了两行，`swift build` 直接报重复参数——上一轮收尾时留下的，已在这次一并清掉。

**测试**：新增 `testFitWholeLetterboxesInsteadOfCropping`——造一张 400×100 纯红图，按 200×200 出图：裁切版每一行都是红的，「完整画面」版上下各 75 行黑、中间 50 行红，文件名带 `_fit`。全量 `624 tests / 22 skipped / 0 failures`。文案全部补进 `zh.json`（2248 条）。

## 五十九、从 同类实现 / antirez h3.c 借来的三件事：自动降档、VAE tile 自适应、剩余时间

**起因**：这台 Windows（RTX 4070 12 GB）跑 同类产品的 H3 时，显卡占用在 9%–100% 之间反复跳。查下来不是 bug：显存贴顶（11799 / 12282 MB）→ 引擎只能分块、batch=1 串行，算一下就等一次 DMA，任务管理器给的是平均值。真正的启发是它「把模型大小和显存大小解耦」的思路：显存不够就降档重跑，而不是让人手工重来一次、等十分钟才知道不行。

**借了三条，能自己做、不用碰 vendor**

1. **自动降档重试**（`Sources/Video/VideoFallback.swift`）
   - `VideoFailureCause`：`outOfMemory` / `watchdogTimeout` / `engineRefused`。前两种值得重试，第三种（参数错、组合被拒）重试只是再浪费十分钟。
   - `cause(log:status:)`：状态码先判（15/2 是取消，永不重试），再认日志——OOM 在引擎里有四种说法（`failed to allocate`、`out of memory`、`cannot make enough memory`、`ggml_abort`），超时看 `command buffer` / `Timeout` / `status 5`。
   - `ladder(for:from:vramGB:offloadToCPU:)`：同朝向、严格更小、跳过卡片自己声明装不下的形状（16 GB 上 1280×736 / 1344×768 都声明 20 GB，直接跳过，第一次回落就是 1024×576）；最多两档，最后一档保住形状只加 `--offload-to-cpu`；已经开了流式的就不再重复加。
2. **VAE tile 按画布自适应**（`Sources/Video/VideoVAETiles.swift`）
   - 长边 ≤640 → 256 px / overlap 0.20；≤832 → 288 px / 0.25；其余 → 320 px / 0.25。
   - 小画布用更小 tile、更紧 overlap：320 px 的块盖住 640×384 的四分之一，接缝占比太高，重复的内容会被放大。
   - 只有声明了 `vaeTileOverlap` 的模型才吃这套（目前只有 H3）；Wan 返回 nil，保持 CLI 默认，完全不动。
   - `tilingArgs(for:enabled:size:)` 的 `size:` 是默认参数，`nil` 时行为与以前逐字节一致；唯一调用点传入本次画布，并往日志写一行 `vae tiles: 320 px, overlap 0.25 for 960x544`——画面出问题时能直接对上是哪组数。
3. **剩余时间按已花掉的时间外推**（`VideoEstimate`）
   - `etaSeconds` 里原来有两段各自算一遍的公式，现在统一走 `VideoEstimate.remaining` / `decodeRemaining`；`words()` 把 870 s 改成「14 min 30 s」，进度卡不再显示五位数秒数。

**接进引擎的地方（`VideoGen.swift`）**

- `finish` 失败分支不再直接 `fail`：先归因、写日志，`isWorthRetrying` 且还有档位就 `retrySmaller` 原地重跑（同目录、同一 token，先删掉失败那次写了一半的 PNG）。
- 重试的 shape 会写回 `lastWidth/lastHeight`，所以后续续段沿用降档后的尺寸——一段片子里混两种尺寸比尺寸小一点更难看。
- 新增 `attemptInitPath/attemptEndPath`：第 2 段起的首帧是上一段末帧，重试必须复用真正传进去的那张，而不是用户最初那张图。
- 面板新增一行提示（`fallbackAttempts > 0` 才出现）：「显存不够，已自动降到 1024x576 重试」/「已改为把权重流式放到内存后重试」。

**测试**：新增 22 条（`VideoFallbackTests` 14 条、`VideoVAETilesTests` 8 条）。全量 `646 tests / 22 skipped / 0 failures`。文案补进 `zh.json`（2251 条）。

**真机验证 0.20 这档**：640×384、5 帧、4 步、seed 42，同一提示词分别跑 `--vae-tile-overlap 0.20` 和 `0.25`，5 帧**逐像素完全相同**（每帧平均绝对差 0.0，均值与标准差一致，画面正常：草地里一只赤狐）。所以小画布配 0.20 是安全的，这条风险消掉。0.20 不是为了让画面更好，而是小 tile（256 px）下接缝占比更高，留一点余量；（实测证明 H3 的视频 VAE 在这个 tile 尺寸上对两者不敏感）。

**没做的**：内部画布（h3.c 的 `--render-width/height`，能直接把 DiT 时间砍三分之一）、参考音频 2–15 秒的官方约束校验、`--ref-video-audio` 换轨。

## 六十、Ref2VA 下这个分区不叫「首帧与尾帧」了

**现象**：切到 Ref2VA，折叠分区标题还是「首帧与尾帧 / 未选择」，里面却是「从图库选择… / 上传图片 / 上传视频或音频」的参考框。分区标题和内容对不上，而且这个 checkpoint 根本没有首帧入口（`supportsI2V: false`），标题等于在承诺一个不存在的槽位。

**改法**：`keyframesFold` 的标题与图标按模型走——`supportsReferences && !supportsI2V && !supportsEndFrame` 时是「参考」(`photo.stack`)，否则保持「首帧与尾帧」(`photo.on.rectangle.angled`)。判断抽成 `keyframesIsReferences`。文案补 `zh.json`（2252 条）。

**测试**：全量 `646 tests / 22 skipped / 0 failures`。

## 六十一、内部画布（对标 h3.c 的 `--render-width/height`）

**思路**：成本随像素走，显存也随像素走，所以画布砍一半 = 工作量和图缓冲都只剩四分之一。h3.c 用 384 宽渲染输出 512 就是这个算术；在这台机器上它能把 1344×768（要 11 GB graph buffer、16 GB 上直接 abort）变成跑得起来的任务。

**`Sources/Video/VideoInnerCanvas.swift`**（叫 Inner 是因为 `VideoCanvas` 已经是详情的 View 名）

- `scales = [1, 0.75, 0.5]`，`scale` 读 `SettingsKeys.videoInternalScale`（默认 0 = 关）。
- `renderSize(for:scale:)`：按比例缩、边长取 16 的倍数（编码器按 16 打补丁，奇零边最后还是被补齐，只是更糊）；`scale >= 1` 原样返回，所以全尺寸路径逐字节不变。
- `plan(target:scale:)`：两者相等时返回 nil，调用点就退回旧行为。
- `grow(_:to:)`：CGContext 高质量插值放大单帧，写 `.png.grown` 再 `replaceItemAt` 换上去——中途断掉不会留下半张 PNG；已经是目标尺寸时直接返回 true，不重编码。

**接线（`VideoGen.swift`）**

- `generate` / `resume` 最先算 `canvasPlan`，`lastWidth/lastHeight` 存**渲染尺寸**：参考图缩放、显存估计、VAE tile 选择都该看到引擎真正在用的尺寸。
- `finish` 里段解码完成后先 `grow` 再合缝——接缝混合、mp4、历史记录都假设整段同一尺寸。
- `run.json` 记的是**用户选的尺寸**（`canvasPlan.target`），这样从历史重跑会重新做同一次画布决策，而不是把降档后的尺寸当成设置写进面板。

**UI**：尺寸分区里「分辨率」下面多一行「内部画布：完整 / 75% / 50%」，选中后跟着一行说明「将以 672x384 渲染，再放大到 1344x768。多出来的细节是插值补的」。

**真机**：672×384、5 帧、4 步跑通，全程 53 s（含模型加载），画面正常。

## 六十二、参考音频的硬约束与 `--ref-video-audio`

**`Sources/Video/ReferenceAudio.swift`**

- 2–15 秒、最多 3 段、总长 ≤15 秒（h3.c README 里 H3 的训练分布）。`issue(seconds:hasPictureOrClip:)` 返回 `tooShort` / `tooLong` / `needsPictureOrClip`；**0 秒当「还不知道」**，不报警。
- `videoAudioArgs(folders:)`：`--ref-video-audio` 与 `--ref-video` **按位置配对**（`main.cpp` 里 `ref_video_audios.resize(ref_videos.size())` 然后按下标填），所以只要有一段没音轨就整体不传——半份列表会把后面每段都配错。

**`ReferenceVideo.extractAudio`**：AVAssetReader 读第一条音轨的 float32 PCM → 去交错 → `VideoAudio.write` 成 16 bit WAV，放在抽帧目录里叫 `audio.wav`，超过 15 秒截断。没有音轨的写 `.noaudio` 标记，免得每次运行都重新解一遍。

**接线**：`spawnSegment` 在每个 `--ref-video` 之后（按顺序）追加配对参数，日志写明「参考视频音轨已配对：N 段」或「没有音轨，这次不带」。这样一段参考视频的声音不再白丢——`--ref-video` 本身只带画面。

**UI**：音频卡片下面按需出一行橙色提示（超长/过短/单独一段没有依附对象），并且这三种情况 `canSubmit` 直接为 false，不用等引擎跑到一半才报错。

**测试**：新增 15 条（`VideoInnerCanvasTests` 6、`ReferenceAudioTests` 7、`ReferenceVideoAudioTests` 2——后者用 AVFoundation 现造一段带 440 Hz 正弦的 mov，验证抽出来的 wav 是 48 kHz、2 秒、有幅度；静音片验证只写标记）。全量 `661 tests / 22 skipped / 0 failures`。文案补到 `zh.json` 2258 条。

## 六十三、内部画布的边长改成 32 的倍数（引擎逼的）

真机连跑两次才看清：`sd-cli` 自己会把请求对齐到 32 的倍数，并且是**向上**取整——

```
[WARN] request.cpp:214 - align generation request up 1008x576 to 1024x576 (multiple=32)
```

实测两例：`-W 480 -H 272` 出图 **480x288**；`-W 640 -H 368` 出图 **640x384**；`-W 1008 -H 576` 出 **1024x576**。

原来的 `renderSize` 按 16 取整，于是 75% 档的 1344x768 会算成 1008x576、50% 档的 960x544 会算成 480x272，引擎悄悄换成 1024x576 / 480x288，`grow` 再把这些帧硬拉回 1344x768 / 960x544——画面被纵向抻了 3–6%，而且日志、显存估计、VAE tile 用的都是没被引擎采纳的数字。

**改法**：`VideoInnerCanvas.renderSize` 的步长 16 → 32，取整由 `.rounded()` 改 `.rounded(.up)`。我们算出来的形状就是引擎真正跑的形状，`grow` 也就回到纯等比放大。新档位：

- 1344x768 @0.5 → 672x384（不变，本来就在网格上）
- 1344x768 @0.75 → 1024x576（原 1008x576，引擎会补到 1024）
- 960x544 @0.5 → 480x288（原 480x272）
- 1280x736 @0.5 → 640x384（原 640x368）
- 864x480 @0.5 → 448x256（正好还是 1.75，最干净的一档）

测试跟着改：`testEverySideIsAMultipleOfThirtyTwo`，1008x576 与 480x272 的期望值换成 1024x576 / 480x288。全量 `661 tests / 22 skipped / 0 failures`。

## 六十四、尺寸下拉显示实测显存，判定改问"引擎真正渲染的形状"

用户看到 1280x736 + 内部画布 50% 仍然报「需要约 20 GB 显存」，问「50% 不是少一半吗，文字提示是不是要改」——是的，那条提示一直是按**目录里声明的整幅尺寸**说的，跟画布无关。

**先补了真机数据（把以前的结论推翻了一条）**：1344x768 在这台 16 GB 卡上连跑三种帧数都通——

- 22 帧：290 s（权重常驻，图 12.9 GB 量级）
- 56 帧：816 s（超过 22 帧触发权重流式，`--offload-to-cpu`）
- 124 帧：2110 s（同样流式）

以前记的「1280x736 / 1344x768 直接 abort」只发生在**权重常驻 + 长片段**那一种组合下；现在流式把权重让开，只剩 graph buffer 要装。

**显存模型（`VideoGenLimits`）**

- `graphBufferGB(width:height:frames:)`：`0.345 GB × 百万像素 × latent 帧`，标定自 1344x768/1280x736 要 9–11 GB、672x384 不到 3 GB。
- `needsGB(model:width:height:frames:)`：分两种工况——帧数 ≤22（阈值内）算 `diffusionResidentGB + buffer`；超过阈值算 `buffer + 1 GB`（权重在流式，不占卡）。
- `fitsRun(...)`：拿上面这个数跟卡比，替代只会看 `minimumVRAMGB` 的 `fits`。

**UI（`VideoGenTab`）**

- 下拉项标签从「1280x736 · 20+ GB」改成实测值「1280x736 · 21 GB」，数值按**当前画布渲染尺寸**算：1280x736 @50% 是 640x384，标签跟着变成几 GB。
- 「推荐」不再塞进标签（三个 chip 挤在同一行会被裁掉），改成分辨率下方一行灰字「推荐 864x480：H3 的训练尺寸，采样快约 40%，先用它看构图」。
- 红色警告改写：`%@ 需要约 %@ GB（按 %@ 渲染算）`；H3 一律走实测模型，不再因目录里那个 20 GB 声明禁用选项——因为实测它跑得动。
- `vramFraction` 与时长估算也都改看渲染尺寸，50% 画布下的「预计占用」和「预计时长」才不是按整幅算的。

**Ref2VA 的提示词徽标**：`referenceVariant` 增加「这是只跑参考的 checkpoint」这一条件，选中 Ref2VA 后即便参考架还空着也显示 REF2VA，而不是 T2VA——空架子是「还没加东西」，不是「文生视频」。

测试：新增 `testEveryH3ShapeFitsTheCardAtBothEndsOfTheFrameRange`（每个目录形状在 22 帧与 124 帧两端都装得下，且流式比常驻更省）；`VideoFallbackAcceptanceTests` 改写为「曾经崩的形状现在能一次跑完」并断言 `fallbackAttempts == 0`。全量 `663 tests / 23 skipped / 0 failures`，`zh.json` 2262 条。

## 六十五、「带回提示词再改」：整份请求回到面板，而不只是滑块

用户提的问题很具体：片子跑完 90% 可用，「同参重跑」只能原样重放；想把某个词改一下，就得重打一遍提示词、再挑九张参考图。缺的是**回到提示词和参考区去编辑**这一步。

原来那个「Usar ajustes / 使用参数」只回填模型、尺寸、帧数、步数、种子、负向提示（`restoreRequest` 消费处只认这七项），提示词和素材全丢，所以其实没人愿意按。

**`VideoPanelRestore`（新文件，纯值类型，可测）**

`init(record:exists:)` 把 `VideoRunRecord` 映射成一份面板状态：模型、`"WxH"`、帧数、步数、种子、段数、负向提示、**提示词**、首帧、尾帧、**全部参考图**、每张图的「完整/裁切」、参考视频、参考音频。

两条容易出错的地方在这里处理：

- 跑完之后被删掉的文件要被剔除，**而且顺序不能乱**——提示词用 `<Picture 1..n>` 编号，中间挖个洞会把后面所有编号挪位。所以是遍历原数组按存在性过滤，不是 filter 完事。
- `refImageFits` 与 `refImages` 平行；过滤时 fit 跟着它那张图走（`zip` 语义手写，避免下标错位）。
- 老 `run.json` 只有单张 `refImage`，回落成一张的数组；参考图上限仍守 `VideoGenCatalog.maxReferences`。
- 同一个文件在提示词里被引用两次时去重（fit 表以路径为键）。

**`VideoGenTab` 接线**

- `onChange(of: pool.restoreRequest)` 改用 `VideoPanelRestore` 全量回填，并把参考折叠区展开（`opensReferences`），清掉 `promptBeforeExpand`/`expandError`/`scriptError`，避免上一次的撤销把刚带回来的提示词顶掉。
- **一个真 bug**：`onChange(of: modelName)` 里会把 `sizeLabel` 清空、`steps` 重置、按新模型丢弃首尾帧。恢复时先写 `modelName`，这个回调随后跑，等于把刚填好的尺寸和步数抹掉。加 `restoringModel`：回填前记下目标模型名，`onChange` 里发现等于它就只清标记、不改任何状态；任何一次手动切换都会把标记清掉，不会影响下一次正常切换。
- 面板加 `ScrollViewReader` + `promptCard.id(videoPromptAnchor)`：回填后 `scrollTick += 1`，滚动到提示词顶部。以前窗口停在输出那一行，带回来东西也看不见。
- 结果条第二个按钮改名「Reutilizar y editar / 带回提示词再改」（`square.and.pencil`），帮助文案随之改写；「同参重跑」保持原样。

测试：`VideoPanelRestoreTests` 7 条（设置全回、删除项剔除且顺序与 fit 保持、老单图回落、同图去重、上限截断、参考视频/音频缺文件剔除、首尾帧展开参考区）。全量 `670 tests / 23 skipped / 0 failures`，`zh.json` 2264 条。

真机验证（`/Applications/ToshLLM.app`，`/Applications` 那份）：选中 864x480·22f 那条 783 s 的片子，点「带回提示词再改」——提示词全文回填、首帧图回到「首帧（参考图）」并带「输入 1920×1088 → 生成 864×480」、分区自动展开、视图跳到提示词顶部，徽标显示 `I2VA · 已检测`（该片确实是走 `--init-img` 的）。

改名：结果条上的「带回提示词再改」按用户要求叫「参数复用」（`Reutilizar parámetros / Reuse parameters`，`zh.json` 对应「参数复用」）。行为不变，仍是把提示词、参考图和全部参数放回面板且不生成。

## 六十六、画质差的真正原因：4 步，不是卡；加了「快速 / 画质」预设

用户问「生成的视频质量好低」。用同一提示词、同一尺寸 864x480、22 帧、同一种子（12345）跑了一组对照，全部走 `/Applications` 里的 `sd-cli`、headless 参数与 app 一致：

| 配置 | 耗时 | 画面 |
| --- | --- | --- |
| 4 步 + `h3_fl2v_turbo_4step_sd` | 132 s | 糊成一团橙色块，看不清动物结构 |
| 8 步 + `h3_fl2v_turbo_8step_sd` | 200 s | 写实可用的狐狸，毛和草都有层次 |
| 12 步、无 LoRA | 270 s | 与 8 步相近，毛略细，多花 70 s |
| 8 步 @ 960x544 | 257 s | 更宽，细节好 |
| 8 步 @ 1024x576 | 278 s | 最锐，比快速档多 78 s |

结论：**步数是这里的主要瓶颈**，不是 Q4 权重、不是 VAE 分块、也不是 16 GB 卡。4 步这档在 6800 上只能看到构图。权重升 Q8（约 22 GB）在 16 GB 显存 + 32 GB 内存（还要 13 GB 文本编码器）上现实性很低，暂不做。

**`VideoQualityPreset`（新文件）**

两个预设，各带四个必须同时成立的值（LoRA、步数、尺寸、内部画布）：

- `fast`：`h3_fl2v_turbo_4step_sd` / 4 步 / 864x480 / 画布完整。
- `quality`：`h3_fl2v_turbo_8step_sd` / 8 步 / 1024x576 / 画布完整。

`matching(loraNames:steps:sizeLabel:canvas:)` 严格匹配四项，且只允许**一个** LoRA 挂着——多挂一个即便步数相同结果也变了；任一项被手改就返回 nil，界面显示「自定义」。

**UI**：渲染分区最上面加一行「画质」菜单（`settingRow`），当前值回显预设名或「自定义」；LoRA 文件不在目录里时该预设项置灰（`applies`）。同时把 LoRA 下面那句「多给步数几乎没变化」改掉——实测恰恰相反，那句是旧结论。

测试：`VideoQualityPresetTests` 5 条（预设尺寸必须在 H3 目录里、画质档必须是 8 步/1024x576/无画布、快速档保持 4 步/864x480、四项全等才匹配、缺 LoRA 时 `applies` 为假）。全量 `675 tests / 23 skipped / 0 failures`，`zh.json` 2267 条。已打包安装并启动 `/Applications/ToshLLM.app`。

## 六十七、LoRA 跟模型走：H3 的加速包不再粘到 Wan 上

用户问「加速 LoRA 只对 H3 有用吗、切到 Wan 下面设置要不要改、为什么切了模型 LoRA 还在」。前两个是事实问题，第三个是真 bug：`videoLoRAs` 是全局一条，`promptTags` 只检查文件在不在，不看当前模型，所以选了 Wan 也照样把 `<lora:h3_fl2v_turbo_8step_sd:1.00>` 拼进提示词并加 `--lora-model-dir`。

**`VideoLoraLibrary` 增加家族识别**

- `Family { h3, wan }`；`family(of: model)` 看目录名（含 `minimax`/`h3` → h3，含 `wan` → wan）。
- `family(ofLora:)` 看文件名前缀（`h3_`/`minimax_h3`/含 `h3_fl2v` → h3，`wan` → wan）。
- `fits(_:model:)`：任一侧认不出就算通用 LoRA，放行；两侧都认得出且不同族则拒。
- `selection(in:for:)` / `promptTags(in:for:)` 多一个模型参数，过滤掉异族适配器；`spawnSegment` 传当前模型。
- `ignored(in:for:)` 列出「开着、在盘上、但不属于这个模型」的名字。

**UI**

- 菜单里异族项仍列出但置灰、后缀「（其他模型）」——藏起来会显得像 bug。
- 框下多一行灰字「Wan 2.2 TI2V 5B 已忽略：h3_fl2v_turbo_8step_sd。LoRA 只对训练它的那个模型有效。」
- 设置本身不改写：切回 H3 时原来的勾还在，不会因为跑过 Wan 就丢。

**Wan 的设置**：步数、cfg、flow shift、尺寸都由 `VideoGenCatalog` 按模型给（Wan 5B：50 步、cfg 5.0、shift 5.0、1280x704，16 GB 上步数按 `defaultSteps` 压到 30），切模型时 `onChange(modelName)` 已重算步数并夹尺寸，不需要手改；「画质」预设只在 H3 下显示。

测试：`VideoLoraFamilyTests` 6 条（两个出货加速包属 H3、wan 前缀识别、无前缀视为通用、H3↔Wan 互斥、Ref2VA 同族、目录名映射）。全量 `680 tests / 23 skipped / 0 failures`，`zh.json` 2269 条。已打包安装。

## 六十八、Wan 的提示词模板（一段描述，不是 H3 的五段戏）

用户跑 Wan 5B 时直接把 H3 的结构化提示词贴了过去——`integrated_multimodal_description` / `overall_soundscape` / `non_diegetic_music` 三段对 umt5 来说只是画面描述里混进了声音说明，还会稀释真正的内容；提示词里的 `<Picture 1>` Wan 也不认。

**`VideoPromptTemplate.wan(duration:hasInit:)`**

- 六行骨架：主体 / 动作 / 环境 / 镜头（景别＋运镜＋速度）/ 光线 / 风格，时长写真实片段长度（`H3Prompt.seconds`）。
- 有首帧时把「主体」换成「首帧已给定：只写接下来发生的事」，避免重复描述人家长相。
- 结尾一句说清这个模型不出声音、参考图只当首帧用，不要按编号引用。
- 与扩写用的 `genericSystemPrompt` 同构：手填和扩写出来的提示词形状一致。

**UI**：提示词卡片右上角按模型分叉——H3 仍是「H3 提示词模板」，其他模型（Wan/LTX 等）显示「提示词模板」，插入上面的骨架。

**顺手修的一处**：`h3Context.hasAudio` 原来写的是 `!refAudio.isEmpty`，对 Wan 也会成立（用户挂了一段参考音频时），于是扩写系统提示会让它「补一句这一镜的声音」。改成 `model.hasAudio && !refAudio.isEmpty`：模型本身不出声就不写声音。

测试：`VideoPromptTemplateWanTests` 4 条（六行齐全、不含 H3 分段与图片编号、首帧版不写主体、时长取真实片段长度）。全量 `684 tests / 23 skipped / 0 failures`，`zh.json` 2271 条。已打包到 `dist/`，**未覆盖安装**——用户当时正在跑 Wan 5B，替换 `/Applications` 要退出应用会杀掉引擎。

## 六十九、收尾：四个漏掉的地方，以及 README 换成自己的

用户问「还有什么 bug 一并修复」。翻下来都是同一类：**记录里少了一个字段，界面就按默认值说话**。

**1. Ref2VA 的内部画布不算数**
`runFits` / `estimatedNeed` 只对 FL2VA 放行，别的模型一律回落到尺寸自带的 `minimumVRAMGB`。于是 Ref2VA 上 1280×736 + 画布 50% 仍然显示「需要约 20 GB」，尺寸还是灰的——引擎实际只渲染 640×384。用户截图就是这一张。

`VideoGenModel` 加 `graphNumbersMeasured`（两个 H3 都标 true，Wan 不标）：H3 两张卡共用 transformer、VAE 和尺寸表，同一套实测数字对两者都成立；Wan 的 packed transformer 不是同一个图，不能借。Ref2VA 没有逐帧实测，所以不套 `needsGB` 的线性公式，改用 `VideoGenLimits.canvasNeedGB`：**把尺寸最低要求里「权重之外的那部分 graph buffer」按画布像素比缩**（50% 画布 = 1/4 像素 = 1/4 buffer），权重那部分不动。1280×736 由 20 GB 折到 13.5 GB，16 GB 卡上可以选、可以跑。
顺手把 `needsWeightStreaming` 和 `estimatedSeconds` 的白名单从 `id == FL2VA` 改成 `graphNumbersMeasured`，Ref2VA 也有时间预估、也走流式阈值。

**2. run.json 不记画布和 LoRA，「参数复用」就复用了别的东西**
记录里只有步数/尺寸/种子。一次 8 步 LoRA + 50% 画布的片子，复用回来是 8 步、全画布、没有 LoRA——步数对上了，画面完全是另一次采样。

`VideoRunRecord` 加 `canvasScale: Double?` 与 `loras: [String]?`（`name=weight`，就是真的送进引擎的那几条，已经按模型过滤过）；生成开始时抓 `lastCanvasScale` / `lastLoras` 两个快照写进去。`VideoPanelRestore` 带出这两个字段，面板恢复时把画布设回去，LoRA 与已有勾选**合并**（同名替换、其余保留），这样切回 H3 时原来的预设还在。老 run.json 没有这两个键：画布按「关闭」处理，不是按当前设置。

**3. 断点续渲把画布尺寸又缩了一次**
checkpoint 存的是 `lastWidth/Height`，也就是**渲染尺寸**；resume 又拿它当目标尺寸再过一次 `VideoInnerCanvas.plan`，50% 画布跑一半崩了，续跑会变成 25%（640×384 → 320×192）。现在 checkpoint 存目标尺寸，另加 `canvasScale`；老 checkpoint 没有这个键就按 0 处理（存下来的形状直接当渲染形状），不会二次缩放。

**4. 只挂参考音频时，折叠标题说「未选择」**
`keyframesSummary` 拼了首帧/尾帧/参考图/参考视频，唯独漏了参考音频；`VideoPanelRestore.hasMaterial` 也漏了它，于是音频回填了、分区却是折叠的——唯一的条件项看不见。两处都补上（`zh.json` 加 `soundtrack → 参考音频`）。

测试：`VideoPanelRestoreTests` +3（只有音频也算有素材、画布与 LoRA 一起回来、老记录没有画布），`VideoGenTests` +2（只有两个 H3 声明实测数字、半画布把 1280×736 拉回卡内）。全量 **689 tests / 23 skipped / 0 failures**，`zh.json` 2272 条。

**README 重写**
原来的 README 是上游的发行版说明（徽章、下载链接、功能长表），挂在这个 fork 上既不准也不是自己的话。重写成：这是什么、这个分支做了什么（视频为主，按 `docs/local-changes.md` 归纳）、这台机器的配置、构建与安装、怎么跟上游更新、16 GB 上的已知限制、许可与致谢。致谢里点名上游作者 Engelbert Delgado 并保留全部原版权头；英文摘要放最后一段。没抄上游任何一段原文。

## 七十、发版前的三件事：更新通道、链接归属、播放进度条

要公开发，先得让「自己打的包」别把人送回上游。上游的更新检查写死了 `api.github.com/repos/engeldlgado/toshllm/releases/latest`，用户装了我们这个 0.89.1，下次点「检查更新」会下回来原作者的 DMG 并自己覆盖——等于分支白做。

**1. 更新通道改指向本仓库**
`AppInfo` 里加 `repositorySlug = "Simonoonn/toshllm-metal"`，`repositoryURL` / `issuesURL` / `featureRequestURL` / `discussionsURL` 全部由它拼出来；`Updates.swift` 的 `releasesAPI`、发布说明列表接口、`releases/tag/<tag>` 三处都改成用它，`ToshLLMApp` 的「报告问题」菜单项也从写死的字符串改成 `AppInfo.issuesURL`。上游地址单独留一个 `upstreamRepositoryURL`，只出现在致谢里，不参与任何下载/更新逻辑。

**2. 版本号从 0.89.0 提到 0.89.1**
`isVersion` 是按点分数字段逐位比大小的。如果包里的版本还是 0.89.0、而 release tag 叫 `v0.89.0-metal.1`，解析成 [0,89,0,1] 就比 [0,89,0] 大，装上第一秒就会提示「有新版本」并把自己再下一遍。所以第一个自建版直接发 **0.89.1**（`VERSION`、`AboutTab.version` 同步），标签 `v0.89.1`——既不撞上游的 0.89.0，也不会自我提示。

**3. 署名改成两栏**
About 的「开发者」卡片原来是单人。现在上半是 Engelbert Delgado（原作者，GitHub 按钮仍连他的主页，Donate 仍指向他），下半是 `@Simonoonn`（Metal 分支维护，连本仓库）；「致谢」卡片加一行 ToshLLM（原项目）链接；Docs 的中/英「Creditos y licencias」各加一段：这个分支谁在维护、视频模块由 AI 辅助编写、只在一台 AMD 机器上验证过。

**4. 播放没有进度条**
成片预览不是 AVPlayer，而是把 `frame_XXXX.png` 逐帧播（`TimelineView` 按 fps 打点，暂停才给滑块）。所以「播放中」那一行只有提示词和帧数，看不出播到哪、也拖不动。

改成显式播放头：`playhead: Double`（小数帧）由一个 16 ms 的 `task` 循环推进（`playing` 变化时重启、按帧数取模循环播放），`currentIndex` 由它算出当前帧；滑块改成**常显**，`onEditingChanged` 开始时自动暂停，时间码用 `m:ss.s / m:ss.s` 显示，右边仍是「第 N 帧 / 共 M 帧」。帧解码完把播放头归零并自动播放。

测试：全量 **694 tests / 23 skipped / 0 failures**。

## 七十一、界面截图进主页，以及上游署名补到最前

三张真机截图（视频页 / 生图页 / 主页）不再是占位注释，换成 `docs/images/ui-video.jpg`、`ui-image.jpg`、`ui-home.jpg`，前两张并排、主页单张居中，下面一行小字说明每张图是什么。截图按 1600 px 宽、JPEG q82 压过：三张合计 567 KB，直接放 PNG 是 4 MB，GitHub 首页打开会拖很久。

顶部加一行出处：`上游项目：ToshLLM — Developed by Engelbert Delgado (@engeldlgado)`，致谢里「原作者」一节也补上 handle 与原项目链接——署名放在第一屏，而不是只在文末。

顺手把「语言包 2272 条」改成 2271（`zh.json` 实际条数，之前那 2272 是旧数）。

## 七十二、选了 124 帧却只出 0.92 秒

**现象**：视频页选 124 帧，H3 FL2VA 跑完，成片不到 1 秒（用户实测 `toshllm_2026-12-08_21.16.46_9a19`）。

**第一手证据**：目录里只有 `frame_000`…`frame_021` 共 22 张；`run.json` 是 `"frameCount": 22, "fps": 24`；`videogen-*.log` 里 `sd-cli` 参数是 `--video-frames 22`。22 / 24 = 0.92 s。

**根因**：单段上限没变——`VideoGenLimits.frameCeiling` 对 H3 在 16 GB 卡上硬返回 22（第三十节实测：22 帧正常，39 帧全成紫噪点，56 帧第 2 步 Metal 看门狗超时）。但帧选择器是 H3 / Wan 共用的预设 `[5, 22, 39, 56, 73, 90, 107, 124]`：在 Wan（不设上限）上选了 124，切到 H3 时 `onChange(of: modelName)` → `clampFramesToCard()` 把 `frames` 直接改回 `defaultFrames` = 22，**意图被静默丢掉**，段数仍留在 1。所以不是"没生成 124 帧"，而是"要的 124 帧被降级成一段 22 帧，另外 102 帧没人接手"。

**改法**：`clampFramesToCard()` 不再丢弃想要的时长，而是把长度换成段数。先记 `asked = frames`，`frames = defaultFrames`，再按 `VideoGenLimits.segmentsToReach(frames:segmentFrames:fade:)` 求 `segments`，上限 12 段。该纯函数按「每多一段只多 `segmentFrames - fade` 帧」计算：22 帧上限、`seamFadeFrames` = 4，每段净增 18 帧，124 帧 → 7 段（22 + 6×18 = 130 帧 ≈ 5.4 s）。纯影像模型（不支持首帧/参考）不动段数，仍按单段上限走。

**顺手把下拉框也改了**：原来 H3 下 39/56/73/90/107/124 是置灰的，只在旁边写一行橙字「单段最多 22 帧」。也就是说想在这张卡上要 5 秒，得先切到 Wan 选 124、再切回 H3，靠上面那条换算救回来——绕。现在帧数下拉里 124 可选，选它直接把 `frames` 落到 22、`segments` 落到 7，并在下面用一行灰字说明「你要的 124 帧（5.2 秒）超过了单段上限 22 帧：已拆成 7 段 × 22 帧，约 5.4 秒」；只有不支持续段（既不吃首帧也不吃参考）的纯影像模型才继续置灰。用户手动改「分段」那一栏时这行说明自动消失，交给用户自己定。

**为什么单段上限不能抬**：见第三十节，22 帧以上要么出噪点要么看门狗超时，是这张 16 GB 卡的上限，不是可调参数。长片只能靠分段拼。

测试：全量 **695 tests / 23 skipped / 0 failures**（新增 `testLongerFrameCountsBecomeSegmentsInsteadOfBeingThrownAway`）。

## 七十三、英文界面补全：报错文案不再只有中文

**查出来的缺口**：`loc.t("es", "en")` 的界面文案共 2854 条，英文侧含中文的是 0 条——正常界面切英文是全的。漏的是**不走 `loc.t` 的那批**，它们在 `Task` 里、在错误类型里拼接，最后原样贴到界面上：扩写时本地小模型没起来的三种失败、参考视频读不出、显存不够的整段建议、写文件夹失败、续渲找不到分段、放大模型缺失 / 放大失败 / 帧数不对。英文界面下这些全是中文。

**改法**：`Localizer` 加一个非实例入口

```swift
nonisolated static func text(_ es: String, _ en: String) -> String
nonisolated static func text(_ es: String, _ en: String, _ args: String...) -> String
```

它自己读 `UserDefaults` 里的语言和 `lang/<code>.json`，所以错误类型、`nonisolated` 静态方法里也能用；带值的一律用 `%@` 占位，键才是字面量、overlay 才对得上。`LocalLLM.Failure`、`ReferenceVideo.Failure`、`VideoGenerator.oomMessage / unwritableFolder / unresumable`、`ImageUpscaler` 的 `missingModel / cancelledMessage / unwritableFolder / 放大失败 / 帧数不对` 全部换成它。

**顺手修掉一个隐患**：`VideoGenTab.failureText` 原来靠 `why.hasPrefix("无法写入文件夹：")` 识别写盘失败——消息一旦按语言生成，这个前缀在英文下就匹配不上了。改成 `VideoGenerator.unwritablePath(in:)`，两种语言的写法都认路径，再由界面用当前语言重说一遍；补了 `testUnwritableFolderReasonIsReadableInEitherLanguage`。

**`extract-strings.py` 也要认这个新入口**：原来只匹配 `\bt(`，`Localizer.text(` 的英文键提取不到，模板和译文都对不上。正则改成 `(?:\bt|Localizer\.text)\(`。重生成后模板 2246 条，中文包 2291 条（多出的是历史遗留键）。

**一测才发现**：模板重生成之后，`testEveryTemplateKeyIsTranslatedToChinese` 报出 5 条中文缺失——「作者与维护者」「原作者」「Metal 分支维护者」「Engelbert Delgado 的原项目」「第 %@ 帧 / 共 %@ 帧」，都是上一轮改 About 卡片和播放器时加的，中文界面当时其实回落成了英文。补进 `zh.json`。

测试：全量 **696 tests / 23 skipped / 0 failures**。`check-translations.py` 仍报 45 条中文历史遗留键（英文原文改过名），属既有漂移，未清理。

## 七十四、清掉语言包里的孤儿键

`check-translations.py` 报的 45 条中文、每个社区语言 4 条，都是「英文原文改过名、旧键留在译文里」的残留。删之前先反查了一遍：把 `Sources/**/*.swift` 里所有 `loc.t(` / `t(` / `Localizer.text(` 用到的字面量收集起来，45 条没有一条还在被当键使用（含插值形式的也核过，动态键本来也匹配不上静态 key），才动手。

删完：`zh.json` 2271 → **2246** 条（与模板 2246 完全对齐），`it/ja/ru/uk` 各 2072 条。`check-translations.py` → `Translation files OK.`，README 里的「语言包 2271 条」同步改成 2246。

测试：全量 **696 tests / 23 skipped / 0 failures**。

## 七十五、潜空间超分：引擎早就有，但在这张卡上不划算

**背景**：问"项目里有没有潜空间超分"。查下来没有——`ImageUpscaler` 走的是 ESRGAN（`-M upscale --upscale-model 4x-UltraSharp.pth`），纯像素域，只拉大不补细节；`VideoUpscaler` 一样。但 **sd.cpp 本身已经内建了 hires fix 的潜空间放大**：

```
--hires --hires-upscaler "Latent (bicubic)" --hires-scale 2.0 \
--hires-denoising-strength 0.4 --hires-steps 8
```

`--hires-upscaler` 可选 `Lanczos / Nearest / Latent / Latent (nearest) / Latent (nearest-exact) / Latent (antialiased) / Latent (bicubic) / Latent (bicubic antialiased)`。我们的 Swift 侧从来没传过这些参数（`grep hires Sources` 为空），所以界面上的"放大"只有 ESRGAN。

**实测**（16 GB A 卡 16 GB，Qwen-Image 2.1 Turbo Q4，8 步 euler，seed 42，同一提示词，512→1024）：

| 做法 | 耗时 | 结果 |
| --- | --- | --- |
| 直接生成 1024 | 53 s | 最好：毛孔、睫毛、唇纹都在 |
| 512 潜空间 2x + 重采样（denoise 0.25） | 67 s | 脸上满层网格状"脆化"伪影，闭眼不行 |
| 同上 denoise 0.15 / 0.40 | 61 / 67 s | 0.15 伪影略轻但仍在，0.40 更烂 |
| ESRGAN 4x → 缩回 1024 | 6 s | 干净、无味，但皮肤纹理被抹平 |
| 双三次 | 0 s | 糊 |

**结论**：伪影不是 VAE 分块造成的——`--vae-tile-size` 从 384 换到 640 结果一样。根因是 Qwen-Image Turbo 是蒸馏模型，8 步的 sigma 调度（1.0→0）是按"全噪声起点"训练的，从 0.25 的中间噪声起步重采样，它不会"补细节"，只会把噪声当纹理烧进皮肤。所以：

- **图像不做潜空间超分**：直接按目标尺寸生成更快（53 s 对 67 s）也更好。老图需要变大仍用 ESRGAN。
- **视频更不合适**：2 倍潜空间等于 4 倍算力，而单段上限本来就只有 22 帧（第三十节）。
- 图：`docs/images/latent-sr-compare.jpg`（直接 1024 / 潜空间 0.25 / 潜空间 0.25 大 tile / ESRGAN / 双三次，下排为中心 256 px 裁切 ×2）。

**没验证的分支**：非蒸馏的 `qwen-image-2.1-Q4_K.gguf`（25 步）理论上适配部分去噪，但要另下 4.2 GB，且即便成立也只跟"直接大图"打平，不值得。

**如果以后还要试**：外部方案 LUVE（ICML'26，`NJU-PCALab/LUVE`）和 Ultra Flash（arXiv 2606.09150，`xin1u/UltraFlash`，权重 25.6 GB）都放出了代码和权重，但都是 CUDA 限定——Ultra Flash 硬性要求 NVIDIA 24 GB + Block-Sparse-Attention 的 CUDA kernel，LUVE 只给 cu124 轮子。移植等于重写算子，且 RDNA2 没有矩阵单元，实时性无从谈起。

实验脚本与全尺寸输出留在 `~/toshllm/output/latent-sr/`（`compose.swift` 负责拼对比图），没有进仓库。

## 七十六、非蒸馏模型复验：伪影是蒸馏模型的锅；视频端只有 LTX 支持潜空间放大

**下载**：`leejet/Qwen-Image-2.1-GGUF` 的 `qwen_image_2.1-Q4_K.gguf`（4.0 GB，25 步非蒸馏）。HuggingFace 直连在这台机器上连不通（`curl` 12 s 超时、0 字节），`hf-mirror.com` 能下但速度从 19 MB/s 掉到 0.7 MB/s 并中途卡死，最后从 **ModelScope**（`www.modelscope.cn/models/leejet/Qwen-Image-2.1-GGUF`）用 `curl -C -` 续传补齐，字节数与 HF 一致（4,197,494,816）。文件名与 `ImageGenModel` 里的 `fileName` 相同，所以 App 里直接认成「Qwen-Image 2.1」。

**复验**（同提示词、同 seed 42、512 → 1024）：

| 做法 | 耗时 | 结果 |
| --- | --- | --- |
| 非蒸馏 25 步，直出 1024 | 142 s | 皮肤最干净，毛孔、睫毛、唇纹都在 |
| 非蒸馏 25 步，512 潜空间 2x + 12 步重采样（0.25） | 107 s | 无伪影了，但偏"塑料感"，细节厚度不如直出 |
| 蒸馏 8 步，直出 1024 | 53 s | 略逊于非蒸馏直出，但比潜空间路径好 |
| ESRGAN 4x → 1024 | 6 s | 干净、无细节 |

**上一节第七十五节的判断修正**：网格状"脆化"**确实是蒸馏模型的锅**——换非蒸馏模型后，同样的 `--hires-upscaler "Latent (bicubic)" --hires-denoising-strength 0.25` 出来是干净的。但结论不变：**潜空间重采样仍打不过直出**，只是差距从"没法看"缩到"能用但不值"。它的合理定位只有一个：手里只有一张小图、没条件按目标尺寸重生成时，107 s/张换回明显强于 ESRGAN / 插值的纹理。图已换成这一版：`docs/images/latent-sr-compare.jpg`。

**视频端**：把同样的参数搬到 `-M vid_gen` 上，引擎直接拒绝：

```
[ERROR] video.cpp:1571 - LTX latent spatial upscale is only supported for LTX video models
```

也就是说视频的潜空间放大在引擎里**只对 LTX 实现**，Wan 2.1 / 2.2、MiniMax-H3 都用不上。而 App 的模型表里唯一符合条件的 `LTX-2.3 distilled`（`unsloth/LTX-2.3-GGUF`，22B 14.33 GB + VAE 1.45 GB + 音频 VAE 0.36 GB + 连接器 2.31 GB ≈ 18.5 GB）本地还没下。要验这条路得先下 18.5 GB，且 22B 在 16 GB 卡上本身很勉强。Wan 基线（832×480、9 帧、10 步）实测 105 s，供后续算账用。

## 七十七、视频页「生成首帧」：把高清细节从生图端搬进视频

用户选定这条路：H3 单段封顶 864×480（第三十节），画质瓶颈不在分辨率而在首帧和步数。视频侧只支持 LTX 做潜空间放大（第七十六节），所以最便宜的一刀是**用生图模型画一张高分辨率首帧**——它只过一次 VAE，整段片子继承它的细节。

**入口**：`FirstFrame`（纯逻辑）+ `FirstFrameSheet`（界面）：首帧行右边多一个 `photo.badge.plus` 图标按钮，点开 `FirstFrameSheet`（`Sources/Video/FirstFrameMaker.swift`）：

- 模型：只列已装齐的生图模型（`ImageGenerator.installed`），默认取「装得下这张卡的最轻一个」（`FirstFrame.preferred`）。
- 尺寸：长边 768 / 1024 / 1280 / 1536，宽高按当前视频尺寸的宽高比换算（`ImageAspect.customDimensions`，64 对齐），旁边实时回显实际像素。
- 提示词：默认用视频页那段，可以勾掉改成专用描述。
- 生成完点「用作首帧」直接写回 `initImage`，`scaledNote` 会照旧显示「输入 1024×576 → 生成 864×480」。
- 出错分三档人话：OOM → 建议缩小长边/换轻模型；TIMEOUT → 建议降长边；其他带 exit 码。
- 开跑前调 `server.releaseGPUForGeneration()`，避免和 LLM server 抢显存；生成用独立 `ImageGenerator`，不和生图页的实例冲突。

**为什么不是"直接出 1024×576 的视频"**：第三十节实测 1024×576 单段能跑（278 s @ 4 步）但 16 GB 卡上长片必崩，而且每多一帧就多一次全分辨率去噪。首帧是一次性成本（81 s），之后 22 帧仍按 864×480 走——250 s 一段，和之前一样。

**真机对照**（H3 FL2VA、Q4_K_M + `h3_fl2v_turbo_8step_sd`、8 步、864×480、22 帧、seed 12345、`--offload-to-cpu`）：

| 首帧输入 | 首帧来源 | 生成耗时 | 结果 |
| --- | --- | --- | --- |
| 1024×576 | Qwen-Image 2.1 非蒸馏 25 步，81 s | 250 s | 毛尖成缕、干草一根根分开、眼周轮廓干净 |
| 384×216（同一张缩下去，模拟低清参考图） | 同图 `sips -z` | 246 s | 同样的构图，但毛和草糊成一片色块，像隔着一层纱 |

两者耗时差 4 s（4 分钟内属噪声），**收益全在画质**。注意对照里第 21 帧的狐狸头转向不同——首帧条件一改，后续轨迹就跟着变，所以这不是"同一段片子变清晰"，而是"同一提示词下画质档位不同"。

图：`docs/images/firstframe-qwen1024.png`（生图直出）、`docs/images/firstframe-hi.png`、`docs/images/firstframe-low.png`（两种首帧跑出的第 0 帧）。

**测试**：新增 `FirstFrameTests` 6 条（横屏/竖屏长边、0 尺寸兜底、极小长边、按显存挑最轻模型、无模型可装时回退）。全量 `702 tests / 23 skipped / 0 failures`；`zh.json` 补 16 条（2261 条），`check-translations.py` 通过。已打包安装到 `/Applications/ToshLLM.app`。

## 七十八、「重用提示词」点不动，和「看图写提示词」

用户报「图片生成的重用提示词好像没有作用」，并要求「如果用户加个图，能利用图片分析出提示词」。

**两个真原因**

1. **历史图根本没有提示词**：重启后画廊是从 `~/toshllm/imagen` 扫出来的，`ImageHistory.recent` 一律给 `prompt: ""`、`seed: -1`（PNG 里没有这些），`reusePrompt` 把空串写回输入框，看着就像按钮坏了。
2. **写错了实例**：`pool.configs[0].prompt = result.prompt`——不管这张图是第几个实例画的，全写进第 1 个。多实例时，用户在实例 2 的框里当然看不到变化。

**改法**

- 新增 `ImageSidecar`（`Sources/Images/ImageGen.swift`）：每张图旁边写 `名字.png.json`，记 prompt、负向词、seed、宽高、步数、模型、实例标签。`recordResult` 落盘，`ImageHistory.recent` 读回。旧图没有侧车就走下面那条读图路径。解码用 `decodeIfPresent`，缺字段的旧侧车不会整体解不出来。
- `reusePrompt` 改按 `instanceLabel`（"1 · Qwen-Image 2.1" 里的 1）写回它自己的实例；实例被删了才回落到第一个。
- 图里没有提示词时，点「重用提示词」不再写空串，而是**用视觉模型读图现场写一段**，按钮旁显示「读图中…」，失败给原因。按钮的 tooltip 也按有没有 prompt 分两种说法。

**「看图写提示词」（新）**

生图页每个实例的提示词框左边多一个 `text.viewfinder` 按钮（`Leer la imagen / 看图写提示词`），有起始图或参考图时才可用：把这张图交给本地视觉模型，用英文写一段能直接生图的提示词，写回输入框，原内容留「撤销」。系统提示词按模型族分档（Qwen 要 120–180 词、Krea/经典要 80–140 词），并明确「只写看得见的，不许编品牌、地名、人名」。

**踩到的坑：2B 视觉模型会复读**

用 `Qwen3-VL-2B-Instruct-Q8_0` 读那张 1024 狐狸图，第一段是对的——"A medium shot of a red fox walking through tall, dry grass in a field, its fur a mix of orange and grey, the light is golden and warm…"——然后从「the lighting is golden hour, the color palette is warm…」开始无限复读，420 token 全在循环。

而且它是**一整句用逗号连到底**，按句号去重完全抓不到。所以 `ImagePromptReader.dedupe` 按**分句**（逗号/分号/句号/问号/叹号）走：遇到重复的分句（归一化后 ≥18 字符）就在那里截断并收句，另外硬上限 1400 字符。`clean` 顺带剥掉 ``` 围栏、"提示词：" / "Prompt:" 这类前缀、外层引号，把多行压成一段。

实测同一条请求 + 去重后输出（截断在第一次复读处）：

> A medium shot of a red fox walking through tall, dry grass in a field, its fur a mix of orange and grey, the light is golden and warm, the background is blurred, the image has a soft focus and a natural, realistic look, with a shallow depth of field, the lighting is golden hour, the color palette is warm with earthy tones, the image has a cinematic quality, the fox is in profile, its tail is long and bushy, the grass is dry and golden, the fox's expression is alert.

用词偏套路，但描述对得上图。要更细的措辞就换 4B/8B 的 VL——选择逻辑仍沿用 `ReferenceCaptioner.visionModel`（装得下的最小 VL，2B 最快）。

测试：新增 `ImagePromptReaderTests` 14 条（围栏/前缀/引号剥离、多行压一段、复读截断、短句真重复不误杀、1400 上限、系统提示词措辞、侧车往返、缺文件、旧侧车缺字段）。全量 `716 tests / 23 skipped / 0 failures`；`zh.json` 补到 2266 条，`check-translations.py` 通过。已打包安装到 `/Applications/ToshLLM.app` 并启动确认不崩。

**已知无关抖动**：`MCPStdioTransportTests.testAnswersRacingTheirDeadlinesResolveEachRequestOnce` 在全量跑时偶发失败（"answers and deadlines did not both occur"），单独跑该类必过，与本次改动无关。

## 七十九、「自动拆段」开关：长度不再被这张卡硬性改写

用户提的：现在是强制分段，能不能加个选择，直接 90 / 124 帧一次跑，别人更好的机器就不用拆。

事实先摆清：`VideoGenLimits.frameCeiling` 只在 `vramGB < 24` 时返回 22（且仅对 H3），24 GB 以上的卡本来就返回 `Int.max`——**别人的机器原本就不拆**。22 帧这个数是第三节/第三十节在**这张 16 GB A 卡 16 GB** 上量出来的：39 帧出紫噪点、56 帧第 2 步 Metal 看门狗超时，`h3StreamingThreshold = 22` 也是同一批数据。所以缺的不是"更高上限"，而是**把这条机器经验变成可关的默认**。

**改法**

- 新设置 `SettingsKeys.videoAutoSplit`（默认 `true`，即行为不变）。帧数那一行下面出现一个开关「放不进一段的长度自动拆成多段」，只在 `frameCeiling < 最大预设` 时出现（24 GB 以上的卡、Wan 都不显示）。
- 关掉时：
  - 帧数直接落到所选值（90 / 124 都行），`segments` 归 1；
  - `request` 用 `VideoGenLimits.runFrames(frames:ceiling:autoSplit:)` 取本次真正交给引擎的帧数，关了就原样传，不再 `min(frames, ceiling)`；
  - 单段长片时「时长（段数）」选择器置灰——否则会出现"一段 124 帧 × 5 段"这种自相矛盾的请求，`VideoGenLimits.isSingleLongRun` 也会把请求里的 `segments` 压回 1；
  - 帧数超过上限时下面出现橙字：*一次跑 N 帧（X 秒）已超过这张卡实测的上限（22 帧）：可能出噪点或触发 GPU 看门狗超时。24 GB 及以上的卡没有这个限制。*
- 重新打开开关时，`clampFramesToCard()` 会把当前帧数按「拆段」重算；如果之前是单段长片，则把用户当时要的长度还回帧数框（`framesAsked`）。
- 帧数下拉里的 39/56/73/90/107/124 不再按 `canStackSegments` 置灰（关掉拆段时它们都是合法的一次性长度）。

**没做的事**：没有真去跑一次 90 帧单段来"验证"。第三十节已经实测过 39/56/90 帧在这张卡上的结局，再花四十分钟复现一次已知的噪点没有意义；开关的价值在于是给**能用的人**用的，同时不谎称这张卡也能。

测试：`VideoGenTests` 新增 4 条（24 GB 以上两种设置都给全长、上限内不动、超上限分别拆到 22 或原样给 124、90 帧两种设置）。全量 `720 tests / 23 skipped / 0 failures`；`zh.json` 2269 条，`check-translations.py` 通过。已打包安装到 `/Applications/ToshLLM.app`（08:50 的包）并启动确认。

## 八十、分段接缝"对不齐"：第一段的开口静帧被当成最后一帧拼进去了

用户说：现在分段对不齐，上一段的画面又出现了。

**先量，再改**。拿 12-12 08:21 那次五段跑的现场（`~/toshllm/video/toshllm_2026-12-12_08.21.33_fa9b`）逐帧算平均像素差，正常相邻帧是 1.7 上下，到了第一个接缝：

| 比较 | 平均差 |
|---|---|
| `seg_01/frame_020` → `frame_021` | 1.68 |
| `seg_02/frame_000` → `frame_001` | 1.75 |
| `seg_01/frame_021` → `seg_02/frame_000` | 11.84（同一瞬间重绘，偏亮 2.3） |
| 拼接结果 `frame_022` → `seg_01/input_init_864x480.png` | **3.95** |

最后一行是判决：拼好的第 22 帧，跟"第一段的开场静帧"几乎一模一样。因为 `input_init_864x480.png` 也是个 PNG，名字以 `i` 开头排在 `frame_*` 之后，`pngs(in:)` 直接把它当成第 23 帧收进去，于是 `seg_01` 的帧列表变成 22 帧 + 开场图，`fuse` 的 `dropLast(4)` 恰好把真帧 19/20/21 让开，最后一格 blend 变成了 **80% 开场静帧 + 20% 第二段第 3 帧**。结果：正片跑到 1 秒处突然闪回影片第一帧。同一次运行的总帧数也是 95 而不是应有的 94，正好多这一张。

`rebuildStitch`（续渲）和 `ref2vaContinuity`（续段的 `<Picture N>` 参考）走的是同一个 `pngs(in:)`，所以续渲的 Ref2VA 会把"开场静帧"当成上一段的最后一帧去续——续得越久越偏。

**改法**

- `VideoGenerator.isFrameName(_:)`：只认 `frame_` + 纯数字 + `.png`（3~6 位，`%03d` 过 999 会变宽）。
- `pngs(in:)` 改用它过滤；`finish` 里读段目录、历史扫描 `GeneratedVideo` 的帧列表也换成同一判据——三处原先各自写 `pathExtension == "png"`，现在是一处。
- 引擎仍在段目录里留 `input_init_864x480.png`（复现、续渲都要它），只是不再被当帧。

**还有更重的一半**：`finish` 里 `urls.last` 同时是**下一段的 `-i` 种子**。于是第二段不是从第一段的末帧画的，是从**影片第一帧**画的。实测（同一批文件，平均像素差）：

| 比较 | 平均差 |
|---|---|
| `seg_02/frame_000` → `seg_01/frame_000`（片头） | **1.42** |
| `seg_01/frame_000`（片头） → `seg_01/frame_021`（真末帧） | 11.63 |
| `seg_03/frame_000` → `seg_02/frame_021` | 正常续接 |

也就是说第二段把整条片子**从头重演了一遍**：机位、人物的走位都回到第一帧，只是在 22 帧里走得稍远一点（第 10 帧差到 8.75）。到第一个接缝，观众看到的是"上一段的画面又从头放了一遍"。第三段往后没有再犯，因为只有 `seg_01` 目录里有那张辅助图——错在第一段，一路错到第一次接缝。

这解释了为什么用户描述的是"上一段的视频啊"，而不是"闪一下"：画面上确实是一段重播。

**验证（真跑，512×288 / 22 帧 / 8 步 / seed 777-778，`/tmp/seamtest`）**：第一段用原始首帧播种，第二段改用第一段 `frame_021` 播种。平均像素差：

| 比较 | 平均差 | 含义 |
|---|---|---|
| `a/frame_020` → `a/frame_021` | 1.16 | 段内正常步进 |
| `b/frame_000` → `b/frame_001` | 1.21 | 段内正常步进 |
| **`a/frame_021` → `b/frame_000`** | **2.99** | 接缝只有约 2.5 个正常步进 |
| `a/frame_000`（片头）→ `b/frame_000` | 8.96 | 早已不是片头 |

结论：引擎确实把第 0 帧钉在 `-i` 上，重绘噪声只有 3.0 左右，4 帧交叉溶解足以吞掉；之前测到的 11.84 **不是**重绘噪声，就是"拿片头当种子"造成的画面内容差。此前的判断在这一点上是错的，这里改正。

**顺带否掉的方案**：曾打算按上一段末帧给下一段做逐通道电平匹配。在 12-12 那批错误帧上算过：纯增益 11.84 → 11.86，均值+标准差仿射 → 11.45，平移 ±1/±2 像素在 11.5~12.2。当时把它当成"压不下去的重绘噪声"，现在看那批帧本身是错的，所以这组数据的结论不成立——但也正因为种子修对了，接缝已经只有 3.0，用不上调色。不做。

测试：`VideoGenTests` 新增 3 条（`input_init`/`ref1`/`end` 不算帧、续渲取的是真末帧、名字严格匹配 + 10 段 22 帧的接缝长度只吃 `9 × k`）。全量 `723 tests / 23 skipped / 0 failures`；`zh.json` 无新增文案（2269 条不变），`check-translations.py` 通过。已打包（09:13）安装到 `/Applications/ToshLLM.app` 并启动确认。

## 八十一、把攒下的改动收成 0.89.2（本地，未推送）

自 0.89.1 起本分支攒了五笔：视频页生成首帧、图片侧车与「重用提示词」修复、看图写提示词、视频帧数「自动拆段」开关、分段接缝把开场静帧当末帧。按用户「继续」推进到打包。

- `make-app.sh` 不带 `TOSH_NO_BUMP=1` 跑了一次：`VERSION` 0.89.1 → **0.89.2**，`Sources/App/AboutTab.swift` 的 `static let version` 同步（脚本里 `sed` 改的），`dist/ToshLLM.app` 重新出包，已 rsync 到 `/Applications/ToshLLM.app`，`CFBundleShortVersionString = 0.89.2`，启动确认不崩。
- `CHANGELOG.md` 顶部补了 `## [Unreleased]`，按上游英文体例写这批改动（Added 三条、Fixed 两条，接缝那条带 2.99 的实测数）。**没有**手动把它改成 `## [0.89.2]` —— 那一步是 `scripts/release.sh` 的活（它负责盖章日期、提交、打 tag、推 `origin main`）。
- `README.md` 里的下载文件名仍是 0.89.1：DMG 还没打，改了会指向不存在的文件。
- **没有** `git tag`、**没有** `git push`。本仓库 `origin` 指向上游 `engeldlgado/toshllm`，`local` 才是 `Simonoonn/toshllm-metal`；发布要推哪个远端、发不发，等用户明确。

## 八十二、124 帧单段跑通了：22 帧的上限该跟着流式走

用户反馈：刚生成了一条 124 帧的，也成功了。核实现场 `~/toshllm/video/toshllm_2026-12-12_10.49.08_650f`：

- `run.json`：`frameCount 124`、`width 864`、`height 480`、`steps 8`、`totalSeconds 1300`，**没有 `segments` 字段**，目录里也没有 `seg_*` —— 是真·单段一次跑完。
- 目录里 124 张 `frame_*.png` + `audio.wav` + `input_init_864x480.png`。注意最后那张：单段时 `root` 就是 `runDir`，老代码会把这张辅助图当成第 125 帧进历史；第八十节的判据在这里也生效了。
- 日志：`sampling completed, taking 1089.35s`、`decode_first_stage completed, taking 174.45s`，全程零 error、零 watchdog、零 retry；只有两条 `n_cb = 32, using n_cb > 2 is not recommended` 的老警告。
- 画面：抽样第 0/20/38/39/40/55/56/57/80/100/120/123 帧，通道均值与标准差一路平稳（R 152~157、G 169~173、B 175~180，sd 稳定），紫噪点判据（R、B 都 >140 且 G 低 40 以上）占 **0.0%**。第二十七、三十节记录的"39 帧全紫、56 帧第 2 步看门狗"在这一组配置下没有复现。

**为什么以前炸、这次不炸**：22 恰好既是"单段上限"又是"开始流式"的阈值（`h3StreamingThreshold = 22`）。过 22 帧权重就搬到内存、`--offload-to-cpu` 上，图被切成更小的 command buffer，长序列 latent 反而算得对。以前那些 39/56 帧的失败是在**常驻权重**那条路上测的，于是被误记成"这张卡的上限"。

**改法**

- 新增 `VideoGenLimits.h3StreamedFrames = 124`：16 GB 上实测能跑完的最长单段。
- `frameCeiling(for:vramGB:)`：H3 在 `vramGB >= 16 && < 24` 时返回 124，仍小于 16 GB 的卡返回 22（没有实测数据，不猜）。24 GB 以上照旧 `Int.max`。
- `defaultFrames`：默认帧数不跟着上限走。H3 在 <24 GB 的卡上照旧开 22——上限是"能装多少"，默认是"你愿意等多久"，一次 124 帧是 21.7 分钟。24 GB 以上仍给满格（124）。
- 连带效果：16 GB 上「自动拆段」开关不再出现（`frameCeiling` 已经不小于最大预设，没有需要拆的长度）；帧数下拉里 39/56/73/90/107/124 也不再置灰。橙色超限提示只在真的超过 124 时出现。

测试：`testH3FrameCeilingKeepsTheWatchdogHappyOn16GB` 改成断言 16 GB→124、12 GB→22、默认帧数两者都是 22，24 GB 仍是满格。全量 `723 tests / 23 skipped / 0 failures`。

**没做的事**：12~16 GB 之间的卡（比如 12 GB 的 6700 XT）没有实测，仍按 22 处理；这属于保守，不是结论。

## 八十三、聊天报 `unknown pre-tokenizer type: 'qwen4'`：引擎的预分词器表缺一个键

用户报聊天报错 `HTTP 500: model name=qwen4-35b-a3b-q4-k-m failed to load`，并指出原版（上游）没有这个错。

**日志** `~/Library/Application Support/ToshLLM/logs/server-2026-12-12_14-56-26.log`：router 模式按需拉起子实例，子实例倒在

```
llama_model_load: error loading model: error loading model vocabulary: unknown pre-tokenizer type: 'qwen4'
llama_model_load_from_file_impl: failed to load model
```

**根因**：模型文件 `~/toshllm/models/Qwen4-35B-A3B-Q4_K_M.gguf`（36 GB，12-10 下载）的元数据是 `general.architecture = qwen4exp`、`tokenizer.ggml.pre = qwen4`。本机引擎 0.88.0 认得 qwen4exp 这套结构（`vendor/llama.cpp/src/models/qwen4exp.cpp` 在），但 `llama-vocab.cpp` 里的预分词器对照表没有 `"qwen4"` 这个键，于是词表加载抛异常、子进程退出、router 把退出码 1 翻成 500。

**上游的写法**（`ggml-org/llama.cpp` master，`llama-vocab.cpp` 约 2613 行）：

```cpp
} else if (tokenizer_pre == "qwen4") {
    pre_type = LLAMA_VOCAB_PRE_TYPE_QWEN35;
    ignore_merges = true;
    clean_spaces = false;
}
```

即切分走 Qwen3.5 那套正则，另加 `ignore_merges`（这份词表没带可用的 merge 表）。本地 vendor 停在 11-13 那份，缺这几行。

**改法**：照上游同样四行补进 vendor，落成补丁 `patches/llama/model/0089-qwen4-pre-tokenizer.patch`（编号接 0088，单独一个，方便日后回退或折进 model 系列）。`./scripts/llama-incremental-build.sh` 增量编 `llama-server`，`TOSH_NO_BUMP=1 ./make-app.sh` 重新打包，rsync 装到 `/Applications`。

**验证**

- 新引擎单独加载该 GGUF：`model loaded`，不再报 pre-tokenizer。
- `/tokenize` 送「你好，世界！Hello world, 2026.」→ 13 个 token，中文按 2 字一组合并，切分正常。
- 端到端 `POST /v1/chat/completions`（model `qwen4-35b-a3b-q4-k-m`，max_tokens 16）→ 200，正常回来 `reasoning_content`，`system_fingerprint` 已是 `b12359-b1b770d90`。
- `/Applications/ToshLLM.app/Contents/Resources/bin/llama-server` 里 `strings | grep -x qwen4` 有命中。

**没做的**：没有把 vendor 整体抬到新提交（那会牵动 `patches/llama/` 一百多个补丁的重放），只补这一个键；Qwen4 的视觉能力（mmproj `mmproj-Qwen4-35B-A3B-BF16.gguf`，902 MB）没有单独验，走的是同一套 mtmd 路径。

**更正（同日）**：这个补丁是多余的，已删除。`scripts/build-engines.sh` 的 `LLAMA_COMMIT` 已经钉到 `309dc3403`（12-07），那份源码在 `src/llama-vocab.cpp:2586` 里本来就有 `tokenizer_pre == "qwen4"` 分支——上游 0.89.0 的提交 `b4830a68`「engine: move the llama.cpp pin to 309dc3403, which brings Qwen 4」就是干这件事的。真正的问题是**本机 vendor 工作树停在 `b1b770d9`（11-13）**，比自己的 pin 还旧，`build-static/bin` 里的引擎是那份旧源码编的，所以缺这个键。`./scripts/check-patch-series.sh 309dc34` 复核：84 条干净、0089-qwen4 有 1 个 hunk 被拒（上下文在 pin 上已经是 qwen4 分支了），另外 0089 这个号 `server/0089-server-mmproj-cpu-demotion.patch` 已经在用，违反了"编号不复用"的约定。正确修法是让 vendor 回到 pin 重新编引擎，补丁序列一条都不加。

## 八十四、同步上游 0.89.0：本地 100 个提交重放到 309dc34 之后

用户拍板：上游 0.89 本来就支持 Qwen4，不要再自己补补丁，直接同步过来再改。

**做法**：`./scripts/sync-upstream.sh`（先把 916 个本地提交导出成 `backups/local-20261212-1803/` 的 patch 序列 + 打 `backup/pre-sync-20261212-1803` tag），然后 `git rebase origin/main`。git 自己跳过上游已有的 cherry-pick，实际只重放 **100 个**提交；`rerere` 把同名冲突（`VERSION`、`AboutTab.swift`、`zh.json` 等）的旧解法自动套用，一路做到 `ahead 100 / behind 0`。

**过程中修的脚本 bug**：`sync-upstream.sh` 那行 `echo "备份：$BACKUP（…）"` 里全角括号紧贴变量名，zsh 把 `（` 当成变量名的一部分，`set -u` 下直接 `BACKUP（: unbound variable`，备份做完就中断。改成 `${BACKUP}（`。

**同步后核对**：

- 共同祖先从 8-12 的 `a9055472` 前移到上游 `b9fa7712 release: 0.89.0`（12-07）；`git rev-list --count HEAD..origin/main` = 0。
- `VERSION` 0.89.2、`AboutTab.swift` 的 `static let version` 都是 0.89.2（本地号压在上游 0.89.0 之上）。
- 本地功能逐项 grep 还在：`ImageSidecar`、`ImagePromptReader`、`FirstFrameSheet`、`videoAutoSplit`、`seamOverlap`、`h3StreamedFrames`、`isFrameName`；`Assets/lang/zh.json` 2269 条；`patches/llama` 补丁序列 84 条未动，`LLAMA_COMMIT` 仍是 `309dc3403`。
- `swift build` 40 秒通过；`./scripts/test.sh` 723 tests / 23 skipped / 0 failures。
- `TOSH_NO_BUMP=1 ./make-app.sh` 重新打包并 rsync 到 `/Applications`，启动后 `health=200`。

**Qwen4 验证**：`POST /v1/chat/completions`（`qwen4-35b-a3b-q4-k-m`）模型加载成功，日志 `[57789] 1.47.604.297 I srv server_run_i: model loaded`，`system_fingerprint` 是 `b13071-309dc…`，即钉住的 `309dc3403` 引擎。**不用打任何补丁**——之前那条 `0089-qwen4-pre-tokenizer` 已作废删除。

**上游这一版带进来的**：`engine: move the llama.cpp pin to 309dc3403, which brings Qwen 4`（84 条补丁重排）、Qwen4 的 Dynamic MoE / classic split 速度、MoE 层切分按首个含专家的层测量、循环 MoE 模型的显存估算按文件里的块数算、chat 的上下文计量与错误横幅修复（#197 #204 #211 #219 等）。

**遗留**：本机没有 Metal Toolchain，`build-engines.sh` 走的是「embedded source only」，`kernels/` 里的预编译 metallib 还是 11-22 那份，与现在的源码不匹配，所以每个模型子进程启动要多花约 75 秒现场编译。要根治得 `xcodebuild -downloadComponent MetalToolchain` 后重跑 `build-engines.sh`。

**遗留已解决（同日）**：Metal Toolchain 其实已经在 `~/Library/Developer/DVTDownloads/MetalToolchain/` 挂着了（`xcrun -f metal` 与 `xcrun -f metallib` 都能定位），先前那句 `Metal compiler unavailable` 是首次构建时组件还没下全。重跑 `SKIP_WHISPER=1 SKIP_IMAGE=1 ./scripts/build-engines.sh`，输出 `Metal compiler available — will precompile default.metallib`、`precompiled 46 metal libraries ( 48M)`，`build-static/bin/kernels/` 里 46 个 metallib + `fingerprint` 与当前源码的 sha256 对上。`make-app.sh` 把 `kernels/` 一起拷进 `Contents/Resources/bin/`（46 个文件），重装后日志里不再有 `precompiled 'fa' was built from other sources, compiling the embedded ones`。

实测：重启应用后第一次请求 Qwen4，**22 秒**返回（之前冷启动要 5 分钟以上，光 shader 现场编译就 75 秒），日志 `[59822] 0.20.269.505 I srv server_run_i: model loaded`。

---

## 八十五、发布出去的东西不带构建机的痕迹

发布前的检查发现三类内容会跟着 DMG 一起出去：

- **引擎二进制的编译期路径。** llama.cpp 与 stable-diffusion.cpp 用 `__FILE__` 记录源码路径，`grep` 出约 1400 处本机绝对路径，其中带用户名与项目目录结构。
- **Swift 侧一处 `#filePath`。** `ModelBrandIcon` 为了在开发时不打包也能读到 `Assets/model-icons`，用了 `#filePath` 拼路径，Release 构建也把这行字符串留在了二进制里。
- **文案里的具体机型。** README 的硬件表、英文摘要、`Docs.swift` 的中英西三份说明都写了具体 CPU 与显卡型号。

处理方式：

- `#filePath` 那段用 `#if DEBUG` 包起来，Release 只走 `Bundle.main`。
- `build-engines.sh` 加了 `-ffile-prefix-map=$ROOT=/src`，之后重新构建的引擎不再带本机路径。
- 已构建的引擎不能靠 `strip` 去掉这些字符串（`strip -S` 之后数量不变），所以加了 `scripts/scrub-build-paths.sh`：在应用包里做**等长替换**，把构建机上的仓库绝对路径换成同长度的中性前缀，把家目录路径换成 `/build/build`，改完重新 ad-hoc 签名。等长是关键——文件大小和偏移都不变，Mach-O 结构安全。
- `publish-fork.sh` 在 `make-app.sh` 与 `make-dmg.sh` 之间插入这段擦除，以后每次发版自动生效。
- README 的硬件表改成「一台 AMD 平台的黑苹果主机 + 16 GB A 卡 + 32 GB 内存」这种粒度，`Docs.swift` 的 `Ryzen 5 3600 + RX 6800` 改成 `a 16 GB AMD GPU`，源码与测试注释里的 `RX 6800` 统一改成 `16 GB A 卡`。

实测：旧包擦除后按家目录路径 grep 命中 0 个文件，`codesign -v` 通过，共擦掉 1397 处路径字符串。

**保留项**：`Simonoonn` 与仓库名 `toshllm-metal` 是 GitHub 上的公开身份，About 卡片和「检查更新」的 API 都要用，没有改。

---

## 八十六、聊天又把「上下文只容纳 2048」当成了显卡极限

现象：Qwen4 聊天报「该请求需要 3929 个 token，但上下文只能容纳 2048」。设置里的上下文是 16384，而且没手动改过。

原因在路由器预设的生成：`routerPresetINI` 给每个模型写 `ctx-size` 前会调 `routerCtx`，那里按「模型文件大小 × 0.45」估常驻显存，只要 `权重 + 0.9 GB + KV` 超过显卡预算，就把上下文反复减半，减到 2048 为止。Qwen4-35B-A3B 是 33.6 GB 的文件，0.45 折＝15 GB，加上计算缓冲直接超预算，于是上下文被压到下限 2048。

实测证明这个估法是错的：这台 16 GB 卡上直接跑 `--ctx-size 16384`、`-n-cpu-moe 16`，模型正常加载并服务——3402 token 的请求 33.7 秒返回，14322 token 的请求 120.9 秒返回，没有 OOM，也没有驱动卡死。原因是 Metal 在 AMD 上会把超出显存的权重压到系统内存里，文件大小不等于显存占用。用 GGUF 权重表算过：专家 18.7 GB、注意力与嵌入 14.9 GB、41 层，`ncmoe 16` 时名义常驻 26 GB，实际照样跑得动——所以「权重是否装得下」根本不该参与上下文裁剪。

改法：`routerCtx` 不再计权重，只看 KV 缓存本身是否超过显卡预算的 45%，超了才减半。这条保护原本要防的是多头模型（llama-2 一类，KV 是 GQA 的八倍，16k 能吃掉大半显存并拖死驱动），保留它，但不再让权重把它误触发。

验证：重启应用后预设里 `ctx-size = 16384`，3440 token 的上下文请求正常。

---

## 八十七、CI 不再发 DMG；Krea 2 在界面上标明只做文生图

问题一：每次推 tag，CI 的 release 任务都会另外打一份 `ToshLLM-v<版本>.dmg`（以及 `-noavx2` 那份）传上来，和本地发布脚本上传的 `ToshLLM-<版本>-x86_64.dmg` 重复；它还会把 release 正文换成 CHANGELOG 里那一段，覆盖手写的发版说明。

改法：`.github/workflows/build.yml` 删掉「Package DMG」与「Sign and notarize DMG」两步，构建产物只保留引擎 zip（`engine-<variant>` artifact）；release 任务只下载引擎 zip、只算 zip 的校验和、只上传引擎 zip 与 `checksums.txt`，不再写 `body_path`，也不再生成 release notes。DMG 与正文统一由 `scripts/publish-fork.sh` 负责。

问题二：Krea 2 没有编辑通道（`maxReferenceImages` 为 0），界面直接把参考图分区整块藏掉，看起来像功能缺失。改法：`ImageGenTab.referenceFold` 在 `maxReferenceImages == 0` 时显示一行说明「这个模型只做文生图，不接受参考图。」，英文原文进模板，中文进 `Assets/lang/zh.json`。

---

## 八十八、视频预览听不到 H3 的声音

现象：H3 生成的片段导出成 mp4 有声音，但在应用里预览时全程静音。

原因：预览不是播放 mp4，而是按帧贴图的实现——`VideoPlaybackView` 用 `playhead` 加一个 60 Hz 的计时循环逐帧显示 `frame_000.png…`，从来不碰引擎写出的 `audio.wav`；那颗喇叭按钮只是把 wav 交给系统播放器单独打开，和画面不同步。

改法：预览在有音轨时改用音频时钟。`AVAudioPlayer` 播放根目录的 `audio.wav`，`playhead` 直接由 `currentTime × fps` 反推，画面跟着采样位置走；播放/暂停、拖动进度条都与音频对齐（拖动结束时把 `currentTime` 设到对应位置），播完自动回到 0 循环。没有音轨的模型（Wan）仍走原来的计时循环。喇叭按钮改成静音开关，中文文案「静音 / 打开声音」。

副作用：H3 的分段拼接片段若音频被 `VideoAudio.stitch` 判定失败，`audioURL` 为 nil，预览依旧无声，这种情况日志里会写 `audio: could not join the segment soundtracks`。

---

## 八十九、修正 Krea 2 那句说明

第八十七节里写的「这个模型只做文生图」不准确：Krea 2 支持图生图（`-i` 初始图 + `--strength`），只是没有参考图通道（多图编辑）。

实测：`sd-cli master-920-2f88688`，Krea 2 Turbo Q4 + Wan 2.1 VAE + Qwen3-VL 4B，`-i` + `--strength 0.6`、768×432、6 步，46 秒出图，编解码无报错。

文案改为「这个模型不支持参考图（多图编辑），可以直接用下面的图生图。」，中文进 `zh.json`。

发布状态：这一版只本地打包安装供测试，未上传 DMG。

---

## 九十、生图加高清二采、采样器/调度器可改、参考图行布局、视频无声标注

**高清二采**：受 Comfy 的 Krea2 高清流启发（1 MP 首采 → latent ×1.5 → 低强度重采样）。`ImageGenerator.generate` 新增 `refine`：先在目标尺寸的 2/3（8 的倍数、最低 512）出图，成功后自动用同一模型、同一提示词、`-i` 首采图、`strength 0.45`、同样步数放大精修到目标尺寸；首采文件在精修成功后删除。二次运行走 `internalRun` 跳过 `isBusy` 守卫，`onFinish` 只在最终结束时回调一次。文生图限定（有初始图或参考图时不启用）。

**采样器/调度器**：实例配置加 `sampler`、`scheduler`，默认 `auto`（沿用模型自带的 `--sampling-method`）。非 auto 时替换 `extraArgs` 里已有的同名参数，没有就追加；可选值为引擎真实支持的 `euler / euler_a / dpm++2m` 与 `simple / beta / karras / exponential`。二次精修沿用同一组设置。

**参考图行布局**：文件名随栏宽收缩（`frame(maxWidth: .infinity)` + `lineLimit(1)` + 中段截断），`<imageN>` 与计数固定宽度，删除按钮固定在最右，行不再把右侧文字挤出栏外。

**视频无声标注**：预览在无 `audio.wav` 且模型名不含 H3 时显示「这个模型不出音频，导出的片子是无声的。」

**参考图文案**：改为「参考图需要 Krea 2 的编辑 LoRA；没有的话请用下面的图生图。」——引擎支持 `-r`（自动选 `krea2_ostris_edit` 预设），但基础权重跑出来是彩色噪点，必须有编辑 LoRA。

实测：首采 768×432/5 步 → 精修 1152×648，两次都正常保存；723 测试通过。当前只本地打包安装，未发布。

---

## 九十一、Krea 2 的参考图入口：装编辑 LoRA 后开放，最多 3 张

第八十七、八十九节都说 Krea 2 不能参考图，只说对一半：引擎支持（自动选 `krea2_ostris_edit` 预设），但基础权重跑出来是彩色噪点，必须配编辑 LoRA。

改法（不内置下载源，LoRA 由用户自备）：

- `ImageGenModel` 新增 `referencesWithEditLoRA`（Krea 2 两个条目均为 3）和 `editLoRAPreset`（`krea2_ostris_edit`）。
- 实例配置新增 `editLoRAPath`。参考图分区在 Krea 2 这类模型上先显示「编辑 LoRA」一行，选择 `.safetensors/.gguf/.ckpt` 后参考图数从 0 变成 3；清空 LoRA 同时清空参考图。LoRA 文件不复制，原位使用（避免几百 MB 重复）。
- 生成时：`--lora-model-dir` 指向 LoRA 所在目录，提示词尾部追加 `<lora:文件名:0.85>`；有参考图时 `--ref-image-args` 里加上 `preset=krea2_ostris_edit`。二采沿用同一 LoRA 与预设。
- 不支持参考图的模型仍显示「这个模型不接受参考图，请用下面的图生图。」

未验证部分：手头没有 Krea 2 编辑 LoRA，端到端还没实测；参数拼装与界面状态已编译通过、723 测试通过。

## 九十二、Krea 2 编辑 LoRA 的下载源与预设自动匹配

HuggingFace 直连不通，`https://hf-mirror.com` 可用。两个 LoRA 下载到 `models/imagen/lora/`：

- `krea2_style_reference.safetensors`（457 MB，ostris/krea2_turbo_style_reference）：风格参考，配 `krea2_ostris_edit` 预设。
- `krea2_identity_edit_v2_r64.safetensors`（457 MB，conradlocke/krea2-identity-edit）：人物/主体保持，配 `krea2_edit` 预设。

两者在 Krea 2 Turbo Q4 + Qwen3VL-4B（`--llm`）+ Wan2.1 VAE 上实测可出正常画面（此前基础权重 + 参考图出彩色噪点的问题消失），LoRA 张量分别应用 512 / 768 个。

预设按文件名自动选：`ImageGenModel.editPreset(forLoRA:fallback:)`，文件名含 `identity` 或 `general_edit` 用 `krea2_edit`，其余用模型默认的 `krea2_ostris_edit`。用户只需选文件，不必知道 LoRA 是哪一家的。

踩坑：手写命令行试用时把文本编码器传成 `--clip_l`，引擎报 `Conditioner model tensor ... not in model metadata`、`model metadata validation failed`；Krea 2 的 Qwen3VL 必须走 `--llm`（应用本来就这么传，只是手工复现时踩到）。

## 九十三、生图页新增「风格 LoRA」

之前只有一个「编辑 LoRA」入口，那是给参考图用的；普通风格 LoRA（动漫扁平、亚洲人像、奇幻现实这类）没有地方选。

- 实例配置新增 `styleLoRAPath` 与 `styleLoRAWeight`（默认 1.0）。生图参数新增 `styleLoRA`/`styleWeight`，与编辑 LoRA 独立，两个可同时用。
- 界面在「调度器」下方、「高清二采」上方加一行「风格 LoRA」：下拉直接从 `models/imagen/lora/` 列文件（选「无」清空，「选择其他文件…」走文件面板），选中后出现 ×0.10–2.00 的权重步进器。
- 生成时把 `<lora:文件名:权重>` 追加到提示词尾部；两个 LoRA 在同一目录时只传一次 `--lora-model-dir`（顺手修了原来按 flag 数组判重的写法，同目录会重复传两遍）。高清二采第二次沿用同一 LoRA 与权重。
- 实测三个 Krea 2 风格 LoRA（Anime_Flat 512 张张量、asia_cosplay 512、FantasyRealism 696/792，后者是 kohya 格式，部分 txtfusion 张量引擎没用上但能出图）。同一提示词同种子下，Anime_Flat 在 0.85 几乎看不出、1.5 才明显；这类 LoRA 建议 1.2–1.5。

## 九十四、尺寸静默回退修掉、风格 LoRA 改下拉、二采强度与说明

**尺寸静默回退（真 bug）**：`clampBaseSize()` 原来在模型/GPU 一变动时把不在「按显存估算筛过的列表」里的尺寸直接改成列表最大值。选了 1920 会静默变 1024，用户只能看到结果图变小、不知道原因。

- `ImageGenLimits.sizeCandidates` / `sizeList(maxLongEdge:)` 成为「模型能出的尺寸全集」，尺寸下拉按它列，最多再加一档超出显存的；`sizeFits(_:)` 逐项判断，撑不住的那档显示「1920 px · 显存不足」。
- `clampBaseSize()` 只在当前值确实不在列表时回退，且回退到「卡真能撑住的最大尺寸」，不再回退到超限档。

这张 16 GB 卡实测 Krea 2 Turbo Q4 的天花板：1280×720 能跑（68 s），1280×1280 采样失败（25 s 报错），1536×864 采样过了但 VAE 解码失败（112 s），1920×1088 立即采样失败。所以方形封顶 1024、16:9 到 1280 是真的硬件上限，不是界面 bug——现在至少会写明。

**风格 LoRA 改下拉**：Menu 按钮换成 `Picker`（和其他行一致的菜单样式），右侧加一个文件夹按钮走文件面板；下拉列表过滤掉 `h3_*` 视频步数 LoRA，免得误选。行下方加一行说明：文件位置、权重建议 1.2–1.5（0.8 看不出来）、与编辑 LoRA 互不干扰。

**高清二采**：强度 0.45 → 0.30，构图更贴首采。实测 1024×576：单遍 66 s，两遍 29+29 s ≈ 58 s，质感略实；说明文字改成这两组实测数字，不再只说「更多细节」。

**采样器/调度器确认生效**：同提示词同种子 512×288，`euler+simple`、`euler_a+simple`、`euler+karras` 三张 MD5 全不同（b2da6810 / 5be50e85 / 4911a38b），参数确实传到了引擎。

## 九十五、LoRA 独立成折叠分区

风格 LoRA 和编辑 LoRA 原来一个在「渲染」里、一个在「参考图」里，位置分散，风格 LoRA 那行还是右对齐的控件把说明文字挤掉。

- 新增 `loraFold`（`FoldSection`，图标 puzzlepiece.extension），放在「尺寸」和「渲染」之间，默认折叠，展开状态存在 `imagenFoldLoRA`。
- 分区标题右侧回显当前状态：「风格：xxx ×1.30 · 编辑：yyy」，没选就是「风格：无」。
- 分区里两行都是上下结构：标题、控件、说明各占一行，不再横向挤压。
- 「参考图」分区不再放编辑 LoRA 那一行，改成提示「参考图需要编辑 LoRA：在下面的 LoRA 分区里选一个」。

## 九十六、LoRA 没生效的真因：生成按钮自己拼了一份参数

用户报「加了风格 LoRA、权重 1.5，一点反应都没有」。查日志（`logs/imagegen-*.log` 里 `$ sd-cli` 那一行）确认：提示词尾部根本没有 `<lora:...>`。

原因不在拼标签的地方，而在**入口**。生图页有两个启动点：

- 排队调度 `ImageGenPool.pump()`：把 `styleLoRA`/`styleWeight`/`editLoRA`/`refine`/`sampler`/`scheduler` 全传了。
- 页脚的「生成」按钮（`ImageGenTab.generateButton`）：自己手写了一份 `generate(...)` 调用，只传了模型、提示词、尺寸、步数、种子、格式、卸载、GPU、参考图和快速模式——**采样器、调度器、两个 LoRA、高清二采全部漏掉**。

所以从按钮直接生成时，这四个设置在界面上有值、在引擎那边不存在。这也解释了「高清二采感觉不出来」：它同样没传。

修法是不再让调用点各自拼参数，抽一个唯一入口：

- `ImageGenPool.start(_ c:prompt:seed:initImage:)`：用一条 config 的全部字段调用 `generate`。
- `pump()` 和「生成」按钮都走它。以后再加设置只需要改 `start`，不会漏。

顺带修掉的三处：

- 删掉「渲染」分区里重复的 `styleLoRARow`（LoRA 分区已经有一份，界面上出现两行「风格 LoRA」）。
- 编辑 LoRA 改成下拉：`editLoRAFiles` 按文件名过滤 `identity`/`general_edit`/`style_reference`/`inpaint`/`_edit`，排除 `h3_*`，旁边保留文件夹按钮和清除按钮。
- LoRA 分区底部加一行等宽预览「提示词附加：<lora:...> <lora:...>」，跑之前就能看出到底下发什么；两个路径任一不存在直接 `MISSING_LORA` 失败，不再让引擎只 warn 然后当没选。
- 折叠区标题的「风格：xxx ×1.50」原来把 `%.2f` 直接漏在文案里（本地化字符串只替换了 `%@`），权重改成在代码里格式化后再拼。
- 补 zh.json 四条空翻译（风格 LoRA 说明、提示词附加、编辑 LoRA 说明等）。

实测（Q6 + 1024×1024 + 二采 + 风格 1.50 + 编辑 0.85）：首采 680×680，二采 1024×1024 带 `-i` 首采图，两遍命令行都带两个 `<lora:...>`，总耗时 95 s。

## 九十七、LoRA 只对 Krea 2 开放

Qwen-Image 2.1 上实测：同一提示词同种子，加 Krea 2 的 Anime_Flat 1.0 与不加几乎逐像素相同（差异只来自标签文本本身）。日志里引擎照常打印 `apply_loras completed, taking 0.05s`——它会把文件加载起来，但键名对不上 MMDiT 的层，一个张量也没绑上。

- `ImageGenModel` 新增 `supportsLoRA`（默认 false），只在 Krea 2 的两个条目上打开。
- `generate()` 里两个 LoRA 路径都先过这个开关：不支持的模型直接按空处理，连标签都不拼，避免把无效标签塞进提示词。
- 生图页 LoRA 分区按开关显示：不是 Krea 2 就整块不出现，也不再多写一句「此模型不支持」的解释。
- 风格 LoRA 列表排除编辑类的文件（identity / general_edit / style_reference / inpaint / _edit），这些只出现在编辑 LoRA 列表里；两个列表共用一份标记常量。

## 九十八、LoRA 标签在生成时后台拼上，提示词框不动

选 LoRA 不往提示词里写字：输入框里只有用户自己写的东西，标签在发起生成时由代码拼到命令行，跑完也不会留在框里。LoRA 分区里的那行等宽预览「提示词附加：<lora:…>」就是它实际发出去的样子。

- `ImageGen.prompt(_:applying:)`：拼标签前先找同名标签，用户手粘过一遍就替换权重，不会同一个 LoRA 发两遍；没有才追加到末尾。
- 删掉上一版的 `swapStyleTag` / `resyncStyleTagWeight` 和两个 `.onChange`，切换 LoRA、拖权重都只改配置，不改提示词。
- 触发词继续显示为一行提示「触发词：线条动漫。想让风格更明显就把它们写进提示词。」，由用户决定要不要写进正文——自动写入会改掉他写好的句子。
- 提示词里残留的 `<lora:…>`（上一版写进去的）在生成前会被 `strippingLoRATags` 整段去掉——标签归界面管，旧的留着会让已经切走的 LoRA 继续生效。
- 新增 `LoRATagPromptTests` 四个用例（追加、复用已有标签、清掉残留标签、空提示词），总测试 730 个 0 失败。


## 九十九、LoRA 到底绑上了没有，界面直接说

引擎实际会打一行 `(512 / 512) LoRA tensors have been applied`。现在读它：`ImageGenerator.loraBinding` 记下 `(applied, total)`，LoRA 分区在「提示词附加」下面回显「引擎绑定了这个 LoRA 的 512/512 层。」；如果是 `0/512` 就换成橙色警告「引擎一个层都没绑上这个 LoRA：它不是 Krea 2 的，选它不会有任何变化」。

这样「加了 LoRA 没反应」不用再翻日志猜三件事（有没有下发、文件在不在、层有没有对上），一眼能分开。

顺带核对过的几条，装新 LoRA 不会踩：

- 文件名带空格、中文都能加载，实测 `zz test space.safetensors` 也是 512/512。
- 扩展名 `.safetensors / .ckpt / .pt` 大小写都认。
- 从别处（下载目录）选中的 LoRA，生成时会把它的所在目录一起作为 `--lora-model-dir` 传给引擎，不会因为不在 `imagen/lora` 里就找不到。
- 路径不存在直接 `MISSING_LORA` 失败，不会出一张「像没选 LoRA」的图。
- Q4/Q6 量化底座两种都验过：`--lora-apply-mode auto` 走 runtime 模式，512 层照绑。

实测结论：这个 Anime_Flat 在 1.5 下确实生效（512/512，画面完全不同），但提示词里「浅景深半身肖像，柔和棚拍光」这类摄影词会把画面拉回写实；同样的种子换成「线条动漫，一个少女，窗边，白天」，1.5 出来就是干净的 2D 动漫。

## 一百、LoRA 是编辑还是风格，用户可以自己改

原来只靠文件名猜（identity / general_edit / style_reference / inpaint / _edit），名字里没这些词的编辑 LoRA 就永远进不了编辑列表。现在改成：文件名还当第一猜测，用户说了算。

- `ImageGenPool.guessedKind(forFileName:)`：原来的关键字判断，抽成纯函数，方便测试。
- `ImageGenPool.kind(ofLoRA:)`：先查 `models/imagen/lora/lora-kinds.json`（`{"文件名.safetensors": "edit"|"style"}`），没有才用名字猜。
- `setKind(_:forLoRA:)`：把决定写进那个 json，原子写，不动 LoRA 文件本身。
- 界面：风格行、编辑行各加一个 `arrow.left.arrow.right` 按钮，「标为编辑 LoRA」/「标为风格 LoRA」，一点就换列表并持久化；换的时候顺手清掉原列表里的选中，避免一个文件同时挂在两边。
- 为什么不读元数据分类：把两个编辑 LoRA 和三个风格 LoRA 的 safetensors 头都看了一遍，编辑族一个只写了 `rank`/`compressed_from`，另一个只有 ai-toolkit 的通用字段，和风格 LoRA 的元数据无法区分——文件本身确实没这个信息，只能靠人看一眼预览图。
- 测试新增 `LoRAKindTests` 两条（编辑类名字命中、风格类名字不误判），总计 732 个 0 失败。
