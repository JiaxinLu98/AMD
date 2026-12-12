# AMD（RX 9070 XT）：新 kernel 重测，加 HIP 原生基线（2026-12-12）

这次一共三件事：

| 论文位置 | 内容 | 命令 | 时间 |
|---|---|---|---|
| Fig 5(b) | Chrome 交集微基准，1M–128M，e6 | `amd_upload\run_bench_amd.ps1 micro` | 约 10 分钟 |
| 新增：原生基线 | 同一算法的 HIP 版，1M–128M，e6 | `hip_port\build_hip_win.ps1`，再 `hip_port\run_hip_amd.ps1` | 安装 SDK 另算，跑约 10 分钟 |
| Fig 7 | Chrome ECLAT：chess、kosarak、webdocs | `amd_upload\run_bench_amd.ps1 eclat` | 约 10 分钟 |

请按上面的顺序跑。HIP 跑完会把同一天的 Chrome 微基准结果放在旁边一起打印。

**如果你已经用 12-10 的包跑过，那批结果作废，请用这次的代码重跑。** 12-10 的包漏掉了十月在这个仓库里做的 subgroup 修复：RX 9070 XT 上 DPI kernel 的 subgroup 是 64 lane，旧代码按 32 算，会漏掉一半的对角线，结果不对。这次已经修好。

## 为什么要加 HIP 版

