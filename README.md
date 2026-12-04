# GPGPU-DataSetFilter
    
A lightweight, zero-dependency **GPU Compute Shader** filter for standard Delphi `TDataSet` components (`TFDMemTable`, `TFDQuery`, `TClientDataSet`, etc.) — supporting **OpenGL 4.3**, **OpenGL ES 3.1**, **METAL**, and **Vulkan 1.1+** across **VCL** and **FireMonkey (FMX)**.     
     
You might think GPGPU & Compute Shaders in Delphi means thousands of lines of complicated boilerplate code... it's actually ~380 lines (OpenGL Version including comments and the embedded shader). You can read the whole thing in 10 minutes!      
      
It demonstrates how to use modern **GPGPU (General-Purpose Computing on Graphics Processing Units)** in pure Delphi applications—without any rendering window, external DLLs, CUDA, or OpenCL—to filter and search **millions of database records in just a few milliseconds**.     
    
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/LaMitaOne/GPGPU-DataSetFilter)    
     
<img height="300" alt="Unbenannt" src="https://github.com/user-attachments/assets/c1b536a5-ea32-43ad-89f3-3d9cdb154b3f" />
     
## Benchmark (1,000,000 Rows — Ryzen 5 4500U Integrated Vega 6)     
     
Searching 1,000,000 records for substring `"yuta"` (`99,131` matches):     
     
| Method | Matches | Duration | Speedup |     
| :--- | :---: | :---: | :---: |     
| **Classic CPU Loop (`TDataSet` scan)** | 99,131 | `623.90 ms` | 1× |     
| **GPU Compute Shader (`uDataSetGPUFilter`)** | 99,131 | **`3.69 ms`** | **~169× faster** |     
      
## How It Works   
   
1. **Headless GPU Compute Context (Zero Viewport / Zero Engine):**
   - **OpenGL 4.3 (`uDataSetGPUFilter`):** Creates an invisible 1×1 dummy window (`STATIC`) to initialize a headless WGL OpenGL 4.3 Core Profile context.
   - **OpenGL ES 3.1 (`uDataSetGLESFilter`):** Uses WGL on Windows and a headless `EGL` Pbuffer context (`libEGL` / `libGLESv2`) on Android and Linux.
   - **Vulkan 1.1+ (`uDataSetVulkanFilter`):** Loads `vulkan-1.dll` / `libvulkan.so` dynamically, selects a compute-capable queue family, and loads an embedded pre-compiled **SPIR-V** compute shader with zero external SDKs.
   - **Apple Metal (`uDataSetMetalFilter`):** Uses `MTLCreateSystemDefaultDevice` on macOS/iOS (`{$IFDEF MACOS}`) with an embedded Metal Shading Language (`MSL`) compute kernel and zero-copy `MTLResourceStorageModeShared` buffers (with a safe stub fallback on non-Apple targets).    v


2. **Data-Oriented 32-Byte GPU Struct Layout:** `Attach()` reads the target columns from any `TDataSet` once and packs each row into a cache-friendly **32-byte struct** (`RecNo` / `Category`, `Amount`, and uppercase ASCII characters packed into 32-bit words) uploaded once into VRAM (`SSBO` / Vulkan Storage Buffer).
3. **Parallel Compute Dispatch:** `Filter()` dispatches 256-thread workgroups across all rows simultaneously. Matching row indices are collected via atomic counters (`atomicAdd`) into an output buffer and read back to Delphi to drive VCL (`TDBGrid` via an `O(1)` lookup bitmask) or FireMonkey (`TStringGrid`) in real time.
    
    
## 🚀 Available Backends & Demos    
    
All filter units are **100% framework-independent** (no `Vcl.*` or `FMX.*` dependencies inside the GPU units) and include embedded shader binaries/sources with zero external DLLs or runtime shader compilers required:
    
| Unit | GPU API | Target Platforms | Included Demos |
| :--- | :--- | :--- | :--- |
| **`uDataSetGPUFilter.pas`** | **OpenGL 4.3** (Compute Shader + SSBO) | Windows (x86 / x64) | VCL & FireMonkey (FMX) |
| **`uDataSetGLESFilter.pas`** | **OpenGL 4.3 / OpenGL ES 3.1** (WGL + headless EGL) | Windows, Android, Linux | FireMonkey (FMX) |
| **`uDataSetVulkanFilter.pas`** | **Vulkan 1.1+** (embedded SPIR-V + raw `vulkan-1.dll` / `libvulkan.so`) | Windows, Linux, Android | VCL & FireMonkey (FMX) |
| **`uDataSetMetalFilter.pas`** | **Apple Metal** (embedded MSL compute kernel + shared memory) | macOS, iOS *(community testing welcome)* | FireMonkey (FMX) |
    
