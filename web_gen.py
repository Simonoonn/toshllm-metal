"""ToshLLM 的 Wan 2.2 TI2V 5B 命令行外壳 (Gradio)。

配方与 app 内 VideoGen 保持一致：832x480 / 33 帧 / 30 步起步，VAE 分块解码，
不开 --vae-conv-direct（实测在 RX 6800 上慢 8-15 倍），T5 放 CPU 以腾出显存。

跑法：
    python3 web_gen.py        # 需要 pip install gradio
浏览器打开 http://127.0.0.1:7861
"""

import os
import shutil
import subprocess
import time

import gradio as gr

CLI = "/Applications/ToshLLM.app/Contents/Resources/bin-image/sd-cli"
MODELS = os.path.expanduser("~/models/imagen")
DIFFUSION = f"{MODELS}/wan2.2_ti2v_5B_fp16.safetensors"
VAE = f"{MODELS}/wan2.2_vae.safetensors"
T5XXL = f"{MODELS}/umt5-xxl-encoder-Q4_K_M.gguf"
OUT_ROOT = os.path.expanduser("~/Desktop/ToshLLM_videos")

# 16GB 卡上跑出来的可用配方；1280x704 在 6800 上每步约 24s。
SIZES = {
    "832x480 横屏（推荐）": (832, 480),
    "480x832 竖屏": (480, 832),
    "1280x704 横屏（慢，约 3 倍时间）": (1280, 704),
    "704x1280 竖屏（慢，约 3 倍时间）": (704, 1280),
}
FRAMES = [17, 33, 49]
NEGATIVE = "色调艳丽，过曝，静态，细节模糊不清"

# 与 app 相同的环境：AMD Metal 线程组、VAE 分块让出 CPU 的时间片等。
ENV = {
    **os.environ,
    "GGML_METAL_NCB": "32",
    "TOSH_FA_AMD": "1",
    "TOSH_VAE_TILE_YIELD_MS": "100",
    "TOSH_MM_WIDE_DISABLE": "1",
}


def build_command(prompt, size_label, frames, steps, seed, mode, image):
    width, height = SIZES[size_label]
    run_dir = os.path.join(OUT_ROOT, time.strftime("run_%Y%m%d_%H%M%S"))
    os.makedirs(run_dir, exist_ok=True)
    cmd = [
        CLI, "-M", "vid_gen",
        "--diffusion-model", DIFFUSION,
        "--vae", VAE,
        "--t5xxl", T5XXL,
        "-p", prompt,
        "-n", NEGATIVE,
        "--cfg-scale", "5.0",
        "--flow-shift", "5.0",
        "--sampling-method", "euler",
        "--scheduler", "smoothstep",
        "--steps", str(int(steps)),
        "-W", str(width),
        "-H", str(height),
        "--video-frames", str(int(frames)),
        "--fps", "24",
        "--seed", str(int(seed)),
        "--diffusion-fa",
        "--params-backend", "te=cpu",
        # 不做: --vae-conv-direct。它在 6800 上把解码拖慢 8-15 倍。
        "--vae-tiling",
        "--vae-tile-size", "256",
        "-o", os.path.join(run_dir, "frame_%03d.png"),
    ]
    if mode == "Image-to-Video" and image:
        cmd.extend(["-i", image])
    return cmd, run_dir


def to_mp4(run_dir, frames):
    """把 PNG 序列合成 mp4；没有 ffmpeg 就只留序列，并给出安装命令。"""
    ffmpeg = shutil.which("ffmpeg") or next(
        (p for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg") if os.path.exists(p)), None)
    if not ffmpeg:
        return None, "未找到 ffmpeg，已保留 PNG 序列。合成 mp4：brew install ffmpeg"
    mp4 = os.path.join(run_dir, "video.mp4")
    subprocess.run([
        ffmpeg, "-y", "-framerate", "24", "-i", os.path.join(run_dir, "frame_%03d.png"),
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18", mp4,
    ], capture_output=True)
    return (mp4 if os.path.exists(mp4) else None), ""


def generate_video(prompt, mode, image, size_label, frames, steps, seed):
    if not prompt.strip():
        yield "错误：请输入提示词。", None
        return
    if not os.path.exists(CLI):
        yield f"错误：找不到 sd-cli（{CLI}），请先安装 ToshLLM.app。", None
        return

    cmd, run_dir = build_command(prompt.strip(), size_label, frames, steps, seed, mode, image)
    log = ["$ " + " ".join(cmd), ""]
    yield "\n".join(log), None

    process = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, bufsize=1, env=ENV)
    for line in process.stdout:
        line = line.rstrip()
        if not line:
            continue
        log.append(line)
        # 只回传最后 200 行，长日志会把界面拖慢。
        yield "\n".join(log[-200:]), None
    process.wait()

    if process.returncode != 0:
        log.append(f"\n❌ 退出码 {process.returncode}。常见原因：显存不足或尺寸/帧数过大。")
        yield "\n".join(log[-200:]), None
        return

    saved = sorted(f for f in os.listdir(run_dir) if f.endswith(".png"))
    log.append(f"\n✅ {len(saved)} 帧已保存到 {run_dir}")
    mp4, note = to_mp4(run_dir, frames)
    if mp4:
        log.append(f"🎬 视频：{mp4}")
    elif note:
        log.append(note)
    yield "\n".join(log[-200:]), mp4


with gr.Blocks(title="ToshLLM Video Generator") as demo:
    gr.Markdown("# 🎬 ToshLLM · Wan 2.2 TI2V 5B")
    gr.Markdown("默认配方针对 16 GB 显卡（RX 6800）：832x480 / 33 帧 / 30 步。")

    with gr.Row():
        with gr.Column():
            prompt_input = gr.Textbox(label="提示词 (Prompt)", lines=3,
                                      placeholder="a cat walking in a garden, sunlight, gentle camera pan")
            with gr.Row():
                size_input = gr.Dropdown(list(SIZES), value="832x480 横屏（推荐）", label="分辨率")
                frames_input = gr.Dropdown(FRAMES, value=33, label="帧数（4n+1）")
            with gr.Row():
                steps_input = gr.Slider(4, 50, value=30, step=1, label="步数")
                seed_input = gr.Number(value=-1, precision=0, label="种子（-1 随机）")
            mode_selector = gr.Radio(choices=["Text-to-Video", "Image-to-Video"],
                                     value="Text-to-Video", label="生成模式")
            image_input = gr.Image(type="filepath", label="参考图（仅图生视频）")
            generate_btn = gr.Button("🚀 开始生成", variant="primary")
        with gr.Column():
            output_log = gr.Textbox(label="日志", lines=18, interactive=False)
            output_video = gr.Video(label="结果")

    generate_btn.click(fn=generate_video,
                       inputs=[prompt_input, mode_selector, image_input, size_input,
                               frames_input, steps_input, seed_input],
                       outputs=[output_log, output_video])


if __name__ == "__main__":
    demo.launch(server_name="127.0.0.1", server_port=7861)