审稿人要我们在非 NVIDIA 平台上也比一个原生实现。在 NVIDIA 上，我们拿 Chrome 跑的 WebGPU 版和同一算法的 CUDA 版比。`hip_port\` 是这个 CUDA 版逐行翻成的 HIP：

- 两个 kernel 和 Chrome 里跑的 WGSL 一样：DPI 每个 wavefront 算一条对角线，Lookback 每个 block 512 个线程 × 每个线程 15 个元素。
- 和 CUDA 版的区别只有三处：HIP 的运行时调用，wavefront 操作用 HIP 的写法（`hip_port\wave_ops.h`），wavefront 宽度做成模板参数（RDNA 是 32，CDNA 是 64）。
- 测法和 Chrome 完全一样：每个尺寸先做 1000 ms 无关的 GPU 负载预热，再 10 次预热运行，再 100 次计时运行，一共 3 个进程。
  - 时间来自 hipEvent，只算两个 kernel 的 GPU 时间，和 Chrome 的 timestamp query 是同一口径。
  - 每个尺寸都和 CPU 结果逐个元素比对。
- 我在 RTX 3060 上把它当 CUDA 编译检查过（`hip_port\cuda_shim\`）：1M–128M 全部 PASS，时间和我们的 CUDA 版一样。
  - 在 AMD 上还没编译过，这台机器是第一次。

## 0. 更新代码（约 5 分钟）

在十月那个目录里拉新代码。数据在 `public\data` 和 `public\fimi`，不受 git 管，会原样留着。

```powershell
cd <十月那个 webgpu_library 目录>
git pull
npm install
powershell -ExecutionPolicy Bypass -File amd_upload\get_data_amd.ps1 -Ranges e6
```

- `get_data_amd.ps1` 会跳过已经有的文件，只补缺的，最后打印 `data ready`。
- 如果是新 clone 的目录：`get_data_amd.ps1` 会把数据全部下载和生成一遍，或者用 `amd_upload\link_data_amd.ps1 <十月那个目录>` 把旧数据链接过来。

需要 Node 和 Chrome。Chrome 不在默认路径时，设环境变量 `CHROME` 指向 `chrome.exe`。

## 1. Chrome 微基准

```powershell
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 micro
```

- 3 个进程，每个进程跑 1M–128M。结果在 `amd_logs\rx9070_chrome_micro_r{1,2,3}_<日期>.log`。
- 每个进程跑完，脚本会打印结果行数、`Lookback tile 512x15` 和 `dpiSubgroupSize = 64 (measured)`。

## 2. HIP 原生基线

### 2a. 安装 AMD HIP SDK for Windows（只需一次）

- 从 AMD 官网下载 **HIP SDK for Windows 7.1 或更新的版本**（7.x 支持 RX 9070 XT，即 gfx1201），按默认选项安装。
- 装完**重新打开** PowerShell，让新的环境变量 `HIP_PATH` 生效。
- 编译还要用到 Visual Studio 的 C++ 运行库。如果编译时报找不到 `link.exe` 或 C 运行库，请装 Visual Studio 2022（或 Build Tools）的“使用 C++ 的桌面开发”。脚本会自动在 VS 的环境里重试。

### 2b. 编译和检查

```powershell
powershell -ExecutionPolicy Bypass -File hip_port\build_hip_win.ps1
```

- 编出来的程序在 `hip_port\bin\set_intersection_hip.exe`。
- 脚本最后用 1M 随机数据跑一次完整比对，应该看到：
  - `[device] {... "arch":"gfx1201","warpSize":32 ...}`
  - 两行 `[kernel]`，lookback 那行是 `"maxThreadsPerBlock":512`
  - `PASSED` 和 `build and 1M check OK`

### 2c. 先试跑，再正式跑

```powershell
powershell -ExecutionPolicy Bypass -File hip_port\run_hip_amd.ps1 -Smoke
powershell -ExecutionPolicy Bypass -File hip_port\run_hip_amd.ps1
```

- `-Smoke` 只跑 1M 和 16M，几秒钟，用来确认程序和数据都没问题。两行都应该是 `PASS`。
- 正式跑是 3 个进程 × 8 个尺寸，每个尺寸单独一个进程。结果在 `amd_logs\rx9070_hip_micro_r{1,2,3}_<日期>.log`。
- 每个尺寸跑完打印一行 `PASS` 和 kernel 时间的中位数。最后打印一张汇总表，如果当天跑过 Chrome 微基准，还会打印 Chrome/HIP 的比值。

## 3. Chrome ECLAT

```powershell
powershell -ExecutionPolicy Bypass -File amd_upload\run_bench_amd.ps1 eclat
```

- 3 次预热加 10 次计时，每块最多 512 MB 输入，和其他平台一致。
- 结果在 `amd_logs\rx9070_chrome_eclat_<日期>.log`。每个数据集一行 `[eclat-result]`，`"match":true` 表示结果和 CPU 一致。

## 4. 请顺手确认

- Chrome 日志开头：
  - `[adapter] {... "vendor":"amd" ...}` 和 `subgroups = supported`
  - `dpiSubgroupSize = 64 (measured)`（十月测到的是 64）
  - 微基准是 `Lookback tile 512x15`，ECLAT 是 `[eclat] in-place kernel tile 512x15`
- HIP 日志：每个尺寸都是 `"check":"PASS"`，`"tile":"512x15"`，`"wave":32`。

和上面不一样的地方也请照常跑完，并告诉我一声。

运行期间请不要用这台机器做别的事情，也不要开着其他用 GPU 的程序。

## 5. 可能出问题的地方

1. **HIP SDK 装不上，或者编译不过：** 把 `build_hip_win.ps1` 的全部输出发我。
   - 也可以改走 Linux（ROCm 6.4.1 以上支持这张卡）：`bash hip_port/build_hip_linux.sh`，然后 `bash hip_port/run_hip_linux.sh`，日志名一样。
2. **某个尺寸卡住，或者报 `HIP error`、屏幕闪一下（驱动重置）：** Lookback 要等前面的 block，理论上可能卡住。出现这种情况请停下来，把 `amd_logs\` 发我，先不要继续跑。
3. **某个尺寸是 `FAIL`：** 照常跑完，把日志发我。

## 6. 回传

把整个 `amd_logs\` 目录压缩发回即可。每一行 JSON 都包含每一次运行的原始时间，波动可以直接从日志算出来。