> 💡 **Cross-Platform & Mobile Support** inspired by **[Mauro Botta](https://github.com)** — enabling native GPU dataset filtering across VCL and FireMonkey (Windows, Linux, Android, and macOS/iOS).

    
<img height="300" alt="photo_2026-12-04_12-07-41" src="https://github.com/user-attachments/assets/4beff776-cde6-4b5d-a1e8-33d3ef3091b8" />

Apple M2 PRO -16 GB    

<img height="200" alt="photo_2026-12-04_13-32-39" src="https://github.com/user-attachments/assets/67c76814-a3ff-4894-abc9-1812e1078d70" />

iphone 13 PRO

## Quick Start      

      

```pascal      

// 1. Initialize once (creates headless OpenGL 4.3 context)
FGPUFilter := TDataSetGPUFilter.Create(100000);

// 2. Upload any opened TDataSet once into VRAM
FGPUFilter.Attach(MyFDQuery, 'Category', 'Amount', 'ProductName');

// 3. Query in real time (e.g. inside TEdit.OnChange)
Hits := FGPUFilter.Filter('YUTA', 0, 0.0, TotalMatches);
```
     
## Requirements     
     
* **Delphi** (VCL / FireDAC for the included demo; `uDataSetGPUFilter.pas` itself only requires standard `Data.DB` and `Winapi.OpenGLext`).     
* Any Windows GPU/driver supporting **OpenGL 4.3+** (NVIDIA, AMD, or Intel integrated graphics).     
* **No third-party DLLs** required.

   
 Exe and sample project included    
    
GPU LogFileSearch https://github.com/LaMitaOne/GPGPU-LogFileSearch    
      
## Tip: Automatic GPU Capability & Fallback Detection      
     
Before dispatching millions of rows in a production application, you may want to check whether the user's machine supports OpenGL 4.3 Compute Shaders, verify available VRAM (`Max SSBO Size`), or fall back to a classic CPU loop on older office hardware/VMs.     
     
Check out **[Yutani-GPUInfo](https://github.com/LaMitaOne/Yutani-GPUInfo)** — a companion single-file, zero-dependency Delphi unit that detects OpenGL 4.3+ compute support, available VRAM, and real-world compute shader speed in ~15 ms.    
       
## 💡 Beyond DataSets: What Else We Could Do With This Technique    
     
This headless `1×1` OpenGL 4.3 compute pattern isn't limited to `TDataSet` filtering — once your data sits in an SSBO, you effectively have a zero-dependency parallel coprocessor inside any standard VCL or console app. A few ideas to steal:     
     
- **🗄️ Lightweight In-Memory GPU Database Server *(Darian Miller's idea)*:** Run a headless background service that keeps hot tables permanently pinned in VRAM SSBOs and serves sub-millisecond filter, aggregation, and search queries to multiple clients over TCP or Named Pipes — no CUDA or heavy enterprise DB hardware required.     
- **⚡ Real-Time Log & Telemetry Scanning:** Load hundreds of megabytes of server, build, or game logs into VRAM once and scan millions of lines for error codes, IP patterns, or time ranges in under 5 ms.     
- **🧠 Local AI / RAG Vector Similarity Search:** Store tens of thousands of text embeddings (float vectors) in an SSBO and compute cosine similarity across all chunks in parallel — instant local semantic search without Python, FAISS, or external vector databases.     
- **📊 Live Financial / Sensor Anomaly Detection:** Run moving averages, threshold checks, or correlation scans across millions of time-series ticks in real time without blocking the UI thread.    
- **🔍 Bulk String Deduplication & Fuzzy Matching:** Compare, hash, or score massive string lists (e.g., CSV imports, customer records, asset paths) in parallel before touching the database.     
- **🎵 Fast Audio / Signal Batch Processing:** Run parallel FFTs, envelope detection, or waveform searches across large audio buffers directly on the GPU.    
