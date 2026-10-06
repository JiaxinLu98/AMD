# AMD (RX 9070 XT) 上要跑的实验

论文里 AMD 平台的所有数字都要重测。现在图里的 AMD 数据来自更早的代码（旧的候选配对方式）和更早的测法，和其他四个平台对不齐，`applications.tex` 里还挂着一条 TODO。

AMD 这台只跑浏览器（Chrome 在 Windows 上走 D3D12），不需要编译任何原生程序。

**2026-10-05 的测量结果见 [`results_rx9070.md`](results_rx9070.md)。**

## 0. 准备

```powershell
git clone <repo>
cd webgpu_library
npm install
powershell -ExecutionPolicy Bypass -File amd_upload\get_data_amd.ps1
```

`get_data_amd.ps1` 做三件事：

- 下载 ECLAT 的三个数据集到 `public/fimi/`（chess、kosarak 小，webdocs 压缩包约 300 MB，解开约 1.5 GB）。
- 把它们转成浏览器直接读的二进制 tidset（`scripts/convert_fimi_to_tidsets.js`，webdocs 要几分钟）。
- 生成微基准和融合实验用的排序数组到 `public/data/`（e6 给微基准，e2 给融合，合计约 4 GB，几分钟）。
  这一步会用 MSVC 编译 `scripts/create_data.cpp`，和其他平台用的是同一个程序、同一个随机种子，所以生成的文件和 RTX 3060 上用的**逐字节相同**。机器上没有 Visual Studio Build Tools 时会退回到 Node 生成器，分布一样但不是同一份数据，请告诉我一声。

只想先跑微基准的话：`-Ranges e6`，约 2 GB。已经存在的文件会跳过。

需要 Node 和 Chrome。Chrome 不在默认路径时，设环境变量 `CHROME` 指向 `chrome.exe`。

## 1. 微基准：交集 1M–128M（必做）

```powershell
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 micro
```

- **测的是什么：** 和 A100、RTX 3060、M5 Pro 完全相同的协议。每个尺寸先跑 1000 ms 无关的 GPU 负载预热，再 10 次预热加 100 次计时，一共 3 个进程。时间来自 timestamp query，只算 GPU 时间。
- **为什么要跑：** 跨平台图（Figure 5）里 AMD 那条线是旧设定下的数字，其他平台都按这个协议重测过了。
- **结果在哪：** `amd_logs\rx9070_chrome_micro_r{1,2,3}_<日期>.log`，每个尺寸一行 `[micro-result]` JSON，里面有每一次运行的时间。

## 2. ECLAT：三个数据集（必做）

```powershell
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 eclat
```

- **参数：** 和其他平台一致，3 次预热加 10 次计时，每块最多 512 MB 输入。
- **为什么要跑：** 现在论文里的 AMD ECLAT 数字来自旧的候选配对方式（不是教科书配对），交集次数多 3.5–3.9×，和其他平台不可比。
- **结果在哪：** `amd_logs\rx9070_chrome_eclat_<日期>.log`。
- webdocs 比较慢，三个数据集一起跑大约几十分钟。中途卡住或报错请把日志发我。

## 3. 融合实验：4-step 对 2-step（必做）

```powershell
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 fusion
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 fusion-e6
```

- **为什么要跑：** 融合的加速比现在只有 RTX 3060 和 M5 Pro 两个平台，conclusion 的 Limitations 里明写着这是一处不足。AMD 跑完就是三个平台。
- **两个范围都要：** 融合表用 e2，正文另有一句讲 e6 的交集加速比。
- **结果在哪：** `amd_logs\rx9070_chrome_fusion_r*_<日期>.log` 和 `rx9070_chrome_fusion_e6_r*_<日期>.log`，每个尺寸一行 `[fusion-result]` JSON。

## 4. 顺手记一下平台信息

每个日志开头 Chrome 会打印这三行，不用额外操作，但请确认它们在日志里：

```
maxBufferSize = ...
maxStorageBufferBindingSize = ...
subgroups = supported / NOT supported
```

另外在 `chrome://gpu` 里截一下 **驱动版本** 和适配器名字发我。论文平台表里 AMD 这行现在写的是 RX 9070 XT / D3D12 / 16 GB / 64 CUs，要和实际对上。

## 5. 回传

把整个 `amd_logs\` 目录发回来就行，我来归档到 `paper_v3/figures/{micro,fusion,eclat}_raw_logs/` 并重算图表。日志里每一行 JSON 都包含每一次运行的原始时间，所以波动（中位数和 25–75 分位）可以直接算出来，不用额外记录。
